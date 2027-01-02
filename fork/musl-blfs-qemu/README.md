# Minimal musl LFS, built natively, booted in QEMU (Arch on CMF Phone 1)

Build a small **musl** Linux From Scratch system directly on the host, then boot it with `qemu-system-aarch64`. There is **no build VM**: QEMU is only used to boot the finished system.

The earlier flow built inside an emulated Alpine VM. The CMF Phone 1 has no `/dev/kvm` (`kvm: HYP mode not available`), so that VM ran under TCG and took hours. The native build compiles at host speed.

## One-line install

```sh
curl -fsSL https://raw.githubusercontent.com/legendarymsr/cmf-phone1-arch/main/fork/musl-blfs-qemu/install.sh | sh
```

Existing files are backed up with a timestamp suffix. An existing `blfs.conf` is never overwritten; the new default is saved as `blfs.conf.default`.

## Quickstart

```sh
musl-blfs-vm all
musl-blfs-vm run
```

`all` does:

1. Stops the old Alpine build VM if it is still running (gracefully, and only if the PID really is `qemu-system-aarch64`). Its disks are kept.
2. `deps`: installs build tools with pacman.
3. A checkpointed native build into a sysroot under the work dir (`~/.local/state/musl-blfs-qemu/native/sysroot`).
4. Creates an ext4 image `musl-blfs.img` with `mkfs.ext4 -d` under `fakeroot`, so files are owned by root. No sudo is needed for the build itself.

`run` boots the image with `-M virt -kernel` (no UEFI), serial console on stdio, and SSH forwarded to `127.0.0.1:2223`. It uses KVM if `/dev/kvm` exists, otherwise TCG, which is fine for booting. Log in as `root` with password `musl`, or with the key `~/.local/state/musl-blfs-qemu/id_ed25519`. Quit with `Ctrl-A X`.

```sh
ssh -p 2223 -i ~/.local/state/musl-blfs-qemu/id_ed25519 root@127.0.0.1
```

If the build stops, run `musl-blfs-vm build` (or `resume`). Finished steps are listed in `native/sources/.state` and skipped. Each step logs to `native/sources/.logs/<step>.log`. `build --until <step>` stops after a step.

## Toolchain

The host architecture is detected automatically:

- **aarch64 host (the phone):** the prebuilt, statically linked `aarch64-linux-musl-native` toolchain from https://musl.cc is downloaded into `native/toolchain/`. The kernel is built with the host gcc.
- **Other hosts (for example x86_64):** the prebuilt `aarch64-linux-musl` cross toolchain from https://musl.cc is downloaded into `native/toolchain/`, and the kernel is built with `ARCH=arm64 CROSS_COMPILE=aarch64-linux-musl-`.
- `MUSL_CC=/path/to/compiler` overrides the compiler.

## What the default build contains

1. Merged `/usr` layout.
2. Download sources.
3. Create the `lfs-cc` sysroot wrapper and the musl compiler.
4. Linux 7.3.11 headers.
5. musl 1.2.6.
6. BusyBox 1.38.0: shell, core utilities, `init`, `getty`, `ip`, `udhcpc`.
7. Dropbear 2026.95 for SSH.
8. Base config: BusyBox init, DHCP with `udhcpc`, Dropbear, Tokyo Night console colours and prompt. Root password is `musl`, and the work dir SSH key is installed for root.
9. Linux 7.3.11 from `tinyconfig`, with virtio block/net, PL011 serial, ext4, devtmpfs, PSCI and the PL031 RTC built in. No modules, no initramfs.
10. Strip, then a sanity check.

The root filesystem is the whole image (`root=/dev/vda`), with no partition table.

## Optional packages

Off by default in `blfs.conf`:

- `WITH_BASH=1`
- `BLFS_PACKAGES` may list `curl`, `wget`, `git`, `nano`, `iw`, `wpa_supplicant`, `ca-certificates`, `fastfetch`
- `WITH_X11=1` for X libraries and dwm/st/dmenu

These optional steps are carried over from the VM build and have **not been tested** with the native build. They may fail, especially when cross compiling from x86_64. The default minimal build is the tested one.

### fastfetch

Add `fastfetch` to `BLFS_PACKAGES` in `blfs.conf`, for example:

```sh
sed -i 's/^BLFS_PACKAGES="\(.*\)"/BLFS_PACKAGES="\1 fastfetch"/' ~/.local/share/musl-blfs-qemu/blfs.conf
```

It builds fastfetch 2.66.1 with cmake and a cross toolchain file. 2.66.1 is used instead of the SLFS 2.73.1 because 2.67 and later need a C23 compiler, and the musl.cc toolchain is GCC 11. Optional dependencies are disabled. cmake is installed by `deps`.

`/etc/xdg/fastfetch/config.jsonc` sets Tokyo Night colours (keys `#7aa2f7`, title `#bb9af7`) and a short module list. `/etc/profile` runs fastfetch on interactive logins, on the serial console and over SSH.

## Commands

| Command | Description |
|---|---|
| `musl-blfs-vm all` | deps, native build, ext4 image. Stops an old build VM first |
| `musl-blfs-vm deps` | Install `base-devel bc flex bison cpio perl openssl curl xz bzip2 e2fsprogs fakeroot rsync qemu-system-aarch64 openssh` with pacman |
| `musl-blfs-vm build` / `resume` | Native checkpointed build, then the image |
| `musl-blfs-vm image` | Recreate the ext4 image from the sysroot. If the existing image is smaller than the target size, grow it instead (keeps files already on it) |
| `musl-blfs-vm run` | Boot the finished system |
| `musl-blfs-vm status` | Show checkpoints, image and old VM state |
| `musl-blfs-vm stop` | Stop the old Alpine build VM |
| `musl-blfs-vm clean` | Delete the native sysroot, sources and image after asking. Never touches old VM disks |
| `musl-blfs-vm vm <cmd>` | Old VM build flow: `init`, `start`, `build`, `extract-kernel`, `stop`, `status`, `ssh`, `console`, `logs`, `run`, `all` |

## Configuration

Edit `~/.local/share/musl-blfs-qemu/blfs.conf`.

Host overrides go in `~/.local/state/musl-blfs-qemu/config.env`, which is never overwritten:

```sh
BUILD_JOBS=4       # default: half of host nproc (minimum 1)
VM_CPUS=4          # vCPUs for booting, default half of host nproc
VM_RAM=2048        # MiB, for booting
RUN_SSH_PORT=2223
```

## Measured on an x86_64 box (cross compiling to aarch64, 4 jobs of 8 cores)

Full `all` from scratch with the cross toolchain already downloaded: about 5 min 49 s. Sources 5 s, headers 8 s, musl 12 s, BusyBox 25 s, Dropbear 11 s, kernel 287 s. Booting under TCG reached the login prompt in a few seconds, and Dropbear answered on port 2223.

The native aarch64 path uses the same musl.cc toolchain layout as the tested x86_64 cross path (native build of the toolchain itself), but has not been run end to end on aarch64 hardware yet.

Old VM disks from the earlier flow (`build-host.qcow2`, `blfs-target.qcow2`) are left in place. Delete them yourself if you want the space back.

## Image size

The ext4 image is created sparse: it is sized for the built system plus `IMAGE_FREE_MB` MiB of free space (default `2048`, about 2 GiB free), but the free part takes no real disk space on the host. Set `IMAGE_SIZE` (for example `4G`) in `blfs.conf` to pick a fixed total size instead.

If you already have a smaller image (older builds sized it tightly), stop the VM and run `musl-blfs-vm image`. It grows the image in place with `truncate`, `e2fsck -fy` and `resize2fs`, so anything you installed or saved inside the guest stays. `build` and `all` still recreate the image from the sysroot at the target size.

## Optional X11 desktop (dwm, st, dmenu)

Set `WITH_X11=1` in `blfs.conf` and rebuild. This builds the X.Org server (modesetting driver on virtio-gpu), xinit/startx, JetBrains Mono, and suckless `dwm`, `st` and `dmenu` with Tokyo Night colours. It stays off by default.

`musl-blfs-vm run` then opens a graphical QEMU window (gtk, or sdl) with virtio-gpu, a virtio keyboard and a virtio tablet. The serial console stays on stdio. Use `musl-blfs-vm run --no-gui` for serial only, or set `QEMU_DISPLAY` (for example `vnc=127.0.0.1:1`).

Log in on the serial console as `root` (password `musl`) and run `startx`. `~/.xinitrc` starts dwm on a Tokyo Night background.

Keys (Mod is Alt):

- `Alt+Shift+Return`: open st
- `Alt+p`: open dmenu
- `Alt+Shift+q`: quit dwm (ends the X session)
- `Alt+Shift+b`: open Dillo (when `dillo` is in `BLFS_PACKAGES`)
- `Alt+Shift+k`: show or hide the on-screen keyboard
- `Ctrl+Shift+PageUp` / `Ctrl+Shift+PageDown`: zoom st in and out

### Dillo

Add `dillo` to `BLFS_PACKAGES` together with `WITH_X11=1`. This builds FLTK 1.3.11 and Dillo 3.3.0 with TLS via OpenSSL, plus CA certificates, libpng and libjpeg-turbo. Dillo uses Tokyo Night colours and JetBrains Mono. Without `WITH_X11=1` the Dillo step is skipped with a warning.

### Touch and portrait screens

With `WITH_X11=1` the desktop also builds svkbd (suckless on-screen keyboard) and xdotool.

- `~/.xinitrc` starts `svkbd -d`, docked at the bottom. The layout has Esc, Tab, Ctrl, Alt, Super, Shift and the arrow keys.
- Tap the `[kb]` button at the right of the dwm bar, or the status text, to show or hide the keyboard. Tap the window title to open dmenu. Tag clicks are unchanged.
- dwm, dmenu and st use larger fonts, the dwm bar is taller, and dmenu opens as a list (`-l 10`).
- On a portrait screen, st starts with a smaller font so a half-width tile still has about 60 columns or more (about 13 px at 1080 wide). Landscape keeps the 16 px default.
- If fastfetch runs at login and the terminal is narrower than 90 columns, the logo is drawn above the info (`--logo-position top`) so it does not wrap.
- fastfetch shows `Init System` (BusyBox init), `Libc` (musl version) and `Session` (`TTY`, `SSH`, or `dwm-6.5 (X11)` inside st).

Portrait QEMU window, for a phone screen:

```sh
GUI_RES=1080x2400 QEMU_FULLSCREEN=1 musl-blfs-vm run
```

`GUI_RES` sets the virtio-gpu resolution (`xres`/`yres`). `QEMU_FULLSCREEN=1` opens the gtk or sdl window full-screen. Both can also be set in `blfs.conf`. Touch on the phone reaches the guest through the virtio tablet, which sends absolute pointer positions, so a tap is a click.

### Controlling the desktop over SSH

`/etc/profile` sets `DISPLAY=:0` and `XAUTHORITY=/root/.Xauthority` when `DISPLAY` is empty and `/tmp/.X11-unix/X0` exists. `startx` writes `/root/.Xauthority` for root. A login over SSH can then drive the desktop, for example:

```sh
xdotool key alt+shift+Return
```

Commands run by `ssh host command` are not login shells, so they do not read `/etc/profile`. Use an interactive SSH login, or export `DISPLAY=:0` yourself.
