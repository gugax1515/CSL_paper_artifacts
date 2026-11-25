#!/bin/bash
# run_e2_parent.sh - E2 variant: the unbudgeted RT hog (FIFO 99, group left at 'max') sits under a group with a FINITE budget (kp).
#
# NEW file. Calls scenarios/exp1/run_matrix_v3.sh with EXP=exp2 and a runner per parent size (the placement is chosen by the runner
# file because run_vm_v3.sh does not forward other variables into the guest). Profile S2 only (cpu.rt.max), 180 s, BOOTS [5].
# Question: a bypass that leaves the hog without a budget of its own lands under a restrictive ancestor; is the damage bounded by that
# ancestor's budget? A 'max' group runs on the budget of its nearest finite ancestor.
#   P30  kp = 30 ms / 100 ms:  vr:1 and vn:1                       (2 cells)   ~35 min
#   P80  kp = 80 ms / 100 ms:  vn:1 only (with vr the victim's 20 % plus 80 % exceeds the root's 90 % and the write is refused)   ~17 min
#   all  P30 then P80 (~52 min)
# usage: ./scenarios/exp2/run_e2_parent.sh <P30|P80|all>      DRY_RUN=1 prints the plans
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
MATRIX=$HERE/../exp1/run_matrix_v3.sh
BOOTS=${BOOTS:-5}
part=${1:?usage: run_e2_parent.sh <P30|P80|all>}
export EXP=exp2

cell() { echo "$1:$2:10000:1000:one:$3"; }     # cell <victim> <hogs> <profile>

run_part() {   # run_part <label> <runner> <cell ...>
  local label=$1 runner=$2; shift 2
  echo "== part $label: runner $runner, 180 s, $BOOTS boots, $# cells"
  RUNNER=$runner SECONDS_RUN=180 "$MATRIX" hcbs s2 "$BOOTS" "$@"
}

case $part in
  P30) run_part P30 e2_par30.sh "$(cell vr 1 s2)" "$(cell vn 1 s2)" ;;
  P80) run_part P80 e2_par80.sh "$(cell vn 1 s2)" ;;
  all) run_part P30 e2_par30.sh "$(cell vr 1 s2)" "$(cell vn 1 s2)" && run_part P80 e2_par80.sh "$(cell vn 1 s2)" ;;
  *) echo "part must be P30, P80 or all" >&2; exit 1 ;;
esac
