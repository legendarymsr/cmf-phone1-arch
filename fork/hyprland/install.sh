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
SUDOERS_DST=/etc/sudoers.d/tetris-kernel-switch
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

# Files are checked before anything is installed or enabled.
check_sources() {
    local f
    info "checking the files to install"
    for f in install.sh scripts/toggle-osk.sh scripts/power-menu.sh scripts/cmf-hyprland-session.sh; do
        bash -n "$HERE/$f" || die "$f: shell syntax error"
    done
    command -v python3 >/dev/null 2>&1 || { warn "python3 not found; skipping the JSONC/CSS/INI checks"; return 0; }
    python3 - "$HERE" <<'PY' || die "a config file is invalid; nothing was installed"
import json, sys
from pathlib import Path
here = Path(sys.argv[1])
bad = 0

def strip_jsonc(text):
    out, i, in_str = [], 0, False
    while i < len(text):
        c = text[i]
        if in_str:
            out.append(c)
            if c == "\\" and i + 1 < len(text):
                out.append(text[i + 1]); i += 2; continue
            if c == '"':
                in_str = False
        elif c == '"':
            in_str = True; out.append(c)
        elif text.startswith("//", i):
            while i < len(text) and text[i] != "\n":
                i += 1
            continue
        elif text.startswith("/*", i):
            j = text.find("*/", i + 2)
            i = len(text) if j < 0 else j + 2
            continue
        else:
            out.append(c)
        i += 1
    return "".join(out)

try:
    json.loads(strip_jsonc((here / "waybar/config.jsonc").read_text()))
    print("   ok         waybar/config.jsonc")
except Exception as e:
    print(f"   invalid    waybar/config.jsonc: {e}", file=sys.stderr); bad = 1

css = (here / "waybar/style.css").read_text()
depth, in_comment, i = 0, False, 0
while i < len(css):
    if in_comment:
        j = css.find("*/", i)
        if j < 0:
            depth = -99; break
        i = j + 2; in_comment = False; continue
    if css.startswith("/*", i):
        in_comment = True; i += 2; continue
    if css[i] == "{":
        depth += 1
    elif css[i] == "}":
        depth -= 1
        if depth < 0:
            break
    i += 1
if depth != 0 or in_comment:
    print("   invalid    waybar/style.css: unbalanced braces or comment", file=sys.stderr); bad = 1
else:
    print("   ok         waybar/style.css")

for ini in ("fuzzel/fuzzel.ini", "mako/config"):
    err = None
    for n, line in enumerate((here / ini).read_text().splitlines(), 1):
        t = line.strip()
        if not t or t.startswith("#") or (t.startswith("[") and t.endswith("]")):
            continue
        if "=" not in t:
            err = f"line {n}: {t}"
            break
    if err:
        print(f"   invalid    {ini}: {err}", file=sys.stderr); bad = 1
    else:
        print(f"   ok         {ini}")
sys.exit(bad)
PY
}

install_packages() {
    local pkgs=(hyprland waybar fuzzel mako alacritty ttf-jetbrains-mono-nerd noto-fonts
                libnotify wireplumber brightnessctl dbus)
    local pkg failed=()
    info "installing packages: ${pkgs[*]}"
    if ! pacman -S --needed --noconfirm "${pkgs[@]}"; then
        # one unavailable package makes pacman skip the whole list; try them one by one
        warn "pacman could not install the whole list; trying each package separately"
        for pkg in "${pkgs[@]}"; do
            pacman -S --needed --noconfirm "$pkg" || failed+=("$pkg")
        done
        (( ${#failed[@]} == 0 )) || warn "not installed: ${failed[*]}"
    fi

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

    check_sources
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

    if [[ -d /etc/sudoers.d ]]; then
        local stmp
        stmp=$(mktemp)
        printf '%s ALL=(root) NOPASSWD: /usr/local/bin/tetris-kernel use 6.1, /usr/local/bin/tetris-kernel use 6.1 --reboot, /usr/local/bin/tetris-kernel use 7.3, /usr/local/bin/tetris-kernel use 7.3 --reboot\n' "$TARGET_USER" > "$stmp"
        if ! command -v visudo >/dev/null 2>&1 || visudo -cf "$stmp" >/dev/null 2>&1; then
            install -m 440 -o root -g root "$stmp" "$SUDOERS_DST"
            echo "   installed  $SUDOERS_DST"
        else
            warn "visudo rejected generated sudoers rule; skipping $SUDOERS_DST"
        fi
        rm -f "$stmp"
    fi

    info "installing systemd units"
    install_root_file "$HERE/systemd/cmf-hyprland-73.service" "$UNIT_DST" 644
    install_root_file "$HERE/systemd/tetris-phosh-61-only.conf" "$PHOSH_DROPIN" 644
    systemctl daemon-reload
    # without Hyprland the service would clear tty1 and restart in a loop on a blank screen
    if ! command -v Hyprland >/dev/null 2>&1 && ! command -v hyprland >/dev/null 2>&1; then
        systemctl disable "$UNIT" 2>/dev/null || true
        die "Hyprland is not installed, so $UNIT was NOT enabled. Fix the package install (network/DNS, see: pacman -Si hyprland) and run this script again"
    fi
    local missing=()
    for pkg in waybar fuzzel; do
        command -v "$pkg" >/dev/null 2>&1 || missing+=("$pkg")
    done
    (( ${#missing[@]} == 0 )) || warn "not installed: ${missing[*]} (the bars / launcher will be missing)"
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
    rm -f "$UNIT_DST" "$SUDOERS_DST"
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
