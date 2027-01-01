# musl BLFS in QEMU (Arch 7.3 on CMF Phone 1)

Build and boot a self-hosting **musl-based LFS + BLFS** system inside an aarch64 QEMU VM running on your CMF Phone 1's Arch Linux 7.3 boot (Dimensity 7300 / `nothing-tetris`).

## One-line install

```sh
curl -fsSL https://raw.githubusercontent.com/legendarymsr/cmf-phone1-arch/main/fork/musl-blfs-qemu/install.sh | sh
```

Existing files are backed up with a timestamp suffix (and an existing `blfs.conf` is never overwritten).

## Quickstart

```sh
# 1. Install QEMU + UEFI firmware + ISO tool on Arch
musl-blfs-vm deps

# 2. Download Alpine 3.25.1 aarch64 cloud image (SHA-512 verified) & create qcow2 disks
musl-blfs-vm init

# 3. Boot the Alpine build host & unattended-provision the build toolchain
musl-blfs-vm start

# 4. Run the checkpointed musl LFS + BLFS + aarch64 kernel build
#    (uses half of host nproc by default; add --bg to run detached)
musl-blfs-vm build

# 5. Extract the built aarch64 kernel (/boot/Image) and stop the build VM
musl-blfs-vm extract-kernel
musl-blfs-vm stop

# 6. Direct-boot your finished musl BLFS system in QEMU
musl-blfs-vm run
```

If the build is interrupted or you stop the VM overnight, simply run `musl-blfs-vm resume` — every completed step is recorded in `/mnt/lfs/sources/.state` and skipped automatically, with per-step logs in `/mnt/lfs/sources/.logs/`.

## How it works

1. **Host controller (`musl-blfs-vm`)**:
   - Auto-detects `/dev/kvm` on aarch64 (`-accel kvm -cpu host`).
   - Falls back to multi-threaded TCG (`-accel tcg,thread=multi -cpu cortex-a57`) when KVM is unavailable.
   - Boots the official **Alpine 3.25.1 aarch64 cloud-init** image under UEFI (edk2 `QEMU_EFI.fd`, fetched by `deps` since Arch Linux ARM has no edk2 package) with a NoCloud `cidata.iso` seed that installs the build toolchain and enables key-only root SSH on `127.0.0.1:2222`.
   - Attaches a second qcow2 disk (`/dev/vdb`, default `16G`) as the dedicated musl LFS + BLFS target.
2. **Inside the VM (`build-musl-blfs.sh` + `blfs.conf`)**:
   - **Phase 1–2 (MLFS cross-toolchain & temporary tools)**: builds an `aarch64-lfs-linux-musl` cross toolchain (`binutils`, `gcc`, `linux-headers`, `musl 1.2.6`, `libstdc++`) and temporary tools into `/mnt/lfs`.
   - **Phase 3 (chroot native musl LFS)**: chroots into `/mnt/lfs` and builds the native self-hosting musl LFS system (`musl`, `binutils`, `gcc`, `coreutils`, `bash`, `openssl`, `python3`, `util-linux`, `e2fsprogs`, `iproute2`, `shadow`, `sysvinit`, etc.).
   - **Phase 4 (BLFS)**: builds the package list from `blfs.conf` (default: `ca-certificates`, `curl`, `wget`, `openssh`, `git`, `opendoas`, `dhcpcd`, `libnl`, `iw`, `wpa_supplicant`, `nano`; optional `htop`, `tmux`, and `WITH_X11=1` for minimal X11 + suckless `dwm`/`st`/`dmenu`).
   - **Phase 5 (config & kernel)**: writes minimal SysV init scripts with Tokyo Night VT console palette & prompt, installs your VM SSH public key, and compiles an aarch64 **Linux 7.3.11** `virt` kernel with `virtio-blk`/`virtio-net`/`ext4`/`pl011` built in so `musl-blfs-vm run` boots directly with `-kernel` and no initramfs.

## Subcommands

| Command | Description |
|---|---|
| `musl-blfs-vm deps` | Install `qemu-system-aarch64`, `qemu-img`, `openssh`, `curl`, `libisoburn`, `zstd` via `pacman` (Arch Linux ARM names) and fetch aarch64 UEFI firmware |
| `musl-blfs-vm init` | Download Alpine aarch64 cloud image, create `build-host.qcow2` (8G) & `blfs-target.qcow2` (16G), generate SSH key & `cidata.iso` |
| `musl-blfs-vm start` | Boot the Alpine build VM and wait for SSH + first-boot cloud-init provisioning |
| `musl-blfs-vm stop` | Gracefully shut down the build VM |
| `musl-blfs-vm status` | Show running state, KVM/TCG mode, disk usage, and checkpoint progress |
| `musl-blfs-vm ssh [cmd]` | Open an SSH shell into the build VM (or run a command) |
| `musl-blfs-vm console` | Tail `serial.log` |
| `musl-blfs-vm build [--bg]` | Sync `build-musl-blfs.sh` + `blfs.conf` and start the build (supports `--until <step>`) |
| `musl-blfs-vm resume [--bg]` | Resume from the last completed checkpoint |
| `musl-blfs-vm logs` | Tail the live build log inside the VM |
| `musl-blfs-vm extract-kernel` | Copy `/mnt/lfs/boot/Image` out to `~/.local/state/musl-blfs-qemu/boot/Image` |
| `musl-blfs-vm run` | Direct-boot the finished musl BLFS system (`Ctrl-A X` exits QEMU; SSH on `127.0.0.1:2223`, default root password `musl`) |

## Configuration

- **Package & target settings**: edit `~/.local/share/musl-blfs-qemu/blfs.conf` (e.g. trim `BLFS_PACKAGES`, toggle `WITH_X11=1`, change `TARGET_HOSTNAME`, `TARGET_TZ`, or `TOKYO_NIGHT`).
- **VM & host settings**: create `~/.local/state/musl-blfs-qemu/config.env` (never overwritten):

```sh
VM_CPUS=4          # default: half of host nproc (min 1)
BUILD_JOBS=4       # default: half of host nproc (min 1)
VM_RAM=2048        # MiB
BLFS_DISK_SIZE=16G # target musl BLFS qcow2 size
SSH_PORT=2222
RUN_SSH_PORT=2223
```

## Time, Storage & Caveats on CMF Phone 1

- **Half-load default**: Both `VM_CPUS` and `BUILD_JOBS` default to `nproc / 2` (4 cores on the Dimensity 7300's 8-core CPU) so the phone doesn't peg all cores and overheat overnight.
- **KVM vs TCG (important)**: MediaTek SoCs commonly boot the kernel in EL1 without hypervisor EL2 exposed, meaning `/dev/kvm` is typically **not** available on the CMF Phone 1. `musl-blfs-vm` automatically falls back to multi-threaded TCG (`cortex-a57`).
  - **With KVM** (if EL2/KVM is ever available): full MLFS + BLFS + kernel build takes roughly **3–6 hours** at half-nproc.
  - **With TCG** (expected on Dimensity 7300): TCG is ~10–15x slower than native/KVM. A full 3-pass GCC + Python + Perl + OpenSSL + Linux kernel build will take **multiple overnight sessions (roughly 24–48+ hours total)**. Every step is checkpointed so you can `stop` and `resume` whenever you want, or run `musl-blfs-vm build --until 06-musl-cross` to test stages incrementally.
- **Storage**: Keep at least **12–16 GB free** on the phone's storage (`~210 MB` Alpine base image, `~1.5 GB` build-host overlay with toolchain, `~1.5 GB` downloaded source tarballs, and `~6–10 GB` peak during GCC/kernel builds inside the `16G` sparse `blfs-target.qcow2`).
- **Wireless tools in QEMU**: `iw` and `wpa_supplicant` are included in `blfs.conf` so the image is useful if later exported to real hardware, though QEMU's virtual NIC uses Ethernet (`dhcpcd` on `eth0`). Remove `libnl iw wpa_supplicant` from `blfs.conf` if you only want a pure VM image.
