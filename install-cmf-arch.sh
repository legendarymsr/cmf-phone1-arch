#!/usr/bin/env bash
# install-cmf-arch.sh - install Arch Linux ARM (bonbon08/cmf-phone1-arch) on the
# CMF Phone 1 (tetris) from a Gentoo x86_64 laptop, starting from postmarketOS
# with U-Boot on the lk partition.
#
#   bash install-cmf-arch.sh              # everything, resumes where it stopped
#   bash install-cmf-arch.sh --build-only # only download + build on the PC (phone untouched)
#   bash install-cmf-arch.sh --flash-only # skip downloads/builds, go to the phone steps
#   bash install-cmf-arch.sh --stage2     # only the USB network + second stage (setup-phone.sh)
#   REPO_DIR=~/somewhere                  # where the repo lives (default ~/cmf-phone1-arch)
#   TIMEZONE=Europe/Stockholm             # time zone in the phone image (repo default: Europe/Berlin)
#   PHOSH=1                               # keep Phosh instead of the Nothing shell after stage 2
#
# Safe to re-run: finished downloads, builds and flash steps are skipped.
set -euo pipefail

REPO_URL=https://github.com/bonbon08/cmf-phone1-arch
REPO_DIR=${REPO_DIR:-$HOME/cmf-phone1-arch}
FW_NAME=Tetris_B4.1-260928-1140
TIMEZONE=${TIMEZONE:-Europe/Stockholm}

# ---- verified download URLs -------------------------------------------------
FW_BASE=https://github.com/spike0en/nothing_archive/releases/download/$FW_NAME
# clang-r487747c is no longer on AOSP's "main" branch; it is still on main-kernel-build-2023.
CLANG_URL=https://android.googlesource.com/platform/prebuilts/clang/host/linux-x86/+archive/refs/heads/main-kernel-build-2023/clang-r487747c.tar.gz
CLANG_SHA256=ddfaea5539c114b9e89a03b6544e280f800eb4a098225f9f026a4526061030a8
# https://os.archlinuxarm.org has a certificate for archlinuxarm.org only, so use plain http
# (the redirector sends you to a mirror).
ALARM_URL=http://os.archlinuxarm.org/os/ArchLinuxARM-aarch64-latest.tar.gz
ALARM_MIRROR=http://mirror.archlinuxarm.org/aarch64/extra
HALIUM_NAME=halium-luneos-16.0-20261017-1-halium_arm64
HALIUM_URL=https://github.com/webOS-ports/halium-images/releases/download/halium-luneos-20261005/$HALIUM_NAME.tar.bz2

MODE=all
case ${1:-} in
    --build-only) MODE=build ;;
    --flash-only) MODE=flash ;;
    --stage2)     MODE=stage2 ;;
    -h|--help)    sed -n '2,13p' "$0"; exit 0 ;;
    "") ;;
    *) echo "unknown option: $1 (see --help)"; exit 1 ;;
esac

# ---- helpers ----------------------------------------------------------------
if [[ -t 1 ]]; then B=$'\e[1m'; G=$'\e[32m'; Y=$'\e[33m'; R=$'\e[31m'; N=$'\e[0m'; else B=; G=; Y=; R=; N=; fi
say()  { printf '\n%s==> %s%s\n' "$B" "$*" "$N"; }
ok()   { printf '%s  ok%s  %s\n' "$G" "$N" "$*"; }
warn() { printf '%s  !!%s  %s\n' "$Y" "$N" "$*"; }
die()  { printf '\n%sERROR:%s %s\n' "$R" "$N" "$*" >&2; exit 1; }

ask() { local a; read -r -p "$1 [y/N] " a || true; [[ $a == [yY]* ]]; }
confirm_word() {
    local a
    read -r -p "$1 (type $2 to continue, anything else stops): " a || true
    [[ $a == "$2" ]] || die "stopped. Nothing more was written to the phone. Re-run to continue."
}
pause() { read -r -p "$1 [Enter] " _ || true; }

STATE=
mark()  { mkdir -p "$STATE"; touch "$STATE/$1"; }
done_() { [[ -e $STATE/$1 ]]; }

ROOT=()
as_root() { "${ROOT[@]}" "$@"; }

# ---- privilege helper: doas or sudo ----------------------------------------
[[ $EUID -ne 0 ]] || die "please run this as your normal user, not as root (it calls doas/sudo itself)."
if command -v doas >/dev/null; then ROOT=(doas)
elif command -v sudo >/dev/null; then ROOT=(sudo)
else die "neither doas nor sudo found"; fi

# ==============================================================================
say "1/9  Checking host tools"
# ==============================================================================
declare -A PKG=(
    [git]=dev-vcs/git [curl]=net-misc/curl [tar]=app-arch/tar [xz]=app-arch/xz-utils
    [7z]=app-arch/7zip [sha256sum]=sys-apps/coreutils [realpath]=sys-apps/coreutils
    [make]=sys-devel/make [gcc]=sys-devel/gcc [bc]=sys-devel/bc [bison]=sys-devel/bison
    [flex]=sys-devel/flex [perl]=dev-lang/perl [python3]=dev-lang/python
    [depmod]=sys-apps/kmod [pkg-config]=virtual/pkgconfig [bzip2]=app-arch/bzip2
    [lz4]=app-arch/lz4 [cpio]=app-arch/cpio [fsck.erofs]=sys-fs/erofs-utils
    [mkfs.ext4]=sys-fs/e2fsprogs [e2fsck]=sys-fs/e2fsprogs [resize2fs]=sys-fs/e2fsprogs
    [bsdtar]=app-arch/libarchive [fastboot]=dev-util/android-tools [adb]=dev-util/android-tools
    [img2simg]=dev-util/android-tools [ssh]=net-misc/openssh [scp]=net-misc/openssh
    [ssh-keygen]=net-misc/openssh [ip]=sys-apps/iproute2 [iptables]=net-firewall/iptables
    [ping]=net-misc/iputils [qemu-aarch64]=app-emulation/qemu
)
missing=()
for t in "${!PKG[@]}"; do command -v "$t" >/dev/null || missing+=("${PKG[$t]}  (for $t)"); done
# Gentoo's dev-util/android-tools only installs mkbootimg/unpack_bootimg with USE=python.
for t in mkbootimg unpack_bootimg; do
    command -v "$t" >/dev/null || missing+=("dev-util/android-tools  (for $t: needs USE=python)")
done
[[ -e /usr/include/openssl/opensslv.h ]] || missing+=("dev-libs/openssl  (kernel build needs its headers)")
[[ -e /usr/include/libelf.h ]] || missing+=("dev-libs/elfutils  (kernel build needs libelf.h)")
if (( ${#missing[@]} )); then
    warn "missing host tools. Install these Gentoo packages:"
    printf '%s\n' "${missing[@]}" | sort -u | sed 's/^/      /'
    echo
    echo "  mkbootimg/unpack_bootimg: add 'dev-util/android-tools python' to /etc/portage/package.use,"
    echo "  then: ${ROOT[*]} emerge -1 dev-util/android-tools"
    die "install the missing packages and re-run."
fi
ok "all command-line tools present"

if [[ $MODE != stage2 ]]; then
    binfmt_ok() { [[ -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ]] && grep -q '^enabled' /proc/sys/fs/binfmt_misc/qemu-aarch64; }
    if ! binfmt_ok; then
        warn "qemu-aarch64 binfmt is not registered (needed to install packages into the ARM rootfs)."
        if [[ -x /etc/init.d/qemu-binfmt ]] && ask "Start it now with '${ROOT[*]} rc-service qemu-binfmt start'?"; then
            as_root rc-service qemu-binfmt start || true
        elif ask "Register qemu-aarch64 binfmt now (temporary, until reboot)?"; then
            as_root sh -c 'mountpoint -q /proc/sys/fs/binfmt_misc || mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc
                Q=$(command -v qemu-aarch64); F=""; case $Q in *static) F=F;; esac
                printf ":qemu-aarch64:M::%b:%b:%s:%s\n" \
                  "\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\xb7\x00" \
                  "\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff" \
                  "$Q" "$F" > /proc/sys/fs/binfmt_misc/register' || true
        fi
        binfmt_ok || die "binfmt still missing. Build app-emulation/qemu with USE=\"static-user qemu_user_targets_aarch64\", then enable it: OpenRC '${ROOT[*]} rc-update add qemu-binfmt && ${ROOT[*]} rc-service qemu-binfmt start', systemd '${ROOT[*]} ln -s /usr/share/qemu/binfmt.d/qemu.conf /etc/binfmt.d/'."
    fi
    ok "qemu-aarch64 binfmt enabled"
fi

say "Asking for your ${ROOT[*]} password once"
as_root true || die "${ROOT[*]} failed"

# temporary helpers: a 'sudo' shim (-> doas) and an 'arch-chroot' fallback
TMPBIN=$(mktemp -d); trap 'rm -rf "$TMPBIN"' EXIT
if ! command -v sudo >/dev/null; then
    cat > "$TMPBIN/sudo" <<'EOF'
#!/bin/sh
# minimal sudo shim: runs the command through doas
while [ $# -gt 0 ]; do
    case $1 in
        -E) shift ;;
        -u) shift 2 ;;
        --) shift; break ;;
        -*) shift ;;
        *) break ;;
    esac
done
exec doas "$@"
EOF
    chmod +x "$TMPBIN/sudo"
fi
if ! command -v arch-chroot >/dev/null; then
    # sys-fs/arch-install-scripts is not in Gentoo's main tree or GURU; this small
    # replacement does what build-rootfs.sh needs (mount API fs, chroot, unmount).
    cat > "$TMPBIN/arch-chroot" <<'EOF'
#!/bin/bash
chroot_dir=$1; shift
[[ $chroot_dir == /* ]] || chroot_dir=$PWD/$chroot_dir
mountpoint -q "$chroot_dir" || mount --bind "$chroot_dir" "$chroot_dir"
trap 'umount -R "$chroot_dir" 2>/dev/null || true' EXIT
mount -t proc proc -o nosuid,noexec,nodev "$chroot_dir/proc"
mount -t sysfs sys -o nosuid,noexec,nodev,ro "$chroot_dir/sys"
mount --rbind /dev "$chroot_dir/dev" && mount --make-rslave "$chroot_dir/dev"
mount --rbind /run "$chroot_dir/run" && mount --make-rslave "$chroot_dir/run"
[[ -d $chroot_dir/etc ]] && cp -L /etc/resolv.conf "$chroot_dir/etc/resolv.conf" 2>/dev/null
chroot "$chroot_dir" "$@"
EOF
    chmod +x "$TMPBIN/arch-chroot"
    ok "arch-chroot not installed: using a small built-in replacement"
fi
export PATH="$TMPBIN:$PATH"

# ==============================================================================
say "2/9  Repository"
# ==============================================================================
if [[ -d $REPO_DIR/.git ]]; then
    ok "using existing $REPO_DIR"
else
    git clone "$REPO_URL" "$REPO_DIR"
fi
cd "$REPO_DIR"
STATE=$REPO_DIR/.install-cmf-state
WORK=$REPO_DIR/downloads/install-cmf
mkdir -p "$WORK" downloads/alarm firmware toolchain out
FW=$REPO_DIR/firmware/$FW_NAME/images
HALIUM=$REPO_DIR/downloads/halium/system.img

# download <url> <dest>: resumes partial downloads, skips complete ones
download() {
    local url=$1 dest=$2
    [[ -s $dest ]] && { ok "have $(basename "$dest")"; return; }
    echo "  downloading $(basename "$dest")"
    curl -fL --retry 3 -C - -o "$dest.part" "$url"
    mv "$dest.part" "$dest"
}

if [[ $MODE == all || $MODE == build ]]; then
# ==============================================================================
say "3/9  Downloading the external inputs"
# ==============================================================================
avail=$(df -Pk "$REPO_DIR" | awk 'NR==2{print int($4/1048576)}')
(( avail >= 40 )) || warn "only ${avail} GB free in $REPO_DIR; downloads + builds need roughly 40 GB."

# --- 1. stock Nothing OS B4.1 firmware (spike0en/nothing_archive) ---
need_fw=0
for i in boot dtbo init_boot vendor_boot vbmeta lk vendor vendor_dlkm preloader_raw; do
    [[ -f $FW/$i.img ]] || need_fw=1
done
if (( need_fw )); then
    for p in image-boot.7z image-firmware.7z image-logical.7z.001 image-logical.7z.002; do
        download "$FW_BASE/$FW_NAME-$p" "$WORK/$FW_NAME-$p"
    done
    mkdir -p "$FW"
    7z x -y -o"$FW" "$WORK/$FW_NAME-image-boot.7z" >/dev/null
    7z x -y -o"$FW" "$WORK/$FW_NAME-image-firmware.7z" >/dev/null
    7z x -y -o"$FW" "$WORK/$FW_NAME-image-logical.7z.001" >/dev/null
    rm -f "$FW/spike0en_nothing_archive.txt"
    curl -fsSL "$FW_BASE/$FW_NAME-hash.sha256" | tr -d '\r' | grep '\*\./' | sed 's#\*\./#*#' > "$WORK/fw.sha256"
    (cd "$FW" && sha256sum -c --quiet "$WORK/fw.sha256") || die "firmware checksum mismatch; delete $WORK/$FW_NAME-* and re-run"
    ok "firmware $FW_NAME extracted and checksums verified"
else
    ok "firmware already in firmware/$FW_NAME/images"
fi

# --- 2. Android clang r487747c ---
if [[ -x toolchain/clang-r487747c/bin/clang ]]; then
    ok "clang-r487747c already present"
else
    download "$CLANG_URL" "$WORK/clang-r487747c.tar.gz"
    echo "$CLANG_SHA256  $WORK/clang-r487747c.tar.gz" | sha256sum -c --quiet \
        || die "clang checksum mismatch; delete $WORK/clang-r487747c.tar.gz and re-run"
    mkdir -p toolchain/clang-r487747c
    tar -xzf "$WORK/clang-r487747c.tar.gz" -C toolchain/clang-r487747c
    ok "clang: $(toolchain/clang-r487747c/bin/clang --version | head -1)"
fi

# --- 3. Arch Linux ARM tarball + static busybox ---
download "$ALARM_URL" downloads/alarm/ArchLinuxARM-aarch64-latest.tar.gz
if [[ -x downloads/alarm/usr/bin/busybox ]]; then
    ok "busybox already present"
else
    # look up the current busybox package name + sha256 in the Arch Linux ARM extra repo db
    curl -fsSL "$ALARM_MIRROR/extra.db" -o "$WORK/extra.db"
    bbinfo=$(tar -xOf "$WORK/extra.db" --wildcards 'busybox-[0-9]*/desc' \
        | awk '/^%FILENAME%/{getline; f=$0} /^%SHA256SUM%/{getline; s=$0} END{print f, s}')
    read -r bbpkg bbsha <<< "$bbinfo"
    [[ -n $bbpkg ]] || die "could not find busybox in $ALARM_MIRROR/extra.db"
    download "$ALARM_MIRROR/$bbpkg" "$WORK/$bbpkg"
    echo "$bbsha  $WORK/$bbpkg" | sha256sum -c --quiet || die "busybox checksum mismatch"
    tar -xJf "$WORK/$bbpkg" -C downloads/alarm usr/bin/busybox
    ok "busybox: $bbpkg"
fi

# --- 4. LuneOS Halium 16 system.img ---
if [[ -s $HALIUM ]]; then
    ok "Halium system.img already present"
else
    download "$HALIUM_URL" "$WORK/$HALIUM_NAME.tar.bz2"
    mkdir -p "$(dirname "$HALIUM")"
    tar -xjf "$WORK/$HALIUM_NAME.tar.bz2" -C "$(dirname "$HALIUM")" system.img
    ok "Halium system.img unpacked"
fi

# --- stock-info: module load order lists, taken from the stock images ---
# build-debug-boot.sh reads these two files; they are not in the git repo.
S1=stock-info/unpacked/vendor_boot_vendor_ramdisk00.d/lib/modules/modules.load
S2=stock-info/vendor_dlkm/modules.load
if [[ -s $S1 && -s $S2 ]]; then
    ok "stock-info module lists already present"
else
    T=$(mktemp -d)
    unpack_bootimg --boot_img "$FW/vendor_boot.img" --out "$T" >/dev/null
    mkdir -p "$T/rd" "$(dirname "$S1")"
    lz4 -dc "$T/vendor_ramdisk00" | (cd "$T/rd" && cpio -idm --quiet lib/modules/modules.load)
    cp "$T/rd/lib/modules/modules.load" "$S1"
    mkdir -p "$T/vdlkm" stock-info/vendor_dlkm
    fsck.erofs --extract="$T/vdlkm" --no-preserve "$FW/vendor_dlkm.img" >/dev/null
    cp "$T/vdlkm/lib/modules/modules.load" "$S2"
    rm -rf "$T"
    ok "stock-info module lists created ($(wc -l < "$S1") + $(wc -l < "$S2") modules)"
fi

# ==============================================================================
say "4/9  Building kernel, boot images and rootfs (this takes a while)"
# ==============================================================================
if done_ fetch && [[ -d src/kernel-6.1 ]]; then ok "sources already fetched"
else scripts/fetch-sources.sh; mark fetch; fi

if done_ kernel && [[ -f out/kernel/arch/arm64/boot/Image ]]; then ok "kernel already built"
else scripts/build-kernel.sh all; mark kernel; fi

if done_ boot && [[ -f out/debug-boot.img && -f out/debug-vendor_boot.img && -f out/debug-init_boot.img ]]; then
    ok "boot images already built"
else scripts/build-debug-boot.sh; mark boot; fi

if done_ rootfs && [[ -f out/rootfs.simg ]]; then ok "rootfs already built"
else
    mountpoint -q out/rootfs-mnt 2>/dev/null && as_root umount -R out/rootfs-mnt || true
    as_root env PATH="$PATH" TIMEZONE="$TIMEZONE" PROFILE=phone scripts/build-rootfs.sh
    mark rootfs
fi
fi   # build part

if [[ $MODE == build ]]; then
    say "Build finished (--build-only). Images are in $REPO_DIR/out"
    exit 0
fi

# ---- fastboot helpers --------------------------------------------------------
fb_present() { fastboot devices 2>/dev/null | grep -q . || as_root fastboot devices 2>/dev/null | grep -q .; }
FB() { if fastboot devices 2>/dev/null | grep -q .; then fastboot "$@"; else as_root fastboot "$@"; fi; }
fb_getvar() { FB getvar "$1" 2>&1 | awk -v k="$1:" '$1==k{print $2; exit}' || true; }
wait_fastboot() {
    echo "$1"
    until fb_present; do sleep 2; done
    sleep 1
    ok "fastboot device: $(FB devices | awk 'NR==1{print $1}')"
}

if [[ $MODE != stage2 ]]; then
# ==============================================================================
say "5/9  Replace U-Boot with the stock bootloader (lk)"
# ==============================================================================
if done_ lk; then
    ok "stock lk already flashed earlier (delete $STATE/lk to do it again)"
else
    cat <<EOF
The phone currently runs U-Boot (from postmarketOS). Nothing's Android kernel needs
the stock MediaTek bootloader, so stock lk.img goes back first.

  1. Power the phone off and unplug USB.
  2. Power it on and hold Volume DOWN right after it vibrates (U-Boot fastboot).
  3. Plug in USB.
EOF
    pause "Press Enter when the phone is in U-Boot fastboot"
    wait_fastboot "Waiting for the phone in fastboot..."
    prod=$(fb_getvar product)
    echo "  fastboot product: ${prod:-unknown}"
    skip_lk=0
    if [[ $prod == k6878v1_64 ]]; then
        warn "This looks like the STOCK bootloader already (product k6878v1_64), not U-Boot."
        ask "Flash stock lk anyway?" || { skip_lk=1; mark lk; }
    fi
    if (( ! skip_lk )); then
        # The GPT has lk_a and lk_b. Ask U-Boot which names it knows; if it can't
        # answer, write both slots.
        targets=()
        for p in lk_a lk_b lk; do
            sz=$(fb_getvar "partition-size:$p")
            [[ -n $sz && $sz != 0* ]] && targets+=("$p")
        done
        (( ${#targets[@]} )) || targets=(lk_a lk_b)
        echo "  will flash $FW/lk.img to: ${targets[*]}"
        confirm_word "Flash stock lk now?" FLASH
        flashed=0
        for p in "${targets[@]}"; do
            if FB flash "$p" "$FW/lk.img"; then flashed=$((flashed+1)); else warn "flashing $p failed"; fi
        done
        (( flashed )) || die "could not flash lk. Check 'fastboot getvar all' for the partition names."
        mark lk
        FB reboot || true
        echo
        echo "Now boot the STOCK bootloader's fastboot:"
        echo "  power the phone off, then hold Power + Volume DOWN until the fastboot screen appears, plug in USB."
    fi
fi

# ==============================================================================
say "6/9  Flash Nothing OS B4.1, the Arch rootfs and our kernel"
# ==============================================================================
if done_ debug_b; then
    ok "phone already flashed earlier (delete $STATE/flash_stock, userdata, debug_b to redo)"
else
    wait_fastboot "Waiting for the phone in stock fastboot (Power + Volume DOWN)..."
    prod=$(fb_getvar product)
    [[ $prod == k6878v1_64 ]] || die "fastboot product is '${prod:-unknown}', expected k6878v1_64 (stock bootloader). Is U-Boot still on lk?"

    cat <<EOF

${R}WARNING${N}: the next steps ERASE ALL DATA on the phone (userdata + metadata).
Back up anything you need first.
Never lock the bootloader again while this system is installed.
EOF
    if ! done_ flash_stock; then
        confirm_word "Flash stock Nothing OS B4.1 to both slots (AVB off)?" ERASE
        scripts/flash-stock.sh "$FW"
        mark flash_stock
    else ok "flash-stock already done"; fi

    if ! done_ userdata; then
        fb_present || wait_fastboot "Waiting for fastboot..."
        confirm_word "Write the Arch rootfs to userdata?" ERASE
        FB flash userdata out/rootfs.simg
        mark userdata
    else ok "userdata already flashed"; fi

    echo "Flashing our kernel + initramfs to slot b and booting it..."
    scripts/flash-debug-b.sh
    mark debug_b
fi
fi   # flash part

# ==============================================================================
say "7/9  USB network to the phone (172.16.42.1)"
# ==============================================================================
echo "Waiting for the phone to boot Arch and show up as a USB network device."
echo "(The screen stays BLACK on this first boot. That is expected.)"
usbif=
for _ in $(seq 150); do
    for d in /sys/class/net/*; do
        drv=$(basename "$(readlink -f "$d/device/driver" 2>/dev/null)" 2>/dev/null || true)
        case $drv in cdc_ncm|rndis_host|cdc_ether) usbif=$(basename "$d"); break ;; esac
    done
    [[ -n $usbif ]] && break
    sleep 2
done
[[ -n $usbif ]] || die "no USB network device from the phone found. Check the cable; 'ip link' should show a new usb/enpXsY interface."
ok "phone USB network interface: $usbif"

# NetworkManager would wipe a manual address; tell it to leave this interface alone.
if command -v nmcli >/dev/null && nmcli -t general status >/dev/null 2>&1; then
    as_root nmcli device set "$usbif" managed no || true
fi
as_root ip link set "$usbif" up
if ! ip -4 addr show dev "$usbif" | grep -q '172\.16\.42\.2/'; then
    as_root ip addr add 172.16.42.2/24 dev "$usbif"
fi
for _ in $(seq 60); do ping -c1 -W2 172.16.42.1 >/dev/null 2>&1 && break; sleep 2; done
ping -c1 -W2 172.16.42.1 >/dev/null 2>&1 || die "phone does not answer at 172.16.42.1 yet. Wait a minute and re-run with --stage2."
ok "phone answers at 172.16.42.1"

# ==============================================================================
say "8/9  Share the laptop's internet with the phone"
# ==============================================================================
as_root scripts/host-nat.sh up || warn "NAT setup failed; the phone needs internet for the next step (or use WLAN on the phone)."
if scripts/phone-ssh.sh 'timeout 15 curl -fsS -o /dev/null https://archlinuxarm.org && echo online' 2>/dev/null | grep -q online; then
    ok "phone is online"
else
    warn "could not confirm internet on the phone. If the second stage fails downloading, fix NAT and re-run with --stage2."
fi

# ==============================================================================
say "9/9  Second stage: Halium, libhybris, wlroots (compiled on the phone)"
# ==============================================================================
[[ -s $HALIUM ]] || die "missing $HALIUM (run without --stage2 once to download it)"
if done_ stage2; then
    ok "second stage already done (delete $STATE/stage2 to run it again)"
else
    echo "This compiles on the phone and takes a long time."
    if [[ ${PHOSH:-} == 1 ]] || ask "Keep Phosh as the shell (otherwise the Nothing shell is installed)?"; then
        PHOSH=1 scripts/setup-phone.sh "$HALIUM"
    else
        scripts/setup-phone.sh "$HALIUM"
    fi
    mark stage2
fi

cat <<EOF

${G}Done.${N} The phone reboots into the GPU shell.
Login: user alarm, password alarm. Change it (passwd) because SSH is on.
Slot a still has Nothing OS: in fastboot, 'fastboot --set-active=a && fastboot reboot' boots it.
To undo NAT later:  ${ROOT[*]} scripts/host-nat.sh down
EOF
