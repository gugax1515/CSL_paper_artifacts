#!/bin/bash
# Kernel command lines of the profiles. Source this file, then: kcmd s0|s1|s2
#
#   all profiles (platform, identical so that it cannot explain a difference):
#       console, panic, init, tsc=reliable, hugepages
#   s1 and s2 (the isolation recipe; the placement of the victim is part of the profile):
#       isolcpus, nohz_full, rcu_nocbs on the isolated CPUs
#   s0 : nothing more (the plain status quo)
#
# Values to decide are variables, so they are changed in one place and recorded in meta.txt with /proc/cmdline.
#   ISOL_CPUS   CPUs of the guest to isolate                 [1,2]   (3 vCPUs, see run_vm.sh: 0 stays housekeeping; with 4 vCPUs use 2,3)
#   HUGEPAGES   2 MB huge pages reserved at boot (0 = none)  [64]    (128 MB of the 1 GB guest; no effect expected on a CPU attack)
#   TSC_RELIABLE 1 = add tsc=reliable                        [1]     (only matters if the tsc clocksource is used; record the clocksource)
#   RCU_PRIO    value of rcutree.kthread_prio, empty = unset []     (open decision of plan-v3: all profiles or only E8)
#
# Note: with rcu_nocbs the E8 result (51.7 s against 2.1 s with rcutree.kthread_prio=20) was measured WITHOUT it:
# rerun E8 on s1/s2 with this line before quoting it.

ISOL_CPUS=${ISOL_CPUS:-1,2}
HUGEPAGES=${HUGEPAGES:-64}
TSC_RELIABLE=${TSC_RELIABLE:-1}
RCU_PRIO=${RCU_PRIO:-}

kcmd() {
  local profile=$1 line="console=ttyS0 panic=-1 rdinit=/init"
  [ "$TSC_RELIABLE" = 1 ] && line="$line tsc=reliable"
  [ "${HUGEPAGES:-0}" -gt 0 ] && line="$line hugepages=$HUGEPAGES"
  [ -n "$RCU_PRIO" ] && line="$line rcutree.kthread_prio=$RCU_PRIO"
  case $profile in
    s0) ;;
    s1|s2) line="$line isolcpus=$ISOL_CPUS nohz_full=$ISOL_CPUS rcu_nocbs=$ISOL_CPUS" ;;
    *) echo "kcmd: profile must be s0, s1 or s2" >&2; return 1 ;;
  esac
  echo "$line"
}
