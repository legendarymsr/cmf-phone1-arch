# Arch Linux ARM + Phosh on the CMF Phone 1

Arch Linux ARM with the Nothing shell (or Phosh) on the **CMF Phone 1** by Nothing
(codename **Tetris**, MediaTek Dimensity 7300 / MT6878). It runs on Nothing's own
Android kernel (6.1) with the MediaTek vendor drivers. The Android hardware
abstraction layers for GPU, modem and camera run in a small Halium container and are
used through [libhybris](https://github.com/libhybris/libhybris).

> **Status: early preview, for people who know fastboot and Linux.** Installing wipes
> the phone's data. Standby does not work yet, so battery life is short. Read
> [Risks](#risks) before you start.

> **Documentation:** a detailed technical description for beginners and developers is in
> [docs/](docs/README.md): basics, architecture, every script, troubleshooting and glossary.
> **🇬🇧 English** (default) · [🇩🇪 Deutsch](docs/de/README.md)

## What works

| Area | Status | Notes |
|---|---|---|
| Boot, display, touch | ✅ | Nothing kernel 6.1 + vendor modules, Arch on `userdata`, Android stays on slot a |
| Phosh on the GPU | ✅ | Mali-G615 through our wlroots **hwcomposer backend** (libhybris); software fallback built in |
| GPU apps | ✅ | GTK apps render on the Mali GPU via libhybris EGL (`android_wlegl`) |
| Vulkan on the GPU | ✅ | Mali Vulkan 1.3 via libhybris plus `tetris-vk-compat` (push descriptors, vertex divisor); Minecraft runs on it (`tetris-vulkan`). Desktop OpenGL (Zink) not yet |
| Auto-rotation | ✅ | Touch follows the rotation |
| Sensors | ✅ | Accelerometer, light, proximity: read straight from the SCP sensor hub (`tetris-sensors`, drop-in for iio-sensor-proxy) |
| WLAN | ✅ | MediaTek gen4m driver |
| Bluetooth | ✅ | |
| Battery / charging | ✅ | The level goes to 100 % at end of charge (kernel gauge, patch `0005`) |
| Audio (speaker, mic) | ✅ | UCM config. The phone has no 3.5 mm jack; analog headsets via a passive USB-C adapter should be detected (codec "Headset Jack"), untested |
| Vibration | ✅ | RT6010 haptic driver, a mainline-style port in `mainline/`. It claims the chip at boot and exposes the motor as a force-feedback input device, which feedbackd uses directly. The old `tetris-vibra` bridge only runs if the port is not built |
| Torch | ✅ | Phosh quick setting. The flash LED driver is a mainline-style port in `mainline/` (`leds-lm3644`): it claims the chip at boot and registers the LED class device `white:torch` (torch = `brightness`, flash = `flash_strobe`). The old `tetris-torch` bridge (uleds over the vendor V4L2 subdevices) only runs if the port is not built |
| Screenshots | ✅ | Hold both volume keys (`tetris-screenshot`, saved to `~/Pictures/Screenshots`) |
| Cameras | ✅ | Main (50 MP), front, and the rear IR depth sensor; own app **Kamera** with an IR false-colour mode |
| Mobile data (LTE) | ✅ | ModemManager with our plugin for the MediaTek modem, IPv4 + IPv6; works without configuring an APN |
| SIM PIN, SMS receive | ✅ | Chats (Chatty) |
| SMS send | ✅ | Chats (Chatty) |
| Calls | ❌ | Outgoing calls connect, but without audio; incoming calls exist only on MediaTek's MIPC channel, not on AT, so ModemManager never sees them. Details in `rootfs/src/tetris-mipc`. Help welcome |
| Standby (suspend) | ❌ | The SoC hangs in deep sleep. The screen can still turn off, but the CPU stays awake |
| GPS | 🟡 | MediaTek GNSS HAL + `tetris-gnss` feed geoclue (receiver on only while an app asks). Satellites are found, a first fix not confirmed yet |
| Fingerprint | ✅ | Under-display sensor unlocks the Phosh lock screen (`tetris-fpd`), tested with the vendor touch driver and with the mainline touch port. Enroll with the app "Fingerabdruck einrichten" (hints, touches left) or `sudo tetris-fp enroll`. Goodix HAL + Trustonic TEE, two kernel patches. The whole screen brightens while scanning. The phone has no NFC |

## How it is put together

- **Kernel:** Nothing's open source kernel and MediaTek vendor modules
  ([NothingOSS](https://github.com/NothingOSS)), built with Android's clang and plain
  `make`. There are a few small patches in `patches/kernel*`.
- **Boot:** The kernel goes to `boot_b`. A small busybox initramfs goes into
  `vendor_boot_b`; it loads the vendor modules in stock order and mounts the Arch rootfs
  from `userdata`. Slot a keeps Nothing OS. The bootloader has no `fastboot boot`, so
  every test means flashing slot b.
- **Halium container (LXC):** a LuneOS Halium 16 GSI runs the vendor HALs: gralloc,
  composer, modem (`ccci_mdinit`), camera, power, codec2 and GNSS. It runs in its own network
  namespace and cannot suspend the host.
- **GPU:** a wlroots 0.20 **hwcomposer backend**, a gralloc allocator and
  `android_wlegl` client buffers (`patches/wlroots/`). phoc composites on the Mali GPU
  and hands frames to Android's composer HAL.
- **Modem:** a tty bridge kernel module (`tetris_mdtty`) and a ModemManager plugin for
  MediaTek's AT and data interface (`patches/modemmanager/tetris`).
- **Own services** (`rootfs/overlay`, `rootfs/src`): Phosh session with GPU/software
  selection and crash guard, `tetris-sensors`, `tetris-vibra`, `tetris-torch`, the
  camera stack (`tetris-camera`), the **Kamera** app (Camera2 NDK via libhybris) and
  `tetris-gnss` (GPS NMEA for geoclue).

## Building and installing

You need an x86_64 Linux PC (developed on Arch Linux) and the phone with an
**unlocked bootloader**.

### Graphical installer (recommended)

`installer/tetris_installer.py` runs the scripts below in the right order and shows
progress and the log in a small window. It checks the tools and input files first,
asks for confirmation before anything that deletes data (type `LOESCHEN`) and keeps the
sudo password in memory only.

```sh
sudo pacman -S tk                          # Tkinter, once
python3 installer/tetris_installer.py      # from anywhere in the repository
```

Options: `--dry-run` (window, runs nothing), `--print-plan --mode full --profile phone
--halium <system.img>` (prints the steps). Details: [installer/README.md](installer/README.md).

The steps by hand are below.

### Inputs you have to get yourself

These are not in the repository: they are proprietary, or too large to include.

| Path | What |
|---|---|
| `firmware/Tetris_B4.1-260928-1140/images/` | Stock Nothing OS **B4.1** fastboot images (`vendor_boot.img`, `vendor.img`, ...) for Tetris |
| `toolchain/clang-r487747c/` | Android clang **r487747c** (AOSP `prebuilts/clang/host/linux-x86`), the same version Nothing uses |
| `downloads/alarm/` | `ArchLinuxARM-aarch64-latest.tar.gz` and the static `busybox` from Arch Linux ARM's `busybox` package (unpack it so that `downloads/alarm/usr/bin/busybox` exists) |
| Halium image | LuneOS `halium-luneos-16.0-20261017-1-halium_arm64` from [webOS-ports/halium-images](https://github.com/webOS-ports/halium-images); you need the unpacked `system.img` |

Host packages: `android-tools` (fastboot, mkbootimg), `arch-install-scripts`,
`qemu-user-static-binfmt`, `erofs-utils`, `lz4`, `cpio`, `e2fsprogs`, `git`, `curl`.

### Steps

```sh
scripts/fetch-sources.sh          # Nothing kernel sources + our patches into src/
scripts/build-kernel.sh           # kernel, vendor modules, out-of-tree modules
scripts/build-debug-boot.sh       # boot_b / vendor_boot_b / init_boot_b images
sudo scripts/build-rootfs.sh      # out/rootfs.simg (Arch Linux ARM + overlay)
```

Then flash, with the phone in fastboot (Power + Volume down):

```sh
# Optional, from a clean state: stock B4.1 on both slots, AVB off (needed for our kernel)
scripts/flash-stock.sh firmware/Tetris_B4.1-260928-1140/images
fastboot flash userdata out/rootfs.simg     # wipes all Android data
scripts/flash-debug-b.sh                    # our kernel + initramfs to slot b, boot it
```

After the first boot the **screen stays black**. That is expected: Arch's stock
wlroots lacks phoc's layer-shell patch, and Phosh exits. The second stage fixes this.
The phone is reachable over USB at `172.16.42.1`. Give the PC side a static
`172.16.42.2/24`, e.g. `nmcli c add type ethernet con-name tetris-usb match.driver cdc_ncm
ipv4.method manual ipv4.addresses 172.16.42.2/24 ipv6.method ignore`. Give it internet (`sudo
scripts/host-nat.sh up` shares the PC's connection over USB) and run the second stage.
It builds libhybris, wlroots and the ModemManager plugin on the phone and installs the
Halium image:

```sh
scripts/setup-phone.sh /path/to/halium/system.img
```

The user is `alarm` with password `alarm`. **Change it** (`passwd`), because SSH is on.

## Server and desktop profiles

Besides the phone (Phosh) the phone can boot as a **server** (headless: Docker, local
AI models, SSH) or as a **desktop** (GNOME over RDP, on the GPU). Two ways to switch:

- **One boot only:** the app **Startmodus** (`tetris-modes`, in the Nothing shell and in
  Phosh) shows where the phone will be reachable (SSH, RDP with password) and reboots into
  that profile; it also picks the phone's shell (Nothing shell or Phosh, `tetris-shell@`). The boot after that is the phone again: a short press on the
  power key reboots back. Under the hood `/var/lib/tetris-mode/once` is read by a systemd
  generator (`system-generators/tetris-mode-once`) that sets up the profile under `/run`
  only (runtime masks of the phone services, default target, WLAN power save off, power
  key = reboot); `tetris-mode-once-done.service` deletes the file during that boot.
- **For good:** `sudo tetris-mode server|desktop|phone` (`--with-modem` keeps mobile
  data), then reboot.

Both need the profile installed once (`scripts/setup-server.sh`, `scripts/setup-desktop.sh`,
see below); the apps say so otherwise.

### Server profile

The phone as a small always-on server: no Phosh, panel off, reachable over USB and WLAN,
runs Docker containers and local AI models (Ollama).

| | |
|---|---|
| Kernel | Docker options on top of the phone config (`kernel/linux.config`, "Server profile"): nftables + iptables compat, `br_netfilter`, `xt_addrtype`, IPv6 NAT, CFS bandwidth (`--cpus`), IPVS, VXLAN/IPVLAN |
| Display | `tetris-display-off` switches the panel off (DRM DPMS) and holds DRM master |
| Network | USB: `172.16.42.1` (as before). WLAN: NetworkManager, power save **off** (it delays incoming connections by a beacon interval; the phone's default "on" lives in `/usr/lib/NetworkManager/conf.d` so `/run` and `/etc` can override it). mDNS name `tetris.local` (Avahi) |
| SSH | Keys only over WLAN, password too over the USB cable (`etc/ssh/sshd_config.d/50-tetris-server.conf`). The project key and the PC user's keys are installed |
| Docker | `overlay2` on the ext4 rootfs, logs capped at 3 × 10 MB per container, `live-restore`. `alarm` is in the `docker` group |
| AI | Ollama as a container (`/opt/tetris-server/ai/compose.yaml`, `tetris-ai.service`), API on port 11434, CPU only. Optional web chat (Open WebUI, port 3000) |
| Memory | zram swap (half the RAM, zstd), `systemd-oomd`. The Halium container stays off (frees its RAM) unless you keep the modem |
| Off | Phosh, sensors, vibration, torch, GPS, fingerprint, Bluetooth, modem (keep it with `--with-modem`) |

#### Setting it up

The kernel of this tree must be on slot b first (all modules are rebuilt, `vendor_boot_b` too):

```sh
scripts/build-kernel.sh && scripts/build-debug-boot.sh
scripts/flash-debug-b.sh            # phone in fastboot
```

Then either convert the installed phone (keeps `userdata`; needs internet on the phone).
The new kernel refuses the old modules in the rootfs, so push the new ones first:

```sh
scripts/push-modules.sh             # modules matching the flashed kernel
scripts/setup-server.sh             # or --with-modem for mobile data as uplink
```

or build a fresh server image: `sudo PROFILE=server scripts/build-rootfs.sh` and flash
it to `userdata` as described above (the second stage, `setup-phone.sh`, is only needed
for the phone profile and for the modem).

#### Using it

```sh
ssh alarm@tetris.local                               # or alarm@172.16.42.1 over USB
docker context create tetris --docker host=ssh://alarm@tetris.local
docker --context tetris run --rm hello-world         # Docker from the PC, runs on the phone
docker --context tetris exec -it ollama ollama pull qwen3:1.7b
curl http://tetris.local:11434/api/generate -d '{"model":"qwen3:1.7b","prompt":"Hallo"}'
```

- `tetris.local` needs mDNS on the PC (`nss-mdns`, `mdns_minimal` in `/etc/nsswitch.conf`);
  without it use the WLAN address.
- The first boot pulls the Ollama image (~3 GB, takes a while); `journalctl -u tetris-ai`.
- Images must be `linux/arm64`. For x86-only images, build arm64 ones yourself
  (`docker buildx build --platform linux/arm64`).
- AI models run on the CPU (4 × Cortex-A78 + 4 × Cortex-A55). Models of 1–4 B
  parameters in Q4 are practical; RAM decides the upper limit. Pull models with
  `tetris-ollama-pull <model>`: it pins them to 4 threads, ~20 % faster than Ollama's
  default of 8 (the A55 cores hold the A78 ones back). qwen3:1.7b: ~12 tokens/s.
- **GPU (experimental):** the vendor Mali driver works through libhybris for OpenCL 3.0
  and Vulkan 1.3. llama.cpp's OpenCL backend only accepts Adreno/Intel, its Vulkan
  backend is generic: `pkgbuilds/build-llama-vulkan.sh` (on the phone) builds it,
  `tetris-llama llama-bench -m model.gguf -ngl 99` runs it (container must be up for
  `/vendor`). The GPU is small (2 cores, 1 GHz), so don't expect miracles; token
  generation is limited by memory bandwidth on both. The MediaTek APU (NPU) only works
  with NeuroPilot-compiled models under Android, and its kernel drivers hang here.
- The phone runs on the charger all the time: keep it cool and out of direct sun.
- Back to the phone: `sudo tetris-mode phone && sudo reboot`.

### Desktop profile

The server profile plus a full GNOME desktop that you use over **RDP** from a PC, tablet
or another phone (Remmina, FreeRDP, Windows' Remote Desktop, Microsoft's RDP apps). The
panel stays off; GNOME runs as a headless session of `alarm`, **renders on the Mali GPU**
(libhybris), and RDP streams it with H.264/RemoteFX.

| | |
|---|---|
| Kernel | Everything from the server profile, plus a backport of `SO_PEERPIDFD` from Linux 6.5 (`patches/kernel/0001`). GNOME 49+ needs peer pidfds from dbus-broker: without them the GDM polkit rule for headless sessions and the remote-login handover fail ("D-Bus broker doesn't support pidfd") |
| Session | `gnome-headless-session@alarm` (GDM starts it at boot, no display needed); `72-tetris-headless-seat.rules` takes the panel out of seat0 so GDM opens no login screen on it |
| RDP | `gnome-remote-desktop` in headless mode in alarm's session, port 3389. Certificate and a random password are made on the first boot (`tetris-rdp-setup`, user unit); the password is in `~/.config/tetris-rdp-password` |
| GPU | libhybris is built a second time as a **glvnd EGL vendor** (`/opt/libhybris-glvnd`) and listed in front of Mesa for the session (`user-environment-generators/60-tetris-hybris-gl`). glvnd picks per EGL platform: mutter's surfaceless display and the apps' Wayland EGL go to the Mali driver (mutter then offers `android_wlegl` to clients), Xwayland's GBM goes to Mesa. Needs `patches/libhybris/0002` (surfaceless platform) and the TLS fix in `0001`, the Halium container (gralloc) and a larger glibc static TLS reserve (`GLIBC_TUNABLES`). Verified: GNOME Shell, GTK 4 apps and X11 GL apps (glxgears) on the Mali-G615 |
| Exceptions | Apps that crash on libhybris EGL run on Mesa: listed in `/etc/tetris-software-gl.list` (Firefox: WebRender's renderer thread dies in `libGLES_mali`), a pacman hook rewrites their desktop entries to start through `tetris-software-gl`. Any other program: `tetris-software-gl <program>` |
| Fallback | Without the container, glvnd uses Mesa. A GPU shell that dies within 60 s switches the session to software for that boot (`tetris-gnome-shell`). Off for good: `touch ~/.config/tetris-no-gpu` |
| Memory | ~850 MB used after boot with GNOME, Docker and Ollama idle (CPU rendering; the container adds its share with the GPU) |

#### Setting it up

```sh
scripts/build-kernel.sh && scripts/build-debug-boot.sh
scripts/flash-debug-b.sh            # phone in fastboot
scripts/push-modules.sh             # modules for the new kernel (after a kernel change)
scripts/setup-desktop.sh            # server + desktop profile, prints the RDP password
```

For the GPU the Halium image must be installed (`scripts/setup-phone.sh`, as for GPU
Phosh); `setup-desktop.sh` then rebuilds libhybris with its glvnd variant. A fresh image
with the desktop profile: `sudo PROFILE=desktop scripts/build-rootfs.sh`, then
`setup-phone.sh` for the GPU.

Then connect to `tetris.local:3389` (or `172.16.42.1` over USB, or the WLAN address)
with user `alarm` and the RDP password. GNOME takes the resolution the client asks for:
`scripts/desktop-rdp.sh` connects in 1920×1080 (H.264), `scripts/desktop-rdp.sh
tetris.local /f` full screen over WLAN; with other clients set 1920×1080 (or full
screen) in the connection settings. The session is the logged-in GNOME of `alarm`; the desktop keeps
running when you disconnect. New RDP password: `tetris-rdp-setup` on the phone.
Back: `sudo tetris-mode server` or `sudo tetris-mode phone`, then reboot (after a one-boot
desktop: just reboot, or press the power key). Known: with the panel out of seat0, logind
can still report seat0 as graphical, and GDM tries (and gives up on) a local login screen
three times at boot; `tetris-display-off` holds the panel, so nothing shows.

## Nothing shell (default)

The phone runs the Nothing desktop ([Nothing_Wayland](https://github.com/bonbon08/Nothing_Wayland))
in its phone layout: status bar on top, app grid with search as home
screen, home bar at the bottom. It uses the same stack as Phosh (nothing-wm in place of phoc,
the same GPU or software choice and crash guard). `scripts/setup-phone.sh` builds and switches
to it at the end (`PHOSH=1` keeps Phosh); on an installed phone:

```sh
scripts/setup-nothing.sh [~/Nothing_Wayland]   # without a path: ~/Nothing_Wayland or a fresh clone
sudo reboot                                    # on the phone
```

Back to Phosh: `sudo rm /etc/tetris-shell && sudo reboot`. Phosh stays installed.

| Gesture / key | Does |
|---|---|
| Swipe down from the status bar | Control centre (WLAN, Bluetooth, rotation lock, volume, brightness) |
| Short / long swipe up from the home bar | Home screen / open apps (swipe a card sideways to close it) |
| Power key short / held | Screen off and lock, screen on / power menu (also on the lock screen) |
| Volume keys | Volume with an on-screen display, also locked and with the screen off |
| Turning the phone | The screen turns with it (sensor: `tetris-sensors`); locked it stays upright |

The on-screen keyboard is squeekboard (input-method protocol), it shows up for text fields;
the keyboard button at the right of the home bar closes it until the next tap into a field.
The home screen wallpaper is set in Einstellungen → Darstellung (own photos first). The
settings app also covers WLAN, LAN, Bluetooth (pairing included) and Mobilfunk (SIM PIN,
mobile data, APN, roaming).

**Thermal guard** (`tetris-thermal.service`): without Android's thermal HAL the kernel only
acts at 119 °C and the CPUs have no cooling device. The service caps the CPU clusters, the
GPU and finally the backlight in three steps from 70/80/90 °C SoC, 42/46/50 °C board NTC or
45/50/55 °C battery, and powers off at 100 °C SoC, 58 °C board or 60 °C battery
(`journalctl -u tetris-thermal`). **Firefox** gets `/usr/lib/firefox/defaults/pref/tetris-phone.js`:
without hardware video decoding it no longer probes the ~170 `/dev/video*` nodes at every
start (15 s → 2 s).
**Minecraft on the GPU** (Prism Launcher, e.g. the demo): Minecraft's Vulkan backend runs on
the Mali-G615 through the vendor driver (libhybris) and `tetris-vk-compat`
(`rootfs/src/tetris-vk-compat`), a `libvulkan.so.1` in front of it that adds the two
extensions the driver lacks: `VK_KHR_push_descriptor` (descriptor sets from pools per command
buffer) and `VK_EXT_vertex_attribute_divisor` (Minecraft only uses divisor 1). It also asks
for 4 swapchain images, and libhybris patch `0004` lets a swapchain be created again on a
window whose last frame the compositor still holds (it hung after resizing). Set the
instance's wrapper command to `tetris-vulkan` and `preferredGraphicsBackend:"vulkan"` in
`options.txt`. Tested on 4 Dec: demo world at 2400x898, about 25 FPS with render distance 6,
Java at ~50 % CPU, no rendering errors. Without the wrapper the game falls back to Mesa's
llvmpipe (software OpenGL 4.6; needs light settings, the integrated server fell 100 ticks
behind with render distance 16 and "fancy"; the Prism wrapper turns on `mesa_glthread`).
Desktop OpenGL on the GPU (Zink on this Vulkan) does not work yet: Mesa's EGL loads Zink on
Wayland only with a DRM render node, which the vendor kernel has not.
The fingerprint unlock works with the Nothing lock screen (LockedHint, logind Unlock; the
sensor spot is drawn above the lock screen). The screen goes off after 60 s without touch
(Einstellungen → Telefon). Apps get `GLIBC_TUNABLES=glibc.rtld.optional_static_tls=16384`
in GPU mode (`tetris-nothing-session`), else PyGObject apps such as the settings app abort
with "static TLS block". Rotation needs `WLR_OUTPUT_STATE_TRANSFORM` in our wlroots
hwcomposer backend (patches/wlroots/0002).

## Roadmap: open items and the move to Linux 7.x

The next steps with their starting points are in [TODO.md](TODO.md).

Goal: the phone should run a mainline 7.x kernel instead of Nothing's 6.1 kernel. The table tracks what
is still tied to the Nothing kernel. "Blocker" says what has to change first. Status values: **done**,
**built for 7.x, tested on the vendor kernel** (builds against mainline 7.3 and works on the phone with
Nothing's 6.1 kernel, but its function has not been tested on a 7.x kernel yet), **binds on 7.3** and **runs in
the 7.3 test boot** (our mainline test boots, see "Mainline 7.3 kernel on the phone"), **in progress**, **open**, **blocked** (needs
a proprietary blob or a driver nobody has written yet).

### Open features

| Item | Status | What is missing |
|---|---|---|
| Calls | open | Incoming calls: MediaTek's MIPC channel approves calls (`rootfs/src/tetris-mipc`, not built). Call audio: the audio HAL switches the speech path on (`rootfs/src/tetris-voicecall`, work in progress) |
| Standby (suspend) | open | The SoC hangs in deep sleep. Suspend is disabled (`sleep.conf.d/50-tetris-nosuspend.conf`) |
| GPS first fix | open | Satellites are found; a fix is not confirmed. Needs a test outdoors and a check of `tetris-gnss` |
| Headset jack | open | Analog headsets via a USB-C adapter, untested |
| Fingerprint with the mainline touch port | done | The trusted app only captures after the touch controller reports a finger on the spot (FOD info register `0xE1`, Goodix `FINGER_DOWN` via the vendor notifier `touchpanel_event_call_notifier`) followed by `UI_READY` (`hbm_mode` and `ui_status` set by `tetris-fp` on each touch). The port reads the FOD info and calls the notifier (taken with `symbol_get`, no hard dependency); unlock tested on the phone with the port bound (`match, unlocking session`). On mainline 7.x the notifier module does not exist, so the Goodix side needs its own way to get the finger-down. Lessons from the vendor driver: set the FOD mode again a few times early in a scan (the controller drops it right after the display comes on), light more than the sensor radius (images otherwise stay just below the quality threshold), allow 10 min for enrollment, and run only one HAL client at a time (`tetris-fp list` during an enrollment cancels it) |
| Battery gauge oops | probably fixed, watch | `mt6375_battery` NULL-dereferenced in `__wake_up_common` from `coulomb_irq` and reset the phone. The only log (`out/panic/`, still in the phone's pstore as a stale record) is from kernel build #1, before patch `0001`, which initialises `wait_que` before the coulomb IRQs are requested. No new record since. One unexplained reset on 14 Nov (first boot after an empty battery, journal ends at 480 s without an oops) |
| Touch on mainline | built for 7.x, tested on the vendor kernel | `mainline/drivers/input/touchscreen/focaltech-ft3519.c` builds against mainline 7.3 without warnings (arm64, `W=1`, clang 23); on the 7.3 test boot since 12 Dec (run 87) it claims the FT3519 (chip id 0x54, VDD from the MT6369 VTP regulator), touches there not tried yet. Tested on the vendor kernel 6.1: claims the FT3519 at boot (chip id 0x54, 1080x2400, 10 slots), touches, fingerprint unlock (FOD path), screen off and on (gesture mode, through the vendor display notifier `mtk_disp_notify`). Double-tap to wake: the port reports `KEY_WAKEUP` on its own input device `fts_ts gestures` (off: `echo 0 > /proc/touchpanel/double_tap_enable`), nothing-wm turns the screen on for it; the chain from the key on is tested, a double tap with a finger is still to be tested (`mainline/test/gesture-test.py`). On mainline 7.x the display notifier does not exist; the touch then stays on with the screen off |
| Vibration on mainline | binds on 7.3, tested on the vendor kernel | `mainline/drivers/input/misc/rt6010-haptic.c` builds against mainline 7.3; on the 7.3 test boot since 4 Dec the chip is ready and the input device exists, vibrating there not tried yet. Tested on the vendor kernel 6.1: force-feedback vibration |
| Flash LED on mainline | binds on 7.3, tested on the vendor kernel | `mainline/drivers/leds/flash/leds-lm3644.c` (LED flash class, binding `ti,lm3644.yaml`, `mainline/dts/tetris-lm3644-flash.dtsi`) builds against mainline 7.3 without warnings (arm64, `W=1`); on the 7.3 test boot since 4 Dec it registers `white:torch`, the light itself not tried there. Tested on the vendor kernel 6.1: claims the chip at boot (device id 0x0a, a register-compatible clone with 8-bit current codes), torch (battery current +330 mA at full, both LEDs at 200 mA each), flash strobe ends by itself after the 400 ms timeout, no fault. The camera keeps working without the vendor V4L2 flash subdevices (Kamera does not use the flash) |
| USB-C audio switch on mainline | binds on 7.3 | The HL5280 (I2C3, 0x42) has the FSA4480 register map and passes its id check (0x49), so mainline's `fsa4480` driver drives it; node in `mainline/dts/tetris-hl5280-audioswitch.dtsi` (`compatible = "fcs,fsa4480"`), linked to the MT6375 Type-C connector. Binds in the 7.3 test boot since 4 Dec; switching with an adapter not tested |
| MT6375 core and Type-C on mainline | runs in the 7.3 test boot | `mainline/drivers/mfd/mt6375.c` (core: one regmap over the six I2C addresses plus the TCPC's 0xF2xx bank, regmap-irq for the 128 event bits) and `mainline/drivers/usb/typec/tcpm/tcpci_mt6375.c` (TCPCI port with the vendor init sequence, Vconn protection, VBUS from an optional regulator), built like mainline's mt6370 drivers; binding `mediatek,mt6375.yaml`, node with usb-c-connector in `mainline/dts/tetris-mt6375.dtsi` (PD sink 5 V only for now). Build against mainline 7.3 without warnings (`W=1`). Checked on the phone (read-only, i2c-dev): chip info 0x72 (vendor 7, revision 2), TCPC 0x29CF:0x6375, the 0xF2xx bank answers with two address bytes, IRQ masks as the driver assumes. On the 7.3 test boot since 4 Dec the core and the port bind, since 5 Dec the port attaches as a sink. Not usable on the vendor kernel: there the core would take the chip from the vendor charger and gauge. Charger, gauge and ADC have their own rows below |
| MT6375 charger on mainline | runs in the 7.3 test boot | `mainline/drivers/power/supply/mt6375-charger.c`, a cell of the core like mainline's mt6370-charger: power supply with charge current/voltage, input current/voltage limit, end-of-charge current, status and USB type; BC1.2 on the core's interrupts sets the input limit (SDP 500 mA, CDP 1.5 A, DCP 2 A); OTG boost as regulator `usb-otg-vbus` (the TCPC's vbus-supply); limits from `monitored-battery` (4.49 V, 2 A, 500 mA in `mainline/dts/tetris-mt6375.dtsi`). Checked on the phone (read-only): the driver's register fields and value tables decode the live registers to exactly what the vendor driver reports (CC 1500 mA, AICR 1500 mA, MIVR 4400 mV, IEOC 500 mA, CV 4490 mV), and its init values are those the chip has. On the 7.3 test boot since 4 Dec it sets 2 A / 4.49 V, and BC1.2 sets 500 mA on an SDP and 1.5 A on a CDP. Left out: PE/PD fast charging through the SC8541 charge pump, AICC, HVDCP, ADC readings; mainline's T-PHY cannot switch D+/D- to the detection as the vendor PHY does. Seen on the vendor kernel: at end of charge on a PC port the charger sleeps (power ready 0, IBUS 0) and the battery carries the load |
| MT6375 ADC on mainline | runs in the 7.3 test boot | `mainline/drivers/iio/adc/mt6375-adc.c`, an IIO cell of the core like mainline's mt6370-adc: 16 channels (VBUS, VSYS, VBAT, IBUS, IBAT, D+/D-, CC, SBU, die and NTC temperature) with one-shot conversions as in the vendor driver, labels, scales in mV/mA/m°C (the vendor reports µV/µA); channel numbers in `mainline/include/dt-bindings/iio/adc/mediatek,mt6375-adc.h`, node `mt6375_adc` in `mainline/dts/tetris-mt6375.dtsi`. Builds with `W=1` without warnings. The scales are checked against the vendor ADC on the phone (VBAT raw 3480 × 1.25 mV = 4350 mV, battery 4344 mV; die 80 − 56 = 24 °C). Binds in the 7.3 test boot since 4 Dec. Not usable on the vendor kernel: there the vendor charger holds the vendor ADC's channels. Left out: the triggered buffer, the gauge's FGCIC1 channel. Binding not checked with dt-schema (not installed) |
| MT6375 fuel gauge on mainline | runs in the 7.3 test boot | `mainline/drivers/power/supply/mt6375-gauge.c`, a cell of the core: battery power supply (voltage from the ADC, current and coulomb counter from the gauge under its latch, as the vendor reads them). The level is our own algorithm instead of the vendor's GM3.0: coulomb counting from an OCV estimate at probe (VBAT corrected by I × 135 mΩ, OCV table from the vendor's 25 °C profile in `mainline/dts/tetris-mt6375.dtsi`), at rest (< 50 mA for 30 min) a quarter of the way back to the OCV, 100 % at end of charge (≥ CV − 90 mV, −50..150 mA for 3 min), 1 % below 3.4 V for 30 s, and the capacity learnt from a charge of at least half the battery (70–110 % of design). Checked on the phone (read-only, i2c-dev): the current conversion matches the vendor driver (−401.0 against −400.3 mA, 75.7 against 75.6 mA), the coulomb counter runs down with the discharge. Reports the level in the 7.3 test boot since 4 Dec. Left out: temperature profiles, battery temperature (needs the HK auxadc), cycle count, gauge interrupts |
| Sound on mainline | works on 7.3 (runs 113-116) | Drivers for the MT6878's audio front end and the sound card (`mainline/sound/soc/mediatek/mt6878/`), for the codec in the MT6369 PMIC (`mainline/sound/soc/codecs/mt6369.c`) and for the 26 MHz clock it needs (`mainline/drivers/clk/mediatek/clk-mt6685.c`); the speaker amplifier (AW88261) runs with mainline's `aw88261` and the vendor firmware `aw882xx_acf.bin`. UCM profile for PipeWire. Speaker, earpiece and microphone tested: the microphone hears a test tone from both, the earpiece as loud as on the vendor kernel. The headphone output switches on and off without errors, but nothing was plugged in. Missing: jack detection, headset buttons, call audio |
| Real-time clock on mainline | works on 7.3 (runs 117-120) | Drivers for the MT6685 clock chip (`mainline/drivers/mfd/mt6685.c`) and its clock (`mainline/drivers/rtc/rtc-mt6685.c`): correct time from the start of the kernel, and the alarm, which wakes the phone |
| Sleep (s2idle) on mainline | works on 7.3 (runs 118-122) | The alarm wakes the phone; Wi-Fi, sound, GPU, display and USB go on afterwards, Bluetooth restarts. The deep states of SoC and memory are open, so it saves little yet. The vendor kernel still cannot sleep |
| CPU idle states on mainline | works on 7.3 (runs 121, 122) | CPU, cluster and MCUSYS off through PSCI, with the system timer for waking up. Idle CPUs are off for about 90 % of the time; saves about 5 % in idle. The deeper states are open |
| Chips in the vendor device tree that are not fitted | done | rt5133 (5-0018), both rt6160 (5-0075, 6-0075), rt4831 (6-0011), rt5512 (6-005c) and upm6720 (11-0065) do not answer on I2C (read-only ID reads through i2c-dev; the fitted chips answer with their ids). The vendor tree covers other board variants; a mainline tree needs no nodes for them |

### What a mainline 7.x kernel needs

| Component | Today (Nothing 6.1 tree) | For 7.x | Blocker / next step | Status |
|---|---|---|---|---|
| Kernel config | `kernel/linux.config` on top of Nothing's defconfig | arm64 `defconfig` plus `mainline/configs/tetris.config` | more options as drivers come (UFS, regulators, USB) | builds |
| Device tree for 7.x | vendor `mt6878.dts` and the Tetris overlay | `mainline/dts/mt6878.dtsi` (CPUs, PSCI, GIC, timer, pin controller, UARTs, 13 I2C buses, USB, SPMI, on the MT6878 clock drivers) and `mt6878-nothing-tetris.dts` with all our device snippets, the splash framebuffer (simpledrm) and the USB 2.0 controller with its PHY (device mode) | MT6878 clock drivers in `mainline/drivers/clk/mediatek/clk-mt6878-*.c` (generated from the vendor driver, rates checked against the vendor kernel); I2C, UART and USB use them since 12 Dec (runs 81-82), still with `clk_ignore_unused`. MT6363/MT6369 PMICs on SPMI (`tetris-pmic.dtsi`, our `mtk-spmi-pmic` core and `mt6369-regulator`, mainline's `mt6363-regulator`, a fix to mainline's SPMI controller driver) since 12 Dec (run 87); only the touch supply has constraints. UFS on mainline's `ufs-mediatek` since 23 Dec (run 88), with a fix to mainline's `mt6363-regulator` (VEMC voltage selection). CPU clocks (mainline's `mediatek-cpufreq-hw`), 23 thermal zones (`mt6878-lvts.c`) and the three keys (`gpio-keys`, `mtk-pmic-keys` with MT6363 support, PMIC interrupts through the SPMI controller) since 23 Dec (run 93). Display path not described | boots in the 7.3 test boot (run 93) |
| Mainline 7.3 kernel on the phone | — | `mainline/test/build-boot73.sh` builds a slot-b boot set, `mainline/test/boot73/run-test.sh` boots it and reads the log back. The stock LK only boots the vendor device tree (it applies `dtbo_b` and halts without the vendor's SCP and other nodes), so LK gets that one and, as its kernel, a shim (`mainline/test/boot73/shim`) that carries the 7.3 Image and our dtb, takes memory, reserved memory, command line and initramfs from LK's tree and jumps to the kernel. No UART: the test initramfs writes the kernel log three times into reserved RAM (`debug_met`, through an mmap of `/dev/mem`), the vendor kernel reads it back (`memlog.ko`), `read-memlog.py` votes bitwise. Tested on 4 Dec: 8 CPUs, 7.5 GB, initramfs runs; on 7.3 the MT6375 core (revision 2), charger (2 A / 4.49 V, BC1.2 sets 500 mA on an SDP, 1.5 A on a CDP), gauge (85 %), TCPC (port0), ADC, RT6010 haptics (chip ready, input device), LM3644 (`white:torch`), FSA4480 and AW88261 bind. Tested on 5 Dec: simpledrm on the bootloader's framebuffer (a no-map reserved-memory node) shows the kernel console on the display; USB device (mtu3, XS-PHY, an NCM/ACM gadget) probes and the MT6375 Type-C port now attaches as a sink (the TCPC driver never set its alert mask). Tested on 11 Dec (runs 44-47): the PC enumerates the phone (NCM network with telnet at 172.16.42.1, ACM serial shell, high speed; charging and gauge work meanwhile). That needed two mainline changes in `mainline/apply-to-tree.sh`: phy-mtk-xsphy clears the state the bootloader parks the USB2 port in, mtu3 supports the vendor's `mediatek,force-vbus` (VBUS reaches only the charger). Since runs 48-49 mtu3 is dual-role, switched by the Type-C port; host mode brings up the xHCI root hub (tested by forcing the role; a real device on an OTG adapter is still to be tested). Since 12 Dec (run 87) the PMIC regulators read over SPMI and the touch controller answers (its supply is the MT6369 VTP LDO). Since 23 Dec the UFS storage reads (run 88: same hash as the vendor system, 1.0 GB/s) and **Arch Linux boots from it** (run 90: systemd `running`, SSH over USB, console on the display; the storage is only read, changes go to RAM; writes are not tested). Run 91 shows the Nothing shell's lock screen, software-rendered on the bootloader's framebuffer (no GPU driver); in run 92 the owner unlocked it by touch and an app ran. Run 93: the CPU clocks switch (450-2000 MHz and 400-2500 MHz), 23 temperature sensors read, power and both volume keys work. Run 95: the shell renders on the GPU (`panthor`, Mesa 26.3.3). Since 11 Dec (run 42) a test boot returns to fastboot by itself: before, LK took every reset of the 7.3 kernel for an abnormal boot because the shim's progress mark in the reset generator's NONRST_REG reads as a saved crash status to the preloader; the test init now clears it (TODO.md). Fixed on 12 Dec: the random `rcu_free_sheaf` oops of runs 50-63 was mainline's MT6878 EINT table (too short, so `mtk_eint_do_init` wrote past a heap allocation), found with KASAN; runs 75-80 clean | boots Arch Linux (storage read-only) |
| Mainline 7.3 kernel | — | `mainline/apply-to-tree.sh` puts all ports into a 7.3 tree; `patches/mainline/0001`–`0003` apply to a clean v7.3. Built on 4 Dec: Image, all modules and `mt6878-nothing-tetris.dtb` (arm64 defconfig + fragment, clang); our drivers and the dtb with `W=1` without warnings. The full build found a real bug: the gauge has to import the `IIO_CONSUMER` namespace on 7.x | modem | builds, boots |
| SO_PEERPIDFD | backported (`patches/kernel/0001`) | upstream since 6.5 | drop the patch | done on paper, check on 7.x |
| Haptics (RT6010) | vendor `haptic` driver, ~4400 lines | port in `mainline/drivers/input/misc/rt6010-haptic.c` | mainline 7.3 builds; runs on 6.1 | binds on 7.3, tested on the vendor kernel |
| Flash LED (LM3644) | vendor V4L2 `lm3644` (`mtk_composite` flashlight), used through `tetris-torch` | port in `mainline/drivers/leds/flash/leds-lm3644.c` | mainline 7.3 builds; runs on 6.1 | binds on 7.3, tested on the vendor kernel |
| USB-C audio switch (HL5280) | vendor `hl5280` driver, MediaTek Type-C notifier | mainline `fsa4480` (same register map), node in `mainline/dts/` | test with an analog headset adapter | binds on 7.3 |
| Battery / charger and Type-C (MT6375) | vendor `mt6375` core, charger, gauge and TCPC, patched (`patches/kernel_device_modules/0001`, `0005`) | core, TCPC, charger, ADC and gauge ported (`mainline/drivers/mfd/mt6375.c`, `tcpci_mt6375.c`, `mt6375-charger.c`, `mt6375-adc.c`, `mt6375-gauge.c`, own level algorithm) | fast charging through the SC8541 charge pump, battery temperature (HK auxadc) | runs in the 7.3 test boot |
| Display panels | vendor `s6e8fc3x02` and others, HBM patch `0003` | own DRM panel driver `mainline/drivers/gpu/drm/panel/panel-samsung-s6e8fc3x02.c` | the high brightness mode and its notification to the fingerprint driver | the phone's panel runs on 7.3 at 60 and 120 Hz, with brightness (run 136) |
| Touch | vendor `focaltech` ft3519 with resume patch `0004`; basic port in `mainline/` runs on 6.1 | the read path, the FOD path and screen off/on with double-tap to wake work on the phone (chip 0x54, fingerprint unlock); the resume fix `0004` is carried over (the way back follows the way in) | screen on/off and the FOD notifier are vendor-only (a DRM panel follower on 7.x) | built for 7.x, tested on the vendor kernel |
| Sensors | SCP sensor hub `/dev/hf_manager` (vendor) | an upstream sensor-hub driver, or keep the vendor one | `tetris-sensors` talks to `/dev/hf_manager` | blocked |
| Audio codec | MT6369 plus aw882xx, UCM profile | own drivers for the MT6878's audio front end and the MT6369 codec in `mainline/sound/soc/`, mainline's `aw88261` for the amplifier | jack detection (accdet); patch `0002` (mixer switch read) is for the vendor kernel only | speaker, earpiece and microphone work on 7.3; headphones not tried |
| GPU (Mali-G615) | vendor Mali driver through libhybris | mainline `panthor` and Mesa (Panfrost), MT6878 support in `mainline/drivers/pmdomain/mediatek/mtk-mfg-pmdomain.c` and `mainline/drivers/mailbox/mtk-gpueb-mailbox.c` | needs Mesa 26.3 or newer; cache sync for simpledrm in `mainline/apply-to-tree.sh`; Vulkan not tested | renders the shell and a SuperTuxKart race on 7.3 (run 96) |
| Display path | vendor composer HAL over DRM, wlroots hwcomposer backend | mainline's `mediatek-drm`, extended for the MT6878 (`mainline/tree-patches/display.patch`) | the DISP power domain has to stay on until the command engine and the display IOMMU have drivers; colour correction blocks and compressed buffers are not used | works on 7.3 (run 136): replaces simpledrm at boot, the shell on it with software and GPU rendering, screen off and on, sleep. Checked by registers and measurements, the picture not yet by eye |
| Modem (CCCI) | vendor `ccci` kernel modules, `ccci_mdinit` in the container | a mainline modem driver | proprietary protocol and firmware; `tetris_mdtty` is ours | blocked |
| Wi-Fi and Bluetooth (connac2, conninfra) | vendor `connectivity/*` modules, `/dev/wmtWifi`, `/dev/stpbt` | Wi-Fi through mainline's `mt7921` (same register map), Bluetooth through our own `btmt6878` | out-of-tree vendor code; the NVRAM handoff in `initramfs/init` is specific to it | Wi-Fi works on 7.3 as a station and as a hotspot (runs 100–106): 2.4 GHz with WPA2, restart after a firmware crash and suspend (`pm_test`, no real sleep) tested; 5 GHz networks are found but connecting to one is not tested; hotspot tested with one client on 2.4 GHz (WPA2, 3.7 MB/s), through NetworkManager with a simulated client, also beside a Wi-Fi connection. Bluetooth works on 7.3 (runs 107–111): scans, pairing, data, music and voice (mSBC only) with a PC as the other side, beside Wi-Fi, restart after a firmware crash, suspend (`pm_test`); real headphones and input devices are not tested |
| GNSS | vendor `gps` modules, Android `mnld` | mainline GNSS support | blob-based | blocked |
| Fingerprint | Goodix HAL with TEE (Trustonic) | mainline driver | TEE dependency | blocked |
| Camera | vendor `mtkcam` and camera HAL | mainline MediaTek ISP support | large, proprietary 3A algorithms | blocked |
| Device tree | `k6878v1_64_tetris.dts` (vendor) | a mainline DTS for Tetris | copy the hardware description, drop vendor properties | open |
| Boot and partitions | vendor `boot`, `vendor_boot`, LK, A/B slots | the same boot chain on 7.x | the initramfs and NVRAM steps stay | open |

**Bottom line:** a mainline 7.x kernel can boot the phone only when the blocked rows are solved or still
handled by the Halium container. Today the modem, Wi-Fi, Bluetooth, camera and GNSS of the installed system depend on vendor
kernel code. The container and the vendor modules are therefore still part of the plan.

## Risks

- **Never relock the bootloader** while a custom kernel is on the phone or AVB is off.
  A relocked bootloader with modified partitions bricks the phone.
- Flashing `userdata` deletes all Android data. Nothing OS on slot a cannot read the ext4
  `userdata` either. To go back, reflash stock with `scripts/flash-stock.sh`.
- Back up the modem partitions (`nvdata`, `nvcfg`, `protect1`/`protect2`, `persist`)
  before experimenting. They hold the IMEI and RF calibration.
- No suspend: expect roughly a day with the screen mostly off.
- No warranty. This is a hobby project.

## Gotchas

- **Crash guard.** If the GPU session dies within 90 s of starting, the next start
  falls back to software Phosh for that boot. If you restart `tetris-phosh` within
  90 s, you trigger it too.
- **GTK4 apps on libhybris EGL.** They can crash when Android threads exit. Chats, Calls
  and Kamera therefore render in software.
- **Don't `depmod` over the whole vendor module set.** Duplicate exports make it pick
  the wrong modules. Out-of-tree modules are loaded with `insmod`.

## Credits

[Nothing](https://github.com/NothingOSS) for the kernel sources;
[libhybris](https://github.com/libhybris/libhybris),
[Halium](https://halium.org) and the [LuneOS / webOS-ports](https://github.com/webOS-ports)
team for the Android 16 libhybris work and GSI; [Droidian](https://droidian.org) for
the original wlroots hwcomposer backend idea; [Phosh](https://phosh.mobi);
[spike0en/nothing_fastboot_flasher](https://github.com/spike0en/nothing_fastboot_flasher)
for the stock partition lists.

## License

Our own code (scripts, services, patches, apps) is **GPL-2.0-or-later** (see
`LICENSE`). Patches to other projects keep those projects' licenses: Linux and
ModemManager (GPL-2.0), wlroots (MIT), libhybris (Apache-2.0).
