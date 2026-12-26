# fork/boot-picker/ — on-screen kernel boot picker in the initramfs

A menu on the display at boot of the CMF Phone 1 (slot b) to choose what starts next,
without fastboot or a second phone:

| Entry | What it does |
|---|---|
| **Arch Linux 7.3** (Hyprland) | Writes the saved `/var/lib/tetris-kernel/7.3/{boot,vendor_boot}.img` to `boot_b` + `vendor_boot_b` and reboots. If 7.3 is already running, nothing is written. |
| **Arch Linux 6.1** (nothing-de) | Same with the saved 6.1 images. |
| **Exherbo Linux 7.3** | On 7.3: checks `/var/lib/tetris-exherbo/rootfs` on `userdata`, writes `exherbo` to `/tmp/tetris-root`, and the initramfs bind-mounts that directory and `switch_root`s into it (no reboot). On 6.1: checks the rootfs and the saved 7.3 images, writes the one-shot marker `/var/lib/tetris-kernel/next-os` = `exherbo`, writes the 7.3 images and reboots; the next 7.3 boot starts Exherbo if the menu times out. If Exherbo is not installed, it says so and continues with the running kernel. See [`../exherbo/`](../exherbo/). |
| **Fastboot Mode** | Clears NONRST_REG and reboots with `reboot-mode bootloader`. |

The running kernel is preselected and marked *running*. A 4 s countdown boots it if no key
is pressed. **Vol+ / Vol-** move the selection and stop the countdown, **Power** boots the
selection. If the display cannot be opened, the menu returns the running kernel at once.

**Nothing OS (slot a)** is not an entry. The repo has no verified way to change the active
A/B slot from Linux: `tetris-boot-success` only marks the current slot successful, and slot
switching is documented only as `fastboot --set-active=a`. Pick **Fastboot Mode** and run
`fastboot --set-active=a && fastboot reboot` from the other phone.

## Files

- `tetris-bootmenu.c` — the menu. Freestanding static aarch64 binary (raw syscalls, no libc),
  built with the same clang flags as `initramfs/tools`. Draws on `/dev/fb0` (simpledrm fbdev
  on 7.3); on 6.1 it tries DRM dumb buffers first, like `tetris-splash`. Puts the VT in
  `KD_GRAPHICS` so kernel messages do not paint over it. Reads `gpio-keys` and
  `mtk-pmic-keys`.
- `tetris-bootpick.sh` — installed as `/bin/tetris-bootpick`. Runs the menu and does the switch:
  mounts `userdata` read-only (`ro,noload`), checks the `ANDROID!` / `VNDRBOOT` headers and that
  each image fits its partition, makes `boot_b` / `vendor_boot_b` writable, writes both, reads
  them back, syncs, clears NONRST_REG (`mmio 0x1c00a020 0`) and the fastboot boot-mode bits of NONRST_REG2 (`0x1c00a024`, bits 0-3; the 7.3 shim sets them to 3, and a plain reboot leaves them, which sent the switch into fastboot) and reboots. If a write fails it
  puts the running kernel's saved images back; if that fails too it reboots to fastboot.
  Only `boot_b` and `vendor_boot_b` are written.
- `vbtool.py` — extracts and replaces the vendor ramdisk of a `vendor_boot` v3/v4 image,
  keeping the dtb, cmdline and ramdisk table.
- `tetris-font.h`, `gen-font.py` — bitmap font (JetBrains Mono Bold).
- `tests/run-tests.sh` — builds for x86_64 and aarch64 with `-Wall -Wextra -Werror`, tests the
  menu logic and countdown, renders the preview, and tests switching on simulated partitions.

## Install

`tetris-kernel build-7.3` puts the picker into the 7.3 initramfs, right before `boot_arch`
sets the `sd*` devices read-only.

For the saved images (6.1, and a 7.3 built earlier):

```sh
sudo tetris-kernel install-bootmenu          # repack the saved vendor_boot images
sudo tetris-kernel install-bootmenu --flash  # also write the running kernel's vendor_boot_b
```

The original saved `vendor_boot.img` is kept as `vendor_boot.img.before-bootmenu`.

On 6.1, a key pressed in the first 3 s of the initramfs still means "stay in the debug
initramfs", so wait until the menu is on screen before pressing a volume key.
