#!/usr/bin/env bash
# Build the KernelSU/Magisk module zip from this directory.
#   ./build-zip.sh [output.zip]      (default: ../cmf-phone1-arch-ksu.zip)
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
out=${1:-$here/../cmf-phone1-arch-ksu.zip}
out=$(realpath -m "$out")
cp "$here/../install-cmf-arch.sh" "$here/install-cmf-arch.sh"
chmod 0755 "$here/install-cmf-arch.sh" "$here/action.sh" "$here/system/bin/cmf-arch-install" \
    "$here/META-INF/com/google/android/update-binary" "$here/build-zip.sh"
rm -f "$out"
(cd "$here" && zip -qr -X "$out" module.prop customize.sh action.sh install-cmf-arch.sh system META-INF)
unzip -l "$out"
