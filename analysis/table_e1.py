#!/usr/bin/env python3
"""The LaTeX tables of E1 for the paper, generated from the run folders (nothing is typed by hand).

usage: python3 analysis/table_e1.py [results/exp1] [tables]

Writes two files (tabular only; the caption and label are in the paper source):
  e1_each.tex  rows = profile S0..S3, columns = case (victim, hogs); each cell is "misses / response p99 / response max (ms)"
               (layout 'each', T = 10 ms, C = 1 ms)
  e1_one.tex   rows = profile S0..S3, columns = the hogs' CPU time (ms/s, summed over the hogs), the share of periods in which
               the hog group was throttled, misses and response p99 (ms) (layout 'one', 16 hogs, victim vn, T = 10 ms, C = 1 ms)
Every value is the median across the boots of the cell. The p99 is computed per boot by ot-loop in the guest and read from
summary.txt. The runs are chosen by crosscheck.selected_runs.
"""
import importlib.util
import os
import statistics
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("crosscheck", os.path.join(HERE, "crosscheck.py"))
X = importlib.util.module_from_spec(spec)
spec.loader.exec_module(X)
S = X.S

# only the runs with a victim period of 10 ms and 1 ms of work per cycle go into the tables
T_US, C_US = 10000, 1000
# the columns of e1_each: (victim, number of hogs), layout 'each'
EACH_ROWS = [("vn", 4), ("vn", 8), ("vn", 16), ("vr", 16)]
# e1_one: 16 hogs in one cgroup, victim vn
ONE_HOGS = 16
PROFILES = ["s0", "s1", "s2", "s3"]


def med(values):
    values = [v for v in values if v is not None]
    return statistics.median(values) if values else None


def collect(root):
    """{(profile, victim, layout, hogs): [one dict per boot]} for the runs with T_US and C_US."""
    out = {}
    for run, key in X.selected_runs(root):
        # the 11 fields of the cell, as built by summarize.parse_cell
        kernel, profile, victim, hogs, layout, hp, place, hrt, T, C, secs = key
        if T != T_US or C != C_US:
            continue
        # the numbers of the run: misses and the response p99 and max, read from summary.txt
        s = S.parse_summary(S.read(os.path.join(run, "summary.txt")))
        # a starved victim has no response numbers and no row in E1
        if s.get("stuck") or "resp_p99" not in s:
            continue
        # r holds the cgroup counters of the run; the hogs' CPU rate comes from share.csv
        r = X.check_run(run)
        _, hogs_rate = S.parse_share(run)
        # thr = percentage of the periods in which the hog group was throttled (only S1 and S3 write a cpu.max)
        per = r["periods"] if r else 0
        out.setdefault((profile, victim, layout, hogs), []).append({
            # the response times in summary.txt are in microseconds; the tables are in milliseconds
            "misses": s.get("misses"), "p99": s["resp_p99"] / 1000.0,
            "max": s["resp_max"] / 1000.0 if "resp_max" in s else None, "hogs": hogs_rate,
            "thr": (100.0 * r["throttled"] / per) if r and per else None})
    return out


def cell_each(rs):
    if not rs:
        return "--"
    return "%d / %.2f / %.2f" % (round(med([r["misses"] for r in rs])), med([r["p99"] for r in rs]),
                                 med([r["max"] for r in rs]))


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(text)
    print("wrote", path)


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    root = args[0] if args else "results/exp1"
    outdir = args[1] if len(args) > 1 else "tables"
    data = collect(root)

    # e1_each: one row per profile, one column per (victim, hogs); each cell is the median misses / p99 / max over the boots
    lines = ["\\begin{tabular}{lcccc}", "\\hline",
             "Profile & " + " & ".join("\\texttt{%s}, %d" % (v, h) for v, h in EACH_ROWS) + " \\\\", "\\hline"]
    for p in PROFILES:
        cells = [cell_each(data.get((p, victim, "each", hogs))) for victim, hogs in EACH_ROWS]
        lines.append("%s & %s \\\\" % (p.upper(), " & ".join(cells)))
    lines += ["\\hline", "\\end{tabular}", ""]
    write(os.path.join(outdir, "e1_each.tex"), "\n".join(lines))

    # e1_one: one row per profile, from the boots of vn with 16 hogs in one cgroup
    lines = ["\\begin{tabular}{lrrrr}", "\\hline",
             "Profile & Hogs (ms/s) & Throttled (\\%) & Misses & Resp.\\ p99 (ms) \\\\", "\\hline"]
    for p in PROFILES:
        rs = data.get((p, "vn", "one", ONE_HOGS))
        if not rs:
            continue
        thr = med([r["thr"] for r in rs])
        lines.append("%s & %d & %s & %d & %.2f \\\\" % (
            p.upper(), round(med([r["hogs"] for r in rs])), "--" if not thr else "%.1f" % thr,
            round(med([r["misses"] for r in rs])), med([r["p99"] for r in rs])))
    lines += ["\\hline", "\\end{tabular}", ""]
    write(os.path.join(outdir, "e1_one.tex"), "\n".join(lines))


if __name__ == "__main__":
    main()
