#!/usr/bin/env python3
"""One table from all the run folders of an experiment: a row per cell, with the median and the min to max over the boots.

usage: python3 analysis/summarize.py [results/exp1] [--csv out.csv]

A run folder is one boot of one cell. A cell is (kernel, profile, victim, hogs, hog_cgroups, hog_prio, placement, hog budget,
period_us, work_us, seconds); the boots of one cell are the runs that share it. Nothing is averaged: the table gives the
median and the min to max across boots, because the tails do not average meaningfully.

Reads, per run folder: summary.txt (the victim's own metrics), meta.txt and host-run.txt (the cell) and share.csv (CPU time
of the victim and the hogs). Left out: warm-up boots (the "warmup" lines of the matrix-*.log files), runs whose hogs failed to
start, runs whose vCPUs were not pinned, and runs without a complete summary. A run whose victim was starved (summary says
STUCK) is kept and counted in the "stuck" column, and its metrics are left out.

crosscheck.py and the table scripts import this file for read, parse_summary, parse_cell and parse_share.
"""
import csv
import glob
import os
import re
import statistics
import sys


def read(path):
    """The text of a file, or an empty string when it is missing."""
    try:
        with open(path) as f:
            return f.read()
    except OSError:
        return ""


def parse_summary(text):
    """E1-vr-1: n=799 skipped=0 misses(resp>T)=0 ... wake_us min=9 p50=12 p99=25 max=27 | resp_us min=... | iae=..."""
    out = {}
    if "STUCK" in text:                       # the victim never finished: a result, not a failed run (no metrics)
        out["stuck"] = 1
    # n = releases recorded, skipped = releases skipped because the victim was late. The \b stops 'n=' from matching inside 'min='.
    for key in ("n", "skipped", "watchdog_trips"):
        m = re.search(r"\b%s=(\d+)" % key, text)
        if m:
            out[key] = int(m.group(1))
    # misses = releases whose response took longer than the period T
    m = re.search(r"misses\(resp>T\)=(\d+)", text)
    if m:
        out["misses"] = int(m.group(1))
    # 'wake_us min= p50= p99= max=' and 'resp_us ...': four numbers each, in microseconds, stored as wake_p99, resp_max, and so on
    for name in ("wake", "resp"):
        m = re.search(r"%s_us min=(\d+) p50=(\d+) p99=(\d+) max=(\d+)" % name, text)
        if m:
            for stat, val in zip(("min", "p50", "p99", "max"), m.groups()):
                out["%s_%s" % (name, stat)] = int(val)
    # control error after the load step
    m = re.search(r"iae_after_step=([\d.]+)", text)
    if m:
        out["iae_after_step"] = float(m.group(1))
    return out


def parse_cell(run):
    """The cell of a run folder, from meta.txt (what the guest ran) and host-run.txt (kernel, profile)."""
    host = read(os.path.join(run, "host-run.txt"))
    meta = read(os.path.join(run, "meta.txt"))
    # every key=value word of the first line of host-run.txt (kernel, profile, victim, hogs), then of meta.txt, which overrides
    kv = dict(re.findall(r"(\w+)=(\S+)", host.splitlines()[0] if host else ""))
    kv.update(dict(re.findall(r"(\w+)=(\S+)", meta)))
    # The order of these 11 fields is relied on by crosscheck.py and the table scripts, which unpack them.
    # runs made before period/work/seconds were recorded used the defaults of that time
    return (kv.get("kernel", "?"), kv.get("profile", "?"), kv.get("victim", "?"), int(kv.get("hogs", 0)),
            kv.get("hog_cgroups", "one"), int(kv.get("hog_prio", 0)), kv.get("placement", "shared"),
            kv.get("s2_hog_rt", "-"), int(kv.get("period_us", 10000)), int(kv.get("work_us", 1000)),
            int(kv.get("seconds", 8)))


def parse_share(run):
    """CPU time of the victim and of the hogs in ms per second, over the whole run (first to last sample)."""
    rows = [l.split() for l in read(os.path.join(run, "share.csv")).splitlines()[1:] if l.strip()]
    rows = [r for r in rows if len(r) >= 2]
    if len(rows) < 2:
        return None, None
    # share.csv columns: uptime_s, victim_run_ns, hogs_run_ns. The counters are cumulative: last sample minus first, over the time between them.
    dt = float(rows[-1][0]) - float(rows[0][0])
    victim = (int(rows[-1][1]) - int(rows[0][1])) / dt / 1e6
    hogs = None
    if len(rows[0]) >= 3 and len(rows[-1]) >= 3:
        hogs = (int(rows[-1][2]) - int(rows[0][2])) / dt / 1e6
    return victim, hogs


def med_range(values, fmt="%d"):
    """'median [min-max]' of the values, only the median when they are all equal, '-' when there are none."""
    values = [v for v in values if v is not None]
    if not values:
        return "-"
    med = statistics.median(values)
    lo, hi = min(values), max(values)
    f = fmt % med if fmt == "%d" else fmt % med
    if lo == hi:
        return f
    return "%s [%s-%s]" % (f, fmt % lo, fmt % hi)


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    root = args[0] if args else "results/exp1"
    csv_out = None
    if "--csv" in sys.argv:
        csv_out = sys.argv[sys.argv.index("--csv") + 1]
        args = [a for a in args if a != csv_out]
        root = args[0] if args else "results/exp1"

    # warm-up boots are the 'warmup' lines of the matrix logs: the folder name is the last word of the line
    warmups = set()
    for log in glob.glob(os.path.join(root, "matrix-*.log")):
        for line in read(log).splitlines():
            if line.startswith("warmup"):
                m = re.search(r"rc=\d+\s+(\S+)", line)
                if m:
                    warmups.add(os.path.basename(m.group(1)))

    cells = {}
    skipped = []
    # the runs are results/<exp>/<victim>/<run>/summary.txt
    for summ in sorted(glob.glob(os.path.join(root, "*", "*", "summary.txt"))):
        run = os.path.dirname(summ)
        name = os.path.basename(run)
        if name in warmups:
            skipped.append(name + " (warm-up)")
            continue
        text = read(summ)
        if "HOGS_FAILED" in text:
            skipped.append(name + " (hogs failed to start)")
            continue
        s = parse_summary(text)
        if "resp_p99" not in s and not s.get("stuck"):
            skipped.append(name + " (no complete summary)")
            continue
        if "PIN FAILED" in read(os.path.join(run, "host-run.txt")):
            skipped.append(name + " (pinning failed)")
            continue
        # CPU time of the victim and of the hogs in ms per second
        victim, hogs = parse_share(run)
        s["victim_ms_s"], s["hogs_ms_s"] = victim, hogs
        cells.setdefault(parse_cell(run), []).append(s)

    header = ["kernel", "profile", "victim", "hogs", "cgroups", "hog_prio", "place", "hog_rt", "T_us", "C_us", "run_s", "boots", "stuck", "n", "misses", "skipped", "watchdog", "wake_p50_us",
              "wake_p99_us", "wake_max_us", "resp_p50_us", "resp_p99_us", "resp_max_us", "victim_ms_s", "hogs_ms_s"]
    # one row per cell: its key, the number of boots, how many were stuck, and median [min-max] of each metric
    rows = []
    for key in sorted(cells):
        runs = cells[key]
        col = lambda k: [r.get(k) for r in runs]
        stuck = sum(1 for r in runs if r.get("stuck"))
        rows.append(list(key) + [len(runs), "%d/%d" % (stuck, len(runs)),
                                 med_range(col("n")), med_range(col("misses")), med_range(col("skipped")),
                                 med_range(col("watchdog_trips")), med_range(col("wake_p50")), med_range(col("wake_p99")),
                                 med_range(col("wake_max")), med_range(col("resp_p50")), med_range(col("resp_p99")),
                                 med_range(col("resp_max")), med_range(col("victim_ms_s"), "%.0f"),
                                 med_range(col("hogs_ms_s"), "%.0f")])

    print("| " + " | ".join(header) + " |")
    print("|" + "|".join("---" for _ in header) + "|")
    for r in rows:
        print("| " + " | ".join(str(x) for x in r) + " |")
    print("\nmedian across boots [min-max]; %d cells, %d runs; left out: %s" %
          (len(rows), sum(len(v) for v in cells.values()), ", ".join(skipped) if skipped else "none"))
    if csv_out:
        with open(csv_out, "w", newline="") as f:
            w = csv.writer(f)
            w.writerow(header)
            w.writerows(rows)


if __name__ == "__main__":
    main()
