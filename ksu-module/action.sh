#!/system/bin/sh
# action.sh - KernelSU Manager "Action" button: status checks only, no flashing.
MODDIR=${0%/*}
WORK=/data/local/tmp/cmf-arch
TERMUX_BIN=/data/data/com.termux/files/usr/bin
[ -d "$TERMUX_BIN" ] && PATH="$TERMUX_BIN:$PATH"
export PATH

echo "== CMF Phone 1 Arch Installer =="
echo "Module: $MODDIR"
[ -f "$MODDIR/install-cmf-arch.sh" ] && echo "  ok  install-cmf-arch.sh present" || echo "  !!  install-cmf-arch.sh missing"

echo
echo "-- Free space"
mkdir -p "$WORK" 2>/dev/null
free_kb=$(df -k "$WORK" 2>/dev/null | awk 'NR==2 {print $4}')
if [ -n "$free_kb" ]; then
    free_gb=$((free_kb / 1024 / 1024))
    echo "  $WORK: about ${free_gb} GB free (downloads + builds need roughly 40 GB)"
    [ "$free_gb" -ge 40 ] || echo "  !!  less than 40 GB free"
else
    echo "  !!  could not read free space for $WORK"
fi

echo
echo "-- CMF Phone 1 over USB-C OTG (fastboot)"
if command -v fastboot >/dev/null 2>&1; then
    fb=$(fastboot devices 2>/dev/null)
    if [ -n "$fb" ]; then
        echo "  ok  fastboot device: $fb"
    else
        echo "  no fastboot device seen (normal unless the CMF Phone 1 is in fastboot and plugged in)"
    fi
else
    echo "  fastboot not installed yet (Termux: pkg install android-tools)"
fi

echo
echo "-- Tools"
missing=""
for t in bash git curl 7z bsdtar python3 clang ld.lld fsck.erofs mkfs.ext4 unpack_bootimg; do
    command -v "$t" >/dev/null 2>&1 || missing="$missing $t"
done
if [ -d "$TERMUX_BIN" ]; then
    echo "  Termux found ($TERMUX_BIN)"
else
    echo "  Termux not found (fine if you build in the Gentoo chroot)"
fi
if [ -z "$missing" ]; then
    echo "  ok  main build tools found in PATH"
else
    echo "  missing here:$missing"
    echo "  Termux: pkg install root-repo"
    echo "          pkg install bash git curl 7zip libarchive python clang lld llvm android-tools e2fsprogs lz4 cpio"
    echo "          pkg install xz-utils bzip2 make bc bison flex perl openssl libelf iproute2 openssh busybox util-linux mount-utils"
    echo "          pkg install erofs-utils iptables"
    echo "  Gentoo chroot: install-cmf-arch.sh prints the exact emerge list if something is missing."
fi

echo
echo "-- Run it interactively (it asks before every flash)"
echo "  Termux + root:    su -c cmf-arch-install"
echo "  Gentoo chroot:    bash $MODDIR/install-cmf-arch.sh"
echo "  Only build:       su -c 'cmf-arch-install --build-only'"
echo "  Only stage 2:     su -c 'cmf-arch-install --stage2'"
