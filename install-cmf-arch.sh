#!/usr/bin/env bash
# install-cmf-arch.sh - install Arch Linux ARM (bonbon08/cmf-phone1-arch) on the
# CMF Phone 1 (tetris), from a Gentoo x86_64 PC or from a rooted aarch64 Android
# phone (e.g. a Samsung Galaxy Z Flip4, in its Gentoo chroot or in Termux + root),
# starting from postmarketOS with U-Boot on the lk partition.
#
#   bash install-cmf-arch.sh              # everything, resumes where it stopped
#   bash install-cmf-arch.sh --build-only # only download + build on the host (phone untouched)
#   bash install-cmf-arch.sh --flash-only # skip downloads/builds, go to the phone steps
#   bash install-cmf-arch.sh --stage2     # only the USB network + second stage (setup-phone.sh)
#   REPO_DIR=~/somewhere                  # where the repo lives (default ~/cmf-phone1-arch)
#   TIMEZONE=Europe/Stockholm             # time zone in the phone image (repo default: Europe/Berlin)
#   PHOSH=1                               # keep Phosh instead of the Nothing shell after stage 2
#   CMF_SU_MOUNT_MASTER=1|0               # Android su: force/disable 'su -M' (global mount namespace)
#
# Root: works as root (Gentoo chroot, su shell), with doas, sudo, or Android su (KernelSU/Magisk).
# aarch64 hosts build the kernel natively with the host's clang/lld (no qemu, no x86 clang).
#
# Safe to re-run: finished downloads, builds and flash steps are skipped.
set -euo pipefail

REPO_URL=https://github.com/bonbon08/cmf-phone1-arch
REPO_DIR=${REPO_DIR:-$HOME/cmf-phone1-arch}
FW_NAME=Tetris_B4.1-260928-1140
TIMEZONE=${TIMEZONE:-Europe/Stockholm}

# ---- verified download URLs -------------------------------------------------
FW_BASE=https://github.com/spike0en/nothing_archive/releases/download/$FW_NAME
# clang-r487747c is x86_64-only; it is used on x86_64 hosts. aarch64 hosts use their native clang/lld.
# It is no longer on AOSP's "main" branch; it is still on main-kernel-build-2023.
CLANG_URL=https://android.googlesource.com/platform/prebuilts/clang/host/linux-x86/+archive/refs/heads/main-kernel-build-2023/clang-r487747c.tar.gz
CLANG_SHA256=ddfaea5539c114b9e89a03b6544e280f800eb4a098225f9f026a4526061030a8
# https://os.archlinuxarm.org has a certificate for archlinuxarm.org only, so use plain http
# (the redirector sends you to a mirror).
ALARM_URL=http://os.archlinuxarm.org/os/ArchLinuxARM-aarch64-latest.tar.gz
ALARM_MIRROR=http://mirror.archlinuxarm.org/aarch64/extra
HALIUM_NAME=halium-luneos-16.0-20261017-1-halium_arm64
HALIUM_URL=https://github.com/webOS-ports/halium-images/releases/download/halium-luneos-20261005/$HALIUM_NAME.tar.bz2

MODE=all
case ${1:-} in
    --build-only) MODE=build ;;
    --flash-only) MODE=flash ;;
    --stage2)     MODE=stage2 ;;
    -h|--help)    sed -n '2,19p' "$0"; exit 0 ;;
    "") ;;
    *) echo "unknown option: $1 (see --help)"; exit 1 ;;
esac

# ---- helpers ----------------------------------------------------------------
if [[ -t 1 ]]; then B=$'\e[1m'; G=$'\e[32m'; Y=$'\e[33m'; R=$'\e[31m'; N=$'\e[0m'; else B=; G=; Y=; R=; N=; fi
say()  { printf '\n%s==> %s%s\n' "$B" "$*" "$N"; }
ok()   { printf '%s  ok%s  %s\n' "$G" "$N" "$*"; }
warn() { printf '%s  !!%s  %s\n' "$Y" "$N" "$*"; }
die()  { printf '\n%sERROR:%s %s\n' "$R" "$N" "$*" >&2; exit 1; }

ask() { local a; read -r -p "$1 [y/N] " a || true; [[ $a == [yY]* ]]; }
confirm_word() {
    local a
    read -r -p "$1 (type $2 to continue, anything else stops): " a || true
    [[ $a == "$2" ]] || die "stopped. Nothing more was written to the phone. Re-run to continue."
}
pause() { read -r -p "$1 [Enter] " _ || true; }

STATE=
mark()  { mkdir -p "$STATE"; touch "$STATE/$1"; }
done_() { [[ -e $STATE/$1 ]]; }

# ---- host detection: CPU, environment (Termux / Android chroot / Gentoo) --------
HOST_ARCH=$(uname -m)
case $HOST_ARCH in
    x86_64|amd64)  HOST_ARCH=x86_64 ;;
    aarch64|arm64) HOST_ARCH=aarch64 ;;
    *) die "unsupported CPU architecture '$HOST_ARCH' (x86_64 or aarch64 needed)" ;;
esac

IS_TERMUX=0; IS_ANDROID=0; IS_GENTOO=0
if [[ -n ${TERMUX_VERSION:-} || ${PREFIX:-} == /data/data/com.termux/* || ${PREFIX:-} == /data/user/*com.termux* ]]; then
    IS_TERMUX=1
fi
if (( IS_TERMUX )) || [[ -d /system/bin && -d /data/data ]] || grep -qs '^ro\.build\.' /system/build.prop 2>/dev/null; then
    IS_ANDROID=1
fi
[[ -e /etc/gentoo-release ]] && IS_GENTOO=1
if (( IS_TERMUX )); then HOST_KIND="Termux"
elif (( IS_ANDROID && IS_GENTOO )); then HOST_KIND="Gentoo chroot on Android"
elif (( IS_ANDROID )); then HOST_KIND="Android"
elif (( IS_GENTOO )); then HOST_KIND="Gentoo"
else HOST_KIND=$(uname -o 2>/dev/null || echo Linux); fi

# ---- root escalation: already root, doas, sudo, or Android su (KernelSU/Magisk) --
ROOT=()
ROOT_KIND=
SU_BIN=
SU_MM=()
if [[ $EUID -eq 0 ]]; then
    ROOT_KIND=root
elif command -v doas >/dev/null; then
    ROOT_KIND=doas; ROOT=(doas)
elif (( ! IS_ANDROID )) && command -v sudo >/dev/null; then
    ROOT_KIND=sudo; ROOT=(sudo)
elif (( IS_ANDROID )); then
    for cand in "$(command -v su 2>/dev/null || true)" /system/bin/su /sbin/su /system/xbin/su; do
        if [[ -n $cand && -x $cand ]]; then SU_BIN=$cand; break; fi
    done
    if [[ -n $SU_BIN ]]; then
        ROOT_KIND=su
        # su -M (--mount-master): run in the global mount namespace, so loop/bind
        # mounts made by root are not confined to Termux's mount namespace.
        # KernelSU knows -M; Magisk knows -mm (same option). Probe only asks once.
        case ${CMF_SU_MOUNT_MASTER:-auto} in
            1) SU_MM=(-M) ;;
            0) SU_MM=() ;;
            *)
                if "$SU_BIN" -M -c 'exit 0' </dev/null >/dev/null 2>&1; then SU_MM=(-M)
                elif "$SU_BIN" -mm -c 'exit 0' </dev/null >/dev/null 2>&1; then SU_MM=(-mm)
                fi ;;
        esac
    elif command -v sudo >/dev/null; then
        ROOT_KIND=sudo; ROOT=(sudo)
    else
        die "no root access found. In Termux, grant Termux root in KernelSU/Magisk (su), or run this inside your Gentoo chroot as root."
    fi
else
    die "neither doas nor sudo found (and not running as root)"
fi

# sq <string>: single-quote for any POSIX/mksh shell (bash printf %q may emit $'...',
# which Android /system/bin/sh = mksh does not understand).
sq() { local q r s; q="'"; r="'\\''"; s=${1//"$q"/"$r"}; printf "'%s'" "$s"; }

as_root() {
    if [[ $ROOT_KIND == root ]]; then
        "$@"
    elif [[ $ROOT_KIND == su ]]; then
        # Android su starts /system/bin/sh and may reset PATH/HOME/TMPDIR: pass them along.
        local cmd q a
        cmd="export PATH=$(sq "$PATH"); "
        cmd+="export HOME=$(sq "$HOME"); "
        cmd+="export TMPDIR=$(sq "${TMPDIR:-/tmp}"); "
        for a in "$@"; do cmd+="$(sq "$a") "; done
        "$SU_BIN" "${SU_MM[@]}" -c "$cmd"
    else
        "${ROOT[@]}" "$@"
    fi
}
root_hint() { # how to write "run as root" in messages
    case $ROOT_KIND in
        root) printf '' ;;
        su)   printf 'su -c ' ;;
        *)    printf '%s ' "${ROOT[*]}" ;;
    esac
}

echo "Host: $HOST_KIND, $HOST_ARCH, root via: $ROOT_KIND${SU_MM[*]:+ (su ${SU_MM[*]})}"

# ==============================================================================
say "1/9  Checking host tools"
# ==============================================================================
# The repo must be on a real Linux filesystem. Android shared storage (/sdcard,
# FUSE/sdcardfs) has no symlinks, Unix permissions, device nodes or loop mounts.
case $REPO_DIR in /*) ;; *) REPO_DIR=$PWD/$REPO_DIR ;; esac
fs_anchor=$REPO_DIR
while [[ ! -d $fs_anchor && $fs_anchor == */* ]]; do fs_anchor=${fs_anchor%/*}; done
[[ -d $fs_anchor ]] || fs_anchor=/
fs_anchor=$(cd "$fs_anchor" && pwd -P)
fs_type=$(stat -f -c %T "$fs_anchor" 2>/dev/null || echo unknown)
bad_fs_msg="Put the repo on a real Linux filesystem instead:
      Termux + root:         REPO_DIR=/data/local/tmp/cmf-phone1-arch   (or ~/cmf-phone1-arch in Termux home)
      Flip4 Gentoo chroot:   anywhere inside the chroot's own filesystem, e.g. ~/cmf-phone1-arch"
case $REPO_DIR in
    /sdcard|/sdcard/*|/storage/*|/mnt/sdcard/*|/mnt/runtime/*|/mnt/media_rw/*) fs_anchor=$REPO_DIR ;;
esac
case $fs_anchor in
    /sdcard|/sdcard/*|/storage/*|/mnt/sdcard/*|/mnt/runtime/*|/mnt/media_rw/*)
        die "$REPO_DIR is on Android shared storage ($fs_anchor), which breaks symlinks, permissions, device nodes and loop mounts.
      $bad_fs_msg" ;;
esac
case $fs_type in
    fuseblk|fuse|sdcardfs|sdfat|vfat|msdos|exfat|ntfs|ntfs3|9p)
        die "$REPO_DIR is on a $fs_type filesystem ($fs_anchor), which breaks symlinks, permissions, device nodes and loop mounts.
      $bad_fs_msg" ;;
esac
if [[ -w $fs_anchor ]]; then
    if ln -s . "$fs_anchor/.cmf-symlink-test-$$" 2>/dev/null; then
        rm -f "$fs_anchor/.cmf-symlink-test-$$"
    else
        die "cannot create symlinks in $fs_anchor ($fs_type).
      $bad_fs_msg"
    fi
fi
ok "repo location $REPO_DIR is on $fs_type"

declare -A PKG=()
if (( IS_TERMUX )); then
    # Termux package names, checked against the Termux package repositories.
    # root-repo:... needs 'pkg install root-repo' first. Optional tools that get a
    # small built-in replacement (depmod, getent, busybox applets) are not listed.
    PKG=(
        [git]=git [curl]=curl [tar]=tar [xz]=xz-utils [7z]=7zip
        [sha256sum]=coreutils [realpath]=coreutils [make]=make [bc]=bc [bison]=bison
        [flex]=flex [perl]=perl [python3]=python [pkg-config]=pkg-config [bzip2]=bzip2
        [lz4]=lz4 [cpio]=cpio [fsck.erofs]=root-repo:erofs-utils
        [mkfs.ext4]=e2fsprogs [e2fsck]=e2fsprogs [resize2fs]=e2fsprogs
        [bsdtar]=libarchive [fastboot]=android-tools [adb]=android-tools [img2simg]=android-tools
        [ssh]=openssh [scp]=openssh [ssh-keygen]=openssh [ip]=iproute2
        [iptables]=root-repo:iptables [mount]=mount-utils [umount]=mount-utils [losetup]=util-linux
    )
else
    PKG=(
        [git]=dev-vcs/git [curl]=net-misc/curl [tar]=app-arch/tar [xz]=app-arch/xz-utils
        [7z]=app-arch/7zip [sha256sum]=sys-apps/coreutils [realpath]=sys-apps/coreutils
        [make]=sys-devel/make [bc]=sys-devel/bc [bison]=sys-devel/bison
        [flex]=sys-devel/flex [perl]=dev-lang/perl [python3]=dev-lang/python
        [depmod]=sys-apps/kmod [pkg-config]=virtual/pkgconfig [bzip2]=app-arch/bzip2
        [lz4]=app-arch/lz4 [cpio]=app-arch/cpio [fsck.erofs]=sys-fs/erofs-utils
        [mkfs.ext4]=sys-fs/e2fsprogs [e2fsck]=sys-fs/e2fsprogs [resize2fs]=sys-fs/e2fsprogs
        [bsdtar]=app-arch/libarchive [fastboot]=dev-util/android-tools [adb]=dev-util/android-tools
        [img2simg]=dev-util/android-tools [ssh]=net-misc/openssh [scp]=net-misc/openssh
        [ssh-keygen]=net-misc/openssh [ip]=sys-apps/iproute2 [iptables]=net-firewall/iptables
    )
    # qemu is only needed on x86_64 (to chroot into the aarch64 rootfs)
    [[ $HOST_ARCH == x86_64 ]] && PKG[qemu-aarch64]="app-emulation/qemu"
    (( IS_ANDROID )) || PKG[ping]=net-misc/iputils   # Android has /system/bin/ping
fi
# On a phone, Android's own tools (/system/bin: ping, chroot, mount, toybox) may help a chroot.
if (( IS_ANDROID && ! IS_TERMUX )); then
    for d in /system/bin /system/xbin; do [[ -d $d && :$PATH: != *":$d:"* ]] && PATH="$PATH:$d"; done
fi

missing=()
for t in "${!PKG[@]}"; do
    command -v "$t" >/dev/null || missing+=("${PKG[$t]}  (for $t)")
done
if (( IS_TERMUX )) && ! command -v ping >/dev/null && ! command -v busybox >/dev/null && [[ ! -x /system/bin/ping ]]; then
    missing+=("busybox  (for ping)")
fi

# Boot image tools: AOSP's Python mkbootimg + unpack_bootimg (vendor_boot v4 fragments).
# Gentoo's dev-util/android-tools installs them only with USE=python. Termux's android-tools
# ships AOSP mkbootimg.py in $PREFIX/share/android-tools/mkbootimg/ but no mkbootimg command
# (the separate Termux 'mkbootimg' package is a C tool without vendor_boot fragments).
AOSP_MKBOOTIMG_PY=${PREFIX:-/data/data/com.termux/files/usr}/share/android-tools/mkbootimg/mkbootimg.py
mkbootimg_ok() { command -v mkbootimg >/dev/null && mkbootimg --help 2>&1 | grep -q -- '--vendor_ramdisk_fragment'; }
if ! mkbootimg_ok; then
    if (( IS_TERMUX )) && [[ -f $AOSP_MKBOOTIMG_PY ]] && command -v python3 >/dev/null; then
        :   # wrapped below
    elif (( IS_TERMUX )); then
        missing+=("android-tools  (for AOSP mkbootimg.py)")
    else
        missing+=("dev-util/android-tools  (for mkbootimg: needs USE=python)")
    fi
fi
if ! command -v unpack_bootimg >/dev/null; then
    if (( IS_TERMUX )); then missing+=("android-tools  (for unpack_bootimg)")
    else missing+=("dev-util/android-tools  (for unpack_bootimg: needs USE=python)"); fi
fi

if [[ $HOST_ARCH == aarch64 ]]; then
    # native toolchain instead of the x86_64 Android clang prebuilt
    for t in clang ld.lld llvm-ar llvm-nm llvm-objcopy llvm-objdump llvm-strip; do
        command -v "$t" >/dev/null && continue
        if (( IS_TERMUX )); then
            case $t in clang) missing+=("clang  (for $t)") ;; ld.lld) missing+=("lld  (for $t)") ;; *) missing+=("llvm  (for $t)") ;; esac
        else
            case $t in clang) missing+=("llvm-core/clang  (for $t)") ;; ld.lld) missing+=("llvm-core/lld  (for $t)") ;; *) missing+=("llvm-core/llvm  (for $t)") ;; esac
        fi
    done
else
    command -v gcc >/dev/null || missing+=("sys-devel/gcc  (for gcc)")
fi

if (( IS_TERMUX )); then
    inc=${PREFIX:-/data/data/com.termux/files/usr}/include
    [[ -e $inc/openssl/opensslv.h ]] || missing+=("openssl  (kernel build needs its headers)")
    [[ -e $inc/libelf.h ]] || missing+=("libelf  (kernel build needs libelf.h)")
else
    [[ -e /usr/include/openssl/opensslv.h ]] || missing+=("dev-libs/openssl  (kernel build needs its headers)")
    [[ -e /usr/include/libelf.h ]] || missing+=("dev-libs/elfutils  (kernel build needs libelf.h)")
fi

if (( ${#missing[@]} )); then
    if (( IS_TERMUX )); then
        warn "missing host tools. Install these Termux packages:"
        printf '%s\n' "${missing[@]}" | sort -u | sed 's/^/      /'
        pkgs=$(printf '%s\n' "${missing[@]}" | awk '{print $1}' | sed 's/^root-repo://' | sort -u | tr '\n' ' ')
        echo
        if printf '%s\n' "${missing[@]}" | grep -q '^root-repo:'; then
            echo "  pkg install root-repo    # erofs-utils and iptables live in the root repo"
        fi
        echo "  pkg install $pkgs"
        echo "  (plus: pkg install python   if python3 is missing; busybox is handy for ping/chroot)"
    else
        warn "missing host tools. Install these Gentoo packages:"
        printf '%s\n' "${missing[@]}" | sort -u | sed 's/^/      /'
        echo
        echo "  mkbootimg/unpack_bootimg: add 'dev-util/android-tools python' to /etc/portage/package.use,"
        echo "  then: $(root_hint)emerge -1 dev-util/android-tools"
    fi
    die "install the missing packages and re-run."
fi
ok "all command-line tools present"

if [[ $MODE != stage2 ]]; then
    if [[ $HOST_ARCH == aarch64 ]]; then
        ok "native aarch64 host: the rootfs chroot runs natively (no qemu-aarch64 / binfmt_misc needed)"
    else
        binfmt_ok() { [[ -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ]] && grep -q '^enabled' /proc/sys/fs/binfmt_misc/qemu-aarch64; }
        if ! binfmt_ok; then
            warn "qemu-aarch64 binfmt is not registered (needed to install packages into the ARM rootfs)."
            if [[ -x /etc/init.d/qemu-binfmt ]] && ask "Start it now with '$(root_hint)rc-service qemu-binfmt start'?"; then
                as_root rc-service qemu-binfmt start || true
            elif ask "Register qemu-aarch64 binfmt now (temporary, until reboot)?"; then
                as_root sh -c 'mountpoint -q /proc/sys/fs/binfmt_misc || mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc
                    Q=$(command -v qemu-aarch64); F=""; case $Q in *static) F=F;; esac
                    printf ":qemu-aarch64:M::%b:%b:%s:%s\n" \
                      "\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\xb7\x00" \
                      "\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff" \
                      "$Q" "$F" > /proc/sys/fs/binfmt_misc/register' || true
            fi
            binfmt_ok || die "binfmt still missing. Build app-emulation/qemu with USE=\"static-user qemu_user_targets_aarch64\", then enable it: OpenRC '$(root_hint)rc-update add qemu-binfmt && $(root_hint)rc-service qemu-binfmt start', systemd '$(root_hint)ln -s /usr/share/qemu/binfmt.d/qemu.conf /etc/binfmt.d/'."
        fi
        ok "qemu-aarch64 binfmt enabled"
    fi
fi

if [[ $ROOT_KIND == root ]]; then
    ok "running as root"
else
    say "Checking root access ($ROOT_KIND)"
    as_root true || die "getting root via $ROOT_KIND failed"
fi

# ---- helpers put first on PATH ----------------------------------------------
TMPBIN=$(mktemp -d "${TMPDIR:-/tmp}/cmf-arch-shims.XXXXXX")
trap 'rm -rf "$TMPBIN"' EXIT

# sq() definition embedded into generated su shims
SQ_LINE="sq() { local q r s; q=\"'\"; r=\"'\\''\"; s=\${1//\"\$q\"/\"\$r\"}; printf \"'%s'\" \"\$s\"; }"

# 1. 'sudo' shim for the repo scripts / arch-chroot users: -> doas, su, or nothing when root
if [[ $ROOT_KIND == root ]] || ! command -v sudo >/dev/null; then
    {
        echo '#!/usr/bin/env bash'
        echo '# sudo shim written by install-cmf-arch.sh'
        echo 'while [[ $# -gt 0 ]]; do'
        echo '    case $1 in'
        echo '        -E|-H|-n|-S) shift ;;'
        echo '        -u|-g|-C|-p) shift 2 ;;'
        echo '        --) shift; break ;;'
        echo '        -*) shift ;;'
        echo '        *) break ;;'
        echo '    esac'
        echo 'done'
        case $ROOT_KIND in
            root) echo 'exec "$@"' ;;
            doas) echo 'exec doas "$@"' ;;
            sudo) echo 'exec sudo "$@"' ;;
            su)   printf '%s\n' "$SQ_LINE"
                  echo "cmd=\"export PATH=\$(sq \"\$PATH\"); export HOME=\$(sq \"\$HOME\"); \""
                  echo "for a in \"\$@\"; do cmd+=\"\$(sq \"\$a\") \"; done"
                  echo "exec $(printf '%q' "$SU_BIN") ${SU_MM[*]} -c \"\$cmd\"" ;;
        esac
    } > "$TMPBIN/sudo"
    chmod +x "$TMPBIN/sudo"
fi

# 2. AOSP mkbootimg from Termux's android-tools (no mkbootimg command there)
if ! mkbootimg_ok && (( IS_TERMUX )) && [[ -f $AOSP_MKBOOTIMG_PY ]]; then
    printf '#!/usr/bin/env bash\nexec python3 %q "$@"\n' "$AOSP_MKBOOTIMG_PY" > "$TMPBIN/mkbootimg"
    chmod +x "$TMPBIN/mkbootimg"
    ok "mkbootimg: using AOSP mkbootimg.py from Termux android-tools"
fi

# 3. Termux: busybox applets (ping, chroot) and a tiny getent for build-rootfs.sh
if (( IS_TERMUX )); then
    for app in ping chroot; do
        if ! command -v "$app" >/dev/null; then
            if command -v busybox >/dev/null && busybox --list 2>/dev/null | grep -qx "$app"; then
                printf '#!/usr/bin/env bash\nexec busybox %s "$@"\n' "$app" > "$TMPBIN/$app"
            elif [[ -x /system/bin/$app ]]; then
                printf '#!/usr/bin/env bash\nexec /system/bin/%s "$@"\n' "$app" > "$TMPBIN/$app"
            else
                die "$app not found: pkg install busybox"
            fi
            chmod +x "$TMPBIN/$app"
        fi
    done
    if ! command -v getent >/dev/null; then
        # build-rootfs.sh only uses: getent passwd "${SUDO_USER:-root}" | cut -d: -f6  (the home dir)
        cat > "$TMPBIN/getent" <<'EOF'
#!/usr/bin/env bash
[[ ${1:-} == passwd ]] || exit 2
u=${2:-$(id -un)}
h=$(awk -F: -v u="$u" '$1==u {print $6; exit}' /etc/passwd 2>/dev/null || true)
[[ -n $h ]] || h=$HOME
echo "$u:x:$(id -u):$(id -g)::$h:/bin/sh"
EOF
        chmod +x "$TMPBIN/getent"
    fi
fi

# 4. depmod replacement when kmod is missing (Termux has no kmod package).
#    Reads each .ko's .modinfo "depends=" and writes modules.dep, like depmod -b DIR [-n] [-e] REL.
if ! command -v depmod >/dev/null; then
    cat > "$TMPBIN/depmod" <<'EOF'
#!/usr/bin/env python3
# minimal depmod replacement (install-cmf-arch.sh): modules.dep from .modinfo depends=
import os, struct, sys

def modinfo(path):
    with open(path, "rb") as f:
        data = f.read()
    if data[:4] != b"\x7fELF" or data[4] != 2:
        return {}
    e_shoff, = struct.unpack_from("<Q", data, 0x28)
    e_shentsize, e_shnum, e_shstrndx = struct.unpack_from("<HHH", data, 0x3A)
    shs = [struct.unpack_from("<IIQQQQ", data, e_shoff + i * e_shentsize) for i in range(e_shnum)]
    if e_shstrndx >= len(shs):
        return {}
    stroff, strsize = shs[e_shstrndx][4], shs[e_shstrndx][5]
    strtab = data[stroff:stroff + strsize]
    sec = b""
    for sh in shs:
        end = strtab.find(b"\0", sh[0])
        if strtab[sh[0]:end] == b".modinfo":
            sec = data[sh[4]:sh[4] + sh[5]]
            break
    info = {}
    for item in sec.split(b"\0"):
        if b"=" in item:
            k, v = item.split(b"=", 1)
            info.setdefault(k.decode("utf-8", "replace"), []).append(v.decode("utf-8", "replace"))
    return info

def norm(n):
    return n.replace("-", "_")

def main(argv):
    base, check, to_stdout, release = "", False, False, None
    i = 0
    while i < len(argv):
        a = argv[i]
        if a in ("-b", "--basedir"):
            i += 1; base = argv[i]
        elif a.startswith("--basedir="):
            base = a.split("=", 1)[1]
        elif a in ("-F", "--filesyms", "-C", "--config"):
            i += 1
        elif a in ("-e", "--errsyms"):
            check = True
        elif a in ("-n", "--show", "--dry-run"):
            to_stdout = True
        elif not a.startswith("-"):
            release = a
        i += 1
    modroot = os.path.join(base if base else "/", "lib", "modules")
    if release is None:
        rels = sorted(os.listdir(modroot)) if os.path.isdir(modroot) else []
        if len(rels) != 1:
            sys.stderr.write("depmod (shim): please give the kernel release\n")
            return 1
        release = rels[0]
    top = os.path.join(modroot, release)
    mods, by_name, infos = {}, {}, {}
    for root, _dirs, files in os.walk(top):
        for fn in files:
            if fn.endswith(".ko"):
                full = os.path.join(root, fn)
                rel = os.path.relpath(full, top)
                mods[rel] = full
                infos[rel] = modinfo(full)
                names = infos[rel].get("name") or [fn[:-3]]
                by_name[norm(names[0])] = rel
                by_name[norm(fn[:-3])] = rel
    lines = []
    for rel in sorted(mods):
        deps = []
        for d in infos[rel].get("depends", []):
            for dep in [x for x in d.split(",") if x]:
                t = by_name.get(norm(dep))
                if t:
                    if t not in deps:
                        deps.append(t)
                elif check:
                    sys.stderr.write("%s needs unknown symbol %s\n" % (rel, dep))
        lines.append("%s: %s" % (rel, " ".join(deps)) if deps else "%s:" % rel)
    text = "".join(l + "\n" for l in lines)
    if to_stdout:
        sys.stdout.write(text)
    else:
        os.makedirs(top, exist_ok=True)
        with open(os.path.join(top, "modules.dep"), "w") as f:
            f.write(text)
    return 0

sys.exit(main(sys.argv[1:]))
EOF
    chmod +x "$TMPBIN/depmod"
    ok "depmod not installed: using a small built-in replacement (modules.dep from .modinfo)"
fi

# 5. arch-chroot fallback: native chroot (on aarch64 nothing else is needed), with
#    /proc /sys /dev /dev/pts /run and a DNS config (Termux keeps it in $PREFIX/etc).
if ! command -v arch-chroot >/dev/null; then
    cat > "$TMPBIN/arch-chroot" <<'EOF'
#!/usr/bin/env bash
chroot_dir=$1; shift
[[ $chroot_dir == /* ]] || chroot_dir=$PWD/$chroot_dir
mountpoint -q "$chroot_dir" 2>/dev/null || mount --bind "$chroot_dir" "$chroot_dir"
trap 'umount -R "$chroot_dir" 2>/dev/null || umount -lR "$chroot_dir" 2>/dev/null || true' EXIT
mkdir -p "$chroot_dir"/proc "$chroot_dir"/sys "$chroot_dir"/dev "$chroot_dir"/run
mountpoint -q "$chroot_dir/proc" || mount -t proc proc -o nosuid,noexec,nodev "$chroot_dir/proc"
mountpoint -q "$chroot_dir/sys" || mount -t sysfs sys -o nosuid,noexec,nodev,ro "$chroot_dir/sys"
mount --rbind /dev "$chroot_dir/dev" && { mount --make-rslave "$chroot_dir/dev" 2>/dev/null || true; }
if [[ -d /dev/pts ]] && ! mountpoint -q "$chroot_dir/dev/pts"; then
    mkdir -p "$chroot_dir/dev/pts"
    mount -t devpts devpts -o gid=5,mode=620,ptmxmode=666 "$chroot_dir/dev/pts" 2>/dev/null || true
fi
if [[ -d /run ]]; then
    mount --rbind /run "$chroot_dir/run" && { mount --make-rslave "$chroot_dir/run" 2>/dev/null || true; }
else
    mount -t tmpfs tmpfs "$chroot_dir/run" 2>/dev/null || true
fi
if [[ -d $chroot_dir/etc ]]; then
    if [[ -s /etc/resolv.conf ]]; then
        cp -L /etc/resolv.conf "$chroot_dir/etc/resolv.conf" 2>/dev/null || true
    elif [[ -n ${PREFIX:-} && -s $PREFIX/etc/resolv.conf ]]; then
        cp -L "$PREFIX/etc/resolv.conf" "$chroot_dir/etc/resolv.conf" 2>/dev/null || true
    elif [[ ! -s $chroot_dir/etc/resolv.conf ]]; then
        printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' > "$chroot_dir/etc/resolv.conf"
    fi
fi
chroot "$chroot_dir" "$@"
EOF
    chmod +x "$TMPBIN/arch-chroot"
    ok "arch-chroot not installed: using a small built-in replacement"
fi

# 6. Android: loop devices live in /dev/block/loop*; make /dev/loop* point there so
#    'mount -o loop' / losetup find them (runs as root).
if (( IS_ANDROID )); then
    as_root sh -c 'if [ -e /dev/block/loop0 ] && [ ! -e /dev/loop0 ]; then
            n=0; while [ $n -lt 16 ]; do
                [ -e /dev/block/loop$n ] && [ ! -e /dev/loop$n ] && ln -s /dev/block/loop$n /dev/loop$n
                n=$((n+1))
            done
            [ -e /dev/block/loop-control ] && [ ! -e /dev/loop-control ] && ln -s /dev/block/loop-control /dev/loop-control
        fi; exit 0' || true
fi

# 7. Android: USB access to /dev/bus/usb needs root, so run fastboot/adb through as_root.
#    (scripts/flash-stock.sh and flash-debug-b.sh call fastboot/adb directly.)
if (( IS_ANDROID )) && [[ $ROOT_KIND != root ]]; then
    for t in fastboot adb; do
        real=$(command -v "$t") || continue
        {
            echo '#!/usr/bin/env bash'
            if [[ $ROOT_KIND == su ]]; then
                printf '%s\n' "$SQ_LINE"
                echo "cmd=\"export PATH=\$(sq \"\$PATH\"); \""
                printf 'cmd+="%s "\n' "$(sq "$real")"
                echo "for a in \"\$@\"; do cmd+=\"\$(sq \"\$a\") \"; done"
                echo "exec $(printf '%q' "$SU_BIN") ${SU_MM[*]} -c \"\$cmd\""
            else
                printf 'exec %q %q "$@"\n' "${ROOT[0]}" "$real"
            fi
        } > "$TMPBIN/$t"
        chmod +x "$TMPBIN/$t"
    done
    ok "fastboot/adb run as root (USB-C OTG access to /dev/bus/usb)"
fi

export PATH="$TMPBIN:$PATH"
command -v chroot >/dev/null || die "chroot not found (Termux: pkg install busybox)"
# ==============================================================================
say "2/9  Repository"
# ==============================================================================
if [[ -d $REPO_DIR/.git ]]; then
    ok "using existing $REPO_DIR"
else
    git clone "$REPO_URL" "$REPO_DIR"
fi
cd "$REPO_DIR"
STATE=$REPO_DIR/.install-cmf-state
WORK=$REPO_DIR/downloads/install-cmf
mkdir -p "$WORK" downloads/alarm firmware toolchain out
FW=$REPO_DIR/firmware/$FW_NAME/images
HALIUM=$REPO_DIR/downloads/halium/system.img

# download <url> <dest>: resumes partial downloads, skips complete ones
download() {
    local url=$1 dest=$2
    [[ -s $dest ]] && { ok "have $(basename "$dest")"; return; }
    echo "  downloading $(basename "$dest")"
    curl -fL --retry 3 -C - -o "$dest.part" "$url"
    mv "$dest.part" "$dest"
}

if [[ $MODE == all || $MODE == build ]]; then
# ==============================================================================
say "3/9  Downloading the external inputs"
# ==============================================================================
avail=$(df -Pk "$REPO_DIR" | awk 'NR==2{print int($4/1048576)}')
(( avail >= 40 )) || warn "only ${avail} GB free in $REPO_DIR; downloads + builds need roughly 40 GB."

# --- 1. stock Nothing OS B4.1 firmware (spike0en/nothing_archive) ---
need_fw=0
for i in boot dtbo init_boot vendor_boot vbmeta lk vendor vendor_dlkm preloader_raw; do
    [[ -f $FW/$i.img ]] || need_fw=1
done
if (( need_fw )); then
    for p in image-boot.7z image-firmware.7z image-logical.7z.001 image-logical.7z.002; do
        download "$FW_BASE/$FW_NAME-$p" "$WORK/$FW_NAME-$p"
    done
    mkdir -p "$FW"
    7z x -y -o"$FW" "$WORK/$FW_NAME-image-boot.7z" >/dev/null
    7z x -y -o"$FW" "$WORK/$FW_NAME-image-firmware.7z" >/dev/null
    7z x -y -o"$FW" "$WORK/$FW_NAME-image-logical.7z.001" >/dev/null
    rm -f "$FW/spike0en_nothing_archive.txt"
    curl -fsSL "$FW_BASE/$FW_NAME-hash.sha256" | tr -d '\r' | grep '\*\./' | sed 's#\*\./#*#' > "$WORK/fw.sha256"
    (cd "$FW" && sha256sum -c --quiet "$WORK/fw.sha256") || die "firmware checksum mismatch; delete $WORK/$FW_NAME-* and re-run"
    ok "firmware $FW_NAME extracted and checksums verified"
else
    ok "firmware already in firmware/$FW_NAME/images"
fi

# --- 2. Clang / LLVM toolchain ---
# The repo scripts hardcode toolchain/clang-r487747c/bin/{clang,llvm-strip}.
# x86_64: download AOSP's linux-x86 clang-r487747c (as before).
# aarch64: that prebuilt is x86_64 and cannot run, so put wrappers to the native
# aarch64 clang/lld/llvm tools there instead.
CLANG_DIR=toolchain/clang-r487747c
if [[ $HOST_ARCH == aarch64 ]]; then
    if [[ -e $CLANG_DIR/bin/clang && ! -e $CLANG_DIR/.native-aarch64 ]]; then
        warn "toolchain/clang-r487747c holds the x86_64 prebuilt; replacing it with native aarch64 wrappers"
        rm -rf "$CLANG_DIR"
    fi
    mkdir -p "$CLANG_DIR/bin"
    real_clang=$(command -v clang)
    clang_major=$("$real_clang" --version 2>/dev/null | sed -n 's/.*clang version \([0-9][0-9]*\).*/\1/p' | head -1)
    # Newer clang warns about things 6.1-era vendor code does; if a warning is an error
    # (-Werror / -Werror=<name>), downgrade just those warnings instead of failing the build.
    {
        echo '#!/usr/bin/env bash'
        echo '# native clang wrapper written by install-cmf-arch.sh (aarch64 host)'
        printf 'exec %q -Wno-error=unused-but-set-variable -Wno-error=unused-but-set-parameter' "$real_clang"
        printf ' -Wno-error=deprecated-declarations -Wno-error=single-bit-bitfield-constant-conversion'
        printf ' -Wno-error=incompatible-function-pointer-types -Wno-error=enum-conversion'
        printf ' -Wno-error=strict-prototypes -Wno-error=unknown-warning-option "$@"\n'
    } > "$CLANG_DIR/bin/clang"
    chmod +x "$CLANG_DIR/bin/clang"
    ln -sfn clang "$CLANG_DIR/bin/clang++"
    for t in ld.lld lld llvm-ar llvm-nm llvm-objcopy llvm-objdump llvm-readelf llvm-strip llvm-ranlib \
             llvm-as llvm-dis llvm-link llvm-profdata llvm-cov llvm-size llvm-strings; do
        if p=$(command -v "$t" 2>/dev/null); then ln -sfn "$p" "$CLANG_DIR/bin/$t"; fi
    done
    [[ -e $CLANG_DIR/bin/ld.lld ]] && ln -sfn ld.lld "$CLANG_DIR/bin/ld"
    # CROSS_COMPILE=aarch64-linux-gnu- names, in case something calls them without LLVM=1
    for pair in gcc:clang cc:clang ld:ld.lld ar:llvm-ar nm:llvm-nm objcopy:llvm-objcopy \
                objdump:llvm-objdump readelf:llvm-readelf strip:llvm-strip; do
        src=${pair#*:}; [[ -e $CLANG_DIR/bin/$src ]] && ln -sfn "$src" "$CLANG_DIR/bin/aarch64-linux-gnu-${pair%%:*}"
    done
    touch "$CLANG_DIR/.native-aarch64"
    ok "native aarch64 toolchain: $("$real_clang" --version | head -1)"
    if [[ -n $clang_major ]] && (( clang_major > 17 )); then
        warn "host clang is $clang_major (Nothing built this 6.1 kernel with clang 17); the wrapper only relaxes -Werror warnings."
    fi
    if (( IS_TERMUX )); then
        warn "Termux's clang targets Android/bionic by default. The kernel build is fine, but the few"
        warn "glibc programs built against the Arch rootfs in build-rootfs.sh may fail to link in Termux."
        warn "If that happens, build in your Flip4 Gentoo chroot instead (native glibc clang)."
    fi
else
    if [[ -x $CLANG_DIR/bin/clang ]]; then
        ok "clang-r487747c already present"
    else
        download "$CLANG_URL" "$WORK/clang-r487747c.tar.gz"
        echo "$CLANG_SHA256  $WORK/clang-r487747c.tar.gz" | sha256sum -c --quiet \
            || die "clang checksum mismatch; delete $WORK/clang-r487747c.tar.gz and re-run"
        mkdir -p "$CLANG_DIR"
        tar -xzf "$WORK/clang-r487747c.tar.gz" -C "$CLANG_DIR"
        ok "clang: $($CLANG_DIR/bin/clang --version | head -1)"
    fi
fi

# --- 3. Arch Linux ARM tarball + static busybox ---
download "$ALARM_URL" downloads/alarm/ArchLinuxARM-aarch64-latest.tar.gz
if [[ -x downloads/alarm/usr/bin/busybox ]]; then
    ok "busybox already present"
else
    # look up the current busybox package name + sha256 in the Arch Linux ARM extra repo db
    curl -fsSL "$ALARM_MIRROR/extra.db" -o "$WORK/extra.db"
    bbinfo=$(tar -xOf "$WORK/extra.db" --wildcards 'busybox-[0-9]*/desc' \
        | awk '/^%FILENAME%/{getline; f=$0} /^%SHA256SUM%/{getline; s=$0} END{print f, s}')
    read -r bbpkg bbsha <<< "$bbinfo"
    [[ -n $bbpkg ]] || die "could not find busybox in $ALARM_MIRROR/extra.db"
    download "$ALARM_MIRROR/$bbpkg" "$WORK/$bbpkg"
    echo "$bbsha  $WORK/$bbpkg" | sha256sum -c --quiet || die "busybox checksum mismatch"
    tar -xJf "$WORK/$bbpkg" -C downloads/alarm usr/bin/busybox
    ok "busybox: $bbpkg"
fi

# --- 4. LuneOS Halium 16 system.img ---
if [[ -s $HALIUM ]]; then
    ok "Halium system.img already present"
else
    download "$HALIUM_URL" "$WORK/$HALIUM_NAME.tar.bz2"
    mkdir -p "$(dirname "$HALIUM")"
    tar -xjf "$WORK/$HALIUM_NAME.tar.bz2" -C "$(dirname "$HALIUM")" system.img
    ok "Halium system.img unpacked"
fi

# --- stock-info: module load order lists, taken from the stock images ---
# build-debug-boot.sh reads these two files; they are not in the git repo.
S1=stock-info/unpacked/vendor_boot_vendor_ramdisk00.d/lib/modules/modules.load
S2=stock-info/vendor_dlkm/modules.load
if [[ -s $S1 && -s $S2 ]]; then
    ok "stock-info module lists already present"
else
    T=$(mktemp -d)
    unpack_bootimg --boot_img "$FW/vendor_boot.img" --out "$T" >/dev/null
    mkdir -p "$T/rd" "$(dirname "$S1")"
    lz4 -dc "$T/vendor_ramdisk00" | (cd "$T/rd" && cpio -idm --quiet lib/modules/modules.load)
    cp "$T/rd/lib/modules/modules.load" "$S1"
    mkdir -p "$T/vdlkm" stock-info/vendor_dlkm
    fsck.erofs --extract="$T/vdlkm" --no-preserve "$FW/vendor_dlkm.img" >/dev/null
    cp "$T/vdlkm/lib/modules/modules.load" "$S2"
    rm -rf "$T"
    ok "stock-info module lists created ($(wc -l < "$S1") + $(wc -l < "$S2") modules)"
fi

# ==============================================================================
say "4/9  Building kernel, boot images and rootfs (this takes a while)"
# ==============================================================================
if done_ fetch && [[ -d src/kernel-6.1 ]]; then ok "sources already fetched"
else scripts/fetch-sources.sh; mark fetch; fi

if done_ kernel && [[ -f out/kernel/arch/arm64/boot/Image ]]; then ok "kernel already built"
else
    scripts/build-kernel.sh all
    mark kernel
fi

if done_ boot && [[ -f out/debug-boot.img && -f out/debug-vendor_boot.img && -f out/debug-init_boot.img ]]; then
    ok "boot images already built"
else scripts/build-debug-boot.sh; mark boot; fi

if done_ rootfs && [[ -f out/rootfs.simg ]]; then ok "rootfs already built"
else
    if as_root mountpoint -q out/rootfs-mnt 2>/dev/null; then as_root umount -R out/rootfs-mnt || true; fi
    as_root env PATH="$PATH" TIMEZONE="$TIMEZONE" PROFILE=phone scripts/build-rootfs.sh
    mark rootfs
fi
fi   # build part

if [[ $MODE == build ]]; then
    say "Build finished (--build-only). Images are in $REPO_DIR/out"
    exit 0
fi

# ---- fastboot helpers --------------------------------------------------------
fb_present() { fastboot devices 2>/dev/null | grep -q . || as_root fastboot devices 2>/dev/null | grep -q .; }
FB() {
    if (( IS_ANDROID )) && [[ $ROOT_KIND == root ]]; then
        fastboot "$@"          # already root: direct /dev/bus/usb access over USB-C OTG
    elif fastboot devices 2>/dev/null | grep -q .; then
        fastboot "$@"
    else
        as_root fastboot "$@"
    fi
}
fb_getvar() { FB getvar "$1" 2>&1 | awk -v k="$1:" '$1==k{print $2; exit}' || true; }
wait_fastboot() {
    echo "$1"
    until fb_present; do sleep 2; done
    sleep 1
    ok "fastboot device: $(FB devices | awk 'NR==1{print $1}')"
}

if [[ $MODE != stage2 ]]; then
# ==============================================================================
say "5/9  Replace U-Boot with the stock bootloader (lk)"
# ==============================================================================
if done_ lk; then
    ok "stock lk already flashed earlier (delete $STATE/lk to do it again)"
else
    cat <<EOF
The phone currently runs U-Boot (from postmarketOS). Nothing's Android kernel needs
the stock MediaTek bootloader, so stock lk.img goes back first.

  1. Power the phone off and unplug USB.
  2. Power it on and hold Volume DOWN right after it vibrates (U-Boot fastboot).
  3. Plug in USB$( (( IS_ANDROID )) && printf '%s' " (USB-C to USB-C cable from this phone; turn on OTG if the Flip4 asks)" ).
EOF
    pause "Press Enter when the phone is in U-Boot fastboot"
    wait_fastboot "Waiting for the phone in fastboot..."
    prod=$(fb_getvar product)
    echo "  fastboot product: ${prod:-unknown}"
    skip_lk=0
    if [[ $prod == k6878v1_64 ]]; then
        warn "This looks like the STOCK bootloader already (product k6878v1_64), not U-Boot."
        ask "Flash stock lk anyway?" || { skip_lk=1; mark lk; }
    fi
    if (( ! skip_lk )); then
        # The GPT has lk_a and lk_b. Ask U-Boot which names it knows; if it can't
        # answer, write both slots.
        targets=()
        for p in lk_a lk_b lk; do
            sz=$(fb_getvar "partition-size:$p")
            [[ -n $sz && $sz != 0* ]] && targets+=("$p")
        done
        (( ${#targets[@]} )) || targets=(lk_a lk_b)
        echo "  will flash $FW/lk.img to: ${targets[*]}"
        confirm_word "Flash stock lk now?" FLASH
        flashed=0
        for p in "${targets[@]}"; do
            if FB flash "$p" "$FW/lk.img"; then flashed=$((flashed+1)); else warn "flashing $p failed"; fi
        done
        (( flashed )) || die "could not flash lk. Check 'fastboot getvar all' for the partition names."
        mark lk
        FB reboot || true
        echo
        echo "Now boot the STOCK bootloader's fastboot:"
        echo "  power the phone off, then hold Power + Volume DOWN until the fastboot screen appears, plug in USB."
    fi
fi

# ==============================================================================
say "6/9  Flash Nothing OS B4.1, the Arch rootfs and our kernel"
# ==============================================================================
if done_ debug_b; then
    ok "phone already flashed earlier (delete $STATE/flash_stock, userdata, debug_b to redo)"
else
    wait_fastboot "Waiting for the phone in stock fastboot (Power + Volume DOWN)..."
    prod=$(fb_getvar product)
    [[ $prod == k6878v1_64 ]] || die "fastboot product is '${prod:-unknown}', expected k6878v1_64 (stock bootloader). Is U-Boot still on lk?"

    cat <<EOF

${R}WARNING${N}: the next steps ERASE ALL DATA on the phone (userdata + metadata).
Back up anything you need first.
Never lock the bootloader again while this system is installed.
EOF
    if ! done_ flash_stock; then
        confirm_word "Flash stock Nothing OS B4.1 to both slots (AVB off)?" ERASE
        scripts/flash-stock.sh "$FW"
        mark flash_stock
    else ok "flash-stock already done"; fi

    if ! done_ userdata; then
        fb_present || wait_fastboot "Waiting for fastboot..."
        confirm_word "Write the Arch rootfs to userdata?" ERASE
        FB flash userdata out/rootfs.simg
        mark userdata
    else ok "userdata already flashed"; fi

    echo "Flashing our kernel + initramfs to slot b and booting it..."
    scripts/flash-debug-b.sh
    mark debug_b
fi
fi   # flash part

# ==============================================================================
say "7/9  USB network to the phone (172.16.42.1)"
# ==============================================================================
echo "Waiting for the phone to boot Arch and show up as a USB network device."
echo "(The screen stays BLACK on this first boot. That is expected.)"
usbif=
for _ in $(seq 150); do
    for d in /sys/class/net/*; do
        drv=$(basename "$(readlink -f "$d/device/driver" 2>/dev/null)" 2>/dev/null || true)
        case $drv in cdc_ncm|rndis_host|cdc_ether) usbif=$(basename "$d"); break ;; esac
        # Android names the USB network device usb0 / rndis0 (sometimes ethN) and a chroot
        # may not see the driver symlink.
        if (( IS_ANDROID )) && [[ -z $drv || $drv == rndis_host || $drv == cdc_* ]]; then
            case $(basename "$d") in
                usb[0-9]*|rndis[0-9]*) usbif=$(basename "$d"); break ;;
            esac
        fi
    done
    [[ -n $usbif ]] && break
    sleep 2
done
if [[ -z $usbif ]] && (( IS_ANDROID )); then
    warn "no USB network device from the CMF Phone 1 found over USB-C OTG."
    warn "If the CMF Phone 1 is on the same Wi-Fi / your Flip4's hotspot, SSH to its WLAN address instead,"
    warn "or check that the Flip4 is USB host (OTG) and 'ip link' shows usb0/rndis0."
fi
[[ -n $usbif ]] || die "no USB network device from the phone found. Check the cable; 'ip link' should show a new usb/enpXsY interface."
ok "phone USB network interface: $usbif"

# NetworkManager would wipe a manual address; tell it to leave this interface alone.
if command -v nmcli >/dev/null && nmcli -t general status >/dev/null 2>&1; then
    as_root nmcli device set "$usbif" managed no || true
fi
as_root ip link set "$usbif" up
if ! ip -4 addr show dev "$usbif" | grep -q '172\.16\.42\.2/'; then
    as_root ip addr add 172.16.42.2/24 dev "$usbif"
fi
for _ in $(seq 60); do ping -c1 -W2 172.16.42.1 >/dev/null 2>&1 && break; sleep 2; done
ping -c1 -W2 172.16.42.1 >/dev/null 2>&1 || die "phone does not answer at 172.16.42.1 yet. Wait a minute and re-run with --stage2."
ok "phone answers at 172.16.42.1"

# ==============================================================================
say "8/9  Share this device's internet with the phone"
# ==============================================================================
if (( IS_ANDROID )); then
    # Android's netd uses its own policy routing tables and may undo manual rules.
    as_root ip rule add to 172.16.42.0/24 lookup main pref 9000 2>/dev/null || true
    as_root scripts/host-nat.sh up || warn "NAT setup failed (Android netd often manages this itself)."
    warn "If the CMF Phone 1 has no internet, connect it to this phone's Wi-Fi hotspot or your home Wi-Fi:"
    echo "      scripts/phone-ssh.sh 'nmcli device wifi connect <SSID> password <PASSWORD>'"
else
    as_root scripts/host-nat.sh up || warn "NAT setup failed; the phone needs internet for the next step (or use WLAN on the phone)."
fi
if scripts/phone-ssh.sh 'timeout 15 curl -fsS -o /dev/null https://archlinuxarm.org && echo online' 2>/dev/null | grep -q online; then
    ok "phone is online"
else
    warn "could not confirm internet on the phone. If the second stage fails downloading, fix NAT and re-run with --stage2."
fi

# ==============================================================================
say "9/9  Second stage: Halium, libhybris, wlroots (compiled on the phone)"
# ==============================================================================
[[ -s $HALIUM ]] || die "missing $HALIUM (run without --stage2 once to download it)"
if done_ stage2; then
    ok "second stage already done (delete $STATE/stage2 to run it again)"
else
    echo "This compiles on the phone and takes a long time."
    if [[ ${PHOSH:-} == 1 ]] || ask "Keep Phosh as the shell (otherwise the Nothing shell is installed)?"; then
        PHOSH=1 scripts/setup-phone.sh "$HALIUM"
    else
        scripts/setup-phone.sh "$HALIUM"
    fi
    mark stage2
fi

cat <<EOF

${G}Done.${N} The phone reboots into the GPU shell.
Login: user alarm, password alarm. Change it (passwd) because SSH is on.
Slot a still has Nothing OS: in fastboot, 'fastboot --set-active=a && fastboot reboot' boots it.
To undo NAT later:  $(root_hint)scripts/host-nat.sh down
EOF
