#!/usr/bin/env bash
# While a ROOTFS=1 test boot runs (run-test.sh in another shell): waits for SSH under the 7.x
# kernel, then saves the state and two screenshots (console framebuffer, Wayland session).
#   mainline/test/boot73/live-probe.sh <n>  -> out/arch73-<n>.txt, out/arch73-<n>-{fb,shell}.png
set -uo pipefail
R=$(realpath "$(dirname "$0")/../../..")
N=${1:?usage: live-probe.sh <n>}
S=$R/scripts/phone-ssh.sh
O=$R/out/arch73-$N
su_() { timeout 40 "$S" "echo alarm | sudo -S -p '' sh -c '$1'"; }
end=$((SECONDS + ${WAIT:-900}))
until [[ $(timeout 6 "$S" uname -r 2>/dev/null) == 7.* ]]; do
    [ $SECONDS -lt $end ] || { echo "no 7.x kernel on SSH" >&2; exit 1; }
    sleep 2
done
su_ 'cat /dev/fb0 | gzip -1' | gunzip > "$O-fb.raw"
magick -size 1080x2400 -depth 8 "BGRA:$O-fb.raw" -alpha off "$O-fb.png"; rm -f "$O-fb.raw"
for _ in $(seq 20); do      # the shell needs a while without a GPU
    timeout 20 "$S" 'export XDG_RUNTIME_DIR=/run/user/1000; for w in $XDG_RUNTIME_DIR/wayland-?; do [ -S $w ] && WAYLAND_DISPLAY=${w##*/} grim - && exit; done; exit 1' \
        > "$O-shell.png" 2>/dev/null && [ -s "$O-shell.png" ] && ok=$((${ok:-0} + 1))
    [ "${ok:-0}" -ge 5 ] && break       # a few in a row: the last one shows the shell drawn
    sleep 3
done
timeout 40 "$S" 'uname -a; uptime; systemctl is-system-running; systemctl --failed --no-legend --plain
    swapon --show; free -m; systemctl status tetris-phosh --no-pager -n 0
    for p in /sys/class/power_supply/*; do echo "$(basename $p) $(cat $p/capacity $p/status $p/current_now 2>/dev/null | tr "\n" " ")"; done
    for z in /sys/class/thermal/thermal_zone*; do echo "temp $(cat $z/type) $(cat $z/temp 2>&1)"; done
    for p in /sys/devices/system/cpu/cpufreq/policy*; do echo "$(basename $p) $(cat $p/related_cpus $p/scaling_driver $p/scaling_governor $p/cpuinfo_min_freq $p/cpuinfo_max_freq $p/scaling_cur_freq | tr "\n" " ")"; done
    grep -E "gpio|pmic|spmi|rcs|Volume" /proc/interrupts; grep "N: Name" /proc/bus/input/devices
    echo alarm | sudo -S -p "" journalctl -b --no-pager -t nothing-wm | tail -60' > "$O.txt" 2>&1
ls -la "$O"*
