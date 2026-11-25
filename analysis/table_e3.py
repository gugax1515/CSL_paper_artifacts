#!/usr/bin/env python3
"""The LaTeX tables of E3 for the paper, generated from the run folders (nothing is typed by hand).

usage: python3 analysis/table_e3.py [results/exp3] [tables]

Writes e3.tex (budget and period sweep, S1 control) and e3b.tex (shorter attacker period, several hogs, two CPUs), tabular only;
the caption and label are in the paper source. One row per attacker budget (Q/P of the attacker group, in ms), with the hog CPU
time (ms per second), then for vr "misses / response p99 / response max (ms)", and for vn the recorded releases, skipped
releases, misses and response p99. "starved" means the victim made no progress in any boot (the run ends STUCK).
Every value is the median across the boots. The runs are chosen as in table_e2.py, whose collect, cell, ms and write it reuses.
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import table_e2 as T

# The hog_rt tag is att-<Q>/<P> in microseconds (the s2_hog_rt line of meta.txt), plus -m2 for the two-CPU group.
# (label, profile, hogs, hog_rt tag as in the cell key)
ROWS = [("no hog", "s2", 0, "att-30000/100000"),
        ("3/10", "s2", 1, "att-3000/10000"),
        ("10/100", "s2", 1, "att-10000/100000"),
        ("30/100", "s2", 1, "att-30000/100000"),
        ("50/100", "s2", 1, "att-50000/100000"),
        ("70/100", "s2", 1, "att-70000/100000"),
        ("300/1000", "s2", 1, "att-300000/1000000"),
        ("30/100 S1", "s1", 1, "att-30000/100000")]
# E3b (attacker period shorter than the victim's), E4 (several hogs in the group) and the two-CPU group
ROWS_B = [("1.5/5", "s2", 1, "att-1500/5000"),
          ("2.5/5", "s2", 1, "att-2500/5000"),
          ("3.5/5", "s2", 1, "att-3500/5000"),
          ("0.6/2", "s2", 1, "att-600/2000"),
          ("30/100 $\\times$4", "s2", 4, "att-30000/100000"),
          ("30/100 $\\times$8", "s2", 8, "att-30000/100000"),
          ("30/100 2CPU", "s2", 2, "att-30000/100000-m2")]


# boots with response numbers (a STUCK boot has none)
def ok_runs(rs):
    return [r for r in (rs or []) if not r["stuck"] and r["p99"] is not None]


def table(data, rows, outdir, name):
    # one row per attacker setting: vr as misses / p99 / max, vn as recorded, skipped, misses and p99, then the hog CPU time
    lines = ["\\begin{tabular}{lcrrrrr}", "\\hline",
             "Attacker & \\texttt{vr} & \\multicolumn{4}{c}{\\texttt{vn}} & Hog \\\\",
             "(ms) & miss / p99 / max & Rec. & Skip. & Misses & p99 & CPU \\\\", "\\hline"]
    for label, prof, hogs, tag in rows:
        # the boots of vr and of vn for this row (the same tag, hogs and profile)
        vr = data.get((prof, "vr", hogs, tag))
        vn = data.get((prof, "vn", hogs, tag))
        vrc = T.cell(vr)
        okr = ok_runs(vr)
        if okr and vrc != "mixed":
            vrc += " / %s" % T.ms(T.med([r["max"] for r in okr]))
        okn = ok_runs(vn)
        if okn:
            vnc = "%d & %d & %d & %s" % (round(T.med([r["n"] for r in okn])), round(T.med([r["skipped"] for r in okn])),
                                         round(T.med([r["misses"] for r in okn])),
                                    T.ms(T.med([r["p99"] for r in okn])))
        else:
            vnc = "\\multicolumn{4}{c}{starved}" if vn and all(r["stuck"] for r in vn) else "-- & -- & -- & --"
        # hog CPU time in ms per second, taken from the vr boots
        hog = [r["hogs"] for r in (vr or []) if r["hogs"] is not None]
        hogc = "%.0f" % T.med(hog) if hog and hogs else "0"
        lines.append("%s & %s & %s & %s \\\\" % (label, vrc, vnc, hogc))
    lines += ["\\hline", "\\end{tabular}", ""]
    T.write(os.path.join(outdir, name), "\n".join(lines))


def main():
    root = sys.argv[1] if len(sys.argv) > 1 else "results/exp3"
    outdir = sys.argv[2] if len(sys.argv) > 2 else "tables"
    data = T.collect(root)
    table(data, ROWS, outdir, "e3.tex")
    table(data, ROWS_B, outdir, "e3b.tex")


if __name__ == "__main__":
    main()
