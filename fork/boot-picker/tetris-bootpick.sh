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
#                                    read back and compare, sync, clear NONRST_REG and the
#                                    boot-mode bits of NONRST_REG2, reboot.
#                                    If anything fails, boot_b is put back to the running
#                                    kernel's saved images when possible and this boot continues.
# Only boot_b and vendor_boot_b are ever written. Slot a (Nothing OS) is never touched.
# Always returns 0 so the initramfs carries on with the normal boot.
#
# Exherbo Linux (7.3): the Exherbo rootfs is a directory on userdata,
# /var/lib/tetris-exherbo/rootfs (installed by fork/exherbo/install.sh).
#   on 7.3, Exherbo chosen -> check the rootfs, write "exherbo" to /tmp/tetris-root and
#                            return; boot_arch() then bind-mounts the rootfs and
#                            switch_roots into it (no reboot). Missing rootfs: boot Arch 7.3.
#   on 6.1, Exherbo chosen -> check the rootfs and the saved 7.3 images, write the one-shot
#                            marker /var/lib/tetris-kernel/next-os = exherbo, flash 7.3 to
#                            boot_b + vendor_boot_b, clear NONRST_REG / NONRST_REG2, reboot.
#   on 7.3, marker set     -> if the menu timed out (or had no display) boot Exherbo as
#                            above; if Power was pressed on Arch Linux 7.3, boot Arch.
#                            The marker is removed either way (one shot).
# The marker is the only thing written on userdata, and only when Exherbo is chosen on 6.1
# or a marker is consumed on 7.3.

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
REASON=timeout
if [ -x $BIN/tetris-bootmenu ]; then
    CHOICE=$($BIN/tetris-bootmenu --current "$CUR" --timeout 4 2>/tmp/tetris-bootmenu.err | tail -n 1)
    # "reason key" (Power pressed), "reason timeout", "reason nodisplay", "reason limit"
    REASON=$(sed -n 's/^tetris-bootmenu: reason //p' /tmp/tetris-bootmenu.err 2>/dev/null | tail -n 1)
fi
case "$CHOICE" in
    7.3|6.1|fastboot|exherbo) ;;
    *) CHOICE=$CUR ;;
esac
log "running $CUR, chosen $CHOICE"

EXROOT=/var/lib/tetris-exherbo/rootfs
MARKER=$STATE/next-os
MOUNTED=0
UD=""

mount_userdata() { # mount_userdata [rw]: sets MOUNTED (1 direct, 2 via read-only loop)
    mkdir -p "$MNT"
    MOUNTED=0
    if [ "${1:-ro}" = rw ]; then
        mount -t ext4 -o rw "$UD" "$MNT" 2>/dev/null && MOUNTED=1
        return
    fi
    mount -t ext4 -o ro,noload "$UD" "$MNT" 2>/dev/null && MOUNTED=1
    if [ $MOUNTED = 0 ]; then
        # a read-only block device cannot replay the journal; read it through a read-only loop
        # device instead (still never writes userdata)
        LOOP=$(losetup -f 2>/dev/null)
        if [ -n "$LOOP" ] && losetup -r "$LOOP" "$UD" 2>/dev/null; then
            mount -t ext4 -o ro,noload "$LOOP" "$MNT" 2>/dev/null && MOUNTED=2
        fi
    fi
}

unmount_root() {
    umount "$MNT" 2>/dev/null
    [ $MOUNTED = 2 ] && losetup -d "$LOOP" 2>/dev/null
    MOUNTED=0
}

exherbo_present() { # the Exherbo rootfs on the mounted userdata has an init
    r=$MNT$EXROOT
    [ -d "$r" ] || return 1
    [ -e "$r/sbin/init" ] || [ -e "$r/usr/lib/systemd/systemd" ] || [ -e "$r/lib/systemd/systemd" ]
}

marker_is_exherbo() {
    [ -f "$MNT$MARKER" ] && [ "$(head -n 1 "$MNT$MARKER" 2>/dev/null)" = exherbo ]
}

saved_73_ok() { # saved 7.3 images look usable (full checks are done by write_set)
    [ "$(head -c 8 "$MNT$STATE/7.3/boot.img" 2>/dev/null)" = 'ANDROID!' ] &&
        [ "$(head -c 8 "$MNT$STATE/7.3/vendor_boot.img" 2>/dev/null)" = 'VNDRBOOT' ]
}

# Remove the one-shot marker. Mounted read-only: remount read-write just for the unlink,
# then read-only again. Never touches anything else.
clear_marker() {
    [ -f "$MNT$MARKER" ] || return 0
    # ext4 mounted ro,noload cannot be remounted read-write (norecovery), so mount it
    # read-write afresh just for the unlink
    unmount_root
    mount_userdata rw
    if [ $MOUNTED = 1 ]; then
        rm -f "$MNT$MARKER"
        sync
        log "cleared the one-shot Exherbo marker"
        unmount_root
        mount_userdata ro
    else
        log "cannot mount userdata read-write; the one-shot Exherbo marker stays"
        unmount_root
        mount_userdata ro
    fi
}

# 7.3: tell boot_arch() to switch_root into the Exherbo rootfs (checked on userdata).
# $1 = why. Returns 0 if Exherbo will be booted.
boot_exherbo_73() {
    [ -n "$UD" ] || UD=$(part userdata)
    [ -n "$UD" ] || { log "userdata not found, booting Arch 7.3"; return 1; }
    mount_userdata ro
    [ $MOUNTED != 0 ] || { log "cannot mount userdata, booting Arch 7.3"; return 1; }
    if exherbo_present; then
        echo exherbo > /tmp/tetris-root
        log "$1: booting Exherbo Linux from $EXROOT"
        clear_marker
        unmount_root
        return 0
    fi
    log "Exherbo Linux is not installed ($EXROOT missing), booting Arch 7.3"
    log "install it from Arch with: sudo bash fork/exherbo/install.sh"
    clear_marker
    unmount_root
    return 1
}

mmio_read() { # mmio_read <addr>: prints the value, or nothing
    if [ -x $BIN/mmio ]; then $BIN/mmio "$1" 2>/dev/null
    elif command -v devmem >/dev/null 2>&1; then devmem "$1" 32 2>/dev/null
    fi
}

mmio_write() { # mmio_write <addr> <hex value>
    if [ -x $BIN/mmio ]; then $BIN/mmio "$1" "$2" >/dev/null 2>&1
    elif command -v devmem >/dev/null 2>&1; then devmem "$1" 32 "$2" >/dev/null 2>&1
    fi
}

clear_nonrst() { # the 7.3 shim's progress mark; harmless on 6.1
    mmio_write 0x1c00a020 0
}

# NONRST_REG2 (0x1c00a024) bits 0-3 are the boot mode LK uses after a clean reboot
# (3 = bootloader/fastboot, syscon-reboot-mode offset 0x24 mask 0xf). The 7.3 shim sets
# them to 3 on every 7.3 boot, and a normal reboot does not clear them (reboot-mode only
# writes a mode that is named in the device tree, and there is no mode-normal), so a
# plain reboot from 7.3 lands in fastboot. Clear only those bits before rebooting into
# the other kernel; the stage bits stay as they are.
clear_boot_mode() {
    v=$(mmio_read 0x1c00a024)
    case $v in
        0x*) mmio_write 0x1c00a024 "$(printf '0x%x' $((v & ~0xf)))" ;;
        *) log "cannot read NONRST_REG2; boot mode left as it is" ;;
    esac
}

normal_reboot() { # reboot into the kernel on boot_b, not into fastboot
    clear_nonrst
    clear_boot_mode
    sync
    reboot -f
}

if [ "$CHOICE" = exherbo ] && [ "$CUR" = 7.3 ]; then
    boot_exherbo_73 "Exherbo chosen"
    CHOICE=$CUR
fi

if [ "$CHOICE" = "$CUR" ]; then
    # One-shot marker left by "Exherbo Linux 7.3" chosen on 6.1
    if [ "$CUR" = 7.3 ]; then
        UD=$(part userdata)
        if [ -n "$UD" ]; then
            mount_userdata ro
            if [ $MOUNTED != 0 ] && marker_is_exherbo; then
                unmount_root
                if [ "$REASON" = key ]; then
                    log "one-shot Exherbo marker ignored: Arch Linux 7.3 was chosen with Power"
                    mount_userdata ro
                    [ $MOUNTED != 0 ] && clear_marker
                    unmount_root
                else
                    boot_exherbo_73 "one-shot marker"
                fi
            else
                unmount_root
            fi
        fi
    fi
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
mount_userdata ro
[ $MOUNTED != 0 ] || fail "cannot mount userdata read-only"

if [ "$CHOICE" = exherbo ]; then
    # 6.1 -> Exherbo: flash 7.3 and leave a one-shot marker for the 7.3 boot
    if ! exherbo_present; then
        unmount_root
        fail "Exherbo Linux is not installed ($EXROOT missing); install it from Arch with fork/exherbo/install.sh"
    fi
    saved_73_ok || { unmount_root; fail "saved 7.3 images are missing from $STATE/7.3"; }
    unmount_root
    mount_userdata rw
    if [ $MOUNTED = 1 ] && mkdir -p "$MNT$STATE" && echo exherbo > "$MNT$MARKER" 2>/dev/null; then
        sync
        log "wrote the one-shot Exherbo marker $MARKER"
    else
        log "cannot write the one-shot Exherbo marker; pick Exherbo Linux 7.3 in the menu on 7.3"
    fi
    unmount_root
    mount_userdata ro
    [ $MOUNTED != 0 ] || fail "cannot mount userdata read-only"
    CHOICE=7.3
elif [ -f "$MNT$MARKER" ]; then
    # switching to 6.1 or 7.3 explicitly: a stale marker must not boot Exherbo later
    clear_marker
fi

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
    normal_reboot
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
