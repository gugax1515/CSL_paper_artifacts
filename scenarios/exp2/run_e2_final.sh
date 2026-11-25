#!/bin/bash
# run_e2_final.sh - the E2 set for the paper: a real-time hog (FIFO 99, no finite budget) on the victim's CPU, profiles S0, S1 and S2.
# S3 is not run: in the smoke test S2 and S3 gave the same result for vr (0 misses, resp p99 1.043 and 1.047 ms), and S1's cpu.weight
# and cpu.max only act on ordinary tasks, while the hog is real-time.
#
# NEW file. It only calls scenarios/exp1/run_matrix_v3.sh (unchanged) with EXP=exp2 RUNNER=e2.sh, so the launcher, the host checks and
# the run folders are the ones of E1; results go to results/exp2/. Cell = victim:hogs:T_us:C_us:layout:profile; the profile picks the
# kernel (s0 and s1 vanilla, s2 and s3 hcbs).
#
# Parts (each is one matrix call, with its own warm-up boot):
#   A  vr, 0 and 1 hogs, S0 and S1, 180 s  the victim is expected to be starved (STUCK after 180 s + GRACE 10 s); 0 hogs is the control   ~67 min
#   B  vr, 0 and 1 hogs, S2, 180 s         the victim has a budget; 0 hogs is the control, to see whether the hog changes anything       ~33 min
#   C  vn, 0 and 1 hogs, S0 to S2, 180 s   the ordinary victim: what it keeps while an RT hog runs (the limit of the design)            ~100 min
#   D  vr, 1 hog in the ROOT cgroup, S2, 180 s, 3 boots  control: a 'max' group under the root should behave like the root queue         ~10 min
#   Every part runs 180 s per boot, like E1 (a STUCK cell costs the same, 180 s + GRACE, before it is recorded)
#   all = A, B, C, D in order (about 3.5 h)
# BOOTS [5] applies to A, B and C; D uses 3. DRY_RUN=1 prints the plans, runs nothing.
# Run  sudo tools/host/host_state.sh --apply  first (and on dell-2 SMT off, turbo off: see docs). The host must be idle.
#
# usage: ./scenarios/exp2/run_e2_final.sh <A|B|C|D|all>
#   e.g. DRY_RUN=1 ./scenarios/exp2/run_e2_final.sh all
#        nohup ./scenarios/exp2/run_e2_final.sh all > /tmp/e2all.out 2>&1 &
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
MATRIX=$HERE/../exp1/run_matrix_v3.sh
BOOTS=${BOOTS:-5}
part=${1:?usage: run_e2_final.sh <A|B|C|D|all>}
export EXP=exp2 RUNNER=e2.sh

cell() { echo "$1:$2:10000:1000:one:$3"; }     # cell <victim> <hogs> <profile>

run_part() {   # run_part <label> <seconds> <boots> <kernel> <profile> <cell ...>
  local label=$1 secs=$2 boots=$3 kernel=$4 profile=$5; shift 5
  echo "== part $label: ${secs} s, $boots boots, $# cells"
  SECONDS_RUN=$secs "$MATRIX" "$kernel" "$profile" "$boots" "$@"
}

part_A() { run_part A 180 "$BOOTS" vanilla s0 "$(cell vr 0 s0)" "$(cell vr 1 s0)" "$(cell vr 0 s1)" "$(cell vr 1 s1)"; }
part_B() { run_part B 180 "$BOOTS" hcbs s2 "$(cell vr 0 s2)" "$(cell vr 1 s2)"; }
part_C() { run_part C 180 "$BOOTS" vanilla s0 "$(cell vn 0 s0)" "$(cell vn 1 s0)" "$(cell vn 0 s1)" "$(cell vn 1 s1)" \
                                              "$(cell vn 0 s2)" "$(cell vn 1 s2)"; }
part_D() ( export RUNNER=e2_root.sh; run_part D 180 3 hcbs s2 "$(cell vr 1 s2)" )      # e2_root.sh = e2.sh with the hog in the root cgroup

case $part in
  A) part_A ;;
  B) part_B ;;
  C) part_C ;;
  D) part_D ;;
  all) part_A && part_B && part_C && part_D ;;
  *) echo "part must be A, B, C, D or all" >&2; exit 1 ;;
esac
