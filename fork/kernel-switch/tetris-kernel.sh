#!/usr/bin/env bash
# tetris-kernel: build, back up and switch between the 6.1 (vendor) kernel and mainline 7.3
# directly from Arch Linux on the CMF Phone 1 (slot b). No laptop, no USB fastboot.
#
#   tetris-kernel install                 install to /usr/local/bin/tetris-kernel
#   tetris-kernel status                  running kernel, saved images, what boot_b holds now
#   tetris-kernel backup-6.1 [--force]    save boot_b + vendor_boot_b (only while 6.1 runs)
#   tetris-kernel build-7.3 [--hold SEC] [--permanent] [--repo DIR]
#   tetris-kernel use 7.3|6.1 [--reboot]  write boot_b + vendor_boot_b (alias: switch)
#   tetris-kernel install-bootmenu [--flash]   add the initramfs boot picker to the saved images
#
# Only boot_b and vendor_boot_b are ever written. Slot a (Nothing OS), init_boot_b and
# userdata are never written by this script.
set -euo pipefail

STATE=/var/lib/tetris-kernel
B61=$STATE/6.1
B73=$STATE/7.3
SRC=$STATE/src/linux-7.3
BUILD=$STATE/build-7.3
WORK=$STATE/work
REPO_URL=https://github.com/legendarymsr/cmf-phone1-arch.git
LINUX_URL=https://github.com/torvalds/linux.git
ALARM_EXTRA=http://mirror.archlinuxarm.org/aarch64/extra
PARTDIR=/dev/disk/by-partlabel
BOOT_PART=$PARTDIR/boot_b
VB_PART=$PARTDIR/vendor_boot_b
IB_PART=$PARTDIR/init_boot_b

die() { echo "tetris-kernel: error: $*" >&2; exit 1; }
info() { echo "== $*"; }
warn() { echo "tetris-kernel: warning: $*" >&2; }

need_root() { [[ $(id -u) -eq 0 ]] || die "run as root: sudo tetris-kernel $*"; }

usage() {
    sed -n '2,13p' "$(realpath "$0")" | sed 's/^# \{0,1\}//'
}

# ---------------------------------------------------------------- image checks
magic_ok() { # magic_ok <file> <ANDROID!|VNDRBOOT>
    [[ -f $1 ]] || return 1
    [[ $(head -c 8 "$1" 2>/dev/null) == "$2" ]]
}

check_image() { # check_image <file> <magic> <label>
    [[ -f $1 ]] || die "$3: $1 does not exist"
    magic_ok "$1" "$2" || die "$3: $1 does not start with '$2' (not a valid image)"
}

sha() { sha256sum "$1" | cut -d' ' -f1; }

# sha256 of the first <size of image> bytes of a partition
part_prefix_sha() { # part_prefix_sha <partition> <image>
    local n
    n=$(stat -c%s "$2")
    head -c "$n" "$1" | sha256sum | cut -d' ' -f1
}

part_size() { # bytes of a block device (or file)
    if [[ -b $1 ]]; then blockdev --getsize64 "$1"; else stat -c%s "$1"; fi
}

# vendor_boot v4 layout (AOSP bootimg.h / mkbootimg.py):
#   header (2128 bytes, padded to page_size) | vendor ramdisk section (vendor_ramdisk_size,
#   padded to page_size) | dtb (dtb_size, padded) | ramdisk table | bootconfig
# dtb offset = align(header_size, page_size) + align(vendor_ramdisk_size, page_size)
extract_vendor_dtb() { # extract_vendor_dtb <vendor_boot image or partition> <out dtb>
    python3 - "$1" "$2" <<'PY'
import struct, sys
src, dst = sys.argv[1], sys.argv[2]
with open(src, "rb") as f:
    d = f.read()
if d[:8] != b"VNDRBOOT":
    sys.exit(f"{src}: no VNDRBOOT magic")
ver, page, _ka, _ra, rd_size = struct.unpack_from("<5I", d, 8)
if ver not in (3, 4):
    sys.exit(f"{src}: vendor_boot header version {ver}, expected 3 or 4")
if page == 0 or page & (page - 1):
    sys.exit(f"{src}: bad page size {page}")
# magic 8, version 4, page 4, kernel_addr 4, ramdisk_addr 4, ramdisk_size 4 = 28
# cmdline 2048, tags_addr 4, name 16 -> header_size at 2096, dtb_size at 2100
hdr_size, dtb_size = struct.unpack_from("<II", d, 2096)
align = lambda v, a: (v + a - 1) // a * a
off = align(hdr_size, page) + align(rd_size, page)
if dtb_size == 0 or off + dtb_size > len(d):
    sys.exit(f"{src}: dtb out of range (offset {off}, size {dtb_size}, image {len(d)})")
dtb = d[off:off + dtb_size]
if dtb[:4] not in (b"\xd0\x0d\xfe\xed", b"\xd7\xb7\xab\x1e"):
    sys.exit(f"{src}: data at dtb offset {off} is not a device tree (magic {dtb[:4].hex()})")
with open(dst, "wb") as f:
    f.write(dtb)
print(f"vendor dtb: {dtb_size} bytes from {src} at offset {off} (header v{ver}, page {page})")
PY
}

# ---------------------------------------------------------------- install
cmd_install() {
    need_root install
    local self repo
    self=$(realpath "$0")
    install -Dm755 "$self" /usr/local/bin/tetris-kernel
    repo=$(realpath "$(dirname "$self")/../..")
    mkdir -p "$STATE"
    if [[ -x $repo/mainline/apply-to-tree.sh && -f $repo/mainline/test/build-boot73.sh ]]; then
        echo "$repo" > "$STATE/repo"
        info "remembered repo: $repo"
    fi
    install_normal_reboot_hook
    info "installed /usr/local/bin/tetris-kernel"
    echo "Next: sudo tetris-kernel status"
}

find_repo() { # find_repo [explicit]
    local c self
    if [[ -n ${1:-} ]]; then
        c=$(realpath "$1")
        [[ -x $c/mainline/apply-to-tree.sh ]] || die "--repo $1 is not a cmf-phone1-arch checkout"
        echo "$c"; return
    fi
    self=$(realpath "$0")
    for c in "$(dirname "$self")/../.." \
             "$(cat "$STATE/repo" 2>/dev/null || true)" \
             "$PWD" "$STATE/src/cmf-phone1-arch" \
             "${SUDO_USER:+/home/$SUDO_USER/cmf-phone1-arch}" /root/cmf-phone1-arch; do
        [[ -n $c && -x $c/mainline/apply-to-tree.sh && -f $c/mainline/test/build-boot73.sh ]] &&
            { realpath "$c"; return; }
    done
    info "no cmf-phone1-arch checkout found, cloning $REPO_URL" >&2
    mkdir -p "$STATE/src"
    if [[ -d $STATE/src/cmf-phone1-arch/.git ]]; then
        git -C "$STATE/src/cmf-phone1-arch" pull -q --ff-only >&2 || true
    else
        git clone -q --depth 1 -b main "$REPO_URL" "$STATE/src/cmf-phone1-arch" >&2
    fi
    echo "$STATE/src/cmf-phone1-arch"
}

# ---------------------------------------------------------------- status
describe_saved() { # describe_saved <dir> <label>
    local d=$1 l=$2 f s mb vb
    if [[ -f $d/boot.img && -f $d/vendor_boot.img ]]; then
        mb=BAD; magic_ok "$d/boot.img" 'ANDROID!' && mb=ok
        vb=BAD; magic_ok "$d/vendor_boot.img" 'VNDRBOOT' && vb=ok
        echo "  $l: saved (boot.img $mb, vendor_boot.img $vb)"
        for f in boot vendor_boot; do
            s=$(sha "$d/$f.img")
            if [[ -f $d/$f.img.sha256 ]] && [[ $(cut -d' ' -f1 < "$d/$f.img.sha256") != "$s" ]]; then
                echo "      $f.img: sha256 MISMATCH with saved checksum"
            else
                echo "      $f.img: $s"
            fi
        done
        [[ -f $d/mode ]] && echo "      mode: $(cat "$d/mode")"
    else
        echo "  $l: not saved"
    fi
    return 0
}

which_saved() { # prints 6.1 / 7.3 / unknown for what boot_b + vendor_boot_b hold
    local v d
    for v in 6.1 7.3; do
        d=$STATE/$v
        [[ -f $d/boot.img && -f $d/vendor_boot.img ]] || continue
        if [[ $(part_prefix_sha "$BOOT_PART" "$d/boot.img") == "$(sha "$d/boot.img")" ]] &&
           [[ $(part_prefix_sha "$VB_PART" "$d/vendor_boot.img") == "$(sha "$d/vendor_boot.img")" ]]; then
            echo "$v"; return
        fi
    done
    echo unknown
}

init_boot_ramdisk_size() {
    dd if="$IB_PART" bs=1 skip=12 count=4 2>/dev/null | od -An -tu4 | tr -d ' '
}

cmd_status() {
    echo "running kernel: $(uname -r) ($(uname -m))"
    describe_saved "$B61" "6.1"
    describe_saved "$B73" "7.3"
    if [[ -e $BOOT_PART && -e $VB_PART ]]; then
        if [[ -r $BOOT_PART && -r $VB_PART ]]; then
            echo "boot_b + vendor_boot_b currently hold: $(which_saved)"
        else
            echo "boot_b + vendor_boot_b: run as root (sudo) to compare"
        fi
    else
        echo "boot_b / vendor_boot_b: $BOOT_PART not found (not on the phone?)"
    fi
    if [[ -e $IB_PART && -r $IB_PART ]]; then
        echo "init_boot_b ramdisk size: $(init_boot_ramdisk_size) bytes (the 6.1 debug setup leaves it empty)"
    fi
    [[ -f $STATE/repo ]] && echo "repo: $(cat "$STATE/repo")"
    return 0
}

# ---------------------------------------------------------------- backup 6.1
backup_61() { # backup_61 <force 0|1>
    local force=$1 k t
    k=$(uname -r)
    if [[ $k != 6.1* && $force != 1 ]]; then
        die "running kernel is $k, not 6.1; boot_b may not hold the 6.1 images. Use --force only if you are sure boot_b still has 6.1"
    fi
    if [[ -f $B61/boot.img && -f $B61/vendor_boot.img && $force != 1 ]]; then
        info "6.1 backup already exists in $B61 (use --force to replace it)"
        return 0
    fi
    [[ -e $BOOT_PART && -e $VB_PART ]] || die "$BOOT_PART or $VB_PART not found"
    mkdir -p "$B61"
    t=$B61/.tmp
    rm -rf "$t"; mkdir -p "$t"
    dd if="$BOOT_PART" of="$t/boot.img" bs=4M status=none
    dd if="$VB_PART" of="$t/vendor_boot.img" bs=4M status=none
    magic_ok "$t/boot.img" 'ANDROID!' || { rm -rf "$t"; die "boot_b does not start with ANDROID!, not saving it as 6.1"; }
    magic_ok "$t/vendor_boot.img" 'VNDRBOOT' || { rm -rf "$t"; die "vendor_boot_b does not start with VNDRBOOT, not saving it as 6.1"; }
    mv -f "$t/boot.img" "$B61/boot.img"
    mv -f "$t/vendor_boot.img" "$B61/vendor_boot.img"
    rmdir "$t"
    (cd "$B61" && sha256sum boot.img > boot.img.sha256 && sha256sum vendor_boot.img > vendor_boot.img.sha256)
    echo "running kernel at backup: $k" > "$B61/mode"
    info "saved 6.1 boot images to $B61"
    (cd "$B61" && cat boot.img.sha256 vendor_boot.img.sha256)
}

cmd_backup() {
    need_root backup-6.1
    local force=0
    while [[ $# -gt 0 ]]; do
        case $1 in
            --force) force=1 ;;
            *) die "backup-6.1: unknown option $1" ;;
        esac
        shift
    done
    backup_61 "$force"
}

# ---------------------------------------------------------------- packages
is_static() { ! readelf -l "$1" 2>/dev/null | grep -q 'Requesting program interpreter'; }

ensure_packages() {
    command -v pacman >/dev/null || die "pacman not found: this is meant to run on Arch Linux (ARM) on the phone"
    [[ $(uname -m) == aarch64 ]] || warn "architecture is $(uname -m), not aarch64"
    local -A need=(
        [clang]=clang [ld.lld]=lld [llvm-objcopy]=llvm [llvm-objdump]=llvm [llvm-strip]=llvm
        [llvm-ar]=llvm [make]=make [bc]=bc [bison]=bison [flex]=flex [cpio]=cpio [lz4]=lz4
        [python3]=python [git]=git [dtc]=dtc [depmod]=kmod [modprobe]=kmod [patch]=patch
        [readelf]=binutils [perl]=perl [rsync]=rsync [curl]=curl [xz]=xz
    )
    local -a missing=()
    local t
    for t in "${!need[@]}"; do
        command -v "$t" >/dev/null || missing+=("${need[$t]}")
    done
    if [[ ${#missing[@]} -gt 0 ]]; then
        mapfile -t missing < <(printf '%s\n' "${missing[@]}" | sort -u)
        info "installing packages: ${missing[*]}"
        pacman -S --needed --noconfirm "${missing[@]}"
    fi
}

ensure_busybox() { # sets BUSYBOX to a static aarch64 busybox
    local c tmp pkg
    for c in "$STATE/tools/busybox" /usr/bin/busybox /usr/bin/busybox.static; do
        if [[ -x $c ]] && is_static "$c"; then BUSYBOX=$c; return; fi
    done
    if pacman -Si busybox >/dev/null 2>&1; then
        info "installing busybox (Arch Linux ARM builds it statically)"
        pacman -S --needed --noconfirm busybox || true
        if [[ -x /usr/bin/busybox ]] && is_static /usr/bin/busybox; then BUSYBOX=/usr/bin/busybox; return; fi
    fi
    info "downloading the static busybox from Arch Linux ARM"
    tmp=$(mktemp -d)
    pkg=$(curl -fsSL "$ALARM_EXTRA/" | grep -oE 'href="busybox-[0-9][^"]*-aarch64\.pkg\.tar\.xz"' | tr -d '"' | sed 's/^href=//' | sort -uV | tail -1) || true
    [[ -n $pkg ]] || { rm -rf "$tmp"; die "could not find the busybox package on $ALARM_EXTRA"; }
    curl -fsSL -o "$tmp/$pkg" "$ALARM_EXTRA/$pkg"
    tar -xJf "$tmp/$pkg" -C "$tmp" usr/bin/busybox
    is_static "$tmp/usr/bin/busybox" || { rm -rf "$tmp"; die "downloaded busybox is not static"; }
    mkdir -p "$STATE/tools"
    install -m755 "$tmp/usr/bin/busybox" "$STATE/tools/busybox"
    rm -rf "$tmp"
    BUSYBOX=$STATE/tools/busybox
}

find_firmware() { # find_firmware <name>: prints a path or nothing
    local n=$1 c p tmp
    for c in "$STATE/firmware/$n" "/usr/lib/firmware/$n" "/lib/firmware/$n" "/vendor/firmware/$n" \
             "/usr/lib/firmware/mediatek/$n"; do
        [[ -s $c ]] && { echo "$c"; return 0; }
    done
    command -v fsck.erofs >/dev/null || pacman -S --needed --noconfirm erofs-utils >/dev/null 2>&1 || true
    command -v fsck.erofs >/dev/null || return 0
    for p in "$PARTDIR/vendor_a" "$PARTDIR/vendor_b" "$PARTDIR/vendor"; do
        [[ -e $p ]] || continue
        tmp=$(mktemp -d)
        if fsck.erofs --extract="$tmp" --no-preserve "$p" >/dev/null 2>&1; then
            c=$(find "$tmp" -name "$n" -type f 2>/dev/null | head -1)
            if [[ -n $c ]]; then
                mkdir -p "$STATE/firmware"
                cp "$c" "$STATE/firmware/$n"
                rm -rf "$tmp"
                echo "$STATE/firmware/$n"; return 0
            fi
        fi
        rm -rf "$tmp"
    done
    return 0
}

# ---------------------------------------------------------------- kernel source
prepare_source() { # prepare_source <repo>
    local repo=$1
    mkdir -p "$STATE/src"
    if [[ ! -f $SRC/Makefile ]]; then
        info "cloning Linux v7.3 (shallow)"
        rm -rf "$SRC"
        git clone -q --depth 1 -b v7.3 "$LINUX_URL" "$SRC"
    fi
    if grep -q INPUT_RT6010_HAPTIC "$SRC/drivers/input/misc/Kconfig"; then
        info "CMF Phone 1 ports already applied to $SRC"
    else
        info "applying mainline/apply-to-tree.sh"
        "$repo/mainline/apply-to-tree.sh" "$SRC"
    fi
}

# fork/battery: make charge_now/charge_full of mt6375-battery writable (userspace anchor)
# and average the boot OCV estimate. Applied after mainline/ is copied into the tree, so a
# fresh copy of mainline/drivers/power/supply/mt6375-gauge.c gets it again on every build.
apply_battery_patch() { # apply_battery_patch <repo> <kernel tree>
    local repo=$1 tree=$2 p=$1/fork/battery/mt6375-gauge-anchor.patch
    local f=$2/drivers/power/supply/mt6375-gauge.c
    [[ -f $p ]] || die "$p not found (git pull?)"
    [[ -f $f ]] || die "$f not found in the kernel tree"
    if grep -q mt6375_gauge_boot_ocv_charge "$f"; then
        info "battery anchor patch already applied"
        return 0
    fi
    patch -p1 -d "$tree" --dry-run --forward --no-backup-if-mismatch -s < "$p" >/dev/null ||
        die "fork/battery/mt6375-gauge-anchor.patch does not apply to $f"
    patch -p1 -d "$tree" --forward --no-backup-if-mismatch -s < "$p" ||
        die "applying fork/battery/mt6375-gauge-anchor.patch failed"
    grep -q mt6375_gauge_boot_ocv_charge "$f" || die "battery anchor patch did not apply"
    info "applied fork/battery/mt6375-gauge-anchor.patch"
}

# ---------------------------------------------------------------- permanent init
# Rewrites a copy of mainline/test/boot73/init so that it mounts userdata read-write and
# switch_roots without the guard service or the hold/panic timer. Each replacement must
# match exactly once, otherwise the build stops (upstream init changed).
make_permanent_init() { # make_permanent_init <in init> <out init>
    python3 - "$1" "$2" <<'PY'
import sys
src, dst = sys.argv[1], sys.argv[2]
s = open(src).read()

def rep(old, new):
    global s
    if s.count(old) != 1:
        sys.exit("permanent init: expected exactly one match for:\n" + old)
    s = s.replace(old, new)

# mount the Arch root read-write instead of read-only + RAM overlay
rep("""    for d in /sys/class/block/sd*; do [ -e "$d" ] && blockdev --setro /dev/${d##*/}; done
    dev=$(part userdata)""",
    """    dev=$(part userdata)""")
rep("""    mkdir -p /lower /rw /newroot
    mount -t ext4 -o ro,noload "$dev" /lower || { log "arch: mounting $dev failed"; return 1; }
    mount -t tmpfs -o size=2g tmpfs /rw && mkdir /rw/upper /rw/work
    mount -t overlay -o lowerdir=/lower,upperdir=/rw/upper,workdir=/rw/work overlay /newroot ||
        { log "arch: overlay failed"; return 1; }
    nr=/newroot; un=$nr/etc/systemd/system
""",
    """    mkdir -p /newroot
    mount -t ext4 -o rw "$dev" /newroot || { log "arch: mounting $dev failed"; return 1; }
    nr=/newroot; un=$nr/etc/systemd/system
""")
# the test masks vendor-kernel services in the RAM overlay; on the real root that would
# persist into 6.1 boots, so use drop-ins that only apply while a 7.x kernel runs
rep("""    for s in $(cd /lower/etc/systemd/system &&""", """    for s in $(cd $nr/etc/systemd/system &&""")
rep("""        rm -f $un/$s; ln -s /dev/null $un/$s
    done""",
    """        if [ -L $un/$s ] && [ "$(readlink $un/$s)" = /dev/null ]; then continue; fi
        mkdir -p $un/$s.d
        printf '[Unit]\\n# tetris-kernel permanent 7.3: skipped on 7.x, active on 6.1\\nConditionKernelVersion=<7\\n' > $un/$s.d/tetris73-only-61.conf
    done""")
# no guard service and no panic deadline: the system stays up
rep("""    printf '[Unit]\\nDefaultDependencies=no\\n[Service]\\nExecStart=/usr/local/lib/tetris73/guard\\n' > $un/tetris73-guard.service
    ln -s ../tetris73-guard.service $un/sysinit.target.wants/
""", """    rm -f $un/tetris73-guard.service $un/sysinit.target.wants/tetris73-guard.service
""")
rep("""    mkfifo /tmp/dead
    hold=$(sed -n 's/.*tetris73\\.hold=\\([0-9]*\\).*/\\1/p' /proc/cmdline)
    (exec 9<>/tmp/dead 8>/proc/sysrq-trigger; read -t $((${hold:-240} + 180)) x <&9; echo c >&8) &
""", "")
rep('log "arch: switch_root, overlay on $dev"', 'log "arch: switch_root, $dev mounted read-write (permanent)"')
open(dst, "w").write(s)
PY
    sh -n "$2"
}

# ---------------------------------------------------------------- image packing (mkbootimg v4 compatible)
pack_boot() { # pack_boot <kernel lz4> <out>
    python3 - "$1" "$2" <<'PY'
import struct, sys
k = open(sys.argv[1], "rb").read()
# os_version 16.0.0, patch level 2026-04 (as scripts/build-debug-boot.sh)
os_version = (16 << 25) | (((2026 - 2000) & 0x7f) << 4) | 4
h = struct.pack("<8sIIII4II", b"ANDROID!", len(k), 0, os_version, 1584, 0, 0, 0, 0, 4)
h += b"\0" * 1536          # cmdline
h += struct.pack("<I", 0)  # signature_size
assert len(h) == 1584, len(h)
out = h + b"\0" * (4096 - len(h))
out += k + b"\0" * ((-len(k)) % 4096)
open(sys.argv[2], "wb").write(out)
PY
}

pack_vendor_boot() { # pack_vendor_boot <dtb> <ramdisk lz4> <cmdline> <out>
    python3 - "$1" "$2" "$3" "$4" <<'PY'
import struct, sys
dtb = open(sys.argv[1], "rb").read()
rd = open(sys.argv[2], "rb").read()
cmdline = sys.argv[3].encode()
assert len(cmdline) < 2048
page = 4096
pad = lambda b: b + b"\0" * ((-len(b)) % page)
# same layout as: mkbootimg --header_version 4 --pagesize 0x1000 --base 0
#   --kernel_offset 0x40000000 --ramdisk_offset 0x66f00000 --tags_offset 0x47c80000
#   --dtb_offset 0x47c80000 --board '' --ramdisk_type 1 --ramdisk_name ''
h = struct.pack("<8sIIIII", b"VNDRBOOT", 4, page, 0x40000000, 0x66f00000, len(rd))
h += cmdline + b"\0" * (2048 - len(cmdline))
h += struct.pack("<I", 0x47c80000) + b"\0" * 16
h += struct.pack("<IIQ", 2128, len(dtb), 0x47c80000)
h += struct.pack("<IIII", 108, 1, 108, 0)
assert len(h) == 2128, len(h)
entry = struct.pack("<III", len(rd), 0, 1) + b"\0" * 32 + struct.pack("<16I", *([0] * 16))
assert len(entry) == 108
out = pad(h) + pad(rd) + pad(dtb) + pad(entry)
open(sys.argv[4], "wb").write(out)
PY
}

# Paths (relative to the build dir) of the modules that <modules...> depend on, recursively.
# Module names use '-' or '_' interchangeably; files are found through modules.order.
wifi_module_deps() { # wifi_module_deps <build dir> <module path...>
    local B=$1; shift
    local -A path_of=()
    local rel name
    # (not modules.order: a partial "make <module>.ko" build does not write it)
    while read -r rel; do
        name=${rel##*/}; name=${name%.ko}; name=${name//-/_}
        path_of[$name]=$rel
    done < <(cd "$B" && find . -name '*.ko' | sed 's#^\./##')
    local -a todo=("$@")
    local -A seen=()
    local k d
    for k in "$@"; do seen[$k]=1; done
    while (( ${#todo[@]} )); do
        k=${todo[0]}; todo=("${todo[@]:1}")
        [[ -f $B/$k ]] || { echo "tetris-kernel: error: module not built: $k" >&2; return 1; }
        for d in $( (/usr/sbin/modinfo -F depends "$B/$k" 2>/dev/null || modinfo -F depends "$B/$k") | tr ',' ' '); do
            d=${d//-/_}
            rel=${path_of[$d]:-}
            [[ -n $rel ]] || continue
            [[ -n ${seen[$rel]:-} ]] && continue
            seen[$rel]=1
            todo+=("$rel")
            echo "$rel"
        done
    done | sort -u
}

# ---------------------------------------------------------------- build 7.3
cmd_build() {
    need_root build-7.3
    local hold=${HOLD:-} permanent=1 repo_arg="" mode
    [[ -n $hold ]] && permanent=0
    while [[ $# -gt 0 ]]; do
        case $1 in
            --hold) [[ ${2:-} =~ ^[0-9]+$ ]] || die "--hold needs seconds"; hold=$2; permanent=0; shift ;;
            --hold=*) hold=${1#--hold=}; permanent=0 ;;
            --permanent) permanent=1; hold="" ;;
            --repo) repo_arg=${2:?--repo needs a directory}; shift ;;
            --repo=*) repo_arg=${1#--repo=} ;;
            *) die "build-7.3: unknown option $1" ;;
        esac
        shift
    done
    if (( permanent )); then mode="permanent (Arch root read-write, no timeout)"; else mode="safe test (ROOTFS=1, read-only root + RAM overlay, back to fastboot after ${hold}s)"; fi
    info "mode: $mode"

    ensure_packages
    local repo
    repo=$(find_repo "$repo_arg")
    info "repo: $repo"
    mkdir -p "$STATE"

    if [[ ! -f $B61/boot.img || ! -f $B61/vendor_boot.img ]]; then
        info "no 6.1 backup yet, saving it first"
        backup_61 0
    fi
    check_image "$B61/boot.img" 'ANDROID!' "6.1 backup"
    check_image "$B61/vendor_boot.img" 'VNDRBOOT' "6.1 backup"

    local avail
    avail=$(df -Pk "$STATE" | awk 'NR==2 {print $4}')
    (( avail > 12*1024*1024 )) || warn "only $((avail/1024/1024)) GiB free under $STATE; the kernel build needs roughly 10 GiB"

    # stock vendor dtb: from the saved 6.1 vendor_boot, else vendor_boot_a
    mkdir -p "$WORK"; rm -rf "${WORK:?}"/*
    extract_vendor_dtb "$B61/vendor_boot.img" "$WORK/dtb" ||
        extract_vendor_dtb "$PARTDIR/vendor_boot_a" "$WORK/dtb" ||
        die "could not extract the stock vendor dtb"

    ensure_busybox
    info "busybox: $BUSYBOX"

    prepare_source "$repo"
    local T=$SRC B=$BUILD
    mkdir -p "$B"
    # follow mainline/ (as mainline/test/build-boot73.sh does)
    (cd "$repo/mainline" && find drivers sound include Documentation -type f) | while read -r f; do
        cmp -s "$repo/mainline/$f" "$T/$f" || install -Dm644 "$repo/mainline/$f" "$T/$f"
    done
    local f
    for f in "$repo"/mainline/dts/*; do
        cmp -s "$f" "$T/arch/arm64/boot/dts/mediatek/$(basename "$f")" ||
            install -m644 "$f" "$T/arch/arm64/boot/dts/mediatek/"
    done
    install -m644 "$repo/mainline/configs/tetris.config" "$T/arch/arm64/configs/tetris.config"
    apply_battery_patch "$repo" "$T"

    local MK=(make -C "$T" ARCH=arm64 LLVM=1 O="$B")
    info "configuring (defconfig tetris.config)"
    "${MK[@]}" -s defconfig tetris.config
    local -a KOS
    mapfile -t KOS < "$repo/mainline/test/boot73/modules.txt"
    # Wi-Fi: mainline/test/boot73/modules.txt has no Wi-Fi modules, so the 7.3 image had no
    # Wi-Fi driver and the top bar showed "offline". Add the MT6878 radio subsystem and the
    # mt7921 SoC driver (module mt7921e), together with the modules they use: modpost of a
    # partial build only knows the modules built in the same make run, so mt7921e alone
    # fails with undefined symbols from mt76/mt7921-common/...
    local -a WIFI_KOS=(
        drivers/soc/mediatek/mt6878-consys.ko
        lib/crypto/libarc4.ko
        net/rfkill/rfkill.ko
        net/wireless/cfg80211.ko
        net/mac80211/mac80211.ko
        drivers/net/wireless/mediatek/mt76/mt76.ko
        drivers/net/wireless/mediatek/mt76/mt76-connac-lib.ko
        drivers/net/wireless/mediatek/mt76/mt792x-lib.ko
        drivers/net/wireless/mediatek/mt76/mt7921/mt7921-common.ko
        drivers/net/wireless/mediatek/mt76/mt7921/mt7921e.ko
    )
    KOS+=("${WIFI_KOS[@]}")
    info "building Image, dtb and ${#KOS[@]} modules with $(nproc) jobs (this takes a while on the phone)"
    "${MK[@]}" -j"$(nproc)" Image mediatek/mt6878-nothing-tetris.dtb
    # drm_display_helper uses symbols from cec.ko; building the list alone fails modpost
    # with "undefined!" unless cec has been built first
    "${MK[@]}" -j"$(nproc)" drivers/media/cec/core/cec.ko
    "${MK[@]}" -j"$(nproc)" "${KOS[@]}"
    # the Wi-Fi modules' dependencies (cfg80211, mac80211, rfkill, mt76, mt76-connac-lib,
    # mt792x-lib, mt7921-common, ...), followed through the "depends=" of each module
    local -a WIFI_DEPS=()
    mapfile -t WIFI_DEPS < <(wifi_module_deps "$B" "${WIFI_KOS[@]}") || die "could not work out the Wi-Fi module dependencies"
    (( ${#WIFI_DEPS[@]} )) && "${MK[@]}" -j"$(nproc)" "${WIFI_DEPS[@]}"
    for k in "${WIFI_DEPS[@]}"; do
        [[ " ${KOS[*]} " == *" $k "* ]] || KOS+=("$k")
    done
    info "Wi-Fi modules: ${WIFI_KOS[*]} + dependencies: ${WIFI_DEPS[*]:-none}"
    local KVER S=$WORK/modules k
    KVER=$(cat "$B/include/config/kernel.release")
    [[ $KVER == 7.* ]] || die "unexpected kernel release $KVER"
    rm -rf "$S"
    for k in "${KOS[@]}"; do
        [[ -f $B/$k ]] || die "module not built: $k"
        install -Dm644 "$B/$k" "$S/lib/modules/$KVER/kernel/$k"
        llvm-strip --strip-debug "$S/lib/modules/$KVER/kernel/$k"
    done
    printf 'kernel/%s\n' "${KOS[@]}" > "$S/lib/modules/$KVER/modules.order"
    cp "$B"/modules.builtin{,.modinfo} "$S/lib/modules/$KVER/"
    depmod -b "$S" "$KVER"

    # initramfs
    local I=$WORK/initramfs
    rm -rf "$I"
    mkdir -p "$I"/{bin,dev,proc,sys,tmp} "$I/lib/modules/$KVER"
    install -m755 "$BUSYBOX" "$I/bin/busybox"
    if (( permanent )); then
        make_permanent_init "$repo/mainline/test/boot73/init" "$I/init"
        chmod 755 "$I/init"
    else
        install -m755 "$repo/mainline/test/boot73/init" "$I/init"
    fi
    install -m755 "$repo/mainline/test/boot73/guard" "$I/guard"
    local fw p
    for fw in haptic_config.bin aw882xx_acf.bin; do
        p=$(find_firmware "$fw" || true)
        if [[ -n $p ]]; then
            install -Dm644 "$p" "$I/lib/firmware/$fw"
        else
            warn "$fw not found: the haptic / speaker amp driver will run without it"
        fi
    done
    local c
    for c in reboot-mode memwrite mmio; do
        clang --target=aarch64-linux-gnu -O2 -static -nostdlib -ffreestanding -fno-stack-protector \
            -fuse-ld=lld -o "$I/bin/$c" "$repo/initramfs/tools/$c.c"
    done
    local m ko rel
    for m in mt6375-adc mt6375-auxadc mt6375-charger mt6375-gauge sc8541-charger tcpci_mt6375 focaltech-ft3519 rt6010-haptic \
             leds-lm3644 fsa4480 snd-soc-aw88261 snd-soc-mt6369 mt6878-afe-pcm mt6878-card panthor \
             mtk-mmsys clk-mt6878-mm mtk-mutex phy-mtk-mipi-dsi-drv panel-samsung-s6e8fc3x02 mediatek-drm \
             mt6878-consys mt7921e; do
        modprobe -d "$S" -S "$KVER" --show-depends "$m" | awk '$1 == "insmod" { print $2 }'
    done | sort -u | while read -r ko; do
        rel=${ko#"$S/lib/modules/$KVER/"}
        install -Dm644 "$ko" "$I/lib/modules/$KVER/$rel"
    done
    cp "$S/lib/modules/$KVER"/modules.{order,builtin,builtin.modinfo} "$I/lib/modules/$KVER/"
    depmod -b "$I" "$KVER"
    echo "initramfs modules: $(find "$I/lib/modules" -name '*.ko' | wc -l)"
    for k in mt6878-consys mt7921e cfg80211 mac80211; do
        find "$I/lib/modules/$KVER" -name "$k.ko" | grep -q . ||
            die "$k.ko is missing from the 7.3 initramfs; Wi-Fi would not work"
    done
    BM_VBTOOL=$repo/fork/boot-picker/vbtool.py
    bootmenu_add_files "$I" "$repo" 7.3
    (cd "$I" && find . | sort | cpio -o -H newc -R 0:0 --quiet) | lz4 -l -12 -q > "$WORK/initramfs.cpio.lz4"

    # shim (native clang on aarch64; same flags as build-boot73.sh)
    local DTB=$B/arch/arm64/boot/dts/mediatek/mt6878-nothing-tetris.dtb
    local SH=$repo/mainline/test/boot73/shim SB=$WORK/shim
    [[ -f $DTB ]] || die "dtb not built: $DTB"
    local SHIM_BOOTARGS="ramoops.mem_address=0x9f6ff000 ramoops.mem_size=0x100000 ramoops.console_size=0x100000 ramoops.record_size=0 ramoops.pmsg_size=0 ramoops.ftrace_size=0 watchdog.handle_boot_enabled=0 iomem=relaxed softdog.soft_active_on_boot=1 softdog.soft_margin=90 softdog.soft_panic=1 oops=panic log_buf_len=1M ignore_loglevel"
    SHIM_BOOTARGS+=" tetris73.root=1"
    (( permanent )) || SHIM_BOOTARGS+=" tetris73.hold=$hold"
    rm -rf "$SB"; mkdir -p "$SB"
    local CF=(--target=aarch64-none-elf -O2 -ffreestanding -fno-builtin -nostdlib -mgeneral-regs-only
        -fno-stack-protector -fno-pic -mcmodel=small -mstrict-align -Wall -I"$SH/include" -I"$T/scripts/dtc/libfdt"
        -DSHIM_BOOTARGS="\"$SHIM_BOOTARGS\"")
    for c in "$SH"/shim.c "$SH"/libc.c "$T"/scripts/dtc/libfdt/{fdt,fdt_ro,fdt_rw,fdt_wip}.c; do
        clang "${CF[@]}" -c "$c" -o "$SB/$(basename "$c" .c).o"
    done
    clang "${CF[@]}" -DPAYLOAD_IMAGE="\"$B/arch/arm64/boot/Image\"" -DPAYLOAD_DTB="\"$DTB\"" \
        -c "$SH/start.S" -o "$SB/start.o"
    ld.lld -T "$SH/shim.ld" -o "$SB/shim.elf" "$SB"/*.o
    llvm-objdump -d "$SB/shim.elf" | awk '/^[0-9a-f]+ <(memcpy|memmove|memset)>:/{f=$2} /^$/{f=""} f && /bl\t/ && /<(memcpy|memmove|memset)>/{print "recursion in " f; bad=1} END{exit bad}'
    llvm-objcopy -O binary "$SB/shim.elf" "$SB/shim.bin"
    python3 - "$SB/shim.bin" "$B/arch/arm64/boot/Image" <<'PY'
import struct, sys
shim = bytearray(open(sys.argv[1], "rb").read())
kimg = struct.unpack("<Q", open(sys.argv[2], "rb").read()[16:24])[0]
al = lambda v, a: (v + a - 1) & ~(a - 1)
M = 0x200000
size = al(M + kimg + M, M) + 0x100000
shim[16:24] = struct.pack("<Q", size)
open(sys.argv[1], "wb").write(shim)
print(f"shim: {len(shim)} bytes, image_size {size:#x}")
PY
    lz4 -l -12 -q -f "$SB/shim.bin" "$WORK/Image.lz4"

    pack_boot "$WORK/Image.lz4" "$WORK/boot.img"
    pack_vendor_boot "$WORK/dtb" "$WORK/initramfs.cpio.lz4" \
        " clk_ignore_unused pd_ignore_unused loglevel=3 printk.devkmsg=on panic=30" "$WORK/vendor_boot.img"
    check_image "$WORK/boot.img" 'ANDROID!' "built boot"
    check_image "$WORK/vendor_boot.img" 'VNDRBOOT' "built vendor_boot"
    extract_vendor_dtb "$WORK/vendor_boot.img" "$WORK/dtb.check"
    cmp -s "$WORK/dtb" "$WORK/dtb.check" || die "built vendor_boot does not carry the stock dtb"

    if (( permanent )); then
        # modules for modprobe after switch_root, next to (never over) the 6.1 modules
        local dest=/usr/lib/modules/$KVER
        [[ $KVER == 6.1* ]] && die "refusing to write modules for $KVER"
        info "installing 7.3 modules to $dest"
        rm -rf "$dest"
        mkdir -p "$dest"
        cp -a "$S/lib/modules/$KVER/." "$dest/"
        depmod -b / "$KVER" || warn "depmod $KVER failed"
        for fw in haptic_config.bin aw882xx_acf.bin; do
            if [[ -s $STATE/firmware/$fw && ! -e /usr/lib/firmware/$fw ]]; then
                install -Dm644 "$STATE/firmware/$fw" "/usr/lib/firmware/$fw"
            fi
        done
    fi

    mkdir -p "$B73"
    rm -f "$B73/vendor_boot.img.before-bootmenu"
    install -m644 "$WORK/boot.img" "$B73/boot.img"
    install -m644 "$WORK/vendor_boot.img" "$B73/vendor_boot.img"
    (cd "$B73" && sha256sum boot.img > boot.img.sha256 && sha256sum vendor_boot.img > vendor_boot.img.sha256)
    echo "$mode; kernel $KVER; built $(date '+%F %T %Z')" > "$B73/mode"
    echo "$KVER" > "$B73/kver"
    info "saved 7.3 images to $B73"
    (cd "$B73" && cat boot.img.sha256 vendor_boot.img.sha256)
    echo
    echo "Next: sudo tetris-kernel use 7.3   (then sudo reboot)"
}

# ---------------------------------------------------------------- switch
write_part() { # write_part <image> <partition>
    local img=$1 part=$2 n
    n=$(stat -c%s "$img")
    dd if="$img" of="$part" bs=4M conv=fsync status=none
    sync
    [[ $(part_prefix_sha "$part" "$img") == "$(sha "$img")" ]] ||
        die "read-back of $part does not match $img; do NOT reboot, restore 6.1 with fastboot"
    echo "  wrote $img -> $part ($n bytes, verified)"
}

# A normal reboot must not land in fastboot. NONRST_REG2 (0x1c00a024) bits 0-3 are the
# boot mode LK uses after a clean reboot (3 = bootloader). The 7.3 shim sets them to 3 on
# every 7.3 boot, and the kernel's syscon-reboot-mode only writes a mode named in the
# device tree on reboot(2) with a command; a plain reboot leaves the 3, so the phone
# stops in fastboot. Clear those bits (and the shim's progress mark in NONRST_REG).
mmio_tool() {
    local c
    for c in /usr/local/lib/tetris73/mmio /bin/mmio; do
        [[ -x $c ]] && { echo "$c"; return 0; }
    done
    return 1
}

mmio_py() { # mmio_py <addr> [hex value]: read or write through /dev/mem (no mmio binary)
    python3 - "$@" <<'PY'
import mmap, os, struct, sys
addr = int(sys.argv[1], 16)
fd = os.open("/dev/mem", os.O_RDWR | os.O_SYNC)
base = addr & ~0xfff
m = mmap.mmap(fd, 4096, mmap.MAP_SHARED, mmap.PROT_READ | mmap.PROT_WRITE, offset=base)
if len(sys.argv) > 2:
    struct.pack_into("<I", m, addr - base, int(sys.argv[2], 16))
else:
    print("0x%08x" % struct.unpack_from("<I", m, addr - base)[0])
PY
}

prepare_normal_reboot() {
    local tool="" v new
    tool=$(mmio_tool || true)
    rd() { if [[ -n $tool ]]; then "$tool" "$1" 2>/dev/null; else mmio_py "$1" 2>/dev/null; fi; }
    wr() { if [[ -n $tool ]]; then "$tool" "$1" "$2" >/dev/null 2>&1; else mmio_py "$1" "$2" >/dev/null 2>&1; fi; }
    if [[ -z $tool ]] && ! command -v python3 >/dev/null; then
        warn "no mmio tool and no python3; cannot clear the fastboot boot mode"
        return 0
    fi
    wr 0x1c00a020 0 || warn "could not clear NONRST_REG"
    v=$(rd 0x1c00a024 || true)
    if [[ $v =~ ^0x[0-9a-fA-F]+$ ]]; then
        new=$(printf '0x%x' $(( v & ~0xf )))
        wr 0x1c00a024 "$new" || warn "could not clear the boot mode"
        info "boot mode cleared for a normal reboot (NONRST_REG2 $v -> $new)"
    else
        warn "cannot read NONRST_REG2 (got '${v:-nothing}'); the reboot may stop in fastboot"
    fi
}

# Plain reboots (power menu "Reboot", sudo reboot) on 7.3 would also keep the shim's
# fastboot boot mode, so clear it late in every systemd reboot as well.
install_normal_reboot_hook() {
    cat > /etc/systemd/system/tetris-normal-reboot.service <<'UNIT'
[Unit]
Description=Clear the fastboot boot mode left by the 7.3 shim before a normal reboot
DefaultDependencies=no
Before=reboot.target shutdown.target umount.target final.target

[Service]
Type=oneshot
ExecStart=/usr/local/bin/tetris-kernel prepare-reboot

[Install]
WantedBy=reboot.target
UNIT
    systemctl daemon-reload 2>/dev/null || true
    systemctl enable tetris-normal-reboot.service >/dev/null 2>&1 ||
        warn "could not enable tetris-normal-reboot.service"
    info "installed tetris-normal-reboot.service (clears the fastboot boot mode before reboot)"
}

cmd_use() {
    need_root use
    local target="" reboot=0 a d p img rs
    for a in "$@"; do
        case $a in
            7.3|73|7) target=7.3 ;;
            6.1|61|6) target=6.1 ;;
            --reboot) reboot=1 ;;
            *) die "use: unknown argument $a (use 7.3 or 6.1)" ;;
        esac
    done
    [[ -n $target ]] || die "usage: tetris-kernel use 7.3|6.1 [--reboot]"
    d=$STATE/$target
    check_image "$d/boot.img" 'ANDROID!' "$target boot"
    check_image "$d/vendor_boot.img" 'VNDRBOOT' "$target vendor_boot"
    if [[ $target == 7.3 ]]; then
        [[ -f $B61/boot.img && -f $B61/vendor_boot.img ]] ||
            die "no 6.1 backup in $B61; run 'sudo tetris-kernel backup-6.1' while running 6.1 first"
        check_image "$B61/boot.img" 'ANDROID!' "6.1 backup"
        check_image "$B61/vendor_boot.img" 'VNDRBOOT' "6.1 backup"
    fi
    [[ -b $BOOT_PART && -b $VB_PART ]] || die "$BOOT_PART or $VB_PART is not a block device"
    for p in "$BOOT_PART:$d/boot.img" "$VB_PART:$d/vendor_boot.img"; do
        img=${p#*:}; p=${p%%:*}
        (( $(stat -c%s "$img") <= $(part_size "$p") )) ||
            die "$img ($(stat -c%s "$img") bytes) does not fit into $p ($(part_size "$p") bytes)"
    done
    if [[ $target == 7.3 && -b $IB_PART ]]; then
        rs=$(init_boot_ramdisk_size)
        (( ${rs:-0} < 1048576 )) || warn "init_boot_b has a ${rs}-byte ramdisk; the debug setup expects it empty. If 7.3 does not start, reflash the empty init_boot from fastboot"
    fi
    info "writing $target to slot b (slot a and userdata untouched)"
    write_part "$d/boot.img" "$BOOT_PART"
    write_part "$d/vendor_boot.img" "$VB_PART"
    [[ -f $d/mode ]] && echo "  $target: $(cat "$d/mode")"
    if (( reboot )); then
        info "rebooting into $target"
        prepare_normal_reboot
        sync
        systemctl reboot || reboot
    else
        echo
        echo "Done. Reboot to start kernel $target:  sudo reboot"
        if [[ $target == 7.3 ]] && ! grep -q permanent "$d/mode" 2>/dev/null; then
            echo "Safe test mode: the Arch root is read-only with changes in RAM, and the phone"
            echo "reboots to fastboot by itself after the hold time. Back to 6.1 from Arch:"
            echo "  sudo tetris-kernel use 6.1 && sudo reboot"
        fi
    fi
}

# ---------------------------------------------------------------- boot picker
# fork/boot-picker: an on-screen menu in the initramfs (Vol+ / Vol- move, Power boots,
# 4 s countdown boots the running kernel). Picking the other kernel writes the saved
# images from /var/lib/tetris-kernel/<target>/ to boot_b + vendor_boot_b and reboots.
BM_VBTOOL=""

bootmenu_compile() { # bootmenu_compile <repo> <out>
    local repo=$1 out=$2
    [[ -f $repo/fork/boot-picker/tetris-bootmenu.c ]] || die "fork/boot-picker/tetris-bootmenu.c not found in $repo (git pull?)"
    clang --target=aarch64-linux-gnu -O2 -static -nostdlib -ffreestanding -fno-stack-protector \
        -fno-builtin -fuse-ld=lld -Wall -Wextra -Werror \
        -o "$out" "$repo/fork/boot-picker/tetris-bootmenu.c" || die "compiling tetris-bootmenu failed"
    is_static "$out" || die "tetris-bootmenu is not statically linked"
}

# Insert the picker call into a copy of an initramfs /init, once.
bootmenu_patch_init() { # bootmenu_patch_init <init> <7.3|6.1>
    python3 - "$1" "$2" <<'PY'
import sys
path, which = sys.argv[1], sys.argv[2]
s = open(path).read()
# Clean up earlier 6.1 hook that ran after mount --move /dev /proc /sys
old_61 = ('        # tetris boot picker: menu on the display before starting Arch\n'
          '        [ -x /bin/tetris-bootpick ] && /bin/tetris-bootpick\n')
if which == "6.1" and old_61 in s:
    s = s.replace(old_61, "")
if "tetris-bootpick" in s:
    open(path, "w").write(s)
    sys.exit(0)
if which == "7.3":
    # right before boot_arch, which sets every sd* device read-only
    anchor = "if grep -qw tetris73.root=1 /proc/cmdline; then boot_arch; fi\n"
    add = ("# tetris boot picker: menu on the display, before boot_arch sets sd* read-only\n"
           "[ -x /bin/tetris-bootpick ] && /bin/tetris-bootpick\n")
    new = add + anchor
else:
    # 6.1: before mkdir -p /newroot so /dev, /proc, /sys are still mounted and userdata is not mounted rw yet
    anchor = 'mkdir -p /newroot\n'
    add = ('# tetris boot picker: menu on the display before mounting userdata or moving /dev /proc /sys\n'
           '[ -z "$KEYPRESS" ] && [ -x /bin/tetris-bootpick ] && /bin/tetris-bootpick\n')
    new = add + anchor
if s.count(anchor) != 1:
    sys.exit(f"boot picker: expected exactly one insertion point in the {which} init")
open(path, "w").write(s.replace(anchor, new))
PY
    sh -n "$1" || die "patched $2 init has a syntax error"
}

bootmenu_add_files() { # bootmenu_add_files <initramfs dir> <repo> <7.3|6.1>
    local I=$1 repo=$2 which=$3
    mkdir -p "$I/bin"
    bootmenu_compile "$repo" "$I/bin/tetris-bootmenu"
    install -m755 "$repo/fork/boot-picker/tetris-bootpick.sh" "$I/bin/tetris-bootpick"
    if [[ $which == 6.1 && ! -x $I/bin/mmio ]]; then
        clang --target=aarch64-linux-gnu -O2 -static -nostdlib -ffreestanding -fno-stack-protector \
            -fuse-ld=lld -o "$I/bin/mmio" "$repo/initramfs/tools/mmio.c" || die "compiling mmio failed"
    fi
    bootmenu_patch_init "$I/init" "$which" || die "could not add the boot picker to the $which initramfs init"
    if [[ $which == 7.3 ]]; then
        exherbo_patch_init "$I/init" || die "could not add the Exherbo root switch to the 7.3 initramfs init"
    fi
}

# Exherbo Linux (fork/exherbo): tetris-bootpick writes /tmp/tetris-root = exherbo when
# "Exherbo Linux 7.3" is chosen (or the one-shot marker from 6.1 asks for it). boot_arch()
# then bind-mounts /var/lib/tetris-exherbo/rootfs from userdata onto /exroot and
# switch_roots into that bind mount instead of Arch. A bind mount is a mount point on a
# different filesystem than the initramfs, which is all busybox switch_root requires, and
# it needs no loop device and no fixed image size. Only the copy of init in the initramfs
# is changed; mainline/ is not touched.
exherbo_patch_init() { # exherbo_patch_init <7.3 initramfs init>
    python3 - "$1" <<'PY'
import sys
path = sys.argv[1]
s = open(path).read()
if "tetris-root" in s:
    sys.exit(0)
anchor = "    for m in dev proc sys; do mount --move /$m $nr/$m; done\n    exec switch_root $nr /usr/lib/systemd/systemd\n"
block = r'''    # tetris Exherbo: /tmp/tetris-root = exherbo (written by tetris-bootpick) boots the
    # Exherbo rootfs directory on userdata through a bind mount instead of Arch
    init=/usr/lib/systemd/systemd
    if [ "$(cat /tmp/tetris-root 2>/dev/null)" = exherbo ]; then
        ex=$nr/var/lib/tetris-exherbo/rootfs
        mkdir -p /exroot
        if { [ -e $ex/sbin/init ] || [ -e $ex/usr/lib/systemd/systemd ]; } && mount -o bind "$ex" /exroot; then
            # Wi-Fi calibration, copied to Arch above; give it to Exherbo too if missing
            if [ -s $nr/usr/lib/firmware/mediatek/mt6878_wifi_nvram.bin ] &&
               [ ! -e /exroot/usr/lib/firmware/mediatek/mt6878_wifi_nvram.bin ]; then
                mkdir -p /exroot/usr/lib/firmware/mediatek
                cp $nr/usr/lib/firmware/mediatek/mt6878_wifi_nvram.bin /exroot/usr/lib/firmware/mediatek/ 2>/dev/null
            fi
            nr=/exroot
            [ -e /exroot/sbin/init ] && init=/sbin/init
            log "exherbo: switch_root, $ex bind-mounted"
        else
            log "exherbo: $ex missing or bind mount failed, booting Arch"
        fi
    fi
'''
if s.count(anchor) != 1:
    sys.exit("exherbo: expected exactly one switch_root in the 7.3 init")
s = s.replace(anchor, block + "    for m in dev proc sys; do mount --move /$m $nr/$m; done\n    exec switch_root $nr $init\n")
open(path, "w").write(s)
PY
    sh -n "$1" || die "7.3 init has a syntax error after the Exherbo change"
}

rd_kind() { # rd_kind <ramdisk>: lz4-legacy | lz4 | gzip | none | unknown
    case $(od -An -tx1 -N4 "$1" | tr -d ' ') in
        02214c18) echo lz4-legacy ;;
        04224d18) echo lz4 ;;
        1f8b*) echo gzip ;;
        070701*) echo none ;;
        *) echo unknown ;;
    esac
}

rd_decompress() { # rd_decompress <ramdisk> <out cpio>
    case $(rd_kind "$1") in
        lz4-legacy|lz4) lz4 -d -q "$1" "$2" ;;
        gzip) gzip -dc "$1" > "$2" ;;
        none) cp "$1" "$2" ;;
        *) return 1 ;;
    esac
}

bootmenu_present() { # bootmenu_present <vendor_boot image>: 0 if its ramdisk has the picker
    local t rc=1
    [[ -f $1 ]] || return 1
    t=$(mktemp -d)
    if python3 "$BM_VBTOOL" extract "$1" "$t/rd" 2>/dev/null && rd_decompress "$t/rd" "$t/cpio" 2>/dev/null; then
        cpio -t --quiet < "$t/cpio" > "$t/list" 2>/dev/null || true
        grep -qEx '(\./)?bin/tetris-bootpick' "$t/list" && rc=0
    fi
    rm -rf "$t"
    return $rc
}

# Repack a saved vendor_boot image with the picker added to its ramdisk. The original is
# kept as vendor_boot.img.before-bootmenu. boot.img is not changed.
bootmenu_repack_saved() { # bootmenu_repack_saved <dir> <7.3|6.1> <repo> [force 0|1]
    local d=$1 which=$2 repo=$3 force=${4:-0} t comp src=$1/vendor_boot.img
    check_image "$d/vendor_boot.img" 'VNDRBOOT' "$which saved vendor_boot"
    if (( ! force )) && bootmenu_present "$d/vendor_boot.img"; then
        info "$which: boot picker already in the saved vendor_boot.img (use --force to rebuild it)"
        return 0
    fi
    if (( force )) && [[ -f $d/vendor_boot.img.before-bootmenu ]]; then
        if [[ -f $d/boot.img && $d/boot.img -nt $d/vendor_boot.img.before-bootmenu ]]; then
            warn "$which: ignoring stale vendor_boot.img.before-bootmenu (older than boot.img)"
        else
            src=$d/vendor_boot.img.before-bootmenu
        fi
    fi
    t=$(mktemp -d)
    python3 "$BM_VBTOOL" info "$src" || { rm -rf "$t"; die "$which: cannot read the saved vendor_boot.img"; }
    python3 "$BM_VBTOOL" extract "$src" "$t/rd" || { rm -rf "$t"; die "$which: cannot extract the ramdisk"; }
    comp=$(rd_kind "$t/rd")
    [[ $comp != unknown ]] || { rm -rf "$t"; die "$which: unknown ramdisk compression"; }
    rd_decompress "$t/rd" "$t/cpio" || { rm -rf "$t"; die "$which: ramdisk decompression failed"; }
    mkdir -p "$t/root"
    (cd "$t/root" && cpio -idm --quiet < "$t/cpio") || { rm -rf "$t"; die "$which: cpio unpack failed"; }
    [[ -f $t/root/init ]] || { rm -rf "$t"; die "$which: no /init in the ramdisk"; }
    bootmenu_add_files "$t/root" "$repo" "$which"
    (cd "$t/root" && find . | sort | cpio -o -H newc -R 0:0 --quiet) > "$t/new.cpio" || { rm -rf "$t"; die "$which: cpio pack failed"; }
    case $comp in
        lz4-legacy) lz4 -l -12 -q "$t/new.cpio" "$t/new.rd" ;;
        lz4) lz4 -12 -q "$t/new.cpio" "$t/new.rd" ;;
        gzip) gzip -9 -c "$t/new.cpio" > "$t/new.rd" ;;
        none) cp "$t/new.cpio" "$t/new.rd" ;;
    esac
    python3 "$BM_VBTOOL" replace "$src" "$t/new.rd" "$t/vendor_boot.img" || { rm -rf "$t"; die "$which: repacking vendor_boot failed"; }
    check_image "$t/vendor_boot.img" 'VNDRBOOT' "$which repacked vendor_boot"
    bootmenu_present "$t/vendor_boot.img" || { rm -rf "$t"; die "$which: repacked vendor_boot does not contain the boot picker"; }
    if [[ -b $VB_PART ]] && (( $(stat -c%s "$t/vendor_boot.img") > $(part_size "$VB_PART") )); then
        rm -rf "$t"; die "$which: repacked vendor_boot does not fit into vendor_boot_b"
    fi
    [[ -f $d/vendor_boot.img.before-bootmenu ]] || cp -p "$d/vendor_boot.img" "$d/vendor_boot.img.before-bootmenu"
    install -m644 "$t/vendor_boot.img" "$d/vendor_boot.img"
    (cd "$d" && sha256sum vendor_boot.img > vendor_boot.img.sha256)
    rm -rf "$t"
    info "$which: boot picker added to $d/vendor_boot.img (original kept as vendor_boot.img.before-bootmenu)"
}

cmd_install_bootmenu() {
    need_root install-bootmenu
    local repo flash=0 force=0 a repo_arg=""
    while [[ $# -gt 0 ]]; do
        a=$1
        case $a in
            --flash) flash=1 ;;
            --force) force=1 ;;
            --repo) repo_arg=${2:?--repo needs a directory}; shift ;;
            --repo=*) repo_arg=${1#--repo=} ;;
            *) die "install-bootmenu: unknown option $a" ;;
        esac
        shift
    done
    repo=$(find_repo "$repo_arg")
    BM_VBTOOL=$repo/fork/boot-picker/vbtool.py
    [[ -f $BM_VBTOOL ]] || die "$BM_VBTOOL not found"
    command -v clang >/dev/null || die "clang not found (pacman -S clang lld)"
    command -v lz4 >/dev/null || die "lz4 not found (pacman -S lz4)"
    command -v cpio >/dev/null || die "cpio not found (pacman -S cpio)"

    [[ -f $B61/vendor_boot.img ]] || die "no 6.1 backup in $B61; run 'sudo tetris-kernel backup-6.1' while running 6.1 first"
    bootmenu_repack_saved "$B61" 6.1 "$repo" "$force"
    if [[ -f $B73/vendor_boot.img ]]; then
        bootmenu_repack_saved "$B73" 7.3 "$repo" "$force"
    else
        info "no saved 7.3 images yet; 'build-7.3' adds the boot picker by itself"
    fi

    if (( flash )); then
        local k cur
        k=$(uname -r)
        case $k in 6.1*) cur=6.1 ;; 7.*) cur=7.3 ;; *) die "--flash: running kernel $k is neither 6.1 nor 7.x" ;; esac
        [[ -b $VB_PART ]] || die "$VB_PART is not a block device"
        # boot_b must hold the saved kernel of the running version, and vendor_boot_b either
        # the saved vendor_boot or the copy from before the boot picker was added
        d=$STATE/$cur
        vb_ok=0
        [[ $(part_prefix_sha "$VB_PART" "$d/vendor_boot.img") == "$(sha "$d/vendor_boot.img")" ]] && vb_ok=1
        if [[ -f $d/vendor_boot.img.before-bootmenu ]] &&
           [[ $(part_prefix_sha "$VB_PART" "$d/vendor_boot.img.before-bootmenu") == "$(sha "$d/vendor_boot.img.before-bootmenu")" ]]; then
            vb_ok=1
        fi
        [[ -f $d/boot.img && $(part_prefix_sha "$BOOT_PART" "$d/boot.img") == "$(sha "$d/boot.img")" && $vb_ok == 1 ]] ||
            die "--flash: boot_b + vendor_boot_b do not hold the saved $cur images; not writing"
        info "writing the $cur vendor_boot with the boot picker to vendor_boot_b (boot_b, slot a and userdata untouched)"
        write_part "$STATE/$cur/vendor_boot.img" "$VB_PART"
        echo "Reboot to see the menu:  sudo reboot"
    else
        echo
        echo "Saved images updated. To put the menu into the running kernel's vendor_boot_b:"
        echo "  sudo tetris-kernel install-bootmenu --flash"
        echo "or write the saved set as usual:  sudo tetris-kernel use 6.1   (or use 7.3)"
    fi
}

main() {
    local cmd=${1:-}
    [[ $# -gt 0 ]] && shift
    case $cmd in
        install) cmd_install "$@" ;;
        status) cmd_status "$@" ;;
        backup-6.1|backup) cmd_backup "$@" ;;
        build-7.3|build) cmd_build "$@" ;;
        use|switch) cmd_use "$@" ;;
        prepare-reboot) need_root prepare-reboot; prepare_normal_reboot ;;
        install-bootmenu|install-bootmenu-6.1) cmd_install_bootmenu "$@" ;;
        -h|--help|help|"") usage ;;
        *) usage; die "unknown command: $cmd" ;;
    esac
}
main "$@"
