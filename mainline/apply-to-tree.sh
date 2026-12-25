#!/usr/bin/env bash
# Adds all CMF Phone 1 ports to a mainline kernel tree, so it builds a kernel for the phone:
# the drivers with their Kconfig/Makefile entries, the device-tree bindings and headers, the
# MT6878 SoC dtsi with the phone's board dts (arch/arm64/boot/dts/mediatek), and
# MAINTAINERS entries. Run it on a clean tree; it refuses to run twice.
#   mainline/apply-to-tree.sh <linux-tree>
# Then: make ARCH=arm64 LLVM=1 defconfig tetris.config && make ARCH=arm64 LLVM=1 W=1
# (tetris.config is mainline/configs/tetris.config, copied to arch/arm64/configs/).
set -euo pipefail
M=$(realpath "$(dirname "$0")")
T=${1:?usage: apply-to-tree.sh <linux-tree>}
[[ -f $T/drivers/input/misc/Kconfig ]] || { echo "not a kernel tree: $T" >&2; exit 1; }
grep -q INPUT_RT6010_HAPTIC "$T/drivers/input/misc/Kconfig" && { echo "already applied" >&2; exit 1; }

# drivers, headers, bindings, device trees: same paths in the tree as in mainline/
for f in drivers/input/misc/rt6010-haptic.c \
         drivers/input/touchscreen/focaltech-ft3519.c \
         drivers/leds/flash/leds-lm3644.c \
         drivers/mfd/mt6375.c \
         drivers/usb/typec/tcpm/tcpci_mt6375.c \
         drivers/power/supply/mt6375-charger.c \
         drivers/power/supply/mt6375-gauge.c \
         drivers/power/supply/sc8541-charger.c \
         drivers/iio/adc/mt6375-adc.c \
         drivers/iio/adc/mt6375-auxadc.c \
         drivers/clk/mediatek/clk-mt6878-apmixedsys.c \
         drivers/clk/mediatek/clk-mt6878-topckgen.c \
         drivers/clk/mediatek/clk-mt6878-vlpckgen.c \
         drivers/clk/mediatek/clk-mt6878-peri.c \
         drivers/clk/mediatek/clk-mt6878-mm.c \
         drivers/clk/mediatek/clk-mt6685.c \
         drivers/pinctrl/mediatek/pinctrl-mtk-mt6878.h \
         drivers/spmi/spmi-mtk-pmif.c \
         drivers/mfd/mtk-spmi-pmic.c \
         drivers/mfd/mt6685.c \
         drivers/rtc/rtc-mt6685.c \
         drivers/regulator/mt6363-regulator.c \
         drivers/regulator/mt6369-regulator.c \
         drivers/thermal/mediatek/mt6878-lvts.c \
         drivers/mailbox/mtk-gpueb-mailbox.c \
         drivers/pmdomain/mediatek/mtk-mfg-pmdomain.c \
         drivers/pmdomain/mediatek/mt6878-pm-domains.h \
         drivers/input/keyboard/mtk-pmic-keys.c \
         drivers/soc/mediatek/mt6878-consys.c \
         drivers/soc/mediatek/mt6878-mmsys.h \
         drivers/gpu/drm/panel/panel-samsung-s6e8fc3x02.c \
         drivers/bluetooth/btmt6878.c \
         drivers/net/wireless/mediatek/mt76/mt7921/soc.c \
         drivers/net/wireless/mediatek/mt76/mt7921/soc.h \
         drivers/net/wireless/mediatek/mt76/mt7921/soc_mcu.c \
         drivers/net/wireless/mediatek/mt76/mt7921/soc_nvram.c \
         sound/soc/mediatek/mt6878/Makefile \
         sound/soc/mediatek/mt6878/mt6878-reg.h \
         sound/soc/mediatek/mt6878/mt6878-afe-pcm.c \
         sound/soc/mediatek/mt6878/mt6878-card.c \
         sound/soc/codecs/mt6369.c \
         sound/soc/codecs/mt6369.h \
         include/linux/regulator/mt6369-regulator.h \
         include/dt-bindings/clock/mediatek,mt6685-clk.h \
         include/dt-bindings/clock/mediatek,mt6878-clk.h \
         include/dt-bindings/power/mediatek,mt6878-power.h \
         include/dt-bindings/reset/mediatek,mt6878-consys.h \
         include/dt-bindings/iio/adc/mediatek,mt6375-adc.h \
         include/dt-bindings/iio/adc/mediatek,mt6375-auxadc.h \
         Documentation/devicetree/bindings/input/richtek,rt6010-haptic.yaml \
         Documentation/devicetree/bindings/leds/ti,lm3644.yaml \
         Documentation/devicetree/bindings/mfd/mediatek,mt6685.yaml \
         Documentation/devicetree/bindings/mfd/mediatek,mt6363.yaml \
         Documentation/devicetree/bindings/regulator/mediatek,mt6369-regulator.yaml \
         Documentation/devicetree/bindings/thermal/mediatek,mt6878-lvts.yaml \
         Documentation/devicetree/bindings/power/mediatek,mt6878-gpufreq.yaml \
         Documentation/devicetree/bindings/soc/mediatek/mediatek,mt6878-consys.yaml \
         Documentation/devicetree/bindings/net/bluetooth/mediatek,mt6878-bluetooth.yaml \
         Documentation/devicetree/bindings/sound/mediatek,mt6878-afe.yaml \
         Documentation/devicetree/bindings/sound/mediatek,mt6878-sound.yaml \
         Documentation/devicetree/bindings/display/panel/samsung,s6e8fc3x02.yaml \
         Documentation/devicetree/bindings/mfd/mediatek,mt6375.yaml \
         Documentation/devicetree/bindings/power/supply/southchip,sc8541.yaml; do
    install -Dm644 "$M/$f" "$T/$f"
done
for f in "$M"/dts/*.dts "$M"/dts/*.dtsi; do
    install -m644 "$f" "$T/arch/arm64/boot/dts/mediatek/"
done
install -Dm644 "$M/configs/tetris.config" "$T/arch/arm64/configs/tetris.config"

python3 - "$T" <<'PY'
import sys, pathlib
T = pathlib.Path(sys.argv[1])

def insert(path, anchor, text, after=False):
    p = T / path
    s = p.read_text()
    assert s.count(anchor) == 1, (path, anchor)
    p.write_text(s.replace(anchor, anchor + text if after else text + anchor))

def kconfig(d, before, name, body):
    insert(f"{d}/Kconfig", f"config {before}\n", f"config {name}\n{body}\n")

def make(d, anchor_line, line):
    insert(f"{d}/Makefile", anchor_line + "\n", line + "\n", after=True)

kconfig("drivers/input/misc", "INPUT_HISI_POWERKEY", "INPUT_RT6010_HAPTIC", '''\
\ttristate "RT6010 haptic driver (LRA actuator)"
\tdepends on I2C
\tselect INPUT_FF_MEMLESS
\thelp
\t  Say Y or M if your device has an RT6010 haptic driver with an
\t  LRA vibration motor, such as the CMF Phone 1. The motor is
\t  exposed as a force-feedback device (FF_RUMBLE). The chip
\t  configuration is read from the firmware file haptic_config.bin.

\t  To compile this driver as a module, choose M here: the module
\t  will be called rt6010-haptic.
''')
make("drivers/input/misc", "obj-$(CONFIG_INPUT_REGULATOR_HAPTIC)\t+= regulator-haptic.o",
     "obj-$(CONFIG_INPUT_RT6010_HAPTIC)\t+= rt6010-haptic.o")

kconfig("drivers/input/touchscreen", "TOUCHSCREEN_EDT_FT5X06", "TOUCHSCREEN_FT3519", '''\
\ttristate "FocalTech FT3519 touchscreen"
\tdepends on I2C
\thelp
\t  Say Y or M if your device has a FocalTech FT3519 touch
\t  controller, such as the CMF Phone 1 (multitouch, the spot of
\t  the fingerprint sensor, double-tap to wake).

\t  To compile this driver as a module, choose M here: the module
\t  will be called focaltech-ft3519.
''')
make("drivers/input/touchscreen", "obj-$(CONFIG_TOUCHSCREEN_EDT_FT5X06)\t+= edt-ft5x06.o",
     "obj-$(CONFIG_TOUCHSCREEN_FT3519)\t+= focaltech-ft3519.o")

kconfig("drivers/leds/flash", "LEDS_MT6370_FLASH", "LEDS_LM3644", '''\
\ttristate "LED flash support for TI LM3644"
\tdepends on I2C && LEDS_CLASS_FLASH
\tselect REGMAP_I2C
\thelp
\t  Say Y or M for the TI LM3644 dual flash LED driver, such as the
\t  flash and torch of the CMF Phone 1.

\t  To compile this driver as a module, choose M here: the module
\t  will be called leds-lm3644.
''')
make("drivers/leds/flash", "obj-$(CONFIG_LEDS_MT6370_FLASH)\t+= leds-mt6370-flash.o",
     "obj-$(CONFIG_LEDS_LM3644)\t+= leds-lm3644.o")

kconfig("drivers/mfd", "MFD_MT6370", "MFD_MT6375", '''\
\ttristate "MediaTek MT6375 SubPMIC"
\tdepends on I2C && OF
\tselect MFD_CORE
\tselect REGMAP
\tselect REGMAP_IRQ
\thelp
\t  Say Y or M for the MediaTek MT6375 SubPMIC core: charger,
\t  USB Type-C port controller, ADC and fuel gauge behind several
\t  I2C addresses. The functions have their own drivers.

\t  To compile this driver as a module, choose M here: the module
\t  will be called mt6375.
''')
make("drivers/mfd", "obj-$(CONFIG_MFD_MT6370)\t+= mt6370.o",
     "obj-$(CONFIG_MFD_MT6375)\t+= mt6375.o")

kconfig("drivers/usb/typec/tcpm", "TYPEC_TCPCI_MT6370", "TYPEC_TCPCI_MT6375", '''\
\ttristate "MediaTek MT6375 Type-C driver"
\tdepends on MFD_MT6375
\thelp
\t  Say Y or M for the USB Type-C port controller of the MediaTek
\t  MT6375 SubPMIC, on the TCPCI core.

\t  To compile this driver as a module, choose M here: the module
\t  will be called tcpci_mt6375.
''')
make("drivers/usb/typec/tcpm", "obj-$(CONFIG_TYPEC_TCPCI_MT6370)\t+= tcpci_mt6370.o",
     "obj-$(CONFIG_TYPEC_TCPCI_MT6375)\t+= tcpci_mt6375.o")

kconfig("drivers/power/supply", "CHARGER_MT6370", "CHARGER_MT6375", '''\
\ttristate "MediaTek MT6375 charger"
\tdepends on MFD_MT6375 && REGULATOR
\tselect LINEAR_RANGES
\thelp
\t  Say Y or M for the switching charger of the MediaTek MT6375
\t  SubPMIC: charge limits, BC1.2 detection and the OTG boost.

\t  To compile this driver as a module, choose M here: the module
\t  will be called mt6375-charger.

config BATTERY_MT6375
\ttristate "MediaTek MT6375 fuel gauge"
\tdepends on MFD_MT6375 && IIO
\thelp
\t  Say Y or M for the fuel gauge of the MediaTek MT6375 SubPMIC.
\t  The battery level is counted from the gauge's coulomb counter
\t  with OCV, rest and end-of-charge corrections.

\t  To compile this driver as a module, choose M here: the module
\t  will be called mt6375-gauge.

config CHARGER_SC8541
\ttristate "Southchip SC8541 charge pump"
\tdepends on I2C
\tselect REGMAP_I2C
\thelp
\t  Say Y or M for the Southchip SC8541 2:1 / 4:1 switched-capacitor
\t  charge pump (telemetry and hardware-protected fast charging).

\t  To compile this driver as a module, choose M here: the module
\t  will be called sc8541-charger.
''')
make("drivers/power/supply", "obj-$(CONFIG_CHARGER_MT6370)\t+= mt6370-charger.o",
     "obj-$(CONFIG_CHARGER_MT6375)\t+= mt6375-charger.o\n"
     "obj-$(CONFIG_BATTERY_MT6375)\t+= mt6375-gauge.o\n"
     "obj-$(CONFIG_CHARGER_SC8541)\t+= sc8541-charger.o")

kconfig("drivers/iio/adc", "MEDIATEK_MT6370_ADC", "MEDIATEK_MT6375_ADC", '''\
\ttristate "MediaTek MT6375 ADC"
\tdepends on MFD_MT6375
\thelp
\t  Say Y or M for the charger ADC of the MediaTek MT6375 SubPMIC
\t  (VBUS, VSYS, VBAT, IBUS, IBAT, temperatures).

\t  To compile this driver as a module, choose M here: the module
\t  will be called mt6375-adc.

config MEDIATEK_MT6375_AUXADC
\ttristate "MediaTek MT6375 housekeeping AUXADC"
\tdepends on MFD_MT6375
\thelp
\t  Say Y or M for the housekeeping AUXADC of the MediaTek MT6375
\t  SubPMIC (BATSNS, BATON battery NTC thermistor, VREF).

\t  To compile this driver as a module, choose M here: the module
\t  will be called mt6375-auxadc.
''')
make("drivers/iio/adc", "obj-$(CONFIG_MEDIATEK_MT6370_ADC) += mt6370-adc.o",
     "obj-$(CONFIG_MEDIATEK_MT6375_ADC) += mt6375-adc.o\n"
     "obj-$(CONFIG_MEDIATEK_MT6375_AUXADC) += mt6375-auxadc.o")

# MT6878 clock drivers (generated from the vendor driver by mainline/tools/gen-mt6878-clk.py)
kconfig("drivers/clk/mediatek", "COMMON_CLK_MT7622", "COMMON_CLK_MT6878",
        '\ttristate "Clock driver for MediaTek MT6878"\n'
        "\tdepends on ARM64 || COMPILE_TEST\n"
        "\tselect COMMON_CLK_MEDIATEK\n"
        "\tdefault ARCH_MEDIATEK\n"
        "\thelp\n"
        "\t  This driver supports MediaTek MT6878 basic clocks: PLLs, the top and\n"
        "\t  VLP clock generators, and the infra, peri, I2C and UFS clock gates.\n")
make("drivers/clk/mediatek", "obj-$(CONFIG_COMMON_CLK_MT6797_VENCSYS) += clk-mt6797-venc.o",
     "obj-$(CONFIG_COMMON_CLK_MT6878) += clk-mt6878-apmixedsys.o clk-mt6878-topckgen.o \\\n"
     "\t\t\t\t   clk-mt6878-vlpckgen.o clk-mt6878-peri.o")

# MT6363/MT6369 SPMI PMICs: the core (interrupts, function devices) and the MT6369 regulators
kconfig("drivers/mfd", "MFD_MT6397", "MFD_MTK_SPMI_PMIC", '''\
	tristate "MediaTek MT6363/MT6369 SPMI PMICs"
	depends on SPMI
	depends on OF
	select REGMAP_SPMI
	select IRQ_DOMAIN
	help
	  Core driver for the MediaTek MT6363 and MT6369 PMICs on the SPMI bus:
	  it provides the PMIC's interrupt controller and creates the function
	  devices such as the regulators from the device tree.
''')
make("drivers/mfd", "obj-$(CONFIG_MFD_MT6370)\t+= mt6370.o",
     "obj-$(CONFIG_MFD_MTK_SPMI_PMIC)\t+= mtk-spmi-pmic.o")
kconfig("drivers/regulator", "REGULATOR_MT6370", "REGULATOR_MT6369", '''\
	tristate "MediaTek MT6369 PMIC regulators"
	depends on MFD_MTK_SPMI_PMIC
	help
	  Say y here to support the 2 buck and 15 LDO regulators of the
	  MediaTek MT6369 SPMI PMIC.
''')
make("drivers/regulator", "obj-$(CONFIG_REGULATOR_MT6363) += mt6363-regulator.o",
     "obj-$(CONFIG_REGULATOR_MT6369) += mt6369-regulator.o")

# simpledrm copies the frame with the CPU, through cached mappings. If a GPU that is not coherent
# drew it (into a buffer simpledrm exported), the caches hold old data: parts of old frames show
insert("drivers/gpu/drm/sysfb/drm_sysfb_modeset.c", "#include <linux/export.h>\n",
       "#include <linux/dma-buf.h>\n#include <linux/dma-mapping.h>\n")
insert("drivers/gpu/drm/sysfb/drm_sysfb_modeset.c", "#include <drm/drm_panic.h>\n",
       "#include <drm/drm_gem_shmem_helper.h>\n")
insert("drivers/gpu/drm/sysfb/drm_sysfb_modeset.c",
       "void drm_sysfb_plane_helper_atomic_update(struct drm_plane *plane, struct drm_atomic_commit *state)\n", '''\
/*
 * drm_gem_fb_begin_cpu_access() only takes care of imported buffers. One of our own that
 * another device has imported may have been written by that device, behind the CPU's caches.
 */
static void drm_sysfb_sync_exported(struct drm_framebuffer *fb)
{
	struct drm_gem_object *obj = drm_gem_fb_get_obj(fb, 0);
	struct device *dev = fb->dev->dev;
	struct sg_table *sgt;

	if (!obj || drm_gem_is_imported(obj) || !obj->dma_buf)
		return;

	sgt = drm_gem_shmem_get_pages_sgt(to_drm_gem_shmem_obj(obj));
	if (IS_ERR(sgt)) {
		drm_warn_once(fb->dev, "cannot sync a shared buffer: %pe\\n", sgt);
		return;
	}

	/* write back first: the CPU may have drawn into the buffer as well */
	dma_sync_sgtable_for_device(dev, sgt, DMA_TO_DEVICE);
	dma_sync_sgtable_for_cpu(dev, sgt, DMA_FROM_DEVICE);
}

''')
insert("drivers/gpu/drm/sysfb/drm_sysfb_modeset.c",
       "\tret = drm_gem_fb_begin_cpu_access(fb, DMA_FROM_DEVICE);\n\tif (ret)\n\t\treturn;\n",
       "\tdrm_sysfb_sync_exported(fb);\n", after=True)
insert("drivers/gpu/drm/sysfb/simpledrm.c",
       "\tsdev = devm_drm_dev_alloc(&pdev->dev, drv, struct simpledrm_device, sysfb.dev);\n",
       "\t/* the pages of shared buffers can lie anywhere in memory */\n"
       "\tret = dma_set_mask_and_coherent(&pdev->dev, DMA_BIT_MASK(64));\n"
       "\tif (ret)\n\t\treturn ERR_PTR(ret);\n\n")

# MT6878 power domains of the radios and the audio front end
insert("drivers/pmdomain/mediatek/mtk-pm-domains.c", '#include "mt6893-pm-domains.h"\n',
       '#include "mt6878-pm-domains.h"\n')
insert("drivers/pmdomain/mediatek/mtk-pm-domains.c",
       '\t{\n\t\t.compatible = "mediatek,mt6893-power-controller",\n',
       '\t{\n\t\t.compatible = "mediatek,mt6878-power-controller",\n\t\t.data = &mt6878_scpsys_data,\n\t},\n')
insert("Documentation/devicetree/bindings/power/mediatek,power-controller.yaml",
       "      - mediatek,mt6893-power-controller\n", "      - mediatek,mt6878-power-controller\n")

# MT6878 thermal sensors, MT6363 keys
kconfig("drivers/thermal/mediatek", "MTK_LVTS_THERMAL_DEBUGFS", "MTK_MT6878_THERMAL", '''\
	tristate "MediaTek MT6878 thermal sensors"
	depends on HAS_IOMEM && NVMEM
	help
	  Say Y or M for the temperature sensors of the MediaTek MT6878
	  (Dimensity 7300). The firmware runs the sensors, the driver only
	  reads them.

	  To compile this driver as a module, choose M here: the module
	  will be called mt6878-lvts.
''')
make("drivers/thermal/mediatek", "obj-$(CONFIG_MTK_LVTS_THERMAL)\t+= lvts_thermal.o",
     "obj-$(CONFIG_MTK_MT6878_THERMAL)\t+= mt6878-lvts.o")
p = T / "drivers/input/keyboard/Kconfig"
s = p.read_text()
a = "\tdepends on MFD_MT6397 || COMPILE_TEST\n\thelp\n\t  Say Y here if you want to use the pmic keys"
assert s.count(a) == 1
p.write_text(s.replace(a, a.replace("MFD_MT6397 ||", "MFD_MT6397 || MFD_MTK_SPMI_PMIC ||")))

insert("arch/arm64/boot/dts/mediatek/Makefile",
       "dtb-$(CONFIG_ARCH_MEDIATEK) += mt6795-sony-xperia-m5.dtb\n",
       "dtb-$(CONFIG_ARCH_MEDIATEK) += mt6878-nothing-tetris.dtb\n", after=True)

# MT6878 compatibles in bindings that already cover the IP block
insert("Documentation/devicetree/bindings/usb/mediatek,mtu3.yaml",
       "          - mediatek,mt8173-mtu3\n", "          - mediatek,mt6878-mtu3\n")
insert("Documentation/devicetree/bindings/usb/mediatek,mtk-xhci.yaml",
       "          - mediatek,mt7622-xhci\n", "          - mediatek,mt6878-xhci\n")
insert("Documentation/devicetree/bindings/spmi/mtk,spmi-mtk-pmif.yaml",
       "              - mediatek,mt8186-spmi\n", "              - mediatek,mt6878-spmi\n")
insert("Documentation/devicetree/bindings/spmi/mtk,spmi-mtk-pmif.yaml",
       "  assigned-clocks:\n    maxItems: 1\n", '''\
  interrupts:
    maxItems: 1
    description: The PMICs' interrupt request (RCS).

  interrupt-names:
    const: rcs

  interrupt-controller: true

  "#interrupt-cells":
    const: 3
    description: The PMIC's SPMI slave ID, an unused number and the trigger type.

''')
insert("Documentation/devicetree/bindings/input/mediatek,pmic-keys.yaml",
       "          - mediatek,mt6397-keys\n", "          - mediatek,mt6363-keys\n")
insert("Documentation/devicetree/bindings/mailbox/mediatek,mt8196-gpueb-mbox.yaml",
       "      - mediatek,mt8196-gpueb-mbox\n", "      - mediatek,mt6878-gpueb-mbox\n")
insert("Documentation/devicetree/bindings/gpu/arm,mali-valhall-csf.yaml",
       "              - mediatek,mt8196-mali\n", "              - mediatek,mt6878-mali\n")
insert("Documentation/devicetree/bindings/timer/mediatek,timer.yaml",
       "              - mediatek,mt7629-timer\n", "              - mediatek,mt6878-timer\n")
insert("Documentation/devicetree/bindings/phy/mediatek,xsphy.yaml",
       "          - mediatek,mt7988-xsphy\n", "          - mediatek,mt6878-xsphy\n")

# mtu3: "mediatek,force-vbus" for SoCs whose controller sees no VBUS (on the phone it only
# goes to the MT6375 charger); without it the device never connects (no session valid)
insert("drivers/usb/mtu3/mtu3.h",
       " * @dbgfs_root: only used when supports manual dual-role switch via debugfs\n",
       " * @force_vbus: no VBUS input, the device controller gets a forced valid VBUS\n")
insert("drivers/usb/mtu3/mtu3.h", "\tint u3p_dis_msk;\n", "\tbool force_vbus;\n", after=True)
insert("drivers/usb/mtu3/mtu3_plat.c",
       "\tof_property_read_u32(node, \"mediatek,u3p-dis-msk\", &ssusb->u3p_dis_msk);\n",
       "\tssusb->force_vbus = of_property_read_bool(node, \"mediatek,force-vbus\");\n",
       after=True)
insert("drivers/usb/mtu3/mtu3_core.c", "void mtu3_start(struct mtu3 *mtu)\n",
       "/*\n"
       " * Without a VBUS input, force it valid, but only while the device side runs: the controller\n"
       " * does not go to sleep with it, and the host side needs the port's own signals.\n"
       " */\n"
       "static void mtu3_force_vbus(struct mtu3 *mtu, bool on)\n"
       "{\n"
       "\tif (!mtu->ssusb->force_vbus)\n"
       "\t\treturn;\n\n"
       "\tif (on) {\n"
       "\t\tmtu3_clrbits(mtu->ippc_base, SSUSB_U2_CTRL(0), SSUSB_U2_PORT_OTG_SEL);\n"
       "\t\tmtu3_setbits(mtu->mac_base, U3D_MISC_CTRL, VBUS_FRC_EN | VBUS_ON);\n"
       "\t} else {\n"
       "\t\tmtu3_clrbits(mtu->mac_base, U3D_MISC_CTRL, VBUS_FRC_EN | VBUS_ON);\n"
       "\t\tmtu3_setbits(mtu->ippc_base, SSUSB_U2_CTRL(0), SSUSB_U2_PORT_OTG_SEL);\n"
       "\t}\n"
       "}\n\n")
insert("drivers/usb/mtu3/mtu3_core.c",
       "\tmtu3_set_speed(mtu, mtu->speed);\n\n\t/* Initialize the default interrupts */\n",
       "\tmtu3_force_vbus(mtu, true);\n")
insert("drivers/usb/mtu3/mtu3_core.c",
       "\tmtu->is_active = 0;\n\tmtu3_dev_power_down(mtu);\n",
       "\tmtu3_force_vbus(mtu, false);\n")
insert("drivers/usb/mtu3/mtu3_core.c",
       "\tmtu3_dev_power_down(mtu);\n}\n\nstatic void mtu3_dev_resume(",
       "\tmtu3_force_vbus(mtu, false);\n")
insert("drivers/usb/mtu3/mtu3_core.c",
       "\tmtu3_intr_enable(mtu);\n}\n\n/* for non-ep0 */\n",
       "\tmtu3_force_vbus(mtu, true);\n")
insert("Documentation/devicetree/bindings/usb/mediatek,mtu3.yaml", "  mediatek,u3p-dis-msk:\n",
       "  mediatek,force-vbus:\n"
       "    $ref: /schemas/types.yaml#/definitions/flag\n"
       "    description:\n"
       "      The controller has no VBUS input (VBUS goes only to a charger), so the\n"
       "      device controller is given a valid VBUS by force.\n\n")

# phy-mtk-xsphy: take the USB2 port out of the state a bootloader may leave it in (UART or
# GPIO mode, forced suspend, pulldowns and transceiver), as phy-mtk-tphy does; on the phone
# LK parks it so (U2PHYDTM0 0x02be00d4) and the host never sees the device's D+ pullup
insert("drivers/phy/mediatek/phy-mtk-xsphy.c",
       "#define XSP_U2PHYDTM1\t\t((SSUSB_SIFSLV_U2PHY_COM) + 0x06C)\n",
       "#define XSP_USBPHYACR4\t\t((SSUSB_SIFSLV_U2PHY_COM) + 0x020)\n"
       "#define P2A4_RG_USB20_GPIO_CTL\tBIT(9)\n"
       "#define P2A4_USB20_GPIO_MODE\tBIT(8)\n\n"
       "#define XSP_U2PHYDTM0\t\t((SSUSB_SIFSLV_U2PHY_COM) + 0x068)\n"
       "#define P2D_FORCE_UART_EN\tBIT(26)\n"
       "#define P2D_FORCE_DATAIN\tBIT(23)\n"
       "#define P2D_FORCE_DM_PULLDOWN\tBIT(21)\n"
       "#define P2D_FORCE_DP_PULLDOWN\tBIT(20)\n"
       "#define P2D_FORCE_XCVRSEL\tBIT(19)\n"
       "#define P2D_FORCE_SUSPENDM\tBIT(18)\n"
       "#define P2D_FORCE_TERMSEL\tBIT(17)\n"
       "#define P2D_RG_DATAIN\t\tGENMASK(13, 10)\n"
       "#define P2D_RG_DMPULLDOWN\tBIT(7)\n"
       "#define P2D_RG_DPPULLDOWN\tBIT(6)\n"
       "#define P2D_RG_XCVRSEL\t\tGENMASK(5, 4)\n"
       "#define P2D_RG_TERMSEL\t\tBIT(2)\n\n")
insert("drivers/phy/mediatek/phy-mtk-xsphy.c",
       "#define P2D_FORCE_IDDIG\t\tBIT(9)\n",
       "#define P2D_RG_UART_EN\t\tBIT(16)\n")
insert("drivers/phy/mediatek/phy-mtk-xsphy.c",
       "\t/* DP/DM BC1.1 path Disable */\n"
       "\tmtk_phy_clear_bits(pbase + XSP_USBPHYACR6, P2A6_RG_BC11_SW_EN);\n",
       "\n\t/* undo UART/GPIO mode and the forced line states a bootloader may leave */\n"
       "\tmtk_phy_clear_bits(pbase + XSP_U2PHYDTM0, P2D_FORCE_UART_EN);\n"
       "\tmtk_phy_clear_bits(pbase + XSP_U2PHYDTM1, P2D_RG_UART_EN);\n"
       "\tmtk_phy_clear_bits(pbase + XSP_USBPHYACR4,\n"
       "\t\t\t   P2A4_RG_USB20_GPIO_CTL | P2A4_USB20_GPIO_MODE);\n"
       "\tmtk_phy_clear_bits(pbase + XSP_U2PHYDTM0,\n"
       "\t\t\t   P2D_FORCE_DATAIN | P2D_FORCE_DM_PULLDOWN | P2D_FORCE_DP_PULLDOWN |\n"
       "\t\t\t   P2D_FORCE_XCVRSEL | P2D_FORCE_SUSPENDM | P2D_FORCE_TERMSEL |\n"
       "\t\t\t   P2D_RG_DATAIN | P2D_RG_DMPULLDOWN | P2D_RG_DPPULLDOWN |\n"
       "\t\t\t   P2D_RG_XCVRSEL | P2D_RG_TERMSEL);\n",
       after=True)

kconfig("drivers/soc/mediatek", "MTK_DEVAPC", "MTK_MT6878_CONSYS", '''\
\ttristate "MediaTek MT6878 radio subsystem"
\tdepends on ARCH_MEDIATEK || COMPILE_TEST
\tdepends on HAVE_ARM_SMCCC && OF
\tselect MFD_SYSCON
\tselect RESET_CONTROLLER
\thelp
\t  Say Y or M for the subsystem with the Wi-Fi, Bluetooth, GNSS and
\t  FM cores of the MT6878 (Dimensity 7300). This driver switches it
\t  and its radio chip on; the cores have drivers of their own.

\t  To compile this driver as a module, choose M here: the module
\t  will be called mt6878-consys.
''')
make("drivers/soc/mediatek", "obj-$(CONFIG_MTK_DEVAPC) += mtk-devapc.o",
     "obj-$(CONFIG_MTK_MT6878_CONSYS) += mt6878-consys.o")

kconfig("drivers/bluetooth", "BT_MTKUART", "BT_MT6878", '''\
\ttristate "MediaTek MT6878 Bluetooth driver"
\tdepends on ARCH_MEDIATEK || COMPILE_TEST
\tdepends on OF && HAS_IOMEM
\tdepends on USB || !BT_HCIBTUSB_MTK
\tselect BT_MTK
\thelp
\t  Say Y or M for the Bluetooth core inside the MediaTek MT6878
\t  (Dimensity 7300). It needs the driver of the radio subsystem
\t  around it (MTK_MT6878_CONSYS). The bootloader loads its firmware.

\t  To compile this driver as a module, choose M here: the module
\t  will be called btmt6878.
''')
make("drivers/bluetooth", "obj-$(CONFIG_BT_MTKUART)\t+= btmtkuart.o",
     "obj-$(CONFIG_BT_MT6878)\t\t+= btmt6878.o")

# MT6685 clock chip (core, clocks, real-time clock) and the codec of the MT6369 PMIC
kconfig("drivers/mfd", "MFD_MT6397", "MFD_MT6685", '''\
\ttristate "MediaTek MT6685 clock chip"
\tdepends on SPMI && OF
\tdepends on ARCH_MEDIATEK || COMPILE_TEST
\tselect REGMAP_SPMI
\thelp
\t  Core driver for the MediaTek MT6685 on the SPMI bus of phones. Its
\t  26 MHz clock buffers and its real-time clock have drivers of their
\t  own.

\t  To compile this driver as a module, choose M here: the module
\t  will be called mt6685.
''')
make("drivers/mfd", "obj-$(CONFIG_MFD_MT6370)\t+= mt6370.o",
     "obj-$(CONFIG_MFD_MT6685)\t+= mt6685.o")
kconfig("drivers/rtc", "RTC_DRV_MT7622", "RTC_DRV_MT6685", '''\
\ttristate "MediaTek MT6685 based RTC"
\tdepends on MFD_MT6685
\thelp
\t  Say Y or M for the real-time clock in the MediaTek MT6685 clock
\t  chip.

\t  To compile this driver as a module, choose M here: the module
\t  will be called rtc-mt6685.
''')
make("drivers/rtc", "obj-$(CONFIG_RTC_DRV_MT6397)\t+= rtc-mt6397.o",
     "obj-$(CONFIG_RTC_DRV_MT6685)\t+= rtc-mt6685.o")
kconfig("drivers/clk/mediatek", "COMMON_CLK_MT6797", "COMMON_CLK_MT6685", '''\
\ttristate "Clock driver for the MediaTek MT6685 clock chip"
\tdepends on MFD_MT6685
\thelp
\t  Say Y or M for the 26 MHz clock outputs of the MediaTek MT6685,
\t  which the audio codec of the MT6369 PMIC needs.

\t  To compile this driver as a module, choose M here: the module
\t  will be called clk-mt6685.
''')
make("drivers/clk/mediatek", "obj-$(CONFIG_COMMON_CLK_MT6797) += clk-mt6797.o",
     "obj-$(CONFIG_COMMON_CLK_MT6685) += clk-mt6685.o")
kconfig("sound/soc/codecs", "SND_SOC_MT6660", "SND_SOC_MT6369", '''\
\ttristate "MediaTek MT6369 PMIC audio codec"
\tdepends on MFD_MTK_SPMI_PMIC
\thelp
\t  Say Y or M for the codec in the MediaTek MT6369 PMIC: headphones,
\t  earpiece and microphones.

\t  To compile this driver as a module, choose M here: the module
\t  will be called snd-soc-mt6369.
''')
insert("sound/soc/codecs/Makefile", "snd-soc-mt6359-y := mt6359.o\n",
       "snd-soc-mt6369-y := mt6369.o\n")
make("sound/soc/codecs", "obj-$(CONFIG_SND_SOC_MT6359)\t+= snd-soc-mt6359.o",
     "obj-$(CONFIG_SND_SOC_MT6369)\t+= snd-soc-mt6369.o")

kconfig("sound/soc/mediatek", "SND_SOC_MT7986", "SND_SOC_MT6878", '''\
\ttristate "ASoC support for MediaTek MT6878 chip"
\tdepends on ARCH_MEDIATEK || COMPILE_TEST
\tdepends on COMMON_CLK && HAVE_ARM_SMCCC
\tselect REGMAP_MMIO
\tselect SND_SOC_MEDIATEK
\thelp
\t  Say Y or M for the audio front end of the MediaTek MT6878
\t  (Dimensity 7300): the I2S port of the speaker and the
\t  codec of the PMIC.

\t  To compile this driver as a module, choose M here: the module
\t  will be called mt6878-afe-pcm.

config SND_SOC_MT6878_CARD
\ttristate "Sound card of phones with the MediaTek MT6878"
\tdepends on SND_SOC_MT6878 && MFD_MTK_SPMI_PMIC
\tselect SND_SOC_MT6369
\thelp
\t  Say Y or M for the sound card of phones with the MediaTek MT6878.
\t  The codecs are named in the device tree, their drivers have
\t  options of their own.

\t  To compile this driver as a module, choose M here: the module
\t  will be called mt6878-card.
''')
make("sound/soc/mediatek", "obj-$(CONFIG_SND_SOC_MT6797) += mt6797/",
     "obj-$(CONFIG_SND_SOC_MT6878) += mt6878/")

# without these the driver refuses drive-strength in the device tree
insert("drivers/pinctrl/mediatek/pinctrl-mt6878.c", "\t.adv_drive_get = mtk_pinconf_adv_drive_get,\n",
       "\t.drive_set = mtk_pinconf_drive_set_rev1,\n\t.drive_get = mtk_pinconf_drive_get_rev1,\n")

# mt7921: the same Wi-Fi core inside the SoC (mt7921/soc.c, part of mt7921e as the SoC front end
# of mt7915e is). Its firmware is in memory already, the rings are laid out as on the MT7902
W = "drivers/net/wireless/mediatek/mt76"
def replace(path, old, new):
    p = T / path
    s = p.read_text()
    assert s.count(old) == 1, (path, old)
    p.write_text(s.replace(old, new))

insert(f"{W}/mt7921/Kconfig", "config MT7921S\n",
       "config MT7921_SOC\n"
       "\tbool \"MT7921 Wi-Fi core in MediaTek phone SoCs\"\n"
       "\tdepends on MT7921E && OF\n"
       "\tdepends on ARCH_MEDIATEK || COMPILE_TEST\n"
       "\tselect DMA_RESTRICTED_POOL\n"
       "\thelp\n"
       "\t  This adds support for the MT7921 core that is part of phone SoCs\n"
       "\t  such as the MT6878 (Dimensity 7300). The bootloader loads its\n"
       "\t  firmware.\n\n")
replace(f"{W}/mt7921/Makefile", "mt7921e-y := pci.o pci_mac.o pci_mcu.o\n",
        "mt7921e-y := pci.o pci_mac.o pci_mcu.o\n"
        "mt7921e-$(CONFIG_MT7921_SOC) += soc.o soc_mcu.o soc_nvram.o\n")
insert(f"{W}/mt7921/mt7921.h", "int mt7921_run_firmware(struct mt792x_dev *dev);\n",
       "int mt7921_mcu_firmware_started(struct mt792x_dev *dev, const char *fw_name);\n"
       "extern struct platform_driver mt7921_soc_driver;\n", after=True)
replace(f"{W}/mt7921/mcu.c",
        "int mt7921_run_firmware(struct mt792x_dev *dev)\n{\n\tint err;\n\n"
        "\terr = mt792x_load_firmware(dev);\n\tif (err)\n\t\treturn err;\n\n"
        "\terr = mt7921_mcu_get_nic_capability(&dev->phy);\n\tif (err)\n\t\treturn err;\n\n"
        "\terr = mt7921_load_clc(dev, mt792x_ram_name(dev));\n",
        "/* fw_name: the file with the power tables, NULL if there is none */\n"
        "int mt7921_mcu_firmware_started(struct mt792x_dev *dev, const char *fw_name)\n{\n\tint err;\n\n"
        "\terr = mt7921_mcu_get_nic_capability(&dev->phy);\n\tif (err)\n\t\treturn err;\n\n"
        "\terr = mt7921_load_clc(dev, fw_name);\n")
replace(f"{W}/mt7921/mcu.c", "EXPORT_SYMBOL_GPL(mt7921_run_firmware);\n",
        "EXPORT_SYMBOL_GPL(mt7921_mcu_firmware_started);\n\n"
        "int mt7921_run_firmware(struct mt792x_dev *dev)\n{\n\tint err;\n\n"
        "\terr = mt792x_load_firmware(dev);\n\tif (err)\n\t\treturn err;\n\n"
        "\treturn mt7921_mcu_firmware_started(dev, mt792x_ram_name(dev));\n}\n"
        "EXPORT_SYMBOL_GPL(mt7921_run_firmware);\n")
replace(f"{W}/mt7921/mcu.c", "\tif (!mt7921_regd_clc_supported(dev))\n\t\treturn 0;\n\n\tif (mt76_is_mmio",
        "\tif (!fw_name || !mt7921_regd_clc_supported(dev))\n\t\treturn 0;\n\n\tif (mt76_is_mmio")
replace(f"{W}/mt7921/pci.c", "module_pci_driver(mt7921_pci_driver);\n",
        "static int __init mt7921e_init(void)\n{\n\tint ret;\n\n"
        "\tret = pci_register_driver(&mt7921_pci_driver);\n"
        "\tif (ret || !IS_ENABLED(CONFIG_MT7921_SOC))\n\t\treturn ret;\n\n"
        "\tret = platform_driver_register(&mt7921_soc_driver);\n"
        "\tif (ret)\n\t\tpci_unregister_driver(&mt7921_pci_driver);\n\n\treturn ret;\n}\n\n"
        "static void __exit mt7921e_exit(void)\n{\n"
        "\tif (IS_ENABLED(CONFIG_MT7921_SOC))\n"
        "\t\tplatform_driver_unregister(&mt7921_soc_driver);\n"
        "\tpci_unregister_driver(&mt7921_pci_driver);\n}\n\n"
        "module_init(mt7921e_init);\nmodule_exit(mt7921e_exit);\n")
insert(f"{W}/mt7921/pci.c", "#include <linux/pci.h>\n", "#include <linux/platform_device.h>\n", after=True)
insert(f"{W}/mt76_connac_mcu.h", "\tMCU_CMD_WA_PARAM = 0xc4,\n", "\tMCU_CMD_FW_IMAGE_START = 0x42,\n")
insert(f"{W}/mt792x.h", "\tbool skip_wpdma_reinit:1;\n",
       "\tbool is_soc:1;\t\t/* part of a phone SoC, not a card */\n", after=True)
replace(f"{W}/mt792x_dma.c",
        "\t} else if (is_mt7902(&dev->mt76)) {\n\t\t/* rx ring */",
        "\t} else if (is_mt7902(&dev->mt76) || dev->is_soc) {\n\t\t/* rx ring */")
# runtime power management can be switched on in debugfs; from the start on it is not reliable yet
replace(f"{W}/mt7921/init.c", "\t    !is_mt7902(&dev->mt76)) {\n", "\t    !is_mt7902(&dev->mt76) && !dev->is_soc) {\n")
replace(f"{W}/mt7921/init.c",
        "\tret = mt7921_mcu_set_eeprom(dev);\n\tif (ret)\n\t\tgoto out;\n",
        "\t/* the data of a phone's radio is not in an efuse, the driver has sent it already */\n"
        "\tif (!dev->is_soc) {\n"
        "\t\tret = mt7921_mcu_set_eeprom(dev);\n"
        "\t\tif (ret)\n"
        "\t\t\tgoto out;\n"
        "\t}\n")
insert("Documentation/devicetree/bindings/net/wireless/mediatek,mt76.yaml",
       "      - mediatek,mt7628-wmac\n", "      - mediatek,mt6878-wmac\n")
# the parent resets the core, before the DMA is set up again
replace(f"{W}/mt792x_dma.c",
        "int mt792x_wfsys_reset(struct mt792x_dev *dev)\n{\n",
        "int mt792x_wfsys_reset(struct mt792x_dev *dev)\n{\n"
        "\tif (dev->is_soc)\n\t\treturn 0;\t/* done already, through its reset line */\n\n")
# the error code of request_firmware() ended up as capability bits
replace(f"{W}/mt792x_core.c",
        "\twiphy->max_scan_ie_len = MT76_CONNAC_SCAN_IE_LEN;\n",
        "\t/* Wi-Fi Direct needs other commands with the firmware of the phones */\n"
        "\tif (dev->is_soc) {\n"
        "\t\twiphy->interface_modes = BIT(NL80211_IFTYPE_STATION) |\n"
        "\t\t\t\t\t BIT(NL80211_IFTYPE_AP);\n"
        "\t\twiphy->iface_combinations = if_comb_soc;\n"
        "\t\twiphy->n_iface_combinations = ARRAY_SIZE(if_comb_soc);\n"
        "\t}\n"
        "\n"
        "\twiphy->max_scan_ie_len = MT76_CONNAC_SCAN_IE_LEN;\n")
replace(f"{W}/mt792x_core.c",
        "static const struct ieee80211_iface_limit if_limits_chanctx_mcc[] = {\n",
        "static const struct ieee80211_iface_limit if_limits_soc[] = {\n"
        "\t{\n"
        "\t\t.max = 2,\n"
        "\t\t.types = BIT(NL80211_IFTYPE_STATION)\n"
        "\t},\n"
        "\t{\n"
        "\t\t.max = 1,\n"
        "\t\t.types = BIT(NL80211_IFTYPE_AP)\n"
        "\t}\n"
        "};\n"
        "\n"
        "static const struct ieee80211_iface_combination if_comb_soc[] = {\n"
        "\t{\n"
        "\t\t.limits = if_limits_soc,\n"
        "\t\t.n_limits = ARRAY_SIZE(if_limits_soc),\n"
        "\t\t.max_interfaces = 2,\n"
        "\t\t.num_different_channels = 1,\n"
        "\t\t.beacon_int_infra_match = true,\n"
        "\t},\n"
        "};\n"
        "\n"
        "static const struct ieee80211_iface_limit if_limits_chanctx_mcc[] = {\n")
replace(f"{W}/mt7921/main.c",
        "\t\tcase NL80211_IFTYPE_STATION:\n"
        "\t\tcase NL80211_IFTYPE_AP:\n"
        "\t\t\tbreak;\n"
        "\t\tdefault:\n"
        "\t\t\tcontinue;\n"
        "\t\t}\n"
        "\n"
        "\t\tdata[idx].types_mask = BIT(i);\n",
        "\t\tcase NL80211_IFTYPE_STATION:\n"
        "\t\t\tbreak;\n"
        "\t\tcase NL80211_IFTYPE_AP:\n"
        "\t\t\t/* the SoC firmware wants more HE parameters than it gets */\n"
        "\t\t\tif (container_of(phy, struct mt792x_dev, phy)->is_soc)\n"
        "\t\t\t\tcontinue;\n"
        "\t\t\tbreak;\n"
        "\t\tdefault:\n"
        "\t\t\tcontinue;\n"
        "\t\t}\n"
        "\n"
        "\t\tdata[idx].types_mask = BIT(i);\n")
replace(f"{W}/mt7921/mt7921.h",
        "\tMT7921_ROC_REQ_ROC,\n"
        "\tMT7921_ROC_REQ_NUM\n",
        "\tMT7921_ROC_REQ_ROC,\n"
        "\tMT7921_ROC_REQ_AP = 3,\t/* SoC only: an access point starts */\n"
        "\tMT7921_ROC_REQ_NUM\n")
replace(f"{W}/mt7921/main.c",
        "\tmt792x_mutex_acquire(dev);\n"
        "\n"
        "\terr = mt76_connac_mcu_uni_add_bss(phy->mt76, vif, &mvif->sta.deflink.wcid,\n"
        "\t\t\t\t\t  true, mvif->bss_conf.mt76.ctx);\n"
        "\tif (err)\n"
        "\t\tgoto out;\n"
        "\n"
        "\terr = mt7921_mcu_set_bss_pm(dev, vif, true);\n",
        "\tmt792x_mutex_acquire(dev);\n"
        "\n"
        "\t/* the SoC firmware does not go to the channel of an access point by itself */\n"
        "\tif (dev->is_soc) {\n"
        "\t\terr = mt7921_set_roc(phy, mvif, mvif->bss_conf.mt76.ctx->def.chan,\n"
        "\t\t\t\t     200, MT7921_ROC_REQ_AP);\n"
        "\t\tif (err)\n"
        "\t\t\tgoto out;\n"
        "\t}\n"
        "\n"
        "\terr = mt76_connac_mcu_uni_add_bss(phy->mt76, vif, &mvif->sta.deflink.wcid,\n"
        "\t\t\t\t\t  true, mvif->bss_conf.mt76.ctx);\n"
        "\tif (err)\n"
        "\t\tgoto out;\n"
        "\n"
        "\terr = mt7921_mcu_set_bss_pm(dev, vif, true);\n")
replace(f"{W}/mt7921/init.c",
        "\t/* enable hardware rx header translation */\n"
        "\tmt76_set(dev, MT_MDP_DCR0, MT_MDP_DCR0_RX_HDR_TRANS_EN);\n",
        "\t/* enable hardware rx header translation; the SoC firmware cannot switch it per station */\n"
        "\tif (dev->is_soc)\n"
        "\t\tmt76_clear(dev, MT_MDP_DCR0, MT_MDP_DCR0_RX_HDR_TRANS_EN);\n"
        "\telse\n"
        "\t\tmt76_set(dev, MT_MDP_DCR0, MT_MDP_DCR0_RX_HDR_TRANS_EN);\n")
replace(f"{W}/mt792x_core.c",
        "\tieee80211_hw_set(hw, SUPPORTS_RX_DECAP_OFFLOAD);\n",
        "\tif (!dev->is_soc)\n"
        "\t\tieee80211_hw_set(hw, SUPPORTS_RX_DECAP_OFFLOAD);\n")
replace(f"{W}/mt792x_core.c",
        "\tret = request_firmware(&fw, fw_wm, dev);\n\tif (ret)\n\t\treturn ret;\n\n"
        "\tif (!fw || !fw->data || fw->size < sizeof(*hdr)) {\n\t\tdev_err(dev, \"Invalid firmware\\n\");\n\t\tgoto out;",
        "\tret = request_firmware(&fw, fw_wm, dev);\n\tif (ret)\n\t\treturn 0;\n\n"
        "\tif (!fw || !fw->data || fw->size < sizeof(*hdr)) {\n\t\tdev_err(dev, \"Invalid firmware\\n\");\n\t\tgoto out;")

insert("MAINTAINERS", "RICOH R5C592 MEMORYSTICK DRIVER\n",
       "RICHTEK RT6010 HAPTIC DRIVER\n"
       "S:\tMaintained\n"
       "F:\tDocumentation/devicetree/bindings/input/richtek,rt6010-haptic.yaml\n"
       "F:\tdrivers/input/misc/rt6010-haptic.c\n\n")
PY
# larger edits of existing files, on top of the ones above
for p in "$M"/tree-patches/*.patch; do
    patch -d "$T" -p1 -s --no-backup-if-mismatch < "$p"
done
echo "applied to $T"
