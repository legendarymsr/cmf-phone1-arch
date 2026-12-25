#!/usr/bin/env bash
# alacritty-mesa.sh - make Alacritty start from the nothing-de app drawer.
# The session exports libhybris' LD_LIBRARY_PATH / HYBRIS_LD_LIBRARY_PATH / LD_PRELOAD and
# __EGL_VENDOR_LIBRARY_FILENAMES, and libhybris EGL is GLES-only, so desktop GL apps such as
# Alacritty fail to start. This user desktop entry unsets those variables so Alacritty runs
# on Mesa instead. Only ~/.local/share/applications/Alacritty.desktop is written.
set -euo pipefail

SRC=/usr/share/applications/Alacritty.desktop
DIR=${XDG_DATA_HOME:-$HOME/.local/share}/applications
DST=$DIR/Alacritty.desktop
UNSET='env -u LD_LIBRARY_PATH -u HYBRIS_LD_LIBRARY_PATH -u LD_PRELOAD -u __EGL_VENDOR_LIBRARY_FILENAMES'

mkdir -p "$DIR"
if [[ -f $DST ]] && ! grep -qF "$UNSET" "$DST"; then
    cp -n "$DST" "$DST.bak"
    echo "backed up existing $DST to $DST.bak"
fi

if [[ -f $SRC ]]; then
    # keep the packaged entry (actions, icons, ...) and prefix every Exec= line
    awk -v pre="$UNSET " '
        /^Exec=/ {
            line = substr($0, 6)
            if (index(line, pre) != 1) line = pre line
            print "Exec=" line
            next
        }
        { print }
    ' "$SRC" > "$DST"
else
    cat > "$DST" <<EOF
[Desktop Entry]
Type=Application
Name=Alacritty
GenericName=Terminal
Comment=A fast, cross-platform, OpenGL terminal emulator
Exec=$UNSET alacritty
TryExec=alacritty
Icon=Alacritty
Terminal=false
Categories=System;TerminalEmulator;
EOF
fi

command -v update-desktop-database >/dev/null && update-desktop-database "$DIR" || true
echo "installed $DST:"
grep '^Exec=' "$DST"
