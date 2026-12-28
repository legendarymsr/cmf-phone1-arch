# Open work

Handoff list for the next session (state of 2026-12-24). The README's roadmap tables say *what*
works; this file says *what to do next* and where to start. Keep it current: strike what is done,
add what you find.

## Waiting for a test by the owner (needs hands on the phone)

| What | How to test | Code |
|---|---|---|
| Picture of the mainline display driver | look at the lock screen during a test boot of 7.3: colours, stripes, flicker, screen off and on | `mainline/tree-patches/display.patch`, `mainline/drivers/gpu/drm/panel/panel-samsung-s6e8fc3x02.c` |
| USB host on mainline 7.3 | a test boot (`mainline/test/boot73/run-test.sh`) with a USB stick or keyboard on an OTG adapter plugged in while it runs; its log (`out/boot73-log-<n>.txt`, "usb host" lines and dmesg) should show the device | `mainline/dts/mt6878-nothing-tetris.dts` (`&ssusb`), mtu3 changes in `mainline/apply-to-tree.sh` |
| USB keyboard over an OTG adapter | plug it in; `cat /sys/class/usb_role/*/role` should say `host`, `journalctl -b \| grep tetris-usb-role` shows "host (Type-C stack)" | `rootfs/overlay/usr/local/bin/tetris-usb-role` |
| Double-tap to wake (FT3519 port) | `sudo python3 mainline/test/gesture-test.py` on the phone, then double-tap the dark screen; touch must work after waking | `mainline/drivers/input/touchscreen/focaltech-ft3519.c` |
| Torch tile in the control centre | Nothing shell → swipe down → "Taschenlampe" | Nothing_Wayland `shell/nothing_de/control.py` |
| Fingerprint after a reboot | unlock with the finger after the next boots; if not: `sudo tetris-fp list`, `ls /dev/goodix_fp` (see docs/09, Fingerprint). Cause on 4 Dec: the phone still ran the old `tetris-fp-hal` without the TEE wait; deployed on 4 Dec | `rootfs/overlay/usr/local/bin/tetris-fp-hal` |
| Upper case on the lock screen | ⇧ key on the lock screen keyboard (tap: next letter, twice: caps lock); hot-installed into the old nothing-de 0.1.0 on the phone, active after a reboot | Nothing_Wayland branch `lockscreen-shift` (PR open) |
| Minecraft on the GPU | start the 26.3 instance from Prism as usual (wrapper command `tetris-vulkan` is set in its `instance.cfg`, old file `instance.cfg.vorher-2026-12-04`; backend Vulkan, max 60 FPS). Raise the render distance if it runs well. Tested on 4 Dec only with a direct Java launch (no Prism account dialog over SSH) | `rootfs/src/tetris-vk-compat`, `rootfs/overlay/usr/local/bin/tetris-vulkan` |
| Clock in the status bar | correct (CET) after the next reboot; `/etc/localtime` was linked by hand on 14 Nov | `scripts/build-rootfs.sh` (TIMEZONE) |

## Move to mainline 7.x: drivers

Status values as in the README. All ports live in `mainline/`, build for the phone kernel with
`mainline/test/build-for-phone.sh` (6.1) and for 7.3 as external modules in `out/mainline-7.3`
(`make ARCH=arm64 LLVM=1 W=1 M=<dir> modules`; modpost errors there only mean no Module.symvers).

### MT6375: all parts written; next: the HK auxadc and the SC8541 charge pump

Core (`mainline/drivers/mfd/mt6375.c`), Type-C (`tcpci_mt6375.c`), charger
(`mt6375-charger.c`) and ADC (`mainline/drivers/iio/adc/mt6375-adc.c`) are written and bind in the 7.3 test boot since 4 Dec (see "Only usable on 7.3" below).

1. ~~**ADC**~~ done 4 Dec: `mainline/drivers/iio/adc/mt6375-adc.c` (built for 6.1 and 7.3, binds on 7.3;
   scales checked against the vendor ADC). Binding not checked with dt-schema (install
   `dtschema` and run `make dt_binding_check` in the 7.3 tree).
2. ~~**Gauge**~~ done 4 Dec with our own algorithm (owner's choice):
   `mainline/drivers/power/supply/mt6375-gauge.c`, built for 6.1 and 7.3, reports the level on 7.3; current
   conversion checked against the vendor driver. Open: battery temperature (the vendor reads
   it through the HK auxadc `mediatek,mt6375-auxadc`, no port yet), tuning the anchors on a
   7.x kernel (rest time, full condition), saving the level across reboots (userspace).
3. Charger follow-ups: ADC readings (VBUS, IBUS) in the power supply through `io-channels`
   (`&mt6375_adc MT6375_ADC_CHGVIN` / `MT6375_ADC_IBUS`); the
   SC8541 charge pump (I2C11 0x6a, vendor `sc8541_charger.c`) for fast charging and PD above 5 V
   (then add higher sink PDOs in `mainline/dts/tetris-mt6375.dtsi`).

### Only usable on 7.3

These bind in the 7.3 test boot since 4 Dec. They need a 7.x kernel on the phone; on the vendor kernel the MT6375 core would take the chip
from the vendor charger and gauge (charging and battery level would stop).

- `mainline/drivers/mfd/mt6375.c`, `mainline/drivers/usb/typec/tcpm/tcpci_mt6375.c`,
  `mainline/drivers/power/supply/mt6375-charger.c`, `mainline/drivers/iio/adc/mt6375-adc.c`,
  `mainline/drivers/power/supply/mt6375-gauge.c` (checked read-only on the phone through
  i2c-dev: ids, RT2 bank, IRQ masks, every charger field decodes to the vendor driver's values)
- HL5280 audio switch = mainline `fsa4480` (`mainline/dts/tetris-hl5280-audioswitch.dtsi`)
- (in use since 24 Dec, see "Sound" below) AW88261 speaker amp = mainline `aw88261` with the vendor `aw882xx_acf.bin`
  (`mainline/dts/tetris-aw88261-speaker.dtsi`, checker `mainline/tests/check_aw88261_acf.py`)

### Done on the vendor kernel, built for 7.3

RT6010 haptics, FT3519 touch (incl. FOD, screen off, double-tap), LM3644 flash LED. Each is loaded
by `initramfs/init` right before the vendor module it replaces.

### Other rows of the README's 7.x table

- **Kernel config / device tree for 7.x**: builds (4 Dec). `mainline/apply-to-tree.sh` on a clean
  v7.3 (or `patches/mainline/0001-0003`), `make ARCH=arm64 LLVM=1 defconfig tetris.config`,
  `make Image modules dtbs`. **Boots on the phone into a test initramfs** (4 Dec):
  `mainline/test/build-boot73.sh`, then `mainline/test/boot73/run-test.sh <n>` (log in
  `out/boot73-log-<n>.txt` and `out/boot73-console-<n>.txt`; `boot73/lk-events.sh` shows how
  LK/ATF saw the run). A hang ends through softdog or the hardware watchdog in fastboot
  with the RAM log kept; the script waits and restores.
  Found on the way, all fixed in the dts: pinctrl-mt6878 wants the vendor reg-names (its 7.3
  binding says otherwise), and i2c-mt65xx's optional "vbus" regulator lookup searches the
  bus's children and found the TCPC's vbus-supply (a deadlock; I2C5 now has `vio18`).
  Test boots on 5 Dec (runs 18-33, branch `mainline/fb73`):
  - **simpledrm works**: the splash framebuffer is a no-map `reserved-memory` node in the
    board dts (the shim keeps it instead of LK's `mblock-15-framebuffer`); fbcon shows the
    console on the display (seen by the owner, run 27). The "no-map hangs" of 4 Dec were a
    shim bug (an unaligned 64-bit load with the MMU off; now `-mstrict-align`, `fdt64_ld`).
  - **USB device works (11 Dec, runs 44-47)**: the PC enumerates the phone under 7.3 (NCM
    network with telnet at 172.16.42.1, ACM serial shell on `/dev/ttyACM0`, high speed;
    "configured" 1.2 s after boot). Two causes, both fixed in mainline code that
    `mainline/apply-to-tree.sh` changes (in `patches/mainline/0001`/`0002`):
    - the controller sees no VBUS (it only reaches the MT6375): mtu3 now supports the vendor's
      `mediatek,force-vbus` (VBUS_FRC_EN | VBUS_ON in U3D_MISC_CTRL; mainline cleared them),
      set in `mt6878.dtsi`. IPPC OTG_STS then shows VBUS valid as on the vendor system.
    - the bootloader parks the USB2 PHY (U2PHYDTM0 0x02be00d4: forced pulldowns, suspend,
      transceiver): phy-mtk-xsphy's port init now clears UART/GPIO mode and the forced
      line states, as phy-mtk-tphy does (DTM0 then 0x02000000 = vendor).
    - Type-C (5 Dec): the MT6375 TCPC now reports the attach (sink, `SNK_READY`, usb-role device).
      Cause: our driver never wrote TCPC_ALERT_MASK (the TCPCI core only computes it; its
      own I2C driver writes it), and the software reset in `init` re-set the "all registers
      reset" fault after the core had cleared it: the unhandled fault alert kept the alert
      line up and pd_evt (an edge-latched event bit of the core) never came again. Now: reset
      in probe before the port registers, mask 0 until the interrupt is requested, then the
      alerts tcpci handles; the handler loops until no unmasked alert is left; the ROLE_CTRL
      to Look4Connection delay of the vendor (`start_drp_toggling`). Debug: module parameter
      `tcpci_mt6375.poll=1` (on the kernel command line; the init passes it to modprobe).
      "power ready off" still comes now and then (every 10-20 s), each time BC1.2 runs again.
    Not needed (tested): IDDIG forced in the IPPC, the vendor's analog PHY values (ACR0-6).
    Reference dump of the vendor system: `out/usb-vendor-regs.txt` (regdump.ko; out/ is not in git).
    Also fixed: telnetd in the test init needed devpts. Next for USB:
    - ~~Type-C role switch~~ done 11 Dec (runs 48-49): mtu3 is dual-role (`dr_mode = "otg"`,
      `usb-role-switch`, default peripheral, endpoint to the connector's port@0), the xHCI
      child `ssusb_host` registers its root hub (1 port). force-vbus only while the device
      side runs (`mtu3_start`/`mtu3_stop`), and with it OTG_SEL cleared as the vendor does
      (with OTG_SEL the port takes VBUS from the PHY's OTG signals: run 48 never connected).
      Tested by writing `/sys/class/usb_role/*/role`: device → host (root hub) → device
      (configured again after 1 s). Correction (11 Dec, runs 49-53): since run 49 the
      xHCI probe at boot timed out (-110) because the device side already owned the port
      (the root hub in the role test came from run 48). Fixed (merged 12 Dec with the clocks):
      default role host (no `role-switch-default-mode`), `mtu3_stop` sets OTG_SEL again;
      run 53: xHCI probes at boot. Not tested: a real device on the port (needs the owner
      with an OTG adapter: TCPM should then go source, enable the MT6375 OTG boost through
      the TCPC's vbus-supply and switch the role to host).
    - "power ready off" every 10-20 s with BC1.2 (see Type-C above): did not break the USB
      session in run 44 (11 min), still to understand.
    - upstream: both mtu3/xsphy changes are small and generic, candidates to send.
    - the 3.3 V PHY supply (MT6369 VUSB) still runs as the bootloader left it (dummy regulator).
    The Arch Linux ARM busybox has no `devmem`: the test initramfs has `mmio` instead
    (`initramfs/tools/mmio.c`); the old `wdt` lines with devmem were empty.
  - **Test loop: fixed 11 Dec (run 42)**: the phone now returns to fastboot by itself
    (64 s; expdb: `rst from: kernel`, `g_rgu_status 0x2`, `is abnormal boot: 0`). Before,
    no run did (the owner used Power + Volume down every time; the "runs 34-40 came back on
    their own" of 5 Dec was wrong). Cause: the preloader takes a non-zero NONRST_REG
    (0x1c00a020) as the saved reset status, and the shim's progress mark 0x7e700004 parsed to
    0x8401C6, an abnormal boot, after which LK booted the test kernel again. The test init
    now clears NONRST_REG right after start and before the reboot. Still open: a hang before
    the init (softdog or hardware watchdog reset) leaves the mark and will loop again; the
    shim's dual-mode clearing and the USB unbind before the reboot stay, not proven needed.
  - Debug aids: the shim writes progress marks to NONRST_REG (0x1c00a020; ATF prints it on a
    watchdog reset, `boot73/lk-events.sh`; the init clears it, see above); the kernel console goes to ramoops in debug_met
    (`out/boot73-console-<n>.txt`, also after a hang if the RAM survives); softdog panics on
    a hang before the init.
  Still open from 4 Dec:
  1. **Touch works since 12 Dec (run 87)**: `chip id 0x54`, `touch ready, 1080x2400`, input
     devices `fts_ts` and `fts_ts gestures`; its VDD is the MT6369 VTP LDO (see 3.). Not yet
     tried: real touches (needs someone at the phone), the double-tap gesture.
  2. **MT6878 clock drivers: written 11 Dec, merged 12 Dec**:
     `mainline/drivers/clk/mediatek/clk-mt6878-{apmixedsys,topckgen,vlpckgen,peri}.c` and
     `mainline/include/dt-bindings/clock/mediatek,mt6878-clk.h`, generated from the vendor
     driver by `mainline/tools/gen-mt6878-clk.py` (403 clocks: 10 PLLs, topckgen, VLP,
     infra/peri/I2C-wrap/UFS gates; hardware-voter muxes as plain parent selectors; GPU PLLs
     left out). W=1 clean. Run 52: all bind, 308 of 347 rates equal the vendor's
     (`out/clk-vendor-summary.txt`); the rest are runtime state (audio, SPI1, VENC, CPU DVFS)
     or vendor naming bugs. The PLLs use the set/clr ops (the generic ones write power bits
     at offset 0). Open: dt-schema binding files for the new compatibles, CLK_IS_CRITICAL
     for bus clocks before dropping `clk_ignore_unused`.
     **Consumers on the real clocks (12 Dec, runs 81-82)**: the 13 I2C buses (I2C-wrapper
     gate + `peraop_dma_b`), UART0/1 (`peraop_uart0/1`) and USB (`top_usb_sel`,
     `top_usb_xhci_sel`) in `mt6878.dtsi`; the fixed `i2c_clk`/`dma_clk` are gone. All
     devices bind as in run 80, USB is configured at high speed. Run 81 found a driver bug: the
     I2C-wrapper registers only answer while `top_i2c_sel` runs, which the I2C driver now gates
     between transfers, so reading `clk_summary` took an external abort; the I2C-wrapper
     gates have `CLK_OPS_PARENT_ENABLE` now (as upstream mt8196 does). Not wired yet:
     `peraop_ssusb0_frmcnt` (the mtu3 binding wants the clocks in a fixed order before
     `frmcnt_ck`; on through `clk_ignore_unused`) and SPI (no SPI device used yet). The
     test boot has `oops=panic` now, so an oops under a spinlock no longer hangs the run.
     The `rcu_free_sheaf` oops of runs 50-63 is fixed (12 Dec): a bug in mainline 7.3's
     `pinctrl-mtk-mt6878.h`, whose EINT table leaves out GPIO117-195 (137 entries for
     `ap_num` 216). `mtk_eint_do_init` read past the table and wrote u16 pin numbers at
     garbage indices behind `pin_list[inst]` on the heap; in the crashing runs that was
     193 (0x00c1) into a slab sheaf's `->cache`, so the crash depended on the image layout.
     Found with KASAN (run 74: `Write of size 2` in `mtk_eint_do_init`). Fix in
     `mainline/drivers/pinctrl/mediatek/pinctrl-mtk-mt6878.h` (the missing pins as
     `EINT_INVALID_BASE`, as pinctrl-mt6858 does): runs 75-77 (KASAN) and 78-80 clean,
     the MT6375 interrupt on EINT 15 still counts. To send upstream (needs the `Fixes:`
     commit). Debug builds: `EXTRA_CONFIG=mainline/test/boot73/kasan.config` for
     build-boot73.sh (software tag KASAN, shim 52 MB, boots). The test init waits only 2
     min for `/tmp/done` now, so an unattended run with USB connected ends by itself.
  3. **PMIC regulators: 12 Dec, runs 83-87** (branch `driver/mt6878-pmic`). SPMI controller
     `mediatek,mt6878-spmi` with the `mt8195-spmi` fallback (same registers as the vendor's
     MT6878 table); new `mainline/drivers/mfd/mtk-spmi-pmic.c` (MT6363/MT6369 core: chip ID,
     interrupt controller with the vendor's IRQ tables, child devices) and
     `mainline/drivers/regulator/mt6369-regulator.c` (2 bucks, 15 LDOs); mainline's
     `mt6363-regulator` under `regulators@30`; bindings `mfd/mediatek,mt6363.yaml` and
     `regulator/mediatek,mt6369-regulator.yaml` (`dt_binding_check` clean except the
     maintainer field, which wants a real address as all our bindings do). Runs 83-86 timed
     out on every SPMI read: a **bug in mainline's spmi-mtk-pmif**, `mtk_spmi_probe()` sets
     up the SWINF channel only after `spmi_controller_add()`, so a built-in PMIC driver
     probing right away sent its command into `PMIF_INIT_DONE` (channel index 0). Found by
     reading through MMIO from the init (SWCID 0x63, 0x69, 0x15 for SID 4, 5, 6); fixed in
     `mainline/drivers/spmi/spmi-mtk-pmif.c`, to send upstream (needs the `Fixes:` commit).
     Run 87: all 52 regulators (35 MT6363, 17 MT6369) read; the MT6369 matches the vendor's
     (`out/regulators-vendor.txt`) except the ones the vendor turns on at runtime (vfp,
     vcn33-1); the MT6363 LDOs read with their calibration offset (vio18 1.82 V for 1.8 V),
     the bucks differ by DVFS. VEMC read 1.2 V instead of 3.0 V: two
     **bugs in mainline's mt6363-regulator** (the hardware strap was applied to the calibration
     register, the range lookup compared the wrong way round; a set would have written wrong
     bits), fixed in `mainline/drivers/regulator/mt6363-regulator.c` (run 88: 3.05 V with the
     calibration), to send upstream. PMIC interrupts work since run 93 (RCS
     line, EINT 212, through the SPMI controller; mainline's handler looked at the wrong bits
     (`bit / 7`) and never acknowledged slaves without a driver, to send upstream). Open: only VTP has
     constraints, the rest stays as the bootloader left it.
  4. ~~UFS~~ **reads since 23 Dec (run 88)**: mainline's `ufs-mediatek` with the vendor's clocks,
     resets from `ufscfg_pdn`; M-PHY and power domain are run by the firmware (no `phys`, as
     the vendor's PHY driver does nothing here). 83 partitions, the hash of `boot_a` equals
     the vendor system's, 512 MiB at 1.0 GB/s. Supplies: VEMC and VUFS18 always on without
     voltage limits; VUFS12 is on from the bootloader, the vendor turns it off. Not tested:
     **writes**, runtime suspend over a long time. Binding: `mediatek,ufs.yaml` wants `phys` and
     one clock for this fallback compatible.
     **Arch Linux boots on 7.3 (run 90)**: `ROOTFS=1` for build-boot73.sh starts systemd from
     userdata, which is only read (read-only block devices, ext4 `noload`), with an overlay in
     RAM; the vendor services are masked. systemd reaches `running`, SSH at 172.16.42.1,
     touch, haptics, charger and gauge present, console on the display. `boot73/guard` saves
     the journal and returns to fastboot after 4 min (earlier: `touch /tmp/done`);
     Run 91: the **Nothing shell runs on 7.3** (lock screen; software rendering on simpledrm),
     zram swap works. Run 92: **touch works** (over 1000 interrupts from real use), the owner
     unlocked the shell with the on-screen keyboard and an app (chatty) ran.
     LK's text ("Orange State ...") stayed on top of the shell: it is on a layer of its own
     (OVL0_2L layer 1, buffer 0xfeac6000), which the boot shim now switches off and clears (run
     92: gone, confirmed by the owner). `HOLD=<s>` makes the Arch run longer.
     `boot73/live-probe.sh <n>` collects state and screenshots meanwhile. Not there yet:
     nftables (module not in the test set). `FAST=1` builds only the modules in
     `boot73/modules.txt`.
  5. ~~CPU clocks, temperatures, keys~~ **work since 23 Dec (run 93)**:
     - CPU clocks: mainline's `mediatek-cpufreq-hw`, only device tree nodes; a fixed loop takes
       7.8 s at 450 MHz and 1.9 s at 2.0 GHz (little), 1.8 s at 400 MHz and 0.29 s at 2.5 GHz
       (big).
     - Temperatures: `mt6878-lvts.c` only reads, the firmware runs the sensors. The formula
       was compared with the vendor driver on 6.1 (within 0.9 degrees, read seconds apart).
       The calibration comes from the bootloader's device tree through the boot shim: reading
       the efuses at 0x11f10000 **hangs the bus**. Not tested: throttling at 90 degrees and
       the shutdown at 115 degrees; the GPU sensor is left out (needs the GPU's power).
     - Keys: volume down is a GPIO, power and volume up come from the MT6363. Not tested:
       long press (the reset stays as the bootloader set it), wakeup from suspend.
     These drivers are built for 7.3 only (6.1 has the vendor's).
  6. ~~GPU~~ **renders since 23 Dec (runs 94, 95)**: mainline's `panthor` on the Mali-G615 with
     linux-firmware's `arch11.8`. Its power controller GPUEB speaks nearly the MT8196's
     protocol: MT6878 variants in `mtk-gpueb-mailbox.c` and `mtk-mfg-pmdomain.c` (other
     offsets in the status memory, one supply, the GPUEB is always on). Run 95: the Nothing
     shell renders on the GPU and is copied to simpledrm, the clock scales from 265 to
     1047 MHz. **Needs Mesa 26.3**: 26.2.6, which is installed on the phone, does not know the
     G615; 26.3.3 is in the Arch Linux ARM repository (tested in the RAM overlay only).
     `tetris-nothing-session` picks the GPU if Mesa supports it (started the session in run 96).
     Run 95 ended in a garbled screen after a SuperTuxKart race. Two fixes: the mailbox driver
     freed its channel only after handing over the reply, so a command sent at once got stuck
     (-ETIMEDOUT, then -EPROTO in the log); and simpledrm copied frames the GPU had drawn
     without syncing the CPU's caches (found by reading the code, the garbage itself was not
     captured). Run 96 with both: a visible race of over a minute, the panel memory equal to
     the compositor's picture before and after it, 150 confirmed GPU power cycles, no driver
     error. Both are upstream candidates.
     Open: SuperTuxKart dies with SIGSEGV when it is terminated (both times; cause unknown).
     Not tested: Vulkan (panvk, needs a newer libdisplay-info), load over several minutes, GPU
     temperature (sensor 23 is left out).
  7. ~~Wi-Fi~~ **works as a station and as a hotspot since 24 Dec (runs 100-106)**: mainline's `mt7921` with a
     platform part (`mt7921/soc.c`, `soc_mcu.c`, `soc_nvram.c`) on top of
     `drivers/soc/mediatek/mt6878-consys.c`, which switches the radio subsystem on while a core
     is in use and offers a reset line per core (Bluetooth uses one as well). Both have bindings.
     The firmware knows only the older "CE" commands, so the driver translates; it shares out
     the channel time and negotiates the aggregation itself, and cannot switch the RX header
     translation per station. Before the start the boot ROM calibrates the radio with the
     factory's data (0.9 s); `tetris-wlan-nvram` fetches them from `nvdata` on the first start.
     Tested: 2.4 GHz with WPA2 through NetworkManager, 1 GB download at 5.3 MB/s (vendor
     system at the same place: 3.5 MB/s in one short test), 1000 pings beside and after it without
     a loss, the phone's own MAC address. Restart after a firmware crash (processor held in
     reset): noticed when the next scan does not end (20 s) or a command gets no answer, then it
     reconnects. Unloading in the middle of that. Suspend with `pm_test` "devices" and
     "platform" (all devices, power domain off, no real sleep): connected again about 2 s after the
     resume. The service was run by hand on a system without the file.
     5 GHz: networks are found, fewer in the first scan after a start; with
     `wireless-regdb` and a country set the first scan finds some as well (now in the package list).
     Not tested: a connection on 5 GHz (no such network at hand), WPA3, open networks, real
     sleep, the service at a normal boot.
     Hotspot: tested with one client on 2.4 GHz (20 MHz, 802.11n, WPA2, wpa_supplicant in AP
     mode): joined twice at the first try with the final driver, address by DHCP, 100 MB download
     at 3.7 MB/s, 20 of 20 pings beside it. The firmware drops frames for a station it is still
     setting up, so the driver waits for its answer before the association is confirmed.
     Through NetworkManager since run 112: `tetris-hotspot on|off|status` (rootfs, needs
     `dnsmasq`, now in the package list). In a Wi-Fi network the phone stays connected and the
     hotspot runs beside it on the same channel (second interface `ap0`), else it takes `wlan0`.
     Sharing the connection (DHCP, DNS, NAT with nftables) was tested with a simulated client (a
     network namespace on the phone), switching on and off ten times, and four forced firmware
     restarts with both running: the network was back after 12 s, the hotspot was up again for
     NetworkManager (whether it is on the air then was not checked).
     Not tested: a real device on the hotspot of `tetris-hotspot`, several clients, 5 GHz,
     power saving clients over a longer time. No 802.11ax there.
     Next: `runtime-pm` together with `deep-sleep` (debugfs) lost all pings in one of three tries
     and once a command, so both stay off;
     the regulatory power limits (`SET_RATE_TX_POWER` is dropped, the limits in the calibration
     data apply).
     In run 106 the phone was reset around a suspend test that also
     re-armed the hardware watchdog by hand; five suspends in a row without that (three of them
     "platform", one after a crash of the firmware) were clean, with the gauge's I2C warning gone.
     Upstream candidate: `pinctrl-mt6878` lacks `drive_set`/`drive_get`, so it refuses
     `drive-strength`.
     Upstream candidate: the error code of a missing firmware file ends up as capability bits
     (`mt792x_core.c`).
  8. ~~Bluetooth~~ **works since 24 Dec (runs 107-111)**: own driver `drivers/bluetooth/btmt6878.c`,
     a child of the radio subsystem (`mt6878-consys.c` has the core's power sequence and its reset
     line). The bootloader has loaded the firmware; HCI packets go through two rings in its memory
     (the vendor's "BEIF"). The core is off while the HCI device is closed; the first start
     calibrates the radio (0.6 s, 0.9 s in all). `tetris-bt-addr@hci0` (udev rule) hands over
     the address from `nvdata`, without it BlueZ does not use the controller.
     Tested: scans (9 to 11 devices, 7 with Wi-Fi connected), no lost ping on Wi-Fi during a scan,
     LE connection to a PC with intact data (only 9 packets: the PC then asked for a pairing and closed it),
     dozens of times off and on, restart after a provoked firmware crash,
     suspend with `pm_test` "devices", unloading while it is on, the address service after
     loading the driver twice.
     With a PC as the other side (runs 110, 111): pairing (without a code), data over classic
     Bluetooth at 131 kB/s out and 148 kB/s in without a wrong byte, music (A2DP) to the PC, a
     test tone without a gap. Voice (HFP with mSBC) in both directions without a gap; switching
     off, a firmware crash and unloading in the middle of it, voice works again after each.
     Voice does not go through HCI in this chip but through a memory of its own; the driver makes
     HCI packets of it, so PipeWire needs nothing special. The memory holds the coded data,
     therefore the older CVSD (headsets without mSBC) stays silent: it would need a coder.
     Not tested: real headphones, keyboards and mice, pairing with a code, real calls (no modem), the
     phone's own microphone and speaker during Bluetooth voice, real sleep,
     the address service at a normal boot.
     Findings: the firmware claims support for synchronization trains and the newer codec commands but refuses them
     (the driver hides both); it reports its state as data for a connection that does not exist
     (0x2efd, passed on as a diagnostic packet); it often switches off before it answers the command for that; with
     "no preference" as transmit power, which 7.3 asks for, it advertises with only -22 dBm. The
     vendor kernel gets the same values for the same commands. A PC did not see
     the phone's LE advertising in short tests, under either kernel; cause open.
     Next: the core's sleep mode (it stays awake while Bluetooth is on), keeping the
     calibration over a restart, the modem's coexistence signal once there is a modem.
  9. ~~Sound~~ **works since 24 Dec (runs 113-116)**: audio front end and card
     (`mainline/sound/soc/mediatek/mt6878/`), codec of the MT6369 (`sound/soc/codecs/mt6369.c`),
     its 26 MHz clock from the MT6685 (`clk-mt6685.c`), UCM profile `conf.d/mt6878`.
     Tested: speaker, earpiece and microphone, alone, together and while switching; S16/S24/S32,
     periods from 48 to 4800 frames; with the power domain off in between; the profiles in PipeWire;
     loading and unloading. With a 1 kHz tone the microphone hears speaker and earpiece (only
     levels were measured, nothing recorded); the earpiece's level is within 1 dB of the vendor
     kernel's and its registers are the same. The calibration of the data lines from the PMIC gives
     the same phases every time (3 and 4, vendor 3 and 3).
     Not tested: headphones and headset microphone (the output switches on, nothing was plugged in),
     listening by ear, sleep.
     Findings: ASoC switches the pins of a component itself when streams open and close; doing it
     in runtime PM as well corrupts the pin controller's records (crash in run 115).
     The first result of the calibration may still belong to the phase before.
     Next: jack detection (accdet of the MT6369), then the headset buttons; gain for the two channels of the
     headphones and DC trim, which the vendor does; the vendor raises the MT6363's VS1 during
     capture, we do not.
  10. ~~Real-time clock~~ **works since 24 Dec (run 117)**: `drivers/rtc/rtc-mt6685.c`, a child of the
     MT6685 clock chip like its clock buffers (`drivers/mfd/mt6685.c`). It counts in UTC from 1968,
     like in the vendor's systems, so both see the same time.
     Tested: the kernel sets its time from it at boot; the alarm interrupt, set and cancelled, waking the phone;
     setting the time, over the end of a year and a leap day.
  11. ~~Sleep (s2idle)~~ **works on 7.3 since 24 Dec (runs 118-120)**, woken by the alarm. Before
     that, suspend had only been tested with `pm_test`. Three bugs were in the way:
     - mtu3 refused with -16 while the gadget was connected: the controller does not go to sleep
       with the VBUS we force; the driver takes it back for the time (`mtu3_force_vbus`).
     - genpd switches the GPU's power domain on in the noirq phase of resume, where the interrupt
       of the GPUEB mailbox was still off: the request timed out after 0.5 s, and a clock was
       released once too often per sleep, until `clk26m` hit zero after about nine. The mailbox
       interrupt is now `IRQF_NO_SUSPEND` (upstream candidate, `mtk-gpueb-mailbox.c`).
     - Bluetooth restarts after a sleep. When the next sleep came within that second, it lost its
       power in the middle and stayed off; switched on by hand, it found no LE devices until the
       driver was loaded again (seen once). Its suspend now waits for the restart.
     Tested in 43 sleeps in one boot, most of 3 to 10 s, one of 100 s, some without a pause, none
     failed: Wi-Fi is connected again after 1 to 2 s, then without a lost ping; playback, microphone
     and rendering on the GPU go on; Bluetooth restarts and finds devices (connections are lost,
     its core has no sleep mode yet); USB comes back.
     Charger and Type-C controller wake the phone as well, meant for plugging and unplugging. With a
     full battery on the PC's hub they do so by themselves: the input dips and "power ready"
     toggles (see run 112). For the 100 s they were not allowed to wake it.
     Not tested: the power key as wake source, a sleep without the cable, hours of sleep,
     the current while asleep.
  12. ~~CPU idle states~~ **CPU off, cluster off and MCUSYS off work since 24 Dec (runs 121, 122)**:
     the vendor's PSCI parameters in `mt6878.dtsi`, and the system timer that wakes CPUs whose own
     timer stops. When idle the CPUs are off for about 90 % of the time, and also in s2idle.
     Tested with each step: over 10 sleeps, Wi-Fi, playback and microphone; with MCUSYS off also Bluetooth
     (scan after each sleep). The firmware counts the times MCUSYS was off at 0x11b1f4.
     Gain in idle with the display on: CPU and cluster off about 18 of 390 mW, close to the noise
     (charger input minus battery); MCUSYS off nothing measurable.
     The firmware refuses these states for the first 30 s or so after the start (hundreds of thousands
     of refusals, then almost none). The vendor kernel shows the same, so it is not our set-up.
     Not tested: MCUSYS off with the display off and without USB. On the vendor kernel the phone
     resets then (see `tetris-cpuidle`).
     The two deepest states (`system-vcore` 0x020100ff, `s2idle` 0x020180ff) can be entered too (run
     123, only a few minutes and 4 sleeps, no Wi-Fi or sound), but are **not in the device tree**: they
     save nothing yet and the vendor kernel's reset is unexplained. The SPM's counters show that the
     26 MHz clock and VCORE were off for 0 % of the sleep. Still requesting them (`SPM_REQ_STA_*`,
     0x1c001860 and on; read while awake, so part of it may be gone in sleep):
     - the display: switched off since run 136, but its power domain stays on (item 14);
     - the modem, although it was never started (all `MD_*` requests);
     - peripheral clocks (`PERISYS`, `CG_CHECK`), SSPM and MCUPM.
  13. `dtbs_check` (dtschema in a venv works): besides the missing clock bindings it flags
     the pin controller's `reg-names` order against the mainline binding, the FT3519 and
     watchdog nodes, and the AW88261's missing `dvdd-supply`.
  14. ~~Display driver~~ **works since 24 Dec (runs 133-136)**: `mediatek-drm` with two overlay
     blocks, DSC, DSI and PHY for the MT6878 (`mainline/tree-patches/display.patch`) and our panel
     driver. It replaces simpledrm at boot. Tested: 120.02 and 60.01 Hz (frame time read from the
     DSI), brightness, the Nothing shell with pixman and on the GPU (Mesa 26.3.3 in the RAM overlay),
     screen off and on (PLL and clocks off), 2 sleeps with the screen on and 2 with it off.
     Screen off saves about 0.6 W (4 rounds; the charger's ADC is too rough for absolute values).
     The first commands to the panel timed out until the DSI got its interrupt before it
     registers the host: with the panel already there the registration brings up the whole display.
     Not tested: the picture by eye, hours of use, sleep current.
     Open, in this order:
     - **DISP power domain off.** Its reset clears 0x14000a00/a04/a08, and without them the kernel
       cannot write the routes (0xc04-0xe2c). Only the secure world sets them: SMC
       `MTK_SIP_CMDQ_CONTROL` (0x518) with 1 (`CMDQ_ENABLE_DISP_VA`) starts a list on secure GCE
       thread 29. On 7.3 the GCE cannot fetch instructions, as its IOMMU (0x1e802000, larb 41) has
       no driver. Needed: IOMMU data for the MT6878, SMI larbs, the GCE, and the SMC after each
       power-on. Until then `MTK_SCPD_ALWAYS_ON`.
     - MM_INFRA, the parent of DISP, is a domain with hardware voters.
     - with the IOMMU: scattered buffers, so the GPU can render straight into any buffer.
     - colour blocks (CCORR, AAL, GAMMA, DITHER), AFBC, high brightness for the fingerprint sensor.
     - `rmmod mediatek-drm` warns in `devm_mipi_dsi_detach` (the host goes first).
     - the touch driver has no notification of screen off (a panel follower on 7.x).
- Blocked (need blobs or a whole subsystem): modem, GNSS, camera,
  sensors hub, fingerprint TEE.
- Chips in the vendor DT that are **not fitted** on this phone (no nodes needed): rt5133, both
  rt6160, rt4831, rt5512, upm6720.

## Open features on the current (vendor) system

- **Desktop OpenGL on the GPU**: Zink on the Mali Vulkan (with `tetris-vk-compat`) would give
  OpenGL 4.x, but Mesa's EGL only loads Zink on Wayland with a DRM render node (`failed to
  create dri2 screen`; with `LIBGL_ALWAYS_SOFTWARE` Zink wants a CPU device). Needs a Mesa
  patch: Zink through kopper on the swrast path with a hardware Vulkan device.
- **libhybris patch 0004** is only rebuilt into the Vulkan Wayland platform on the phone
  (`/opt/libhybris/lib/libhybris/vulkanplatform_wayland.so`, old one `.orig`); the EGL Wayland
  platform shares the file and gets it with the next `build-libhybris.sh` (untested there).

- **Calls**: no audio; incoming calls only on MIPC (`rootfs/src/tetris-mipc`, `tetris-voicecall`).
- **Standby**: the SoC hangs in deep sleep; suspend is disabled.
- **GPS first fix**: needs a test outdoors.
- **Headset over USB-C adapter**: untested.
- **Unexplained reset** on 14 Nov 2026: first boot after an empty battery, journal ends at 480 s
  without an oops (`journalctl -b <n>`; the pstore console record on the phone is a stale one
  from 1 Nov, kernel build #1). Watch whether it happens again.
- **Charger asleep on a PC port at end of charge** (vendor kernel): power ready 0, IBUS 0, the
  battery carries the load (-30 to -70 mA). Seen with the vendor driver; unclear whether it is
  intended. Check with a wall charger. Run 112 (7.3) explains it: behind the PC's hub and cable the
  input sags by about 1.8 mV per mA, down to the charger's limit of 4.4 V at 275 mA; with the
  battery at 4.33 V too little is left and the charger stops for a moment. A higher limit (4.5
  to 4.7 V) was tried and only takes less current, so it stays at the vendor's 4.4 V.
- Android `charger` service in the Halium container restarts every 5 s ("cannot set
  capabilities for charger"): harmless, but noise and wakeups; could be disabled in the container.
- **Nothing shell on the phone is old**: the installed nothing-de 0.1.0 is from 14 Nov (Nothing_Wayland
  `2c84408`); main has themes, splash etc. since. Rebuild and install it (makepkg on the phone),
  then `lockscreen.py` comes from the package again.
- Harmless kernel warnings at boot: `enable_irq` unbalanced in `mt6375_battery` (via
  `fg_sw_bat_cycle_accu`), `scs_patch` on module load.
