#!/usr/bin/env bash
# Build the KernelSU/Magisk module zip from this directory.
#   ./build-zip.sh [output.zip]      (default: ./cmf-phone1-arch-ksu.zip, next to this script)
# The installer is not stored in this folder: the single copy lives in
# ../installer/install-cmf-arch.sh and is packed into the zip as install-cmf-arch.sh.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
installer=$here/../installer/install-cmf-arch.sh
out=${1:-$here/cmf-phone1-arch-ksu.zip}
out=$(realpath -m "$out")
[ -f "$installer" ] || { echo "missing $installer" >&2; exit 1; }
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
cp -a "$here/module.prop" "$here/customize.sh" "$here/action.sh" "$here/system" "$here/META-INF" "$stage/"
cp "$installer" "$stage/install-cmf-arch.sh"
chmod 0755 "$stage/install-cmf-arch.sh" "$stage/action.sh" "$stage/system/bin/cmf-arch-install" \
    "$stage/META-INF/com/google/android/update-binary"
rm -f "$out"
(cd "$stage" && zip -qr -X "$out" module.prop customize.sh action.sh install-cmf-arch.sh system META-INF)
unzip -l "$out"
