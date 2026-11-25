#!/usr/bin/env python3
"""Run selection and two checks on the run folders. Read-only: the run folders are never modified.

usage: python3 analysis/crosscheck.py [results/exp1] [--runs] [--xlsx out.xlsx]

As a module it gives the table scripts selected_runs (which runs count, with their cell) and check_run (the CPU numbers of one run).
As a script it checks that two independent sources of CPU time agree. A run folder has both:
  state-before.txt and state-after.txt  the kernel's cpu.stat of every cgroup (usage_usec) and the uptime at the top
  share.csv                             the schedstat counters of the victim and the hogs, sampled once per second

  1. CPU time. The CPU time of the victim group, and of the hog groups together (usage_usec of state-after minus state-before),
     is compared with the schedstat totals of share.csv. Those counters are cumulative since each process started and the last
     sample is about 1 s before state-after.txt, so the schedstat total is extended to the uptime of state-after at the rate of
     the run (the same rate as summarize.py). ratio = cgroup total / extended schedstat total; within a few percent of 1.00 is
     expected. A ratio far from 1 means one of the sources, or the extension, is wrong.
  2. Throttling. nr_periods, nr_throttled and throttled_usec summed over the hog groups: nr_throttled > 0 shows that the
     group's cpu.max cut the hogs (only S1 and S3 write a cpu.max; for the others the counters are expected to be 0).
     table_e1.py takes the "Throttled (%)" column of its second table from here.

Output: a table per cell (median across boots, min-max for the ratios). --runs adds one line per run folder.
--xlsx writes the per-cell table to a workbook (needs openpyxl, which is not part of the standard library).
"""
import glob
import importlib.util
import os
import re
import statistics
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("summarize", os.path.join(HERE, "summarize.py"))
S = importlib.util.module_from_spec(spec)
spec.loader.exec_module(S)

# cgroups that are not hog groups: the victim, and the control group that holds the run script itself
NOT_HOGS = {"victim", "ctl"}
# a CPU-time ratio is accepted when it is within 1 +- TOLERANCE
TOLERANCE = 0.03
PROFILE_ORDER = {"s0": 0, "s1": 1, "s2": 2, "s3": 3}


def uptime(text):
    """Seconds since boot, from the '== uptime' line of a state file."""
    m = re.search(r"^== uptime ([\d.]+)", text, re.M)
    return float(m.group(1)) if m else None


def cpu_stats(text):
    """{group: {counter: int}} from the '== cpu.stat <group>' blocks."""
    out = {}
    group = None
    for line in text.splitlines():
        m = re.match(r"== cpu\.stat (\S+)", line)
        if m:
            group = m.group(1)
            out[group] = {}
        elif line.startswith("== "):
            group = None
        elif group is not None:
            kv = line.split()
            if len(kv) == 2 and kv[1].isdigit():
                out[group][kv[0]] = int(kv[1])
    return out


def selected_runs(root):
    """(run folder, cell key) for the runs that count: not a warm-up, hogs started, vCPUs pinned, and either a complete
    summary or STUCK (a starved victim is a result). The cell key is summarize.parse_cell."""
    # warm-up boots are the 'warmup' lines of the matrix logs: the folder name is the last word of the line
    warmups = set()
    for log in glob.glob(os.path.join(root, "matrix-*.log")):
        for line in S.read(log).splitlines():
            if line.startswith("warmup"):
                m = re.search(r"rc=\d+\s+(\S+)", line)
                if m:
                    warmups.add(os.path.basename(m.group(1)))
    runs = []
    # the runs are results/<exp>/<victim>/<run>/summary.txt
    for summ in sorted(glob.glob(os.path.join(root, "*", "*", "summary.txt"))):
        run = os.path.dirname(summ)
        if os.path.basename(run) in warmups:
            continue
        text = S.read(summ)
        if "HOGS_FAILED" in text:
            continue
        s = S.parse_summary(text)
        # a run without response numbers is incomplete, unless the victim was starved
        if "resp_p99" not in s and not s.get("stuck"):
            continue
        if "PIN FAILED" in S.read(os.path.join(run, "host-run.txt")):
            continue
        runs.append((run, S.parse_cell(run)))
    return runs


def share_totals(run):
    """(uptime of the last sample, victim ns, hogs ns or None) at the last row of share.csv: cumulative since process start."""
    rows = [l.split() for l in S.read(os.path.join(run, "share.csv")).splitlines()[1:] if l.strip()]
    rows = [r for r in rows if len(r) >= 2]
    if len(rows) < 2:
        return None
    last = rows[-1]
    return float(last[0]), int(last[1]), (int(last[2]) if len(last) >= 3 else None)


def check_run(run):
    """One dict of the numbers of a run, or None when a file is missing."""
    # state-before.txt and state-after.txt hold '== cpu.stat <group>' blocks (counters per cgroup) and '== uptime'
    before = S.read(os.path.join(run, "state-before.txt"))
    after = S.read(os.path.join(run, "state-after.txt"))
    tot = share_totals(run)
    t1 = uptime(after)
    cb, ca = cpu_stats(before), cpu_stats(after)
    if tot is None or t1 is None or "victim" not in ca:
        return None
    t_last, v_ns, h_ns = tot
    # average CPU rate of the victim and of the hogs over the share.csv window, in ms per second
    victim_rate, hogs_rate = S.parse_share(run)        # ms per second over the share.csv window
    # seconds between the last share.csv sample and state-after.txt
    gap = max(t1 - t_last, 0.0)
    hog_groups = [g for g in ca if g not in NOT_HOGS]
    usage = lambda groups, names: sum(groups.get(g, {}).get("usage_usec", 0) for g in names)
    delta = lambda key: sum(ca[g].get(key, 0) - cb.get(g, {}).get(key, 0) for g in hog_groups)
    # CPU seconds from the kernel's cgroup accounting (usage_usec, after minus before)
    victim_cg = (usage(ca, ["victim"]) - usage(cb, ["victim"])) / 1e6                      # s of CPU
    # CPU seconds from schedstat, extended over the gap at the average rate of the run
    victim_ps = (v_ns / 1e9 + (victim_rate or 0) / 1000.0 * gap)
    hogs_cg = (usage(ca, hog_groups) - usage(cb, hog_groups)) / 1e6 if hog_groups else None
    hogs_ps = (h_ns / 1e9 + (hogs_rate or 0) / 1000.0 * gap) if h_ns is not None and hogs_rate is not None else None
    ratio = lambda cg, ps: (cg / ps) if cg is not None and ps else None
    # periods and throttled: how often the hog groups were in a period and how often cpu.max throttled them
    return {"victim_cg": victim_cg, "victim_ps": victim_ps, "victim_ratio": ratio(victim_cg, victim_ps),
            "hogs_cg": hogs_cg, "hogs_ps": hogs_ps, "hogs_ratio": ratio(hogs_cg, hogs_ps),
            "periods": delta("nr_periods"), "throttled": delta("nr_throttled"),
            "throttled_ms": delta("throttled_usec") / 1000.0}


def med(values):
    values = [v for v in values if v is not None]
    return statistics.median(values) if values else None


def fmt(v, f="%.1f"):
    return "-" if v is None else f % v


def rng(values):
    values = [v for v in values if v is not None]
    return "-" if not values else "%.3f [%.3f-%.3f]" % (statistics.median(values), min(values), max(values))


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    xlsx = None
    if "--xlsx" in sys.argv:
        xlsx = sys.argv[sys.argv.index("--xlsx") + 1]
        args = [a for a in args if a != xlsx]
    root = args[0] if args else "results/exp1"
    show_runs = "--runs" in sys.argv

    # per cell, the check_run results of its boots
    cells, missing = {}, []
    for run, key in selected_runs(root):
        r = check_run(run)
        if r is None:
            missing.append(os.path.basename(run))
            continue
        r["run"] = os.path.basename(run)
        cells.setdefault(key, []).append(r)

    header = ["profile", "victim", "layout", "hogs", "T_us", "C_us", "boots",
              "victim cgroup s", "victim schedstat s", "victim ratio cg/schedstat [min-max]",
              "hogs cgroup s", "hogs schedstat s", "hogs ratio cg/schedstat [min-max]",
              "periods", "throttled", "throttled %", "throttled ms"]
    rows, off = [], []
    # order: victim, period, work, layout, hogs, profile, kernel
    order = sorted(cells, key=lambda k: (k[2], k[8], k[9], k[4], k[3], PROFILE_ORDER.get(k[1], 9), k[0]))
    for k in order:
        kernel, profile, victim, hogs, layout, hp, place, hrt, T, C, secs = k
        rs = cells[k]
        per, thr = med([r["periods"] for r in rs]), med([r["throttled"] for r in rs])
        rows.append([profile, victim, layout, hogs, T, C, len(rs),
                     fmt(med([r["victim_cg"] for r in rs]), "%.2f"), fmt(med([r["victim_ps"] for r in rs]), "%.2f"),
                     rng([r["victim_ratio"] for r in rs]),
                     fmt(med([r["hogs_cg"] for r in rs]), "%.2f"), fmt(med([r["hogs_ps"] for r in rs]), "%.2f"),
                     rng([r["hogs_ratio"] for r in rs]),
                     fmt(per, "%d"), fmt(thr, "%d"), fmt(100.0 * thr / per if per else None, "%.1f"),
                     fmt(med([r["throttled_ms"] for r in rs]), "%.0f")])
        for r in rs:
            for name in ("victim", "hogs"):
                x = r[name + "_ratio"]
                if x is not None and abs(x - 1.0) > TOLERANCE:
                    off.append((r["run"], name, x))

    # the table, in Markdown
    print("| " + " | ".join(header) + " |")
    print("|" + "|".join("---" for _ in header) + "|")
    for r in rows:
        print("| " + " | ".join(str(x) for x in r) + " |")
    n_runs = sum(len(v) for v in cells.values())
    print("\n%d cells, %d runs; ratio = cgroup CPU time / schedstat CPU time (extended to state-after); throttled = median over boots of the "
          "sum over the hog groups." % (len(rows), n_runs))
    print("ratio outside 1 +- %.2f: %d of %d victim/hog values%s" % (
        TOLERANCE, len(off), 2 * n_runs, "" if not off else " (use --runs to see them)"))
    if missing:
        print("no state/share files: %s" % ", ".join(missing))
    if show_runs:
        print()
        for k in order:
            for r in cells[k]:
                print("%-60s victim cg=%s ps=%s ratio=%s | hogs cg=%s ps=%s ratio=%s | periods=%d throttled=%d (%.0f ms)" % (
                    r["run"], fmt(r["victim_cg"], "%.2f"), fmt(r["victim_ps"], "%.2f"), fmt(r["victim_ratio"], "%.3f"),
                    fmt(r["hogs_cg"], "%.2f"), fmt(r["hogs_ps"], "%.2f"), fmt(r["hogs_ratio"], "%.3f"),
                    r["periods"], r["throttled"], r["throttled_ms"]))
    if xlsx:
        from openpyxl import Workbook
        from openpyxl.styles import Font
        wb = Workbook()
        ws = wb.active
        ws.title = "crosscheck"
        ws.append(header)
        for r in rows:
            ws.append(r)
        for c in ws[1]:
            c.font = Font(bold=True)
        ws.freeze_panes = "A2"
        ws.auto_filter.ref = ws.dimensions
        wb.save(xlsx)
        print("wrote %s" % xlsx)


if __name__ == "__main__":
    main()
