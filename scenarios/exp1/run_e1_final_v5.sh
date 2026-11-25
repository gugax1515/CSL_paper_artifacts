#!/bin/bash
# run_e1_final_v5.sh - the E1 matrix that goes in the paper: 4, 8 and 16 hogs, all profiles, vn and vr, 180 s, 5 boots.
#
# NEW file; run_matrix_v3.sh and e1_v3.sh are used unchanged (their sha256 stay valid). Like run_e1_repeat_v4.sh it only calls
# run_matrix_v3.sh with SECONDS_RUN and a list of cells, so the run folders, logs and analysis scripts are the ones in use.
#
# Why this set (see docs/test_notes.md): 30 s runs did not reach the plateau of the miss rate at 8 hogs (557 to 1551 misses of
# 3000 between boots); at 180 s every boot of S0 is at 56 to 57% from the second 30 s window on. The 5 boots are kept to measure the
# spread between boots. T=10 ms, C=1 ms. The T=2 ms cells are not part of this set.
#
# Cells (victim:hogs:T_us:C_us:layout:profile), 28 in all, interleaved by the matrix script (profiles share the same session):
#   vn each 4, 8, 16 hogs x s0 s1 s2 s3       12   (each hog in its own cgroup: shows cpu.weight)
#   vr each 4, 8, 16 hogs x s0 s1 s2 s3       12
#   vn one  16 hogs      x s0 s1 s2 s3         4   (all hogs in one cgroup: shows the cpu.max throttle; s3 one was never run)
# Halves (about 3.8 h each with BOOTS=5, plus about 4 min of warm-up):
#   H1  vn 4/8/16 each x 4 profiles, vn 16 one for s0 and s1                 14 cells
#   H2  vr 4/8/16 each x 4 profiles, vn 16 one for s2 and s3                 14 cells
#   all  H1 then H2 in one call (about 7.6 h)
#
# usage: ./scenarios/exp1/run_e1_final_v5.sh <H1|H2|all>
#   BOOTS [5]   boots per cell        SECS [180]   seconds per run        DRY_RUN=1   print the plan and the cells, run nothing
#   Run  sudo tools/host/host_state.sh --apply  first. The Dell must be idle for the whole time (run_matrix_v3.sh checks before every boot).
#   e.g.  DRY_RUN=1 ./scenarios/exp1/run_e1_final_v5.sh all
#         nohup ./scenarios/exp1/run_e1_final_v5.sh H1 > /tmp/e1h1.out 2>&1 &
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
MATRIX=$HERE/run_matrix_v3.sh
BOOTS=${BOOTS:-5}
SECS=${SECS:-180}
half=${1:?usage: run_e1_final_v5.sh <H1|H2|all>}
profiles=(s0 s1 s2 s3)

cells_h1=()
cells_h2=()
for p in "${profiles[@]}"; do
  for h in 4 8 16; do
    cells_h1+=("vn:$h:10000:1000:each:$p")
    cells_h2+=("vr:$h:10000:1000:each:$p")
  done
done
cells_h1+=("vn:16:10000:1000:one:s0" "vn:16:10000:1000:one:s1")
cells_h2+=("vn:16:10000:1000:one:s2" "vn:16:10000:1000:one:s3")

run_half() {   # run_half <label> <cell ...>
  local label=$1; shift
  echo "== half $label: ${SECS} s, $BOOTS boots, $# cells"
  SECONDS_RUN=$SECS "$MATRIX" vanilla s0 "$BOOTS" "$@"   # kernel and profile on the command line are the defaults; every cell names its own profile
}

case $half in
  H1)  run_half H1 "${cells_h1[@]}" ;;
  H2)  run_half H2 "${cells_h2[@]}" ;;
  all) run_half H1 "${cells_h1[@]}" && run_half H2 "${cells_h2[@]}" ;;
  *)   echo "half must be H1, H2 or all" >&2; exit 1 ;;
esac
