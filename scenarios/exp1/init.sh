#!/bin/busybox sh
# /init of the QEMU guest. Runs as PID 1 inside the initramfs built by tools/qemu/run_vm_v3.sh.
# The job (arguments of the runner) is in /job and its settings (PROFILE, PERIOD_US, ...) in /job.env. Results are printed
# on the serial console between @@@FILE markers, because the guest filesystem is gone when it powers off;
# run_vm_v3.sh cuts them into files on the host. Files over 20 KB are sent gzip+base64 (*.gz.b64) and decoded there.
/bin/busybox --install -s /bin
mount -t proc proc /proc
mount -t sysfs sysfs /sys
mount -t devtmpfs devtmpfs /dev
mount -t debugfs none /sys/kernel/debug 2>/dev/null
mkdir -p /cg /out
mount -t cgroup2 none /cg

echo "== Linux $(uname -r)"
echo "== cmdline: $(cat /proc/cmdline)"
echo "== cpus: $(nproc)  clocksource: $(cat /sys/devices/system/clocksource/clocksource0/current_clocksource)"

. /job.env
BIN=/bin CG=/cg OUT=/out/run sh /e1.sh $(cat /job)
echo "== e1 exit code $?"

# the kernel prints on the same console as the dump (a message in the middle of a base64 stream broke one CSV):
# only emergencies on the console from here on; everything stays in the kernel ring buffer
echo "1 4 1 7" > /proc/sys/kernel/printk
for f in /out/run/*; do
  n=$(basename "$f")
  if [ "$(wc -c < "$f")" -gt 20000 ]; then
    echo "@@@FILE $n.gz.b64"
    gzip -c "$f" | base64
  else
    echo "@@@FILE $n"
    cat "$f"
  fi
  echo "@@@END"
done

echo "== done"
sleep 3                          # the serial port is slow: let the output drain before powering off
echo o > /proc/sysrq-trigger     # power off; with -no-reboot QEMU then exits
sleep 5
