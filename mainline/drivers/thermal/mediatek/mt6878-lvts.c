// SPDX-License-Identifier: GPL-2.0-only
/*
 * MediaTek MT6878 LVTS (low voltage thermal sensors).
 *
 * On this SoC the firmware sets up the thermal controllers (calibration, sampling, the
 * hardware reset at 119 degrees) before Linux starts, and its own thermal management keeps
 * using them. Linux only reads the results, unlike on the SoCs of lvts_thermal.c.
 *
 * The temperature follows from a sensor's raw value and two calibration values:
 *   a = 219960 - 280000 + 280000 * count_r / 14437
 *   T = a * 2^14 / raw + golden_temp * 500 - a		(millidegrees Celsius)
 */
#include <linux/bits.h>
#include <linux/device.h>
#include <linux/err.h>
#include <linux/io.h>
#include <linux/math64.h>
#include <linux/mod_devicetable.h>
#include <linux/module.h>
#include <linux/nvmem-consumer.h>
#include <linux/platform_device.h>
#include <linux/slab.h>
#include <linux/thermal.h>

#include "../thermal_hwmon.h"

#define LVTS_MSR(ctrl, point)	((ctrl) * 0x100 + 0x90 + (point) * 4)
#define LVTS_MSR_RAW		GENMASK(15, 0)

#define LVTS_COEFF_SLOPE	280000
#define LVTS_COEFF_OFFSET	(219960 - LVTS_COEFF_SLOPE)
#define LVTS_COUNT_R_GOLDEN	14437
#define LVTS_GOLDEN_TEMP	GENMASK(7, 0)

/* calibration words used: golden temperature, then two sensors per word */
#define LVTS_CAL_WORDS		13

enum { LVTS_AP, LVTS_MCU, LVTS_NUM_DOMAINS };

struct mt6878_lvts_sensor_data {
	u8 domain;
	u8 ctrl;
	u8 point;
	u8 cal;			/* half-word of the calibration data, upper half first */
};

struct mt6878_lvts_sensor {
	void __iomem *msr;
	int golden;		/* golden_temp * 500 */
	int coeff;		/* a */
};

#define SENSOR(_domain, _ctrl, _point, _word, _half) \
	{ .domain = _domain, .ctrl = _ctrl, .point = _point, .cal = (_word) * 2 + (_half) }

/* the index is the sensor's number in the device tree; 23 (GPU) needs the GPU's power */
static const struct mt6878_lvts_sensor_data mt6878_lvts_sensors[] = {
	SENSOR(LVTS_MCU, 0, 0, 1, 0),	/* 0-7: big cores, two each */
	SENSOR(LVTS_MCU, 0, 1, 1, 1),
	SENSOR(LVTS_MCU, 0, 2, 2, 0),
	SENSOR(LVTS_MCU, 0, 3, 2, 1),
	SENSOR(LVTS_MCU, 1, 0, 3, 0),
	SENSOR(LVTS_MCU, 1, 1, 3, 1),
	SENSOR(LVTS_MCU, 1, 2, 4, 0),
	SENSOR(LVTS_MCU, 1, 3, 4, 1),
	SENSOR(LVTS_MCU, 2, 0, 5, 0),	/* 8-11: little cores */
	SENSOR(LVTS_MCU, 2, 1, 5, 1),
	SENSOR(LVTS_MCU, 2, 2, 6, 0),
	SENSOR(LVTS_MCU, 2, 3, 6, 1),
	SENSOR(LVTS_MCU, 3, 0, 7, 0),	/* 12, 13: DSU */
	SENSOR(LVTS_MCU, 3, 1, 7, 1),
	SENSOR(LVTS_AP, 0, 0, 8, 0),	/* 14, 15: SoC, top */
	SENSOR(LVTS_AP, 0, 1, 8, 1),
	SENSOR(LVTS_AP, 0, 2, 9, 0),	/* 16: APU */
	SENSOR(LVTS_AP, 1, 0, 9, 1),	/* 17, 18: SoC, bottom */
	SENSOR(LVTS_AP, 1, 1, 10, 0),
	SENSOR(LVTS_AP, 2, 0, 11, 0),	/* 19-22: modem */
	SENSOR(LVTS_AP, 2, 1, 11, 1),
	SENSOR(LVTS_AP, 2, 2, 12, 0),
	SENSOR(LVTS_AP, 2, 3, 12, 1),
};

static int mt6878_lvts_get_temp(struct thermal_zone_device *tz, int *temp)
{
	struct mt6878_lvts_sensor *sensor = thermal_zone_device_priv(tz);
	u32 raw = readl(sensor->msr) & LVTS_MSR_RAW;

	/* zero: not measured yet, or the firmware has not started the controller */
	if (!raw)
		return -EAGAIN;

	*temp = div_s64((s64)sensor->coeff << 14, raw) + sensor->golden - sensor->coeff;

	return 0;
}

static const struct thermal_zone_device_ops mt6878_lvts_ops = {
	.get_temp = mt6878_lvts_get_temp,
};

/* the calibration data lies in two pieces in the efuses */
static int mt6878_lvts_read_calibration(struct device *dev, u32 *cal)
{
	static const char * const names[] = { "calib-1", "calib-2" };
	unsigned int i, words = 0;

	for (i = 0; i < ARRAY_SIZE(names); i++) {
		struct nvmem_cell *cell = nvmem_cell_get(dev, names[i]);
		size_t len;
		void *buf;

		if (IS_ERR(cell))
			return PTR_ERR(cell);
		buf = nvmem_cell_read(cell, &len);
		nvmem_cell_put(cell);
		if (IS_ERR(buf))
			return PTR_ERR(buf);
		len = min(len / sizeof(u32), LVTS_CAL_WORDS - words);
		memcpy(cal + words, buf, len * sizeof(u32));
		words += len;
		kfree(buf);
	}

	return words == LVTS_CAL_WORDS ? 0 : -EINVAL;
}

static int mt6878_lvts_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;
	void __iomem *base[LVTS_NUM_DOMAINS];
	struct mt6878_lvts_sensor *sensors;
	struct thermal_zone_device *tz;
	u32 cal[LVTS_CAL_WORDS];
	unsigned int i, golden;
	int ret;

	for (i = 0; i < LVTS_NUM_DOMAINS; i++) {
		base[i] = devm_platform_ioremap_resource(pdev, i);
		if (IS_ERR(base[i]))
			return PTR_ERR(base[i]);
	}

	ret = mt6878_lvts_read_calibration(dev, cal);
	if (ret)
		return dev_err_probe(dev, ret, "no calibration data\n");

	golden = cal[0] & LVTS_GOLDEN_TEMP;
	if (!golden)
		return dev_err_probe(dev, -EINVAL, "chip without calibration\n");

	sensors = devm_kcalloc(dev, ARRAY_SIZE(mt6878_lvts_sensors), sizeof(*sensors),
			       GFP_KERNEL);
	if (!sensors)
		return -ENOMEM;

	for (i = 0; i < ARRAY_SIZE(mt6878_lvts_sensors); i++) {
		const struct mt6878_lvts_sensor_data *data = &mt6878_lvts_sensors[i];
		u32 count_r = cal[data->cal / 2] >> (data->cal % 2 ? 0 : 16) & 0xffff;

		sensors[i].msr = base[data->domain] + LVTS_MSR(data->ctrl, data->point);
		sensors[i].golden = golden * 500;
		sensors[i].coeff = LVTS_COEFF_OFFSET +
				   div_u64((u64)LVTS_COEFF_SLOPE * count_r, LVTS_COUNT_R_GOLDEN);

		tz = devm_thermal_of_zone_register(dev, i, &sensors[i], &mt6878_lvts_ops);
		if (IS_ERR(tz)) {
			if (PTR_ERR(tz) == -ENODEV)	/* no zone for this sensor */
				continue;
			return dev_err_probe(dev, PTR_ERR(tz), "cannot register sensor %u\n", i);
		}
		devm_thermal_add_hwmon_sysfs(dev, tz);
	}

	return 0;
}

static const struct of_device_id mt6878_lvts_of_match[] = {
	{ .compatible = "mediatek,mt6878-lvts" },
	{ }
};
MODULE_DEVICE_TABLE(of, mt6878_lvts_of_match);

static struct platform_driver mt6878_lvts_driver = {
	.probe = mt6878_lvts_probe,
	.driver = {
		.name = "mt6878-lvts",
		.of_match_table = mt6878_lvts_of_match,
	},
};
module_platform_driver(mt6878_lvts_driver);

MODULE_DESCRIPTION("MediaTek MT6878 thermal sensors");
MODULE_LICENSE("GPL");
