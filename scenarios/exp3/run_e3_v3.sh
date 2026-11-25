#!/bin/bash
# run_e3_v3.sh - E4 and E3 on two CPUs. NEW file (15-11-2026); run_e3.sh, run_e3_v2.sh and e3.sh are unchanged (their hashes are in the
# E3 and E3b run folders). Same chain: scenarios/exp1/run_matrix_v3.sh with EXP=exp3, results in results/exp3/ next to the other E3 runs.
#
# Part F (E4, fan-out): the 30/100 ms attacker of E3 with 4 and 8 hogs in the one group, on the victim's CPU.
#   Question: is the limit per group or per hog? Expectation (not a result): the group total stays at about Q/P = 300 ms/s; vr has no
#   misses; vn as in E3 at 30/100 ms (1800 misses, p99 about 31 ms). Refuted if the group takes more than Q/P or vr misses.
#   Runner: e3_q30000p100000.sh = e3.sh with ATT_RT 30000 100000 (written here with sed, as in run_e3_v2.sh), cells vr:4 vn:4 vr:8 vn:8.
#   About 75 min (4 cells, 5 boots, 180 s).
# Part M (E3 on two CPUs, m = 2): the 30/100 ms group spread over CPUs 1 and 2, two hogs (one per CPU), the victim on CPU 2.
#   Question: is the cap Q/P on each CPU, so 2 Q/P in total? Expectation (not a result): the two hogs together take about 600 ms/s,
#   vr has no misses, vn as in E3 at 30/100 ms. Runner: e3_m2.sh (a copy of e3.sh, see its header), cells vr:2 vn:2.
#   About 40 min.
# Both: S2, 180 s, BOOTS [5], one matrix call with its own warm-up per runner. DRY_RUN=1 prints the plans.
#   SECONDS_RUN=10 BOOTS=1 is for a smoke test only (its folders have to be deleted before the real run: pattern *-<date>-*).
# Before: sudo tools/host/host_state.sh --apply on dell-1 (reset at every reboot), host idle.
# usage: ./scenarios/exp3/run_e3_v3.sh F|M|all      nohup ./scenarios/exp3/run_e3_v3.sh all > /tmp/e4.out 2>&1 &
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
MATRIX=$HERE/../exp1/run_matrix_v3.sh
BOOTS=${BOOTS:-5}
SECONDS_RUN=${SECONDS_RUN:-180}      # a shorter value is for smoke tests only
part=${1:?usage: run_e3_v3.sh <F|M|all>}
export EXP=exp3

cell() { echo "$1:$2:10000:1000:one:$3"; }     # cell <victim> <hogs> <profile>

make_runner() {   # make_runner <Q_us> <P_us>  -> writes e3_q<Q>p<P>.sh (same file as run_e3_v2.sh would write) and prints its name
  local f=e3_q$1p$2.sh
  sed "s/^ATT_RT=\${ATT_RT:-30000 100000}\$/ATT_RT=\${ATT_RT:-$1 $2}/" "$HERE/e3.sh" > "$HERE/$f"
  grep -q "^ATT_RT=\${ATT_RT:-$1 $2}\$" "$HERE/$f" || { echo "could not set ATT_RT in $f" >&2; exit 1; }
  chmod +x "$HERE/$f"; echo "$f"
}

run_with() {   # run_with <label> <runner> <cell ...>
  local label=$1 r=$2; shift 2
  echo "== part $label: runner $r, $SECONDS_RUN s, $BOOTS boots, $# cells"
  RUNNER=$r SECONDS_RUN=$SECONDS_RUN "$MATRIX" hcbs s2 "$BOOTS" "$@"
}

part_F() {
  local r; r=$(make_runner 30000 100000) || exit 1
  run_with F "$r" "$(cell vr 4 s2)" "$(cell vn 4 s2)" "$(cell vr 8 s2)" "$(cell vn 8 s2)"
}

part_M() {
  [ -x "$HERE/e3_m2.sh" ] || { echo "e3_m2.sh is missing" >&2; exit 1; }
  run_with M e3_m2.sh "$(cell vr 2 s2)" "$(cell vn 2 s2)"
}

case $part in
  F) part_F ;;
  M) part_M ;;
  all) part_F && part_M ;;
  *) echo "part must be F, M or all" >&2; exit 1 ;;
esac
