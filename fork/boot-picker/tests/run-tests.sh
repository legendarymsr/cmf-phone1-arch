#!/usr/bin/env bash
# Host tests for the boot picker: builds tetris-bootmenu for x86_64 and aarch64 with
# -Wall -Wextra -Werror, checks the menu logic with scripted keys, renders the preview,
# and runs tetris-bootpick against simulated partitions (needs root for the ext4 mount).
#   bash fork/boot-picker/tests/run-tests.sh [preview.png]
set -euo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd)
OUT=${1:-/workspace/boot-picker-preview.png}
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok() { pass=$((pass+1)); echo "PASS $*"; }
bad() { fail=$((fail+1)); echo "FAIL $*"; }

echo "== build"
clang -Wall -Wextra -Werror -O2 -o "$T/bootmenu" "$HERE/tetris-bootmenu.c" && ok "x86_64 build -Wall -Wextra -Werror"
clang --target=aarch64-linux-gnu -Wall -Wextra -Werror -O2 -static -nostdlib -ffreestanding \
    -fno-stack-protector -fno-builtin -fuse-ld=lld -o "$T/bootmenu-a64" "$HERE/tetris-bootmenu.c" &&
    ok "aarch64 static build -Wall -Wextra -Werror"
llvm-readelf -h "$T/bootmenu-a64" | grep -q AArch64 && ! llvm-readelf -l "$T/bootmenu-a64" | grep -q INTERP &&
    ok "aarch64 binary is static" || bad "aarch64 binary"
bash -n "$HERE/tetris-bootpick.sh" && ok "tetris-bootpick.sh syntax"
python3 -m py_compile "$HERE/vbtool.py" && ok "vbtool.py syntax"

echo "== menu logic"
menu() { # menu <current> <expected> <label> <script...>
    local cur=$1 exp=$2 label=$3; shift 3
    printf '%s\n' "$@" > "$T/keys"
    truncate -s $((1080 * 2400 * 4)) "$T/fb.raw"
    local got
    got=$("$T/bootmenu" --current "$cur" --fb "$T/fb.raw" --keys "$T/keys" 2>/dev/null)
    [[ $got == "$exp" ]] && ok "$label (current $cur -> $got)" || bad "$label (current $cur -> $got, expected $exp)"
}
menu 7.3 7.3 "timeout boots the running kernel"
menu 6.1 6.1 "timeout boots the running kernel"
menu 7.3 6.1 "Vol- then Power" "wait 1000" "down 114" "up 114" "down 116"
menu 7.3 exherbo "Vol- twice then Power selects Exherbo" "wait 1000" "down 114" "down 114" "down 116"
menu 7.3 fastboot "Vol- three times then Power" "wait 1000" "down 114" "down 114" "down 114" "down 116"
menu 7.3 7.3 "Vol- four times wraps around" "wait 1000" "down 114" "down 114" "down 114" "down 114" "down 116"
menu 6.1 7.3 "Vol+ then Power" "wait 500" "down 115" "down 116"
menu 6.1 fastboot "Vol+ twice from 6.1" "wait 500" "down 115" "down 115" "down 116"
menu 6.1 exherbo "Vol+ three times from 6.1 selects Exherbo" "wait 500" "down 115" "down 115" "down 115" "down 116"
menu 6.1 6.1 "Vol+ four times from 6.1 wraps around" "wait 500" "down 115" "down 115" "down 115" "down 115" "down 116"
menu 7.3 6.1 "Vol- cancels the countdown" "wait 1000" "down 114" "wait 8000" "down 116"
menu 7.3 7.3 "key release alone does nothing" "wait 1000" "up 114"
menu 7.3 7.3 "keys after the timeout are ignored" "wait 4500" "down 114" "down 116"
menu 7.3 7.3 "no input devices: countdown boots current" "nodes 0"
menu 7.3 7.3 "no display: running kernel at once" "fb 0" "down 114" "down 116"
# stderr tells tetris-bootpick how the choice was made (one-shot Exherbo marker)
reason() { # reason <expected> <label> <args...>
    local exp=$1 label=$2; shift 2
    local got
    got=$("$T/bootmenu" "$@" 2>&1 >/dev/null | sed -n 's/^tetris-bootmenu: reason //p' | tail -n 1)
    [[ $got == "$exp" ]] && ok "$label (reason $got)" || bad "$label (reason $got, expected $exp)"
}
truncate -s $((1080 * 2400 * 4)) "$T/fb.raw"
printf 'wait 1000\ndown 116\n' > "$T/keys"
reason key "Power press is reported as key" --current 7.3 --fb "$T/fb.raw" --keys "$T/keys"
printf '' > "$T/keys"
reason timeout "countdown is reported as timeout" --current 7.3 --fb "$T/fb.raw" --keys "$T/keys"
printf 'fb 0\n' > "$T/keys"
reason nodisplay "no display is reported as nodisplay" --current 7.3 --fb "$T/fb.raw" --keys "$T/keys"
menu 6.1 6.1 "no display: running kernel at once" "fb 0"

echo "== real countdown timing"
truncate -s $((1080 * 2400 * 4)) "$T/fb.raw"
t0=$(date +%s%N)
got=$("$T/bootmenu" --current 6.1 --fb "$T/fb.raw" 2>/dev/null)
t1=$(date +%s%N)
ms=$(( (t1 - t0) / 1000000 ))
[[ $got == 6.1 && $ms -ge 3800 && $ms -le 6000 ]] && ok "4 s countdown took ${ms} ms and chose $got" || bad "countdown ${ms} ms -> $got"

echo "== render"
truncate -s $((1080 * 2400 * 4)) "$T/fb.raw"
"$T/bootmenu" --render "$T/fb.raw" --current 7.3
python3 - "$T/fb.raw" "$OUT" <<'PY'
import sys
from PIL import Image
d = open(sys.argv[1], "rb").read()
im = Image.frombytes("RGBA", (1080, 2400), d, "raw", "BGRA")
assert im.getpixel((5, 5))[:3] == (0x1a, 0x1b, 0x26), im.getpixel((5, 5))
colors = im.convert("RGB").getcolors(1 << 20)
assert len(colors) > 8, "render looks empty"
im.convert("RGB").save(sys.argv[2])
print(f"preview: {sys.argv[2]} ({len(colors)} colors)")
PY
ok "preview rendered"
truncate -s $((1080 * 2400 * 2)) "$T/fb16.raw"
"$T/bootmenu" --render "$T/fb16.raw" --bpp 16 --current 6.1 && ok "16 bpp render"

echo "== switching logic"
if [[ $(id -u) == 0 ]]; then
    bash "$HERE/tests/test-bootpick.sh" || fail=$((fail+1))
else
    sudo -n bash "$HERE/tests/test-bootpick.sh" || fail=$((fail+1))
fi

echo
echo "menu/build checks: $pass passed, $fail failed"
[[ $fail == 0 ]]
