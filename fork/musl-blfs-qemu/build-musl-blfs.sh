#!/usr/bin/env bash
# build-musl-blfs.sh: Checkpointed, resumable musl LFS (MLFS-style cross + chroot)
# + BLFS + aarch64 virt kernel builder. Runs inside the Alpine aarch64 build VM.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
CONF_FILE="${BLFS_CONF:-$SCRIPT_DIR/blfs.conf}"
if [ -f "$CONF_FILE" ]; then
  # shellcheck disable=SC1090
  . "$CONF_FILE"
fi

# Defaults (may be overridden by blfs.conf or environment)
TARGET_DISK="${TARGET_DISK:-/dev/vdb}"
LFS="${LFS:-/mnt/lfs}"
LFS_TGT="${LFS_TGT:-aarch64-lfs-linux-musl}"
TARGET_HOSTNAME="${TARGET_HOSTNAME:-musl-blfs}"
TARGET_TZ="${TARGET_TZ:-Europe/Stockholm}"
TOKYO_NIGHT="${TOKYO_NIGHT:-1}"
KERNEL_VER="${KERNEL_VER:-7.3.11}"
KERNEL_LOCALVERSION="${KERNEL_LOCALVERSION:--musl-blfs}"
WITH_X11="${WITH_X11:-0}"
STRIP_FINAL="${STRIP_FINAL:-1}"
BLFS_PACKAGES="${BLFS_PACKAGES:-ca-certificates curl wget openssh git opendoas dhcpcd libnl iw wpa_supplicant nano}"

# Default JOBS to half of nproc (minimum 1) unless explicitly set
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
CHROOT_PHASE=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --until)   UNTIL_STEP="${2:?--until requires a step name}"; shift 2 ;;
    --chroot)  CHROOT_PHASE=1; shift ;;
    --list)    LIST_ONLY=1; shift ;;
    *)         echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

export LFS LFS_TGT JOBS
export LC_ALL=POSIX
export MAKEFLAGS="-j${JOBS}"
export FORCE_UNSAFE_CONFIGURE=1
umask 022

if [ "$CHROOT_PHASE" -eq 1 ]; then
  SRC="/sources"
  export PATH="/usr/bin:/usr/sbin"
else
  SRC="$LFS/sources"
  export PATH="$LFS/tools/bin:/usr/bin:/usr/sbin:/bin:/sbin"
fi

STATE="$SRC/.state"
LOGDIR="$SRC/.logs"
BUILDROOT="$SRC/.build"

c_blue="\033[38;2;122;162;247m"
c_green="\033[38;2;158;206;106m"
c_yellow="\033[38;2;224;175;104m"
c_red="\033[38;2;247;118;142m"
c_reset="\033[0m"

log()  { printf "%b[musl-blfs]%b %s\n" "$c_blue" "$c_reset" "$*"; }
ok()   { printf "%b[   OK   ]%b %s\n" "$c_green" "$c_reset" "$*"; }
skip() { printf "%b[  SKIP  ]%b %s\n" "$c_yellow" "$c_reset" "$*"; }
fail() { printf "%b[  FAIL  ]%b %s\n" "$c_red" "$c_reset" "$*" >&2; }

is_done() { [ -f "$STATE" ] && grep -qx "$1" "$STATE"; }
mark_done() { echo "$1" >> "$STATE"; }

tb() {
  local pat="$1"
  find "$SRC" -maxdepth 1 -type f -name "${pat}-[0-9]*.tar.*" | sort | head -n1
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
  if [ "${LIST_ONLY:-0}" = "1" ]; then
    printf "%s\n" "$name"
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
    if ( set -euo pipefail; "$fn" ) >"$logfile" 2>&1; then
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

# ============================================================================
# Source URL catalog (verified 200 OK)
# ============================================================================
CORE_URLS="
https://musl.libc.org/releases/musl-1.2.6.tar.gz
https://cdn.kernel.org/pub/linux/kernel/v7.x/linux-${KERNEL_VER}.tar.xz
https://sourceware.org/pub/binutils/releases/binutils-2.45.tar.xz
https://ftpmirror.gnu.org/gcc/gcc-15.2.0/gcc-15.2.0.tar.xz
https://ftpmirror.gnu.org/gmp/gmp-6.3.0.tar.xz
https://ftpmirror.gnu.org/mpfr/mpfr-4.2.2.tar.xz
https://ftpmirror.gnu.org/mpc/mpc-1.3.1.tar.gz
https://ftpmirror.gnu.org/m4/m4-1.4.20.tar.xz
https://invisible-mirror.net/archives/ncurses/current/ncurses-6.5-20250809.tgz
https://ftpmirror.gnu.org/bash/bash-5.3.tar.gz
https://ftpmirror.gnu.org/coreutils/coreutils-9.7.tar.xz
https://ftpmirror.gnu.org/diffutils/diffutils-3.12.tar.xz
https://astron.com/pub/file/file-5.46.tar.gz
https://ftpmirror.gnu.org/findutils/findutils-4.10.0.tar.xz
https://ftpmirror.gnu.org/gawk/gawk-5.3.2.tar.xz
https://ftpmirror.gnu.org/grep/grep-3.12.tar.xz
https://ftpmirror.gnu.org/gzip/gzip-1.14.tar.xz
https://ftpmirror.gnu.org/make/make-4.4.1.tar.gz
https://ftpmirror.gnu.org/patch/patch-2.8.tar.xz
https://ftpmirror.gnu.org/sed/sed-4.9.tar.xz
https://ftpmirror.gnu.org/tar/tar-1.35.tar.xz
https://github.com/tukaani-project/xz/releases/download/v5.8.1/xz-5.8.1.tar.xz
https://zlib.net/fossils/zlib-1.3.1.tar.gz
https://www.sourceware.org/pub/bzip2/bzip2-1.0.8.tar.gz
https://github.com/facebook/zstd/releases/download/v1.5.7/zstd-1.5.7.tar.gz
https://ftpmirror.gnu.org/readline/readline-8.3.tar.gz
https://github.com/gavinhoward/bc/releases/download/7.0.3/bc-7.0.3.tar.xz
https://github.com/westes/flex/releases/download/v2.6.4/flex-2.6.4.tar.gz
https://ftpmirror.gnu.org/bison/bison-3.8.2.tar.xz
https://distfiles.ariadne.space/pkgconf/pkgconf-2.5.1.tar.xz
https://github.com/Mic92/iana-etc/releases/download/20250807/iana-etc-20250807.tar.gz
https://www.kernel.org/pub/linux/utils/util-linux/v2.41/util-linux-2.41.1.tar.xz
https://downloads.sourceforge.net/project/e2fsprogs/e2fsprogs/v1.47.3/e2fsprogs-1.47.3.tar.gz
https://sourceforge.net/projects/procps-ng/files/Production/procps-ng-4.0.5.tar.xz
https://github.com/shadow-maint/shadow/releases/download/4.18.0/shadow-4.18.0.tar.xz
https://github.com/slicer69/sysvinit/releases/download/3.14/sysvinit-3.14.tar.xz
https://www.greenwoodsoftware.com/less/less-679.tar.gz
https://www.kernel.org/pub/linux/utils/net/iproute2/iproute2-6.16.0.tar.xz
https://www.kernel.org/pub/linux/utils/kernel/kmod/kmod-34.2.tar.xz
https://www.cpan.org/src/5.0/perl-5.42.0.tar.xz
https://www.python.org/ftp/python/3.13.7/Python-3.13.7.tar.xz
https://github.com/libffi/libffi/releases/download/v3.5.2/libffi-3.5.2.tar.gz
https://github.com/libexpat/libexpat/releases/download/R_2_7_1/expat-2.7.1.tar.xz
https://ftpmirror.gnu.org/autoconf/autoconf-2.72.tar.xz
https://ftpmirror.gnu.org/automake/automake-1.18.1.tar.xz
https://ftpmirror.gnu.org/libtool/libtool-2.5.4.tar.xz
https://github.com/openssl/openssl/releases/download/openssl-3.5.2/openssl-3.5.2.tar.gz
"

blfs_url_for() {
  case "$1" in
    ca-certificates) echo "https://curl.se/ca/cacert.pem" ;;
    curl)            echo "https://curl.se/download/curl-8.17.0.tar.xz" ;;
    wget)            echo "https://ftpmirror.gnu.org/wget/wget-1.25.0.tar.gz" ;;
    openssh)         echo "https://cdn.openbsd.org/pub/OpenBSD/OpenSSH/portable/openssh-10.0p2.tar.gz" ;;
    git)             echo "https://www.kernel.org/pub/software/scm/git/git-2.51.0.tar.xz" ;;
    opendoas)        echo "https://github.com/Duncaen/OpenDoas/releases/download/v6.8.2/opendoas-6.8.2.tar.gz" ;;
    dhcpcd)          echo "https://github.com/NetworkConfiguration/dhcpcd/releases/download/v10.2.4/dhcpcd-10.2.4.tar.xz" ;;
    libnl)           echo "https://github.com/thom311/libnl/releases/download/libnl3_11_0/libnl-3.11.0.tar.gz" ;;
    iw)              echo "https://www.kernel.org/pub/software/network/iw/iw-6.9.tar.xz" ;;
    wpa_supplicant)  echo "https://w1.fi/releases/wpa_supplicant-2.11.tar.gz" ;;
    nano)            echo "https://www.nano-editor.org/dist/v8/nano-8.6.tar.xz" ;;
    htop)            echo "https://github.com/htop-dev/htop/releases/download/3.4.1/htop-3.4.1.tar.xz" ;;
    libevent)        echo "https://github.com/libevent/libevent/releases/download/release-2.1.12-stable/libevent-2.1.12-stable.tar.gz" ;;
    tmux)            echo "https://github.com/tmux/tmux/releases/download/3.5a/tmux-3.5a.tar.gz" ;;
    *)               return 1 ;;
  esac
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

# ============================================================================
# Phase 0: Target disk preparation (runs on Alpine host)
# ============================================================================
prep_disk() {
  local part="${TARGET_DISK}1"
  [ -b "$TARGET_DISK" ] || { fail "Target disk $TARGET_DISK not found"; exit 1; }
  if [ ! -b "$part" ]; then
    log "Partitioning $TARGET_DISK (GPT, single ext4 partition)..."
    parted -s "$TARGET_DISK" mklabel gpt mkpart primary ext4 1MiB 100%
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
  mkdir -p "$LFS/sources" "$LFS/sources/.logs" "$LFS/sources/.build"
}

# ============================================================================
# Phase 1: MLFS Cross-Toolchain (host -> $LFS/tools, target aarch64-lfs-linux-musl)
# ============================================================================
s_01_layout() {
  mkdir -pv "$LFS"/{etc,var,boot,dev,proc,sys,run,tmp,root,home,mnt,opt,srv,tools}
  mkdir -pv "$LFS"/usr/{bin,lib,sbin,include,share}
  mkdir -pv "$LFS"/var/{cache,lib,log,tmp}
  chmod 1777 "$LFS/tmp" "$LFS/var/tmp"
  chmod 0750 "$LFS/root"
  for d in bin lib sbin; do
    [ -L "$LFS/$d" ] || ln -sv "usr/$d" "$LFS/$d"
  done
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

s_02_sources() {
  local u pkg
  for u in $CORE_URLS; do
    fetch_one "$u"
  done
  for pkg in $BLFS_PACKAGES; do
    if u="$(blfs_url_for "$pkg")"; then
      fetch_one "$u"
    else
      echo "Warning: unknown BLFS package in blfs.conf: $pkg" >&2
    fi
  done
  if [ "$WITH_X11" = "1" ]; then
    for u in $X11_URLS; do
      fetch_one "$u"
    done
  fi
}

s_03_binutils_pass1() {
  unpack binutils
  mkdir -v build && cd build
  ../configure \
    --prefix="$LFS/tools" \
    --with-sysroot="$LFS" \
    --target="$LFS_TGT" \
    --disable-nls \
    --enable-gprofng=no \
    --disable-werror \
    --enable-new-dtags \
    --enable-default-hash-style=gnu
  make
  make install
  cleanup_build binutils
}

s_04_gcc_pass1() {
  unpack gcc
  mkdir -p mpfr gmp mpc
  tar -xf "$(tb mpfr)" -C mpfr --strip-components=1
  tar -xf "$(tb gmp)"  -C gmp  --strip-components=1
  tar -xf "$(tb mpc)"  -C mpc  --strip-components=1
  sed -e "/m64=/s/lib64/lib/" -i.orig gcc/config/aarch64/t-aarch64-linux 2>/dev/null || true
  mkdir -v build && cd build
  ../configure \
    --target="$LFS_TGT" \
    --prefix="$LFS/tools" \
    --with-sysroot="$LFS" \
    --with-newlib \
    --without-headers \
    --enable-default-pie \
    --enable-default-ssp \
    --disable-nls \
    --disable-shared \
    --disable-multilib \
    --disable-threads \
    --disable-libatomic \
    --disable-libgomp \
    --disable-libquadmath \
    --disable-libssp \
    --disable-libvtv \
    --disable-libstdcxx \
    --disable-libsanitizer \
    --enable-languages=c,c++
  make
  make install
  cd ..
  cat gcc/limitx.h gcc/glimits.h gcc/limity.h > \
    "$(dirname "$("$LFS_TGT-gcc" -print-libgcc-file-name)")/include/limits.h"
  cleanup_build gcc
}

s_05_linux_headers() {
  unpack linux
  make ARCH=arm64 mrproper
  make ARCH=arm64 headers
  find usr/include -type f ! -name "*.h" -delete
  cp -rv usr/include "$LFS/usr"
  cleanup_build linux
}

s_06_musl_cross() {
  unpack musl
  CC="$LFS_TGT-gcc" ./configure \
    --prefix=/usr \
    --syslibdir=/lib \
    --target="$LFS_TGT"
  make
  make DESTDIR="$LFS" install
  ln -sfv /usr/lib/libc.so "$LFS/usr/lib/ld-musl-aarch64.so.1"
  printf "/usr/lib\n/usr/local/lib\n" > "$LFS/etc/ld-musl-aarch64.path"
  cat > "$LFS/usr/bin/ldd" <<"EOF"
#!/bin/sh
exec /lib/ld-musl-aarch64.so.1 --list "$@"
EOF
  chmod +x "$LFS/usr/bin/ldd"
  cleanup_build musl
}

s_07_libstdcxx() {
  unpack gcc
  mkdir -v build && cd build
  ../libstdc++-v3/configure \
    --host="$LFS_TGT" \
    --build="$(../config.guess)" \
    --prefix=/usr \
    --disable-multilib \
    --disable-nls \
    --disable-libstdcxx-pch \
    --with-gxx-include-dir="/tools/$LFS_TGT/include/c++/15.2.0"
  make
  make DESTDIR="$LFS" install
  rm -fv "$LFS"/usr/lib/lib{stdc++{,exp,fs},supc++}.la
  cleanup_build gcc
}

# ============================================================================
# Phase 2: Cross-compiled Temporary Tools (into $LFS/usr for chroot)
# ============================================================================
temp_std() {
  local pkg="$1"; shift
  unpack "$pkg"
  ./configure --prefix=/usr --host="$LFS_TGT" --build="$(build-aux/config.guess 2>/dev/null || ./config.guess)" "$@"
  make
  make DESTDIR="$LFS" install
  cleanup_build "$pkg"
}

s_08_m4_temp()        { temp_std m4; }
s_09_ncurses_temp() {
  unpack ncurses
  mkdir -p build && (cd build && ../configure --prefix="$LFS/tools" AWK=gawk && make -C include && make -C progs tic && install -m755 progs/tic "$LFS/tools/bin/tic")
  ./configure --prefix=/usr --host="$LFS_TGT" --build="$(./config.guess)" \
    --mandir=/usr/share/man --with-manpage-format=normal --with-shared \
    --without-normal --with-cxx-shared --without-debug --without-ada \
    --disable-stripping AWK=gawk
  make
  make DESTDIR="$LFS" TIC_PATH="$LFS/tools/bin/tic" install
  ln -sfv libncursesw.so "$LFS/usr/lib/libncurses.so"
  sed -e "s/^#if.*XOPEN.*$/#if 1/" -i "$LFS/usr/include/curses.h"
  cleanup_build ncurses
}
s_10_bash_temp() {
  unpack bash
  ./configure --prefix=/usr --build="$(sh support/config.guess)" --host="$LFS_TGT" --without-bash-malloc
  make
  make DESTDIR="$LFS" install
  ln -sfv bash "$LFS/usr/bin/sh"
  cleanup_build bash
}
s_11_coreutils_temp() {
  unpack coreutils
  ./configure --prefix=/usr --host="$LFS_TGT" --build="$(build-aux/config.guess)" \
    --enable-install-program=hostname --enable-no-install-program=kill,uptime
  make
  make DESTDIR="$LFS" install
  mv -v "$LFS/usr/bin/chroot" "$LFS/usr/sbin/"
  cleanup_build coreutils
}
s_12_diffutils_temp() { temp_std diffutils; }
s_13_file_temp() {
  unpack file
  mkdir -p build && (cd build && ../configure --disable-bzlib --disable-libseccomp --disable-xzlib --disable-zlib && make)
  ./configure --prefix=/usr --host="$LFS_TGT" --build="$(./config.guess)"
  make FILE_COMPILE="$PWD/build/src/file"
  make DESTDIR="$LFS" install
  rm -fv "$LFS/usr/lib/libmagic.la"
  cleanup_build file
}
s_14_findutils_temp() { temp_std findutils --localstatedir=/var/lib/locate; }
s_15_gawk_temp()      { temp_std gawk; }
s_16_grep_temp()      { temp_std grep; }
s_17_gzip_temp()      { temp_std gzip; }
s_18_make_temp()      { temp_std make --without-guile; }
s_19_patch_temp()     { temp_std patch; }
s_20_sed_temp()       { temp_std sed; }
s_21_tar_temp()       { temp_std tar; }
s_22_xz_temp() {
  temp_std xz --disable-static --docdir=/usr/share/doc/xz
  rm -fv "$LFS/usr/lib/liblzma.la"
}
s_23_binutils_pass2() {
  unpack binutils
  sed "6031s/\$add_dir//" -i ltmain.sh 2>/dev/null || true
  mkdir -v build && cd build
  ../configure \
    --prefix=/usr \
    --build="$(../config.guess)" \
    --host="$LFS_TGT" \
    --disable-nls \
    --enable-shared \
    --enable-gprofng=no \
    --disable-werror \
    --enable-64-bit-bfd \
    --enable-new-dtags \
    --enable-default-hash-style=gnu
  make
  make DESTDIR="$LFS" install
  rm -fv "$LFS"/usr/lib/lib{bfd,ctf,ctf-nobfd,opcodes,sframe}.{a,la}
  cleanup_build binutils
}
s_24_gcc_pass2() {
  unpack gcc
  mkdir -p mpfr gmp mpc
  tar -xf "$(tb mpfr)" -C mpfr --strip-components=1
  tar -xf "$(tb gmp)"  -C gmp  --strip-components=1
  tar -xf "$(tb mpc)"  -C mpc  --strip-components=1
  sed "/thread_header =/s/@.*@/gthr-posix.h/" -i libgcc/Makefile.in libstdc++-v3/include/Makefile.in
  mkdir -v build && cd build
  ../configure \
    --build="$(../config.guess)" \
    --host="$LFS_TGT" \
    --target="$LFS_TGT" \
    LDFLAGS_FOR_TARGET="-L$PWD/$LFS_TGT/libgcc" \
    --prefix=/usr \
    --with-build-sysroot="$LFS" \
    --enable-default-pie \
    --enable-default-ssp \
    --disable-nls \
    --disable-multilib \
    --disable-libatomic \
    --disable-libgomp \
    --disable-libquadmath \
    --disable-libsanitizer \
    --disable-libssp \
    --disable-libvtv \
    --disable-symvers \
    --enable-languages=c,c++
  make
  make DESTDIR="$LFS" install
  ln -sfv gcc "$LFS/usr/bin/cc"
  cleanup_build gcc
}

# ============================================================================
# Phase 3: Chroot Final Native musl LFS System
# ============================================================================
chroot_std() {
  local pkg="$1"; shift
  unpack "$pkg"
  ./configure --prefix=/usr "$@"
  make
  make install
  cleanup_build "$pkg"
}

s_30_iana_etc() {
  unpack iana-etc
  cp -v services protocols /etc/
  cleanup_build iana-etc
}
s_31_musl_final() {
  unpack musl
  ./configure --prefix=/usr --syslibdir=/lib
  make
  make install
  ln -sfv /usr/lib/libc.so /usr/lib/ld-musl-aarch64.so.1
  cleanup_build musl
}
s_32_zlib() {
  unpack zlib
  ./configure --prefix=/usr
  make
  make install
  rm -fv /usr/lib/libz.a
  cleanup_build zlib
}
s_33_bzip2() {
  unpack bzip2
  make -f Makefile-libbz2_so
  make clean
  make
  make PREFIX=/usr install
  cp -av libbz2.so.* /usr/lib/
  ln -sfv libbz2.so.1.0.8 /usr/lib/libbz2.so
  cp -v bzip2-shared /usr/bin/bzip2
  for i in /usr/bin/{bzcat,bunzip2}; do ln -sfv bzip2 "$i"; done
  rm -fv /usr/lib/libbz2.a
  cleanup_build bzip2
}
s_34_xz()       { chroot_std xz --disable-static; rm -fv /usr/lib/liblzma.la; }
s_35_zstd() {
  unpack zstd
  make prefix=/usr
  make prefix=/usr install
  rm -fv /usr/lib/libzstd.a
  cleanup_build zstd
}
s_36_file()     { chroot_std file; }
s_37_readline() {
  unpack readline
  ./configure --prefix=/usr --disable-static --with-curses
  make SHLIB_LIBS="-lncursesw"
  make install
  cleanup_build readline
}
s_38_m4()       { chroot_std m4; }
s_39_bc() {
  unpack bc
  CC=gcc ./configure --prefix=/usr -G -O3 -r
  make
  make install
  cleanup_build bc
}
s_40_flex()     { chroot_std flex --disable-static; ln -sfv flex /usr/bin/lex; }
s_41_pkgconf()  { chroot_std pkgconf --disable-static; ln -sfv pkgconf /usr/bin/pkg-config; }
s_42_gmp()      { chroot_std gmp --enable-cxx --disable-static; }
s_43_mpfr()     { chroot_std mpfr --disable-static --enable-thread-safe; }
s_44_mpc()      { chroot_std mpc --disable-static; }
s_45_binutils_final() {
  unpack binutils
  mkdir -v build && cd build
  ../configure --prefix=/usr --sysconfdir=/etc --enable-ld=default \
    --enable-plugins --enable-shared --disable-werror --enable-64-bit-bfd \
    --enable-new-dtags --with-system-zlib --enable-default-hash-style=gnu --disable-nls
  make tooldir=/usr
  make tooldir=/usr install
  rm -fv /usr/lib/lib{bfd,ctf,ctf-nobfd,gprofng,opcodes,sframe}.a
  cleanup_build binutils
}
s_46_gcc_final() {
  unpack gcc
  mkdir -v build && cd build
  ../configure --prefix=/usr LD=ld --enable-languages=c,c++ \
    --enable-default-pie --enable-default-ssp --disable-multilib \
    --disable-bootstrap --disable-fixincludes --with-system-zlib \
    --disable-libsanitizer --disable-libvtv --disable-symvers --disable-nls
  make
  make install
  ln -sfv gcc /usr/bin/cc
  cleanup_build gcc
}
s_47_ncurses() {
  unpack ncurses
  ./configure --prefix=/usr --mandir=/usr/share/man --with-shared \
    --without-debug --without-normal --with-cxx-shared --enable-pc-files \
    --with-pkg-config-libdir=/usr/lib/pkgconfig
  make
  make install
  for lib in ncurses form panel menu; do
    ln -sfv "lib${lib}w.so" "/usr/lib/lib${lib}.so"
    ln -sfv "${lib}w.pc" "/usr/lib/pkgconfig/${lib}.pc"
  done
  ln -sfv libncursesw.so /usr/lib/libcurses.so
  cleanup_build ncurses
}
s_48_sed()      { chroot_std sed; }
s_49_bison()    { chroot_std bison; }
s_50_grep()     { chroot_std grep; }
s_51_bash() {
  chroot_std bash --without-bash-malloc --with-installed-readline
  ln -sfv bash /usr/bin/sh
}
s_52_libtool()  { chroot_std libtool; rm -fv /usr/lib/libltdl.a; }
s_53_expat()    { chroot_std expat --disable-static; }
s_54_perl() {
  unpack perl
  sh Configure -des -Dprefix=/usr -Dvendorprefix=/usr -Duseshrplib -Dprivlib=/usr/lib/perl5/5.42/core_perl
  make
  make install
  cleanup_build perl
}
s_55_autoconf() { chroot_std autoconf; }
s_56_automake() { chroot_std automake; }
s_57_openssl() {
  unpack openssl
  ./config --prefix=/usr --openssldir=/etc/ssl --libdir=lib shared zlib-dynamic
  make
  sed -i "/INSTALL_LIBS/s/libcrypto.a libssl.a//" Makefile
  make install_sw install_ssldirs
  cleanup_build openssl
}
s_58_kmod()     { chroot_std kmod --sysconfdir=/etc --with-openssl --with-xz --with-zstd --with-zlib; for t in depmod insmod modinfo modprobe rmmod; do ln -sfv kmod "/usr/sbin/$t"; done; ln -sfv kmod /usr/bin/lsmod; }
s_59_libffi()   { chroot_std libffi --disable-static --with-gcc-arch=native; }
s_60_python3() {
  unpack Python
  ./configure --prefix=/usr --enable-shared --with-system-expat --enable-optimizations --without-ensurepip
  make
  make install
  cleanup_build Python
}
s_61_coreutils() { chroot_std coreutils --enable-no-install-program=kill,uptime; mv -v /usr/bin/chroot /usr/sbin/; }
s_62_diffutils() { chroot_std diffutils; }
s_63_gawk()      { chroot_std gawk; }
s_64_findutils() { chroot_std findutils --localstatedir=/var/lib/locate; }
s_65_gzip()      { chroot_std gzip; }
s_66_iproute2() {
  unpack iproute2
  sed -i /ARPD/d Makefile
  rm -fv man/man8/arpd.8
  make NETNS_RUN_DIR=/run/netns
  make SBINDIR=/usr/sbin install
  cleanup_build iproute2
}
s_67_less()      { chroot_std less --sysconfdir=/etc; }
s_68_make()      { chroot_std make; }
s_69_patch()     { chroot_std patch; }
s_70_tar()       { chroot_std tar; }
s_71_util_linux() {
  chroot_std util-linux --bindir=/usr/bin --libdir=/usr/lib --runstatedir=/run --sbindir=/usr/sbin \
    --disable-chfn-chsh --disable-login --disable-nologin --disable-su --disable-setpriv \
    --disable-runuser --disable-pylibmount --disable-static --without-python \
    --without-systemd --without-systemdsystemunitdir ADJTIME_PATH=/var/lib/hwclock/adjtime
}
s_72_e2fsprogs() {
  unpack e2fsprogs
  mkdir -v build && cd build
  ../configure --prefix=/usr --sysconfdir=/etc --enable-elf-shlibs \
    --disable-libblkid --disable-libuuid --disable-uuidd --disable-fsck
  make
  make install
  rm -fv /usr/lib/{libcom_err,libe2p,libext2fs,libss}.a
  cleanup_build e2fsprogs
}
s_73_procps() {
  chroot_std procps-ng --disable-static --disable-kill --without-systemd
}
s_74_shadow() {
  chroot_std shadow --sysconfdir=/etc --disable-static --with-bcrypt --with-yescrypt \
    --without-libbsd --with-group-name-max-length=32
}
s_75_sysvinit() {
  unpack sysvinit
  make -C src
  make -C src install
  cleanup_build sysvinit
}

# ============================================================================
# Phase 4: BLFS Layer (controlled by BLFS_PACKAGES in blfs.conf)
# ============================================================================
b_ca_certificates() {
  mkdir -pv /etc/ssl/certs
  cp -v "$SRC/cacert.pem" /etc/ssl/certs/ca-certificates.crt
  ln -sfv certs/ca-certificates.crt /etc/ssl/cert.pem
}
b_curl() {
  chroot_std curl --disable-static --with-openssl --with-ca-bundle=/etc/ssl/certs/ca-certificates.crt --without-libpsl
}
b_wget() {
  chroot_std wget --sysconfdir=/etc --with-ssl=openssl
}
b_openssh() {
  install -v -g root -m700 -d /var/lib/sshd
  grep -q "^sshd:" /etc/group  || echo "sshd:x:50:" >> /etc/group
  grep -q "^sshd:" /etc/passwd || echo "sshd:x:50:50:sshd PrivSep:/var/lib/sshd:/bin/false" >> /etc/passwd
  chroot_std openssh --sysconfdir=/etc/ssh --with-privsep-path=/var/lib/sshd \
    --with-default-path=/usr/bin --with-superuser-path=/usr/sbin:/usr/bin --with-pid-dir=/run
}
b_git() {
  unpack git
  ./configure --prefix=/usr --with-gitconfig=/etc/gitconfig --with-openssl --with-curl
  make NO_GETTEXT=1 NO_TCLTK=1 NO_PERL=1
  make NO_GETTEXT=1 NO_TCLTK=1 NO_PERL=1 install
  cleanup_build git
}
b_opendoas() {
  unpack opendoas
  ./configure --prefix=/usr --with-timestamp --without-pam
  make
  make install
  printf "permit persist :wheel\n" > /etc/doas.conf
  chmod 0400 /etc/doas.conf
  cleanup_build opendoas
}
b_dhcpcd() {
  chroot_std dhcpcd --sysconfdir=/etc --libexecdir=/usr/lib/dhcpcd --dbdir=/var/lib/dhcpcd --runstatedir=/run --disable-privsep
}
b_libnl() {
  chroot_std libnl --sysconfdir=/etc --disable-static
}
b_iw() {
  unpack iw
  make PREFIX=/usr
  make PREFIX=/usr SBINDIR=/usr/sbin install
  cleanup_build iw
}
b_wpa_supplicant() {
  unpack wpa_supplicant
  cd wpa_supplicant
  cat > .config <<"EOF"
CONFIG_BACKEND=file
CONFIG_CTRL_IFACE=y
CONFIG_DRIVER_NL80211=y
CONFIG_LIBNL32=y
CONFIG_TLS=openssl
CONFIG_IEEE80211N=y
CONFIG_IEEE80211AC=y
CONFIG_SAE=y
CONFIG_OWE=y
EOF
  make BINDIR=/usr/sbin LIBDIR=/usr/lib CFLAGS="-O2 -I/usr/include/libnl3"
  install -v -m755 wpa_supplicant wpa_cli wpa_passphrase /usr/sbin/
  cleanup_build wpa_supplicant
}
b_nano()     { chroot_std nano --sysconfdir=/etc --enable-utf8; }
b_htop()     { chroot_std htop --enable-unicode; }
b_libevent() { chroot_std libevent --disable-static; }
b_tmux()     { chroot_std tmux; }

s_88_x11_suckless() {
  local pkg
  for pkg in util-macros xorgproto xtrans libXau libXdmcp xcb-proto libxcb libX11 libXext libXrender libXfixes freetype fontconfig libXft; do
    chroot_std "$pkg" --disable-static
  done
  for pkg in dwm st dmenu; do
    unpack "$pkg"
    make PREFIX=/usr X11INC=/usr/include/X11 X11LIB=/usr/lib/X11
    make PREFIX=/usr install
    cleanup_build "$pkg"
  done
}

# ============================================================================
# Phase 5: System Configuration, Init, and aarch64 Virt Kernel
# ============================================================================
s_90_system_config() {
  printf "/dev/vda1 / ext4 defaults 1 1\n" > /etc/fstab
  printf "127.0.0.1 localhost %s\n::1 localhost\n" "$TARGET_HOSTNAME" > /etc/hosts
  printf "%s\n" "$TARGET_HOSTNAME" > /etc/hostname
  printf "nameserver 1.1.1.1\nnameserver 8.8.8.8\n" > /etc/resolv.conf

  cat > /etc/passwd <<"EOF"
root:x:0:0:root:/root:/bin/bash
bin:x:1:1:bin:/dev/null:/usr/bin/false
sshd:x:50:50:sshd PrivSep:/var/lib/sshd:/usr/bin/false
nobody:x:65534:65534:Unprivileged User:/dev/null:/usr/bin/false
EOF
  cat > /etc/group <<"EOF"
root:x:0:
bin:x:1:
sys:x:2:
tty:x:5:
disk:x:8:
wheel:x:10:root
utmp:x:13:
sshd:x:50:
users:x:999:
nogroup:x:65534:
EOF
  # Default root password: musl (change with passwd; SSH key is also installed)
  printf "root::19000:0:99999:7:::\n" > /etc/shadow
  chmod 0600 /etc/shadow
  echo "root:musl" | chpasswd 2>/dev/null || true

  # Copy host VM SSH public key into target root so ssh works immediately on boot
  if [ -f /sources/authorized_keys ]; then
    mkdir -p /root/.ssh
    chmod 0700 /root/.ssh
    cp /sources/authorized_keys /root/.ssh/authorized_keys
    chmod 0600 /root/.ssh/authorized_keys
  fi

  cat > /etc/os-release <<EOF
NAME="musl BLFS"
VERSION="12.4-musl"
ID=musl-blfs
PRETTY_NAME="musl BLFS (aarch64 QEMU)"
HOME_URL="https://github.com/legendarymsr/cmf-phone1-arch"
EOF

  cat > /etc/profile <<"EOF"
export LANG=C.UTF-8
export PATH=/usr/bin:/usr/sbin
export PS1="\[\e[38;2;187;154;247m\]\u@\h\[\e[0m\]:\[\e[38;2;122;162;247m\]\w\[\e[0m\]\$ "
EOF
  printf "source /etc/profile\n" > /root/.bashrc

  mkdir -p /etc/rc.d
  cat > /etc/rc.d/rc.sysinit <<EOF
#!/bin/sh
export PATH=/usr/bin:/usr/sbin:/bin:/sbin
mount -t proc proc /proc 2>/dev/null || true
mount -t sysfs sysfs /sys 2>/dev/null || true
mount -t devtmpfs devtmpfs /dev 2>/dev/null || true
mkdir -p /dev/pts /dev/shm /run /tmp
mount -t devpts devpts /dev/pts 2>/dev/null || true
mount -t tmpfs tmpfs /run 2>/dev/null || true
mount -o remount,rw / 2>/dev/null || true
hostname -F /etc/hostname 2>/dev/null || hostname "${TARGET_HOSTNAME}"
if [ "${TOKYO_NIGHT}" = "1" ] && [ -w /dev/tty1 ]; then
  printf "\033]P01a1b26\033]P1f7768e\033]P29ece6a\033]P3e0af68\033]P47aa2f7\033]P5bb9af7\033]P67dcfff\033]P7c0caf5" > /dev/tty1 2>/dev/null || true
fi
ip link set lo up 2>/dev/null || true
if command -v dhcpcd >/dev/null 2>&1; then
  dhcpcd -q -b 2>/dev/null || true
fi
if [ -x /usr/sbin/sshd ]; then
  [ -f /etc/ssh/ssh_host_ed25519_key ] || ssh-keygen -A >/dev/null 2>&1
  mkdir -p /var/lib/sshd
  grep -q "^PermitRootLogin" /etc/ssh/sshd_config || echo "PermitRootLogin prohibit-password" >> /etc/ssh/sshd_config
  /usr/sbin/sshd 2>/dev/null || true
fi
EOF
  chmod +x /etc/rc.d/rc.sysinit

  cat > /etc/rc.d/rc.shutdown <<"EOF"
#!/bin/sh
sync
killall5 -15 2>/dev/null || true
sleep 1
mount -o remount,ro / 2>/dev/null || true
EOF
  chmod +x /etc/rc.d/rc.shutdown

  cat > /etc/inittab <<"EOF"
id:3:initdefault:
si::sysinit:/etc/rc.d/rc.sysinit
l0:0:wait:/etc/rc.d/rc.shutdown
l6:6:wait:/etc/rc.d/rc.shutdown
s0:2345:respawn:/sbin/agetty -L ttyAMA0 115200 vt100
c1:2345:respawn:/sbin/agetty --noclear tty1 38400 linux
EOF
}

s_95_kernel() {
  unpack linux
  make ARCH=arm64 mrproper
  make ARCH=arm64 defconfig
  ./scripts/config --disable LOCALVERSION_AUTO --set-str LOCALVERSION "$KERNEL_LOCALVERSION"
  # Ensure QEMU virt + ext4 + serial console drivers are built-in (no initramfs needed)
  for opt in \
    VIRTIO VIRTIO_PCI VIRTIO_BLK VIRTIO_NET VIRTIO_CONSOLE VIRTIO_MMIO \
    HW_RANDOM_VIRTIO EXT4_FS DEVTMPFS DEVTMPFS_MOUNT TMPFS INET PACKET \
    SERIAL_AMBA_PL011 SERIAL_AMBA_PL011_CONSOLE; do
    ./scripts/config --enable "$opt"
  done
  make ARCH=arm64 olddefconfig
  make ARCH=arm64 Image
  mkdir -p /boot
  cp -v arch/arm64/boot/Image /boot/Image
  cp -v .config "/boot/config-${KERNEL_VER}"
  cleanup_build linux
}

s_99_strip() {
  [ "$STRIP_FINAL" = "1" ] || return 0
  find /usr/lib -type f -name "*.so*" -exec strip --strip-unneeded {} + 2>/dev/null || true
  find /usr/bin /usr/sbin -type f -exec strip --strip-all {} + 2>/dev/null || true
  rm -rf /tools /sources/.build
}

# ============================================================================
# Main driver
# ============================================================================
run_chroot_phase() {
  log "Entering chroot phase (JOBS=$JOBS)..."
  run_step 30-iana-etc        s_30_iana_etc
  run_step 31-musl-final      s_31_musl_final
  run_step 32-zlib            s_32_zlib
  run_step 33-bzip2           s_33_bzip2
  run_step 34-xz              s_34_xz
  run_step 35-zstd            s_35_zstd
  run_step 36-file            s_36_file
  run_step 37-readline        s_37_readline
  run_step 38-m4              s_38_m4
  run_step 39-bc              s_39_bc
  run_step 40-flex            s_40_flex
  run_step 41-pkgconf         s_41_pkgconf
  run_step 42-gmp             s_42_gmp
  run_step 43-mpfr            s_43_mpfr
  run_step 44-mpc             s_44_mpc
  run_step 45-binutils-final  s_45_binutils_final
  run_step 46-gcc-final       s_46_gcc_final
  run_step 47-ncurses         s_47_ncurses
  run_step 48-sed             s_48_sed
  run_step 49-bison           s_49_bison
  run_step 50-grep            s_50_grep
  run_step 51-bash            s_51_bash
  run_step 52-libtool         s_52_libtool
  run_step 53-expat           s_53_expat
  run_step 54-perl            s_54_perl
  run_step 55-autoconf        s_55_autoconf
  run_step 56-automake        s_56_automake
  run_step 57-openssl         s_57_openssl
  run_step 58-kmod            s_58_kmod
  run_step 59-libffi          s_59_libffi
  run_step 60-python3         s_60_python3
  run_step 61-coreutils       s_61_coreutils
  run_step 62-diffutils       s_62_diffutils
  run_step 63-gawk            s_63_gawk
  run_step 64-findutils       s_64_findutils
  run_step 65-gzip            s_65_gzip
  run_step 66-iproute2        s_66_iproute2
  run_step 67-less            s_67_less
  run_step 68-make            s_68_make
  run_step 69-patch           s_69_patch
  run_step 70-tar             s_70_tar
  run_step 71-util-linux      s_71_util_linux
  run_step 72-e2fsprogs       s_72_e2fsprogs
  run_step 73-procps          s_73_procps
  run_step 74-shadow          s_74_shadow
  run_step 75-sysvinit        s_75_sysvinit

  local pkg fn
  for pkg in $BLFS_PACKAGES; do
    fn="b_${pkg//-/_}"
    if declare -F "$fn" >/dev/null 2>&1; then
      run_step "80-blfs-${pkg}" "$fn"
    else
      log "Skipping unknown BLFS package: $pkg"
    fi
  done

  if [ "$WITH_X11" = "1" ]; then
    run_step 88-x11-suckless s_88_x11_suckless
  fi

  run_step 90-system-config s_90_system_config
  run_step 95-kernel        s_95_kernel
  run_step 99-strip         s_99_strip
  ok "All musl LFS + BLFS + kernel steps complete!"
}

if [ "$CHROOT_PHASE" -eq 1 ]; then
  run_chroot_phase
  exit 0
fi

if [ "${LIST_ONLY:-0}" != "1" ]; then
  prep_disk
fi

run_step 01-layout          s_01_layout
run_step 02-sources         s_02_sources
run_step 03-binutils-pass1  s_03_binutils_pass1
run_step 04-gcc-pass1       s_04_gcc_pass1
run_step 05-linux-headers   s_05_linux_headers
run_step 06-musl-cross      s_06_musl_cross
run_step 07-libstdcxx       s_07_libstdcxx
run_step 08-m4-temp         s_08_m4_temp
run_step 09-ncurses-temp    s_09_ncurses_temp
run_step 10-bash-temp       s_10_bash_temp
run_step 11-coreutils-temp  s_11_coreutils_temp
run_step 12-diffutils-temp  s_12_diffutils_temp
run_step 13-file-temp       s_13_file_temp
run_step 14-findutils-temp  s_14_findutils_temp
run_step 15-gawk-temp       s_15_gawk_temp
run_step 16-grep-temp       s_16_grep_temp
run_step 17-gzip-temp       s_17_gzip_temp
run_step 18-make-temp       s_18_make_temp
run_step 19-patch-temp      s_19_patch_temp
run_step 20-sed-temp        s_20_sed_temp
run_step 21-tar-temp        s_21_tar_temp
run_step 22-xz-temp         s_22_xz_temp
run_step 23-binutils-pass2  s_23_binutils_pass2
run_step 24-gcc-pass2       s_24_gcc_pass2

if [ "${LIST_ONLY:-0}" = "1" ]; then
  run_chroot_phase
  exit 0
fi

# Hand off into chroot for final native musl LFS + BLFS + kernel
cp -f "$0" "$LFS/sources/build-musl-blfs.sh"
[ -f "$CONF_FILE" ] && cp -f "$CONF_FILE" "$LFS/sources/blfs.conf"
[ -f "$SCRIPT_DIR/authorized_keys" ] && cp -f "$SCRIPT_DIR/authorized_keys" "$LFS/sources/authorized_keys"
cp -f /etc/resolv.conf "$LFS/etc/resolv.conf"

unmount_vfs() {
  for m in dev/pts dev proc sys run; do
    mountpoint -q "$LFS/$m" && umount -l "$LFS/$m" 2>/dev/null || true
  done
}
trap unmount_vfs EXIT

mountpoint -q "$LFS/dev"     || mount --bind /dev "$LFS/dev"
mountpoint -q "$LFS/dev/pts" || mount -t devpts devpts -o gid=5,mode=0620 "$LFS/dev/pts"
mountpoint -q "$LFS/proc"    || mount -t proc proc "$LFS/proc"
mountpoint -q "$LFS/sys"     || mount -t sysfs sysfs "$LFS/sys"
mountpoint -q "$LFS/run"     || mount -t tmpfs tmpfs "$LFS/run"

chroot_args=(--chroot)
[ -n "$UNTIL_STEP" ] && chroot_args+=(--until "$UNTIL_STEP")

chroot "$LFS" /usr/bin/env -i \
  HOME=/root \
  TERM="${TERM:-xterm-256color}" \
  PATH=/usr/bin:/usr/sbin \
  JOBS="$JOBS" \
  BLFS_CONF=/sources/blfs.conf \
  /bin/bash /sources/build-musl-blfs.sh "${chroot_args[@]}"
