#!/bin/bash
# run_vm_v3.sh - boot one kernel in QEMU, run an experiment in it and collect the result files on the host.
#
# VERSION 3 of run_vm_v2.sh (kept unchanged). ADDED: profile s3 (S2 and S1 together, see scenarios/exp1/e1_v3.sh), which runs on
# the hcbs kernel with the same boot command line as s2 (kcmd s2; lib/boot.sh is not changed), and the default RUNNER is e1_v3.sh.
# The rest is run_vm_v2.sh, quoted below.
#
# run_vm_v2.sh - boot one kernel in QEMU, run an experiment in it and collect the result files on the host.
#
# VERSION 2 of run_vm.sh, built on top of it. run_vm.sh is kept unchanged (its copy on the Dell produced the S0 matrices
# of 25-26 Oct 2026).
#
# ADDED compared to run_vm.sh:
#   1. EXP and RUNNER (defaults exp1 and e1_v2.sh): it runs scenarios/<EXP>/<RUNNER>, copied into the guest as /e1.sh, so
#      the same launcher runs any experiment script (run_vm.sh always runs e1.sh). The results go to results/<EXP>/.
#   2. Profiles s1 and s2 are accepted (run_vm.sh refuses everything but s0). It refuses RUNNER=e1.sh with a profile other
#      than s0, and a profile on the wrong kernel (s2 needs hcbs; s0 and s1 need vanilla; ALLOW_KERNEL_MISMATCH=1 overrides).
#   3. job.env forwards the profile settings into the guest: GRACE, S1_VICTIM_WEIGHT, S1_HOG_WEIGHT, S1_HOG_CPU_MAX,
#      S2_ROOT_RT, S2_VICTIM_RT (only the ones that are set).
#   4. host-run.txt also records the runner and the launcher, and scripts.sha256 lists the runner and the launcher that
#      were actually used (not always e1.sh and run_vm.sh).
# UNCHANGED: the initramfs, the QEMU command line, the vCPU pinning, the host checks, the serial dump and its decoding, the
# files and names of a run folder, the arguments (kernel profile victim hogs [timeout]).
#
# usage: ./run_vm.sh <vanilla|hcbs> <s0|s1|s2|s3> <victim vr|vn> <hogs> [timeout_s]
#   e.g. ./run_vm.sh vanilla s0 vr 8
#        PERIOD_US=2000 WORK_US=200 SECONDS_RUN=60 ./run_vm.sh vanilla s0 vn 8
#        HOG_CGROUPS=each ./run_vm.sh vanilla s0 vn 8       (each hog in its own cgroup)
#        ./run_vm_v2.sh vanilla s1 vn 8                     (profile S1: weights and limits on the vanilla kernel)
#        ./run_vm_v2.sh hcbs s2 vn 8                        (profile S2: the HCBS kernel, cgroups at the default max)
#        RUNNER=e1.sh ./run_vm_v2.sh vanilla s0 vn 8        (the original runner; it only knows s0)
#        EXP=exp2 RUNNER=e2.sh ./run_vm_v2.sh ...           (another experiment: scenarios/exp2/e2.sh, results/exp2/)
#
# Builds an initramfs with: busybox (static), spin and ot-loop (compiled static here, since the guest has no gcc),
# e1.sh, and the job file. The guest prints the result files on the serial console; this script cuts them into
#   <csl-workshop>/results/<EXP>/<victim>/<kernel>-<profile>-<victim>-<hogs>-<layout>-T<period_us>-<timestamp>/
# together with the full serial log (serial.log), the QEMU command line, the host state of that moment, the
# kernel .info (commit, config and image hashes) and the hashes of the scripts used (scripts.sha256).
#
# Environment (defaults in brackets):
#   KBUILDS   folder with <name>/bzImage     [$HOME/kbuilds]
#   VCPUS     guest vCPUs                    [3]     vCPU i is pinned to host CPU i+1; host CPU 0 keeps QEMU and the host
#   MEM       guest memory                   [1G]
#   PERIOD_US, WORK_US, SECONDS_RUN : victim period, work per cycle and run length  [10000, 1000, 30]
#   timeout (5th argument)           [SECONDS_RUN + 60]: boot, run, and the slow serial dump of the CSV
#   ISOL_CPUS, HUGEPAGES, RCU_PRIO, TSC_RELIABLE : see lib/boot.sh
# Needs: gcc cpio gzip busybox (static) qemu-system-x86_64 timeout taskset, and /dev/kvm (sudo if it is not writable).
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
. "$ROOT/lib/boot.sh" # mount boot.sh functions and parameters as variables

kernel=${1:?usage: run_vm.sh <vanilla|hcbs> <s0|s1|s2> <vr|vn> <hogs> [timeout_s]}
profile=${2:?profile s0|s1|s2|s3}
victim=${3:?victim vr|vn}
hogs=${4:?number of hogs}
# Which experiment and runner go into the guest: scenarios/<EXP>/<RUNNER>, by default scenarios/exp1/e1_v2.sh.
# RUNNER=e1.sh runs the original runner, which only knows profile s0. Whatever the runner is, it is copied as /e1.sh.
EXP=${EXP:-exp1}
RUNNER=${RUNNER:-e1_v3.sh}
[ -f "$ROOT/scenarios/$EXP/$RUNNER" ] || { echo "runner not found: scenarios/$EXP/$RUNNER" >&2; exit 1; }
[ "$RUNNER" != e1.sh ] || [ "$profile" = s0 ] || { echo "e1.sh only knows profile s0; use e1_v2.sh" >&2; exit 1; }
# a profile needs its kernel: s2 = HCBS, s0 and s1 = vanilla
case $profile in s2|s3) want=hcbs ;; *) want=vanilla ;; esac
[ "$kernel" = "$want" ] || [ "${ALLOW_KERNEL_MISMATCH:-}" = 1 ] || { echo "profile $profile runs on the $want kernel, not $kernel (ALLOW_KERNEL_MISMATCH=1 to override)" >&2; exit 1; }
HOG_CGROUPS=${HOG_CGROUPS:-one}
PERIOD_US=${PERIOD_US:-10000}
WORK_US=${WORK_US:-1000}
SECONDS_RUN=${SECONDS_RUN:-30}
tmo=${5:-$((SECONDS_RUN + 60))}
KBUILDS=${KBUILDS:-$HOME/kbuilds}
VCPUS=${VCPUS:-3}
MEM=${MEM:-1G}
bz=$KBUILDS/$kernel/bzImage

for t in gcc cpio gzip busybox qemu-system-x86_64 timeout taskset; do
  command -v "$t" >/dev/null 2>&1 || { echo "missing tool: $t" >&2; exit 1; }
done
[ -f "$bz" ] || { echo "kernel image not found: $bz" >&2; exit 1; }
kp=$profile; [ "$profile" = s3 ] && kp=s2      # s3 uses the boot line of s2 (HCBS kernel, isolation recipe)
append=$(kcmd "$kp") || exit 1
bb=$(command -v busybox)
ldd "$bb" 2>&1 | grep -q "not a dynamic" || { echo "busybox ($bb) is not static; install a static one (busybox-static)" >&2; exit 1; }
[ -w /dev/kvm ] || echo "warning: /dev/kvm is not writable by you; QEMU will fail or be very slow (try sudo)" >&2

W=$(mktemp -d) || exit 1
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/rootfs"/{bin,proc,sys,dev,cg,out}
for b in spin ot-loop; do
  gcc -O2 -static -o "$W/rootfs/bin/$b" "$ROOT/tools/$b.c" || exit 1
done
cp "$bb" "$W/rootfs/bin/busybox"
cp "$ROOT/scenarios/$EXP/$RUNNER" "$W/rootfs/e1.sh"
cp "$ROOT/scenarios/exp1/init.sh" "$W/rootfs/init"; chmod +x "$W/rootfs/init"
echo "$victim $hogs" > "$W/rootfs/job"
{ printf 'export PROFILE=%s PERIOD_US=%s WORK_US=%s SECONDS_RUN=%s HOG_CGROUPS=%s\n' "$profile" "$PERIOD_US" "$WORK_US" "$SECONDS_RUN" "$HOG_CGROUPS"
  for v in GRACE S1_VICTIM_WEIGHT S1_HOG_WEIGHT S1_HOG_CPU_MAX S2_ROOT_RT S2_VICTIM_RT; do
    [ -n "${!v:-}" ] && printf "export %s='%s'\n" "$v" "${!v}"
  done; } > "$W/rootfs/job.env"
(cd "$W/rootfs" && find . -print0 | cpio --null -o --format=newc 2>/dev/null | gzip -9 > "$W/initramfs.cpio.gz") || exit 1

run=$ROOT/results/$EXP/$victim/$kernel-$profile-$victim-$hogs-$HOG_CGROUPS-T$PERIOD_US-$(date +%Y%m%d-%H%M%S)
mkdir -p "$run"
cmd=(qemu-system-x86_64 -enable-kvm -cpu host -smp "$VCPUS" -m "$MEM" -nographic -no-reboot -nic none -name vm,debug-threads=on
     -kernel "$bz" -initrd "$W/initramfs.cpio.gz" -append "$append" -pidfile "$W/qemu.pid")
{ echo "kernel=$kernel profile=$profile victim=$victim hogs=$hogs vcpus=$VCPUS mem=$MEM"
  echo "period_us=$PERIOD_US work_us=$WORK_US seconds=$SECONDS_RUN hog_cgroups=$HOG_CGROUPS runner=$EXP/$RUNNER launcher=$(basename "$0") timeout=$tmo"
  echo "image=$bz sha256=$(sha256sum "$bz" | cut -d' ' -f1)"
  echo "append=$append"; echo "${cmd[*]}"; } > "$run/host-run.txt"
"$ROOT/tools/host/host_state.sh" > "$run/host-state.txt" 2>&1
[ -f "$ROOT/kernels/$kernel.info" ] && cp "$ROOT/kernels/$kernel.info" "$run/kernel.info" || echo "warning: $ROOT/kernels/$kernel.info not found" >&2
( cd "$ROOT" && sha256sum scenarios/$EXP/$RUNNER scenarios/exp1/init.sh tools/qemu/$(basename "$0") lib/boot.sh tools/spin.c tools/ot-loop.c ) > "$run/scripts.sha256"

echo "booting $kernel/$profile (timeout ${tmo}s), results in $run"
# QEMU and its helper threads stay on host CPU 0; the vCPU threads are moved to host CPUs 1.. once they exist.
timeout "$tmo" taskset -c 0 "${cmd[@]}" > "$run/serial.log" 2>&1 < /dev/null &
tpid=$!
# QEMU writes its PID to the pidfile; wait until the vCPU threads (named "CPU n/KVM") exist, then pin them.
qpid=""; pinned=0
for _ in $(seq 1 100); do
  [ -s "$W/qemu.pid" ] && qpid=$(cat "$W/qemu.pid")
  if [ -n "$qpid" ] && [ -d "/proc/$qpid/task" ]; then
    nvcpu=$(cat /proc/$qpid/task/*/comm 2>/dev/null | grep -c '^CPU [0-9]*/KVM$')
    [ "$nvcpu" -ge "$VCPUS" ] && break
  fi
  sleep 0.1
done
if [ -n "$qpid" ]; then
  for t in /proc/$qpid/task/*; do
    n=$(sed -n 's|^CPU \([0-9]*\)/KVM$|\1|p' "$t/comm" 2>/dev/null)
    [ -n "$n" ] || continue
    if taskset -cp $((n + 1)) "$(basename "$t")" > /dev/null 2>&1; then
      echo "pin: vCPU $n (tid $(basename "$t")) -> host CPU $((n + 1))" >> "$run/host-run.txt"; pinned=$((pinned + 1))
    fi
  done
fi
if [ "$pinned" -ne "$VCPUS" ]; then
  echo "PIN FAILED: $pinned of $VCPUS vCPU threads pinned (qemu pid '${qpid}'); this run is NOT valid for isolation claims" | tee -a "$run/host-run.txt" >&2
fi
wait "$tpid"; rc=$?
[ $rc -eq 124 ] && echo "NOTE: timed out after ${tmo}s; see $run/serial.log" >&2
echo "qemu exit code $rc" >> "$run/host-run.txt"

# cut the files out of the serial log
tr -d '\r' < "$run/serial.log" | awk -v d="$run" '
  /^@@@FILE /{f=d"/"$2; next}
  /^@@@END/{f=""; next}
  f{print > f}'
# files sent compressed: decode them
for z in "$run"/*.gz.b64; do
  [ -f "$z" ] || continue
  # a kernel message can land in the middle of the stream on the shared console: keep only the base64 lines
  if grep '^[A-Za-z0-9+/=]*$' "$z" | base64 -d 2>/dev/null | gunzip > "${z%.gz.b64}" 2>/dev/null && [ -s "${z%.gz.b64}" ]; then rm "$z"
  else echo "WARNING: could not decode $z (truncated serial dump?)" | tee -a "$run/host-run.txt" >&2; fi
done
grep -q '^== done' "$run/serial.log" || echo "WARNING: serial log has no '== done': the guest output is truncated or the guest crashed (see $run/serial.log)" | tee -a "$run/host-run.txt" >&2
ls "$run"
