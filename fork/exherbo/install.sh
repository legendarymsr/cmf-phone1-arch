#!/usr/bin/env bash
# fork/exherbo/install.sh: install Exherbo Linux (aarch64) as a directory on userdata and
# make it bootable from the boot menu ("Exherbo Linux 7.3") on mainline 7.3.
#
#   sudo bash fork/exherbo/install.sh [--dir DIR] [--stage-url URL]
#   sudo bash fork/exherbo/install.sh --sync-modules-only [--dir DIR]
#   sudo bash fork/exherbo/install.sh --uninstall [--dir DIR]
#
# The rootfs is a plain directory, /var/lib/tetris-exherbo/rootfs by default. The 7.3
# initramfs bind-mounts it and switch_roots into it, so it shares userdata's free space
# with Arch and can be entered from Arch with tetris-exherbo-chroot.
# Arch itself, slot a (Nothing OS) and the boot partitions are never touched.
# Safe to re-run: an existing rootfs is kept, and config files are only written when they
# are missing or still unchanged from what this script wrote last time.
set -euo pipefail

BASE=/var/lib/tetris-exherbo
ROOT=$BASE/rootfs
STAGE_BASE=https://stages.exherbo.org/aarch64-unknown-linux-gnueabi
STAGE_FILE=exherbo-aarch64-unknown-linux-gnueabi-gcc-current.tar.xz
STAGE_URL=$STAGE_BASE/$STAGE_FILE
KSTATE=/var/lib/tetris-kernel
SYNC_ONLY=0
UNINSTALL=0

die() { echo "exherbo-install: error: $*" >&2; exit 1; }
info() { echo "== $*"; }
warn() { echo "exherbo-install: warning: $*" >&2; }

usage() {
    sed -n '2,12p' "$(realpath "$0")" | sed 's/^# \{0,1\}//'
}

while [[ $# -gt 0 ]]; do
    case $1 in
        --dir) ROOT=${2:?--dir needs a directory}; shift ;;
        --dir=*) ROOT=${1#--dir=} ;;
        --stage-url) STAGE_URL=${2:?--stage-url needs a URL}; shift ;;
        --stage-url=*) STAGE_URL=${1#--stage-url=} ;;
        --sync-modules-only) SYNC_ONLY=1 ;;
        --uninstall) UNINSTALL=1 ;;
        -h|--help) usage; exit 0 ;;
        *) usage; die "unknown option $1" ;;
    esac
    shift
done

[[ $(id -u) -eq 0 ]] || die "run as root: sudo bash fork/exherbo/install.sh"
ROOT=${ROOT%/}
[[ $ROOT == /* ]] || ROOT=$PWD/$ROOT
case $ROOT in
    /|/usr|/etc|/var|/var/lib|/home|/boot|/root) die "refusing to use $ROOT as the Exherbo rootfs" ;;
esac
BASE=$(dirname "$ROOT")
CACHE=$BASE/cache
STAMP=$BASE/configured.sha256   # hashes of files as this script last wrote them

exherbo_installed() {
    [[ -d $ROOT ]] && { [[ -e $ROOT/sbin/init ]] || [[ -e $ROOT/usr/lib/systemd/systemd ]]; } &&
        [[ -d $ROOT/etc/paludis ]]
}

if (( UNINSTALL )); then
    if mountpoint -q "$ROOT" 2>/dev/null; then die "$ROOT is a mount point; not removing it"; fi
    if [[ -d $ROOT ]]; then
        info "removing $ROOT"
        rm -rf --one-file-system "$ROOT"
    else
        info "$ROOT does not exist"
    fi
    rm -f "$STAMP" "$BASE/next-os" 2>/dev/null || true
    rm -f /usr/local/bin/tetris-exherbo-chroot
    echo "Exherbo removed. Arch, the boot menu and the saved kernels are unchanged."
    echo "The downloaded stage, if any, is kept in $CACHE (rm -rf $CACHE to drop it)."
    exit 0
fi

# ---------------------------------------------------------------- modules + firmware
kver_73() { # the 7.3 kernel release whose modules are installed on Arch
    local k
    if [[ -f $KSTATE/7.3/kver ]]; then k=$(cat "$KSTATE/7.3/kver"); [[ -d /usr/lib/modules/$k || -d /lib/modules/$k ]] && { echo "$k"; return; }; fi
    for k in /usr/lib/modules/7.* /lib/modules/7.*; do
        [[ -d $k ]] && { basename "$k"; return; }
    done
    case $(uname -r) in 7.*) uname -r; return ;; esac
    return 1
}

sync_modules() {
    local kver src fw
    exherbo_installed || die "no Exherbo rootfs at $ROOT"
    if kver=$(kver_73); then
        for src in /usr/lib/modules/$kver /lib/modules/$kver; do [[ -d $src ]] && break; done
        info "copying 7.3 kernel modules ($kver) into Exherbo"
        mkdir -p "$ROOT/usr/lib/modules"
        rm -rf "$ROOT/usr/lib/modules/$kver"
        cp -a "$src" "$ROOT/usr/lib/modules/$kver"
        # the build symlink points into the Arch kernel build tree
        rm -f "$ROOT/usr/lib/modules/$kver/build" "$ROOT/usr/lib/modules/$kver/source"
        if command -v depmod >/dev/null; then depmod -b "$ROOT" "$kver" 2>/dev/null || warn "depmod failed in $ROOT"; fi
    else
        warn "no 7.3 modules found on Arch (build 7.3 first: sudo tetris-kernel build-7.3); Wi-Fi and GPU modules will be missing"
    fi
    for fw in /usr/lib/firmware /lib/firmware; do [[ -d $fw ]] && break; done
    if [[ -d $fw ]]; then
        info "copying firmware from $fw (MediaTek Wi-Fi, GPU, ...)"
        mkdir -p "$ROOT/usr/lib/firmware"
        cp -a "$fw/." "$ROOT/usr/lib/firmware/"
    else
        warn "no /usr/lib/firmware on Arch"
    fi
}

if (( SYNC_ONLY )); then
    sync_modules
    info "modules and firmware synced"
    exit 0
fi

# ---------------------------------------------------------------- stage
if exherbo_installed; then
    info "Exherbo rootfs already present at $ROOT, keeping it (use --uninstall first to start over)"
else
    if [[ -d $ROOT && -n $(ls -A "$ROOT" 2>/dev/null) ]]; then
        die "$ROOT exists, is not empty and is not an Exherbo rootfs; move it away or use --dir"
    fi
    for c in curl tar xz sha256sum; do command -v $c >/dev/null || die "$c is missing (pacman -S $c)"; done
    mkdir -p "$CACHE"
    avail=$(df -Pk "$BASE" 2>/dev/null | awk 'NR==2 {print $4}' || df -Pk /var/lib | awk 'NR==2 {print $4}')
    if [[ -n ${avail:-} ]] && (( avail < 5 * 1024 * 1024 )); then
        die "less than 5 GiB free on $BASE; the stage needs about 0.6 GiB download + 2.8 GiB unpacked"
    fi
    name=$(basename "$STAGE_URL")
    tarball=$CACHE/$name
    info "downloading $STAGE_URL"
    curl -fL --retry 3 -o "$tarball.part" "$STAGE_URL" || die "download failed"
    mv "$tarball.part" "$tarball"
    if curl -fsL --retry 3 -o "$tarball.sha256sum" "$STAGE_URL.sha256sum"; then
        want=$(awk '{print $1}' "$tarball.sha256sum")
        got=$(sha256sum "$tarball" | awk '{print $1}')
        [[ $want == "$got" ]] || die "sha256 mismatch for $name (expected $want, got $got)"
        info "sha256 verified: $got"
    else
        rm -f "$tarball"
        die "could not download $STAGE_URL.sha256sum; refusing to unpack an unverified stage"
    fi
    info "unpacking into $ROOT (about 2.8 GiB)"
    tmp=$BASE/.unpack.$$
    rm -rf "$tmp"; mkdir -p "$tmp"
    tar -xJpf "$tarball" -C "$tmp" --numeric-owner --xattrs --xattrs-include='*' ||
        { rm -rf "$tmp"; die "unpacking failed"; }
    mkdir -p "$BASE"
    [[ -d $ROOT ]] && rmdir "$ROOT"
    mv "$tmp" "$ROOT"
    exherbo_installed || die "unpacked stage has no init"
fi

# ---------------------------------------------------------------- configuration
# Write a file only if it is missing or still exactly as this script wrote it last time,
# so edits made inside Exherbo survive a re-run.
touch "$STAMP"
last_hash() { awk -v f="$1" '$2 == f {print $1}' "$STAMP" | tail -n 1; }
remember() { # remember <relpath>
    local h; h=$(sha256sum "$ROOT/$1" | awk '{print $1}')
    { grep -v " $1\$" "$STAMP" || true; echo "$h $1"; } > "$STAMP.new" && mv "$STAMP.new" "$STAMP"
}
stock_default() { # stock_default <relpath>: still the untouched file from the stage
    case $1 in
        etc/hostname) [[ $(cat "$ROOT/$1") == localhost ]] ;;
        etc/hosts) grep -q 'Imaginary network' "$ROOT/$1" && ! grep -q tetris-exherbo "$ROOT/$1" ;;
        etc/fstab) grep -q '^/dev/ROOT' "$ROOT/$1" ;;
        *) return 1 ;;
    esac
}
may_write() { # may_write <relpath>
    local f=$ROOT/$1 last
    [[ -e $f || -L $f ]] || return 0
    [[ -f $f ]] || return 1
    last=$(last_hash "$1")
    if [[ -z $last ]]; then stock_default "$1"; return; fi
    [[ $(sha256sum "$f" | awk '{print $1}') == "$last" ]]
}
put() { # put <relpath> <mode> < content
    local rel=$1 mode=$2
    if may_write "$rel"; then
        mkdir -p "$(dirname "$ROOT/$rel")"
        cat > "$ROOT/$rel"
        chmod "$mode" "$ROOT/$rel"
        remember "$rel"
    else
        cat > /dev/null
        info "$rel was edited in Exherbo, keeping it"
    fi
}

info "configuring the Exherbo system"
echo tetris-exherbo | put etc/hostname 644
put etc/hosts 644 <<'HOSTS'
# /etc/hosts
127.0.0.1   localhost
127.0.1.1   tetris-exherbo
::1         localhost ip6-localhost ip6-loopback
HOSTS

# resolv.conf: systemd-resolved stub if resolved is in the stage, else public DNS
if [[ -e $ROOT/usr/lib/systemd/systemd-resolved ]]; then
    mkdir -p "$ROOT/run/systemd/resolve"
    if may_write etc/resolv.conf; then
        ln -sfn ../run/systemd/resolve/stub-resolv.conf "$ROOT/etc/resolv.conf"
        # remember the link target through a marker file hash of the link text
        h=$(printf '%s' '../run/systemd/resolve/stub-resolv.conf' | sha256sum | awk '{print $1}')
        { grep -v ' etc/resolv.conf$' "$STAMP" || true; echo "$h etc/resolv.conf"; } > "$STAMP.new" && mv "$STAMP.new" "$STAMP"
    fi
else
    printf 'nameserver 1.1.1.1\nnameserver 9.9.9.9\n' | put etc/resolv.conf 644
fi

# fstab: root is the bind-mounted directory on Arch's userdata. No fsck, no root entry
# that points at /dev/ROOT (the stage default), so nothing tries to remount or check it.
{
    echo "# /etc/fstab for Exherbo on the CMF Phone 1 (bind-mounted directory on userdata)"
    echo "# root is mounted by the 7.3 initramfs; do not list userdata here."
    echo "proc            /proc       proc    defaults            0 0"
    if [[ -f /swapfile ]]; then
        : # Arch's swap file is not visible from inside the bind-mounted root; use zram instead
    fi
    echo "tmpfs           /dev/shm    tmpfs   nodev,nosuid,noexec 0 0"
} | put etc/fstab 644

# paludis: allow ~armv8 so Wayland / desktop packages can be built
opt=etc/paludis/options.conf
if [[ -f $ROOT/$opt ]] && grep -qE '^\*/\*[[:space:]]+platforms:' "$ROOT/$opt"; then
    info "$opt already sets platforms, keeping it"
else
    mkdir -p "$ROOT/etc/paludis"
    [[ -f $ROOT/$opt && ! -f $ROOT/$opt.before-tetris ]] && cp -p "$ROOT/$opt" "$ROOT/$opt.before-tetris"
    echo '*/* platforms: ~armv8 armv8?' >> "$ROOT/$opt"
    info "added '*/* platforms: ~armv8 armv8?' to $opt"
fi

# user alarm, same UID/GID as on Arch
a_uid=$(awk -F: '$1=="alarm" {print $3}' /etc/passwd 2>/dev/null || true)
a_gid=$(awk -F: '$1=="alarm" {print $4}' /etc/passwd 2>/dev/null || true)
a_uid=${a_uid:-1000}; a_gid=${a_gid:-1000}
if ! grep -q "^[^:]*:[^:]*:$a_gid:" "$ROOT/etc/group"; then
    echo "alarm:x:$a_gid:" >> "$ROOT/etc/group"
fi
if ! grep -q '^alarm:' "$ROOT/etc/passwd"; then
    echo "alarm:x:$a_uid:$a_gid:alarm:/home/alarm:/bin/bash" >> "$ROOT/etc/passwd"
    info "created user alarm ($a_uid:$a_gid)"
fi
for g in wheel users audio video plugdev usb; do
    if grep -q "^$g:" "$ROOT/etc/group" && ! grep "^$g:" "$ROOT/etc/group" | grep -qE '[:,]alarm(,|$)'; then
        sed -i "/^$g:/ s/$/,alarm/; /^$g:/ s/:,/:/" "$ROOT/etc/group"
    fi
done
mkdir -p "$ROOT/home/alarm"
chown "$a_uid:$a_gid" "$ROOT/home/alarm"
chmod 755 "$ROOT/home/alarm"

# password: copy Arch's alarm hash if readable, otherwise "alarm"
hash=""
if [[ -r /etc/shadow ]]; then hash=$(awk -F: '$1=="alarm" {print $2}' /etc/shadow); fi
if [[ -z $hash || $hash == '!'* || $hash == '*' ]]; then
    hash=$(openssl passwd -6 alarm 2>/dev/null || true)
    [[ -n $hash ]] && info "Arch alarm password hash not readable; alarm's password is 'alarm'"
fi
if [[ -n $hash ]]; then
    if grep -q '^alarm:' "$ROOT/etc/shadow"; then
        # only set it while it is still locked (never overwrite a password changed in Exherbo)
        cur=$(awk -F: '$1=="alarm" {print $2}' "$ROOT/etc/shadow")
        if [[ -z $cur || $cur == '!'* || $cur == '*' ]]; then
            sed -i "s|^alarm:[^:]*:|alarm:$hash:|" "$ROOT/etc/shadow"
        fi
    else
        echo "alarm:$hash::::::" >> "$ROOT/etc/shadow"
    fi
fi
chmod 600 "$ROOT/etc/shadow"

if [[ -e $ROOT/usr/bin/sudo || -e $ROOT/usr/aarch64-unknown-linux-gnueabi/bin/sudo ]]; then
    mkdir -p "$ROOT/etc/sudoers.d"
    if [[ ! -e $ROOT/etc/sudoers.d/10-tetris-wheel ]]; then
        printf '%%wheel ALL=(ALL:ALL) ALL\n' > "$ROOT/etc/sudoers.d/10-tetris-wheel"
        chmod 440 "$ROOT/etc/sudoers.d/10-tetris-wheel"
    fi
fi

copy_keys() { # copy_keys <src> <dst dir under root> <uid> <gid>
    local src=$1 dst=$ROOT/$2
    [[ -s $src ]] || return 0
    mkdir -p "$dst"
    if [[ -e $dst/authorized_keys ]] && ! cmp -s "$src" "$dst/authorized_keys"; then
        cp -p "$dst/authorized_keys" "$dst/authorized_keys.before-tetris"
    fi
    cp "$src" "$dst/authorized_keys"
    chmod 700 "$dst"; chmod 600 "$dst/authorized_keys"
    chown -R "$3:$4" "$dst"
    info "copied $src"
}
copy_keys /home/alarm/.ssh/authorized_keys home/alarm/.ssh "$a_uid" "$a_gid"
copy_keys /root/.ssh/authorized_keys root/.ssh 0 0

# network: USB NCM gadget (set up by the 7.3 initramfs) at 172.16.42.1, like Arch
mkdir -p "$ROOT/etc/systemd/network"
if [[ -f /etc/systemd/network/50-usb0.network ]]; then
    cp /etc/systemd/network/50-usb0.network "$ROOT/etc/systemd/network/50-usb0.network"
else
    cat > "$ROOT/etc/systemd/network/50-usb0.network" <<'NET'
[Match]
Name=usb0

[Network]
Address=172.16.42.1/24
DHCPServer=yes

[DHCPServer]
PoolOffset=1
PoolSize=1
EmitDNS=no
NET
fi
# DHCP on Wi-Fi / Ethernet once a supplicant is installed
if [[ ! -e $ROOT/etc/systemd/network/80-dhcp.network ]]; then
    cat > "$ROOT/etc/systemd/network/80-dhcp.network" <<'NET'
[Match]
Name=wlan* eth* en*

[Network]
DHCP=yes
NET
fi

# Wi-Fi credentials from Arch, if present
copied_wifi=0
for d in /etc/NetworkManager/system-connections /etc/wpa_supplicant /var/lib/iwd /etc/iwd; do
    if [[ -d $d ]] && [[ -n $(ls -A "$d" 2>/dev/null) ]]; then
        mkdir -p "$ROOT$d"
        cp -a "$d/." "$ROOT$d/"
        copied_wifi=1
    fi
done
(( copied_wifi )) && info "copied Wi-Fi connection profiles from Arch"

enable_unit() { # enable_unit <unit>: symlink into multi-user.target.wants if the unit exists
    local u=$1 sys
    for sys in usr/lib/systemd/system lib/systemd/system; do
        [[ -f $ROOT/$sys/$u ]] && break
    done
    [[ -f $ROOT/$sys/$u ]] || { info "$u is not in the stage, not enabled"; return 0; }
    mkdir -p "$ROOT/etc/systemd/system/multi-user.target.wants"
    ln -sfn "/$sys/$u" "$ROOT/etc/systemd/system/multi-user.target.wants/$u"
    info "enabled $u"
}
enable_unit sshd.service
enable_unit systemd-networkd.service
enable_unit systemd-resolved.service
# systemd-networkd also needs its socket
if [[ -f $ROOT/usr/lib/systemd/system/systemd-networkd.socket ]]; then
    mkdir -p "$ROOT/etc/systemd/system/sockets.target.wants"
    ln -sfn /usr/lib/systemd/system/systemd-networkd.socket "$ROOT/etc/systemd/system/sockets.target.wants/systemd-networkd.socket"
fi

sync_modules

# ---------------------------------------------------------------- chroot helper on Arch
HELPER=/usr/local/bin/tetris-exherbo-chroot
mkdir -p /usr/local/bin
if [[ -e $HELPER ]] && ! grep -q 'tetris-exherbo-chroot' "$HELPER" 2>/dev/null; then
    cp -p "$HELPER" "$HELPER.before-exherbo"
    warn "saved existing $HELPER as $HELPER.before-exherbo"
fi
cat > "$HELPER" <<HELPER
#!/usr/bin/env bash
# tetris-exherbo-chroot: enter the Exherbo rootfs from Arch (for cave sync / cave resolve).
# Usage: sudo tetris-exherbo-chroot [command...]
set -euo pipefail
ROOT=$ROOT
[[ \$(id -u) -eq 0 ]] || { echo "run as root: sudo tetris-exherbo-chroot" >&2; exit 1; }
[[ -d \$ROOT ]] || { echo "no Exherbo rootfs at \$ROOT" >&2; exit 1; }
mounts=()
bind() { mount --rbind "\$1" "\$ROOT\$2" && mount --make-rslave "\$ROOT\$2" && mounts+=("\$ROOT\$2"); }
cleanup() { for ((i=\${#mounts[@]}-1; i>=0; i--)); do umount -R "\${mounts[i]}" 2>/dev/null || umount -l "\${mounts[i]}" 2>/dev/null || true; done; }
trap cleanup EXIT
mkdir -p "\$ROOT"/{proc,sys,dev,run,tmp}
bind /proc /proc
bind /sys /sys
bind /dev /dev
bind /run /run
cp -L /etc/resolv.conf "\$ROOT/etc/resolv.conf.arch" 2>/dev/null || true
if [[ -s \$ROOT/etc/resolv.conf.arch && ! -s \$ROOT/run/systemd/resolve/stub-resolv.conf ]]; then
    # no resolved inside the chroot: use Arch's DNS for cave sync
    if [[ -L \$ROOT/etc/resolv.conf ]]; then
        mv "\$ROOT/etc/resolv.conf" "\$ROOT/etc/resolv.conf.tetris-link"
        cp "\$ROOT/etc/resolv.conf.arch" "\$ROOT/etc/resolv.conf"
        restore_resolv=1
    fi
fi
if [[ \$# -gt 0 ]]; then
    chroot "\$ROOT" /usr/bin/env -i HOME=/root TERM="\${TERM:-linux}" PATH=/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin "\$@" || rc=\$?
else
    chroot "\$ROOT" /usr/bin/env -i HOME=/root TERM="\${TERM:-linux}" PATH=/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin /bin/bash -l || rc=\$?
fi
if [[ \${restore_resolv:-0} == 1 ]]; then
    rm -f "\$ROOT/etc/resolv.conf"
    mv "\$ROOT/etc/resolv.conf.tetris-link" "\$ROOT/etc/resolv.conf"
fi
exit \${rc:-0}
HELPER
chmod 755 "$HELPER"
info "installed $HELPER"

echo
echo "Exherbo Linux is installed at $ROOT"
if [[ $ROOT != /var/lib/tetris-exherbo/rootfs ]]; then
    warn "the boot menu only boots /var/lib/tetris-exherbo/rootfs; --dir was $ROOT"
fi
echo "Update the boot menu so it offers 'Exherbo Linux 7.3':"
echo "  sudo tetris-kernel install-bootmenu --force"
echo "  (on 7.3 also: sudo tetris-kernel install-bootmenu --force --flash)"
echo "Enter Exherbo from Arch:  sudo tetris-exherbo-chroot"
