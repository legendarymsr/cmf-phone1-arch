#!/bin/busybox sh
# tetris-bootpick: initramfs side of the CMF Phone 1 boot picker.
# Runs tetris-bootmenu, and if another kernel (or fastboot) was chosen, switches to it.
#
#   same kernel as the running one -> returns at once, nothing is written
#   Fastboot Mode                 -> clear NONRST_REG, reboot-mode bootloader
#   other kernel                  -> mount userdata read-only (noload), check
#                                    /var/lib/tetris-kernel/<target>/{boot,vendor_boot}.img
#                                    (ANDROID! / VNDRBOOT magic, size <= partition),
#                                    make boot_b + vendor_boot_b writable, dd both,
#                                    read back and compare, sync, clear NONRST_REG, reboot.
#                                    If anything fails, boot_b is put back to the running
#                                    kernel's saved images when possible and this boot continues.
# Only boot_b and vendor_boot_b are ever written. Slot a (Nothing OS) is never touched.
# Always returns 0 so the initramfs carries on with the normal boot.

PATH=$PATH:/bin:/sbin:/usr/bin:/usr/sbin
BIN=/bin
# tests only: BOOTPICK_TEST_BIN is a directory with stub tetris-bootmenu / reboot-mode
[ -n "$BOOTPICK_TEST_BIN" ] && BIN=$BOOTPICK_TEST_BIN
STATE=/var/lib/tetris-kernel
MNT=/bootpick-root
PARTDIR=/dev/disk/by-partlabel
# tests only: BOOTPICK_TEST_PARTDIR points at a directory with boot_b, vendor_boot_b and
# userdata files, BOOTPICK_TEST_MNT at the directory where userdata is mounted
[ -n "$BOOTPICK_TEST_PARTDIR" ] && PARTDIR=$BOOTPICK_TEST_PARTDIR
[ -n "$BOOTPICK_TEST_MNT" ] && MNT=$BOOTPICK_TEST_MNT

log() { echo "tetris-bootpick: $*" > /dev/kmsg 2>/dev/null; echo "tetris-bootpick: $*" >&2; }

part() { # partition device by PARTNAME
    if [ -b "$PARTDIR/$1" ]; then echo "$PARTDIR/$1"; return; fi
    # regular files: tests only
    if [ -n "$BOOTPICK_TEST_PARTDIR" ] && [ -f "$PARTDIR/$1" ]; then echo "$PARTDIR/$1"; return; fi
    for u in /sys/class/block/*/uevent; do
        grep -qx "PARTNAME=$1" "$u" && echo /dev/$(sed -n 's/^DEVNAME=//p' "$u") && return
    done
}

case "$(uname -r)" in
    6.1*) CUR=6.1 ;;
    7.*)  CUR=7.3 ;;
    *)    log "running kernel $(uname -r) is neither 6.1 nor 7.x, skipping the menu"; exit 0 ;;
esac

# The 6.1 splash keeps a DRM dumb buffer on screen and holds DRM master; stop it so the
# menu can take the display (it has a 60 s failsafe anyway).
if killall tetris-splash 2>/dev/null; then
    for _i in 1 2 3 4 5; do
        pidof tetris-splash >/dev/null 2>&1 || break
        usleep 100000 2>/dev/null || sleep 1
    done
fi

CHOICE=$CUR
if [ -x $BIN/tetris-bootmenu ]; then
    CHOICE=$($BIN/tetris-bootmenu --current "$CUR" --timeout 4 2>/dev/null | tail -n 1)
fi
case "$CHOICE" in
    7.3|6.1|fastboot) ;;
    *) CHOICE=$CUR ;;
esac
log "running $CUR, chosen $CHOICE"

clear_nonrst() { # the 7.3 shim's progress mark; harmless on 6.1
    if [ -x $BIN/mmio ]; then $BIN/mmio 0x1c00a020 0 >/dev/null 2>&1
    elif command -v devmem >/dev/null 2>&1; then devmem 0x1c00a020 32 0 >/dev/null 2>&1
    fi
}

if [ "$CHOICE" = "$CUR" ]; then
    # On 6.1, bring Tux back while systemd + Android LXC start (tetris-splash-stop ends it).
    if [ "$CUR" = "6.1" ] && [ -x /bin/tetris-splash ] && [ -f /etc/tux.ppm ] && [ -z "$BOOTPICK_TEST_BIN" ]; then
        setsid /bin/tetris-splash /etc/tux.ppm </dev/null >/dev/null 2>&1 &
    fi
    exit 0
fi

if [ "$CHOICE" = fastboot ]; then
    log "rebooting to fastboot"
    clear_nonrst
    sync
    if [ -x $BIN/reboot-mode ]; then $BIN/reboot-mode bootloader; else reboot -f; fi
    sleep 5
    reboot -f
    exit 0
fi

fail() { # fail <message>: give up switching and continue this boot
    log "$*"
    log "continuing with kernel $CUR"
    umount "$MNT" 2>/dev/null
    exit 0
}

BOOT=$(part boot_b)
VB=$(part vendor_boot_b)
[ -n "$BOOT" ] && [ -n "$VB" ] || fail "boot_b / vendor_boot_b not found"

# boot73/init only sets sd* read-only after this point, but make sure anyway
blockdev --setrw "$BOOT" 2>/dev/null
blockdev --setrw "$VB" 2>/dev/null

UD=$(part userdata)
[ -n "$UD" ] || fail "userdata not found"
mkdir -p "$MNT"
MOUNTED=0
mount -t ext4 -o ro,noload "$UD" "$MNT" 2>/dev/null && MOUNTED=1
if [ $MOUNTED = 0 ]; then
    # a read-only block device cannot replay the journal; read it through a read-only loop
    # device instead (still never writes userdata)
    LOOP=$(losetup -f 2>/dev/null)
    if [ -n "$LOOP" ] && losetup -r "$LOOP" "$UD" 2>/dev/null; then
        mount -t ext4 -o ro,noload "$LOOP" "$MNT" 2>/dev/null && MOUNTED=2
    fi
fi
[ $MOUNTED != 0 ] || fail "cannot mount userdata read-only"

unmount_root() {
    umount "$MNT" 2>/dev/null
    [ $MOUNTED = 2 ] && losetup -d "$LOOP" 2>/dev/null
}

magic_ok() { # magic_ok <file> <magic>
    [ -f "$1" ] && [ "$(head -c 8 "$1")" = "$2" ]
}

fsize() { stat -c %s "$1" 2>/dev/null || wc -c < "$1"; }

fits() { # fits <image> <partition>
    n=$(fsize "$1")
    if [ -b "$2" ]; then p=$(blockdev --getsize64 "$2" 2>/dev/null) || return 1
    else p=$(fsize "$2"); fi   # regular file: tests only
    [ "$n" -gt 0 ] && [ "$n" -le "$p" ]
}

same() { # same <image> <partition>: the partition starts with exactly the image
    n=$(fsize "$1")
    head -c "$n" "$2" | cmp -s "$1" -
}

write_set() { # write_set <dir name>: returns 0 if both partitions read back identical
    d=$MNT$STATE/$1
    magic_ok "$d/boot.img" 'ANDROID!' || { log "$d/boot.img missing or no ANDROID! header"; return 1; }
    magic_ok "$d/vendor_boot.img" 'VNDRBOOT' || { log "$d/vendor_boot.img missing or no VNDRBOOT header"; return 1; }
    fits "$d/boot.img" "$BOOT" || { log "$d/boot.img does not fit into boot_b"; return 1; }
    fits "$d/vendor_boot.img" "$VB" || { log "$d/vendor_boot.img does not fit into vendor_boot_b"; return 1; }
    dd if="$d/vendor_boot.img" of="$VB" bs=1M conv=fsync 2>/dev/null || { log "writing vendor_boot_b failed"; return 1; }
    dd if="$d/boot.img" of="$BOOT" bs=1M conv=fsync 2>/dev/null || { log "writing boot_b failed"; return 1; }
    sync
    same "$d/vendor_boot.img" "$VB" || { log "read-back of vendor_boot_b differs"; return 1; }
    same "$d/boot.img" "$BOOT" || { log "read-back of boot_b differs"; return 1; }
    return 0
}

if write_set "$CHOICE"; then
    log "boot_b + vendor_boot_b now hold $CHOICE, rebooting"
    unmount_root
    clear_nonrst
    sync
    reboot -f
    sleep 5
    exit 0
fi

log "switching to $CHOICE failed"
if write_set "$CUR"; then
    log "restored kernel $CUR on boot_b + vendor_boot_b"
    unmount_root
    exit 0
fi
log "could not restore kernel $CUR either; rebooting to fastboot for a USB reflash"
unmount_root
clear_nonrst
sync
if [ -x $BIN/reboot-mode ]; then $BIN/reboot-mode bootloader; else reboot -f; fi
sleep 5
exit 0
