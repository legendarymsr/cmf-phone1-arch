#!/bin/sh
# tetris-toggle-osk: show/hide the on-screen keyboard in Hyprland on the CMF Phone 1.
#   tetris-toggle-osk          toggle
#   tetris-toggle-osk --start  start the keyboard hidden (Hyprland autostart)
# Prefers wvkbd-mobintl (SIGRTMIN toggles it), falls back to squeekboard over D-Bus
# (sm.puri.OSK0), and otherwise says what to install.

notify() {
    if command -v notify-send >/dev/null 2>&1; then
        notify-send -a Keyboard "On-screen keyboard" "$1"
    else
        echo "tetris-toggle-osk: $1" >&2
    fi
}

# Tokyo Night colours for wvkbd (rrggbb)
WVKBD_COLORS="--bg 1a1b26 --fg 24283b --fg-sp 1f2335 --press 7aa2f7 --press-sp 414868 \
--text c0caf5 --text-sp a9b1d6 --text-press 1a1b26 --text-press-sp c0caf5"
# Height in pixels of the keyboard surface (logical pixels)
WVKBD_HEIGHT=${WVKBD_HEIGHT:-320}

start_wvkbd_hidden() {
    # shellcheck disable=SC2086
    wvkbd-mobintl -H "$WVKBD_HEIGHT" --hidden $WVKBD_COLORS >/dev/null 2>&1 &
}

squeek_visible() {
    busctl --user get-property sm.puri.OSK0 /sm/puri/OSK0 sm.puri.OSK0 Visible 2>/dev/null |
        awk '{print $2}'
}

squeek_set() {
    busctl --user call sm.puri.OSK0 /sm/puri/OSK0 sm.puri.OSK0 SetVisible b "$1" >/dev/null 2>&1
}

if [ "$1" = "--start" ]; then
    if command -v wvkbd-mobintl >/dev/null 2>&1; then
        pgrep -x wvkbd-mobintl >/dev/null 2>&1 || start_wvkbd_hidden
    elif command -v squeekboard >/dev/null 2>&1; then
        pgrep -x squeekboard >/dev/null 2>&1 || squeekboard >/dev/null 2>&1 &
    fi
    exit 0
fi

if command -v wvkbd-mobintl >/dev/null 2>&1; then
    if pgrep -x wvkbd-mobintl >/dev/null 2>&1; then
        pkill -SIGRTMIN -x wvkbd-mobintl
    else
        # Not running yet: start it visible
        # shellcheck disable=SC2086
        wvkbd-mobintl -H "$WVKBD_HEIGHT" $WVKBD_COLORS >/dev/null 2>&1 &
    fi
    exit 0
fi

if command -v squeekboard >/dev/null 2>&1 || [ -n "$(squeek_visible)" ]; then
    if ! pgrep -x squeekboard >/dev/null 2>&1; then
        squeekboard >/dev/null 2>&1 &
        i=0
        while [ $i -lt 20 ] && [ -z "$(squeek_visible)" ]; do sleep 0.1; i=$((i + 1)); done
    fi
    if [ "$(squeek_visible)" = "true" ]; then
        squeek_set false || notify "Could not hide squeekboard over D-Bus."
    else
        squeek_set true || notify "Could not show squeekboard over D-Bus."
    fi
    exit 0
fi

notify "No on-screen keyboard installed. Install squeekboard (pacman -S squeekboard) or wvkbd (AUR)."
exit 0
