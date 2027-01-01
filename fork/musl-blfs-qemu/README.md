# Minimal musl LFS in QEMU (Arch 7.3 on CMF Phone 1)

Build and boot a small **musl** Linux From Scratch system inside an aarch64 QEMU VM on the CMF Phone 1 Arch Linux 7.3 boot (Dimensity 7300 / `nothing-tetris`).

The default image is intentionally small so the build finishes sooner under TCG. The phone has no `/dev/kvm` (the kernel logs `kvm: HYP mode not available`), so the VM is emulated.

## One-line install

```sh
curl -fsSL https://raw.githubusercontent.com/legendarymsr/cmf-phone1-arch/main/fork/musl-blfs-qemu/install.sh | sh
```

Existing files are backed up with a timestamp suffix. An existing `blfs.conf` is never overwritten; the new default is saved as `blfs.conf.default`.

## Quickstart

```sh
musl-blfs-vm deps
musl-blfs-vm all
musl-blfs-vm run
```

`all` runs `init`, `start`, `build`, `extract-kernel` and `stop`. The separate commands still work:

```sh
musl-blfs-vm init
musl-blfs-vm start
musl-blfs-vm build
musl-blfs-vm extract-kernel
musl-blfs-vm stop
musl-blfs-vm run
```

If the build stops, run `musl-blfs-vm resume`. Finished steps are listed in `/mnt/lfs/sources/.state` and skipped. Each step logs to `/mnt/lfs/sources/.logs/<step>.log`.

## What the default build contains

Alpine's aarch64 gcc is already a musl compiler, so there is **no cross toolchain and no temporary-tools pass**, and the target does not build gcc or binutils. Packages are compiled with Alpine gcc using `$LFS` as the sysroot.

Default steps:

1. Partition the second disk and create the merged `/usr` layout.
2. Download sources.
3. Create the `lfs-cc` sysroot wrapper and check that it links against the musl in `$LFS`.
4. Linux 7.3.11 headers.
5. musl 1.2.6.
6. BusyBox 1.38.0: shell, core utilities, `init`, `getty`, `ip`, `udhcpc`.
7. Dropbear 2026.95 for SSH.
8. Base config: BusyBox init, DHCP with `udhcpc`, Dropbear, Tokyo Night console colours and prompt. Root password is `musl`, and the VM SSH key is installed for root.
9. Linux 7.3.11 from `tinyconfig`, with virtio block/net, PL011 serial, ext4, devtmpfs, PSCI and the PL031 RTC built in. No modules, no initramfs.
10. Strip, then a small sanity check.

Optional, off by default in `blfs.conf`:

- `WITH_BASH=1`
- `BLFS_PACKAGES` may list `curl`, `wget`, `git`, `nano`, `iw`, `wpa_supplicant`, `ca-certificates`
- `WITH_X11=1` for X libraries and dwm/st/dmenu

The optional packages were not part of the boot test.

The kernel build and booting the finished system are still being verified.

## Subcommands

| Command | Description |
|---|---|
| `musl-blfs-vm deps` | Install `qemu-system-aarch64 qemu-img openssh curl libisoburn zstd` with pacman, and fetch aarch64 UEFI firmware (`QEMU_EFI.fd`) because Arch Linux ARM has no edk2 package |
| `musl-blfs-vm init` | Download the Alpine aarch64 cloud image, create the disks and the NoCloud seed ISO |
| `musl-blfs-vm start` | Boot the Alpine build VM, wait for SSH, install the small host toolchain |
| `musl-blfs-vm stop` | Shut down the build VM |
| `musl-blfs-vm status` | Show VM state, TCG/KVM, disk sizes and checkpoints |
| `musl-blfs-vm ssh [cmd]` | SSH into the build VM |
| `musl-blfs-vm console` | Tail the build VM serial log |
| `musl-blfs-vm build [--bg]` | Sync the build script and config, then build or resume. `--until <step>` stops after a step |
| `musl-blfs-vm resume [--bg]` | Same as `build` |
| `musl-blfs-vm logs` | Tail the build log inside the VM |
| `musl-blfs-vm extract-kernel` | Copy `/mnt/lfs/boot/Image` to the host |
| `musl-blfs-vm run` | Boot the finished system with `-kernel`. Serial console, `Ctrl-A X` quits. SSH is forwarded to `127.0.0.1:2223` |
| `musl-blfs-vm all` | `init`, `start`, `build`, `extract-kernel`, `stop` |

## Configuration

Edit `~/.local/share/musl-blfs-qemu/blfs.conf`.

Host overrides go in `~/.local/state/musl-blfs-qemu/config.env`, which is never overwritten:

```sh
VM_CPUS=4          # default: half of host nproc (minimum 1)
BUILD_JOBS=4       # default: half of host nproc (minimum 1)
VM_RAM=2048        # MiB
BLFS_DISK_SIZE=6G
TCG_CPU=max,pauth-impdef=on
```

## Time, storage and caveats

- **TCG**: On the CMF Phone 1 the kernel reports `kvm: HYP mode not available` and `/dev/kvm` is absent, so QEMU uses multi-threaded TCG. The TCG CPU is `-cpu max,pauth-impdef=on`. `max` was kept because it is the usual choice for a modern guest and `pauth-impdef=on` is required for pointer authentication on `max`. A cortex-a57 vs max compile benchmark was not run, so this is not a measured speed win.
- **Half load**: `VM_CPUS` and `BUILD_JOBS` default to half of `nproc`.
- **Disk cache**: build and target disks use `cache=unsafe`. That is faster, but a host crash can lose recent writes. Checkpoints still let a stopped build resume.
- **Measured on an x86_64 box**, emulating aarch64 with TCG, 4 vCPUs, half of 8 cores: linux headers 329s, musl 361s, BusyBox 675s, Dropbear 267s. The kernel is the long step. These are x86-hosted TCG times, not phone times. The phone is aarch64, but TCG still translates guest code, so expect the same order of magnitude, not native speed.
- **Storage**: keep about 6–8 GB free. The Alpine image is about 210 MB, the build-host overlay stays well under 1 GB for the smaller package set, and the target disk is a sparse 6G qcow2. The finished root filesystem is small; most of the target disk use during the build is the kernel source tree.
- **Old blfs.conf**: if you installed the earlier, larger version, your saved `blfs.conf` still lists the old packages. Compare it with `blfs.conf.default` if you want the minimal default.
