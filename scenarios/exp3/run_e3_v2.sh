#!/bin/bash
# run_e3_v2.sh - E3b: the real-time hog inside a granted budget (Q, P) whose PERIOD IS SHORTER THAN THE VICTIM'S (T = 10 ms), so that under EDF
# the attacker's server has the earlier deadline and can run first. NEW file (14-11-2026); run_e3.sh and e3.sh are unchanged (their hashes
# are in the E3 run folders). Same chain: scenarios/exp1/run_matrix_v3.sh with EXP=exp3, results in results/exp3/ next to the E3 runs.
# The attacker's (Q, P) cannot be forwarded into the guest, so one copy of e3.sh is written per value with only the default of ATT_RT
# changed; here the names carry microseconds (e3_q<Q_us>p<P_us>.sh), because 1.5 ms is not a whole number of ms.
#
# Question: if the attacker runs first, does vr still meet its deadlines? Expectation (not a result): 0 misses; the response of vr grows by
# at most the attacker's Q (p99 and max up to about 1.1 ms + Q); the control is the no-hog cell of E3 (att-30000/100000, 0 hogs).
# Refuted if vr has any miss.
#
# Part E (S2, 180 s, BOOTS [5]; each runner is one matrix call with its own warm-up; estimates):
#   1.5/5 ms  (30 %)  vr and vn   the main case: the share of E3's 30/100 ms, with a period shorter than vr's        ~ 37 min
#   2.5/5 ms  (50 %)  vr          does the delay grow with Q?                                                         ~ 20 min
#   3.5/5 ms  (70 %)  vr          the largest burst at this period (20 % of vr + 70 % = 90 %, the root's limit)      ~ 20 min
#   0.6/2 ms  (30 %)  vr          an even shorter period (more replenishments; read with care in a QEMU guest)       ~ 20 min
#   about 1.6 h. DRY_RUN=1 prints the plans. SECONDS_RUN=10 BOOTS=1 is for a smoke test only.
# Before: sudo tools/host/host_state.sh --apply on dell-1 (reset at every reboot), host idle.
# usage: ./scenarios/exp3/run_e3_v2.sh E      nohup ./scenarios/exp3/run_e3_v2.sh E > /tmp/e3b.out 2>&1 &
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
MATRIX=$HERE/../exp1/run_matrix_v3.sh
BOOTS=${BOOTS:-5}
SECONDS_RUN=${SECONDS_RUN:-180}      # a shorter value is for smoke tests only
part=${1:?usage: run_e3_v2.sh <E>}
export EXP=exp3

cell() { echo "$1:$2:10000:1000:one:$3"; }     # cell <victim> <hogs> <profile>

make_runner() {   # make_runner <Q_us> <P_us>  -> writes e3_q<Q>p<P>.sh and prints its name
  local f=e3_q$1p$2.sh
  sed "s/^ATT_RT=\${ATT_RT:-30000 100000}\$/ATT_RT=\${ATT_RT:-$1 $2}/" "$HERE/e3.sh" > "$HERE/$f"
  grep -q "^ATT_RT=\${ATT_RT:-$1 $2}\$" "$HERE/$f" || { echo "could not set ATT_RT in $f" >&2; exit 1; }
  chmod +x "$HERE/$f"; echo "$f"
}

run_att() {   # run_att <label> <Q_us> <P_us> <cell ...>
  local label=$1 q=$2 p=$3 r; shift 3
  r=$(make_runner "$q" "$p") || exit 1
  echo "== part $label: runner $r (attacker $q/$p us), $SECONDS_RUN s, $BOOTS boots, $# cells"
  RUNNER=$r SECONDS_RUN=$SECONDS_RUN "$MATRIX" hcbs s2 "$BOOTS" "$@"
}

part_E() {
  run_att E15  1500 5000 "$(cell vr 1 s2)" "$(cell vn 1 s2)" || return 1
  run_att E25  2500 5000 "$(cell vr 1 s2)" || return 1
  run_att E35  3500 5000 "$(cell vr 1 s2)" || return 1
  run_att E06  600  2000 "$(cell vr 1 s2)"
}

case $part in
  E) part_E ;;
  *) echo "part must be E" >&2; exit 1 ;;
esac
