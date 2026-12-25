// SPDX-License-Identifier: GPL-2.0-only
/*
 * MediaTek MT6375 housekeeping (HK) AUXADC (CMF Phone 1 / Tetris).
 *
 * Mainline-style port of the vendor drivers/iio/adc/mt6375-auxadc.c: a cell of the
 * MT6375 core (mainline/drivers/mfd/mt6375.c) sharing its regmap (HK1 bank 0x3xx and
 * HK2 bank 0x4xx). Provides one-shot conversions of the battery sense voltage (BATSNS),
 * battery NTC thermistor pin (BATON), and reference voltage (VREF), scaled in mV.
 *
 * Left out: the vendor GM3.0 low-battery / NAG / IMP interrupt controller and the
 * vbat0 workaround alarm.
 */

#include <linux/bits.h>
#include <linux/delay.h>
#include <linux/iio/iio.h>
#include <linux/kernel.h>
#include <linux/mod_devicetable.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/platform_device.h>
#include <linux/regmap.h>
#include <linux/sysfs.h>

#include <dt-bindings/iio/adc/mediatek,mt6375-auxadc.h>

#define MT6375_REG_HK_TOP_RST_CON0	0x30F
#define MT6375_REG_HK_TOP_WKEY		0x328
#define MT6375_REG_AUXADC_OUT_CH3	0x408	/* BATON: 12-bit LE */
#define MT6375_REG_AUXADC_OUT_CH11	0x40A	/* VREF: 12-bit LE */
#define MT6375_REG_AUXADC_OUT_CH0	0x410	/* BATSNS: 15-bit LE */
#define MT6375_REG_AUXADC_RQST0		0x438

#define MT6375_HK_RESET_MASK		BIT(1)
#define MT6375_BATSNS_EN_MASK		BIT(0)
#define MT6375_BATON_EN_MASK		BIT(3)
#define MT6375_VREF_EN_MASK		BIT(4)
#define MT6375_ADC_OUT_RDY		BIT(7)

#define MT6375_AUXADC_CONV_US		1000
#define MT6375_AUXADC_POLL_US		500
#define MT6375_AUXADC_TIMEOUT_US	11000

struct mt6375_auxadc {
	struct device *dev;
	struct regmap *regmap;
	/* serialize one-shot channel requests */
	struct mutex lock;
};

struct mt6375_auxadc_chan_cfg {
	unsigned int enable_mask;
	unsigned int out_reg;
	unsigned int scale_mv;
	unsigned int realbits;
	const char *label;
};

static const struct mt6375_auxadc_chan_cfg *mt6375_auxadc_cfg(int channel)
{
	static const struct mt6375_auxadc_chan_cfg batsns = {
		.enable_mask = MT6375_BATSNS_EN_MASK,
		.out_reg = MT6375_REG_AUXADC_OUT_CH0,
		.scale_mv = 7360,
		.realbits = 15,
		.label = "batsns",
	};
	static const struct mt6375_auxadc_chan_cfg baton = {
		.enable_mask = MT6375_BATON_EN_MASK,
		.out_reg = MT6375_REG_AUXADC_OUT_CH3,
		.scale_mv = 2760,
		.realbits = 12,
		.label = "baton",
	};
	static const struct mt6375_auxadc_chan_cfg vref = {
		.enable_mask = MT6375_VREF_EN_MASK,
		.out_reg = MT6375_REG_AUXADC_OUT_CH11,
		.scale_mv = 2760,
		.realbits = 12,
		.label = "vref",
	};

	switch (channel) {
	case MT6375_AUXADC_BATSNS:
		return &batsns;
	case MT6375_AUXADC_BATON:
		return &baton;
	case MT6375_AUXADC_VREF:
		return &vref;
	default:
		return NULL;
	}
}

static int mt6375_auxadc_read_channel(struct mt6375_auxadc *adc,
				      const struct mt6375_auxadc_chan_cfg *cfg, int *val)
{
	unsigned int rdy;
	__le16 raw;
	int ret;

	mutex_lock(&adc->lock);
	ret = regmap_write(adc->regmap, MT6375_REG_AUXADC_RQST0, cfg->enable_mask);
	if (ret)
		goto out;

	usleep_range(MT6375_AUXADC_CONV_US, MT6375_AUXADC_CONV_US + 200);

	ret = regmap_read_poll_timeout(adc->regmap, cfg->out_reg + 1, rdy,
				       rdy & MT6375_ADC_OUT_RDY, MT6375_AUXADC_POLL_US,
				       MT6375_AUXADC_TIMEOUT_US);
	if (ret) {
		dev_err(adc->dev, "%s: conversion timed out\n", cfg->label);
		goto out;
	}

	ret = regmap_raw_read(adc->regmap, cfg->out_reg, &raw, sizeof(raw));
	if (ret)
		goto out;

	*val = le16_to_cpu(raw) & GENMASK(cfg->realbits - 1, 0);
	ret = IIO_VAL_INT;
out:
	mutex_unlock(&adc->lock);
	return ret;
}

static int mt6375_auxadc_read_raw(struct iio_dev *indio_dev, struct iio_chan_spec const *chan,
				  int *val, int *val2, long mask)
{
	struct mt6375_auxadc *adc = iio_priv(indio_dev);
	const struct mt6375_auxadc_chan_cfg *cfg = mt6375_auxadc_cfg(chan->channel);

	if (!cfg)
		return -EINVAL;

	switch (mask) {
	case IIO_CHAN_INFO_RAW:
		return mt6375_auxadc_read_channel(adc, cfg, val);
	case IIO_CHAN_INFO_SCALE:
		*val = cfg->scale_mv;
		*val2 = cfg->realbits;
		return IIO_VAL_FRACTIONAL_LOG2;
	default:
		return -EINVAL;
	}
}

static int mt6375_auxadc_read_label(struct iio_dev *indio_dev, struct iio_chan_spec const *chan,
				    char *label)
{
	const struct mt6375_auxadc_chan_cfg *cfg = mt6375_auxadc_cfg(chan->channel);

	if (!cfg)
		return -EINVAL;
	return sysfs_emit(label, "%s\n", cfg->label);
}

static const struct iio_info mt6375_auxadc_info = {
	.read_raw = mt6375_auxadc_read_raw,
	.read_label = mt6375_auxadc_read_label,
};

#define MT6375_AUXADC_CHAN(_idx, _name, _bits) {		\
	.type = IIO_VOLTAGE,					\
	.channel = _idx,					\
	.indexed = 1,						\
	.datasheet_name = _name,				\
	.info_mask_separate = BIT(IIO_CHAN_INFO_RAW) |		\
			      BIT(IIO_CHAN_INFO_SCALE),		\
	.scan_type = {						\
		.sign = 'u',					\
		.realbits = _bits,				\
		.storagebits = 16,				\
	},							\
}

static const struct iio_chan_spec mt6375_auxadc_channels[] = {
	MT6375_AUXADC_CHAN(MT6375_AUXADC_BATSNS, "BATSNS", 15),
	MT6375_AUXADC_CHAN(MT6375_AUXADC_BATON, "BATON", 12),
	MT6375_AUXADC_CHAN(MT6375_AUXADC_VREF, "VREF", 12),
};

static int mt6375_auxadc_reset(struct mt6375_auxadc *adc)
{
	u8 wkey[2] = { 0x63, 0x63 };
	int ret;

	ret = regmap_raw_write(adc->regmap, MT6375_REG_HK_TOP_WKEY, wkey, sizeof(wkey));
	ret = ret ?: regmap_write(adc->regmap, MT6375_REG_HK_TOP_RST_CON0, MT6375_HK_RESET_MASK);
	ret = ret ?: regmap_write(adc->regmap, MT6375_REG_HK_TOP_RST_CON0, 0);
	wkey[0] = 0;
	wkey[1] = 0;
	return ret ?: regmap_raw_write(adc->regmap, MT6375_REG_HK_TOP_WKEY, wkey, sizeof(wkey));
}

static int mt6375_auxadc_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;
	struct iio_dev *indio_dev;
	struct mt6375_auxadc *adc;
	int ret;

	indio_dev = devm_iio_device_alloc(dev, sizeof(*adc));
	if (!indio_dev)
		return -ENOMEM;

	adc = iio_priv(indio_dev);
	adc->dev = dev;
	mutex_init(&adc->lock);
	adc->regmap = dev_get_regmap(dev->parent, NULL);
	if (!adc->regmap)
		return dev_err_probe(dev, -ENODEV, "no regmap from the MT6375 core\n");

	ret = mt6375_auxadc_reset(adc);
	if (ret)
		return dev_err_probe(dev, ret, "cannot reset the HK AUXADC\n");

	indio_dev->name = dev_name(dev);
	indio_dev->info = &mt6375_auxadc_info;
	indio_dev->modes = INDIO_DIRECT_MODE;
	indio_dev->channels = mt6375_auxadc_channels;
	indio_dev->num_channels = ARRAY_SIZE(mt6375_auxadc_channels);

	return devm_iio_device_register(dev, indio_dev);
}

static const struct of_device_id mt6375_auxadc_of_match[] = {
	{ .compatible = "mediatek,mt6375-auxadc" },
	{ }
};
MODULE_DEVICE_TABLE(of, mt6375_auxadc_of_match);

static struct platform_driver mt6375_auxadc_driver = {
	.driver = {
		.name = "mt6375-auxadc",
		.of_match_table = mt6375_auxadc_of_match,
	},
	.probe = mt6375_auxadc_probe,
};
module_platform_driver(mt6375_auxadc_driver);

MODULE_DESCRIPTION("MediaTek MT6375 housekeeping AUXADC");
MODULE_LICENSE("GPL");
