# fork/hyprland/ — mobile Tokyo Night Hyprland for mainline 7.3

A touch-friendly Hyprland setup for the CMF Phone 1 (`nothing-tetris`) on the
**mainline 7.3** kernel, where the display (Samsung S6E8FC3X02, 1080x2400 @ 120 Hz,
`mediatek-drm`) and the Mali-G615 GPU (`panthor` + Mesa) are native DRM/KMS.

On 6.1 the desktop is still **nothing-de**, started by `tetris-phosh.service`. Nothing
about 6.1 changes: the new session only starts on kernel 7.x.

The Hyprland config is written in **Lua**. Since Hyprland 0.55 hyprlang is deprecated in
favour of Lua, and the config file is `~/.config/hypr/hyprland.lua`
([wiki](https://wiki.hypr.land/0.56.0/Configuring/Start/),
[example](https://github.com/hyprwm/Hyprland/blob/main/example/hyprland.lua)).
Arch Linux ARM ships `hyprland` **0.57.2-5** (aarch64, extra), which reads
`hyprland.lua` and includes `start-hyprland` and the Lua LSP stubs in
`/usr/share/hypr/stubs/`.

## Install (from Arch on the phone)

Works while running 6.1 (before switching) or on a permanent 7.3 install.
Don't install it during the safe 7.3 test boot: that root is read-only with changes in
RAM, so the install would disappear on reboot.

```sh
cd ~/cmf-phone1-arch || git clone https://github.com/legendarymsr/cmf-phone1-arch.git ~/cmf-phone1-arch
cd ~/cmf-phone1-arch && git pull
sudo bash fork/hyprland/install.sh
sudo tetris-kernel use 7.3
sudo reboot
```

Back to 6.1 and nothing-de:

```sh
sudo tetris-kernel use 6.1 && sudo reboot
```

`install.sh`:

- installs `hyprland`, `waybar`, `fuzzel`, `mako`, `alacritty`,
  `ttf-jetbrains-mono-nerd`, `noto-fonts`, `libnotify`, `wireplumber`,
  `brightnessctl` and `dbus` with `pacman -S --needed`. `wvkbd` is not in the
  Arch Linux ARM repos (AUR only), so it installs `squeekboard` if neither keyboard is
  present. A package failure is reported but doesn't stop the install.
- **never overwrites an existing config silently.** If
  `~/.config/hypr/hyprland.lua`, `~/.config/waybar/config.jsonc`,
  `~/.config/waybar/style.css`, `~/.config/fuzzel/fuzzel.ini` or
  `~/.config/mako/config` already exists and differs, it is moved to
  `<file>.bak.<YYYYmmdd-HHMMSS>` and the backup path is printed. Files that are already
  identical are left alone. Existing system files under `/usr/local/bin` and
  `/etc/systemd/system` are copied to `*.bak.<timestamp>` before being replaced.
- installs `tetris-toggle-osk`, `tetris-power-menu` and `cmf-hyprland-session`
  into `/usr/local/bin/`.
- installs and enables `cmf-hyprland-73.service`, installs the
  `tetris-phosh.service.d/10-kernel-61-only.conf` drop-in, and runs
  `systemctl daemon-reload`.

## What starts on which kernel

| | kernel 6.1 | mainline 7.3 |
|---|---|---|
| `tetris-phosh.service` (nothing-de) | runs as before | skipped by the drop-in `ConditionKernelVersion=<7` |
| `cmf-hyprland-73.service` (Hyprland) | skipped by `ConditionKernelVersion=>=7` | starts Hyprland as `alarm` on tty1 |

`cmf-hyprland-73.service` is deliberately **not** named `tetris-*.service`: the 7.3
test init (`mainline/test/boot73/init`) masks every `tetris-*.service` except
`tetris-phosh.service`. It copies the session setup of `tetris-phosh.service`:
`User=alarm`, `PAMName=login`, a TTY (`/dev/tty1`), and `ExecStartPre=+/usr/bin/chvt 1`
so logind activates the session and grants access to `/dev/dri`. nothing-de uses tty7
because it switches away from the tty1 getty; this service conflicts with
`getty@tty1.service` instead.

SSH (`sshd`) and NetworkManager are not touched, so SSH over Wi-Fi still works on 7.3.

## Files

| File | Installed as |
|---|---|
| `hyprland.lua` | `~/.config/hypr/hyprland.lua` |
| `waybar/config.jsonc`, `waybar/style.css` | `~/.config/waybar/` |
| `fuzzel/fuzzel.ini` | `~/.config/fuzzel/fuzzel.ini` |
| `mako/config` | `~/.config/mako/config` |
| `scripts/toggle-osk.sh` | `/usr/local/bin/tetris-toggle-osk` |
| `scripts/power-menu.sh` | `/usr/local/bin/tetris-power-menu` |
| `scripts/cmf-hyprland-session.sh` | `/usr/local/bin/cmf-hyprland-session` |
| `systemd/cmf-hyprland-73.service` | `/etc/systemd/system/cmf-hyprland-73.service` |
| `systemd/tetris-phosh-61-only.conf` | `/etc/systemd/system/tetris-phosh.service.d/10-kernel-61-only.conf` |

### Hyprland (`hyprland.lua`)

- `1080x2400@120`, portrait, scale **2.5** (1080 / 2.5 = 432 logical px wide).
  Change `scale = 2.5` in the `hl.monitor` block: **3** for a larger UI, **2** for a
  denser one. If the panel refuses that mode, the commented fallback uses
  `mode = "preferred"`.
- dwindle layout with `force_split = 2` and `preserve_split = true`. On a tall screen
  dwindle splits top/bottom, so windows stack vertically instead of forming narrow columns.
- Tokyo Night colours, rounded corners, thin blue/purple active border, no Hyprland logo
  or splash, plain `#1a1b26` background.
- Touchscreen enabled (`input.touchdevice.enabled = true`).
- Starts `waybar`, `mako` and the on-screen keyboard (hidden) and updates the
  D-Bus/systemd activation environment.
- Wayland environment for apps: `MOZ_ENABLE_WAYLAND`, `QT_QPA_PLATFORM`,
  `GDK_BACKEND`, `SDL_VIDEODRIVER`.

### Bars, launcher, notifications

- **Top bar:** clock and Wi-Fi on the left, volume (tap to mute), battery/charging percentage
  and power button on the right. The centre stays empty for the punch-hole camera, and the
  bar has side margins so the rounded corners do not crowd the clock and power icon.
- **Bottom dock:** big buttons for **Apps** (fuzzel), **Term** (alacritty), **Keys**
  (on-screen keyboard), workspaces **1–4**, and **Close**.
- fuzzel: large font and rows, near the top, sized to fit the 432 logical px width with
  margins on both sides.
- mako: top-centre, tap to dismiss.

### Controls

| Input | Action |
|---|---|
| Volume up / down | volume ±5% (`wpctl`) |
| Volume mute (if the key exists) | mute toggle |
| Power key, short press | screen off / on (DPMS). Touching the screen turns it on again |
| Power key, long press | power menu |
| Top bar ⏻ | power menu |
| `SUPER + Return` | alacritty |
| `SUPER + D` | fuzzel |
| `SUPER + Q` | close the active window |
| `SUPER + K` | toggle the on-screen keyboard |
| `SUPER + P` | power menu |
| `SUPER + 1..4` / `SUPER + SHIFT + 1..4` | switch workspace / move window there |
| `SUPER + V`, `SUPER + F` | float toggle, fullscreen toggle |

The phone's logind config sets `HandlePowerKey=ignore`, so the power key reaches Hyprland.

The power menu offers Screen off, Switch to kernel 6.1 & reboot (only if
`tetris-kernel` is installed), Reboot, Power off and Exit Hyprland. "Switch to 6.1"
uses `sudo -n`; if sudo needs a password it shows a notification telling you to run
`sudo tetris-kernel use 6.1 && sudo reboot` from a terminal or SSH.

The keyboard toggle uses `wvkbd-mobintl` (Tokyo Night colours) if installed, otherwise
squeekboard through its D-Bus interface (`sm.puri.OSK0`). squeekboard normally pops up by
itself when a text field is focused.

## Uninstall

```sh
cd ~/cmf-phone1-arch
sudo bash fork/hyprland/install.sh --uninstall
```

This disables and removes `cmf-hyprland-73.service` and removes the
`tetris-phosh.service` drop-in, so nothing-de starts on 7.3 again (in software rendering).
Configs, helper scripts and backups are left in place.
