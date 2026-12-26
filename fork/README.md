# fork/ — legendarymsr's CMF Phone 1 (nothing-tetris) changes

This folder holds the personal changes made on top of
[bonbon08/cmf-phone1-arch](https://github.com/bonbon08/cmf-phone1-arch) on a CMF Phone 1
running Arch Linux ARM with **nothing-de** (nothing-wm + nothing-shell from
bonbon08/Nothing_Wayland) on the Mali-G615 GPU through hwcomposer + libhybris.
Nothing outside this folder is modified, apart from the mainline 7.3 charging drivers,
which live in [`mainline/`](../mainline/) so the mainline build scripts keep working and are
documented in [`mainline-charging/`](mainline-charging/). The upstream scripts and docs stay
as they are.

```
fork/
├── README.md                  this file
├── installer/
│   └── install-cmf-arch.sh    all-in-one installer (Gentoo PC or rooted aarch64 Android host)
├── kernelsu/                  KernelSU/Magisk module "CMF Phone 1 Arch Installer"
│   ├── build-zip.sh           rebuilds cmf-phone1-arch-ksu.zip with the installer from ../installer/
│   ├── cmf-phone1-arch-ksu.zip
│   ├── module.prop, customize.sh, action.sh
│   ├── system/bin/cmf-arch-install
│   └── META-INF/com/google/android/{update-binary,updater-script}
├── nothing-de/
│   ├── nothing-de-english.sh  German UI -> English
│   └── nothing-de-tokyonight.sh  Tokyo Night rice
├── alacritty/
│   └── alacritty-mesa.sh      Alacritty desktop override (Mesa instead of libhybris EGL)
├── fastfetch/
│   └── config.jsonc           live Mali-G615 GPU reporting
├── kwin-mali-hybris/
│   ├── kwin-mali-hybris.patch
│   └── 90-udmabuf.rules
├── mainline-charging/
│   ├── README.md              mainline 7.3 charging additions and how to test them on slot b
│   └── mainline-charging.patch
├── battery/
│   ├── README.md              accurate battery percentage on mainline 7.3
│   ├── mt6375-gauge-anchor.patch
│   ├── tetris-battery-state.sh, install.sh, systemd/, tests/
├── kernel-switch/
│   ├── README.md              on-device switch between kernel 6.1 and mainline 7.3
│   └── tetris-kernel.sh       build, back up and switch boot_b/vendor_boot_b from Arch on the phone
├── hyprland/
│   ├── README.md              mobile Tokyo Night Hyprland for mainline 7.3
│   ├── install.sh             install (with backups) / --uninstall
│   ├── hyprland.lua           Hyprland Lua config (portrait, touch, Tokyo Night)
│   ├── waybar/                top status bar + bottom touch dock
│   ├── fuzzel/, mako/         launcher and notifications
│   ├── scripts/               on-screen keyboard toggle, power menu, session start
│   └── systemd/               cmf-hyprland-73.service + tetris-phosh.service 6.1-only drop-in
├── boot-picker/
│   ├── README.md              on-screen boot menu in the initramfs (Arch 7.3, Arch 6.1, Exherbo 7.3, fastboot)
│   └── tetris-bootmenu.c, tetris-bootpick.sh, vbtool.py, tests/
└── exherbo/
    ├── README.md              Exherbo Linux as a directory on userdata, booted from the boot menu on 7.3
    └── install.sh             download + verify the aarch64 stage, configure it, chroot helper
```

| File | What it does |
|---|---|
| [`nothing-de/nothing-de-english.sh`](#nothing-denothing-de-englishsh) | Translates nothing-de's hardcoded German UI to English |
| [`nothing-de/nothing-de-tokyonight.sh`](#nothing-denothing-de-tokyonightsh) | Tokyo Night rice for nothing-de |
| [`alacritty/alacritty-mesa.sh`](#alacrittyalacritty-mesash) | Lets Alacritty start from the app drawer (Mesa instead of libhybris EGL) |
| [`fastfetch/config.jsonc`](#fastfetchconfigjsonc) | Makes fastfetch/hyfetch report the real Mali-G615 GPU |
| [`kwin-mali-hybris/`](#kwin-mali-hybris) | KWin 6.8.4 patch for the Mali-G615 via libhybris + udmabuf udev rule |
| [`installer/install-cmf-arch.sh`](#installerinstall-cmf-archsh) | The all-in-one installer, including phone-to-phone flashing from an Android chroot |
| [`kernelsu/`](#kernelsu) | KernelSU/Magisk module that installs the `cmf-arch-install` helper on a rooted Android host |
| [`mainline-charging/`](mainline-charging/) | Mainline 7.3 charging: MT6375 HK AUXADC, battery temperature, charger VBUS/IBUS, SC8541 charge pump |
| [`battery/`](battery/) | Accurate battery percentage on mainline 7.3: writable gauge anchor, averaged boot estimate, saved/restored charge across reboots and kernel switches |
| [`kernel-switch/`](kernel-switch/) | Switch between kernel 6.1 and mainline 7.3 from Arch on the phone, without a laptop or USB fastboot |
| [`hyprland/`](hyprland/) | Mobile Tokyo Night Hyprland (Lua config) that starts on mainline 7.3 instead of nothing-de; 6.1 keeps nothing-de |
| [`boot-picker/`](boot-picker/) | On-screen boot menu in the initramfs: Arch Linux 7.3, Arch Linux 6.1, Exherbo Linux 7.3, Fastboot Mode |
| [`exherbo/`](exherbo/) | Exherbo Linux (aarch64 stage) installed as a directory on `userdata` and booted from the boot menu on mainline 7.3, without touching Arch |
| [U-Boot → fastboot, OTG flashing, slot switching](#u-boot--fastboot-phone-to-phone-otg-flashing-and-slot-switching) | Getting from postmarketOS/U-Boot to stock fastboot and switching between Nothing OS (slot a) and Arch (slot b) |

Get the folder onto the phone:

```sh
git clone https://github.com/legendarymsr/cmf-phone1-arch.git
cd cmf-phone1-arch
```

## nothing-de/nothing-de-english.sh

nothing-de has its UI strings hardcoded in German. This is the verified full translation:
**653 strings across 24 Python files and 3 `.desktop` files**
(`nothing-settings.desktop`, `nothing-visualizer.desktop`, `nothing.desktop`).
The translation table is embedded as a base64 + gzip Python script.

- If `~/build/nothing-de` exists, its pristine files are copied into `/usr/share` first,
  so the translation always starts from the original German and re-running is safe.
- Afterwards it runs `python3 -m py_compile` on the shell files, closes nothing-settings
  and restarts `tetris-phosh`.

```sh
bash fork/nothing-de/nothing-de-english.sh
```

Only comments remain in German; no user-visible strings are left.

## nothing-de/nothing-de-tokyonight.sh

Rices nothing-de in Tokyo Night:

- Backs up `/usr/share/nothing-de/shell/nothing_de/theme.py` to `theme.py.bak` with `cp -n`
  (an existing backup is never overwritten).
- Sets `PALETTES["dark"]` to Tokyo Night: bg `#1A1B26`, surface `#16161E`, card `#24283B`,
  card_hi `#292E42`, border `#414868`, fg `#C0CAF5`, muted `#565F89`, dim `#3B4261`,
  glass `rgba(26,27,38,0.84)`, scrim `rgba(15,15,20,0.50)`.
- Merges `theme: "dark"`, `accent: "#7AA2F7"`, `accent_auto: false` and
  `style: {radius: 0.9, glass: 0.25, font: "mono"}` into `~/.config/nothing-de/config.json`.
  Other keys are kept, and other keys inside `style` are kept too. The config as it was
  before the first run is saved as `config.json.bak`.
- Checks `theme.py` with `py_compile` and restarts `tetris-phosh`.

```sh
bash fork/nothing-de/nothing-de-tokyonight.sh
```

To undo the palette: `sudo cp /usr/share/nothing-de/shell/nothing_de/theme.py.bak /usr/share/nothing-de/shell/nothing_de/theme.py && sudo systemctl restart tetris-phosh`.
Run this **after** `nothing-de/nothing-de-english.sh`, because the English script recopies pristine
files from `~/build/nothing-de` when that directory exists.

## alacritty/alacritty-mesa.sh

The session exports libhybris' `LD_LIBRARY_PATH`, `HYBRIS_LD_LIBRARY_PATH`, `LD_PRELOAD` and
`__EGL_VENDOR_LIBRARY_FILENAMES`. libhybris EGL only offers GLES, so Alacritty (desktop GL)
did not start from the nothing-de app drawer.

The script installs `~/.local/share/applications/Alacritty.desktop`, a copy of the packaged
entry whose `Exec=` lines are prefixed with

```
env -u LD_LIBRARY_PATH -u HYBRIS_LD_LIBRARY_PATH -u LD_PRELOAD -u __EGL_VENDOR_LIBRARY_FILENAMES
```

so Alacritty runs on Mesa. If you already have your own override there, it is backed up to
`Alacritty.desktop.bak` first. Then it runs `update-desktop-database`.

```sh
bash fork/alacritty/alacritty-mesa.sh
```

## fastfetch/config.jsonc

fastfetch reports `Mesa llvmpipe` because Alacritty's desktop entry drops the libhybris
variables, and because the Mali-G615 is driven through the Android vendor stack instead of a
mainline DRM driver. This config replaces the `gpu` module with a `command` module that reads
the kernel driver live:

```sh
awk '{printf "ARM %s MC%s (%s)", $1, $2, $4}' /sys/class/misc/mali0/device/gpuinfo
```

which prints `ARM Mali-G615 MC2 (r1p3)` (also shown by hyfetch, which uses fastfetch).

If you already have a fastfetch config, **back it up first** instead of overwriting it:

```sh
mkdir -p ~/.config/fastfetch
[ -e ~/.config/fastfetch/config.jsonc ] && cp -n ~/.config/fastfetch/config.jsonc ~/.config/fastfetch/config.jsonc.bak
[ -e ~/.config/fastfetch/config.jsonc ] || cp fork/fastfetch/config.jsonc ~/.config/fastfetch/config.jsonc
fastfetch
```

If a config already exists, merge the `"type": "command"` GPU module into it by hand.

## kwin-mali-hybris/

An attempt to get Plasma Mobile 6.8.4 onto the Mali-G615. Plasma Mobile displayed under
software rendering (llvmpipe); after this patched KWin was built and installed (pinned in
`/etc/pacman.conf`, `cap_sys_nice` stripped) with `KWIN_USE_SURFACELESS_EGL=1` and
libhybris-glvnd, the screen was still black, so **GPU-accelerated Plasma was never confirmed
working**. It is kept here for reference; nothing-de is the shell that works on the GPU.

- `kwin-mali-hybris.patch` — patch against KWin 6.8.4:
  - `renderdevice.cpp`: with `KWIN_USE_SURFACELESS_EGL=1`, create a surfaceless EGL display
    and use the `UDmabufAllocator`.
  - `egldisplay.cpp` / `eglcontext.cpp`: tolerate a missing `EGL_KHR_no_config_context` by
    falling back to `eglChooseConfig`, and relax the `GL_EXT_read_format_bgra` requirement.
  - `drm_egl_layer_surface.cpp`: when no renderable DRM formats are reported, fall back to
    linear ARGB8888 / dumb buffers, and read back as RGBA when BGRA reads are unsupported
    (swapping R and B afterwards).
  - `eglswapchain.cpp`: allocate a GL texture instead of importing a dmabuf when the display
    has no non-external-only formats.
- `90-udmabuf.rules` — `KERNEL=="udmabuf", MODE="0666"`, so the session user can allocate
  udmabuf buffers. Install with:

  ```sh
  sudo cp fork/kwin-mali-hybris/90-udmabuf.rules /etc/udev/rules.d/
  sudo udevadm control --reload && sudo udevadm trigger
  ```

No `mali.conf` systemd user drop-in is included, because no verified copy of one was found.

## installer/install-cmf-arch.sh

The all-in-one installer, moved here from the repository root. This is the **only** copy in
the repository: the KernelSU module zip takes it from here when it is built. It installs Arch Linux ARM on the CMF Phone 1 from a Gentoo
x86_64 PC **or from a rooted aarch64 Android phone**, such as a Galaxy Z Flip4 in its Gentoo
chroot or Termux + root, starting from postmarketOS with U-Boot on `lk`. It was checked and
contains no secrets, keys or passwords (the default login `alarm`/`alarm` is the public Arch
Linux ARM default).

```sh
bash fork/installer/install-cmf-arch.sh              # everything, resumes where it stopped
bash fork/installer/install-cmf-arch.sh --build-only # download + build only
bash fork/installer/install-cmf-arch.sh --flash-only # phone steps only
bash fork/installer/install-cmf-arch.sh --stage2     # USB network + setup-phone.sh only
```

## kernelsu/

The KernelSU/Magisk module **CMF Phone 1 Arch Installer** (`id=cmf_phone1_arch`), moved here
from the root-level `ksu-module/` folder, together with the prebuilt
`cmf-phone1-arch-ksu.zip` (moved from the repository root). It only installs helper scripts
on the rooted Android host; nothing is downloaded or flashed while the module is installed.
After a reboot:

```sh
su -c cmf-arch-install                                   # Termux + root
bash /data/adb/modules/cmf_phone1_arch/install-cmf-arch.sh   # Gentoo chroot
```

The module's Action button runs `action.sh`, which only prints status checks.

The module needs `install-cmf-arch.sh` inside the zip, but that script is not stored in this
folder, so there is a single copy. `build-zip.sh` packs
[`installer/install-cmf-arch.sh`](installer/install-cmf-arch.sh) into the zip:

```sh
fork/kernelsu/build-zip.sh                 # writes fork/kernelsu/cmf-phone1-arch-ksu.zip
fork/kernelsu/build-zip.sh /tmp/out.zip    # or to another path
```

## mainline-charging/

See [`mainline-charging/README.md`](mainline-charging/README.md) for the mainline 7.3
charging additions (MT6375 HK AUXADC, battery temperature from the NTC, charger VBUS/IBUS
telemetry, SC8541 charge pump) and how to test them on slot b. The drivers themselves stay
in [`mainline/`](../mainline/).

## U-Boot → fastboot, phone-to-phone OTG flashing, and slot switching

All of this is taken from `installer/install-cmf-arch.sh`, `scripts/flash-debug-b.sh`,
`scripts/flash-stock.sh` and the repository docs. Nothing here is new.

**Phone-to-phone over USB-C OTG.** Connect the CMF Phone 1 to the rooted Android phone with a
USB-C to USB-C cable, and turn on OTG if the host phone asks. `fastboot`/`adb` need access to
`/dev/bus/usb`, so the installer runs them as root on Android hosts. After Arch boots, the CMF
Phone 1 shows up as a USB network device (`usb0`/`rndis0`) at `172.16.42.1`; the host uses
`172.16.42.2/24`.

**1. Enter U-Boot fastboot** (postmarketOS U-Boot on `lk`):

1. Power the phone off and unplug USB.
2. Power it on and hold **Volume DOWN** right after it vibrates.
3. Plug in USB.

Check which bootloader answers: `fastboot getvar product`. The stock bootloader reports
`k6878v1_64`.

**2. Put the stock bootloader back.** Nothing's Android kernel needs the stock MediaTek
bootloader, so stock `lk.img` (Nothing OS B4.1) is flashed to the `lk` partitions U-Boot
reports (`lk_a`, `lk_b`, `lk`; both slots if U-Boot cannot answer). The installer asks you to
type `FLASH` first.

**3. Enter stock fastboot:** power the phone off, then hold **Power + Volume DOWN** until the
fastboot screen appears, and plug in USB.

**4. Flash.** In stock fastboot the installer checks `product` is `k6878v1_64`, then:

- `scripts/flash-stock.sh <firmware images>` — stock Nothing OS B4.1 on both slots with AVB
  disabled. This **erases userdata + metadata**.
- `fastboot flash userdata out/rootfs.simg` — the Arch rootfs. This **wipes all data**.
- `scripts/flash-debug-b.sh` — writes `boot_b`, `init_boot_b` and `vendor_boot_b`, runs
  `fastboot --set-active=b` and reboots. Slot a is untouched.

The first Arch boot has a black screen; that is expected.

**Slot switching** (Nothing OS on slot a, Arch on slot b), in stock fastboot
(Power + Volume DOWN):

```sh
fastboot getvar current-slot                    # a or b
fastboot --set-active=a && fastboot reboot      # boot Nothing OS (slot a)
fastboot --set-active=b && fastboot reboot      # boot Arch Linux (slot b)
```

Going back to slot a only works while Nothing OS is complete there. If slot a is broken,
`scripts/flash-stock.sh` rewrites the stock software (erases data). Never lock the
bootloader while this system is installed.

## Other notes

- **Screenshots:** hold **Volume Up + Volume Down** together. `tetris-screenshot` waits 1.2 s
  for the volume pop-up to disappear, captures with `grim` and saves
  `~/Pictures/Screenshots/Screenshot_YYYYMMDD_HHMMSS.png`. It is enabled globally by
  `scripts/build-rootfs.sh`; if it does not trigger: `systemctl --user enable --now tetris-screenshot.service`.
- **On-screen keyboard:** squeekboard (input-method protocol). It shows up when a text field
  is selected; the keyboard button at the right of the home bar closes it until the next tap
  into a field. nothing-de has an "On-Screen Keyboard" setting for this.
- **Dotfiles:** legenddots Alacritty, Neovim and `.zshrc` were linked onto the Arch install,
  with zsh as the login shell.
- **synfetch-git** was installed from the AUR.
- **Locale:** the system locale was set to `en_US.UTF-8`, and a disk swapfile was added
  because swap was off.
