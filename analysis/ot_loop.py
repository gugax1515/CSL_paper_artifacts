"""Read the per-release data of a run (ot-loop.csv) as a list of dicts, repairing the serial dump when needed.

The guest sends ot-loop.csv to the host as gzip + base64 on the serial console (ot-loop.csv.gz.b64 in the run folder). The guest kernel
can print a line on that console in the middle of the dump (seen on 3 Nov: "[  187.376335] Disabling IRQ #4", IRQ 4 is ttyS0),
which lands inside one base64 line and stops the decoding there, so the ot-loop.csv written by the run script ends early.
Repair: cut the "[ ddd.dddddd] ..." text from the line and join the next piece of that line. The raw folder is not modified.
Falls back to ot-loop.csv when there is no .b64 or the repair does not give a valid gzip stream.
"""
# Used by summarize_xlsx.py for its samples sheet. It needs the raw files of a run, which the artifact repository does not hold.
import base64
import csv
import gzip
import io
import os
import re

_KERNEL_MSG = re.compile(r"\[ *\d+\.\d+\].*$")


def _decode_b64(path):
    lines = open(path).read().replace("\r", "").split("\n")
    out, i = [], 0
    while i < len(lines):
        line = lines[i]
        m = _KERNEL_MSG.search(line)
        if m:
            line = line[:m.start()]
            if i + 1 < len(lines):
                line += lines[i + 1]
                i += 1
        out.append(line)
        i += 1
    return gzip.decompress(base64.b64decode("".join(out))).decode()


def rows(run):
    """Rows of <run>/ot-loop.csv as dicts of strings (the columns of the header)."""
    b64 = os.path.join(run, "ot-loop.csv.gz.b64")
    if os.path.exists(b64):
        try:
            return list(csv.DictReader(io.StringIO(_decode_b64(b64))))
        except Exception:
            pass  # not recoverable: use the csv the run script wrote
    path = os.path.join(run, "ot-loop.csv")
    if not os.path.exists(path):
        return []
    with open(path) as fh:
        return list(csv.DictReader(fh))
