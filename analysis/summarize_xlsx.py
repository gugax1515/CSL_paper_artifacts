#!/usr/bin/env python3
"""One Excel workbook from the run folders of an experiment: the same cells as summarize.py, written as numbers (not text) so
the table can be sorted and charted.

usage: python3 analysis/summarize_xlsx.py [results/exp1] [out.xlsx]     (out.xlsx defaults to <results folder>/summary.xlsx)

Needs openpyxl (a user install, so do not run it with -I). summarize.py is loaded by path from this folder and is not changed;
ot_loop.py is imported from this folder. A run folder is one boot of one cell, and the runs that are left out are the same as in
summarize.py: warm-up boots, runs whose hogs failed to start, runs whose vCPUs were not pinned and runs without a complete summary.

Sheets:
  cells    one row per cell. Each metric has five columns across the boots of the cell: _med, _min, _max, _std (sample standard
           deviation, n-1) and _std_pct (the _std as a percentage of the _med). Sorted by victim, period, work, run length,
           cgroups, hogs and profile (s0, s1, s2), so the same test under the three profiles is on adjacent rows.
  samples  mean, standard deviation and coefficient of variation of the wake-up and response times over every release of every
           boot of the cell, with no outlier removed. It needs the per-release data (ot-loop.csv), which the artifact repository
           does not hold: there the sheet has a row per cell with empty values.
  compare  one row per test (victim, T, C, run length, cgroups, hogs): the median of a few metrics for each profile side by side.
  left out the run folders that were not counted, with the reason.

Rows highlighted by hand in the file being replaced keep their fill (matched by the cell key, so they survive new columns or a
different row order), and the replaced file is copied to <out>.bak first. Other manual edits (extra rows, comments) are not
carried over. The run folders are never modified.
"""
import copy
import csv
import glob
import importlib.util
import os
import re
import shutil
import statistics
import sys

from openpyxl import Workbook, load_workbook
from openpyxl.styles import Font
from openpyxl.utils import get_column_letter

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("summarize", os.path.join(HERE, "summarize.py"))
S = importlib.util.module_from_spec(spec)
spec.loader.exec_module(S)
sys.path.insert(0, HERE)
import ot_loop

# The cell key: the settings that define one cell of the experiment (parse_cell of summarize.py gives them in this order).
KEY = ["kernel", "profile", "victim", "hogs", "cgroups", "hog_prio", "place", "hog_rt", "T_us", "C_us", "run_s"]
# (column name in the workbook, field of the parsed summary). The workbook adds _med, _min, _max, _std and _std_pct to each.
METRICS = [("n", "n"), ("misses", "misses"), ("skipped", "skipped"), ("watchdog", "watchdog_trips"),
           ("wake_p50_us", "wake_p50"), ("wake_p99_us", "wake_p99"), ("wake_max_us", "wake_max"),
           ("resp_p50_us", "resp_p50"), ("resp_p99_us", "resp_p99"), ("resp_max_us", "resp_max"),
           ("victim_ms_s", "victim_ms_s"), ("hogs_ms_s", "hogs_ms_s")]
# The metrics shown side by side per profile in the compare sheet.
COMPARE = ["victim_ms_s", "wake_p99_us", "resp_p99_us", "misses"]
# Row order of the profiles within a test.
PROFILE_ORDER = {"s0": 0, "s1": 1, "s2": 2, "s3": 3}


# Group the run folders of root (root/<victim>/<run>/) into cells, and list the ones that are left out with the reason.
def collect(root):
    warmups = set()
    for log in glob.glob(os.path.join(root, "matrix-*.log")):
        for line in S.read(log).splitlines():
            if line.startswith("warmup"):
                m = re.search(r"rc=\d+\s+(\S+)", line)
                if m:
                    warmups.add(os.path.basename(m.group(1)))
    cells, skipped = {}, []
    for summ in sorted(glob.glob(os.path.join(root, "*", "*", "summary.txt"))):
        run = os.path.dirname(summ)
        name = os.path.basename(run)
        if name in warmups:
            skipped.append((name, "warm-up"))
            continue
        text = S.read(summ)
        if "HOGS_FAILED" in text:
            skipped.append((name, "hogs failed to start"))
            continue
        s = S.parse_summary(text)
        if "resp_p99" not in s and not s.get("stuck"):
            skipped.append((name, "no complete summary"))
            continue
        if "PIN FAILED" in S.read(os.path.join(run, "host-run.txt")):
            skipped.append((name, "pinning failed"))
            continue
        s["victim_ms_s"], s["hogs_ms_s"] = S.parse_share(run)
        s["_run"] = run
        cells.setdefault(S.parse_cell(run), []).append(s)
    return cells, skipped


# Median, min, max and sample standard deviation (n-1) of the values across boots; the standard deviation is None for one boot.
def stats(values):
    values = [v for v in values if v is not None]
    if not values:
        return None, None, None, None
    sd = statistics.stdev(values) if len(values) > 1 else None
    return statistics.median(values), min(values), max(values), sd


# Sort order of the rows: the same test under the profiles is adjacent.
def sort_key(k):
    kernel, profile, victim, hogs, cg, hp, place, hrt, T, C, secs = k
    return (victim, T, C, secs, cg, hogs, PROFILE_ORDER.get(profile, 9), kernel)


# Rows highlighted by hand in the file about to be replaced (read before it is overwritten).
def read_row_fills(path, sheet):
    """{key tuple: fill} for the rows of `sheet` in an existing workbook whose first cell has a fill (a row highlighted by hand)."""
    fills = {}
    if not os.path.exists(path):
        return fills
    try:
        old = load_workbook(path)
    except Exception:
        return fills
    if sheet not in old.sheetnames:
        return fills
    ws = old[sheet]
    names = [c.value for c in ws[1]]
    if not all(k in names for k in KEY):
        return fills
    idx = [names.index(k) + 1 for k in KEY]
    for r in range(2, ws.max_row + 1):
        first = ws.cell(row=r, column=1)
        if first.fill is not None and first.fill.fill_type:
            fills[tuple(ws.cell(row=r, column=i).value for i in idx)] = copy.copy(first.fill)
    return fills


# Put the highlighted rows of the previous file back on the new sheet.
def apply_row_fills(ws, fills):
    """Colour the rows of `ws` whose key had a fill in the previous file (the key is the first len(KEY) columns)."""
    if not fills:
        return
    for r in range(2, ws.max_row + 1):
        fill = fills.get(tuple(ws.cell(row=r, column=i).value for i in range(1, len(KEY) + 1)))
        if fill is not None:
            for c in range(1, ws.max_column + 1):
                ws.cell(row=r, column=c).fill = copy.copy(fill)


# Bold header, fixed column width, frozen first row and a filter on every sheet.
def style_sheet(ws, ncols):
    for c in range(1, ncols + 1):
        ws.cell(row=1, column=c).font = Font(bold=True)
        ws.column_dimensions[get_column_letter(c)].width = 13
    ws.freeze_panes = "A2"
    ws.auto_filter.ref = ws.dimensions


# Build the four sheets (cells, samples, compare, left out) and save the workbook.
def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    root = args[0] if args else "results/exp1"
    out = args[1] if len(args) > 1 else os.path.join(root, "summary.xlsx")
    cells, skipped = collect(root)
    previous = {name: read_row_fills(out, name) for name in ("cells", "samples")}   # rows highlighted by hand in the file about to be replaced

    wb = Workbook()
    ws = wb.active
    ws.title = "cells"
    header = KEY + ["boots", "stuck"]
    for col, _ in METRICS:
        header += [col + "_med", col + "_min", col + "_max", col + "_std", col + "_std_pct"]
    ws.append(header)
    table = {}
    for key in sorted(cells, key=sort_key):
        runs = cells[key]
        stuck = sum(1 for r in runs if r.get("stuck"))
        row = list(key) + [len(runs), stuck]
        med = {}
        for col, field in METRICS:
            m, lo, hi, sd = stats([r.get(field) for r in runs])
            row += [m, lo, hi, sd, (100.0 * sd / m) if sd is not None and m else None]
            med[col] = m
        ws.append(row)
        table[key] = (len(runs), stuck, med)
    style_sheet(ws, len(header))

    # samples: mean, std and CV over every release of every boot of the cell (no outlier removed), plus the CV of the per-boot means
    wsamp = wb.create_sheet("samples")
    shdr = KEY + ["boots", "n_samples"]
    for col in ("wake", "resp"):
        shdr += [col + "_mean_us"] + ([col + "_std_us"] if col == "wake" else []) + [col + "_cv", col + "_cv_btwn_boots"]  # resp std = wake std (response = wake + fixed work), so it is not written
    wsamp.append(shdr)
    for key in sorted(cells, key=sort_key):
        per = {"wake_us": [], "resp_us": []}
        boot_means = {"wake_us": [], "resp_us": []}
        for r in cells[key]:
            rows = ot_loop.rows(r["_run"])  # repairs a damaged serial dump in memory
            if not rows:
                continue
            for f in per:
                vals = [float(x[f]) for x in rows if x.get(f) not in (None, "")]
                if vals:
                    per[f] += vals
                    boot_means[f].append(statistics.fmean(vals))
        row = list(key) + [len(cells[key]), len(per["wake_us"])]
        for f in ("wake_us", "resp_us"):
            v = per[f]
            if len(v) > 1:
                m, sd = statistics.fmean(v), statistics.stdev(v)
                bm = boot_means[f]
                bcv = statistics.stdev(bm) / statistics.fmean(bm) if len(bm) > 1 and statistics.fmean(bm) else None
                row += [m] + ([sd] if f == "wake_us" else []) + [sd / m if m else None, bcv]
            else:
                row += [None] * (4 if f == "wake_us" else 3)
        wsamp.append(row)
    style_sheet(wsamp, len(shdr))

    # compare: one row per test, the profiles side by side
    wc = wb.create_sheet("compare")
    tests = {}
    for key, val in table.items():
        kernel, profile, victim, hogs, cg, hp, place, hrt, T, C, secs = key
        tests.setdefault((victim, T, C, secs, cg, hogs, hp, place, hrt), {})[profile] = (kernel, val)
    profiles = sorted({p for t in tests.values() for p in t}, key=lambda p: PROFILE_ORDER.get(p, 9))
    hdr = ["victim", "T_us", "C_us", "run_s", "cgroups", "hogs"]
    for m in COMPARE:
        for p in profiles:
            hdr.append("%s %s" % (m, p))
    for p in profiles:
        hdr.append("boots %s" % p)
    wc.append(hdr)
    for tk in sorted(tests, key=lambda t: (t[0], t[1], t[2], t[3], t[4], t[5])):
        row = list(tk[:6])
        for m in COMPARE:
            for p in profiles:
                e = tests[tk].get(p)
                row.append(e[1][2].get(m) if e else None)
        for p in profiles:
            e = tests[tk].get(p)
            row.append(e[1][0] if e else None)
        wc.append(row)
    style_sheet(wc, len(hdr))

    wl = wb.create_sheet("left out")
    wl.append(["run folder", "reason"])
    for name, why in skipped:
        wl.append([name, why])
    style_sheet(wl, 2)
    wl.column_dimensions["A"].width = 60

    for name, fills in previous.items():
        apply_row_fills(wb[name], fills)
    if os.path.exists(out):
        shutil.copyfile(out, out + ".bak")      # the file being replaced, in case something by hand is not carried over
    wb.save(out)
    print("%s: %d cells, %d runs, %d left out" % (out, len(cells), sum(len(v) for v in cells.values()), len(skipped)))


if __name__ == "__main__":
    main()
