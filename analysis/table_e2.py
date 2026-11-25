#!/usr/bin/env python3
"""The LaTeX tables of E2 for the paper, generated from the run folders (nothing is typed by hand).

usage: python3 analysis/table_e2.py [results/exp2] [tables]

Writes two files (tabular only; the caption and label are in the paper source):
  e2.tex         rows = case (victim, hog placement), columns = profile S0..S2; each cell is "misses / response p99 / response
                 max (ms)", or "starved" when the victim made no progress in any of the boots (the run ends STUCK after
                 180 s + GRACE). The hog is one SCHED_FIFO 99 task on the victim's CPU, in a group left at 'max' (or in the root).
  e2_parent.tex  rows = victim and finite parent budget; columns = recorded releases, misses, response p99 (ms), and the CPU time
                 of the victim and of the hog (ms/s). The hog group is at 'max' below that parent.
Every value is the median across the boots. The p99 is computed per boot by ot-loop in the guest. table_e3.py reuses collect,
cell, ms and write from here.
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

# only the runs with a victim period of 10 ms and 1 ms of work per cycle, 180 s long, go into the tables
T_US, C_US = 10000, 1000
PROFILES = ["s0", "s1", "s2"]
# hog_rt is the s2_hog_rt tag of meta.txt: max (hog group at 'max'), root (hog in the root cgroup), max-vnb (vr without its own
# budget, in the root queue with the hog), parent-<Q>/<P>-vnb-vshared (vr and hog share a finite parent)
# (label, victim, hogs, hog_rt as written in the cell key)
MAIN_ROWS = [("\\texttt{vr}, no hog", "vr", 0, "max"),
             ("\\texttt{vr}, hog in \\texttt{max}", "vr", 1, "max"),
             ("\\texttt{vr}, hog in root", "vr", 1, "root"),
             ("\\texttt{vr} no budget, \\texttt{max}", "vr", 1, "max-vnb"),
             ("\\texttt{vr} no budget, parent", "vr", 1, "parent-30000/100000-vnb-vshared"),
             ("\\texttt{vn}, no hog", "vn", 0, "max"),
             ("\\texttt{vn}, hog in \\texttt{max}", "vn", 1, "max")]


def med(values):
    values = [v for v in values if v is not None]
    return statistics.median(values) if values else None


def collect(root):
    """{(profile, victim, hogs, hog_rt): [per-boot dict]} for T_US / C_US."""
    out = {}
    for run, key in X.selected_runs(root):
        # the 11 fields of the cell, as built by summarize.parse_cell
        kernel, profile, victim, hogs, layout, hp, place, hrt, T, C, secs = key
        if T != T_US or C != C_US or secs != 180:
            continue  # the 10 s smoke runs are not data
        s = S.parse_summary(S.read(os.path.join(run, "summary.txt")))
        # CPU rate of the victim and of the hogs, in ms per second
        vrate, hrate = S.parse_share(run)
        # the numbers of one boot; the response times are in microseconds in summary.txt and in milliseconds here
        rec = {"stuck": bool(s.get("stuck")), "misses": s.get("misses"), "n": s.get("n"), "skipped": s.get("skipped"),
               "p99": s["resp_p99"] / 1000.0 if "resp_p99" in s else None,
               "max": s["resp_max"] / 1000.0 if "resp_max" in s else None, "victim": vrate, "hogs": hrate}
        out.setdefault((profile, victim, hogs, hrt), []).append(rec)
    return out


def ms(v):
    """milliseconds with 2 decimal places."""
    return "%.2f" % v


def cell(rs):
    if not rs:
        return "--"
    # 'starved' when the victim made no progress in any boot; 'mixed' when only some boots were stuck
    if all(r["stuck"] for r in rs):
        return "starved"
    ok = [r for r in rs if not r["stuck"] and r["p99"] is not None]
    if len(ok) != len(rs):
        return "mixed"
    return "%d / %s" % (round(med([r["misses"] for r in ok])), ms(med([r["p99"] for r in ok])))


def cell_max(rs):
    """cell() plus the response max (median of the per-boot maxima), for the E2 table; table_e3.py adds its own max."""
    c = cell(rs)
    if c in ("--", "starved", "mixed"):
        return c
    return "%s / %s" % (c, ms(med([r["max"] for r in rs if not r["stuck"] and r["max"] is not None])))


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(text)
    print("wrote", path)


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    root = args[0] if len(args) > 0 else "results/exp2"
    outdir = args[1] if len(args) > 1 else "tables"

    data = collect(root)
    # e2.tex: one row per case, one column per profile
    lines = ["\\begin{tabular}{lccc}", "\\hline", "Case & S0 & S1 & S2 \\\\", "\\hline"]
    for label, victim, hogs, hrt in MAIN_ROWS:
        cells = [cell_max(data.get((p, victim, hogs, hrt))) for p in PROFILES]
        lines.append("%s & %s \\\\" % (label, " & ".join(cells)))
    lines += ["\\hline", "\\end{tabular}", ""]
    write(os.path.join(outdir, "e2.tex"), "\n".join(lines))

    # e2_parent.tex: the cases where the hog group sits under a finite parent (hog_rt tag parent-<Q>/<P>), sorted by Q
    lines = ["\\begin{tabular}{llrrrrr}", "\\hline",
             "Victim & Parent & Rec. & Misses & p99 & V. CPU & H. CPU \\\\", "\\hline"]
    rows = []
    for d in (data,):
        for (profile, victim, hogs, hrt), rs in sorted(d.items()):
            if not hrt.startswith("parent-") or hrt.endswith("-vshared"):
                continue
            q, p = hrt[len("parent-"):].split("/")
            rows.append((int(q) // 1000, victim, rs, "%d/%d" % (int(q) // 1000, int(p) // 1000)))
    for q, victim, rs, label in sorted(rows, key=lambda r: (r[0], r[1])):
        ok = [r for r in rs if not r["stuck"] and r["p99"] is not None]
        if not ok:
            continue
        lines.append("\\texttt{%s} & %s & %d & %d & %s & %.0f & %.0f \\\\" % (
            victim, label, round(med([r["n"] for r in ok])), round(med([r["misses"] for r in ok])),
            ms(med([r["p99"] for r in ok])), med([r["victim"] for r in ok]), med([r["hogs"] for r in ok])))
    lines += ["\\hline", "\\end{tabular}", ""]
    write(os.path.join(outdir, "e2_parent.tex"), "\n".join(lines))


if __name__ == "__main__":
    main()
