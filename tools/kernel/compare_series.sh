#!/bin/bash
# compare_series.sh: how close is the HCBS snapshot used in the paper to the v7 submission?
#
# The snapshot (commit b68e26104) and v7 (branch submission-261109-rt-cgroups) sit on different mainline bases, so a
# direct diff is full of unrelated kernel changes. The script takes each series' own diff against its own base, limited to
# kernel/, include/ and Documentation/, and compares the changed lines (whitespace collapsed, context ignored). It also
# compares the two "multi-cpu support" commits alone. It only reads git objects.
#
# Limits: a line-set comparison can miss moved code and does not say what the differing lines do. Patch 0002 is on neither side.
#
# usage: SRC=/path/to/HCBS-patch-clone ./compare_series.sh
# SRC must contain the commits below. v7 comes from:
#   git fetch origin submission-261109-rt-cgroups:refs/remotes/origin/submission-261109-rt-cgroups
# The snapshot is on no GitHub branch any more, so it must already be in SRC.
#
# Environment (defaults in brackets):
#   SRC        the clone to read                         [current directory]
#   PIN        our snapshot                              [b68e26104]
#   PIN_BASE   its mainline base (Linux 7.3-rc2)         [df2908090cda]
#   V7         the v7 submission                         [origin/submission-261109-rt-cgroups]
#   V7_BASE    the mainline base of v7                   [614c23f16a89]
#   TWIN_V7    v7's "sched/rt: Introduce multi-cpu support"  [21b29c69c179]
set -eu
SRC=${SRC:-.}
PIN=${PIN:-b68e26104}
PIN_BASE=${PIN_BASE:-df2908090cda}
V7=${V7:-origin/submission-261109-rt-cgroups}
V7_BASE=${V7_BASE:-614c23f16a89}
TWIN_V7=${TWIN_V7:-21b29c69c179}
PATHS=(kernel include Documentation)

cd "$SRC"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT

lines() {   # lines <diff args...>: the added and removed lines, whitespace collapsed, sorted
  git "$@" | grep -E '^[+-][^+-]' | sed 's/[[:space:]]\+/ /g' | sort
}

lines diff -U0 "$PIN_BASE" "$PIN" -- "${PATHS[@]}" > "$tmp/pin.txt"
lines diff -U0 "$V7_BASE" "$V7" -- "${PATHS[@]}" > "$tmp/v7.txt"
echo "whole series ($PIN_BASE..$PIN against $V7_BASE..$V7, paths: ${PATHS[*]})"
echo "  changed lines: snapshot $(wc -l < "$tmp/pin.txt"), v7 $(wc -l < "$tmp/v7.txt")"
echo "  identical in both: $(comm -12 "$tmp/pin.txt" "$tmp/v7.txt" | wc -l)"
echo "  only in snapshot:  $(comm -23 "$tmp/pin.txt" "$tmp/v7.txt" | wc -l)"
echo "  only in v7:        $(comm -13 "$tmp/pin.txt" "$tmp/v7.txt" | wc -l)"

lines show -U0 --format= "$PIN" > "$tmp/tp.txt"
lines show -U0 --format= "$TWIN_V7" > "$tmp/tv.txt"
echo "the two multi-cpu commits alone ($PIN against $TWIN_V7)"
echo "  identical in both: $(comm -12 "$tmp/tp.txt" "$tmp/tv.txt" | wc -l)"
echo "  only in snapshot:  $(comm -23 "$tmp/tp.txt" "$tmp/tv.txt" | wc -l)"
echo "  only in v7:        $(comm -13 "$tmp/tp.txt" "$tmp/tv.txt" | wc -l)"
