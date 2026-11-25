#!/bin/bash
# run_e3.sh - the E3 set for the paper: a real-time hog (FIFO 99) INSIDE a granted budget (Q, P) on the victim's CPU. NEW file (10-11-2026).
# Same launcher chain as E2: scenarios/exp1/run_matrix_v3.sh with EXP=exp3, so results go to results/exp3/ and the host checks are those of E1.
# The runner is scenarios/exp3/e3.sh, but the attacker's (Q, P) cannot be forwarded into the guest (run_vm_v3.sh forwards a fixed list), so
# this script writes one copy of e3.sh per value, with only the default of ATT_RT changed (e3_q<Q>p<P>.sh, Q and P in ms), the way
# e2_par30.sh and e2_par80.sh were made. The copies are written when the script starts; their hashes end up in each run folder.
#
# Parts (each part is one matrix call per runner, each with its own warm-up boot; 180 s per run, BOOTS [5]; estimates, a STUCK run costs 190 s):
#   Q   attacker budget sweep on S2, P = 100 ms: Q = 10, 30, 50, 70 ms; cells vr:1 and vn:1 (the 30 ms runner also has vr:0 and vn:0 as controls)
#       Q = 70 is the largest the root admits next to the vr budget of 20 % (90 % in total).                     ~ 4 x 37 min + 2 x 37 = 3.7 h
#   P   attacker period sweep at 30 %: 3/10 ms and 300/1000 ms (the 30/100 ms point is in Q); cells vr:1 and vn:1                   ~ 2 x 37 = 1.2 h
#   S   the same intent on vanilla (S1): cpu.max 30/100 on the attacker group (does not act on a FIFO task); cells vr:1, vn:1        ~ 37 min
#   all Q P S (about 5.5 h). DRY_RUN=1 prints the plans.
# Expectation (not a result): on S2 the hog stays at or below Q/P, vr has no misses; on S1 the hog is not bounded, the victim is starved.
# Before: sudo tools/host/host_state.sh --apply on dell-1 (reset at every reboot), host idle.
# usage: ./scenarios/exp3/run_e3.sh <Q|P|S|all>      nohup ./scenarios/exp3/run_e3.sh all > /tmp/e3.out 2>&1 &
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
MATRIX=$HERE/../exp1/run_matrix_v3.sh
BOOTS=${BOOTS:-5}
SECONDS_RUN=${SECONDS_RUN:-180}      # a shorter value is for smoke tests only
part=${1:?usage: run_e3.sh <Q|P|S|all>}
export EXP=exp3

cell() { echo "$1:$2:10000:1000:one:$3"; }     # cell <victim> <hogs> <profile>

make_runner() {   # make_runner <Q_ms> <P_ms>  -> writes e3_q<Q>p<P>.sh and prints its name
  local f=e3_q$1p$2.sh
  sed "s/^ATT_RT=\${ATT_RT:-30000 100000}\$/ATT_RT=\${ATT_RT:-$(($1 * 1000)) $(($2 * 1000))}/" "$HERE/e3.sh" > "$HERE/$f"
  grep -q "^ATT_RT=\${ATT_RT:-$(($1 * 1000)) $(($2 * 1000))}\$" "$HERE/$f" || { echo "could not set ATT_RT in $f" >&2; exit 1; }
  chmod +x "$HERE/$f"; echo "$f"
}

run_att() {   # run_att <label> <Q_ms> <P_ms> <kernel> <profile> <cell ...>
  local label=$1 q=$2 p=$3 kernel=$4 profile=$5 r; shift 5
  r=$(make_runner "$q" "$p") || exit 1
  echo "== part $label: runner $r (attacker $q/$p ms), $SECONDS_RUN s, $BOOTS boots, $# cells"
  RUNNER=$r SECONDS_RUN=$SECONDS_RUN "$MATRIX" "$kernel" "$profile" "$BOOTS" "$@"
}

part_Q() {
  run_att Q10 10 100 hcbs s2 "$(cell vr 1 s2)" "$(cell vn 1 s2)" || return 1
  run_att Q30 30 100 hcbs s2 "$(cell vr 0 s2)" "$(cell vn 0 s2)" "$(cell vr 1 s2)" "$(cell vn 1 s2)" || return 1
  run_att Q50 50 100 hcbs s2 "$(cell vr 1 s2)" "$(cell vn 1 s2)" || return 1
  run_att Q70 70 100 hcbs s2 "$(cell vr 1 s2)" "$(cell vn 1 s2)"
}
part_P() {
  run_att P10   3  10  hcbs s2 "$(cell vr 1 s2)" "$(cell vn 1 s2)" || return 1
  run_att P1000 300 1000 hcbs s2 "$(cell vr 1 s2)" "$(cell vn 1 s2)"
}
part_S() { run_att S30 30 100 vanilla s1 "$(cell vr 1 s1)" "$(cell vn 1 s1)"; }

case $part in
  Q) part_Q ;;
  P) part_P ;;
  S) part_S ;;
  all) part_Q && part_P && part_S ;;
  *) echo "part must be Q, P, S or all" >&2; exit 1 ;;
esac
