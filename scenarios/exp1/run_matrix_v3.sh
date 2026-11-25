#!/bin/bash
# run_matrix_v3.sh - run cells several times, in shuffled order, with host checks before every boot.
#
# VERSION 3 of run_matrix_v2.sh (kept unchanged). ADDED: it launches run_vm_v3.sh, and profile s3 (S2 and S1 together) maps to the hcbs
# kernel like s2. Nothing else changes.
#
# run_matrix_v2.sh, quoted:
#
# VERSION 2 of run_matrix.sh, built on top of it. run_matrix.sh is kept unchanged (it ran the S0 matrices of 25-26 Oct 2026).
#
# ADDED compared to run_matrix.sh:
#   1. The profile can be a field of the cell (the 6th: vn:8:10000:1000:each:s1), and the kernel follows it (s2 = hcbs,
#      s0 and s1 = vanilla), so one matrix can interleave the profiles (drift then cannot favour one of them).
#      Without a profile in the cell, the kernel and profile of the command line are used, as before.
#   2. It launches run_vm_v2.sh, and takes EXP (default exp1) for the result and log folder; RUNNER (read by run_vm_v2.sh)
#      is passed through, so the same file runs any experiment script.
#   3. The dry-run line also shows the kernel/profile each cell would run on.
# UNCHANGED: the cell fields victim:hogs:period_us:work_us[:layout], CELLS_FILE, HOGS_LIST, CGROUPS_LIST, the shuffled
# rounds and the seed, the warm-up boot, the host checks with retries, the gap between boots and the log format.
#
# usage: ./run_matrix_v2.sh <vanilla|hcbs> <s0|s1|s2> <boots> [cell ...]
#   cell = <victim>:<hogs>:<period_us>:<work_us>[:<layout>[:<profile>]]
#          e.g. vr:8:10000:1000   vn:8:10000:1000:each   vn:8:10000:1000:each:s1   vn:8:10000:1000:each:s2
#   layout one (all hogs in one cgroup, default) | each (every hog in its own cgroup); profile s0|s1|s2 (default: the one
#   on the command line; the kernel follows the profile: s2 = hcbs, s0 and s1 = vanilla), so one matrix can interleave profiles.
#   default cells: victims vr,vn x hogs HOGS_LIST ["0 1 2 4 8"] x configurations (10000:1000 and 2000:200)  = 20 cells
#   (hogs 0 is the baseline: the same victim alone; the sweep 0,1,2,4,8 shows how the victim reacts to more hogs.
#    The 1 and 8 cells of the first S0 matrix exist already: HOGS_LIST="0 2 4" runs only the new ones.)
#   e.g.  ./run_matrix_v2.sh vanilla s0 10
#         CELLS_FILE=scenarios/exp1/cells-s0-overnight.txt ./run_matrix_v2.sh vanilla s0 10
#         HOGS_LIST="0 2 4" ./run_matrix_v2.sh vanilla s0 10
#         ./run_matrix_v2.sh vanilla s0 3 vn:1:10000:1000 vn:8:10000:1000
#
# Why shuffled rounds: slow drift (heat, background activity) is then spread over all the cells instead of
# biasing the one that happens to run last. The order, the seed and every run folder are written to
#   <csl-workshop>/results/<EXP>/matrix-<kernel>-<profile>-<timestamp>.log
# One warm-up boot (not part of the rounds, logged as such) is run first, because the first boot after a long
# idle period is a cold one.
#
# Checks before every boot (the matrix stops, and logs why, if one fails; FORCE=1 only warns):
#   no QEMU left from a previous run; host CPUs idle (< 3 % busy over 1 s); idle states deeper than C1E disabled
#   (host_state.sh --apply sets this, and a reboot of the Dell resets it); KSM not running.
# Environment: SECONDS_RUN [30], GAP [5, seconds between boots], SEED [random], DRY_RUN=1 (print, run nothing),
#   FORCE=1, and what run_vm_v2.sh reads (KBUILDS, VCPUS, MEM, ...).
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
RUN_VM=$ROOT/tools/qemu/run_vm_v3.sh
EXP=${EXP:-exp1}              # results/<EXP>/ and scenarios/<EXP>/; RUNNER (read by run_vm_v2.sh) is passed through

kernel=${1:?usage: run_matrix.sh <vanilla|hcbs> <s0|s1|s2> <boots> [cell ...]}
profile=${2:?profile s0|s1|s2}
boots=${3:?number of boots per cell}
shift 3
SECONDS_RUN=${SECONDS_RUN:-30}
HOGS_LIST=${HOGS_LIST:-0 1 2 4 8 12 16}   # number of hogs to run; 0 is the baseline (victim alone)
CGROUPS_LIST=${CGROUPS_LIST:-one}      # "one each" adds the one-cgroup-per-hog layout (only for 2 or more hogs)
GAP=${GAP:-5}
SEED=${SEED:-$((RANDOM * 32768 + RANDOM))}      # a number: round r uses RANDOM seeded with SEED+r
DRY_RUN=${DRY_RUN:-0}
FORCE=${FORCE:-0}

# Cells to run: those in CELLS_FILE (one per line, # for comments), or given on the command line, or else the default sweep.
if [ -n "${CELLS_FILE:-}" ]; then
  [ -f "$CELLS_FILE" ] || { echo "CELLS_FILE not found: $CELLS_FILE" >&2; exit 1; }
  mapfile -t cells < <(grep -v '^[[:space:]]*#' "$CELLS_FILE" | grep -v '^[[:space:]]*$')
elif [ $# -gt 0 ]; then                       # $# = arguments left after "shift 3"
  cells=("$@")
else
  cells=()
  for cfg in 10000:1000 2000:200; do        # victim configuration, period_us:work_us
    for v in vr vn; do                      # victim: RT control loop, ordinary periodic task
      for h in $HOGS_LIST; do               # number of hogs
        for cg in $CGROUPS_LIST; do         # hog layout: one cgroup, or one per hog
          # with 0 or 1 hog the two layouts are the same cell
          [ "$cg" = each ] && [ "$h" -lt 2 ] && continue
          cells+=("$v:$h:$cfg:$cg")         # e.g. vn:8:10000:1000:each
        done
      done
    done
  done
fi

log=$ROOT/results/$EXP/matrix-$kernel-$profile-$(date +%Y%m%d-%H%M%S).log
[ "$DRY_RUN" = 1 ] && log=/dev/null
mkdir -p "$ROOT/results/$EXP"
say() { echo "$*" | tee -a "$log"; }

# deterministic shuffle (Fisher-Yates) of the arguments into the array SHUFFLED; the same seed gives the same order.
# Not called inside $(...): bash reseeds RANDOM in a subshell.
shuffle() {
  local i j t
  RANDOM=$1; shift
  SHUFFLED=("$@")
  for ((i = ${#SHUFFLED[@]} - 1; i > 0; i--)); do j=$((RANDOM % (i + 1))); t=${SHUFFLED[i]}; SHUFFLED[i]=${SHUFFLED[j]}; SHUFFLED[j]=$t; done
}

# CPU busy percentage of the whole host over one second
host_busy() {
  awk '/^cpu /{print $2+$3+$4+$6+$7+$8, $2+$3+$4+$5+$6+$7+$8}' /proc/stat > /tmp/.hb.$$
  sleep 1
  awk -v f=/tmp/.hb.$$ 'BEGIN{getline l < f; split(l, a, " ")} /^cpu /{b=$2+$3+$4+$6+$7+$8; t=$2+$3+$4+$5+$6+$7+$8; printf "%.1f", 100*(b-a[1])/(t-a[2])}' /proc/stat
  rm -f /tmp/.hb.$$
}

precheck() {
  local bad="" s name busy
  pgrep -f qemu-system >/dev/null && bad="$bad qemu-still-running;"
  busy=$(host_busy); awk -v b="$busy" 'BEGIN{exit !(b > 3.0)}' && bad="$bad host-busy-${busy}%;"
  for s in /sys/devices/system/cpu/cpu*/cpuidle/state*; do
    [ -d "$s" ] || continue
    name=$(cat "$s/name")
    case $name in POLL|C1|C1E) ;; *) [ "$(cat "$s/disable")" = 1 ] || case "$bad" in *"idle-$name-enabled;"*) ;; *) bad="$bad idle-$name-enabled;" ;; esac ;; esac
  done
  [ "$(cat /sys/kernel/mm/ksm/run 2>/dev/null || echo 0)" = 1 ] && bad="$bad ksm-running;"
  echo "$bad"
}

# one boot: runone <label> <cell> | label = warmup, r1, r2, ...
# cell = victim:hogs:period_us:work_us[:layout[:profile]]
#   layout one|each [one]; profile s0|s1|s2 [the CLI profile; the kernel follows: s2 = hcbs, s0 and s1 = vanilla]
runone() {
  local label=$1 cell=$2 v h per work cg prof k out bad rc dir
  IFS=: read -r v h per work cg prof <<< "$cell"
  cg=${cg:-one}; prof=${prof:-$profile}
  case $prof in s2|s3) k=hcbs ;; *) k=vanilla ;; esac
  [ "$prof" = "$profile" ] && k=$kernel      # same profile as on the command line: the kernel given there
  if [ "$DRY_RUN" = 1 ]; then say "$label $cell  [dry run] $k/$prof HOG_CGROUPS=$cg PERIOD_US=$per WORK_US=$work SECONDS_RUN=$SECONDS_RUN $RUN_VM $v $h"; return 0; fi
  # a check can fail for a moment (something briefly busy on the host): retry for up to CHECK_RETRIES x 10 s before giving up
  local tries=0
  while :; do
    bad=$(precheck)
    [ -z "$bad" ] && break
    tries=$((tries + 1)); [ "$tries" -ge "${CHECK_RETRIES:-6}" ] && break
    sleep 10
  done
  [ "$tries" -gt 0 ] && [ -z "$bad" ] && say "$label $cell  (checks passed after $tries retries)"
  if [ -n "$bad" ]; then
    say "$label $cell  CHECK FAILED:$bad"
    [ "$FORCE" = 1 ] || { say "stopping (FORCE=1 to continue anyway)"; exit 1; }
  fi
  out=$(mktemp)
  # run the cell, with its victim, number of hogs, period and work, and the layout of the hogs (one cgroup or one per hog)
  HOG_CGROUPS=$cg PERIOD_US=$per WORK_US=$work SECONDS_RUN=$SECONDS_RUN \
    "$RUN_VM" "$k" "$prof" "$v" "$h" > "$out" 2>&1; rc=$?
  dir=$(sed -n 's/.*results in //p' "$out" | head -1)
  say "$label $cell  rc=$rc  $dir  $(grep -c 'WARNING\|PIN FAILED' "$out") warnings"
  grep 'WARNING\|PIN FAILED' "$out" | sed 's/^/    /' | tee -a "$log"
  rm -f "$out"
  sleep "$GAP"
}

per_boot=$((SECONDS_RUN + 10))      # measured: boot, compile, dump and poweroff add about 10 s to the run
say "matrix: kernel=$kernel profile=$profile boots=$boots cells=${#cells[@]} seconds_run=$SECONDS_RUN gap=$GAP seed=$SEED dry_run=$DRY_RUN"
say "estimated time: $(( (${#cells[@]} * boots + 1) * (per_boot + GAP) / 60 )) min   ($(date))"
say "cells: ${cells[*]}"

runone "warmup  " "${cells[0]}"
for r in $(seq 1 "$boots"); do
  shuffle $((SEED + r)) "${cells[@]}" # cell examples: vr:8:10000:1000, vn:8:10000:1000, vn:8:10000:1000:each, vn:8:10000:1000:each:s1
  say "--- round $r order: ${SHUFFLED[*]}"
  for c in "${SHUFFLED[@]}"; do runone "r$r" "$c"; done
done
say "done $(date)"
