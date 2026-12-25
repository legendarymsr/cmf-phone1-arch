# fork/mainline-charging/ — mainline 7.3 charging additions

Documentation only. The live drivers stay in [`mainline/`](../../mainline/) so
`mainline/apply-to-tree.sh` and `mainline/test/build-boot73.sh` keep working unchanged.
[`mainline-charging.patch`](mainline-charging.patch) is the full diff of commit
`a8cc385` (`git diff cce1dff a8cc385`), including the regenerated `patches/mainline/`
files, for reference.

All of it was ported from the NothingOSS vendor kernel
(`android_kernel_device_modules_6.1_nothing_mt6878`, branch `mt6878/Tetris/16b`) and
compile-checked against Linux v7.3 (`ARCH=arm64 LLVM=1 W=1`, 0 warnings). **None of it has
been tested on the phone yet.**

## What was added

| Piece | Files | What it does |
|---|---|---|
| MT6375 HK AUXADC | `mainline/drivers/iio/adc/mt6375-auxadc.c`, `mainline/include/dt-bindings/iio/adc/mediatek,mt6375-auxadc.h`, `mainline/drivers/mfd/mt6375.c` (new MFD cell), binding `mediatek,mt6375.yaml` | Housekeeping AUXADC IIO driver: one-shot BATSNS, BATON (battery NTC) and VREF readings in mV. The vendor GM3.0 low-battery/NAG/IMP interrupts are left out. |
| Battery temperature | `mainline/drivers/power/supply/mt6375-gauge.c`, `mainline/dts/tetris-mt6375.dtsi` | The gauge gets a `baton` io-channel and converts it with the vendor 10 kOhm NTC table (24 kOhm pull-up to 1840 mV), exposed as `POWER_SUPPLY_PROP_TEMP` on `mt6375-battery`. |
| Charger VBUS / IBUS | `mainline/drivers/power/supply/mt6375-charger.c`, `mainline/dts/tetris-mt6375.dtsi` | The charger gets `vbus` (CHGVIN) and `ibus` io-channels from the MT6375 ADC, exposed as `voltage_now` and `current_now` on `mt6375-charger`. |
| SC8541 charge pump | `mainline/drivers/power/supply/sc8541-charger.c`, `mainline/dts/tetris-sc8541-chg.dtsi`, binding `southchip,sc8541.yaml`, `mainline/dts/mt6878-nothing-tetris.dts` | Southchip SC8541 2:1 / 4:1 charge pump on I2C11 at 0x6a (IRQ GPIO 12), power supply `sc8541-cp` with VBUS, IBUS and die-temperature telemetry. |
| Build wiring | `mainline/apply-to-tree.sh`, `mainline/configs/tetris.config` (`CONFIG_MEDIATEK_MT6375_AUXADC=m`, `CONFIG_CHARGER_SC8541=m`), `mainline/test/boot73/modules.txt`, `mainline/test/build-boot73.sh`, `patches/mainline/0001`–`0003` | Copies, configures and packs the new modules. |

### SC8541 safety defaults

- The charge pump stays **disabled** (`CHG_EN = 0`) at probe.
- Thermal shutdown stays enabled; die-temperature alarm at 80 °C. Enabling switching
  through `online` is refused if VBUS is out of range or the die is at or above 80 °C.
- Hardware limits: VBAT OVP 4600 mV, VBUS OVP 8900 mV, IBUS OCP 3000 mA, IBAT OCP 6000 mA.
- Watchdog set to 5 s and left enabled.
- USB-PD `sink-pdos` in `tetris-mt6375.dtsi` stays at **5 V / 3 A**. The vendor PDOs
  (9 V / 2 A fixed, 3.3–11 V / 3 A PPS) are only written in a comment there, to be enabled
  after the telemetry below has been checked on real hardware.

## Testing on slot b

Build a boot73 test image from this branch's `mainline/` and boot it on slot b:

```sh
git clone -b main https://github.com/legendarymsr/cmf-phone1-arch.git
cd cmf-phone1-arch
mainline/apply-to-tree.sh <clean-linux-v7.3-tree>
FAST=1 ROOTFS=1 mainline/test/build-boot73.sh <clean-linux-v7.3-tree>
mainline/test/boot73/run-test.sh <n>
```

Then, on the running mainline system, check that the modules loaded and read the telemetry
before enabling anything above 5 V or the charge pump:

```sh
lsmod | grep -E 'mt6375_auxadc|sc8541'
cat /sys/class/power_supply/mt6375-battery/temp            # battery temperature, 0.1 °C
cat /sys/class/power_supply/mt6375-charger/voltage_now      # VBUS, µV
cat /sys/class/power_supply/mt6375-charger/current_now      # IBUS, µA
cat /sys/class/power_supply/sc8541-cp/online                # 0 = charge pump disabled
cat /sys/class/power_supply/sc8541-cp/voltage_now
cat /sys/class/power_supply/sc8541-cp/current_now
cat /sys/class/power_supply/sc8541-cp/temp                  # die temperature, 0.1 °C
dmesg | grep -iE 'mt6375|sc8541|auxadc'
```

Compare the battery temperature with a room-temperature reading (around 200–300) and
VBUS with about 5 V while charging. Only once those look right should `sink-pdos` be
extended or the charge pump be switched on.
