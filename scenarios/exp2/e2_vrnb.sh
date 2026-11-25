#!/bin/sh
# e2_vrnb.sh = e2_v3.sh with S2_VICTIM_RT=none: vr is a max group under the root, no budget of its own; hog max under the root.

# ==================================================================================================================================
# QUICK GUIDE (added 10-11-2026; comments only, no code below was changed)
#
# What this script does, in one run (one QEMU guest boot):
#   1. read the settings (environment variables, defaults below);  2. check them;  3. build the cgroups;  4. apply the profile;
#   5. start N real-time hogs, then the victim (ot-loop);  6. wait for the victim, or declare it STUCK;  7. write the result files.
#
# The cgroup layouts it can build (kp = a group with a FINITE budget, written HOG_PARENT_RT; "max" = no budget of its own):
#
#   HOG_PLACE=max, VICTIM_PLACE=root          HOG_PLACE=parent, VICTIM_PLACE=root       HOG_PLACE=parent, VICTIM_PLACE=kp
#   (the main E2 case)                        (hog under a finite parent)               (victim and hog share the parent)
#
#   root (cpu.rt.max 90 %)                    root (90 %)                                root (90 %)
#   |-- victim   [own budget or max]          |-- victim   [own budget or max]           `-- kp  [finite]
#   `-- attacker  max   <- hog FIFO 99        `-- kp  [finite]                               |-- victim    max   (no budget)
#                                                 `-- attacker  max   <- hog FIFO 99         `-- attacker  max   <- hog FIFO 99
#
#   HOG_PLACE=root: no attacker group, the hog stays in the root cgroup (a control).
#
# Where each setting is used:  SECTION 1 settings -> SECTION 2 checks -> SECTION 3 functions -> SECTION 4 main sequence.
# ==================================================================================================================================
# e2_v3.sh - E2: real-time hogs (SCHED_FIFO 99) with no finite budget against the real-time victim vr, under S0, S1 and S2 (S3 is E1 only and is not accepted here).
#
# VERSION 3 (10-11-2026), e2.sh and e2_v2.sh are kept unchanged (their hashes are in the run folders of the first E2 runs). ADDED to v2:
# VICTIM_PLACE=kp puts the victim group INSIDE the group kp (HOG_PLACE=parent), next to the hog, so that victim and hog share one finite
# parent budget and the victim has none of its own (use S2_VICTIM_RT=none). With S2_VICTIM_RT=none and the default placement the victim is
# a 'max' group under the root, in the root queue with the hog. Both are the controls that show that the protection of E2 on S2 comes from
# the victim's own (Q, P), not from the kernel or the parent. The cell key tag s2_hog_rt gets -vnb (victim without budget) and -vshared.
# Expectation (to be confirmed, not a result): both cases starve vr, as on S0.
# v2 text follows. VERSION 2 of e2.sh: ADDED: HOG_PLACE=parent, the hog in a
# group left at 'max' that sits under a group with a FINITE budget (HOG_PARENT_RT, default "30000 100000"), as in the node architecture
# where every level has a budget: a 'max' group runs on the budget of its nearest finite ancestor, so the hog is bounded by that parent.
# Needs profile s2 (cpu.rt.max). Everything else is e2.sh unchanged.
#
# e2.sh, quoted: built on scenarios/exp1/e1_v3.sh (which is kept unchanged). The profiles, the control cgroup, the hog check, the
# GRACE watchdog, the state snapshots and the result files are those of e1_v3.sh. What is different:
#   1. The hogs are SCHED_FIFO, priority HOG_PRIO [99] (spin <cpu> <prio>), on the victim's CPU. The victim is vr (FIFO 10, the
#      case E2 is about) or vn (ordinary periodic task: what an ordinary workload keeps while an RT hog runs, the limit of the design).
#      N = 0 is the control: the victim alone, same session and same host as the cells with hogs.
#      HOG_PLACE=max (default) puts the hog in a group of its own that is left at 'max'; HOG_PLACE=root leaves it in the root cgroup
#      (a control: the notes read that a 'max' group directly under the root runs on the root queue, this checks it). With root there
#      is no attacker group, so the S1 weights and limits do not apply to the hog.
#   2. The hog groups are never given a real-time budget: on S2 they stay at 'max' directly under the root, whose
#      cpu.rt.max is finite. This is the case E2 asks about (an RT task without a finite budget).
#   3. STUCK. A hog above the victim keeps it from running, and a starved task only dies when it runs, so a kill -9 on the victim
#      alone would leave the script waiting. The hogs are killed first, then the victim; state-after.txt is written BEFORE the
#      kill, so it shows the starved state.
#   4. The label of the run is E2-..., and meta.txt records hog_prio (the analysis reads it to tell these runs from E1's).
# Run it in the guest with the launcher of the other experiments (the runner is copied as /e1.sh, /init is the one of exp1):
#     EXP=exp2 RUNNER=e2.sh scenarios/exp1/run_matrix_v3.sh vanilla s0 5 vr:1:10000:1000:one:s0 ...
#     EXP=exp2 RUNNER=e2.sh tools/qemu/run_vm_v3.sh vanilla s0 vr 1
#
# Expectation (docs/paper_notes.md, E2; to be confirmed or refuted, not a result): on S0 and S1 the victim does not finish
# (STUCK); on S2 the hog sits in a 'max' group and is not throttled, so what the victim keeps is the thing being measured, not
# assumed. Check sched_rt_runtime_us in state-before.txt: the default 950000 lets the kernel throttle a FIFO hog, and then the
# victim may run a little instead of being STUCK.
#
# usage (as root): ./e2.sh <vr|vn> <number_of_hogs> [cpu]
#   BIN, CG, OUT, PROFILE (s0|s1|s2), HOG_CGROUPS (one|each), PERIOD_US, WORK_US, SECONDS_RUN, GRACE, DISTURBANCE_S,
#   S1_VICTIM_WEIGHT, S1_HOG_WEIGHT, S1_HOG_CPU_MAX, S2_ROOT_RT, S2_VICTIM_RT: as in e1_v3.sh (same defaults; only vr gets a budget)
#   HOG_PRIO                          SCHED_FIFO priority of the hogs                             [99]
#   HOG_PLACE                         max = hog group left at 'max' under the root; root = hog in the root cgroup;
#                                     parent = hog group at 'max' under the group kp, which has cpu.rt.max HOG_PARENT_RT [max]
#   VICTIM_PLACE                      root = victim group under the root; kp = inside kp, next to the hog (v3) [root]
#   HOG_PARENT_RT                     "<runtime> <period>" of kp when HOG_PLACE=parent        [30000 100000]
#                                     (root 90 % minus the vr budget of 20 %: a kp above 70 % is refused with vr)
#
# Runs under busybox sh in the guest: no bash features, no date +%N.

########################################################################################################################
# SECTION 1 - SETTINGS (environment variables with defaults; usage: e2_v3.sh <vr|vn> <number_of_hogs> [cpu])
########################################################################################################################

set -u

VICTIM=${1:?usage: e2_v3.sh <vr|vn> <number_of_hogs> [cpu]}
N=${2:?usage: e2_v3.sh <vr|vn> <number_of_hogs> [cpu]}
CPU=${3:-2}
case $N in ''|*[!0-9]*) echo "number of hogs must be a number, got '$N'" >&2; exit 1 ;; esac

# --- paths and output folder
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
BIN=${BIN:-$ROOT/bin}
CG=${CG:-/sys/fs/cgroup}
OUT=${OUT:-$ROOT/results/e2-$VICTIM-$N-$(date +%Y%m%d-%H%M%S)}

# --- where the victim and the hogs are placed, and which profile
PROFILE=${PROFILE:-s0}
HOG_CGROUPS=${HOG_CGROUPS:-one}
HOG_PRIO=${HOG_PRIO:-99}
HOG_PLACE=${HOG_PLACE:-max}
VICTIM_PLACE=${VICTIM_PLACE:-root}      # root = victim group under the root; kp = inside the finite parent kp (needs HOG_PLACE=parent)
HOG_PARENT_RT=${HOG_PARENT_RT:-30000 100000}

# --- victim timing (period T and work C, in microseconds) and run length
PERIOD_US=${PERIOD_US:-10000}
WORK_US=${WORK_US:-1000}
SECONDS_RUN=${SECONDS_RUN:-30}
GRACE=${GRACE:-10}
DISTURBANCE_S=${DISTURBANCE_S:-3}

# --- profile values (S1: weights and cpu.max; S2: root and victim budgets)
S1_VICTIM_WEIGHT=${S1_VICTIM_WEIGHT:-1000}
S1_HOG_WEIGHT=${S1_HOG_WEIGHT:-10}
S1_HOG_CPU_MAX=${S1_HOG_CPU_MAX:-50000 100000}
S2_ROOT_RT=${S2_ROOT_RT:-900000 1000000}
S2_VICTIM_RT=${S2_VICTIM_RT:-none}

# --- run state
CTL_CPU=0
HOGS=""
ATTACKERS=""          # names of the attacker cgroups, set below
SNAPPED=0             # 1 when state-after.txt was already written (victim stuck)


########################################################################################################################
# SECTION 2 - CHECKS AND DERIVED VALUES (nothing is created here; a wrong setting stops the script)
########################################################################################################################

# --- victim: policy and priority
case $VICTIM in
  vr) POLICY=fifo; PRIO=10 ;;
  vn) POLICY=other; PRIO=0 ;;
  *) echo "victim must be vr or vn" >&2; exit 1 ;;
esac

# --- victim placement (VG = the victim's cgroup path)
case $VICTIM_PLACE in root|kp) ;; *) echo "VICTIM_PLACE must be root or kp" >&2; exit 1 ;; esac
[ "$VICTIM_PLACE" = kp ] && [ "$HOG_PLACE" != parent ] && { echo "VICTIM_PLACE=kp needs HOG_PLACE=parent" >&2; exit 1; }
[ "$VICTIM_PLACE" = kp ] && [ "$VICTIM" = vr ] && [ "$S2_VICTIM_RT" != none ] && { echo "VICTIM_PLACE=kp needs S2_VICTIM_RT=none (a finite victim budget would be written before kp is finite)" >&2; exit 1; }
VG=victim; [ "$VICTIM_PLACE" = kp ] && VG=kp/victim

# --- hog placement, and the tag that identifies this cell in the analysis (s2_hog_rt in meta.txt)
case $HOG_PLACE in max|root|parent) ;; *) echo "HOG_PLACE must be max, root or parent" >&2; exit 1 ;; esac
if [ "$HOG_PLACE" = parent ]; then
  case $PROFILE in s2) ;; *) echo "HOG_PLACE=parent needs profile s2 (cpu.rt.max)" >&2; exit 1 ;; esac
fi
HOG_TAG=$HOG_PLACE
[ "$HOG_PLACE" = parent ] && HOG_TAG=parent-$(echo "$HOG_PARENT_RT" | tr ' ' '/')
[ "$VICTIM" = vr ] && [ "$S2_VICTIM_RT" = none ] && HOG_TAG=$HOG_TAG-vnb
[ "$VICTIM_PLACE" = kp ] && HOG_TAG=$HOG_TAG-vshared
HOG_DIR=""; PARENT_DIR=""
[ "$HOG_PLACE" = parent ] && { HOG_DIR=kp/; PARENT_DIR=kp; }

# --- profile, hog priority, hog CPU and the names of the attacker groups
case $PROFILE in s0|s1|s2) ;; *) echo "PROFILE must be s0, s1 or s2" >&2; exit 1 ;; esac
case $HOG_PRIO in ''|*[!0-9]*) echo "HOG_PRIO must be a number, got '$HOG_PRIO'" >&2; exit 1 ;; esac
[ "$HOG_PRIO" -ge 1 ] && [ "$HOG_PRIO" -le 99 ] || { echo "HOG_PRIO must be 1 to 99" >&2; exit 1; }
HOG_CPU=$CPU          # E2: the hogs share the victim's CPU
case $HOG_CGROUPS in
  one) ATTACKERS=${HOG_DIR}attacker ;;
  each) for i in $(seq 1 "$N"); do ATTACKERS="$ATTACKERS ${HOG_DIR}attacker$i"; done ;;
  *) echo "HOG_CGROUPS must be one or each" >&2; exit 1 ;;
esac
[ "$HOG_PLACE" = root ] && ATTACKERS=""      # root placement: no attacker group

# --- environment
[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 1; }
[ -f "$CG/cgroup.controllers" ] || { echo "$CG is not a cgroup v2 mount" >&2; exit 1; }


########################################################################################################################
# SECTION 3 - FUNCTIONS (defined here, called in SECTION 4)
########################################################################################################################

# build_bins: compile the two test programs (spin = the hog, ot-loop = the victim) if they are not there yet
build_bins() {
  mkdir -p "$BIN"
  for b in spin ot-loop; do
    [ -x "$BIN/$b" ] && continue
    echo "building $b into $BIN"
    gcc -O2 -static -o "$BIN/$b" "$ROOT/tools/$b.c" || exit 1
  done
}


# ----------------------------------------------------------------------------------------------------------------------
# Cgroups: ctl (this shell, CPU 0), victim (on CPU), attacker groups (on HOG_CPU). The cpuset is written first, then
# tasks move in. For S2 the root budget is written BEFORE any group exists (the order of our earlier tests).
setup_cgroups() {
  echo "+cpuset +cpu" > "$CG/cgroup.subtree_control" || exit 1
  if [ "$PROFILE" = s2 ]; then
    [ -f "$CG/cpu.rt.max" ] || { echo "profile $PROFILE needs the HCBS kernel: $CG/cpu.rt.max does not exist" >&2; exit 1; }
    if [ "$S2_ROOT_RT" != none ]; then
      echo "$S2_ROOT_RT" > "$CG/cpu.rt.max" || { echo "root cpu.rt.max refused: $S2_ROOT_RT" >&2; exit 1; }
    fi
  fi
  mkdir -p "$CG/ctl"
  [ "$VICTIM_PLACE" = root ] && mkdir -p "$CG/victim"
  if [ -n "$PARENT_DIR" ]; then
    mkdir -p "$CG/$PARENT_DIR"
    echo "$HOG_CPU" > "$CG/$PARENT_DIR/cpuset.cpus" || exit 1      # cpuset first, then the budget
    echo "+cpuset +cpu" > "$CG/$PARENT_DIR/cgroup.subtree_control" || exit 1      # so that kp/attacker has cpuset and cpu files
  fi
  [ "$VICTIM_PLACE" = kp ] && mkdir -p "$CG/$VG"
  echo "$CTL_CPU" > "$CG/ctl/cpuset.cpus" || exit 1
  echo "$CPU" > "$CG/$VG/cpuset.cpus" || exit 1
  local g
  for g in $ATTACKERS; do
    mkdir -p "$CG/$g"
    echo "$HOG_CPU" > "$CG/$g/cpuset.cpus" || exit 1
  done
  echo $$ > "$CG/ctl/cgroup.procs" || exit 1
}


# ----------------------------------------------------------------------------------------------------------------------
# s1: weights and limits as in e1_v3.sh. s2: only the victim gets a budget; the hog groups are left at 'max' on purpose.
apply_profile() {
  local g vrt
  case $PROFILE in
    s0) ;;
    s1)
      echo "$S1_VICTIM_WEIGHT" > "$CG/$VG/cpu.weight" || { echo "victim cpu.weight refused" >&2; exit 1; }
      for g in $ATTACKERS; do
        echo "$S1_HOG_WEIGHT" > "$CG/$g/cpu.weight" || { echo "$g cpu.weight refused" >&2; exit 1; }
        echo "$S1_HOG_CPU_MAX" > "$CG/$g/cpu.max" || { echo "$g cpu.max refused" >&2; exit 1; }
      done ;;
  esac
  case $PROFILE in s2)
      if [ "$VICTIM" = vr ] && [ "$S2_VICTIM_RT" != none ]; then
        vrt=$S2_VICTIM_RT
        [ "$vrt" = auto ] && vrt="$((2 * WORK_US)) $PERIOD_US"
        echo "$vrt" > "$CG/$VG/cpu.rt.max" || { echo "victim cpu.rt.max refused: $vrt" >&2; exit 1; }
      fi ;;
  esac
  # parent placement: the finite group above the hog group (written top-down: root, then victim, then kp; the hog group below is still max)
  if [ -n "$PARENT_DIR" ]; then
    echo "$HOG_PARENT_RT" > "$CG/$PARENT_DIR/cpu.rt.max" || { echo "$PARENT_DIR cpu.rt.max refused: $HOG_PARENT_RT" >&2; exit 1; }
  fi
}


# ----------------------------------------------------------------------------------------------------------------------
# Scheduler tunables, cgroup settings and accounting at this moment: state-before.txt / state-after.txt.
snap() {
  local f g
  {
    echo "== uptime $(cut -d' ' -f1 /proc/uptime)"
    echo "== /proc/sys/kernel/sched_*"
    for f in /proc/sys/kernel/sched_*; do [ -f "$f" ] && echo "$f $(cat "$f" 2>/dev/null)"; done
    echo "== debugfs sched: runtime, period and base_slice_ns files (fair server and others)"
    find /sys/kernel/debug/sched \( -name runtime -o -name period -o -name base_slice_ns \) -type f 2>/dev/null | sort | while read -r f; do
      echo "$f $(cat "$f" 2>/dev/null)"
    done
    echo "== PSI cpu"; cat /proc/pressure/cpu 2>/dev/null
    echo "== /proc/stat cpu lines (jiffies: user nice system idle iowait irq softirq steal)"; grep "^cpu" /proc/stat
    echo "== root cgroup"; [ -f "$CG/cpu.rt.max" ] && echo "cpu.rt.max: $(cat "$CG/cpu.rt.max")"
    for g in $VG $PARENT_DIR $ATTACKERS; do
      echo "== settings $g"
      for f in cpuset.cpus cpu.weight cpu.max cpu.rt.max cpu.rt.max.effective.local; do
        [ -f "$CG/$g/$f" ] && echo "$f: $(cat "$CG/$g/$f" 2>/dev/null | tr '\n' ' ')"
      done
      echo "== cpu.stat $g"; cat "$CG/$g/cpu.stat" 2>/dev/null
    done
  } > "$OUT/state-$1.txt"
}


# ----------------------------------------------------------------------------------------------------------------------
# N busy loops, SCHED_FIFO HOG_PRIO, pinned to HOG_CPU: all in the group 'attacker' (HOG_CGROUPS=one) or hog i in
# 'attacker<i>' (each). PIDs go in a global: with $(...) the caller would wait for the hog to end.
start_hogs() {
  local i g
  for i in $(seq 1 "$N"); do
    g=${HOG_DIR}attacker; [ "$HOG_CGROUPS" = each ] && g=${HOG_DIR}attacker$i
    procs=$CG/$g/cgroup.procs; [ "$HOG_PLACE" = root ] && procs=$CG/cgroup.procs      # root: back into the root cgroup (this shell is in ctl)
    sh -c "echo \$\$ > $procs; exec $BIN/spin $HOG_CPU $HOG_PRIO" > /dev/null 2>> "$OUT/hogs.err" &
    HOGS="$HOGS $!" # $! is the PID of the last background job
  done
}


# ----------------------------------------------------------------------------------------------------------------------
# A hog that could not take its group or its priority (spin exits after printing the error) must not pass unnoticed.
check_hogs() {
  local p alive=0
  [ "$N" -gt 0 ] || return 0
  sleep 1
  for p in $HOGS; do kill -0 "$p" 2>/dev/null && alive=$((alive + 1)); done
  echo "hogs_alive=$alive/$N" >> "$OUT/meta.txt"
  if [ "$alive" -lt "$N" ]; then
    echo "E2-$VICTIM-$N: HOGS_FAILED only $alive of $N hogs are running; see hogs.err" > "$OUT/summary.txt"
    cat "$OUT/hogs.err" 2>/dev/null
    exit 3
  fi
}


# ----------------------------------------------------------------------------------------------------------------------
# Total CPU time (ns) of all the hogs, from the first field of /proc/PID/schedstat.
hogs_run_ns() {
  local p v t=0
  for p in $HOGS; do
    v=$(cut -d' ' -f1 /proc/$p/schedstat 2>/dev/null)
    t=$((t + ${v:-0}))
  done
  echo "$t"
}


# ----------------------------------------------------------------------------------------------------------------------
kill_hogs() {
  [ -n "$HOGS" ] && kill -9 $HOGS 2>/dev/null
  HOGS=""
}


# ----------------------------------------------------------------------------------------------------------------------
cleanup() {
  # kill the hogs and wait for them, move this shell back to the root group, remove the cgroups
  kill_hogs
  wait 2>/dev/null
  echo $$ > "$CG/cgroup.procs" 2>/dev/null
  local g
  for g in $VG $ATTACKERS $PARENT_DIR ctl; do rmdir "$CG/$g" 2>/dev/null; done
}
trap cleanup EXIT


# ----------------------------------------------------------------------------------------------------------------------
# The victim ends by itself after SECONDS_RUN and prints its summary then, so it is waited for, not killed. Unless it is
# starved by the hogs: after SECONDS_RUN + GRACE the state is saved, the hogs are killed (a starved task only dies when it
# runs), then the victim, and the run is recorded as STUCK, which is a result.
run_victim() {
  sh -c "echo \$\$ > $CG/$VG/cgroup.procs; exec $BIN/ot-loop -c $CPU -P $POLICY -p $PRIO -T $PERIOD_US -C $WORK_US -s $SECONDS_RUN -D $DISTURBANCE_S -l E2-$VICTIM-$N -o $OUT/ot-loop.csv" > "$OUT/summary.txt" 2>&1 & # summary goes to summary.txt, the CSV to ot-loop.csv
  local vpid=$! t0 now
  t0=$(cut -d. -f1 /proc/uptime)
  echo "uptime_s victim_run_ns hogs_run_ns" > "$OUT/share.csv"
  while kill -0 "$vpid" 2>/dev/null; do          # CPU time of the victim and of the hogs, once per second
    echo "$(cut -d' ' -f1 /proc/uptime) $(cut -d' ' -f1 /proc/$vpid/schedstat 2>/dev/null) $(hogs_run_ns)" >> "$OUT/share.csv"
    now=$(cut -d. -f1 /proc/uptime)
    if [ $((now - t0)) -ge $((SECONDS_RUN + GRACE)) ]; then
      snap after; SNAPPED=1
      kill_hogs
      kill -9 "$vpid" 2>/dev/null
      echo "E2-$VICTIM-$N: STUCK victim did not finish within $((SECONDS_RUN + GRACE)) s (policy=$POLICY profile=$PROFILE hog_prio=$HOG_PRIO)" >> "$OUT/summary.txt"
      break
    fi
    sleep 1
  done
  wait "$vpid" 2>/dev/null
}


########################################################################################################################
# SECTION 4 - MAIN SEQUENCE
########################################################################################################################

# 1. create the output folder, build the programs, create the cgroups, apply the profile
mkdir -p "$OUT"
: > "$OUT/hogs.err"
build_bins
setup_cgroups
apply_profile
{
  date; uname -a; cat /proc/cmdline
  echo "profile=$PROFILE victim=$VICTIM policy=$POLICY prio=$PRIO hogs=$N cpu=$CPU hog_cgroups=$HOG_CGROUPS hog_prio=$HOG_PRIO"
  echo "victim_place=$VICTIM_PLACE"
  echo "s2_hog_rt=$HOG_TAG hog_cpu=$HOG_CPU ctl_cpu=$CTL_CPU"      # s2_hog_rt: the analysis keys the cell on it (max | root; E1 runs have -)
  echo "period_us=$PERIOD_US work_us=$WORK_US seconds=$SECONDS_RUN grace=$GRACE disturbance_s=$DISTURBANCE_S"
  case $PROFILE in
    s1) echo "s1_victim_weight=$S1_VICTIM_WEIGHT s1_hog_weight=$S1_HOG_WEIGHT s1_hog_cpu_max=$(echo "$S1_HOG_CPU_MAX" | tr ' ' '/')" ;;
    s2) v=$S2_VICTIM_RT; [ "$VICTIM" = vr ] || v=none
        echo "s2_root_rt=$(echo "$S2_ROOT_RT" | tr ' ' '/') s2_victim_rt=$(echo "$v" | tr ' ' '/')" ;;
  esac
  echo "clocksource=$(cat /sys/devices/system/clocksource/clocksource0/current_clocksource 2>/dev/null)"
} > "$OUT/meta.txt"

# 2. record the state before, start the hogs, check that they run, run the victim, record the state after, print the result
snap before
start_hogs
check_hogs
run_victim
[ "$SNAPPED" = 1 ] || snap after
cat "$OUT/summary.txt"
echo "results in $OUT"
