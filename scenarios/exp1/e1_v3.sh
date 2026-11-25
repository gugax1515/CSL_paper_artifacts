#!/bin/sh
# e1_v3.sh - E1 (ordinary CPU hogs against one victim) under profiles S0, S1, S2 and S3.
#
# VERSION 3 of e1_v2.sh. e1.sh and e1_v2.sh are kept unchanged (their sha256 is recorded in the run folders they produced).
#
# ADDED compared to e1_v2.sh:
#   s3  = S2 and S1 together, on the HCBS kernel: the root cpu.rt.max (S2_ROOT_RT), the real-time victim vr's budget
#         (S2_VICTIM_RT, as in S2) AND the S1 settings (victim cpu.weight, every attacker group cpu.weight and cpu.max).
#         Question it answers: does S1's stock tuning protect the ordinary victim on the HCBS kernel too, and does it
#         leave the real-time victim's guarantee alone? Everything else is e1_v2.sh unchanged.
#   The s3 values are the S1 and S2 values (same variables, same defaults); they are PROVISIONAL like theirs.
#
# What e1_v2.sh said (kept):
# e1_v2.sh - E1 (ordinary CPU hogs against one victim) under profiles S0, S1 and S2.
#
# VERSION 2 of e1.sh, built on top of it. e1.sh is kept unchanged because it produced the S0 matrices of 25-26 Oct 2026
# (its sha256 is recorded in every run folder).
#
# ADDED compared to e1.sh:
#   1. Profiles. e1.sh only runs s0 (it refuses the others). v2 accepts s0, s1, s2:
#        s1  writes cpu.weight (victim, every attacker group) and cpu.max (every attacker group);
#        s2  checks that the kernel has cpu.rt.max (the HCBS kernel), writes the root budget first (S2_ROOT_RT, default
#            "900000 1000000" = 90%, the thesis placeholder) and, only for the real-time victim vr, the victim group's budget
#            (S2_VICTIM_RT, default auto = 20% of the period: Q = 2*WORK_US, P = PERIOD_US). The hogs and vn stay at 'max'.
#            S2_ROOT_RT=none S2_VICTIM_RT=none leaves everything at 'max' (the pure control).
#   2. A control cgroup 'ctl', pinned to CPU 0, that this script's own shell is moved into (removed again at exit), so the
#      hogs cannot starve the script itself.
#   3. A check that the hogs started (hogs_alive in meta.txt; the run ends as HOGS_FAILED, exit 3, if one died, and the
#      error is kept in hogs.err; e1.sh sent it to /dev/null).
#   4. A watchdog on the victim: GRACE seconds after SECONDS_RUN a victim that has not finished is killed and the run is
#      recorded as STUCK in summary.txt (e1.sh would wait forever for a starved victim).
#   5. More in state-before.txt / state-after.txt: the cgroup settings of every group (cpuset.cpus, cpu.weight, cpu.max,
#      cpu.rt.max, cpu.rt.max.effective.local), the root cpu.rt.max, the /proc/stat cpu lines (steal time) and base_slice_ns.
#   6. meta.txt is written after the profile is applied and also records: hog_cpu, ctl_cpu, grace, hogs_alive and the
#      profile's own settings (s1_..., s2_...).
# UNCHANGED: the victims and the hogs (SCHED_OTHER, same CPU as the victim), HOG_CGROUPS one|each, the victim and ot-loop
# arguments, summary.txt, share.csv, ot-loop.csv and the result folder layout. E2 (a real-time hog, no budget) and E3
# (a real-time hog inside a budget) are NOT here: they get their own scripts.
#
# Victims: vr = RT control loop (SCHED_FIFO 10), vn = ordinary periodic task (SCHED_OTHER). One per run.
# usage (as root): ./e1_v3.sh <vr|vn> <number_of_hogs> [cpu]        the hogs are SCHED_OTHER and share the victim's CPU
#   BIN=<dir with spin and ot-loop>   default <csl-workshop>/bin, built from tools/*.c when missing (needs gcc)
#   CG=<cgroup v2 mount point>        default /sys/fs/cgroup (/cg in the QEMU guest)
#   OUT=<result folder>               default <csl-workshop>/results/e1-<victim>-<n>-<timestamp>
#   PROFILE=<s0|s1|s2|s3>             what is configured on the cgroups (see below)                [s0]
#   HOG_CGROUPS=<one|each>            one = all hogs in the cgroup 'attacker'; each = hog i in its own cgroup
#                                     'attacker<i>' (one pod per hog, as on Kubernetes)           [one]
#   PERIOD_US, WORK_US                victim period and CPU work per cycle                        [10000, 1000]
#   SECONDS_RUN                       length of the victim run                                    [30]
#   GRACE                             extra seconds before a victim that does not finish is killed and the
#                                     run recorded as STUCK                                       [10]
#   DISTURBANCE_S                     time of the load step in the plant                          [3]
#
# Profiles (S1 values PROVISIONAL, not yet confirmed by the supervisors; everything is recorded in meta.txt):
#   s0  nothing configured (all cgroups at the default weight, no limits)
#   s1  stock tuning, vanilla kernel: victim cpu.weight S1_VICTIM_WEIGHT [1000]; every attacker group cpu.weight
#       S1_HOG_WEIGHT [10] and cpu.max S1_HOG_CPU_MAX ["50000 100000"]
#   s2  HCBS kernel, no cpu.weight and no cpu.max. The root cpu.rt.max is written first, S2_ROOT_RT ["900000 1000000"], so
#       that the kernel's admission test is active; the real-time victim vr gets S2_VICTIM_RT [auto = Q 2*WORK_US,
#       P PERIOD_US]; the hogs and vn stay at the default 'max' (ordinary tasks have no real-time budget to give).
#       S2_ROOT_RT=none S2_VICTIM_RT=none writes nothing (every group at 'max'): the pure control.
#
# Runs under busybox sh in the guest: no bash features, no date +%N.
set -u

VICTIM=${1:?usage: e1_v3.sh <vr|vn> <number_of_hogs> [cpu]}
N=${2:?usage: e1_v3.sh <vr|vn> <number_of_hogs> [cpu]}
CPU=${3:-2}
case $N in ''|*[!0-9]*) echo "number of hogs must be a number, got '$N'" >&2; exit 1 ;; esac
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
BIN=${BIN:-$ROOT/bin}
CG=${CG:-/sys/fs/cgroup}
OUT=${OUT:-$ROOT/results/e1-$VICTIM-$N-$(date +%Y%m%d-%H%M%S)}
PROFILE=${PROFILE:-s0}
HOG_CGROUPS=${HOG_CGROUPS:-one}
PERIOD_US=${PERIOD_US:-10000}
WORK_US=${WORK_US:-1000}
SECONDS_RUN=${SECONDS_RUN:-30}
GRACE=${GRACE:-10}
DISTURBANCE_S=${DISTURBANCE_S:-3}
S1_VICTIM_WEIGHT=${S1_VICTIM_WEIGHT:-1000}
S1_HOG_WEIGHT=${S1_HOG_WEIGHT:-10}
S1_HOG_CPU_MAX=${S1_HOG_CPU_MAX:-50000 100000}
S2_ROOT_RT=${S2_ROOT_RT:-900000 1000000}
S2_VICTIM_RT=${S2_VICTIM_RT:-auto}
CTL_CPU=0
HOGS=""
ATTACKERS=""          # names of the attacker cgroups, set below

case $VICTIM in
  vr) POLICY=fifo; PRIO=10 ;;
  vn) POLICY=other; PRIO=0 ;;
  *) echo "victim must be vr or vn" >&2; exit 1 ;;
esac
case $PROFILE in s0|s1|s2|s3) ;; *) echo "PROFILE must be s0, s1, s2 or s3" >&2; exit 1 ;; esac
HOG_CPU=$CPU          # E1: the hogs share the victim's CPU
case $HOG_CGROUPS in
  one) ATTACKERS=attacker ;;
  each) for i in $(seq 1 "$N"); do ATTACKERS="$ATTACKERS attacker$i"; done ;;
  *) echo "HOG_CGROUPS must be one or each" >&2; exit 1 ;;
esac
[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 1; }
[ -f "$CG/cgroup.controllers" ] || { echo "$CG is not a cgroup v2 mount" >&2; exit 1; }

build_bins() {
  mkdir -p "$BIN"
  for b in spin ot-loop; do
    [ -x "$BIN/$b" ] && continue
    echo "building $b into $BIN"
    gcc -O2 -static -o "$BIN/$b" "$ROOT/tools/$b.c" || exit 1
  done
}

# Cgroups: ctl (this shell, CPU 0), victim (on CPU), attacker groups (on HOG_CPU). The cpuset is written first, then
# tasks move in. For S2 the root budget is written BEFORE any group exists (the order of our earlier tests).
setup_cgroups() {
  echo "+cpuset +cpu" > "$CG/cgroup.subtree_control" || exit 1
  if [ "$PROFILE" = s2 ] || [ "$PROFILE" = s3 ]; then
    [ -f "$CG/cpu.rt.max" ] || { echo "profile $PROFILE needs the HCBS kernel: $CG/cpu.rt.max does not exist" >&2; exit 1; }
    if [ "$S2_ROOT_RT" != none ]; then
      echo "$S2_ROOT_RT" > "$CG/cpu.rt.max" || { echo "root cpu.rt.max refused: $S2_ROOT_RT" >&2; exit 1; }
    fi
  fi
  mkdir -p "$CG/ctl" "$CG/victim"
  echo "$CTL_CPU" > "$CG/ctl/cpuset.cpus" || exit 1
  echo "$CPU" > "$CG/victim/cpuset.cpus" || exit 1
  local g
  for g in $ATTACKERS; do
    mkdir -p "$CG/$g"
    echo "$HOG_CPU" > "$CG/$g/cpuset.cpus" || exit 1
  done
  echo $$ > "$CG/ctl/cgroup.procs" || exit 1
}

apply_profile() {
  local g vrt
  case $PROFILE in
    s0) ;;
    s1|s3)
      echo "$S1_VICTIM_WEIGHT" > "$CG/victim/cpu.weight" || { echo "victim cpu.weight refused" >&2; exit 1; }
      for g in $ATTACKERS; do
        echo "$S1_HOG_WEIGHT" > "$CG/$g/cpu.weight" || { echo "$g cpu.weight refused" >&2; exit 1; }
        echo "$S1_HOG_CPU_MAX" > "$CG/$g/cpu.max" || { echo "$g cpu.max refused" >&2; exit 1; }
      done ;;
  esac
  # s2 and s3: only the real-time victim gets a budget (as the node plugin would for an RT pod); the hogs and vn stay at 'max'
  case $PROFILE in s2|s3)
      if [ "$VICTIM" = vr ] && [ "$S2_VICTIM_RT" != none ]; then
        vrt=$S2_VICTIM_RT
        [ "$vrt" = auto ] && vrt="$((2 * WORK_US)) $PERIOD_US"
        echo "$vrt" > "$CG/victim/cpu.rt.max" || { echo "victim cpu.rt.max refused: $vrt" >&2; exit 1; }
      fi ;;
  esac
}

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
    for g in victim $ATTACKERS; do
      echo "== settings $g"
      for f in cpuset.cpus cpu.weight cpu.max cpu.rt.max cpu.rt.max.effective.local; do
        [ -f "$CG/$g/$f" ] && echo "$f: $(cat "$CG/$g/$f" 2>/dev/null | tr '\n' ' ')"
      done
      echo "== cpu.stat $g"; cat "$CG/$g/cpu.stat" 2>/dev/null
    done
  } > "$OUT/state-$1.txt"
}

# N busy loops pinned to HOG_CPU: all in the group 'attacker' (HOG_CGROUPS=one) or hog i in 'attacker<i>' (each),
# SCHED_OTHER. PIDs go in a global: with $(...) the caller would wait for the hog to end.
start_hogs() {
  local i g
  for i in $(seq 1 "$N"); do
    g=attacker; [ "$HOG_CGROUPS" = each ] && g=attacker$i
    sh -c "echo \$\$ > $CG/$g/cgroup.procs; exec $BIN/spin $HOG_CPU 0" > /dev/null 2>> "$OUT/hogs.err" &
    HOGS="$HOGS $!" # $! is the PID of the last background job
  done
}

# A hog that could not take its group or its priority (spin exits after printing the error) must not pass unnoticed.
check_hogs() {
  local p alive=0
  [ "$N" -gt 0 ] || return 0
  sleep 1
  for p in $HOGS; do kill -0 "$p" 2>/dev/null && alive=$((alive + 1)); done
  echo "hogs_alive=$alive/$N" >> "$OUT/meta.txt"
  if [ "$alive" -lt "$N" ]; then
    echo "E1-$VICTIM-$N: HOGS_FAILED only $alive of $N hogs are running; see hogs.err" > "$OUT/summary.txt"
    cat "$OUT/hogs.err" 2>/dev/null
    exit 3
  fi
}

# Total CPU time (ns) of all the hogs, from the first field of /proc/PID/schedstat.
hogs_run_ns() {
  local p v t=0
  for p in $HOGS; do
    v=$(cut -d' ' -f1 /proc/$p/schedstat 2>/dev/null)
    t=$((t + ${v:-0}))
  done
  echo "$t"
}

cleanup() {
  # kill the hogs and wait for them, move this shell back to the root group, remove the cgroups
  [ -n "$HOGS" ] && kill -9 $HOGS 2>/dev/null
  wait 2>/dev/null
  echo $$ > "$CG/cgroup.procs" 2>/dev/null
  local g
  for g in victim $ATTACKERS ctl; do rmdir "$CG/$g" 2>/dev/null; done
}
trap cleanup EXIT

# The victim ends by itself after SECONDS_RUN and prints its summary then, so it is waited for, not killed. Unless it is
# starved (a hog above it): after SECONDS_RUN + GRACE it is killed and the run is recorded as STUCK, which is a result.
run_victim() {
  sh -c "echo \$\$ > $CG/victim/cgroup.procs; exec $BIN/ot-loop -c $CPU -P $POLICY -p $PRIO -T $PERIOD_US -C $WORK_US -s $SECONDS_RUN -D $DISTURBANCE_S -l E1-$VICTIM-$N -o $OUT/ot-loop.csv" > "$OUT/summary.txt" 2>&1 & # summary goes to summary.txt, the CSV to ot-loop.csv
  local vpid=$! t0 now
  t0=$(cut -d. -f1 /proc/uptime)
  echo "uptime_s victim_run_ns hogs_run_ns" > "$OUT/share.csv"
  while kill -0 "$vpid" 2>/dev/null; do          # CPU time of the victim and of the hogs, once per second
    echo "$(cut -d' ' -f1 /proc/uptime) $(cut -d' ' -f1 /proc/$vpid/schedstat 2>/dev/null) $(hogs_run_ns)" >> "$OUT/share.csv"
    now=$(cut -d. -f1 /proc/uptime)
    if [ $((now - t0)) -ge $((SECONDS_RUN + GRACE)) ]; then
      kill -9 "$vpid" 2>/dev/null
      echo "E1-$VICTIM-$N: STUCK victim did not finish within $((SECONDS_RUN + GRACE)) s (policy=$POLICY profile=$PROFILE)" >> "$OUT/summary.txt"
      break
    fi
    sleep 1
  done
  wait "$vpid" 2>/dev/null
}

mkdir -p "$OUT"
: > "$OUT/hogs.err"
build_bins
setup_cgroups
apply_profile
{
  date; uname -a; cat /proc/cmdline
  echo "profile=$PROFILE victim=$VICTIM policy=$POLICY prio=$PRIO hogs=$N cpu=$CPU hog_cgroups=$HOG_CGROUPS"
  echo "hog_cpu=$HOG_CPU ctl_cpu=$CTL_CPU"
  echo "period_us=$PERIOD_US work_us=$WORK_US seconds=$SECONDS_RUN grace=$GRACE disturbance_s=$DISTURBANCE_S"
  case $PROFILE in
    s1) echo "s1_victim_weight=$S1_VICTIM_WEIGHT s1_hog_weight=$S1_HOG_WEIGHT s1_hog_cpu_max=$(echo "$S1_HOG_CPU_MAX" | tr ' ' '/')" ;;
    s2) r=$S2_ROOT_RT; v=$S2_VICTIM_RT; [ "$VICTIM" = vr ] || v=none
        echo "s2_root_rt=$(echo "$r" | tr ' ' '/') s2_victim_rt=$(echo "$v" | tr ' ' '/')" ;;
    s3) r=$S2_ROOT_RT; v=$S2_VICTIM_RT; [ "$VICTIM" = vr ] || v=none
        echo "s1_victim_weight=$S1_VICTIM_WEIGHT s1_hog_weight=$S1_HOG_WEIGHT s1_hog_cpu_max=$(echo "$S1_HOG_CPU_MAX" | tr ' ' '/')"
        echo "s2_root_rt=$(echo "$r" | tr ' ' '/') s2_victim_rt=$(echo "$v" | tr ' ' '/')" ;;
  esac
  echo "clocksource=$(cat /sys/devices/system/clocksource/clocksource0/current_clocksource 2>/dev/null)"
} > "$OUT/meta.txt"
snap before
start_hogs
check_hogs
run_victim
snap after
cat "$OUT/summary.txt"
echo "results in $OUT"
