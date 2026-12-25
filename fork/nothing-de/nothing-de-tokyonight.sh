#!/usr/bin/env bash
# nothing-de-tokyonight.sh - Tokyo Night rice for nothing-de (Nothing_Wayland).
#   * backs up /usr/share/nothing-de/shell/nothing_de/theme.py to theme.py.bak (cp -n,
#     so an existing backup is never overwritten) and sets PALETTES["dark"] to Tokyo Night
#   * merges theme/accent/style into ~/.config/nothing-de/config.json, keeping every other key
#   * checks the patched theme.py with py_compile and restarts tetris-phosh
# Safe to re-run.
set -euo pipefail

THEME=/usr/share/nothing-de/shell/nothing_de/theme.py
CFG_DIR=${XDG_CONFIG_HOME:-$HOME/.config}/nothing-de
CFG=$CFG_DIR/config.json

[[ -f $THEME ]] || { echo "!! $THEME not found (is nothing-de installed?)" >&2; exit 1; }

sudo cp -n "$THEME" "$THEME.bak"

sudo python3 - "$THEME" <<'PY'
import re, sys
path = sys.argv[1]
src = open(path, encoding="utf-8").read()
dark = '''    "dark": {
        "bg": "#1A1B26", "surface": "#16161E", "card": "#24283B",
        "card_hi": "#292E42", "border": "#414868", "fg": "#C0CAF5",
        "muted": "#565F89", "dim": "#3B4261", "glass": "rgba(26,27,38,0.84)",
        "scrim": "rgba(15,15,20,0.50)",
    },'''
new, n = re.subn(r'    "dark": \{.*?\n    \},', lambda m: dark, src, count=1, flags=re.S)
if n != 1:
    sys.exit('!! could not find PALETTES["dark"] in ' + path)
if new != src:
    open(path, "w", encoding="utf-8").write(new)
print("theme.py: PALETTES[\"dark\"] set to Tokyo Night")
PY

mkdir -p "$CFG_DIR"
python3 - "$CFG" <<'PY'
import json, os, sys
path = sys.argv[1]
cfg = {}
if os.path.exists(path):
    text = open(path, encoding="utf-8").read().strip()
    if text:
        cfg = json.loads(text)
    # keep a copy of the config as it was before the first Tokyo Night run
    bak = path + ".bak"
    if not os.path.exists(bak):
        open(bak, "w", encoding="utf-8").write(text + ("\n" if text else ""))
if not isinstance(cfg, dict):
    sys.exit("!! " + path + " is not a JSON object")
cfg["theme"] = "dark"
cfg["accent"] = "#7AA2F7"
cfg["accent_auto"] = False
style = cfg.get("style")
if not isinstance(style, dict):
    style = {}
style.update({"radius": 0.9, "glass": 0.25, "font": "mono"})
cfg["style"] = style
tmp = path + ".tmp"
with open(tmp, "w", encoding="utf-8") as f:
    json.dump(cfg, f, indent=2, ensure_ascii=False)
    f.write("\n")
os.replace(tmp, path)
print("config:", path, "merged (other keys kept)")
PY

sudo python3 -m py_compile "$THEME" && echo "Tokyo Night theme OK"
pkill -f nothing-settings 2>/dev/null || true
sudo systemctl restart tetris-phosh
