#!/bin/sh
# One-line installer for musl-blfs-qemu on Arch Linux (CMF Phone 1 / aarch64)
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/legendarymsr/cmf-phone1-arch/main/fork/musl-blfs-qemu/install.sh | sh
set -eu

REPO_RAW="${MUSL_BLFS_RAW:-https://raw.githubusercontent.com/legendarymsr/cmf-phone1-arch/main/fork/musl-blfs-qemu}"
INSTALL_DIR="${MUSL_BLFS_DIR:-$HOME/.local/share/musl-blfs-qemu}"
BIN_DIR="${MUSL_BLFS_BIN:-$HOME/.local/bin}"

mkdir -p "$INSTALL_DIR" "$BIN_DIR"

backup_if_exists() {
  if [ -e "$1" ] && [ ! -L "$1" ]; then
    cp -a "$1" "$1.bak.$(date +%s)"
  fi
}

fetch_file() {
  name="$1"
  dest="$2"
  mode="$3"
  tmp="${dest}.tmp.$$"
  curl -fsSL "$REPO_RAW/$name" -o "$tmp"
  chmod "$mode" "$tmp"
  backup_if_exists "$dest"
  mv "$tmp" "$dest"
}

echo "[musl-blfs-qemu] Installing to $INSTALL_DIR ..."
fetch_file "musl-blfs-vm" "$INSTALL_DIR/musl-blfs-vm" 0755
fetch_file "build-musl-blfs.sh" "$INSTALL_DIR/build-musl-blfs.sh" 0755
if [ -e "$INSTALL_DIR/blfs.conf" ]; then
  echo "[musl-blfs-qemu] Keeping existing $INSTALL_DIR/blfs.conf (downloading fresh default as blfs.conf.default)"
  fetch_file "blfs.conf" "$INSTALL_DIR/blfs.conf.default" 0644
else
  fetch_file "blfs.conf" "$INSTALL_DIR/blfs.conf" 0644
fi

if [ -e "$BIN_DIR/musl-blfs-vm" ] && [ ! -L "$BIN_DIR/musl-blfs-vm" ]; then
  backup_if_exists "$BIN_DIR/musl-blfs-vm"
fi
ln -sfn "$INSTALL_DIR/musl-blfs-vm" "$BIN_DIR/musl-blfs-vm"

echo ""
echo "[musl-blfs-qemu] Installed!"
case ":$PATH:" in
  *":$BIN_DIR:"*) ;;
  *) echo "Note: add $BIN_DIR to your PATH (e.g. export PATH=\"$BIN_DIR:\$PATH\")" ;;
esac
echo ""
echo "Next steps:"
echo "  1. musl-blfs-vm deps            # install qemu-system-aarch64 via pacman + fetch aarch64 UEFI firmware"
echo "  2. musl-blfs-vm init            # download Alpine aarch64 cloud image & create disks"
echo "  3. musl-blfs-vm start           # boot build VM & unattended-provision toolchain"
echo "  4. musl-blfs-vm build           # run checkpointed musl LFS + BLFS + kernel build"
echo "  5. musl-blfs-vm extract-kernel  # copy built /boot/Image to host"
echo "  6. musl-blfs-vm run             # boot your finished musl BLFS VM"
