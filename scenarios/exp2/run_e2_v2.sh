#!/bin/bash
# run_e2_v2.sh - the full E2 rerun on dell-1 (10-11-2026), after the first E2 runs (dell-2, before its BIOS was aligned) were moved to
# results/old/e2-before-bios-alignment/. NEW file; run_e2_final.sh and run_e2_parent.sh are unchanged and are called for the parts that repeat.
#
# Parts (all profile S2 unless said, 180 s, BOOTS [5]; sizes are estimates from the first run, STUCK cells cost 180 s + GRACE):
#   A B C D   the first E2 set, unchanged (run_e2_final.sh): A vr S0/S1 (~67 min), B vr S2 (~33), C vn S0-S2 (~100), D vr hog in root, 3 boots (~10)
#   P         hog under a finite parent (run_e2_parent.sh all): vr and vn under kp 30/100, vn under kp 80/100 (~52 min)
#   N         NEW. vr WITHOUT its own budget, hog in a max group under the root: both in the root queue (runner e2_vrnb.sh)      ~17 min
#   K         NEW. vr WITHOUT its own budget and the hog in the same finite parent kp 30/100 (runner e2_vrkp.sh)                ~17 min
#   all       A B C D P N K in order (about 5 h)
# N and K are the controls for "the protection comes from the victim's own (Q, P)". Expectation (not a result): vr starved in both.
# The cell key tag of N is max-vnb and of K parent-30/100-vnb-vshared, so the analysis (hog_rt column) keeps them apart from the B cell.
# Before: sudo tools/host/host_state.sh --apply on dell-1 (reset at every reboot), host idle (no build, no apt, no web server).
# usage: ./scenarios/exp2/run_e2_v2.sh <A|B|C|D|P|N|K|all>      DRY_RUN=1 prints the plans
#        nohup ./scenarios/exp2/run_e2_v2.sh all > /tmp/e2v2.out 2>&1 &
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
MATRIX=$HERE/../exp1/run_matrix_v3.sh
BOOTS=${BOOTS:-5}
part=${1:?usage: run_e2_v2.sh <A|B|C|D|P|N|K|all>}
export EXP=exp2

cell() { echo "$1:$2:10000:1000:one:$3"; }

run_new() {   # run_new <label> <runner>
  echo "== part $1: runner $2, vr, 1 hog, S2, 180 s, $BOOTS boots"
  RUNNER=$2 SECONDS_RUN=180 "$MATRIX" hcbs s2 "$BOOTS" "$(cell vr 1 s2)"
}

case $part in
  A|B|C|D) "$HERE/run_e2_final.sh" "$part" ;;
  P) "$HERE/run_e2_parent.sh" all ;;
  N) run_new N e2_vrnb.sh ;;
  K) run_new K e2_vrkp.sh ;;
  all) for p in A B C D P N K; do "$0" "$p" || exit 1; done ;;
  *) echo "part must be A, B, C, D, P, N, K or all" >&2; exit 1 ;;
esac
