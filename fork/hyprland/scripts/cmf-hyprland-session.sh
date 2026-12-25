#!/bin/sh
# cmf-hyprland-session: ExecStart of cmf-hyprland-73.service (runs as alarm on tty1).
# Starts Hyprland through start-hyprland when the package ships it (recommended by
# Hyprland), otherwise Hyprland directly.

export XDG_SESSION_TYPE=wayland
export XDG_SESSION_DESKTOP=Hyprland
export XDG_CURRENT_DESKTOP=Hyprland
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
: "${DBUS_SESSION_BUS_ADDRESS:=unix:path=$XDG_RUNTIME_DIR/bus}"
export DBUS_SESSION_BUS_ADDRESS

# Make sure the per-user runtime dir exists (pam_systemd normally creates it)
[ -d "$XDG_RUNTIME_DIR" ] || { mkdir -p "$XDG_RUNTIME_DIR" && chmod 700 "$XDG_RUNTIME_DIR"; }

if [ -n "$XDG_SESSION_ID" ]; then
    systemctl --user import-environment XDG_SESSION_ID 2>/dev/null
fi

if command -v start-hyprland >/dev/null 2>&1; then
    exec start-hyprland
fi
exec Hyprland
