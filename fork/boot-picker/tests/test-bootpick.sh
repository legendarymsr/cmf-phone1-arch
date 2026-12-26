#!/bin/bash
# Simulated boot of tetris-bootpick: partitions are files, userdata is an ext4 image,
# tetris-bootmenu / reboot / reboot-mode / uname are stubs. Runs as root (mount).
set -u
BP=/workspace/cmf-phone1-arch/fork/boot-picker/tetris-bootpick.sh
MK=/usr/sbin/mkfs.ext4
T=/tmp/bpt
pass=0; fail=0
setup() { # setup <running kernel release>
    rm -rf $T; mkdir -p $T/parts $T/bin $T/mnt $T/root/var/lib/tetris-kernel/{6.1,7.3}
    for v in 6.1 7.3; do
        { printf 'ANDROID!'; head -c 3000 /dev/urandom; echo "boot $v"; } > $T/root/var/lib/tetris-kernel/$v/boot.img
        { printf 'VNDRBOOT'; head -c 5000 /dev/urandom; echo "vb $v"; } > $T/root/var/lib/tetris-kernel/$v/vendor_boot.img
    done
    truncate -s 64M $T/parts/userdata
    $MK -q -d $T/root $T/parts/userdata
    truncate -s 8M $T/parts/boot_b; truncate -s 8M $T/parts/vendor_boot_b
    truncate -s 8M $T/parts/boot_a; echo untouched > $T/parts/boot_a
    cat > $T/bin/uname <<S
#!/bin/sh
[ "\$1" = -r ] && echo $1 || echo Linux
S
    printf '#!/bin/sh\necho "reboot $*" >> /tmp/bpt/log\nexit 0\n' > $T/bin/reboot
    printf '#!/bin/sh\necho "reboot-mode $*" >> /tmp/bpt/log\nexit 0\n' > $T/bin/reboot-mode
    # mmio stub: reads of NONRST_REG2 return the 7.3 shim's value (boot mode 3 = fastboot)
    printf '#!/bin/sh\necho "mmio $*" >> /tmp/bpt/log\n[ $# -eq 1 ] && [ "$1" = 0x1c00a024 ] && echo 0x60000003\nexit 0\n' > $T/bin/mmio
    chmod +x $T/bin/*
}
menu() { printf '#!/bin/sh\necho "menu $*" >> /tmp/bpt/log\necho %s\n' "$1" > $T/bin/tetris-bootmenu; chmod +x $T/bin/tetris-bootmenu; }
run() { : > $T/log; PATH=$T/bin:$PATH BOOTPICK_TEST_PARTDIR=$T/parts BOOTPICK_TEST_MNT=$T/mnt BOOTPICK_TEST_BIN=$T/bin busybox sh $BP 2>$T/err; }
holds() { # holds <partition> <image>
    n=$(stat -c%s "$2"); head -c "$n" "$1" | cmp -s - "$2"
}
check() { if eval "$2"; then pass=$((pass+1)); echo "PASS $1"; else fail=$((fail+1)); echo "FAIL $1"; cat $T/err; cat $T/log; fi; }
S=$T/root/var/lib/tetris-kernel

setup 7.3.0-tetris; menu 7.3; run
check "7.3 picks 7.3: no writes" "! holds $T/parts/boot_b $S/7.3/boot.img && ! grep -q reboot $T/log"

setup 7.3.0-tetris; menu 6.1; run
check "7.3 picks 6.1: boot_b <- 6.1" "holds $T/parts/boot_b $S/6.1/boot.img"
check "7.3 picks 6.1: vendor_boot_b <- 6.1" "holds $T/parts/vendor_boot_b $S/6.1/vendor_boot.img"
check "7.3 picks 6.1: reboots" "grep -qx 'reboot -f' $T/log"
check "7.3 picks 6.1: NONRST cleared" "grep -q 'mmio 0x1c00a020 0' $T/log"
check "7.3 picks 6.1: fastboot boot mode cleared" "grep -qx 'mmio 0x1c00a024 0x60000000' $T/log"
check "slot a untouched" "grep -q untouched $T/parts/boot_a"
check "userdata unmounted" "! mountpoint -q $T/mnt"

setup 6.1.99-android; menu 7.3; run
check "6.1 picks 7.3: boot_b <- 7.3" "holds $T/parts/boot_b $S/7.3/boot.img"
check "6.1 picks 7.3: vendor_boot_b <- 7.3" "holds $T/parts/vendor_boot_b $S/7.3/vendor_boot.img"
check "6.1 picks 7.3: reboots" "grep -qx 'reboot -f' $T/log"
check "6.1 picks 7.3: fastboot boot mode cleared" "grep -qx 'mmio 0x1c00a024 0x60000000' $T/log"

setup 6.1.99-android; menu 6.1; run
check "6.1 picks 6.1: no writes" "! holds $T/parts/boot_b $S/6.1/boot.img && ! grep -q reboot $T/log"

setup 7.3.0-tetris; menu fastboot; run
check "fastboot: reboot-mode bootloader" "grep -qx 'reboot-mode bootloader' $T/log"
check "fastboot: boot mode not cleared" "! grep -q 'mmio 0x1c00a024 0x' $T/log"
check "fastboot: no writes" "! holds $T/parts/boot_b $S/6.1/boot.img"

setup 7.3.0-tetris; menu garbage; run
check "garbage answer: treated as current" "! grep -q reboot $T/log"

setup 7.3.0-tetris; menu 6.1
debugfs -w -R 'rm /var/lib/tetris-kernel/6.1/vendor_boot.img' $T/parts/userdata >/dev/null 2>&1
run
check "missing 6.1 vendor_boot: restores 7.3, no reboot" "! grep -q reboot $T/log && grep -q 'restored kernel 7.3' $T/err"
check "missing 6.1 vendor_boot: boot_b untouched" "! holds $T/parts/boot_b $S/6.1/boot.img"

setup 7.3.0-tetris; menu 6.1
debugfs -w -R 'rm /var/lib/tetris-kernel/6.1/boot.img' $T/parts/userdata >/dev/null 2>&1
debugfs -w $T/parts/userdata >/dev/null 2>&1 <<D
D
# corrupt magic of 6.1 boot image instead
setup 7.3.0-tetris; menu 6.1
mkdir -p /tmp/bpt/x && echo 'NOTABOOT' > /tmp/bpt/x/boot.img
debugfs -w -R 'rm /var/lib/tetris-kernel/6.1/boot.img' $T/parts/userdata >/dev/null 2>&1
debugfs -w -R 'write /tmp/bpt/x/boot.img /var/lib/tetris-kernel/6.1/boot.img' $T/parts/userdata >/dev/null 2>&1
run
check "bad ANDROID! magic: continues on 7.3" "! grep -q reboot $T/log && grep -q 'no ANDROID' $T/err"

setup 5.10.0; menu 6.1; run
check "unknown kernel: skip" "grep -q 'skipping the menu' $T/err && ! grep -q 'menu --current' $T/log"

echo "passed $pass, failed $fail"

exit $((fail > 0))
