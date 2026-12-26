# fork/exherbo/ — Exherbo Linux as a boot menu entry on mainline 7.3

Exherbo Linux (aarch64, glibc, systemd, `cave` / `paludis`) installed as a directory on
`userdata`, next to Arch Linux, and started from the initramfs boot menu
([`../boot-picker/`](../boot-picker/)) on the mainline 7.3 kernel. Arch Linux, slot a
(Nothing OS) and the boot partitions are not changed by the installer.

## Install

```sh
cd ~/cmf-phone1-arch && git pull && sudo bash fork/kernel-switch/tetris-kernel.sh install && sudo bash fork/exherbo/install.sh && sudo tetris-kernel install-bootmenu --force && sudo tetris-kernel install-bootmenu --force --flash
```

`--flash` writes the running kernel's `vendor_boot_b` only when `boot_b` + `vendor_boot_b`
hold that kernel's saved images; on 6.1 it updates the saved 6.1 `vendor_boot`, and the 7.3
menu is updated in the saved 7.3 image (or by `build-7.3`). Use `--force` so the saved
images are repacked even though they already contain the older boot picker.

Then reboot and pick **Exherbo Linux 7.3** in the boot menu.

## How it boots

- The Exherbo rootfs is the directory `/var/lib/tetris-exherbo/rootfs` on `userdata`.
  No loop image: it needs no loop device and no fixed size, it shares the free space of
  `userdata` with Arch, and it can be entered from Arch with `sudo tetris-exherbo-chroot`.
- **On 7.3:** choosing *Exherbo Linux 7.3* makes `tetris-bootpick` check the rootfs and write
  `exherbo` to `/tmp/tetris-root`. `boot_arch()` in the 7.3 initramfs then mounts `userdata`,
  bind-mounts the rootfs onto `/exroot`, moves `/dev`, `/proc`, `/sys` there and runs
  `switch_root /exroot /sbin/init`. No reboot. busybox `switch_root` only requires that the
  new root is on a different filesystem from the initramfs (a bind mount of a directory on
  ext4 is), and it was checked in a tmpfs initramfs under `unshare`: the bind mount became
  `/` and the init inside it was executed.
- **On 6.1:** choosing *Exherbo Linux 7.3* checks the rootfs and the saved 7.3 images, writes
  the one-shot marker `/var/lib/tetris-kernel/next-os` = `exherbo` (mounting `userdata`
  read-write just for that), writes the saved 7.3 images to `boot_b` + `vendor_boot_b`,
  clears NONRST_REG and the fastboot boot-mode bits of NONRST_REG2 and reboots. On the next
  7.3 boot, if the menu times out (or there is no display), Exherbo starts and the marker is
  removed. Pressing Power on **Arch Linux 7.3** boots Arch instead and removes the marker.
- If the rootfs is missing, the menu prints that Exherbo is not installed and continues with
  the running kernel (Arch 7.3 or 6.1).

The 7.3 initramfs only gets the Exherbo step when it is (re)built or repacked with the
updated `tetris-kernel` (`build-7.3` or `install-bootmenu --force`). `mainline/` is not
modified; the change is applied to the copy of `init` inside the initramfs.

## install.sh

| Option | Meaning |
|---|---|
| `--dir DIR` | Rootfs directory (default `/var/lib/tetris-exherbo/rootfs`; the boot menu only boots the default) |
| `--stage-url URL` | Stage tarball URL (default `https://stages.exherbo.org/aarch64-unknown-linux-gnueabi/exherbo-aarch64-unknown-linux-gnueabi-gcc-current.tar.xz`) |
| `--sync-modules-only` | Only copy the 7.3 modules and firmware into an existing rootfs (after a kernel rebuild) |
| `--uninstall` | Remove the rootfs directory and `/usr/local/bin/tetris-exherbo-chroot`; the cached download stays in `/var/lib/tetris-exherbo/cache` |

What it does:

1. Downloads the stage and checks it against the `.sha256sum` next to it (refuses without it).
2. Unpacks it into the rootfs with permissions, numeric owners and xattrs. An existing
   Exherbo rootfs is kept on re-run.
3. Copies `/usr/lib/modules/<7.3 release>` (`/var/lib/tetris-kernel/7.3/kver`) and
   `/usr/lib/firmware` from Arch.
4. Configures hostname `tetris-exherbo`, `/etc/hosts`, `resolv.conf` (systemd-resolved stub),
   and an `/etc/fstab` without a root entry or fsck (the stage default points at `/dev/ROOT`).
   Files that were edited inside Exherbo are kept on re-run.
5. Creates `alarm` with Arch's UID/GID and password hash (password `alarm` if the hash is not
   readable), adds it to `wheel`, allows `%wheel` in sudo, and copies
   `authorized_keys` for `alarm` and `root`.
6. USB network like Arch: `usb0` at 172.16.42.1 via systemd-networkd, DHCP on `wlan*`.
   Copies NetworkManager / wpa_supplicant / iwd profiles from Arch if present.
   Enables `sshd`, `systemd-networkd` and `systemd-resolved`.
7. Adds `*/* platforms: ~armv8 armv8?` to `/etc/paludis/options.conf` unless platforms are
   already set (backup: `options.conf.before-tetris`).
8. Installs `/usr/local/bin/tetris-exherbo-chroot`.

The stage already contains systemd, OpenSSH (`sshd`, key login only:
`PasswordAuthentication no`), systemd-networkd, systemd-resolved, sudo, bash, busybox and
cave/paludis with the arbor repository. It does **not** contain wpa_supplicant, iwd or
NetworkManager, so Wi-Fi needs those to be built with `cave` first; until then use SSH over
the USB cable (`ssh alarm@172.16.42.1`) or the console.
