# 7. Kernel, Treiber und Patches

**🇩🇪 Deutsch** · [🇬🇧 English](../07-kernel-drivers-patches.md)

Dieses Kapitel erklärt, woraus der Kernel des Telefons besteht, welche Änderungen wir
vornehmen und warum. Es gilt für alle Teile, die fremde Software verändern: den Kernel,
die Gerätetreiber, libhybris, wlroots und ModemManager.

## 7.1 Was ist ein Patch?

Ein **Patch** ist eine Textdatei, die beschreibt, welche Zeilen in einer fremden
Quelltext-Datei geändert werden. Sie hat das Format von `git diff`. Die Datei beginnt mit
einer Beschreibung (`Subject:` und der Text darunter), danach folgen die Änderungen.

Patches sind das Herz der Anpassung: Wir verändern **keine** fremden Quellen direkt.
Stattdessen liegt jede Änderung als eigene Datei im Repository. Das bleibt überprüfbar,
und bei einer neuen Version der fremden Software kann man die Patches gezielt wieder
anwenden.

Die Patches wendet das Skript `scripts/fetch-sources.sh` auf die Kernel-Quellen an. Die
Pakete libhybris, wlroots und ModemManager wenden die Pkgbuild-Skripte auf dem Telefon an.

## 7.2 Übersicht aller Patches

| Datei | Ziel | Was er ändert | Pflicht? |
|---|---|---|---|
| `patches/kernel/0001-net-backport-SO_PEERPIDFD.patch` | Kernel (Netzwerk) | Rückportiert `SO_PEERPIDFD` aus Linux 6.5 | Pflicht fürs Desktop-Profil |
| `patches/kernel_device_modules/0001-mtk-battery-kernel-gauge-default.patch` | Akku-Treiber | Startet die Warteschlange der Akku-Unterbrechung vor deren Anforderung | Pflicht (verhindert einen NULL-Zeiger-Absturz) |
| `patches/kernel_device_modules/0002-mt6369-readable-pmic-reg-clear.patch` | Audio-Codec MT6369 | Ergänzt eine Leseroutine für einen Mixer-Schalter | Pflicht für Audio-Erkennung (PipeWire) |
| `patches/kernel_device_modules/0003-s6e8fc3x02-hbm-mode-notifies-fingerprint.patch` | Display-Treiber | Meldet dem Fingerabdruck-Treiber, wenn der Hochhelligkeitsmodus (HBM) an ist | Pflicht für den Fingerabdruck |
| `patches/kernel_device_modules/0004-ft3519-resume-like-suspended.patch` | Touch-Treiber | Stellt den Touch nach dem Aufwachen korrekt wieder her | Pflicht (sonst bleibt der Touch tot) |
| `patches/kernel_device_modules/0005-mtk-battery-kernel-gauge-charge-full.patch` | Akku-Treiber | Setzt den Ladestand auf 100 %, wenn der Akku voll ist | Pflicht (sonst bleibt der Ladestand zu niedrig, und das Laden scheint ewig zu dauern) |
| `patches/kernel_modules/0001-bt-mt66xx-optional-linux-hci.patch` | Bluetooth (`mt66xx`) | Optionale Variante: Bluetooth als Linux-HCI-Gerät | Nein, nur mit `TETRIS_LINUX_HCI=1` (experimentell) |
| `patches/libhybris/0001-egl-stub-EGL_EXT_device_query-for-GTK4.patch` | libhybris | Gibt EGL-Erweiterungen an, die GTK 4 verlangt | Pflicht für GTK-4-Apps |
| `patches/libhybris/0002-egl-surfaceless-mesa-platform-for-mutter.patch` | libhybris | Unterstützt die „surfaceless“-EGL-Plattform für den GNOME-Shell (Mutter) | Pflicht für das Desktop-Profil |
| `patches/libhybris/0003-wayland-server-texture-format-for-rgbx-buffers.patch` | libhybris | Liefert für RGBX-Puffer ein Format, das Compositoren akzeptieren | Pflicht für Spiele (SDL) und GNOME |
| `patches/wlroots/0002-hwcomposer-backend-hybris-allocator.patch` | wlroots 0.20 | Neues Backend für den Android-Composer und einen Speicher-Zuteiler über libhybris | Pflicht für die GPU-Oberfläche |
| `patches/modemmanager/tetris/…` (5 Dateien) | ModemManager | Plugin für das MediaTek-Modem | Pflicht für Mobilfunk |

Der Patch für wlroots (`0001`, „Revert layer-shell“) stammt von phoc 0.57 und wird nicht im
Projekt gespeichert. Das Skript `build-wlroots-phoc.sh` lädt ihn direkt von GitLab.

### 7.2.1 Kernel: `SO_PEERPIDFD` (`kernel/0001`)

**Problem:** Ab GNOME 49 holt sich der Desktop über den Nachrichtenbus D-Bus eine
**pidfd** des Anrufers (eine sichere Prozessreferenz). Der Bus `dbus-broker` gibt sie nur
heraus, wenn der Kernel den Socket-Schalter `SO_PEERPIDFD` kennt. Linux 6.1 kennt ihn noch
nicht. Ohne ihn schlägt die Fernanmeldung fehl (Meldung „D-Bus broker doesn't support pidfd“).

**Lösung:** Der Patch überträgt die Funktion aus Linux 6.5 (Commit `7b26952a91cf`) in unseren
Kernel. `pidfd_prepare()` ist im Kernel bereits vorhanden.

**Wo wirksam:** Nur im Desktop-Profil, aber der Kernel wird für alle Profile mit diesem Patch
gebaut.

### 7.2.2 Akku: Warteschlange vor dem Anfordern, voller Akku (`kernel_device_modules/0001`, `0005`)

**Problem:** Der Treiber des Akku-Messgeräts (`mtk-battery`) fordert eine Unterbrechung an,
bevor seine Warteschlange (`wait_que`) initialisiert ist. Im Fehlerfall dereferenziert der
Kernel einen NULL-Zeiger.

**Lösung:** Die Initialisierung der Warteschlange wird vor das Anfordern der Unterbrechung
verschoben. Dazu kommt ein Kommentar im Patch, der die Ursache erklärt.

**Voller Akku (`kernel_device_modules/0005`):** Ohne Androids `fuelgauged` läuft das
Messgerät mit seinem Kernel-Algorithmus. Der zählt nur Coulomb ab dem in der RTC gespeicherten
Ladestand und korrigiert ihn nie. Das Ladegerät MT6375 meldet außerdem nie „voll“, weil es
nach dem Ladeende das Laden wieder einschaltet. Ein Fehler im gespeicherten Ladestand blieb
deshalb für immer: Das Telefon zeigte stundenlang 49 % bei vollem Akku (4,45 V, kein Strom).
Der Patch nimmt den Akku als voll an, wenn ein Ladegerät steckt, VBAT mindestens 4400 mV ist
und drei periodische Aktualisierungen (3 min) lang weniger als 150 mA fließen. Der neue
Handler für `FG_INTR_CHR_FULL` setzt dann den Startpunkt auf 100 %, setzt den Coulomb-Zähler
zurück und den angezeigten Ladestand auf 100 %. Im Kernel-Log: `fg_check_chr_full ... charge
full` und `fgr_chr_full_handler`.

### 7.2.3 Audio: Lesbarer Mixer-Schalter (`kernel_device_modules/0002`)

**Problem:** Ein Schalter im Audio-Codec `MT6369` hat keine Lesefunktion. Das Lesen schlägt mit
`-EPERM` fehl. Dann kann `snd_mixer_load()` (von PipeWire für die Erkennung eines
Kopfhörers verwendet) für die ganze Soundkarte nicht laden.

**Lösung:** Eine Lesefunktion, die immer 0 liefert.

### 7.2.4 Display: Fingerabdruck und Hochhelligkeit (`kernel_device_modules/0003`)

**Problem:** Der optische Fingerabdrucksensor nimmt nur bei eingeschaltetem
Hochhelligkeitsmodus (HBM) ein Bild auf. Auf Android schaltet das der Composer.
Unter Linux gibt es keinen Composer in dieser Rolle, deshalb meldet der Panel-Treiber die
Umschaltung nun direkt an den Fingerabdruck-Treiber (`mtk_panel_proc_hbm(1)`).

### 7.2.5 Touch: Aufwachen nach dem Schlaf (`kernel_device_modules/0004`)

**Problem:** Der Touch-Treiber `ft3519` entschied beim Aufwachen anhand von Flags, ob er den
Gestenmodus oder den normalen Modus wiederherstellt. Wurde der Fingerabdruck-Modus im
ausgeschalteten Display gesetzt, nahm er den falschen Pfad. Die Unterbrechung blieb dann
aus, und der Touch funktionierte erst nach einem Neustart wieder.

**Lösung:** Der Treiber merkt sich beim Schlafen, in welchem Modus er war (`fts_suspended_in_gesture`).

### 7.2.6 Bluetooth: Linux-HCI (`kernel_modules/0001`, optional)

Standardmäßig spricht Bluetooth über den Android-Gerätepfad `/dev/stpbt`, und die Brücke
`tetris-bt-bridge` übersetzt nach `/dev/vhci`. Der Patch erlaubt, stattdessen direkt ein
normales HCI-Gerät anzulegen (`USE_DEVICE_NODE=0`). Die Option `TETRIS_LINUX_HCI=1` beim
Kernel-Build schaltet das ein. Der Kommentar in `build-kernel.sh` nennt: Diese Variante hat den
Start schon einmal verhindert. Deshalb ist sie standardmäßig aus.

### 7.2.7 libhybris: drei Anpassungen

| Patch | Problem | Lösung |
|---|---|---|
| `0001` EGL-Erweiterung | GTK 4 verlangt die Erweiterung `EGL_EXT_device_query`, libhybris kennt sie nicht | Erweiterung wird gemeldet, Funktionen geben nur das Nötigste zurück |
| `0002` Surfaceless | Mutter (der GNOME-Shell) fragt im Headless-Betrieb nach der Plattform `EGL_PLATFORM_SURFACELESS_MESA`. libhybris kennt sie nicht | Abbildung auf den offscreen-Modus des Android-Treibers (ohne Fensterprotokoll) |
| `0003` RGBX | Compositoren akzeptieren für EGL-Wayland-Puffer nur `RGB` oder `RGBA`. Spiele mit RGBX-Konfiguration erzeugten „Unsupported buffer format“ | `RGBX_8888` und `RGB_888` werden als `EGL_TEXTURE_RGB` gemeldet |

Die Patches sind mit den gepinnten Commits in `pkgbuilds/build-libhybris.sh` verbunden:
Änderungen am Commit erfordern neue Patches.

### 7.2.8 wlroots: das Hwcomposer-Backend (`wlroots/0002`)

Dieser Patch ist der größte (rund 1.500 Zeilen). Er fügt zu wlroots 0.20 ein **Backend** hinzu,
das statt DRM den Android-Composer nutzt, und einen **Speicher-Zuteiler**, der Puffer über
gralloc anfordert. Das Backend wird mit `-Dhwcomposer=enabled` gebaut. Es ist nur aktiv,
wenn `WLR_BACKENDS=hwcomposer` gesetzt ist, sonst bleibt der normale Pfad unverändert.

Zusätzlich enthält der Patch die Drehung des Bildschirms im Backend
(`WLR_OUTPUT_STATE_TRANSFORM`), wie in der Haupt-README erwähnt.

### 7.2.9 ModemManager-Plugin (`patches/modemmanager/tetris/`)

| Datei | Zweck |
|---|---|
| `mm-plugin-tetris.c` | Einstiegspunkt: Erkennt das Gerät (MediaTek, `tetris`) und registriert das Plugin |
| `mm-broadband-modem-tetris.c` | Das Modem: AT-Befehle, Warten auf die SMS-Speicher (`+CME ERROR: 100` wird wiederholt, bis der Speicher bereit ist) |
| `mm-broadband-modem-tetris.h` | Schnittstelle des Modems |
| `mm-broadband-bearer-tetris.c` | Die Datenverbindung: Aktivierung über `AT+EAPNACT`, IP-Adressen über `AT+EPDN`, DNS über `AT+CGCONTRDP` |
| `mm-broadband-bearer-tetris.h` | Schnittstelle der Verbindung |

Ein Hinweis aus dem Kopfkommentar der Datei: `AT+CGDATA="M-CCMNI"` darf **nicht** gesendet
werden. Es blockiert den AT-Kanal bis zum nächsten Neustart.

Das Plugin wird **nicht** mit dem Rootfs gebaut, sondern auf dem Telefon mit
`pkgbuilds/build-mm-plugin-tetris.sh`. Es braucht die Quellen der installierten ModemManager-
Version. Nach einem Update von ModemManager muss es neu gebaut werden.

---

## 7.3 Die Kernel-Konfiguration (`kernel/linux.config`)

Die Datei ist eine **Konfigurations-Fragment**: Sie wird über die Standardkonfiguration
(`gki_defconfig` und `mgk_64_k61_defconfig`) gelegt, und ihre Werte gewinnen. Die Datei enthält
rund 70 Einstellungen, gegliedert in Abschnitte:

| Abschnitt | Inhalt |
|---|---|
| `systemd / udev` | `devtmpfs` für `/dev`, `autofs`, POSIX-ACLs und `xattr` für den tmpfs, `cgroup` BPF |
| `console / VT` | Textkonsolen, weil GNOME und logind einen VT erwarten |
| `LXC container for the Android vendor side` | Namensräume (IPC, PID, Benutzer, UTS, Netz), Kontrollgruppen für Geräte und Prozesse, `veth`, Bridge, MACVLAN |
| `debugging over USB` | NCM-USB-Gadget und Telnet im Initramfs |
| `we rebuild every module ourselves` | keine Signaturprüfung, kein KMI-Trimmen, weil wir alle Module selbst bauen |
| `host has no pahole` | BTF ist nur Debug-Information und aus |
| `Bluetooth for BlueZ` | `/dev/vhci`, BNEP für das persönliche Netz (PAN) |
| `Server profile` | Docker und Podman (nach `check-config.sh` des Docker-Projekts): `nftables`, `iptables`, `IPVS`, `VXLAN`, `IPVLAN`, CFS-Bandbreitenbegrenzung (`--cpus`) |

Wichtige Einzelwerte, die Sie in der Datei finden:

| Option | Bedeutung |
|---|---|
| `CONFIG_NF_TABLES=y` | Basis der Firewall nftables (Docker braucht sie) |
| `CONFIG_CGROUP_BPF=y`, `CONFIG_VETH=y`, `CONFIG_BRIDGE=y` | Netz für Container |
| `CONFIG_CFS_BANDWIDTH=y` | `docker run --cpus` |
| `CONFIG_IP_VS=y` | Lastverteilung (IPVS) für Docker Swarm |
| `# CONFIG_MODULE_SIG_FORCE is not set` | Module müssen nicht signiert sein |
| `# CONFIG_TRIM_UNUSED_KSYMS is not set` | alle Symbole bleiben erhalten, damit die Module passen |

### Prüfen, ob die Konfiguration übernommen wurde

`build-kernel.sh config` meldet jede Zeile der Datei, die nach `olddefconfig` nicht
übernommen wurde, mit `!! not applied`. Das ist eine **Warnung**, die Sie ernst nehmen sollten,
besonders bei Docker-Optionen. Auf dem laufenden Telefon kann man die tatsächliche
Konfiguration prüfen:

```sh
scripts/phone-ssh.sh 'zcat /proc/config.gz | grep -E "CONFIG_NF_TABLES|CONFIG_CFS_BANDWIDTH"'
```

`setup-server.sh` nutzt dieselbe Prüfung, um einen falschen Kernel abzulehnen.

---

## 7.4 Die Modul-Listen

Kernel-Module werden in drei Stufen geladen (siehe [03-architektur.md](03-architektur.md#schritt-3-das-initramfs-initramfsinit)):

| Liste | Quelle | Inhalt |
|---|---|---|
| Stufe 1 | Original-System `vendor_boot`, `modules.load` | UFS-Speicher und alle Treiber, die Android früh lädt |
| Stufe 2 | Original-System `vendor_dlkm`, `modules.load` | weitere Module der Hardware |
| Stufe 3 | `initramfs/modules.load.3` (unsere Liste) | Module, die Android aus `.rc`-Dateien lädt, z. B. Touch (`tui-common.ko`, `focaltech_tp.ko`, `ft3683g.ko`, `eph861.ko`) |
| Sperrliste | `initramfs/modules.blocklist` | `apu_top.ko`, `apusys.ko`, `sapu.ko`: die KI-Einheit hängt den Start |

Die Abhängigkeiten erzeugt `depmod` für das Initramfs. Im Rootfs gilt dasselbe, aber mit
dem Hinweis aus [01-grundlagen.md](01-grundlagen.md): **nie** `depmod` über den gesamten
Modul-Satz, wenn doppelte Exporte vorhanden sind. Der Kernel wählt dann die falschen Module.
Außerhalb des Initramfs werden Module mit `insmod` geladen (zum Beispiel `tetris-torch`).

---

## 7.5 Patches erneuern

Wenn ein Patch nach einem Update der fremden Quellen nicht mehr passt, gehen Sie so vor:

1. **Den Fehler lesen.** `fetch-sources.sh` meldet, welcher Patch fehlschlägt (`git apply`).
2. **Den Patch im Quellbaum neu anwenden**, aber mit Drei-Wege-Zusammenführung:
   ```sh
   git -C src/kernel-6.1 apply --3way patches/kernel/0001-net-backport-SO_PEERPIDFD.patch
   ```
   Bei einem flachen Klon (`--depth 1`) scheitert `--3way` manchmal, weil die alten Objekte
   fehlen. Dann wenden Sie den Patch von Hand an.
   Ist ein Konflikt aufgetreten, markiert git die Stellen im Quelltext. Lösen Sie sie, dann
   `git add` und `git diff --cached > patches/…/neu.patch`.
3. **Die Änderung prüfen**, bevor Sie den Patch im Repository ersetzen. Die Änderungen im
   Patch müssen dieselbe Wirkung haben wie vorher.
4. **Den Kernel neu bauen** und die Funktion testen.
5. **Den Patch-Dateinamen beibehalten**, damit Verweise in Skripten und Dokumentation stimmen.

Ein Patch-Verzeichnis enthält **nur** eigene Änderungen. Wir kopieren keine ganzen
fremden Dateien ins Repository.

### Neuen eigenen Patch anlegen

```sh
cd src/kernel-6.1
# … Änderungen im Quelltext vornehmen …
git diff > ../../patches/kernel/0002-kurze-beschreibung.patch
```

Die Patch-Datei sollte oben eine Beschreibung haben (`Subject:` und Text), damit andere
verstehen, warum die Änderung nötig ist. Die vorhandenen Dateien zeigen das Muster.

Die Dateinamen beginnen mit einer vierstelligen Nummer (`0001`, `0002` …) und einem kurzen
Beschreibungswort. Die Reihenfolge ist wichtig, weil `git apply` sie in dieser Reihenfolge
anwendet.

---

## 7.6 Fehler mit Kernel und Modulen

| Symptom | Ursache | Lösung |
|---|---|---|
| `disagrees about version of symbol` beim Laden eines Moduls | Modul und Kernel stammen aus verschiedenen Builds | `scripts/push-modules.sh` oder `build-kernel.sh all` |
| `Invalid module format` | Modul für eine andere Architektur oder einen anderen Kernel | Modul neu bauen |
| `Unknown symbol in module` | Ein Modul fehlt, von dem es abhängt | Reihenfolge der Module prüfen (`modules.dep`) |
| Start hängt nach `apusys` | die KI-Einheit (APU) hängt den Start, sobald sie eingeschaltet wird | `apusys` steht in `modules.blocklist` und in `rootfs/overlay/etc/modprobe.d/tetris-blocklist.conf` |
| Touch reagiert nach dem Schlaf nicht | Fehler, den Patch `0004` behebt | Patch prüfen (`git -C src/kernel_device_modules-6.1 apply --check -R …`) |
| `!! not applied` beim Konfigurieren | eine Option aus `linux.config` wurde nicht übernommen | Abhängigkeit der Option prüfen (`make menuconfig`), dann `build-kernel.sh config` |

Weitere Fehler und Protokolle stehen in [09-fehlersuche.md](09-fehlersuche.md).

## 7.7 Mainline-Port: RT6010-Haptiktreiber

Der Vibrationsmotor des Telefons wird vom Chip RT6010 angesteuert. Der Treiber läuft auf dem
Vendor-Kernel nativ, hängt aber an eigenen Nothing-Hooks des Kernels. Das Verzeichnis `mainline/` enthält
einen Port, der gegen Mainline-Linux 7.x baut. Die Patches liegen in `patches/mainline/`: zuerst die
Device-Tree-Bindung, dann der Treiber. Der Treiber stellt den Motor als Force-Feedback-Gerät bereit, damit
`feedbackd` ihn direkt nutzen kann und `tetris-vibra` nicht gebraucht wird. Der Port ist **noch nicht auf
echter Hardware getestet**. Schritte und Stand stehen in [mainline/README.md](../../mainline/README.md).

## 7.8 Ein Mainline-7.3-Kernel für das Telefon

`mainline/apply-to-tree.sh <linux-7.3>` fügt alle Ports in einen Mainline-Baum ein: die Treiber
(RT6010, FT3519, LM3644, MT6375-Kern, Type-C, Lader, ADC und Gauge) mit Kconfig- und
Makefile-Einträgen, ihre Bindings, die MT6878-SoC-dtsi (`mainline/dts/mt6878.dtsi`), den
Device-Tree des Telefons `mt6878-nothing-tetris.dts` und das Config-Fragment `tetris.config`.
Mainline 7.3 hat den Pin-Controller und I2C des MT6878 schon, aber keinen Clock-Treiber: unserer
liegt in `mainline/drivers/clk/mediatek/` (aus dem Vendor-Treiber erzeugt), und I2C, UART und USB
beziehen ihre Takte daraus. Die Kommandozeile enthält weiter `clk_ignore_unused`. Speichergröße und reservierte Bereiche trägt der Bootloader ein.
Bauanleitung: [mainline/README.md](../../mainline/README.md). Der Kernel bootet auf dem Telefon bis in
ein Test-Initramfs (über einen Boot-Shim, siehe mainline/README.md); die MT6375-Treiber, die
Vibration und die Blitz-LED laufen darauf, simpledrm zeigt die Konsole auf dem Framebuffer des
Bootloaders (ein no-map-Knoten unter reserved-memory), und der USB-Device-Controller (mtu3 mit
dem XS-PHY) bindet, und der Type-C-Port des MT6375 meldet den Anschluss; seit dem 11. Dez. erkennt der PC das Telefon als USB-Gerät (NCM-Netzwerk
und ACM-Seriell, High Speed). Dafür waren zwei Änderungen an Mainline-Code nötig
(`mainline/apply-to-tree.sh`): phy-mtk-xsphy holt den USB2-Port aus dem Zustand, in dem der
Bootloader ihn parkt (erzwungene Pulldowns, Suspend und Transceiver), und mtu3 kennt jetzt das
`mediatek,force-vbus` des Herstellers, weil VBUS nur am Lader MT6375 ankommt, nie am Controller. Der Controller ist Dual-Role und wird
vom Type-C-Port umgeschaltet; im Host-Modus meldet sich der xHCI-Root-Hub (ein Gerät am
OTG-Adapter ist noch nicht getestet). Die PMICs MT6363 und MT6369 hängen am SPMI-Bus:
`mainline/drivers/mfd/mtk-spmi-pmic.c` liest ihre Chip-ID, stellt ihren Interrupt-Controller
bereit und legt die Regler-Geräte an (Mainlines `mt6363-regulator`, unser
`mt6369-regulator`). Dafür war eine Korrektur am SPMI-Controller-Treiber von Mainline nötig
(`mainline/drivers/spmi/spmi-mtk-pmif.c`): Er richtete seinen Software-Kanal erst ein, nachdem
er den Bus angelegt hatte, sodass ein fest eingebauter PMIC-Treiber, der sofort probte, seine
Befehle ins falsche Register schrieb. Mit dem VTP-Regler des MT6369 antwortet der
Touch-Controller. UFS läuft mit Mainlines `ufs-mediatek`; M-PHY und Power-Domain steuert die
Firmware. An der Versorgung VEMC zeigten sich zwei Fehler in Mainlines `mt6363-regulator`
(`mainline/drivers/regulator/mt6363-regulator.c`): Er las 1,2 V statt 3,0 V. Mit dem Speicher
startet Arch Linux unter 7.3 (`ROOTFS=1 mainline/test/build-boot73.sh`): Der Speicher wird nur
gelesen, alle Änderungen bleiben im RAM. Auch die Nothing-Oberfläche startet, per Software
gerendert auf dem Framebuffer des Bootloaders. CPU-Takt (`mediatek-cpufreq-hw`), 23
Temperatursensoren (`mt6878-lvts.c`, liest nur: Die Firmware betreibt sie) sowie Ein/Aus- und
Lautstärketasten funktionieren ebenfalls. Schreiben auf UFS ist nicht getestet; Display-Pfad und
Modem fehlen noch.

WLAN funktioniert als Client und als Hotspot (beides getestet auf 2,4 GHz mit WPA2) mit Mainlines `mt7921`, das in
`mt7921/soc*.c` einen Plattformteil bekommt. Der Kern ist der des MT7921, hängt aber am Bus des
SoC, und drei Dinge sind anders. Die Firmware hat schon der Bootloader geladen, der Treiber startet
sie nur. Diese Firmware kennt nur MediaTeks älteren Befehlssatz, deshalb übersetzt `soc_mcu.c` die
Befehle von mt76. Und die Kalibrierdaten des Funkteils kommen von der Partition `nvdata` des
Handys: Der Treiber lädt die Datei `APCFG/APRDEB/WIFI` von dort als Firmware
`mediatek/mt6878_wifi_nvram.bin` (`soc_nvram.c`; darin steht auch die MAC-Adresse). Ohne sie läuft
WLAN unkalibriert und findet keine 5-GHz-Netze. Die Datei gehört zu genau einem Handy und liegt
deshalb nicht in diesem Repository; der Dienst `tetris-wlan-nvram` holt sie beim ersten Start mit
einem Mainline-Kernel (das Test-Initramfs kopiert sie in das RAM-Overlay).

Der Funkteil um den Kern herum hat einen eigenen Treiber, `drivers/soc/mediatek/mt6878-consys.c`. Er
schaltet Strombereich, Spannungen und Takte ein, solange eine der Funkarten benutzt wird, und gibt
jedem Kern eine Reset-Leitung, die dessen Boot-ROM startet. Damit startet der WLAN-Treiber die
Firmware nach einem Absturz neu und schaltet den Kern im Standby ab (getestet mit `pm_test`, nicht
mit echtem Schlaf). Das Stromsparen der Firmware bleibt aus, weil es in Tests Pakete verloren hat.

Als Hotspot sendet die Firmware die Beacons selbst, der Treiber gibt ihr den Inhalt. Frames an ein
Gerät, das sie gerade erst einrichtet, verwirft sie; deshalb wartet der Treiber auf ihre Antwort,
bevor die Anmeldung bestätigt wird. Getestet mit einem Gerät. Er kann neben der Verbindung zu einem
WLAN laufen, auf demselben Kanal; `tetris-hotspot` richtet das über NetworkManager ein (getestet mit
einem simulierten Gerät).

Bluetooth hat einen kleinen eigenen Treiber, `mainline/drivers/bluetooth/btmt6878.c`, denn Mainlines
MediaTek-Treiber kennen nur Chips an USB, SDIO oder einer seriellen Leitung. Hier teilt sich der
Kern Speicher mit dem Kernel: HCI-Pakete laufen durch zwei Ringe hinter der Firmware, und je ein
Register pro Seite dient als Klingel. Eingeschaltet wird der Kern vom Treiber des Funkteils. Der
Controller hat keine eigene Adresse: Der Dienst `tetris-bt-addr@hci0`, den eine udev-Regel startet,
liest die Adresse des Handys aus `nvdata` (`APCFG/APRDEB/BT_Addr`) und gibt sie dem Kernel. Die
Brücke `tetris-bt-bridge` braucht es dort nicht. Sprache läuft nicht durch die Ringe, sondern durch
einen kleinen Speicher mit eigenem Interrupt; der Treiber macht daraus gewöhnliche HCI-Pakete. Das
geht mit mSBC, das PipeWire selbst kodiert, nicht aber mit dem älteren CVSD. Getestet sind Suche,
Kopplung, Daten, Musik und Sprache mit einem PC als Gegenstelle, Betrieb neben WLAN, ein
Firmware-Absturz und Standby (`pm_test`), nicht aber echte Kopfhörer und Eingabegeräte.

Ton braucht drei Teile. Das Audio-Frontend des SoC (`mainline/sound/soc/mediatek/mt6878/`, auf
MediaTeks gemeinsamem Code) bewegt die Samples zwischen Speicher und seinen Anschlüssen: I2S-Port 4
mit dem Lautsprecherverstärker (Mainlines `aw88261`) und die serielle Verbindung zum PMIC MT6369.
Dessen Codec (`mainline/sound/soc/codecs/mt6369.c`) hat die Treiberstufen für Kopfhörer und
Hörmuschel und einen Mikrofonkanal, der entweder für das Mikrofon des Handys oder das des Headsets
da ist. Der 26-MHz-Takt des Codecs ist ein Ausgang des Taktchips MT6685 (`clk-mt6685.c`). Der PMIC
schickt seine Daten mit einem eigenen Takt; beim Start der Karte wird mit Testimpulsen ermittelt,
bei welcher Phase sie abzutasten sind. Alles läuft mit 48 kHz, den Rest rechnet PipeWire um. Das
UCM-Profil `conf.d/mt6878` bietet Lautsprecher, Kopfhörer, Hörmuschel und beide Mikrofone. Eine
Buchsenerkennung fehlt noch, Kopfhörer wählt man also von Hand; sie sind nicht getestet,
Lautsprecher, Hörmuschel und Mikrofon schon.

Im selben MT6685 sitzt die Echtzeituhr (`mainline/drivers/rtc/rtc-mt6685.c`). Der Kernel stellt beim
Start seine Zeit nach ihr, und ihr Wecker löst über den SPMI-Bus einen Interrupt aus,
der das Handy auch weckt.

Standby geht mit Mainline als „Suspend to Idle“ (`echo freeze > /sys/power/state`). Alle Geräte und
die CPUs sind aus, noch nicht aber die gemeinsam genutzten Teile des SoC und der Speicher; das spart
also bisher wenig. CPUs, Cluster und der Block darum herum (MCUSYS) schalten sich auch im Leerlauf
über die Firmware (PSCI) ab; der Systemtimer weckt sie, weil ihre eigenen Timer dann stehen. Zwei Fehler mussten vorher weg: Der USB-Controller
schläft nicht ein, solange der Treiber VBUS erzwingt, deshalb nimmt mtu3 das für diese Zeit zurück.
Und der Kernel schaltet die Power-Domain der GPU beim Aufwachen sehr früh ein, wenn die
Geräte-Interrupts noch gesperrt sind; die Antwort der GPU-Firmware kam nie an, deshalb bleibt der
Mailbox-Interrupt jetzt an. WLAN, Ton und GPU laufen nach dem Standby weiter, Bluetooth startet neu
und verliert seine Verbindungen. Das installierte System verbietet Standby weiterhin, weil der
Vendor-Kernel darin hängen bleibt.

Die GPU läuft mit Mainlines `panthor`: Ihre Firmware (GPUEB) schaltet Strom und
Takt, unser Baum ergänzt den MT6878 in den zwei Treibern, die mit ihr reden. Mesa unterstützt die
Mali-G615 ab 26.3. simpledrm kopiert die Bilder der GPU mit der CPU, deshalb ergänzt
`apply-to-tree.sh` dort einen Cache-Abgleich; ohne ihn können Reste alter Bilder erscheinen.

Das Display läuft mit Mainlines `mediatek-drm`. `mainline/tree-patches/display.patch` ergänzt den
MT6878: zwei Overlay-Blöcke, den Encoder für komprimiertes Video (DSC), das DSI und sein PHY. Das
Panel hat einen eigenen Treiber (S6E8FC3X02, 60 und 120 Hz, Helligkeit). Der Treiber löst simpledrm
beim Start ab; „Bildschirm aus“ hält Takte und PLL an und spart etwa 0,6 W. Die Power-Domain des
Displays muss vorerst an bleiben: Ihr Reset sperrt die Verbindungen zwischen den Blöcken, und nur die
sichere Welt kann sie wieder öffnen, über die Befehls-Engine, die unter Mainline noch nicht
eingerichtet ist.
