// SPDX-License-Identifier: GPL-2.0-only
/*
 * Real-time clock in the MediaTek MT6685 clock chip
 *
 * The registers are those of the older PMICs (rtc-mt6397), but on a bus of bytes, and writing
 * needs two clocks. The bootloader and other systems keep flags in the unused bits of the
 * alarm registers, so these bits are left alone.
 *
 * Based on the vendor driver, Copyright (C) 2020 MediaTek Inc.
 */

#include <linux/cleanup.h>
#include <linux/delay.h>
#include <linux/interrupt.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/of.h>
#include <linux/platform_device.h>
#include <linux/pm_wakeirq.h>
#include <linux/regmap.h>
#include <linux/rtc.h>
#include <linux/unaligned.h>

#define SCK_TOP_CKPDN_SET		0x515
#define SCK_TOP_CKPDN_CLR		0x516
#define RTC_CLOCKS			GENMASK(5, 4)	/* 32 kHz and bus clock */
#define SCK_TOP_INT_CON0		0x528
#define SCK_TOP_INT_STATUS0		0x534		/* write 1 to clear */
#define SCK_TOP_INT_RTC			BIT(0)

/* the registers of the clock have 16 bits, the low byte first */
#define RTC_BBPU			0x588
#define RTC_BBPU_PWREN			BIT(0)
#define RTC_BBPU_RESET_AL		BIT(3)
#define RTC_BBPU_RELOAD			BIT(5)
#define RTC_BBPU_CBUSY			BIT(6)
#define RTC_BBPU_KEY			0x4300
#define RTC_IRQ_STA			0x58a		/* reading clears it */
#define RTC_IRQ_EN			0x58c
#define RTC_IRQ_AL			BIT(0)
#define RTC_AL_MASK			0x590
#define RTC_AL_MASK_DOW			BIT(4)
#define RTC_TC_SEC			0x592
#define RTC_AL_SEC			0x5a0
#define RTC_WRTGR			0x5c2

enum { SEC, MIN, HOUR, DOM, DOW, MONTH, YEAR, FIELDS };

static const u16 mt6685_rtc_masks[FIELDS] = { 0x3f, 0x3f, 0x1f, 0x1f, 0x07, 0x0f, 0x7f };

/* the year register counts from here, like in the vendor's systems */
#define RTC_YEAR_BASE			1968

struct mt6685_rtc {
	struct regmap *regmap;
	struct rtc_device *rtc;
	struct mutex lock;		/* the clocks, and accesses that belong together */
};

static void mt6685_rtc_clocks(struct mt6685_rtc *priv, bool on)
{
	regmap_write(priv->regmap, on ? SCK_TOP_CKPDN_CLR : SCK_TOP_CKPDN_SET, RTC_CLOCKS);
	usleep_range(1000, 1100);
}

static int mt6685_rtc_write16(struct mt6685_rtc *priv, unsigned int reg, u16 val)
{
	u8 buf[2];

	put_unaligned_le16(val, buf);
	return regmap_bulk_write(priv->regmap, reg, buf, sizeof(buf));
}

static int mt6685_rtc_read_fields(struct mt6685_rtc *priv, unsigned int reg, u16 *fields)
{
	u8 buf[2 * FIELDS];
	int i, ret;

	ret = regmap_bulk_read(priv->regmap, reg, buf, sizeof(buf));
	for (i = 0; !ret && i < FIELDS; i++)
		fields[i] = get_unaligned_le16(buf + 2 * i);

	return ret;
}

/* what was written takes effect with this, all at once */
static int mt6685_rtc_commit(struct mt6685_rtc *priv)
{
	unsigned int val;
	int ret;

	ret = mt6685_rtc_write16(priv, RTC_WRTGR, 1);
	if (ret)
		return ret;

	return regmap_read_poll_timeout(priv->regmap, RTC_BBPU, val, !(val & RTC_BBPU_CBUSY),
					50, USEC_PER_SEC);
}

static void mt6685_rtc_to_tm(const u16 *fields, struct rtc_time *tm)
{
	tm->tm_sec = fields[SEC] & mt6685_rtc_masks[SEC];
	tm->tm_min = fields[MIN] & mt6685_rtc_masks[MIN];
	tm->tm_hour = fields[HOUR] & mt6685_rtc_masks[HOUR];
	tm->tm_mday = fields[DOM] & mt6685_rtc_masks[DOM];
	tm->tm_mon = (fields[MONTH] & mt6685_rtc_masks[MONTH]) - 1;
	tm->tm_year = (fields[YEAR] & mt6685_rtc_masks[YEAR]) + RTC_YEAR_BASE - 1900;
}

/* sets the time or the alarm, but not the day of the week, which nobody uses */
static int mt6685_rtc_write_tm(struct mt6685_rtc *priv, unsigned int reg,
			       const struct rtc_time *tm)
{
	const u16 val[FIELDS] = {
		[SEC] = tm->tm_sec, [MIN] = tm->tm_min, [HOUR] = tm->tm_hour,
		[DOM] = tm->tm_mday, [MONTH] = tm->tm_mon + 1,
		[YEAR] = tm->tm_year + 1900 - RTC_YEAR_BASE,
	};
	u16 fields[FIELDS];
	int i, ret;

	ret = mt6685_rtc_read_fields(priv, reg, fields);
	for (i = 0; !ret && i < FIELDS; i++)
		if (i != DOW)
			ret = mt6685_rtc_write16(priv, reg + 2 * i,
						 (fields[i] & ~mt6685_rtc_masks[i]) | val[i]);

	return ret;
}

static int mt6685_rtc_read_time(struct device *dev, struct rtc_time *tm)
{
	struct mt6685_rtc *priv = dev_get_drvdata(dev);
	u16 fields[FIELDS], again[FIELDS];
	unsigned int bbpu;
	int ret, tries;

	guard(mutex)(&priv->lock);

	/* bring the registers up to date */
	mt6685_rtc_clocks(priv, true);
	ret = regmap_read(priv->regmap, RTC_BBPU, &bbpu);
	if (!ret)
		ret = mt6685_rtc_write16(priv, RTC_BBPU, RTC_BBPU_KEY | RTC_BBPU_RELOAD | bbpu);
	if (!ret)
		ret = mt6685_rtc_commit(priv);

	/* bytes arrive one by one: only believe what is read twice */
	if (!ret)
		ret = mt6685_rtc_read_fields(priv, RTC_TC_SEC, fields);
	for (tries = 0; !ret; tries++) {
		ret = mt6685_rtc_read_fields(priv, RTC_TC_SEC, again);
		if (ret || !memcmp(fields, again, sizeof(fields)))
			break;
		if (tries == 5)
			ret = -EIO;
		memcpy(fields, again, sizeof(fields));
	}
	mt6685_rtc_clocks(priv, false);
	if (ret)
		return ret;

	mt6685_rtc_to_tm(fields, tm);
	return 0;
}

static int mt6685_rtc_set_time(struct device *dev, struct rtc_time *tm)
{
	struct mt6685_rtc *priv = dev_get_drvdata(dev);
	int ret;

	guard(mutex)(&priv->lock);

	mt6685_rtc_clocks(priv, true);
	ret = mt6685_rtc_write_tm(priv, RTC_TC_SEC, tm);
	if (!ret)
		ret = mt6685_rtc_commit(priv);
	mt6685_rtc_clocks(priv, false);
	return ret;
}

static int mt6685_rtc_read_alarm(struct device *dev, struct rtc_wkalrm *alarm)
{
	struct mt6685_rtc *priv = dev_get_drvdata(dev);
	u16 fields[FIELDS];
	unsigned int val;
	int ret;

	guard(mutex)(&priv->lock);

	ret = regmap_read(priv->regmap, RTC_IRQ_EN, &val);
	if (!ret)
		ret = mt6685_rtc_read_fields(priv, RTC_AL_SEC, fields);
	if (ret)
		return ret;

	alarm->enabled = !!(val & RTC_IRQ_AL);
	mt6685_rtc_to_tm(fields, &alarm->time);
	return 0;
}

/* with the lock held and the clocks on */
static int mt6685_rtc_alarm_enable(struct mt6685_rtc *priv, bool enable)
{
	int ret;

	ret = regmap_update_bits(priv->regmap, RTC_IRQ_EN, RTC_IRQ_AL, enable ? RTC_IRQ_AL : 0);
	if (ret)
		return ret;

	return mt6685_rtc_commit(priv);
}

static int mt6685_rtc_set_alarm(struct device *dev, struct rtc_wkalrm *alarm)
{
	struct mt6685_rtc *priv = dev_get_drvdata(dev);
	int ret;

	guard(mutex)(&priv->lock);

	mt6685_rtc_clocks(priv, true);
	ret = mt6685_rtc_write_tm(priv, RTC_AL_SEC, &alarm->time);
	if (!ret)
		ret = mt6685_rtc_write16(priv, RTC_AL_MASK, RTC_AL_MASK_DOW);
	if (!ret)
		ret = mt6685_rtc_alarm_enable(priv, alarm->enabled);
	mt6685_rtc_clocks(priv, false);
	return ret;
}

static int mt6685_rtc_alarm_irq_enable(struct device *dev, unsigned int enabled)
{
	struct mt6685_rtc *priv = dev_get_drvdata(dev);
	int ret;

	guard(mutex)(&priv->lock);

	mt6685_rtc_clocks(priv, true);
	ret = mt6685_rtc_alarm_enable(priv, enabled);
	mt6685_rtc_clocks(priv, false);
	return ret;
}

static const struct rtc_class_ops mt6685_rtc_ops = {
	.read_time = mt6685_rtc_read_time,
	.set_time = mt6685_rtc_set_time,
	.read_alarm = mt6685_rtc_read_alarm,
	.set_alarm = mt6685_rtc_set_alarm,
	.alarm_irq_enable = mt6685_rtc_alarm_irq_enable,
};

static irqreturn_t mt6685_rtc_irq(int irq, void *data)
{
	struct mt6685_rtc *priv = data;
	unsigned int status, top;
	int ret;

	scoped_guard(mutex, &priv->lock) {
		mt6685_rtc_clocks(priv, true);
		ret = regmap_read(priv->regmap, RTC_IRQ_STA, &status);
		if (!ret && status & RTC_IRQ_AL) {
			mt6685_rtc_write16(priv, RTC_BBPU,
					   RTC_BBPU_KEY | RTC_BBPU_PWREN | RTC_BBPU_RESET_AL);
			mt6685_rtc_alarm_enable(priv, false);
		}

		/* only after its source is quiet can the chip's own status be cleared */
		if (!regmap_read(priv->regmap, SCK_TOP_INT_STATUS0, &top) && top)
			regmap_write(priv->regmap, SCK_TOP_INT_STATUS0, top);
		mt6685_rtc_clocks(priv, false);
	}

	if (ret || !(status & RTC_IRQ_AL))
		return IRQ_NONE;

	rtc_update_irq(priv->rtc, 1, RTC_IRQF | RTC_AF);
	return IRQ_HANDLED;
}

static int mt6685_rtc_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;
	struct mt6685_rtc *priv;
	int irq, ret;

	priv = devm_kzalloc(dev, sizeof(*priv), GFP_KERNEL);
	if (!priv)
		return -ENOMEM;

	priv->regmap = dev_get_regmap(dev->parent, NULL);
	if (!priv->regmap)
		return -ENODEV;

	ret = devm_mutex_init(dev, &priv->lock);
	if (ret)
		return ret;
	platform_set_drvdata(pdev, priv);

	irq = platform_get_irq(pdev, 0);
	if (irq < 0)
		return irq;

	priv->rtc = devm_rtc_allocate_device(dev);
	if (IS_ERR(priv->rtc))
		return PTR_ERR(priv->rtc);

	priv->rtc->ops = &mt6685_rtc_ops;
	priv->rtc->range_min = mktime64(RTC_YEAR_BASE, 1, 1, 0, 0, 0);
	priv->rtc->range_max = mktime64(RTC_YEAR_BASE + 127, 12, 31, 23, 59, 59);

	ret = devm_request_threaded_irq(dev, irq, NULL, mt6685_rtc_irq, IRQF_ONESHOT,
					dev_name(dev), priv);
	if (ret)
		return ret;

	ret = regmap_set_bits(priv->regmap, SCK_TOP_INT_CON0, SCK_TOP_INT_RTC);
	if (ret)
		return ret;

	ret = devm_device_init_wakeup(dev);
	if (ret)
		return ret;
	ret = devm_pm_set_wake_irq(dev, irq);
	if (ret)
		return ret;

	return devm_rtc_register_device(priv->rtc);
}

static const struct of_device_id mt6685_rtc_of_match[] = {
	{ .compatible = "mediatek,mt6685-rtc" },
	{ }
};
MODULE_DEVICE_TABLE(of, mt6685_rtc_of_match);

static struct platform_driver mt6685_rtc_driver = {
	.probe = mt6685_rtc_probe,
	.driver = {
		.name = "rtc-mt6685",
		.of_match_table = mt6685_rtc_of_match,
	},
};
module_platform_driver(mt6685_rtc_driver);

MODULE_DESCRIPTION("Real-time clock of the MediaTek MT6685 clock chip");
MODULE_LICENSE("GPL");
