#!/usr/bin/env bash
# build-musl-blfs.sh — minimal musl LFS for the aarch64 QEMU virt machine.
#
# Native mode (NATIVE=1): runs on the host as a normal user.
#   aarch64 host: builds musl and uses its musl-gcc wrapper around the host gcc.
#   x86_64 host:  uses an aarch64-linux-musl cross toolchain (musl.cc).
#   $LFS is a plain directory (sysroot); no disk, no mount, no root.
# VM mode (NATIVE=0): runs inside the Alpine aarch64 build VM as root.
#
# Alpine's own gcc is already an aarch64 musl compiler, so there is no cross
# toolchain and no temporary-tools pass. Every package is built with that gcc
# pointed at $LFS as its sysroot (lfs-cc), the same approach as lfs-droid.
#
# Default system: linux-headers, musl, busybox (sh, coreutils, init, udhcpc),
# dropbear, a small config, and a tiny Linux 7.3 kernel. Everything else is
# opt-in in blfs.conf.
#
# Resumable: each finished step is a line in $LFS/sources/.state.
# Per-step logs: $LFS/sources/.logs/<step>.log
#   --until <step>   stop after that step
#   --list           print step names
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
CONF_FILE="${BLFS_CONF:-$SCRIPT_DIR/blfs.conf}"
if [ -f "$CONF_FILE" ]; then
  # shellcheck disable=SC1090
  . "$CONF_FILE"
fi

NATIVE="${NATIVE:-0}"
TARGET_DISK="${TARGET_DISK:-/dev/vdb}"
if [ "$NATIVE" = "1" ]; then
  LFS="${LFS:?NATIVE=1 needs LFS=<sysroot directory>}"
else
  LFS="${LFS:-/mnt/lfs}"
fi
# Directory that holds the downloaded toolchain (cross) or the musl-gcc wrapper.
TOOLCHAIN_DIR="${TOOLCHAIN_DIR:-}"
case "$(uname -m)" in
  aarch64|arm64) MUSL_TC_NAME="aarch64-linux-musl-native" ;;
  *) MUSL_TC_NAME="aarch64-linux-musl-cross" ;;
esac
MUSL_CC_URL="${MUSL_CC_URL:-https://musl.cc/$MUSL_TC_NAME.tgz}"
TARGET_HOSTNAME="${TARGET_HOSTNAME:-musl-blfs}"
TOKYO_NIGHT="${TOKYO_NIGHT:-1}"
KERNEL_VER="${KERNEL_VER:-7.3.11}"
KERNEL_LOCALVERSION="${KERNEL_LOCALVERSION:--musl-blfs}"
WITH_BASH="${WITH_BASH:-0}"
WITH_X11="${WITH_X11:-0}"
STRIP_FINAL="${STRIP_FINAL:-1}"
BLFS_PACKAGES="${BLFS_PACKAGES:-}"

if [ -z "${JOBS:-}" ]; then
  if [ -n "${BUILD_JOBS:-}" ]; then
    JOBS="$BUILD_JOBS"
  else
    _np="$(nproc 2>/dev/null || echo 2)"
    JOBS=$(( _np / 2 ))
    [ "$JOBS" -lt 1 ] && JOBS=1
  fi
fi

UNTIL_STEP=""
LIST_ONLY=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --until) UNTIL_STEP="${2:?--until requires a step name}"; shift 2 ;;
    --list)  LIST_ONLY=1; shift ;;
    --chroot) shift ;; # accepted for compatibility; this build does not chroot to compile
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

if [ "$NATIVE" = "1" ]; then
  SRC="${SRC_DIR:-$(dirname "$LFS")/sources}"
else
  SRC="$LFS/sources"
fi
STATE="$SRC/.state"
# Builds made with the old musl-gcc wrapper (aarch64 hosts) must redo toolwrap + musl.
if [ -f "$SRC/.toolbin/lfs-cc" ] && grep -q '/musl/bin/musl-gcc' "$SRC/.toolbin/lfs-cc" && [ -f "$STATE" ]; then
  sed -i -e '/^03-toolwrap$/d' -e '/^05-musl$/d' "$STATE"
fi
# Older rcS printed Linux-console palette escapes (ESC ]P...) to the serial port;
# terminals like foot/Termux treat that as an unterminated OSC and swallow all
# output after it, hiding the login prompt. Redo the config step to drop it.
if [ -f "$STATE" ] && grep -q 'P01a1b26' "$LFS/etc/init.d/rcS" 2>/dev/null; then
  sed -i '/^90-config$/d' "$STATE"
fi
LOGDIR="$SRC/.logs"
BUILDROOT="$SRC/.build"
TOOLS="$SRC/.toolbin"

export LFS JOBS LC_ALL=POSIX
export MAKEFLAGS="-j${JOBS}"
export PATH="$PATH:/usr/sbin:/sbin"
export CFLAGS="-O2 -pipe"
export CXXFLAGS="-O2 -pipe"
export FORCE_UNSAFE_CONFIGURE=1
umask 022

c_blue=$'\033[38;2;122;162;247m'
c_green=$'\033[38;2;158;206;106m'
c_yellow=$'\033[38;2;224;175;104m'
c_red=$'\033[38;2;247;118;142m'
c_reset=$'\033[0m'

log()  { printf '%s[musl-blfs]%s %s\n' "$c_blue" "$c_reset" "$*"; }
ok()   { printf '%s[   OK   ]%s %s\n' "$c_green" "$c_reset" "$*"; }
skip() { printf '%s[  SKIP  ]%s %s\n' "$c_yellow" "$c_reset" "$*"; }
fail() { printf '%s[  FAIL  ]%s %s\n' "$c_red" "$c_reset" "$*" >&2; }

is_done() { [ -f "$STATE" ] && grep -qx "$1" "$STATE"; }
mark_done() { echo "$1" >> "$STATE"; }

tb() {
  find "$SRC" -maxdepth 1 -type f -name "${1}-[0-9]*.tar.*" | sort | head -n1
}

unpack() {
  local name="$1" archive
  archive="$(tb "$name")"
  [ -n "$archive" ] || { fail "Tarball not found for $name in $SRC"; return 1; }
  rm -rf "${BUILDROOT:?}/$name"
  mkdir -p "$BUILDROOT/$name"
  tar -xf "$archive" -C "$BUILDROOT/$name" --strip-components=1
  cd "$BUILDROOT/$name"
}

cleanup_build() {
  cd "$SRC"
  rm -rf "${BUILDROOT:?}/$1"
}

run_step() {
  local name="$1" fn="$2"
  if [ "$LIST_ONLY" = "1" ]; then
    printf '%s\n' "$name"
    return 0
  fi
  if is_done "$name"; then
    skip "$name"
  else
    mkdir -p "$LOGDIR" "$BUILDROOT"
    local logfile="$LOGDIR/${name}.log"
    log "Running step: $name (log: $logfile, JOBS=$JOBS)"
    local t0 t1
    t0="$(date +%s)"
    # Not an `if` condition: bash ignores set -e inside a tested subshell.
    local rc=0
    set +e
    ( set -euo pipefail; "$fn" ) >"$logfile" 2>&1
    rc=$?
    set -e
    if [ "$rc" -eq 0 ]; then
      t1="$(date +%s)"
      mark_done "$name"
      ok "$name ($((t1 - t0))s)"
    else
      fail "$name failed! Last 40 lines of $logfile:"
      tail -n 40 "$logfile" >&2 || true
      exit 1
    fi
  fi
  if [ -n "$UNTIL_STEP" ] && [ "$name" = "$UNTIL_STEP" ]; then
    log "Reached --until target: $UNTIL_STEP. Stopping cleanly."
    exit 0
  fi
}

fetch_one() {
  local url="$1" fname
  fname="$(basename "$url")"
  if [ -s "$SRC/$fname" ]; then
    return 0
  fi
  echo "Downloading $fname ..."
  curl -fsSL --retry 3 --retry-delay 2 -C - "$url" -o "$SRC/${fname}.part"
  mv "$SRC/${fname}.part" "$SRC/$fname"
}

# autoconf --host: required when cross compiling from a non-aarch64 host.
cfg_host=()
if [ "$NATIVE" = "1" ]; then
  # Always configure as a cross build: the host (glibc) can't run test programs
  # linked against the new musl sysroot, so configure must not try.
  case "$(uname -m)" in
    aarch64|arm64) cfg_host=(--host=aarch64-linux-musl --build=aarch64-unknown-linux-gnu) ;;
    *) cfg_host=(--host=aarch64-linux-musl) ;;
  esac
fi

# musl.cc native toolchains ship unprefixed binutils; add aarch64-linux-musl-* names
# so --host builds find them, and put the toolchain on PATH.
tc_links() {
  local bin="$1" t
  [ -d "$bin" ] || return 0
  for t in ar as ld nm ranlib strip objcopy objdump readelf; do
    [ -e "$bin/aarch64-linux-musl-$t" ] || { [ -e "$bin/$t" ] && ln -s "$t" "$bin/aarch64-linux-musl-$t"; }
  done
  # Append, never prepend: the native toolchain ships a plain gcc/ar that must
  # not shadow the host ones (host build tools have to run on the glibc host).
  export PATH="$PATH:$bin"
}
if [ "$NATIVE" = "1" ]; then
  tc_links "${TOOLCHAIN_DIR:-$(dirname "$LFS")/toolchain}/$MUSL_TC_NAME/bin"
fi

want() {
  local p
  for p in $BLFS_PACKAGES; do
    [ "$p" = "$1" ] && return 0
  done
  return 1
}

# Redo the config step when fastfetch was added to or removed from BLFS_PACKAGES.
if [ -f "$STATE" ] && grep -qx 90-config "$STATE"; then
  if want fastfetch && { ! grep -q fastfetch "$LFS/etc/profile" 2>/dev/null || [ ! -f "$LFS/etc/xdg/fastfetch/logo.txt" ] || ! cmp -s "$SCRIPT_DIR/lfs-musl-logo.txt" "$LFS/etc/xdg/fastfetch/logo.txt" || ! grep -q 'logo-position top' "$LFS/etc/profile" 2>/dev/null || ! grep -q '"terminalfont"' "$LFS/etc/xdg/fastfetch/config.jsonc" 2>/dev/null || ! grep -q 'ff-init' "$LFS/etc/xdg/fastfetch/config.jsonc" 2>/dev/null || [ ! -x "$LFS/usr/bin/ff-wm" ] || [ ! -x "$LFS/usr/bin/ff-libc" ] || ! grep -q '"Session"' "$LFS/etc/xdg/fastfetch/config.jsonc" 2>/dev/null; }; then
    sed -i '/^90-config$/d' "$STATE"
  elif ! want fastfetch && grep -q fastfetch "$LFS/etc/profile" 2>/dev/null; then
    sed -i '/^90-config$/d' "$STATE"
  fi
fi

# If a package was added to blfs.conf after sources were downloaded, fetch again.
if [ -f "$STATE" ] && grep -qx 02-sources "$STATE"; then
  _missing=0
  want wget && [ -z "$(tb wget)" ] && _missing=1
  want fastfetch && [ -z "$(tb fastfetch)" ] && _missing=1
  [ "$WITH_X11" = "1" ] && [ -z "$(tb xorg-server)" ] && _missing=1
  [ "$WITH_X11" = "1" ] && [ -z "$(tb expat)" ] && _missing=1
  [ "$WITH_X11" = "1" ] && [ -z "$(tb libevdev)" ] && _missing=1
  [ "$WITH_X11" = "1" ] && [ -z "$(tb mtdev)" ] && _missing=1
  [ "$WITH_X11" = "1" ] && [ -z "$(tb libXinerama)" ] && _missing=1
  [ "$WITH_X11" = "1" ] && [ -z "$(tb svkbd)" ] && _missing=1
  [ "$WITH_X11" = "1" ] && [ -z "$(tb xdotool)" ] && _missing=1
  want dillo && [ -z "$(tb dillo)" ] && _missing=1
  [ "$WITH_BASH" = "1" ] && [ -z "$(tb bash)" ] && _missing=1
  if [ "$_missing" = 1 ]; then
    sed -i '/^02-sources$/d' "$STATE"
  fi
fi

# Redo dwm when Dillo is added, so it gets the Alt+Shift+b binding.
if [ -f "$STATE" ] && want dillo && [ "$WITH_X11" = "1" ] && grep -qx 40-x11 "$STATE" && ! grep -aq 'dillo' "$LFS/usr/bin/dwm" 2>/dev/null; then
  sed -i -e '/^40-x11$/d' -e '/^98-strip$/d' -e '/^99-check$/d' "$STATE"
fi

# Recreate the compiler wrappers when lfs-cxx is missing (added with Dillo).
if [ -f "$STATE" ] && [ ! -x "$SRC/.toolbin/lfs-cxx" ]; then
  sed -i "/^03-toolwrap$/d" "$STATE"
fi

# Redo the config step when X11 is on but /etc/profile lacks the DISPLAY export.
if [ -f "$STATE" ] && [ "$WITH_X11" = "1" ] && grep -qx 90-config "$STATE" && ! grep -q '/tmp/.X11-unix/X0' "$LFS/etc/profile" 2>/dev/null; then
  sed -i '/^90-config$/d' "$STATE"
fi

# Redo X11 when an earlier X11 build predates svkbd.
if [ -f "$STATE" ] && [ "$WITH_X11" = "1" ] && grep -qx 40-x11 "$STATE" && { [ ! -x "$LFS/usr/bin/svkbd" ] || [ ! -x "$LFS/usr/bin/xdotool" ]; }; then
  sed -i -e '/^40-x11$/d' -e '/^98-strip$/d' -e '/^99-check$/d' "$STATE"
fi

# Redo X11 and the kernel when WITH_X11 changes after an earlier build.
if [ -f "$STATE" ]; then
  if [ "$WITH_X11" = "1" ] && ! grep -qx 40-x11 "$STATE"; then
    sed -i -e '/^95-kernel$/d' -e '/^98-strip$/d' -e '/^99-check$/d' "$STATE"
  elif [ "$WITH_X11" != "1" ] && [ -f "$LFS/boot/config-${KERNEL_VER}" ] && grep -q '^CONFIG_DRM_VIRTIO_GPU=y' "$LFS/boot/config-${KERNEL_VER}"; then
    sed -i -e '/^95-kernel$/d' -e '/^99-check$/d' "$STATE"
  fi
fi

# ---------------------------------------------------------------- disk
prep_disk() {
  if [ "$NATIVE" = "1" ]; then
    mkdir -p "$LFS" "$SRC" "$LOGDIR" "$BUILDROOT"
    return 0
  fi
  local part="${TARGET_DISK}1"
  [ -b "$TARGET_DISK" ] || { fail "Target disk $TARGET_DISK not found"; exit 1; }
  if [ ! -b "$part" ]; then
    log "Partitioning $TARGET_DISK (GPT, single ext4 partition)..."
    parted -s "$TARGET_DISK" mklabel gpt mkpart primary ext4 1MiB 100%
    local _
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      [ -b "$part" ] && break
      sleep 1
    done
    [ -b "$part" ] || { fail "Partition $part did not appear"; exit 1; }
    mkfs.ext4 -F -L musl-blfs "$part"
  fi
  mkdir -p "$LFS"
  if ! mountpoint -q "$LFS"; then
    mount "$part" "$LFS"
  fi
  mkdir -p "$SRC" "$LOGDIR" "$BUILDROOT"
}

# ---------------------------------------------------------------- steps
s_layout() {
  mkdir -pv "$LFS"/{boot,dev,proc,sys,run,tmp,root,home,etc,var}
  mkdir -pv "$LFS"/usr/{bin,sbin,lib,include,share}
  mkdir -pv "$LFS"/var/{log,tmp}
  chmod 1777 "$LFS/tmp" "$LFS/var/tmp"
  chmod 0750 "$LFS/root"
  local d
  for d in bin lib sbin; do
    [ -L "$LFS/$d" ] || ln -sv "usr/$d" "$LFS/$d"
  done
}

s_sources() {
  fetch_one "https://cdn.kernel.org/pub/linux/kernel/v7.x/linux-${KERNEL_VER}.tar.xz"
  fetch_one "https://musl.libc.org/releases/musl-1.2.6.tar.gz"
  fetch_one "https://busybox.net/downloads/busybox-1.38.0.tar.bz2"
  fetch_one "https://matt.ucc.asn.au/dropbear/releases/dropbear-2026.95.tar.bz2"

  if [ "$WITH_BASH" = "1" ]; then
    fetch_one "https://ftpmirror.gnu.org/bash/bash-5.3.tar.gz"
  fi

  local need_zlib=0 need_ssl=0 need_nl=0 need_ncurses=0
  if want curl || want wget || want git; then need_zlib=1; need_ssl=1; fi
  if want curl || want git; then fetch_one "https://curl.se/ca/cacert.pem"; fi
  if want curl || want git; then fetch_one "https://curl.se/download/curl-8.17.0.tar.xz"; fi
  if want wget; then fetch_one "https://ftpmirror.gnu.org/wget/wget-1.25.0.tar.gz"; fi
  if want git; then fetch_one "https://www.kernel.org/pub/software/scm/git/git-2.51.0.tar.xz"; fi
  if want nano; then need_ncurses=1; fetch_one "https://www.nano-editor.org/dist/v8/nano-8.6.tar.xz"; fi
  if want iw || want wpa_supplicant; then need_nl=1; fi
  if want iw; then fetch_one "https://www.kernel.org/pub/software/network/iw/iw-6.9.tar.xz"; fi
  if want wpa_supplicant; then need_ssl=1; fetch_one "https://w1.fi/releases/wpa_supplicant-2.11.tar.gz"; fi
  if want fastfetch; then need_zlib=1; fetch_one "https://github.com/fastfetch-cli/fastfetch/archive/2.66.1/fastfetch-2.66.1.tar.gz"; fi
  if want dillo; then
    need_zlib=1; need_ssl=1
    fetch_one "https://curl.se/ca/cacert.pem"
    fetch_one "https://github.com/fltk/fltk/releases/download/release-1.3.11/fltk-1.3.11-source.tar.gz"
    fetch_one "https://download.sourceforge.net/libpng/libpng-1.6.50.tar.xz"
    fetch_one "https://github.com/libjpeg-turbo/libjpeg-turbo/releases/download/3.1.2/libjpeg-turbo-3.1.2.tar.gz"
    fetch_one "https://dillo-browser.org/release/3.3.0/dillo-3.3.0.tar.gz"
  fi
  if [ "$WITH_X11" = "1" ]; then
    need_zlib=1
    local u
    for u in $X11_URLS; do fetch_one "$u"; done
  fi
  [ "$need_zlib" = 1 ] && fetch_one "https://zlib.net/fossils/zlib-1.3.1.tar.gz"
  [ "$need_ssl" = 1 ] && fetch_one "https://github.com/openssl/openssl/releases/download/openssl-3.5.2/openssl-3.5.2.tar.gz"
  [ "$need_nl" = 1 ] && fetch_one "https://github.com/thom311/libnl/releases/download/libnl3_11_0/libnl-3.11.0.tar.gz"
  [ "$need_ncurses" = 1 ] && fetch_one "https://invisible-mirror.net/archives/ncurses/ncurses-6.5.tar.gz"

  local p
  for p in $BLFS_PACKAGES; do
    case "$p" in
      curl|wget|git|nano|iw|wpa_supplicant|ca-certificates|fastfetch|dillo) ;;
      openssh|dropbear|dhcpcd|opendoas|libnl|htop|tmux|libevent)
        echo "Note: '$p' is not a separate step in the minimal build (dropbear and busybox udhcpc are always installed)." ;;
      *) echo "Warning: unknown BLFS package in blfs.conf: $p" >&2 ;;
    esac
  done
}

X11_URLS="
https://xorg.freedesktop.org/releases/individual/util/util-macros-1.20.2.tar.xz
https://xorg.freedesktop.org/releases/individual/proto/xorgproto-2024.1.tar.xz
https://xorg.freedesktop.org/releases/individual/lib/xtrans-1.5.2.tar.xz
https://xorg.freedesktop.org/releases/individual/lib/libXau-1.0.12.tar.xz
https://xorg.freedesktop.org/releases/individual/lib/libXdmcp-1.1.5.tar.xz
https://xorg.freedesktop.org/releases/individual/proto/xcb-proto-1.17.0.tar.xz
https://xorg.freedesktop.org/releases/individual/lib/libxcb-1.17.0.tar.xz
https://xorg.freedesktop.org/releases/individual/lib/libX11-1.8.10.tar.xz
https://xorg.freedesktop.org/releases/individual/lib/libXext-1.3.6.tar.xz
https://xorg.freedesktop.org/releases/individual/lib/libXrender-0.9.11.tar.xz
https://xorg.freedesktop.org/releases/individual/lib/libXfixes-6.0.1.tar.xz
https://download-mirror.savannah.gnu.org/releases/freetype/freetype-2.13.3.tar.xz
https://github.com/libexpat/libexpat/releases/download/R_2_7_3/expat-2.7.3.tar.xz
https://www.freedesktop.org/software/fontconfig/release/fontconfig-2.15.0.tar.xz
https://xorg.freedesktop.org/releases/individual/lib/libXft-2.3.8.tar.xz
https://dl.suckless.org/dwm/dwm-6.5.tar.gz
https://dl.suckless.org/st/st-0.9.2.tar.gz
https://dl.suckless.org/tools/dmenu-5.3.tar.gz
https://www.x.org/pub/individual/lib/libfontenc-1.1.10.tar.xz
https://www.x.org/pub/individual/lib/libXfont2-2.0.10.tar.xz
https://www.x.org/pub/individual/lib/pixman-0.44.2.tar.xz
https://dri.freedesktop.org/libdrm/libdrm-2.4.124.tar.xz
https://www.x.org/pub/individual/lib/libpciaccess-0.19.1.tar.xz
https://www.x.org/pub/individual/lib/libxkbfile-1.2.0.tar.xz
https://www.x.org/pub/individual/lib/libxshmfence-1.3.3.tar.xz
https://www.x.org/pub/individual/lib/libxcvt-0.1.3.tar.xz
https://www.x.org/pub/individual/data/xkeyboard-config/xkeyboard-config-2.45.tar.xz
https://www.x.org/pub/individual/app/xkbcomp-1.5.0.tar.xz
https://www.x.org/pub/individual/xserver/xorg-server-21.1.18.tar.xz
https://www.freedesktop.org/software/libevdev/libevdev-1.13.6.tar.xz
https://bitmath.org/code/mtdev/mtdev-1.1.7.tar.bz2
https://www.x.org/pub/individual/driver/xf86-input-evdev-2.11.0.tar.xz
https://www.x.org/pub/individual/app/xinit-1.4.4.tar.xz
https://www.x.org/pub/individual/lib/libICE-1.1.1.tar.xz
https://www.x.org/pub/individual/lib/libSM-1.2.4.tar.xz
https://www.x.org/pub/individual/lib/libXt-1.3.0.tar.xz
https://www.x.org/pub/individual/lib/libXmu-1.2.1.tar.xz
https://www.x.org/pub/individual/lib/libXinerama-1.1.5.tar.xz
https://www.x.org/pub/individual/app/xauth-1.1.5.tar.xz
https://github.com/JetBrains/JetBrainsMono/releases/download/v2.304/JetBrainsMono-2.304.zip
https://www.x.org/pub/individual/lib/libXi-1.8.4.tar.xz
https://www.x.org/pub/individual/lib/libXtst-1.2.6.tar.xz
https://dl.suckless.org/tools/svkbd-0.4.2.tar.gz
https://github.com/jordansissel/xdotool/releases/download/v3.20211022.1/xdotool-3.20211022.1.tar.gz
"

# Pick the musl compiler for native builds.
# Sets CC_REAL (the compiler the wrapper calls) and KCROSS (kernel CROSS_COMPILE).
setup_native_cc() {
  local tc
  [ -n "$TOOLCHAIN_DIR" ] || TOOLCHAIN_DIR="$(dirname "$LFS")/toolchain"
  mkdir -p "$TOOLCHAIN_DIR"
  if [ -n "${MUSL_CC:-}" ]; then
    CC_REAL="$MUSL_CC"
  else
    # Prebuilt, statically linked musl.cc toolchain: aarch64-linux-musl-native on
    # aarch64 hosts (runs on the phone), aarch64-linux-musl-cross elsewhere.
    tc="$TOOLCHAIN_DIR/$MUSL_TC_NAME"
    if [ ! -x "$tc/bin/aarch64-linux-musl-gcc" ]; then
      echo "Downloading $MUSL_TC_NAME toolchain from $MUSL_CC_URL ..."
      curl -fL --retry 3 -o "$TOOLCHAIN_DIR/tc.tgz.part" "$MUSL_CC_URL"
      mv "$TOOLCHAIN_DIR/tc.tgz.part" "$TOOLCHAIN_DIR/tc.tgz"
      tar -xzf "$TOOLCHAIN_DIR/tc.tgz" -C "$TOOLCHAIN_DIR"
      rm -f "$TOOLCHAIN_DIR/tc.tgz"
    fi
    CC_REAL="$tc/bin/aarch64-linux-musl-gcc"
    # musl's own build calls aarch64-linux-musl-ar etc. by name.
    tc_links "$tc/bin"
  fi
  [ -x "$CC_REAL" ] || command -v "$CC_REAL" >/dev/null 2>&1 || { echo "musl compiler not found: $CC_REAL"; exit 1; }
  echo "musl compiler: $CC_REAL"
  "$CC_REAL" -dumpmachine
}

s_toolwrap() {
  mkdir -p "$TOOLS" "$LFS/usr/lib"
  local cc="gcc" sysroot_flag="--sysroot=$LFS"
  if [ "$NATIVE" = "1" ]; then
    setup_native_cc
    cc="$CC_REAL"
    # musl-gcc on a native aarch64 glibc host already injects musl headers and
    # start files through its specs; --sysroot would redirect those paths.
    case "$CC_REAL" in *musl-gcc) sysroot_flag="" ;; esac
  fi
  cat > "$TOOLS/lfs-cc" <<W
#!/bin/sh
case " \$* " in *" -E "*|*" -c "*|*" -S "*|*" -M "*) exec $cc $sysroot_flag -isystem $LFS/usr/include "\$@";; esac
exec $cc $sysroot_flag -isystem $LFS/usr/include -B$LFS/usr/lib -L$LFS/usr/lib -static-libgcc -Wl,-rpath-link,$LFS/usr/lib "\$@"
W
  chmod 755 "$TOOLS/lfs-cc"
  # C++ sibling with the same sysroot handling (FLTK, Dillo).
  cxx="${cc%gcc}g++"
  [ "$cxx" != "$cc" ] || cxx="g++"
  cat > "$TOOLS/lfs-cxx" <<W
#!/bin/sh
case " \$* " in *" -E "*|*" -c "*|*" -S "*|*" -M "*) exec $cxx $sysroot_flag -isystem $LFS/usr/include "\$@";; esac
exec $cxx $sysroot_flag -isystem $LFS/usr/include -B$LFS/usr/lib -L$LFS/usr/lib -static-libgcc -Wl,-rpath-link,$LFS/usr/lib "\$@"
W
  chmod 755 "$TOOLS/lfs-cxx"
  # Alpine gcc specs mention -lssp_nonshared; musl already has the protector.
  ar rc "$LFS/usr/lib/libssp_nonshared.a"
  export CC="$TOOLS/lfs-cc"
  export PKG_CONFIG_LIBDIR="$LFS/usr/lib/pkgconfig:$LFS/usr/share/pkgconfig"
  export PKG_CONFIG_SYSROOT_DIR="$LFS"
}

use_sysroot() {
  export CC="$TOOLS/lfs-cc"
  export PKG_CONFIG_LIBDIR="$LFS/usr/lib/pkgconfig:$LFS/usr/share/pkgconfig"
  export PKG_CONFIG_SYSROOT_DIR="$LFS"
}

s_headers() {
  unpack linux
  make mrproper
  make ARCH=arm64 headers
  find usr/include -type f ! -name '*.h' -delete
  cp -r usr/include "$LFS/usr"
  cleanup_build linux
}

s_musl() {
  use_sysroot
  # 03-toolwrap may have been skipped on resume; make sure the cross tools are on PATH.
  [ -n "$TOOLCHAIN_DIR" ] || TOOLCHAIN_DIR="$(dirname "$LFS")/toolchain"
  if [ "$NATIVE" = "1" ] && [ -d "$TOOLCHAIN_DIR/$MUSL_TC_NAME/bin" ]; then
    export PATH="$PATH:$TOOLCHAIN_DIR/$MUSL_TC_NAME/bin"
  fi
  unpack musl
  local muslcc="gcc"
  if [ "$NATIVE" = "1" ]; then
    muslcc="$TOOLS/lfs-cc"
  fi
  ./configure --prefix=/usr --syslibdir=/usr/lib --disable-static CC="$muslcc" "${cfg_host[@]}"
  make CC="$muslcc"
  make CC="$muslcc" DESTDIR="$LFS" install
  ln -sfv ../lib/libc.so "$LFS/usr/bin/ldd"
  printf '/usr/lib\n/usr/local/lib\n' > "$LFS/etc/ld-musl-aarch64.path"
  mkdir -p "$LFS/tmp"
  echo 'int main(){return 0;}' | "$TOOLS/lfs-cc" -x c - -o "$LFS/tmp/sanity" -Wl,-t > "$LFS/tmp/sanity.log" 2>&1
  if [ "$NATIVE" = "1" ]; then
    # Native compilers may take crt/libc from the musl toolchain; the loader decides.
    grep -q 'musl' "$LFS/tmp/sanity.log"
  else
    grep -q "^$LFS/.*crt1\.o" "$LFS/tmp/sanity.log"
    grep -q "^$LFS/.*libc\.so" "$LFS/tmp/sanity.log"
  fi
  readelf -l "$LFS/tmp/sanity" | grep -q 'ld-musl-aarch64.so.1'
  rm -f "$LFS/tmp/sanity" "$LFS/tmp/sanity.log"
  cleanup_build musl
}

s_busybox() {
  use_sysroot
  unpack busybox
  make defconfig
  # Dynamic, linked against the musl in $LFS. No docs.
  sed -i 's/^CONFIG_STATIC=y/# CONFIG_STATIC is not set/' .config
  sed -i 's/^CONFIG_TC=y/# CONFIG_TC is not set/' .config || true
  make CC="$TOOLS/lfs-cc" SKIP_STRIP=y
  make CC="$TOOLS/lfs-cc" CONFIG_PREFIX="$LFS" install
  # busybox install may point /bin/sh at busybox; keep that.
  [ -e "$LFS/bin/sh" ] || ln -sv busybox "$LFS/bin/sh"
  cleanup_build busybox
}

s_dropbear() {
  use_sysroot
  unpack dropbear
  ./configure "${cfg_host[@]}" --prefix=/usr --disable-zlib --disable-lastlog --disable-utmp \
    --disable-utmpx --disable-wtmp --disable-wtmpx --disable-loginfunc \
    --disable-pututline --disable-pututxline
  make PROGRAMS="dropbear dropbearkey dbclient scp"
  make PROGRAMS="dropbear dropbearkey dbclient scp" DESTDIR="$LFS" install
  cleanup_build dropbear
}

s_bash() {
  use_sysroot
  unpack bash
  ./configure "${cfg_host[@]}" --prefix=/usr --without-bash-malloc --disable-nls
  make
  make DESTDIR="$LFS" install
  ln -sfv bash "$LFS/usr/bin/sh"
  cleanup_build bash
}

# libtool archives record target paths (/usr/lib/libXau.la). When cross
# building, point those references into the sysroot.
fix_la() {
  [ "$NATIVE" = "1" ] || return 0
  local f
  for f in "$LFS"/usr/lib/*.la; do
    [ -f "$f" ] || continue
    sed -i "s#\([ '=/]\)/usr/lib/\([^ ']*\.la\)#\1$LFS/usr/lib/\2#g; s#^libdir='/usr/lib'#libdir='$LFS/usr/lib'#" "$f"
  done
}

dest_std() {
  local pkg="$1"; shift
  use_sysroot
  unpack "$pkg"
  local mz=()
  # libX11 runs a test program for this; musl's malloc(0) returns non-NULL.
  if grep -q -- '--enable-malloc0returnsnull' configure; then
    mz=(--disable-malloc0returnsnull)
  fi
  ./configure "${cfg_host[@]}" --prefix=/usr --disable-nls "${mz[@]}" "$@"
  make
  make DESTDIR="$LFS" install
  fix_la
  cleanup_build "$pkg"
}

s_zlib() {
  # zlib's configure is not autoconf: no --host, it reads CHOST instead.
  use_sysroot
  unpack zlib
  local chost=""
  [ "$NATIVE" = "1" ] && chost="aarch64-linux-musl"
  CHOST="$chost" ./configure --prefix=/usr --shared
  make
  make DESTDIR="$LFS" install
  rm -f "$LFS/usr/lib/libz.a"
  cleanup_build zlib
}

s_openssl() {
  use_sysroot
  unpack openssl
  ./Configure linux-aarch64 --prefix=/usr --openssldir=/etc/ssl --libdir=lib no-tests no-docs shared zlib
  make
  make DESTDIR="$LFS" install_sw install_ssldirs
  cleanup_build openssl
}

s_ca() {
  mkdir -p "$LFS/etc/ssl/certs"
  cp -v "$SRC/cacert.pem" "$LFS/etc/ssl/certs/ca-certificates.crt"
  ln -sfv certs/ca-certificates.crt "$LFS/etc/ssl/cert.pem"
}

s_curl() {
  dest_std curl --disable-static --with-openssl --without-libpsl \
    --with-ca-bundle=/etc/ssl/certs/ca-certificates.crt
}

s_wget() { dest_std wget --sysconfdir=/etc --with-ssl=openssl; }

s_git() {
  use_sysroot
  unpack git
  # musl's regex lacks REG_STARTEND; use git's bundled regex. Pass the same
  # vars to install so it doesn't rebuild with the host cc.
  local gitvars=(prefix=/usr NO_GETTEXT=1 NO_TCLTK=1 NO_PERL=1 NO_PYTHON=1 NO_EXPAT=1
    NO_REGEX=NeedsStartEnd NO_INSTALL_HARDLINKS=1 CC="$TOOLS/lfs-cc" AR=ar
    CURL_LDFLAGS="-lcurl" uname_S=Linux uname_M=aarch64)
  make "${gitvars[@]}" all
  make "${gitvars[@]}" DESTDIR="$LFS" install
  cleanup_build git
}

s_ncurses() {
  use_sysroot
  unpack ncurses
  ./configure "${cfg_host[@]}" --prefix=/usr --with-shared --without-debug --without-ada \
    --disable-stripping --enable-widec --without-normal
  make
  make DESTDIR="$LFS" install
  ln -sfv libncursesw.so "$LFS/usr/lib/libncurses.so"
  cleanup_build ncurses
}

s_nano() { dest_std nano --enable-utf8; }

s_libnl() { dest_std libnl --disable-static; }

s_iw() {
  use_sysroot
  unpack iw
  make CC="$TOOLS/lfs-cc" PREFIX=/usr
  make CC="$TOOLS/lfs-cc" PREFIX=/usr DESTDIR="$LFS" install
  cleanup_build iw
}

s_wpa() {
  use_sysroot
  unpack wpa_supplicant
  cd wpa_supplicant
  cat > .config <<'EOF'
CONFIG_BACKEND=file
CONFIG_CTRL_IFACE=y
CONFIG_DRIVER_NL80211=y
CONFIG_LIBNL32=y
CONFIG_TLS=openssl
CONFIG_IEEE80211N=y
CONFIG_IEEE80211AC=y
EOF
  # CFLAGS via the environment: on the make command line it would override the
  # Makefile's own "CFLAGS += -I../src ..." and lose its include paths.
  CFLAGS="-O2 -pipe -I$LFS/usr/include/libnl3" make CC="$TOOLS/lfs-cc"
  install -v -m755 wpa_supplicant wpa_cli wpa_passphrase "$LFS/usr/sbin/"
  cd "$SRC"
  cleanup_build wpa_supplicant
}

s_fastfetch() {
  use_sysroot
  unpack fastfetch
  # Proper cross toolchain file: target is aarch64 Linux, compiler is the musl
  # sysroot wrapper, and find_* only looks inside $LFS.
  cat > ff-toolchain.cmake <<EOF
set(CMAKE_SYSTEM_NAME Linux)
set(CMAKE_SYSTEM_PROCESSOR aarch64)
set(CMAKE_C_COMPILER $TOOLS/lfs-cc)
set(CMAKE_SYSROOT $LFS)
set(CMAKE_FIND_ROOT_PATH $LFS)
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
EOF
  # fastfetch 2.66.1, not the SLFS 2.73.1: 2.67 and later require a C23 compiler,
  # and the musl.cc toolchain is GCC 11.
  # SLFS options, plus every optional dependency turned off explicitly so a
  # library on the build host can never leak into the target.
  cmake -S . -B build -DCMAKE_TOOLCHAIN_FILE="$PWD/ff-toolchain.cmake" \
    -DCMAKE_INSTALL_PREFIX=/usr \
    -DCMAKE_BUILD_TYPE=Release \
    -DBUILD_FLASHFETCH=OFF \
    -DENABLE_SYSTEM_YYJSON=OFF \
    -DPACKAGES_REMOVE_DISABLED=ON \
    -DPACKAGES_DISABLE_CHOCO=ON \
    -DPACKAGES_DISABLE_MACPORTS=ON \
    -DPACKAGES_DISABLE_SCOOP=ON \
    -DPACKAGES_DISABLE_WINGET=ON \
    -DENABLE_VULKAN=OFF -DENABLE_WAYLAND=OFF -DENABLE_XCB_RANDR=OFF \
    -DENABLE_XRANDR=OFF -DENABLE_DRM=OFF -DENABLE_VADRM=OFF -DENABLE_VAX11=OFF \
    -DENABLE_VDPAU=OFF -DENABLE_GIO=OFF -DENABLE_DCONF=OFF -DENABLE_DBUS=OFF \
    -DENABLE_SQLITE3=OFF -DENABLE_RPM=OFF -DENABLE_EGL=OFF -DENABLE_GLX=OFF \
    -DENABLE_OPENCL=OFF -DENABLE_ELF=OFF -DENABLE_LUA=OFF -DENABLE_LIBZFS=OFF \
    -DENABLE_IMAGEMAGICK7=OFF -DENABLE_IMAGEMAGICK6=OFF -DENABLE_CHAFA=OFF \
    -DENABLE_PULSE=OFF -DENABLE_DDCUTIL=OFF -DENABLE_EET=OFF
  cmake --build build
  DESTDIR="$LFS" cmake --install build
  cd "$SRC"
  cleanup_build fastfetch
}

# Meson cross file for the target. Build-time programs (meson, ninja, python)
# stay the host ones; only the compiler and find paths point at the sysroot.
write_meson_cross() {
  mkdir -p "$TOOLS"
  cat > "$TOOLS/aarch64-musl-meson.ini" <<EOF
[binaries]
c = '$TOOLS/lfs-cc'
ar = '$(command -v aarch64-linux-musl-ar || echo ar)'
strip = '$(command -v aarch64-linux-musl-strip || echo strip)'
pkg-config = '$(command -v pkg-config)'

[host_machine]
system = 'linux'
cpu_family = 'aarch64'
cpu = 'aarch64'
endian = 'little'

[properties]
pkg_config_libdir = '$LFS/usr/lib/pkgconfig:$LFS/usr/share/pkgconfig'
EOF
}

dest_meson() {
  local pkg="$1"; shift
  use_sysroot
  unpack "$pkg"
  write_meson_cross
  meson setup build --cross-file "$TOOLS/aarch64-musl-meson.ini" \
    --prefix=/usr --libdir=/usr/lib --buildtype=release "$@"
  ninja -C build
  DESTDIR="$LFS" ninja -C build install
  cd "$SRC"
  cleanup_build "$pkg"
}

# Tiny xsetroot replacement: paints the root window Tokyo Night background.
# (xsetroot itself would pull in xbitmaps and libXcursor.)
x11_setbg() {
  cat > "$BUILDROOT/setbg.c" <<'EOF'
#include <X11/Xlib.h>
#include <stdlib.h>
int main(void) {
	Display *d = XOpenDisplay(NULL);
	if (!d) return 1;
	int s = DefaultScreen(d);
	XColor c;
	if (!XParseColor(d, DefaultColormap(d, s), "#1a1b26", &c) || !XAllocColor(d, DefaultColormap(d, s), &c))
		return 1;
	XSetWindowBackground(d, RootWindow(d, s), c.pixel);
	XClearWindow(d, RootWindow(d, s));
	XCloseDisplay(d);
	return 0;
}
EOF
  "$TOOLS/lfs-cc" -O2 -o "$LFS/usr/bin/setbg" "$BUILDROOT/setbg.c" -I"$LFS/usr/include" -L"$LFS/usr/lib" -lX11
  rm -f "$BUILDROOT/setbg.c"
}

# Prints the X screen size as "WIDTH HEIGHT" (used by .xinitrc).
x11_screensize() {
  cat > "$BUILDROOT/screensize.c" <<'EOF'
#include <X11/Xlib.h>
#include <stdio.h>
int main(void) {
	Display *d = XOpenDisplay(NULL);
	if (!d) return 1;
	int s = DefaultScreen(d);
	printf("%d %d\n", DisplayWidth(d, s), DisplayHeight(d, s));
	XCloseDisplay(d);
	return 0;
}
EOF
  "$TOOLS/lfs-cc" -O2 -o "$LFS/usr/bin/screensize" "$BUILDROOT/screensize.c" -I"$LFS/usr/include" -L"$LFS/usr/lib" -lX11
  rm -f "$BUILDROOT/screensize.c"
}

# Show/hide the docked svkbd by mapping or unmapping its window.
x11_svkbdtoggle() {
  cat > "$BUILDROOT/svkbd-toggle.c" <<'EOF'
#include <X11/Xlib.h>
#include <X11/Xutil.h>
#include <string.h>

static Window find_svkbd(Display *d, Window w) {
	Window root, parent, *kids = NULL, found = 0;
	unsigned int n = 0, i;
	XClassHint hint;
	if (XGetClassHint(d, w, &hint)) {
		int match = (hint.res_name && !strcmp(hint.res_name, "svkbd")) ||
		            (hint.res_class && !strcmp(hint.res_class, "svkbd"));
		if (hint.res_name) XFree(hint.res_name);
		if (hint.res_class) XFree(hint.res_class);
		if (match) return w;
	}
	if (!XQueryTree(d, w, &root, &parent, &kids, &n)) return 0;
	for (i = 0; i < n && !found; i++)
		found = find_svkbd(d, kids[i]);
	if (kids) XFree(kids);
	return found;
}

int main(void) {
	Display *d = XOpenDisplay(NULL);
	if (!d) return 1;
	Window w = find_svkbd(d, DefaultRootWindow(d));
	if (!w) {
		XCloseDisplay(d);
		return 1;
	}
	XWindowAttributes a;
	XGetWindowAttributes(d, w, &a);
	if (a.map_state == IsViewable) {
		XUnmapWindow(d, w);
	} else {
		XMapRaised(d, w);
	}
	XSync(d, False);
	XCloseDisplay(d);
	return 0;
}
EOF
  "$TOOLS/lfs-cc" -O2 -o "$LFS/usr/bin/svkbd-toggle" "$BUILDROOT/svkbd-toggle.c" -I"$LFS/usr/include" -L"$LFS/usr/lib" -lX11
  rm -f "$BUILDROOT/svkbd-toggle.c"
}

x11_conf() {
  # X server, input and startx configuration (Tokyo Night).
  # startx calls /usr/bin/mcookie (from util-linux, not installed here).
  # BusyBox hexdump cannot do startx's fallback format, so ship a tiny mcookie.
  cat > "$LFS/usr/bin/mcookie" <<'EOF'
#!/bin/sh
# 128-bit random hex cookie for Xauthority
od -An -N16 -tx1 /dev/urandom | tr -d ' \n'
echo
EOF
  chmod 0755 "$LFS/usr/bin/mcookie"
  mkdir -p "$LFS/etc/X11/xorg.conf.d" "$LFS/usr/share/dwm" "$LFS/root"

  cat > "$LFS/etc/X11/xorg.conf.d/10-virtio.conf" <<'EOF'
# QEMU virt: virtio-gpu via the built-in modesetting driver (DRM/KMS).
Section "ServerFlags"
    # No udev in this system: do not hotplug, use the explicit devices below.
    Option "AutoAddDevices" "false"
    Option "AutoEnableDevices" "true"
EndSection

Section "Device"
    Identifier "virtio-gpu"
    Driver "modesetting"
    Option "AccelMethod" "none"
EndSection

Section "InputDevice"
    Identifier "keyboard"
    Driver "evdev"
    Option "Device" "/dev/input/event0"
    Option "XkbRules" "evdev"
    Option "XkbModel" "pc105"
    Option "XkbLayout" "us"
EndSection

Section "InputDevice"
    Identifier "tablet"
    Driver "evdev"
    Option "Device" "/dev/input/event1"
EndSection

Section "InputDevice"
    Identifier "keyboard2"
    Driver "evdev"
    Option "Device" "/dev/input/event2"
    Option "XkbRules" "evdev"
    Option "XkbModel" "pc105"
    Option "XkbLayout" "us"
EndSection

Section "ServerLayout"
    Identifier "layout"
    InputDevice "keyboard" "CoreKeyboard"
    InputDevice "tablet" "CorePointer"
    InputDevice "keyboard2" "CoreKeyboard"
EndSection
EOF

  cat > "$LFS/root/.xinitrc" <<'EOF'
#!/bin/sh
# Started by startx. dwm reads ~/.dwm/autostart if present.
[ -f "$HOME/.Xresources" ] && xrdb -merge "$HOME/.Xresources" 2>/dev/null
setbg 2>/dev/null

# Portrait screens (phones): shrink st's font so a terminal gets at least
# ~60 columns. Ctrl+Shift+PageUp/PageDown still zoom.
rm -f /tmp/st-portrait-px
if command -v screensize >/dev/null 2>&1; then
  set -- $(screensize)
  sw="$1"; sh="$2"
  if [ -n "$sw" ] && [ -n "$sh" ] && [ "$sh" -gt "$sw" ]; then
    # Half-width tile on a 1080-wide portrait screen: ~13 px gives ~70 columns.
    px=$(( sw / 80 ))
    [ "$px" -gt 16 ] && px=16
    [ "$px" -lt 9 ] && px=9
    # /usr/bin/st is a wrapper that reads this on portrait screens.
    printf '%s\n' "$px" > /tmp/st-portrait-px
  fi
fi

# On-screen keyboard, docked at the bottom. Alt+Shift+k or the [kb] bar button toggles it.
svkbd -d &

exec dwm
EOF
  chmod 755 "$LFS/root/.xinitrc"

  # st colours: Tokyo Night
  cat > "$LFS/root/.Xresources" <<'EOF'
st.font: JetBrains Mono:pixelsize=16
st.background: #1a1b26
st.foreground: #c0caf5
st.cursorColor: #c0caf5
st.color0: #15161e
st.color1: #f7768e
st.color2: #9ece6a
st.color3: #e0af68
st.color4: #7aa2f7
st.color5: #bb9af7
st.color6: #7dcfff
st.color7: #a9b1d6
st.color8: #414868
st.color9: #f7768e
st.color10: #9ece6a
st.color11: #e0af68
st.color12: #7aa2f7
st.color13: #bb9af7
st.color14: #7dcfff
st.color15: #c0caf5
EOF

  cat > "$LFS/usr/share/dwm/README" <<'EOF'
dwm keys (Mod = Alt):
  Mod+Shift+Return  open st
  Mod+p             dmenu (type a program name, Enter)
  Mod+Shift+c       close the focused window
  Mod+j / Mod+k     focus next / previous window
  Mod+Return        swap focused window with master
  Mod+t / Mod+f / Mod+m   tile / floating / monocle layout
  Mod+Shift+q       quit dwm (ends the X session)
EOF
}

s_x11() {
  local pkg
  for pkg in util-macros xorgproto xtrans libXau libXdmcp xcb-proto libxcb libX11 libXext libXrender libXfixes; do
    dest_std "$pkg" --disable-static
  done
  dest_std freetype --disable-static
  dest_std expat --disable-static --without-docbook
  dest_std fontconfig --disable-static --disable-docs
  dest_std libXft --disable-static

  # Server dependencies
  dest_std libfontenc --disable-static
  dest_std libXfont2 --disable-static
  dest_std libxshmfence --disable-static
  dest_meson pixman -Dtests=disabled -Ddemos=disabled
  dest_meson libdrm -Dintel=disabled -Dradeon=disabled -Damdgpu=disabled \
    -Dnouveau=disabled -Dvmwgfx=disabled -Dtests=false -Dcairo-tests=disabled \
    -Dman-pages=disabled -Dvalgrind=disabled -Dudev=false
  dest_meson libpciaccess
  dest_meson libxkbfile
  dest_meson libxcvt
  dest_meson xkeyboard-config -Dnls=false
  dest_std xkbcomp --disable-static

  # X server: modesetting driver, no glamor, no udev, no DRI
  use_sysroot
  unpack xorg-server
  ./configure "${cfg_host[@]}" --prefix=/usr --disable-glamor --disable-glx \
    --disable-dri --enable-dri2 --disable-dri3 \
    --disable-config-udev --disable-config-udev-kms --disable-systemd-logind \
    --disable-suid-wrapper --disable-libunwind --disable-unit-tests \
    --disable-xephyr --disable-xnest --disable-xvfb \
    --enable-xorg --with-sha1=libcrypto \
    --with-xkb-path=/usr/share/X11/xkb --with-xkb-output=/var/lib/xkb --with-log-dir=/var/log \
    --with-xkb-bin-directory=/usr/bin
  make
  make DESTDIR="$LFS" install
  cleanup_build xorg-server

  dest_meson libevdev -Ddocumentation=disabled -Dtests=disabled
  dest_std mtdev --disable-static

  # xf86-input-evdev treats a missing libudev as fatal, but udev is only used to
  # spot virtual devices. Without udev, build it without libudev.
  use_sysroot
  unpack xf86-input-evdev
  sed -i 's/as_fn_error \$? "Package requirements (libudev) were not met:/: "Package requirements (libudev) were not met:/' configure
  ./configure "${cfg_host[@]}" --prefix=/usr --disable-nls
  make
  make DESTDIR="$LFS" install
  cleanup_build xf86-input-evdev
  # xauth needs libXmu (libXmuu), which needs libXt, libSM and libICE.
  dest_std libICE --disable-static
  dest_std libSM --disable-static
  dest_std libXt --disable-static
  dest_std libXmu --disable-static
  dest_std libXinerama --disable-static
  dest_std xauth
  use_sysroot
  unpack xinit
  ./configure "${cfg_host[@]}" --prefix=/usr --with-xinitdir=/etc/X11/xinit
  make
  make DESTDIR="$LFS" install
  cleanup_build xinit

  # JetBrains Mono
  mkdir -p "$LFS/usr/share/fonts/TTF"
  unzip -o -q "$SRC/JetBrainsMono-2.304.zip" 'fonts/ttf/*' -d "$BUILDROOT/jbm"
  cp "$BUILDROOT"/jbm/fonts/ttf/*.ttf "$LFS/usr/share/fonts/TTF/"
  rm -rf "$BUILDROOT/jbm"
  fc-cache -f "$LFS/usr/share/fonts" 2>/dev/null || "$LFS/usr/bin/fc-cache" -f || true

  for pkg in dwm st dmenu; do
    use_sysroot
    unpack "$pkg"
    case "$pkg" in
      dwm) x11_dwm_config ;;
      st)  x11_st_config ;;
      dmenu) x11_dmenu_config ;;
    esac
    make CC="$TOOLS/lfs-cc" FREETYPEINC="$LFS/usr/include/freetype2" PREFIX=/usr X11INC="$LFS/usr/include" X11LIB="$LFS/usr/lib"
    make PREFIX=/usr DESTDIR="$LFS" install
    cleanup_build "$pkg"
  done
  # svkbd (suckless on-screen keyboard) with libXi and libXtst
  dest_std libXi --disable-static
  dest_std libXtst --disable-static
  use_sysroot
  unpack svkbd
  cat > layout.touch.h <<'LAYOUTEOF'
/* Touch layout: Esc, Tab, Ctrl, Alt and all four arrows. */
#define KEYS 66

static Key keys_en[KEYS] = {
	{ "Esc", 0, XK_Escape, 1 },
	{ "1", "!", XK_1, 1 },
	{ "2", "@", XK_2, 1 },
	{ "3", "#", XK_3, 1 },
	{ "4", "$", XK_4, 1 },
	{ "5", "%", XK_5, 1 },
	{ "6", "^", XK_6, 1 },
	{ "7", "&", XK_7, 1 },
	{ "8", "*", XK_8, 1 },
	{ "9", "(", XK_9, 1 },
	{ "0", ")", XK_0, 1 },
	{ "-", "_", XK_minus, 1 },
	{ "=", "+", XK_equal, 1 },
	{ "Bksp", 0, XK_BackSpace, 1.5 },

	{ 0 }, /* New row */

	{ "Tab", 0, XK_Tab, 1.5 },
	{ 0, 0, XK_q, 1 },
	{ 0, 0, XK_w, 1 },
	{ 0, 0, XK_e, 1 },
	{ 0, 0, XK_r, 1 },
	{ 0, 0, XK_t, 1 },
	{ 0, 0, XK_y, 1 },
	{ 0, 0, XK_u, 1 },
	{ 0, 0, XK_i, 1 },
	{ 0, 0, XK_o, 1 },
	{ 0, 0, XK_p, 1 },
	{ "/", "?", XK_slash, 1 },
	{ "\\", "|", XK_backslash, 1 },

	{ 0 }, /* New row */

	{ "Ctrl", 0, XK_Control_L, 1.5 },
	{ 0, 0, XK_a, 1 },
	{ 0, 0, XK_s, 1 },
	{ 0, 0, XK_d, 1 },
	{ 0, 0, XK_f, 1 },
	{ 0, 0, XK_g, 1 },
	{ 0, 0, XK_h, 1 },
	{ 0, 0, XK_j, 1 },
	{ 0, 0, XK_k, 1 },
	{ 0, 0, XK_l, 1 },
	{ ";", ":", XK_semicolon, 1 },
	{ "'", "\"", XK_apostrophe, 1 },
	{ "Enter", 0, XK_Return, 1.5 },

	{ 0 }, /* New row */

	{ "Shift", 0, XK_Shift_L, 1.5 },
	{ 0, 0, XK_z, 1 },
	{ 0, 0, XK_x, 1 },
	{ 0, 0, XK_c, 1 },
	{ 0, 0, XK_v, 1 },
	{ 0, 0, XK_b, 1 },
	{ 0, 0, XK_n, 1 },
	{ 0, 0, XK_m, 1 },
	{ ",", "<", XK_comma, 1 },
	{ ".", ">", XK_period, 1 },
	{ "[", "{", XK_bracketleft, 1 },
	{ "]", "}", XK_bracketright, 1 },
	{ "Shift", 0, XK_Shift_R, 1.5 },

	{ 0 }, /* New row */

	{ "Alt", 0, XK_Alt_L, 1.5 },
	{ "Super", 0, XK_Super_L, 1.5 },
	{ "", 0, XK_space, 5 },
	{ "Left", 0, XK_Left, 1 },
	{ "Down", 0, XK_Down, 1 },
	{ "Up", 0, XK_Up, 1 },
	{ "Right", 0, XK_Right, 1 },
	{ "Lay", 0, XK_Cancel, 1.5 },
};

#define OVERLAYS 1
static Key overlay[OVERLAYS] = {
	{ 0, 0, XK_Cancel },
};

#define LAYERS 1
static char* layer_names[LAYERS] = {
	"en",
};

static Key* available_layers[LAYERS] = {
	keys_en,
};

Buttonmod buttonmods[] = {
	{ XK_Shift_L, Button2 },
	{ XK_Alt_L, Button3 },
};
LAYOUTEOF
  sed -i 's/^LAYOUT = .*/LAYOUT = touch/' config.mk
  # No WM border: override-redirect, so dwm leaves it docked at the bottom instead of tiling it.
  sed -i 's/^static const Bool wmborder = True;/static const Bool wmborder = False;/' config.def.h
  sed -i 's/"DejaVu Sans:bold:size=22"/"JetBrains Mono:size=20"/' config.def.h
  # Tokyo Night
  sed -i 's/"#bbbbbb", "#132a33"/"#c0caf5", "#1a1b26"/g; s/"#008ac0", "#132a33"/"#7aa2f7", "#1a1b26"/; s/"#ffffff", "#14313d"/"#c0caf5", "#16161e"/; s/"#008ac0", "#14313d"/"#7aa2f7", "#16161e"/; s/"#ffffff", "#259937"/"#1a1b26", "#7aa2f7"/g; s/"#00c001", "#259937"/"#1a1b26", "#7aa2f7"/; s/"#58a7c6", "#005577"/"#1a1b26", "#bb9af7"/; s/"#008ac0", "#005577"/"#1a1b26", "#bb9af7"/; s/"#ffffff", "#2b3313"/"#c0caf5", "#24283b"/; s/"#008ac0", "#2b3313"/"#bb9af7", "#24283b"/' config.def.h
  cp config.def.h config.h
  make CC="$TOOLS/lfs-cc" PREFIX=/usr X11INC="$LFS/usr/include" X11LIB="$LFS/usr/lib"
  make PREFIX=/usr DESTDIR="$LFS" install
  ln -sf svkbd-touch "$LFS/usr/bin/svkbd"
  [ -x "$LFS/usr/bin/svkbd-touch" ]
  cleanup_build svkbd

  # st wrapper: on portrait screens use the smaller font chosen by .xinitrc,
  # unless the user passed -f. Zoom keys are unchanged.
  mv "$LFS/usr/bin/st" "$LFS/usr/bin/st.bin"
  cat > "$LFS/usr/bin/st" <<'EOF'
#!/bin/sh
for a in "$@"; do
  [ "$a" = "-f" ] && exec /usr/bin/st.bin "$@"
done
if [ -r /tmp/st-portrait-px ]; then
  px=$(cat /tmp/st-portrait-px)
  case "$px" in
    ''|*[!0-9]*) ;;
    *) exec /usr/bin/st.bin -f "JetBrains Mono:pixelsize=$px:antialias=true:autohint=true" "$@" ;;
  esac
fi
exec /usr/bin/st.bin "$@"
EOF
  chmod 755 "$LFS/usr/bin/st"

  # xdotool: send keys/clicks to X from an SSH session (needs libXtst, libXi, libXinerama).
  use_sysroot
  unpack xdotool
  # xdotool uses libxkbcommon only for xkb_keysym_to_utf32; provide a small replacement
  # (Latin-1 and Unicode keysyms) instead of building libxkbcommon.
  cat > xkb_utf32_stub.c <<'EOF'
#include <stdint.h>
uint32_t xkb_keysym_to_utf32(uint32_t keysym) {
	if (keysym >= 0x01000100 && keysym <= 0x0110ffff)
		return keysym - 0x01000000;
	if (keysym <= 0xff)
		return keysym;
	return 0;
}
EOF
  "$TOOLS/lfs-cc" -c -O2 xkb_utf32_stub.c -o xkb_utf32_stub.o
  mkdir -p xkb-stub/xkbcommon
  printf '#include <stdint.h>\nuint32_t xkb_keysym_to_utf32(uint32_t keysym);\n' > xkb-stub/xkbcommon/xkbcommon.h
  make CC="$TOOLS/lfs-cc" PREFIX=/usr \
    XDOTOOL_LIBS="-lX11 -lXtst -lXi -lXinerama xkb_utf32_stub.o" \
    LIBXDO_LIBS="-lX11 -lXtst -lXi -lXinerama xkb_utf32_stub.o" \
    INC="-I$LFS/usr/include -I$PWD/xkb-stub"
  make CC="$TOOLS/lfs-cc" PREFIX=/usr DESTDIR="$LFS" LDCONFIG=true installlib installprog
  [ -x "$LFS/usr/bin/xdotool" ]
  cleanup_build xdotool

  x11_setbg
  x11_screensize
  x11_svkbdtoggle
  x11_conf
}

x11_dwm_config() {
  cp config.def.h config.h
  # Touch friendly: bigger fonts (about 16 px).
  sed -i 's/static const char \*fonts\[\].*/static const char *fonts[] = { "JetBrains Mono:pixelsize=18" };/' config.h
  sed -i 's/^static const char dmenufont\[\] *= .*/static const char dmenufont[]       = "JetBrains Mono:pixelsize=18";/' config.h
  # dmenu as a tall touch-friendly list.
  sed -i 's/"dmenu_run", "-m", dmenumon, "-fn", dmenufont/"dmenu_run", "-l", "10", "-m", dmenumon, "-fn", dmenufont/' config.h
  grep -q '"-l", "10"' config.h
  # colours: bg #1a1b26, fg #c0caf5, selected blue #7aa2f7 / purple #bb9af7
  sed -i 's/"#222222"/"#1a1b26"/; s/"#444444"/"#414868"/; s/"#bbbbbb"/"#c0caf5"/; s/"#eeeeee"/"#1a1b26"/; s/"#005577"/"#7aa2f7"/' config.h
  sed -i 's/\[SchemeSel\]  = { col_gray4, col_cyan,  col_cyan  }/[SchemeSel]  = { "#1a1b26", "#7aa2f7", "#bb9af7" }/' config.h
  # Alt+Shift+b opens Dillo (does nothing harmful if Dillo is not installed).
  sed -i '/XK_Return, spawn,          {.v = termcmd } },/a\	{ MODKEY|ShiftMask,             XK_b,      spawn,          {.v = dillocmd } },' config.h
  sed -i '/^static const char \*termcmd\[\]/a static const char *dillocmd[] = { "dillo", NULL };' config.h
  grep -q 'dillocmd' config.h
  # Alt+Shift+k shows or hides the on-screen keyboard.
  sed -i '/{.v = dillocmd } },/a	{ MODKEY|ShiftMask,             XK_k,      spawn,          {.v = svkbdcmd } },' config.h
  sed -i '/^static const char \*dillocmd\[\]/a static const char *svkbdcmd[] = { "svkbd-toggle", NULL };' config.h
  # Tap the status area or the keyboard button at the right of the bar to toggle svkbd;
  # tap the window title to open dmenu. Tag clicks stay as they are.
  sed -i '/{ ClkWinTitle,          0,              Button2,        zoom,/a	{ ClkWinTitle,          0,              Button1,        spawn,          {.v = dmenucmd } },' config.h
  sed -i '/{ ClkStatusText,        0,              Button2,        spawn,/a	{ ClkStatusText,        0,              Button1,        spawn,          {.v = svkbdcmd } },' config.h
  grep -q 'svkbdcmd' config.h
  grep -q '#bb9af7' config.h

  # Taller bar for fingers.
  sed -i 's/bh = drw->fonts->h + 2;/bh = drw->fonts->h + 14;/' dwm.c
  grep -q 'bh = drw->fonts->h + 14;' dwm.c
  # Keyboard button at the right end of the bar (drawn as "[kb]").
  python3 - <<'PY'
from pathlib import Path
p = Path("dwm.c")
t = p.read_text()
old = """		tw = TEXTW(stext) - lrpad + 2; /* 2px right padding */
		drw_text(drw, m->ww - tw, 0, tw, bh, 0, stext, 0);"""
new = """		tw = TEXTW(stext) - lrpad + 2; /* 2px right padding */
		drw_text(drw, m->ww - tw - TEXTW("[kb]"), 0, tw, bh, 0, stext, 0);
		drw_setscheme(drw, scheme[SchemeSel]);
		drw_text(drw, m->ww - TEXTW("[kb]"), 0, TEXTW("[kb]"), bh, lrpad / 2, "[kb]", 0);"""
assert old in t
t = t.replace(old, new, 1)
old = """		else if (ev->x > selmon->ww - (int)TEXTW(stext))
			click = ClkStatusText;"""
new = """		else if (ev->x > selmon->ww - (int)TEXTW(stext) - (int)TEXTW("[kb]"))
			click = ClkStatusText;"""
assert old in t
t = t.replace(old, new, 1)
p.write_text(t)
PY
}

x11_st_config() {
  cp config.def.h config.h
  sed -i 's/^static char \*font = .*/static char *font = "JetBrains Mono:pixelsize=16:antialias=true:autohint=true";/' config.h
  sed -i 's/"#cccccc",/"#c0caf5",/; s/"#555555",/"#1a1b26",/' config.h
  sed -i 's/"gray90", \/\* default foreground colour \*\//"#c0caf5", \/* default foreground colour *\//' config.h
  sed -i 's/"black", \/\* default background colour \*\//"#1a1b26", \/* default background colour *\//' config.h
}

x11_dmenu_config() {
  cp config.def.h config.h
  sed -i 's/"monospace:size=10"/"JetBrains Mono:pixelsize=18"/' config.h
  sed -i 's/\[SchemeNorm\] = { "#bbbbbb", "#222222" }/[SchemeNorm] = { "#c0caf5", "#1a1b26" }/' config.h
  sed -i 's/\[SchemeSel\] = { "#eeeeee", "#005577" }/[SchemeSel] = { "#1a1b26", "#7aa2f7" }/' config.h
  grep -q 'JetBrains Mono' config.h
}

s_config() {
  local rootpw
  rootpw="$(openssl passwd -6 musl)"

  local rootdev="/dev/vda1"
  [ "$NATIVE" = "1" ] && rootdev="/dev/vda"
  printf '%s / ext4 defaults 1 1\n' "$rootdev" > "$LFS/etc/fstab"
  printf '127.0.0.1 localhost %s\n::1 localhost\n' "$TARGET_HOSTNAME" > "$LFS/etc/hosts"
  printf '%s\n' "$TARGET_HOSTNAME" > "$LFS/etc/hostname"
  printf 'nameserver 1.1.1.1\n' > "$LFS/etc/resolv.conf"

  cat > "$LFS/etc/passwd" <<'EOF'
root:x:0:0:root:/root:/bin/sh
nobody:x:65534:65534:nobody:/dev/null:/bin/false
EOF
  cat > "$LFS/etc/group" <<'EOF'
root:x:0:
tty:x:5:
nogroup:x:65534:
EOF
  printf 'root:%s:19000:0:99999:7:::\n' "$rootpw" > "$LFS/etc/shadow"
  chmod 0600 "$LFS/etc/shadow"

  if [ -f "$SCRIPT_DIR/authorized_keys" ]; then
    mkdir -p "$LFS/root/.ssh"
    chmod 0700 "$LFS/root/.ssh"
    cp "$SCRIPT_DIR/authorized_keys" "$LFS/root/.ssh/authorized_keys"
    chmod 0600 "$LFS/root/.ssh/authorized_keys"
  fi

  cat > "$LFS/etc/os-release" <<'EOF'
NAME="musl LFS"
ID=musl-lfs
PRETTY_NAME="minimal musl LFS (aarch64 QEMU)"
HOME_URL="https://github.com/legendarymsr/cmf-phone1-arch"
EOF

  if [ "$TOKYO_NIGHT" = "1" ]; then
    cat > "$LFS/etc/profile" <<'EOF'
export LANG=C.UTF-8
export PATH=/usr/bin:/usr/sbin:/bin:/sbin
# SSH into a running X session: use the display started by startx (root's ~/.Xauthority).
[ -z "$DISPLAY" ] && [ -e /tmp/.X11-unix/X0 ] && export DISPLAY=:0 XAUTHORITY=/root/.Xauthority
export PS1='\[\e[38;2;187;154;247m\]\u@\h\[\e[0m\]:\[\e[38;2;122;162;247m\]\w\[\e[0m\]\$ '
EOF
  else
    cat > "$LFS/etc/profile" <<'EOF'
export LANG=C.UTF-8
export PATH=/usr/bin:/usr/sbin:/bin:/sbin
# SSH into a running X session: use the display started by startx (root's ~/.Xauthority).
[ -z "$DISPLAY" ] && [ -e /tmp/.X11-unix/X0 ] && export DISPLAY=:0 XAUTHORITY=/root/.Xauthority
EOF
  fi
  if want fastfetch; then
    cat >> "$LFS/etc/profile" <<'EOF'
# fastfetch on interactive logins (serial console and SSH).
# Guard: login shells read both /etc/profile and ~/.profile (which sources it).
if [ -z "${MUSL_FASTFETCH_SHOWN:-}" ]; then
  case $- in
    *i*)
      if command -v fastfetch >/dev/null 2>&1; then
        MUSL_FASTFETCH_SHOWN=1
        # Narrow terminals (portrait phones): put the logo above the info so it does not wrap.
        ff_cols="$(tput cols 2>/dev/null || echo 80)"
        if [ "$ff_cols" -lt 90 ] 2>/dev/null; then
          fastfetch --logo-position top
        else
          fastfetch
        fi
      fi
      ;;
  esac
fi
EOF
    mkdir -p "$LFS/etc/xdg/fastfetch"
    # Logo lives in the repo file next to this script (installed by install.sh).
    if [ ! -f "$SCRIPT_DIR/lfs-musl-logo.txt" ]; then
      echo "Missing $SCRIPT_DIR/lfs-musl-logo.txt (re-run install.sh)" >&2
      exit 1
    fi
    cp "$SCRIPT_DIR/lfs-musl-logo.txt" "$LFS/etc/xdg/fastfetch/logo.txt"
    # Command modules used by the fastfetch config (built-in initsystem/wm are unhelpful here).
    cat > "$LFS/usr/bin/ff-init" <<'EOF'
#!/bin/sh
echo BusyBox init $(busybox | head -1 | grep -o "v[0-9][0-9.]*")
EOF
    cat > "$LFS/usr/bin/ff-wm" <<'EOF'
#!/bin/sh
w=""
pidof dwm >/dev/null && w=$(dwm -v 2>&1)
if [ -n "$SSH_CONNECTION" ]; then s=SSH
else
  case "$TERM" in st*|xterm*) s=X11 ;; *) s=TTY ;; esac
fi
if [ "$s" = X11 ]; then echo "${w:-X11} (X11)"
elif [ -n "$w" ]; then echo "$s ($w running)"
else echo "$s"; fi
EOF
    cat > "$LFS/usr/bin/ff-libc" <<'EOF'
#!/bin/sh
echo musl $(/lib/ld-musl-*.so.1 2>&1 | grep Version | grep -o "[0-9][0-9.]*")
EOF
    chmod 755 "$LFS/usr/bin/ff-init" "$LFS/usr/bin/ff-wm" "$LFS/usr/bin/ff-libc"
    cat > "$LFS/etc/xdg/fastfetch/config.jsonc" <<'EOF'
{
  // Tokyo Night: keys blue #7aa2f7, title purple #bb9af7
  "$schema": "https://github.com/fastfetch-cli/fastfetch/raw/dev/doc/json_schema.json",
  "logo": {
    "source": "/etc/xdg/fastfetch/logo.txt",
    "color": {
      "1": "#7aa2f7",
      "2": "#bb9af7"
    }
  },
  "display": {
    "color": {
      "keys": "#7aa2f7",
      "title": "#bb9af7",
      "output": "#c0caf5",
      "separator": "#565f89"
    }
  },
  // A config file replaces the default module list, so list the modules here.
  "modules": [
    "title",
    "separator",
    "os",
    "host",
    "kernel",
    {"type":"command","key":"Init System","text":"ff-init"},
    {"type":"command","key":"Libc","text":"ff-libc"},
    "uptime",
    "shell",
    "display",
    {"type":"command","key":"Session","text":"ff-wm"},
    "terminal",
    "terminalfont",
    "cpu",
    "memory",
    "disk",
    "localip"
  ]
}
EOF
  fi
  printf '. /etc/profile\n' > "$LFS/root/.profile"

  mkdir -p "$LFS/etc/udhcpc" "$LFS/etc/dropbear" "$LFS/etc/init.d"
  cat > "$LFS/etc/udhcpc/default.script" <<'EOF'
#!/bin/sh
case "$1" in
  deconfig)
    ip addr flush dev "$interface" 2>/dev/null || true
    ;;
  bound|renew)
    ip addr flush dev "$interface" 2>/dev/null || true
    ip addr add "$ip/${mask:-24}" dev "$interface"
    if [ -n "${router:-}" ]; then
      ip route add default via "${router%% *}" dev "$interface" 2>/dev/null || true
    fi
    : > /etc/resolv.conf
    for d in ${dns:-}; do
      echo "nameserver $d" >> /etc/resolv.conf
    done
    ;;
esac
EOF
  chmod 755 "$LFS/etc/udhcpc/default.script"

  cat > "$LFS/etc/init.d/rcS" <<'EOF'
#!/bin/sh
export PATH=/usr/bin:/usr/sbin:/bin:/sbin
mount -t proc proc /proc
mount -t sysfs sysfs /sys
mount -t devtmpfs devtmpfs /dev
mkdir -p /dev/pts /dev/shm /run
mount -t devpts devpts /dev/pts
mount -t tmpfs tmpfs /run
mount -o remount,rw /
hostname -F /etc/hostname 2>/dev/null || hostname musl-blfs
ip link set lo up 2>/dev/null || true
for n in eth0 enp0s1 ens1; do
  if [ -d "/sys/class/net/$n" ]; then
    # The link must be up first, otherwise udhcpc fails with "Network is down"
    # and never backgrounds, which blocks init and the login prompt.
    ip link set "$n" up 2>/dev/null || true
    udhcpc -b -i "$n" -s /etc/udhcpc/default.script >/dev/null 2>&1 || true
    break
  fi
done
mkdir -p /etc/dropbear
dropbear -R -p 22
EOF
  chmod 755 "$LFS/etc/init.d/rcS"

  cat > "$LFS/etc/inittab" <<'EOF'
::sysinit:/etc/init.d/rcS
ttyAMA0::respawn:/sbin/getty -L ttyAMA0 115200 vt100
::ctrlaltdel:/sbin/reboot
::shutdown:/bin/umount -a -r
EOF

  # busybox init is /sbin/init
  [ -e "$LFS/sbin/init" ] || ln -sv ../bin/busybox "$LFS/sbin/init"
}

s_kernel() {
  local kcross=()
  if [ "$NATIVE" = "1" ] && [ "$(uname -m)" != "aarch64" ] && [ "$(uname -m)" != "arm64" ]; then
    kcross=(CROSS_COMPILE="${KERNEL_CROSS_COMPILE:-aarch64-linux-musl-}")
    export PATH="$TOOLCHAIN_DIR/aarch64-linux-musl-cross/bin:$PATH"
  fi
  unpack linux
  make ARCH=arm64 "${kcross[@]}" tinyconfig
  ./scripts/config --disable LOCALVERSION_AUTO --set-str LOCALVERSION "$KERNEL_LOCALVERSION"
  local opt
  for opt in \
    MMU BLOCK BINFMT_ELF BINFMT_SCRIPT \
    MULTIUSER PRINTK FUTEX EPOLL SIGNALFD TIMERFD EVENTFD \
    PROC_FS SYSFS TMPFS SHMEM \
    DEVTMPFS DEVTMPFS_MOUNT \
    TTY UNIX98_PTYS \
    PCI PCI_HOST_GENERIC \
    VIRTIO_MENU VIRTIO VIRTIO_PCI VIRTIO_MMIO VIRTIO_BLK VIRTIO_NET \
    NET INET PACKET UNIX NETDEVICES \
    EXT4_FS \
    SERIAL_AMBA_PL011 SERIAL_AMBA_PL011_CONSOLE \
    ARM_PSCI_FW \
    RTC_CLASS RTC_DRV_PL031 \
    OF \
    BLK_DEV_INITRD \
    COMPAT_32BIT_TIME
  do
    ./scripts/config --enable "$opt"
  done
  if [ "$WITH_X11" = "1" ]; then
    # virtio-gpu (DRM/KMS) for the modesetting driver, evdev + virtio input
    # for keyboard/tablet, VT for the X server, Unix sockets for X clients.
    for opt in DRM DRM_VIRTIO_GPU DRM_FBDEV_EMULATION FB FB_CORE VT VT_CONSOLE       INPUT INPUT_EVDEV VIRTIO_INPUT INPUT_KEYBOARD INPUT_MOUSE HID HID_GENERIC USB_HID       UNIX TMPFS_POSIX_ACL; do
      ./scripts/config --enable "$opt"
    done
  fi
  ./scripts/config --disable MODULES --disable DEBUG_INFO --disable DEBUG_KERNEL
  make ARCH=arm64 "${kcross[@]}" olddefconfig
  # Record what actually stuck, so a missing symbol is visible in the log.
  for o in CONFIG_VIRTIO_BLK CONFIG_VIRTIO_NET CONFIG_VIRTIO_PCI CONFIG_EXT4_FS CONFIG_SERIAL_AMBA_PL011 CONFIG_DEVTMPFS CONFIG_ARM_PSCI_FW CONFIG_RTC_DRV_PL031; do
    grep -q "^$o=y" .config || { echo "kernel config missing $o"; exit 1; }
  done
  if [ "$WITH_X11" = "1" ]; then
    for o in CONFIG_DRM CONFIG_DRM_VIRTIO_GPU CONFIG_INPUT_EVDEV CONFIG_VIRTIO_INPUT CONFIG_VT CONFIG_UNIX; do
      grep -q "^$o=y" .config || { echo "kernel config missing $o"; exit 1; }
    done
  fi
  make ARCH=arm64 "${kcross[@]}" Image
  mkdir -p "$LFS/boot"
  cp -v arch/arm64/boot/Image "$LFS/boot/Image"
  cp -v .config "$LFS/boot/config-${KERNEL_VER}"
  cleanup_build linux
}

s_strip() {
  [ "$STRIP_FINAL" = "1" ] || return 0
  local st="strip"
  if [ "$NATIVE" = "1" ] && [ "$(uname -m)" != "aarch64" ] && [ "$(uname -m)" != "arm64" ]; then
    st="$TOOLCHAIN_DIR/aarch64-linux-musl-cross/bin/aarch64-linux-musl-strip"
  fi
  find "$LFS/usr/lib" -type f -name '*.so*' -exec "$st" --strip-unneeded {} + 2>/dev/null || true
  find "$LFS/usr/bin" "$LFS/usr/sbin" "$LFS/bin" "$LFS/sbin" -type f -exec "$st" --strip-all {} + 2>/dev/null || true
  rm -rf "${BUILDROOT:?}"
}

s_check() {
  readelf -l "$LFS/bin/busybox" | grep -q 'ld-musl-aarch64.so.1'
  # ld-musl is an absolute symlink to /usr/lib/libc.so; test the link itself.
  [ -L "$LFS/usr/lib/ld-musl-aarch64.so.1" ] || [ -e "$LFS/usr/lib/ld-musl-aarch64.so.1" ]
  [ -f "$LFS/boot/Image" ]
  [ -x "$LFS/usr/sbin/dropbear" ] || [ -x "$LFS/sbin/dropbear" ] || [ -x "$LFS/usr/bin/dropbear" ]
  echo "musl loader, busybox, dropbear and /boot/Image are present"
}


s_dillo() {
  # Dillo 3.3.0 needs FLTK 1.3 (1.4 support is experimental and discouraged by
  # upstream), plus libpng and libjpeg for images. OpenSSL gives it HTTPS.
  use_sysroot
  export CXX="$TOOLS/lfs-cxx"

  dest_std libpng --disable-static
  use_sysroot
  unpack libjpeg-turbo
  cat > jt-toolchain.cmake <<EOF
set(CMAKE_SYSTEM_NAME Linux)
set(CMAKE_SYSTEM_PROCESSOR aarch64)
set(CMAKE_C_COMPILER $TOOLS/lfs-cc)
set(CMAKE_SYSROOT $LFS)
set(CMAKE_FIND_ROOT_PATH $LFS)
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
EOF
  cmake -S . -B build -DCMAKE_TOOLCHAIN_FILE="$PWD/jt-toolchain.cmake" \
    -DCMAKE_INSTALL_PREFIX=/usr -DCMAKE_INSTALL_LIBDIR=/usr/lib \
    -DCMAKE_BUILD_TYPE=Release -DWITH_JPEG8=ON -DENABLE_SHARED=ON -DENABLE_STATIC=OFF
  cmake --build build
  DESTDIR="$LFS" cmake --install build
  cd "$SRC"
  cleanup_build libjpeg-turbo

  # FLTK: X11 + Xft, no OpenGL, no Wayland, no docs/tests/examples.
  unpack fltk
  ./configure "${cfg_host[@]}" --prefix=/usr --enable-shared --disable-gl \
    --enable-xft --disable-localjpeg --disable-localpng --disable-localzlib
  # Only the library: fluid and the tests would run target binaries on the host when cross building.
  make -C src
  make -C src DESTDIR="$LFS" install
  make -C FL DESTDIR="$LFS" install
  install -m755 fltk-config "$LFS/usr/bin/fltk-config"
  cleanup_build fltk

  # fltk-config and libpng-config are target scripts; run the target copies and
  # keep their answers inside the sysroot.
  mkdir -p "$TOOLS/dillo-bin"
  ln -sf "$LFS/usr/bin/fltk-config" "$TOOLS/dillo-bin/fltk-config"
  ln -sf "$LFS/usr/bin/libpng16-config" "$TOOLS/dillo-bin/libpng16-config"
  use_sysroot
  unpack dillo
  PATH="$TOOLS/dillo-bin:$PATH" \
  PNG_CONFIG="$LFS/usr/bin/libpng16-config" \
  ./configure "${cfg_host[@]}" --prefix=/usr --sysconfdir=/etc \
    --enable-tls --enable-openssl --disable-mbedtls \
    --with-ca-certs-file=/etc/ssl/certs/ca-certificates.crt \
    --disable-webp --disable-svg --disable-gif
  make
  make DESTDIR="$LFS" install
  cleanup_build dillo

  # C++ programs need libstdc++ (and libgcc_s) at runtime. Copy them from the
  # musl toolchain and strip them (the unstripped libstdc++ is ~17 MB).
  local cxxlib
  cxxlib="$(dirname "$("$TOOLS/lfs-cxx" -print-file-name=libstdc++.so.6)")"
  for f in libstdc++.so.6.0.29 libgcc_s.so.1; do
    [ -f "$cxxlib/$f" ] || { echo "Missing $cxxlib/$f" >&2; exit 1; }
    cp "$cxxlib/$f" "$LFS/usr/lib/$f"
    chmod 755 "$LFS/usr/lib/$f"
    "$(command -v aarch64-linux-musl-strip || echo strip)" --strip-unneeded "$LFS/usr/lib/$f" || true
  done
  ln -sf libstdc++.so.6.0.29 "$LFS/usr/lib/libstdc++.so.6"
  ln -sf libstdc++.so.6.0.29 "$LFS/usr/lib/libstdc++.so"

  # Tokyo Night
  mkdir -p "$LFS/etc/dillo" "$LFS/root/.dillo"
  local rc="$LFS/etc/dillo/dillorc"
  [ -f "$rc" ] || cp "$LFS/usr/share/dillo/dillorc" "$rc" 2>/dev/null || cp "$LFS/etc/dillo/dillorc" "$rc"
  cat >> "$rc" <<'EOF'

# Tokyo Night (added by musl-blfs)
bg_color=0x1a1b26
allow_white_bg=NO
white_bg_replacement=0x1a1b26
contrast_visited_color=YES
ui_fg_color=#c0caf5
ui_main_bg_color=#1a1b26
ui_text_bg_color=#16161e
ui_selection_color=#7aa2f7
ui_button_highlight_color=#414868
ui_tab_active_bg_color=#7aa2f7
ui_tab_active_fg_color=#1a1b26
ui_tab_bg_color=#24283b
font_serif="JetBrains Mono"
font_sans_serif="JetBrains Mono"
font_monospace="JetBrains Mono"
EOF
  # Page text and link colours: Dillo reads a user stylesheet.
  cat > "$LFS/root/.dillo/style.css" <<'EOF'
/* Tokyo Night */
html, body { background-color: #1a1b26 !important; color: #c0caf5 !important; }
:link, a:link { color: #7aa2f7 !important; }
:visited, a:visited { color: #bb9af7 !important; }
EOF
  unset CXX
}


# ---------------------------------------------------------------- driver
if [ "$LIST_ONLY" != "1" ]; then
  prep_disk
fi

run_step 01-layout   s_layout
run_step 02-sources  s_sources
run_step 03-toolwrap s_toolwrap
run_step 04-headers  s_headers
run_step 05-musl     s_musl
run_step 06-busybox  s_busybox
run_step 07-dropbear s_dropbear

if [ "$WITH_BASH" = "1" ]; then
  run_step 10-bash s_bash
fi

if want curl || want wget || want git || want fastfetch || want dillo || [ "$WITH_X11" = "1" ]; then
  run_step 20-zlib s_zlib
fi
if want curl || want wget || want git || want wpa_supplicant || want dillo || [ "$WITH_X11" = "1" ]; then
  run_step 21-openssl s_openssl
fi
if want curl || want git || want ca-certificates || want dillo; then
  run_step 22-ca-certificates s_ca
fi
if want curl || want git; then
  run_step 23-curl s_curl
fi
if want wget; then
  run_step 24-wget s_wget
fi
if want git; then
  run_step 25-git s_git
fi
if want nano; then
  run_step 26-ncurses s_ncurses
  run_step 27-nano s_nano
fi
if want iw || want wpa_supplicant; then
  run_step 28-libnl s_libnl
fi
if want iw; then
  run_step 29-iw s_iw
fi
if want wpa_supplicant; then
  run_step 30-wpa_supplicant s_wpa
fi
if [ "$WITH_X11" = "1" ]; then
  run_step 40-x11 s_x11
fi

if want dillo; then
  if [ "$WITH_X11" != "1" ]; then
    echo "Warning: 'dillo' in BLFS_PACKAGES needs WITH_X11=1; skipping Dillo." >&2
  else
    run_step 41-dillo s_dillo
  fi
fi

if want fastfetch; then
  run_step 31-fastfetch s_fastfetch
fi

run_step 90-config s_config
run_step 95-kernel s_kernel
run_step 98-strip  s_strip
run_step 99-check  s_check

if [ "$LIST_ONLY" != "1" ]; then
  ok "Minimal musl LFS build complete."
fi
