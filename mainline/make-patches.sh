#!/usr/bin/env bash
# Regenerates patches/mainline/ from a clean mainline tree (apply-to-tree.sh, then git diff):
#   0001 device-tree bindings and headers
#   0002 drivers and their headers with their Kconfig, Makefile and MAINTAINERS entries
#   0003 MT6878 SoC dtsi, the phone's board dts and the tetris.config fragment
#   mainline/make-patches.sh <clean-linux-tree>
set -euo pipefail
R=$(realpath "$(dirname "$0")/..")
T=$(realpath "${1:?usage: make-patches.sh <clean-linux-tree>}")
OUT=$R/patches/mainline

"$R/mainline/apply-to-tree.sh" "$T"
cd "$T"
git add -N .
mkdir -p "$OUT"
rm -f "$OUT"/*.patch
git diff -- Documentation/devicetree/bindings include/dt-bindings \
    > "$OUT/0001-dt-bindings-cmf-phone-1-bindings.patch"
git diff -- drivers sound include/linux MAINTAINERS > "$OUT/0002-cmf-phone-1-drivers.patch"
git diff -- arch/arm64/boot/dts/mediatek arch/arm64/configs \
    > "$OUT/0003-arm64-dts-mediatek-add-mt6878-and-nothing-tetris.patch"
ls -l "$OUT"
