#!/bin/sh
# Install the Tokyo Night phone theme for Dillo (backs up existing files)
set -e
R=https://raw.githubusercontent.com/legendarymsr/cmf-phone1-arch/main/fork/exherbo/dillo
mkdir -p "$HOME/.dillo"
for f in dillorc style.css; do
  [ -e "$HOME/.dillo/$f" ] && cp "$HOME/.dillo/$f" "$HOME/.dillo/$f.bak.$(date +%s)"
  curl -fsSL "$R/$f" -o "$HOME/.dillo/$f"
done
pkill -x dillo 2>/dev/null || true
DISPLAY=${DISPLAY:-:0} nohup dillo >/dev/null 2>&1 &
echo "Dillo dark theme installed and restarted"
