#!/usr/bin/env bash
# Install the battery state saver/restorer (fork/battery) on the CMF Phone 1.
# Works on kernel 6.1 and mainline 7.3. Safe to run again.
set -euo pipefail
HERE=$(cd "$(dirname "$(realpath "$0")")" && pwd)

if [[ $(id -u) -ne 0 ]]; then
    exec sudo bash "$0" "$@"
fi

install -Dm755 "$HERE/tetris-battery-state.sh" /usr/local/lib/tetris-battery/tetris-battery-state.sh
for u in tetris-battery-state.service tetris-battery-save.service tetris-battery-save.timer; do
    install -Dm644 "$HERE/systemd/$u" "/etc/systemd/system/$u"
done
systemctl daemon-reload
systemctl enable tetris-battery-state.service tetris-battery-save.timer
systemctl restart tetris-battery-save.timer
# restore only makes sense at boot; just (re)arm the shutdown save
systemctl start tetris-battery-state.service || true
/usr/local/lib/tetris-battery/tetris-battery-state.sh save || true
echo "tetris-battery-state installed: saves every 5 min and at shutdown, restores on 7.3 boot"
systemctl --no-pager --lines=5 status tetris-battery-state.service tetris-battery-save.timer || true
