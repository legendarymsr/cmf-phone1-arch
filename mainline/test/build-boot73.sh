#!/usr/bin/env bash
# Builds a boot set for slot b with the mainline 7.3 kernel (first boot test):
#   out/boot73-boot.img         shim + mainline Image + our dtb (lz4)        -> boot_b
#   out/boot73-vendor_boot.img  stock vendor dtb + test initramfs           -> vendor_boot_b
#   out/debug-init_boot.img     empty ramdisk (from scripts/build-debug-boot.sh) -> init_boot_b
# Needs a v7.3 tree with mainline/apply-to-tree.sh applied (default out/mainline-7.3-tetris,
# built into out/build-7.3-tetris). The repo's ports, dts and config fragment are copied in
# first, so the tree follows mainline/.
#   mainline/test/build-boot73.sh [tree]
# Environment: FAST=1 builds only the kernel, the dtb and the modules of the test initramfs
# (boot73/modules.txt; a missing one shows up as a failing modprobe). ROOTFS=1
# starts Arch from userdata (read-only, changes in RAM) instead of the tests, for 4 min or HOLD=<seconds>
# (at most about 30 min, run-test.sh waits 40). SHIM_BOOTARGS (plus SHIM_BOOTARGS_EXTRA) is appended to LK's command line
# (default below: the console into ramoops in debug_met; both watchdogs fed by the init, the
# software one running from boot with a panic for a hang before the init; oops=panic, so an
# oops under a spinlock ends in the warm reboot instead of a hang; /dev/mem open for
# the reset generator's registers); EXTRA_CMDLINE goes into vendor_boot's command line.
set -euo pipefail
R=$(realpath "$(dirname "$0")/../..")
T=$(realpath "${1:-$R/out/mainline-7.3-tetris}")
B=$R/out/build-7.3-tetris
OUT=$R/out
BUSYBOX=$R/downloads/alarm/usr/bin/busybox
CLANG=$R/toolchain/clang-r487747c/bin/clang
MK=(make -C "$T" ARCH=arm64 LLVM=1 O="$B")

# follow mainline/: drivers, headers, bindings, device trees, config fragment
(cd "$R/mainline" && find drivers sound include Documentation -type f) | while read -r f; do
    cmp -s "$R/mainline/$f" "$T/$f" || install -Dm644 "$R/mainline/$f" "$T/$f"
done
for f in "$R"/mainline/dts/*; do
    cmp -s "$f" "$T/arch/arm64/boot/dts/mediatek/$(basename "$f")" ||
        install -m644 "$f" "$T/arch/arm64/boot/dts/mediatek/"
done
install -m644 "$R/mainline/configs/tetris.config" "$T/arch/arm64/configs/tetris.config"
# EXTRA_CONFIG: an optional extra fragment for debug builds (e.g. KASAN)
FRAGS=(tetris.config)
if [[ -n ${EXTRA_CONFIG:-} ]]; then
    install -m644 "$EXTRA_CONFIG" "$T/arch/arm64/configs/tetris-extra.config"
    FRAGS+=(tetris-extra.config)
fi

"${MK[@]}" -s defconfig "${FRAGS[@]}"
S=$OUT/boot73-modules
rm -rf "$S"
if [[ -n ${FAST:-} ]]; then
    # only the modules of the test initramfs (boot73/modules.txt), not all of defconfig's
    mapfile -t KOS < "$R/mainline/test/boot73/modules.txt"
    "${MK[@]}" -j"$(nproc)" Image mediatek/mt6878-nothing-tetris.dtb
    "${MK[@]}" -j"$(nproc)" "${KOS[@]}"
    KVER=$(cat "$B/include/config/kernel.release")
    for k in "${KOS[@]}"; do
        install -Dm644 "$B/$k" "$S/lib/modules/$KVER/kernel/$k"
        llvm-strip --strip-debug "$S/lib/modules/$KVER/kernel/$k"
    done
    printf 'kernel/%s\n' "${KOS[@]}" > "$S/lib/modules/$KVER/modules.order"
    cp "$B"/modules.builtin{,.modinfo} "$S/lib/modules/$KVER/"
    depmod -b "$S" "$KVER"
else
    "${MK[@]}" -j"$(nproc)" Image modules mediatek/mt6878-nothing-tetris.dtb
    KVER=$(cat "$B/include/config/kernel.release")
    # install all into a staging dir; ours are taken from it with their dependencies
    "${MK[@]}" -s INSTALL_MOD_PATH="$S" INSTALL_MOD_STRIP=1 modules_install
fi
I=$OUT/boot73-initramfs
rm -rf "$I"
mkdir -p "$I"/{bin,dev,proc,sys,tmp} "$I/lib/modules/$KVER"
install -m755 "$BUSYBOX" "$I/bin/busybox"
install -m755 "$R/mainline/test/boot73/init" "$I/init"
install -m755 "$R/mainline/test/boot73/guard" "$I/guard"
# firmware the ports load (from scripts/extract-vendor.sh)
install -Dm644 "$OUT/vendor-extract/vendor/firmware/haptic_config.bin" "$I/lib/firmware/haptic_config.bin"
install -Dm644 "$OUT/vendor-extract/vendor/firmware/aw882xx_acf.bin" "$I/lib/firmware/aw882xx_acf.bin"
"$CLANG" --target=aarch64-linux-gnu -O2 -static -nostdlib -ffreestanding -fno-stack-protector \
    -fuse-ld=lld -o "$I/bin/reboot-mode" "$R/initramfs/tools/reboot-mode.c"
"$CLANG" --target=aarch64-linux-gnu -O2 -static -nostdlib -ffreestanding -fno-stack-protector \
    -fuse-ld=lld -o "$I/bin/memwrite" "$R/initramfs/tools/memwrite.c"
"$CLANG" --target=aarch64-linux-gnu -O2 -static -nostdlib -ffreestanding -fno-stack-protector \
    -fuse-ld=lld -o "$I/bin/mmio" "$R/initramfs/tools/mmio.c"
for m in mt6375-adc mt6375-auxadc mt6375-charger mt6375-gauge sc8541-charger tcpci_mt6375 focaltech-ft3519 rt6010-haptic \
         leds-lm3644 fsa4480 snd-soc-aw88261 snd-soc-mt6369 mt6878-afe-pcm mt6878-card panthor \
         mtk-mmsys clk-mt6878-mm mtk-mutex phy-mtk-mipi-dsi-drv panel-samsung-s6e8fc3x02 mediatek-drm; do
    modprobe -d "$S" -S "$KVER" --show-depends "$m" | awk '$1 == "insmod" { print $2 }'
done | sort -u | while read -r ko; do
    rel=${ko#"$S/lib/modules/$KVER/"}
    install -Dm644 "$ko" "$I/lib/modules/$KVER/$rel"
done
cp "$S/lib/modules/$KVER"/modules.{order,builtin,builtin.modinfo} "$I/lib/modules/$KVER/"
depmod -b "$I" "$KVER"
echo "initramfs modules: $(find "$I/lib/modules" -name '*.ko' | wc -l)"
(cd "$I" && find . | sort | cpio -o -H newc -R 0:0 --quiet) | lz4 -l -12 -q > "$OUT/boot73-initramfs.cpio.lz4"

# LK only boots the stock vendor device tree (it applies dtbo_b and needs the vendor's
# nodes), so it gets that one, and as its "kernel" the shim (boot73/shim), which carries the
# mainline Image and our dtb, merges what LK set up into it and starts the kernel.
DTB=$B/arch/arm64/boot/dts/mediatek/mt6878-nothing-tetris.dtb
SH=$R/mainline/test/boot73/shim
SB=$OUT/boot73-shim
SHIM_BOOTARGS="${SHIM_BOOTARGS-ramoops.mem_address=0x9f6ff000 ramoops.mem_size=0x100000 ramoops.console_size=0x100000 ramoops.record_size=0 ramoops.pmsg_size=0 ramoops.ftrace_size=0 watchdog.handle_boot_enabled=0 iomem=relaxed softdog.soft_active_on_boot=1 softdog.soft_margin=90 softdog.soft_panic=1 oops=panic log_buf_len=1M ignore_loglevel}${SHIM_BOOTARGS_EXTRA:+ $SHIM_BOOTARGS_EXTRA}"
[[ -n ${ROOTFS:-} ]] && SHIM_BOOTARGS+=" tetris73.root=1${HOLD:+ tetris73.hold=$HOLD}"
LLVM=$R/toolchain/clang-r487747c/bin
rm -rf "$SB"; mkdir -p "$SB"
# -mstrict-align: the shim runs with the MMU off, where every access is to device memory and
# an unaligned one faults (device tree properties are only 4-byte aligned)
CF=(--target=aarch64-none-elf -O2 -ffreestanding -fno-builtin -nostdlib -mgeneral-regs-only
    -fno-stack-protector -fno-pic -mcmodel=small -mstrict-align -Wall -I"$SH/include" -I"$T/scripts/dtc/libfdt"
    -DSHIM_BOOTARGS="\"$SHIM_BOOTARGS\"")
for c in "$SH"/shim.c "$SH"/libc.c "$T"/scripts/dtc/libfdt/{fdt,fdt_ro,fdt_rw,fdt_wip}.c; do
    "$LLVM/clang" "${CF[@]}" -c "$c" -o "$SB/$(basename "$c" .c).o"
done
"$LLVM/clang" "${CF[@]}" -DPAYLOAD_IMAGE="\"$B/arch/arm64/boot/Image\"" -DPAYLOAD_DTB="\"$DTB\"" \
    -c "$SH/start.S" -o "$SB/start.o"
"$LLVM/ld.lld" -T "$SH/shim.ld" -o "$SB/shim.elf" "$SB"/*.o
# no calls into the libc functions from themselves (a loop turned into memcpy would recurse)
"$LLVM/llvm-objdump" -d "$SB/shim.elf" | awk '/^[0-9a-f]+ <(memcpy|memmove|memset)>:/{f=$2} /^$/{f=""} f && /bl\t/ && /<(memcpy|memmove|memset)>/{print "recursion in " f; bad=1} END{exit bad}'
"$LLVM/llvm-objcopy" -O binary "$SB/shim.elf" "$SB/shim.bin"
python3 - "$SB/shim.bin" "$B/arch/arm64/boot/Image" <<'PY'
import struct, sys
shim = bytearray(open(sys.argv[1], "rb").read())
kimg = struct.unpack("<Q", open(sys.argv[2], "rb").read()[16:24])[0]
al = lambda v, a: (v + a - 1) & ~(a - 1)
M = 0x200000
size = al(M + kimg + M, M) + 0x100000      # kernel at 2 MiB, then its dtb (see shim.c)
shim[16:24] = struct.pack("<Q", size)
open(sys.argv[1], "wb").write(shim)
print(f"shim: {len(shim)} bytes, image_size {size:#x}")
PY
lz4 -l -12 -q -f "$SB/shim.bin" "$OUT/boot73-Image.lz4"

mkbootimg --header_version 4 --kernel "$OUT/boot73-Image.lz4" \
    --os_version 16.0.0 --os_patch_level 2026-04 --output "$OUT/boot73-boot.img"
mkbootimg --header_version 4 --pagesize 0x00001000 --base 0x00000000 \
    --kernel_offset 0x40000000 --ramdisk_offset 0x66f00000 \
    --tags_offset 0x47c80000 --dtb_offset 0x0000000047c80000 \
    --vendor_cmdline "${EXTRA_CMDLINE:-} clk_ignore_unused pd_ignore_unused loglevel=3 printk.devkmsg=on panic=30" \
    --board '' --dtb "$OUT/stock-vendor_boot/dtb" \
    --ramdisk_type 1 --ramdisk_name '' --vendor_ramdisk_fragment "$OUT/boot73-initramfs.cpio.lz4" \
    --vendor_boot "$OUT/boot73-vendor_boot.img"
[[ -f $OUT/debug-init_boot.img ]] || { echo "no out/debug-init_boot.img: run scripts/build-debug-boot.sh" >&2; exit 1; }
ls -la "$OUT"/boot73-{boot,vendor_boot}.img
