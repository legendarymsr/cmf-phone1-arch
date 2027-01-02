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
  if want fastfetch && ! grep -q fastfetch "$LFS/etc/profile" 2>/dev/null; then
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
  [ "$WITH_BASH" = "1" ] && [ -z "$(tb bash)" ] && _missing=1
  if [ "$_missing" = 1 ]; then
    sed -i '/^02-sources$/d' "$STATE"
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
      curl|wget|git|nano|iw|wpa_supplicant|ca-certificates|fastfetch) ;;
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
https://www.freedesktop.org/software/fontconfig/release/fontconfig-2.15.0.tar.xz
https://xorg.freedesktop.org/releases/individual/lib/libXft-2.3.8.tar.xz
https://dl.suckless.org/dwm/dwm-6.5.tar.gz
https://dl.suckless.org/st/st-0.9.2.tar.gz
https://dl.suckless.org/tools/dmenu-5.3.tar.gz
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

dest_std() {
  local pkg="$1"; shift
  use_sysroot
  unpack "$pkg"
  ./configure "${cfg_host[@]}" --prefix=/usr --disable-nls "$@"
  make
  make DESTDIR="$LFS" install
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

s_x11() {
  local pkg
  for pkg in util-macros xorgproto xtrans libXau libXdmcp xcb-proto libxcb libX11 libXext libXrender libXfixes; do
    dest_std "$pkg" --disable-static
  done
  dest_std freetype --disable-static
  dest_std fontconfig --disable-static --disable-docs
  dest_std libXft --disable-static
  for pkg in dwm st dmenu; do
    use_sysroot
    unpack "$pkg"
    make CC="$TOOLS/lfs-cc" PREFIX=/usr X11INC="$LFS/usr/include" X11LIB="$LFS/usr/lib"
    make PREFIX=/usr DESTDIR="$LFS" install
    cleanup_build "$pkg"
  done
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
export PS1='\[\e[38;2;187;154;247m\]\u@\h\[\e[0m\]:\[\e[38;2;122;162;247m\]\w\[\e[0m\]\$ '
EOF
  else
    cat > "$LFS/etc/profile" <<'EOF'
export LANG=C.UTF-8
export PATH=/usr/bin:/usr/sbin:/bin:/sbin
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
        fastfetch
      fi
      ;;
  esac
fi
EOF
    mkdir -p "$LFS/etc/xdg/fastfetch"
    cat > "$LFS/etc/xdg/fastfetch/config.jsonc" <<'EOF'
{
  // Tokyo Night: keys blue #7aa2f7, title purple #bb9af7
  "$schema": "https://github.com/fastfetch-cli/fastfetch/raw/dev/doc/json_schema.json",
  "logo": {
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
    "uptime",
    "shell",
    "terminal",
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
  ./scripts/config --disable MODULES --disable DEBUG_INFO --disable DEBUG_KERNEL
  make ARCH=arm64 "${kcross[@]}" olddefconfig
  # Record what actually stuck, so a missing symbol is visible in the log.
  for o in CONFIG_VIRTIO_BLK CONFIG_VIRTIO_NET CONFIG_VIRTIO_PCI CONFIG_EXT4_FS CONFIG_SERIAL_AMBA_PL011 CONFIG_DEVTMPFS CONFIG_ARM_PSCI_FW CONFIG_RTC_DRV_PL031; do
    grep -q "^$o=y" .config || { echo "kernel config missing $o"; exit 1; }
  done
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

if want curl || want wget || want git || want fastfetch || [ "$WITH_X11" = "1" ]; then
  run_step 20-zlib s_zlib
fi
if want curl || want wget || want git || want wpa_supplicant; then
  run_step 21-openssl s_openssl
fi
if want curl || want git || want ca-certificates; then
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
