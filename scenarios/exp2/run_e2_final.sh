#!/bin/bash
# run_e2_final.sh: the main E2 set: a real-time hog (FIFO 99, no finite budget) on the victim's CPU, profiles S0, S1 and S2.
# Called by run_e2_v2.sh for parts A to D.
# S3 is not run: in the smoke test S2 and S3 gave the same result for vr (0 misses, response p99 1.043 and 1.047 ms), and S1's
# cpu.weight and cpu.max act only on ordinary tasks, while the hog is real-time.
#
# It only calls scenarios/exp1/run_matrix_v3.sh with EXP=exp2 RUNNER=e2.sh. A cell is victim:hogs:T_us:C_us:layout:profile and
# the profile picks the kernel (s0 and s1 vanilla, s2 and s3 hcbs). Results go to results/exp2/.
#
# Parts (each is one matrix call with its own warm-up boot, 180 s per boot):
#   A  vr, 0 and 1 hogs, S0 and S1   the victim is expected to be starved (STUCK after 180 s + GRACE); 0 hogs is the control   ~67 min
#   B  vr, 0 and 1 hogs, S2          the victim has a budget; 0 hogs is the control                                          ~33 min
#   C  vn, 0 and 1 hogs, S0 to S2    the ordinary victim: what it keeps while an RT hog runs                                 ~100 min
#   D  vr, 1 hog in the ROOT cgroup, S2, 3 boots   control: a 'max' group under the root should behave like the root queue
#      (runner e2_root.sh)                                                                                                    ~10 min
#   all = A, B, C, D in order (about 3.5 h). BOOTS [5] applies to A, B and C; D uses 3. DRY_RUN=1 prints the plans, runs nothing.
# Before: sudo tools/host/host_state.sh --apply, and the host idle.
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
