#!/usr/bin/env bash
# One test boot of the mainline kernel on slot b, from the running vendor system (debug boot
# set on slot b, memlog.ko built for it in ~/build on the phone):
#   1. clear the RAM log area, reboot into fastboot
#   2. flash out/boot73-{boot,vendor_boot}.img, boot; the test initramfs ends in fastboot
#   3. flash the debug boot set back, boot the vendor system, read the RAM log
# The RAM log has the init's copies (first 3 MiB) and the kernel's ramoops console (4th MiB,
# from the shim's command line), which also covers a run that hangs before the init.
# If the phone is in fastboot at the start, it first boots the vendor system.
#   mainline/test/boot73/run-test.sh <n>   -> out/boot73-log-<n>.txt, out/boot73-console-<n>.txt
set -euo pipefail
R=$(realpath "$(dirname "$0")/../../..")
N=${1:?usage: run-test.sh <n>}
SSH=$R/scripts/phone-ssh.sh
OUT=$R/out
# the phone's network needs cdc_ncm on the PC; after a kernel update without a reboot its file is gone
grep -q '^cdc_ncm ' /proc/modules || modinfo cdc_ncm >/dev/null 2>&1 ||
    { echo "no cdc_ncm module for the PC's running kernel $(uname -r): reboot the PC" >&2; exit 1; }
memlog() { # memlog <shell command using /sys/kernel/debug/memlog>
    timeout 60 "$SSH" "echo alarm | sudo -S -p '' sh -c 'mount -t debugfs none /sys/kernel/debug 2>/dev/null; insmod /home/alarm/build/memlog.ko size=0x400000 && { $1; }; rmmod memlog'"
}
to_fastboot() {
    timeout 15 "$SSH" "echo alarm | sudo -S -p '' sync; echo alarm | sudo -S -p '' python3 -c 'import ctypes; ctypes.CDLL(None).syscall(142,0xfee1dead,672274793,0xA1B2C3D4,b\"bootloader\")'" >/dev/null 2>&1 || true
    for _ in $(seq 60); do fastboot devices 2>/dev/null | grep -q . && return; sleep 3; done
    echo "no fastboot" >&2; exit 1
}
back_to_vendor() {
    fastboot flash boot_b "$OUT/debug-boot.img"
    fastboot flash vendor_boot_b "$OUT/debug-vendor_boot.img"
    fastboot reboot
    for _ in $(seq 60); do timeout 8 "$SSH" true 2>/dev/null && return; sleep 5; done
    echo "vendor system not up" >&2; exit 1
}
fastboot devices 2>/dev/null | grep -q . && back_to_vendor
memlog "head -c 4194304 /dev/zero > /sys/kernel/debug/memlog"
to_fastboot
fastboot flash boot_b "$OUT/boot73-boot.img"
fastboot flash vendor_boot_b "$OUT/boot73-vendor_boot.img"
fastboot reboot
t0=$(date +%s)
# a run that hangs ends through the softdog's panic in a warm reboot into fastboot; a reset
# by the hardware watchdog instead boots the test kernel again, until LK gives up and enters
# fastboot by itself after about 5 min (the RAM log is lost then)
sleep 20
for _ in $(seq 480); do fastboot devices 2>/dev/null | grep -q . && break; sleep 5; done
echo "== back in fastboot after $(( $(date +%s) - t0 )) s"
back_to_vendor
memlog "cat /sys/kernel/debug/memlog > /tmp/memlog.bin"
timeout 60 "$SSH" "cat /tmp/memlog.bin" > "$OUT/boot73-memlog-$N.bin"
python3 "$R/mainline/test/boot73/read-memlog.py" "$OUT/boot73-memlog-$N.bin" "$OUT/boot73-log-$N.txt" \
    "$OUT/boot73-console-$N.txt" || true
for f in "$OUT/boot73-log-$N.txt" "$OUT/boot73-console-$N.txt"; do
    [ -f "$f" ] && echo "== $(wc -l < "$f") lines in ${f#"$R/"}"
done
