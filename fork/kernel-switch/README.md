# fork/kernel-switch/ — switch between kernel 6.1 and mainline 7.3 from Arch on the phone

[`tetris-kernel.sh`](tetris-kernel.sh) builds, backs up and switches the slot **b** boot
images directly from Arch Linux on the CMF Phone 1. No laptop and no USB fastboot are
needed. It only ever writes `boot_b` and `vendor_boot_b`; slot a (Nothing OS),
`init_boot_b` and `userdata` are never written.

## Use it

```sh
cd ~/cmf-phone1-arch            # git clone https://github.com/legendarymsr/cmf-phone1-arch.git
git pull
sudo bash fork/kernel-switch/tetris-kernel.sh install

sudo tetris-kernel status      # running kernel, saved images, what boot_b holds now
sudo tetris-kernel build-7.3   # saves the 6.1 boot_b/vendor_boot_b first, then builds 7.3
sudo tetris-kernel use 7.3
sudo reboot                    # boots mainline 7.3
```

Back to 6.1:

```sh
sudo tetris-kernel use 6.1
sudo reboot
```

## Commands

| Command | What it does |
|---|---|
| `install` | Installs the script as `/usr/local/bin/tetris-kernel` and remembers the repo checkout. If no checkout is found later, it clones the fork into `/var/lib/tetris-kernel/src/cmf-phone1-arch`. |
| `status` | Running kernel, whether the 6.1 and 7.3 images are saved (with sha256 checks), and whether `boot_b` + `vendor_boot_b` currently hold 6.1, 7.3 or something else. |
| `backup-6.1 [--force]` | Saves `boot_b` and `vendor_boot_b` to `/var/lib/tetris-kernel/6.1/{boot,vendor_boot}.img` with sha256 sums. Refuses unless the running kernel is 6.1, and never replaces an existing backup unless `--force` is given. Checks the `ANDROID!` / `VNDRBOOT` headers. |
| `build-7.3 [--hold SEC] [--permanent] [--repo DIR]` | Installs missing build packages with pacman (`clang lld llvm ...`, native aarch64 clang, no x86_64 toolchain), gets a static busybox, takes the stock vendor dtb out of the saved 6.1 `vendor_boot`, clones Linux `v7.3` into `/var/lib/tetris-kernel/src/linux-7.3`, applies `mainline/apply-to-tree.sh`, builds `Image`, the dtb and the modules in `mainline/test/boot73/modules.txt`, builds the shim and packs `boot.img` + `vendor_boot.img` the same way `mkbootimg` does. Saves them to `/var/lib/tetris-kernel/7.3/`. |
| `use 7.3 \| 6.1 [--reboot]` (alias `switch`) | Checks the images (headers, size fits the partition), writes `boot_b` and `vendor_boot_b` with `dd` + `sync`, reads them back and compares sha256. `use 7.3` refuses unless a valid 6.1 backup exists. |

## Safe test mode (default) and permanent mode

- **Default `build-7.3`** builds the upstream safe test boot (`ROOTFS=1`): Arch starts from
  `userdata` **read-only**, all changes go to a RAM overlay, and after `--hold` seconds
  (default 1800 = 30 min) the phone reboots to fastboot by itself. Nothing on the rootfs
  changes. Use it to check the 120 Hz display, brightness, Wi-Fi and charging readings.
- **`build-7.3 --permanent`** patches a copy of `mainline/test/boot73/init` so it mounts
  `userdata` read-write and runs `switch_root` without the guard service and without the
  hold/panic timer. The 7.3 modules are installed into `/usr/lib/modules/<7.3 release>/`;
  the 6.1 modules are not touched. The test init masks the vendor-kernel services
  (`tetris-*.service` except `tetris-phosh`, ModemManager, ...) in its RAM overlay; the
  permanent init instead adds `ConditionKernelVersion=<7` drop-ins
  (`/etc/systemd/system/<service>.d/tetris73-only-61.conf`), so those services are skipped
  on 7.x but still start on 6.1. The build stops if the upstream init no longer matches
  the expected lines.

The images contain only the modules from `modules.txt` (plus their dependencies), the same
set as the upstream boot73 test.

Wi-Fi is added on top of that: `modules.txt` has no Wi-Fi modules, so `build-7.3` also builds
the MT6878 radio subsystem (`mt6878-consys`), the mt7921 SoC driver (`mt7921e`) and their
dependencies (`cfg80211`, `mac80211`, `rfkill`, `libarc4`, `mt76`, `mt76-connac-lib`,
`mt792x-lib`, `mt7921-common`) and packs them into the initramfs, which `boot73/init` copies
to `/usr/lib/modules/<release>/` before `switch_root`. The calibration data
(`mediatek/mt6878_wifi_nvram.bin`) is copied from `nvdata` by `boot73/init` as before. The
build stops if a Wi-Fi module is missing from the initramfs.

## If 7.3 does not boot

The safe test boot returns to fastboot by itself. From fastboot (or after entering it with
Power + Volume Down), restore the 6.1 images from another computer, or from the Flip4 over
USB-C OTG as described in [`../README.md`](../README.md#u-boot--fastboot-phone-to-phone-otg-flashing-and-slot-switching):

```sh
fastboot flash boot_b debug-boot.img
fastboot flash vendor_boot_b debug-vendor_boot.img
fastboot reboot
```

If those files are not at hand, the saved copies are in `/var/lib/tetris-kernel/6.1/` on the
phone's rootfs (`userdata`), which is never written by this script.

`init_boot_b` must stay the empty ramdisk from the 6.1 debug setup, because the bootloader
appends it to the `vendor_boot` ramdisk. `status` shows its ramdisk size and `use 7.3`
warns if it is large.

## Tested here

- The vendor dtb extractor returns exactly the `dtb` that `unpack_bootimg` extracted from
  the stock `vendor_boot.img` (header v4, page 4096).
- The built-in `boot.img` and `vendor_boot.img` packers produce byte-identical output to
  AOSP `mkbootimg` with the options from `mainline/test/build-boot73.sh`.
- `backup-6.1`, `status`, `use 7.3` and `use 6.1` were run against loop devices holding the
  stock images: the 6.1 guard, no-overwrite, magic checks, missing-backup refusal, size
  check, read-back verification and exact 6.1 restore all behaved as intended.
- The shim and the initramfs tools compile with clang for aarch64, and the permanent init
  patch applies cleanly and passes `sh -n`.
- The 7.3 `Image` (v7.3 + `mainline/apply-to-tree.sh`, `defconfig tetris.config`, clang,
  `ARCH=arm64 LLVM=1`) booted in QEMU `qemu-system-aarch64 -M virt -cpu cortex-a57 -m 512M`
  to `/init` in about 1.0 s and powered off cleanly, with no panic, oops, BUG or warning in
  `dmesg`. QEMU `virt` is not the phone, so this says nothing about the phone's display,
  storage or charging drivers.
- Building `modules.txt` alone failed modpost (`drm_display_helper` uses symbols from
  `cec.ko`) on a clean tree, so the script builds `cec.ko` first; a clean build then
  produced all 40 listed modules.
- Not yet booted on the phone.

## Boot picker

[`../boot-picker/`](../boot-picker/) adds an on-screen menu to the initramfs of both kernels.
`build-7.3` includes it; `install-bootmenu [--flash]` adds it to the saved images (and, with
`--flash`, to the running kernel's `vendor_boot_b`).
