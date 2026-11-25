#!/bin/sh

# ==================================================================================================================================
# QUICK GUIDE
#
# E3 on two CPUs (m = 2): a real-time hog group (SCHED_FIFO 99) INSIDE a budget it was granted, spread over TWO CPUs (ATT_CPUS), one
# hog per CPU, against the victim (vr or vn) on the last of them. Question: is the cap of the group Q/P on each CPU, so 2 Q/P in total?
#
#   root (cpu.rt.max 90 %)
#   |-- victim     [vr: own budget 2C every T = 20 %;  vn: none, ordinary task]
#   `-- attacker   [ATT_RT = "Q P", FINITE]   <- hogs FIFO 99, cpuset = ATT_CPUS (default CPUs 1 and 2), the victim is on CPU 2
#
# The attacker has a budget of its own, so on S2 HCBS can cap it at Q/P and the victim keeps the rest. E2 was the case without a
# finite budget; here the question is whether the enforcement is exact and whether the victim stays protected. The sum of the two
# budgets must fit in the root (90 %): with vr (20 %) the attacker can have up to 70 %.
#
# Profiles:  s2 = HCBS, the attacker's cpu.rt.max is ATT_RT.
#            s1 = vanilla tuned: the nearest thing an operator can write for the same intent: cpu.max = ATT_RT on the attacker group
#                 (plus the weights of E1). It acts on ordinary tasks only, so it is expected not to bound a FIFO hog.
# ==================================================================================================================================
# e3_m2.sh - E3 on two CPUs. NEW file (15-11-2026); a copy of e3.sh (kept unchanged) with three differences: the attacker cpuset is
# ATT_CPUS (two CPUs), the N hogs are pinned round-robin to those CPUs, and the cell tag s2_hog_rt has the suffix -m2 so the analysis
# keeps these cells apart from E3's. Same structure, same result files,
# same watchdog (STUCK after SECONDS_RUN + GRACE), same share.csv (victim and hog CPU time once per second).
# What is different from e2_v3.sh:
#   1. The attacker group is written a FINITE cpu.rt.max (ATT_RT) on S2, or a cpu.max (ATT_RT) on S1. E2 left it at 'max'.
#   2. No hog placement options: the attacker is always one group directly under the root, on the victim's CPU.
#   3. The cell key tag s2_hog_rt in meta.txt is att-<Q>/<P> (microseconds), so the analysis keeps the cells of the sweep apart.
#   4. The label of the run is E3-..., and meta.txt records att_rt.
# The settings are not forwarded into the guest (run_vm_v3.sh forwards only a fixed list), so run_e3.sh writes one copy of this file
# per value of ATT_RT with only the default of ATT_RT changed (the same way e2_par30.sh and e2_par80.sh were made).
#
# Expectation (to be confirmed or refuted, not a result): on S2 the hog gets about Q/P of the CPU, vr has no misses and its p99 stays
# close to the E2 value, vn keeps what is left (about 100 % - Q/P - the vr budget, less what the fair server takes); on S1 the hog is
# not bounded by cpu.max and the victim is starved as in E2.
#
# usage (as root): ./e3_m2.sh <vr|vn> <number_of_hogs> [cpu]
#   BIN, CG, OUT, PROFILE (s1|s2), PERIOD_US, WORK_US, SECONDS_RUN, GRACE, DISTURBANCE_S, S1_VICTIM_WEIGHT, S1_HOG_WEIGHT,
#   S2_ROOT_RT, S2_VICTIM_RT: as in e2_v3.sh
#   HOG_PRIO     SCHED_FIFO priority of the hog                                  [99]
#   ATT_RT       "<runtime> <period>" in microseconds of the attacker group      [30000 100000]
#   ATT_CPUS     CPUs of the attacker group, separated by spaces                  [1 2]
#
# Runs under busybox sh in the guest: no bash features, no date +%N.

########################################################################################################################
# SECTION 1 - SETTINGS
########################################################################################################################

set -u

VICTIM=${1:?usage: e3_m2.sh <vr|vn> <number_of_hogs> [cpu]}
N=${2:?usage: e3_m2.sh <vr|vn> <number_of_hogs> [cpu]}
CPU=${3:-2}
case $N in ''|*[!0-9]*) echo "number of hogs must be a number, got '$N'" >&2; exit 1 ;; esac

# --- paths and output folder
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
BIN=${BIN:-$ROOT/bin}
CG=${CG:-/sys/fs/cgroup}
OUT=${OUT:-$ROOT/results/e3m2-$VICTIM-$N-$(date +%Y%m%d-%H%M%S)}

# --- profile, hog, attacker budget
PROFILE=${PROFILE:-s2}
HOG_PRIO=${HOG_PRIO:-99}
ATT_RT=${ATT_RT:-30000 100000}
ATT_CPUS=${ATT_CPUS:-1 2}

# --- victim timing (period T and work C, in microseconds) and run length
PERIOD_US=${PERIOD_US:-10000}
WORK_US=${WORK_US:-1000}
SECONDS_RUN=${SECONDS_RUN:-30}
GRACE=${GRACE:-10}
DISTURBANCE_S=${DISTURBANCE_S:-3}

# --- profile values (S1: weights; S2: root and victim budgets)
S1_VICTIM_WEIGHT=${S1_VICTIM_WEIGHT:-1000}
S1_HOG_WEIGHT=${S1_HOG_WEIGHT:-10}
S2_ROOT_RT=${S2_ROOT_RT:-900000 1000000}
S2_VICTIM_RT=${S2_VICTIM_RT:-auto}

# --- run state
CTL_CPU=0
HOGS=""
VG=victim
ATT=attacker
SNAPPED=0             # 1 when state-after.txt was already written (victim stuck)


########################################################################################################################
# SECTION 2 - CHECKS AND DERIVED VALUES
########################################################################################################################

case $VICTIM in
  vr) POLICY=fifo; PRIO=10 ;;
  vn) POLICY=other; PRIO=0 ;;
  *) echo "victim must be vr or vn" >&2; exit 1 ;;
esac
case $PROFILE in s1|s2) ;; *) echo "PROFILE must be s1 or s2 (E3 has no S0 cell)" >&2; exit 1 ;; esac
case $HOG_PRIO in ''|*[!0-9]*) echo "HOG_PRIO must be a number, got '$HOG_PRIO'" >&2; exit 1 ;; esac
[ "$HOG_PRIO" -ge 1 ] && [ "$HOG_PRIO" -le 99 ] || { echo "HOG_PRIO must be 1 to 99" >&2; exit 1; }
set -- $ATT_RT
[ $# -eq 2 ] || { echo "ATT_RT must be '<runtime> <period>', got '$ATT_RT'" >&2; exit 1; }
HOG_CPU=$CPU          # kept for meta.txt: the victim's CPU, one of the hogs' CPUs
ATT_CPUSET=$(echo "$ATT_CPUS" | tr ' ' ',')
HOG_TAG=att-$(echo "$ATT_RT" | tr ' ' '/')-m2

[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 1; }
[ -f "$CG/cgroup.controllers" ] || { echo "$CG is not a cgroup v2 mount" >&2; exit 1; }


########################################################################################################################
# SECTION 3 - FUNCTIONS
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
# Cgroups: ctl (this shell, CPU 0), victim and attacker (both on CPU). The cpuset is written first, then tasks move in.
# For S2 the root budget is written BEFORE any group exists.
setup_cgroups() {
  echo "+cpuset +cpu" > "$CG/cgroup.subtree_control" || exit 1
  if [ "$PROFILE" = s2 ]; then
    [ -f "$CG/cpu.rt.max" ] || { echo "profile $PROFILE needs the HCBS kernel: $CG/cpu.rt.max does not exist" >&2; exit 1; }
    if [ "$S2_ROOT_RT" != none ]; then
      echo "$S2_ROOT_RT" > "$CG/cpu.rt.max" || { echo "root cpu.rt.max refused: $S2_ROOT_RT" >&2; exit 1; }
    fi
  fi
  mkdir -p "$CG/ctl" "$CG/$VG" "$CG/$ATT"
  echo "$CTL_CPU" > "$CG/ctl/cpuset.cpus" || exit 1
  echo "$CPU" > "$CG/$VG/cpuset.cpus" || exit 1
  echo "$ATT_CPUSET" > "$CG/$ATT/cpuset.cpus" || exit 1
  echo $$ > "$CG/ctl/cgroup.procs" || exit 1
}


# ----------------------------------------------------------------------------------------------------------------------
# s1: weights as in E1, and cpu.max = ATT_RT on the attacker group. s2: the victim (vr only) and the attacker get finite budgets,
# written top-down (root first, then the victim, then the attacker).
apply_profile() {
  local vrt
  case $PROFILE in
    s1)
      echo "$S1_VICTIM_WEIGHT" > "$CG/$VG/cpu.weight" || { echo "victim cpu.weight refused" >&2; exit 1; }
      echo "$S1_HOG_WEIGHT" > "$CG/$ATT/cpu.weight" || { echo "attacker cpu.weight refused" >&2; exit 1; }
      echo "$ATT_RT" > "$CG/$ATT/cpu.max" || { echo "attacker cpu.max refused: $ATT_RT" >&2; exit 1; } ;;
    s2)
      if [ "$VICTIM" = vr ] && [ "$S2_VICTIM_RT" != none ]; then
        vrt=$S2_VICTIM_RT
        [ "$vrt" = auto ] && vrt="$((2 * WORK_US)) $PERIOD_US"
        echo "$vrt" > "$CG/$VG/cpu.rt.max" || { echo "victim cpu.rt.max refused: $vrt" >&2; exit 1; }
      fi
      echo "$ATT_RT" > "$CG/$ATT/cpu.rt.max" || { echo "attacker cpu.rt.max refused: $ATT_RT" >&2; exit 1; } ;;
  esac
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
    for g in $VG $ATT; do
      echo "== settings $g"
      for f in cpuset.cpus cpu.weight cpu.max cpu.rt.max cpu.rt.max.effective.local; do
        [ -f "$CG/$g/$f" ] && echo "$f: $(cat "$CG/$g/$f" 2>/dev/null | tr '\n' ' ')"
      done
      echo "== cpu.stat $g"; cat "$CG/$g/cpu.stat" 2>/dev/null
    done
  } > "$OUT/state-$1.txt"
}


# ----------------------------------------------------------------------------------------------------------------------
# N busy loops, SCHED_FIFO HOG_PRIO, pinned to HOG_CPU, all in the attacker group. PIDs go in a global: with $(...) the caller
# would wait for the hog to end.
start_hogs() {
  local i c
  for i in $(seq 1 "$N"); do
    c=$(echo "$ATT_CPUS" | cut -d' ' -f$(( (i - 1) % $(echo "$ATT_CPUS" | wc -w) + 1 )))     # hog i on CPU number ((i-1) mod number of CPUs)
    sh -c "echo \$\$ > $CG/$ATT/cgroup.procs; exec $BIN/spin $c $HOG_PRIO" > /dev/null 2>> "$OUT/hogs.err" &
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
    echo "E3-$VICTIM-$N: HOGS_FAILED only $alive of $N hogs are running; see hogs.err" > "$OUT/summary.txt"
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
  for g in $VG $ATT ctl; do rmdir "$CG/$g" 2>/dev/null; done
}
trap cleanup EXIT


# ----------------------------------------------------------------------------------------------------------------------
# The victim ends by itself after SECONDS_RUN and prints its summary then, so it is waited for, not killed. Unless it is
# starved by the hog: after SECONDS_RUN + GRACE the state is saved, the hog is killed (a starved task only dies when it
# runs), then the victim, and the run is recorded as STUCK, which is a result.
run_victim() {
  sh -c "echo \$\$ > $CG/$VG/cgroup.procs; exec $BIN/ot-loop -c $CPU -P $POLICY -p $PRIO -T $PERIOD_US -C $WORK_US -s $SECONDS_RUN -D $DISTURBANCE_S -l E3-$VICTIM-$N -o $OUT/ot-loop.csv" > "$OUT/summary.txt" 2>&1 & # summary goes to summary.txt, the CSV to ot-loop.csv
  local vpid=$! t0 now
  t0=$(cut -d. -f1 /proc/uptime)
  echo "uptime_s victim_run_ns hogs_run_ns" > "$OUT/share.csv"
  while kill -0 "$vpid" 2>/dev/null; do          # CPU time of the victim and of the hog, once per second
    echo "$(cut -d' ' -f1 /proc/uptime) $(cut -d' ' -f1 /proc/$vpid/schedstat 2>/dev/null) $(hogs_run_ns)" >> "$OUT/share.csv"
    now=$(cut -d. -f1 /proc/uptime)
    if [ $((now - t0)) -ge $((SECONDS_RUN + GRACE)) ]; then
      snap after; SNAPPED=1
      kill_hogs
      kill -9 "$vpid" 2>/dev/null
      echo "E3-$VICTIM-$N: STUCK victim did not finish within $((SECONDS_RUN + GRACE)) s (policy=$POLICY profile=$PROFILE hog_prio=$HOG_PRIO att_rt=$HOG_TAG)" >> "$OUT/summary.txt"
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
  echo "profile=$PROFILE victim=$VICTIM policy=$POLICY prio=$PRIO hogs=$N cpu=$CPU hog_cgroups=one hog_prio=$HOG_PRIO att_cpus=$ATT_CPUSET"
  echo "victim_place=root att_rt=$(echo "$ATT_RT" | tr ' ' '/')"
  echo "s2_hog_rt=$HOG_TAG hog_cpu=$HOG_CPU ctl_cpu=$CTL_CPU"      # s2_hog_rt: the analysis keys the cell on it
  echo "period_us=$PERIOD_US work_us=$WORK_US seconds=$SECONDS_RUN grace=$GRACE disturbance_s=$DISTURBANCE_S"
  case $PROFILE in
    s1) echo "s1_victim_weight=$S1_VICTIM_WEIGHT s1_hog_weight=$S1_HOG_WEIGHT s1_hog_cpu_max=$(echo "$ATT_RT" | tr ' ' '/')" ;;
    s2) v=$S2_VICTIM_RT; [ "$VICTIM" = vr ] || v=none
        echo "s2_root_rt=$(echo "$S2_ROOT_RT" | tr ' ' '/') s2_victim_rt=$(echo "$v" | tr ' ' '/')" ;;
  esac
  echo "clocksource=$(cat /sys/devices/system/clocksource/clocksource0/current_clocksource 2>/dev/null)"
} > "$OUT/meta.txt"

# 2. record the state before, start the hog, check that it runs, run the victim, record the state after, print the result
snap before
start_hogs
check_hogs
run_victim
[ "$SNAPPED" = 1 ] || snap after
cat "$OUT/summary.txt"
echo "results in $OUT"
