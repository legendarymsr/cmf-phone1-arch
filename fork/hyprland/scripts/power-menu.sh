#!/bin/sh
# tetris-power-menu: touch-friendly power menu (fuzzel --dmenu) for Hyprland on the CMF Phone 1.

notify() {
    if command -v notify-send >/dev/null 2>&1; then
        notify-send -a Power "Power menu" "$1"
    else
        echo "tetris-power-menu: $1" >&2
    fi
}

SCREEN_OFF="󰶐  Screen off"
TO_61="󰑓  Switch to kernel 6.1 & reboot"
REBOOT="󰜉  Reboot"
POWEROFF="󰐥  Power off"
EXIT_HYPR="󰍃  Exit Hyprland"

menu="$SCREEN_OFF"
if command -v tetris-kernel >/dev/null 2>&1; then
    menu="$menu
$TO_61"
fi
menu="$menu
$REBOOT
$POWEROFF
$EXIT_HYPR"

choice=$(printf '%s\n' "$menu" | fuzzel --dmenu --prompt "Power: " --lines 5)

case $choice in
    "$SCREEN_OFF")
        hyprctl dispatch 'hl.dsp.dpms({ action = "disable" })' >/dev/null
        ;;
    "$TO_61")
        if sudo -n tetris-kernel use 6.1; then
            systemctl reboot
        else
            notify "Could not switch to 6.1 without a sudo password. Run in a terminal: sudo tetris-kernel use 6.1 && sudo reboot"
        fi
        ;;
    "$REBOOT")
        systemctl reboot
        ;;
    "$POWEROFF")
        systemctl poweroff
        ;;
    "$EXIT_HYPR")
        hyprctl dispatch 'hl.dsp.exit()' >/dev/null
        ;;
esac
exit 0
