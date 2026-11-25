#!/bin/bash
# Report (and optionally set) the platform settings that must be the same for every run on the Dell:
# governor, turbo, idle states, clocksource, TSC flags, huge pages, SMI count. Read-only by default.
#
# usage: ./host_state.sh                 print the state (no changes)
#        sudo ./host_state.sh --apply    also set: governor=performance, turbo off, idle states deeper than C1 disabled
#
# What this script cannot do: BIOS/firmware settings (C-states in the BIOS, Turbo, power balancing, SMI sources).
# Those are changed in the BIOS setup by hand; write down what was set. Settings of the hypervisor side (pinning the
# vCPU threads of QEMU to host cores, isolating those cores on the host) are not covered here either.
# Output goes to stdout: save it next to the results (host.txt).

set -u  # avoids mistyped or uninitialized variable

APPLY=0; [ "${1:-}" = "--apply" ] && APPLY=1
[ $APPLY = 1 ] && [ "$(id -u)" -ne 0 ] && { echo "--apply needs root" >&2; exit 1; }

echo "== $(date -Is) $(hostname)"
echo "kernel:  $(uname -r)"
echo "cpu:     $(grep -m1 'model name' /proc/cpuinfo | cut -d: -f2- | sed 's/^ //')   ($(nproc) CPUs)" #  cpuinfo has one line per CPU, but the model name is the same for all of them
echo "cmdline: $(cat /proc/cmdline)" # kernel boot parameters, e.g. isolcpus=, nohz_full=, rcu_nocbs=, tsc=reliable, etc.

echo "== TSC (CPU flags; nonstop_tsc is a flag, not a boot parameter)"
for f in constant_tsc nonstop_tsc tsc_reliable; do
  grep -m1 -qw "$f" /proc/cpuinfo && echo "  $f: yes" || echo "  $f: no"
done
echo "  clocksource: $(cat /sys/devices/system/clocksource/clocksource0/current_clocksource 2>/dev/null) (available: $(cat /sys/devices/system/clocksource/clocksource0/available_clocksource 2>/dev/null))"

echo "== frequency"
echo "  governors: $(sort -u /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor 2>/dev/null | tr '\n' ' ')"
for f in /sys/devices/system/cpu/intel_pstate/status /sys/devices/system/cpu/intel_pstate/no_turbo /sys/devices/system/cpu/cpufreq/boost; do
  [ -r "$f" ] && echo "  $(basename "$(dirname "$f")")/$(basename "$f"): $(cat "$f")"
done

echo "== idle states of cpu0 (disable=1 means off)"
for s in /sys/devices/system/cpu/cpu0/cpuidle/state*; do
  [ -d "$s" ] && echo "  $(basename "$s") $(cat "$s/name") disable=$(cat "$s/disable")"
done

echo "== memory"
echo "  THP: $(cat /sys/kernel/mm/transparent_hugepage/enabled 2>/dev/null)"
grep -E 'HugePages_Total|Hugepagesize' /proc/meminfo | sed 's/^/  /'

echo "  KSM run: $(cat /sys/kernel/mm/ksm/run 2>/dev/null) (0 off, 1 on, 2 off and unmerged)"

echo "== BIOS-controlled settings (read-only; they cannot be set from here, a power cut may reset them)"
echo "  smt: control=$(cat /sys/devices/system/cpu/smt/control 2>/dev/null) active=$(cat /sys/devices/system/cpu/smt/active 2>/dev/null) threads_per_core=$(lscpu 2>/dev/null | awk -F: '/Thread\(s\) per core/{gsub(/ /,"",$2); print $2}') online=$(cat /sys/devices/system/cpu/online)"
echo "  bios: $(cat /sys/class/dmi/id/bios_version 2>/dev/null) $(cat /sys/class/dmi/id/bios_date 2>/dev/null)  microcode: $(grep -m1 microcode /proc/cpuinfo | cut -d: -f2)"
modprobe msr 2>/dev/null
if command -v rdmsr >/dev/null 2>&1 && [ -r /dev/cpu/0/msr ]; then
  m=$(rdmsr -a 0x1a0 2>/dev/null | sed 's/^CPU [0-9]*: *//' | sort -u | tr '\n' ' ')
  echo "  msr 0x1a0 (IA32_MISC_ENABLE, hex, distinct values over all CPUs): $m"
  case "$m" in *" "?*) echo "  WARNING: CPUs differ in 0x1a0" ;; esac
  v=$(rdmsr 0x1a0 2>/dev/null | head -1)
  if [ -n "$v" ]; then
    if (( (0x$v >> 38) & 1 )); then echo "  turbo: OFF (bit 38 of 0x1a0 set)"; else echo "  turbo: ON (bit 38 of 0x1a0 clear): set it off in the BIOS"; fi
    if (( (0x$v >> 16) & 1 )); then echo "  EIST (SpeedStep): on (bit 16)"; else echo "  EIST (SpeedStep): off"; fi
  fi
else
  echo "  msr 0x1a0: not read (needs root, msr-tools and the msr module); turbo state unknown"
fi
echo "  cpu MHz now (min/max over CPUs): $(grep 'cpu MHz' /proc/cpuinfo | awk '{print $4}' | sort -n | sed -n '1p;$p' | tr '\n' ' ')"
echo "  thermal throttle counts (distinct values): $(cat /sys/devices/system/cpu/cpu*/thermal_throttle/*_throttle_count 2>/dev/null | sort -u | tr '\n' ' ')"
if command -v dmidecode >/dev/null 2>&1 && [ "$(id -u)" -eq 0 ]; then
  echo "  memory modules: $(dmidecode -t memory 2>/dev/null | grep -E '^\s*(Size|Speed|Configured Memory Speed):' | grep -v 'No Module' | tr -s ' ' | tr '\n' ';')"
fi

echo "== SMI"
if command -v turbostat >/dev/null 2>&1; then
  echo "  turbostat found: run 'sudo turbostat --quiet --show SMI --interval 5 sleep 5' and record the SMI column"
else
  echo "  turbostat not installed: the SMI count is not recorded (BIOS SMI sources stay unknown)"
fi

if [ $APPLY = 1 ]; then
  echo "== applying"
  n=0
  for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do [ -w "$g" ] && echo performance > "$g" && n=$((n+1)); done
  if [ $n -gt 0 ]; then echo "  governor -> performance ($n CPUs)"; else echo "  governor: no cpufreq here, frequency is set by the BIOS"; fi
  if [ -w /sys/kernel/mm/ksm/run ]; then echo 2 > /sys/kernel/mm/ksm/run; echo "  ksm off and unmerged (ksm/run=2)"; fi
  if [ -w /sys/devices/system/cpu/intel_pstate/no_turbo ]; then echo 1 > /sys/devices/system/cpu/intel_pstate/no_turbo; echo "  turbo off (intel_pstate/no_turbo=1)"
  elif [ -w /sys/devices/system/cpu/cpufreq/boost ]; then echo 0 > /sys/devices/system/cpu/cpufreq/boost; echo "  boost off (cpufreq/boost=0)"
  else echo "  turbo: no switch found here, set it in the BIOS"; fi
  for s in /sys/devices/system/cpu/cpu*/cpuidle/state*; do
    [ -d "$s" ] || continue
    case "$(cat "$s/name")" in POLL|C1|C1E) ;; *) echo 1 > "$s/disable" ;; esac
  done
  echo "  idle states other than POLL/C1/C1E disabled (resets at reboot)"
fi
