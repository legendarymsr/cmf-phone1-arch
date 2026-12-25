#!/usr/bin/env bash
# fork/hyprland/install.sh: mobile Tokyo Night Hyprland for the CMF Phone 1 on mainline 7.3.
#
#   sudo bash fork/hyprland/install.sh              install (from 6.1 or from 7.3)
#   sudo bash fork/hyprland/install.sh --uninstall  disable the 7.3 Hyprland session again
#   bash fork/hyprland/install.sh --help
#
# Existing config files are never overwritten silently: they are moved to
# <file>.bak.<YYYYmmdd-HHMMSS> first, and the backup path is printed.
set -euo pipefail

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
TARGET_USER=${TARGET_USER:-alarm}
STAMP=$(date +%Y%m%d-%H%M%S)

UNIT=cmf-hyprland-73.service
UNIT_DST=/etc/systemd/system/$UNIT
PHOSH_DROPIN_DIR=/etc/systemd/system/tetris-phosh.service.d
PHOSH_DROPIN=$PHOSH_DROPIN_DIR/10-kernel-61-only.conf

info() { printf '\033[1;34m::\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mwarning:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }

usage() {
    sed -n '2,9p' "$HERE/install.sh" | sed 's/^# \{0,1\}//'
}

need_root() {
    [[ $EUID -eq 0 ]] || die "run as root: sudo bash fork/hyprland/install.sh $*"
}

user_home() {
    local home
    home=$(getent passwd "$TARGET_USER" | cut -d: -f6)
    [[ -n $home && -d $home ]] || die "user $TARGET_USER not found"
    printf '%s\n' "$home"
}

# Back up DST if it exists and differs from SRC, then install SRC.
install_user_file() { # install_user_file <src> <dst> <mode>
    local src=$1 dst=$2 mode=$3
    [[ -f $src ]] || die "missing $src"
    mkdir -p "$(dirname "$dst")"
    if [[ -e $dst || -L $dst ]]; then
        if [[ -f $dst && ! -L $dst ]] && cmp -s "$src" "$dst"; then
            echo "   unchanged  $dst"
            chown "$TARGET_USER:" "$dst"
            return 0
        fi
        local bak="$dst.bak.$STAMP"
        mv -- "$dst" "$bak"
        echo "   backed up  $dst -> $bak"
    fi
    install -m "$mode" -o "$TARGET_USER" -g "$(id -gn "$TARGET_USER")" "$src" "$dst"
    echo "   installed  $dst"
}

install_root_file() { # install_root_file <src> <dst> <mode>
    local src=$1 dst=$2 mode=$3
    mkdir -p "$(dirname "$dst")"
    if [[ -e $dst || -L $dst ]] && ! cmp -s "$src" "$dst"; then
        local bak="$dst.bak.$STAMP"
        cp -a -- "$dst" "$bak"
        echo "   backed up  $dst -> $bak"
    fi
    install -m "$mode" "$src" "$dst"
    echo "   installed  $dst"
}

install_packages() {
    local pkgs=(hyprland waybar fuzzel mako alacritty ttf-jetbrains-mono-nerd noto-fonts
                libnotify wireplumber brightnessctl dbus)
    info "installing packages: ${pkgs[*]}"
    pacman -S --needed --noconfirm "${pkgs[@]}" || warn "pacman could not install every package; continuing"

    if command -v wvkbd-mobintl >/dev/null 2>&1; then
        info "wvkbd-mobintl is installed (used by tetris-toggle-osk)"
    elif pacman -Si wvkbd >/dev/null 2>&1; then
        pacman -S --needed --noconfirm wvkbd || warn "could not install wvkbd"
    else
        info "wvkbd is not in the Arch Linux ARM repositories (it is in the AUR)."
        if command -v squeekboard >/dev/null 2>&1; then
            info "squeekboard is installed; tetris-toggle-osk will use it."
        else
            info "installing squeekboard as the on-screen keyboard"
            pacman -S --needed --noconfirm squeekboard ||
                warn "no on-screen keyboard installed; tetris-toggle-osk will show a notification"
        fi
    fi
}

do_install() {
    need_root
    local home cfg
    home=$(user_home)
    cfg=$home/.config
    info "kernel running now: $(uname -r) (installing works on 6.1 and on 7.3)"

    install_packages

    info "installing configs for $TARGET_USER (existing files are backed up to *.bak.$STAMP)"
    install_user_file "$HERE/hyprland.lua"        "$cfg/hypr/hyprland.lua"     644
    install_user_file "$HERE/waybar/config.jsonc" "$cfg/waybar/config.jsonc"   644
    install_user_file "$HERE/waybar/style.css"    "$cfg/waybar/style.css"      644
    install_user_file "$HERE/fuzzel/fuzzel.ini"   "$cfg/fuzzel/fuzzel.ini"     644
    install_user_file "$HERE/mako/config"         "$cfg/mako/config"           644
    # parent dirs created by root must belong to the user
    chown "$TARGET_USER:" "$cfg" "$cfg/hypr" "$cfg/waybar" "$cfg/fuzzel" "$cfg/mako" 2>/dev/null || true

    info "installing helper scripts"
    install_root_file "$HERE/scripts/toggle-osk.sh"           /usr/local/bin/tetris-toggle-osk     755
    install_root_file "$HERE/scripts/power-menu.sh"           /usr/local/bin/tetris-power-menu     755
    install_root_file "$HERE/scripts/cmf-hyprland-session.sh" /usr/local/bin/cmf-hyprland-session  755

    info "installing systemd units"
    install_root_file "$HERE/systemd/cmf-hyprland-73.service" "$UNIT_DST" 644
    install_root_file "$HERE/systemd/tetris-phosh-61-only.conf" "$PHOSH_DROPIN" 644
    systemctl daemon-reload
    systemctl enable "$UNIT"

    cat <<MSG

Done.
  - On mainline 7.3 (>= 7) $UNIT starts Hyprland as $TARGET_USER on tty1,
    and tetris-phosh.service (nothing-de) is skipped by $PHOSH_DROPIN.
  - On kernel 6.1 $UNIT is skipped (ConditionKernelVersion=>=7) and nothing-de
    starts exactly as before.

Next, from Arch on the phone:
  sudo tetris-kernel use 7.3 && sudo reboot
Back to 6.1:
  sudo tetris-kernel use 6.1 && sudo reboot
MSG
}

do_uninstall() {
    need_root --uninstall
    info "disabling $UNIT"
    systemctl disable --now "$UNIT" 2>/dev/null || true
    rm -f "$UNIT_DST"
    if [[ -e $PHOSH_DROPIN ]]; then
        rm -f "$PHOSH_DROPIN"
        rmdir "$PHOSH_DROPIN_DIR" 2>/dev/null || true
        echo "   removed    $PHOSH_DROPIN"
    fi
    systemctl daemon-reload
    cat <<MSG

Removed $UNIT and the tetris-phosh.service drop-in.
Configs and helper scripts were left in place. Backups from installs are
<file>.bak.<timestamp> next to each config, for example:
  ls ~/.config/hypr/ ~/.config/waybar/
MSG
}

case ${1:-} in
    "") do_install ;;
    --uninstall|uninstall) do_uninstall ;;
    -h|--help|help) usage ;;
    *) usage; die "unknown option: $1" ;;
esac
