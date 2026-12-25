// SPDX-License-Identifier: GPL-2.0-only
/*
 * MediaTek MT6375 fuel gauge (CMF Phone 1 / Tetris).
 *
 * A cell of the MT6375 core (mainline/drivers/mfd/mt6375.c). The hardware part follows the
 * vendor drivers/power/nt_supply/mt6375-gauge.c: the gauge's ADC measures the current over
 * the sense resistor (signed 16 bit, 610.352 uA per LSB at 20 mOhm) and integrates it into a
 * coulomb counter ("CAR", signed 32 bit, 0.085 uAh per LSB). Both are read under the gauge's
 * latch. The battery voltage comes from the charger ADC (io-channel "vbat").
 *
 * The state of charge is our own, much simpler than the vendor's GM3.0 algorithm
 * (mtk_battery_algo.c): coulomb counting between anchors.
 *
 * - At probe the charge is estimated from the open-circuit voltage: VBAT corrected by the
 *   current times the battery's internal resistance, looked up in the battery's OCV table.
 * - Every poll the charge moves with the coulomb counter.
 * - At rest (|I| < 50 mA for 30 min) the voltage is close to the OCV again; a quarter of
 *   the difference to the OCV estimate is taken over, so errors fade without jumps.
 * - End of charge (VBAT >= CV - 90 mV, current between -50 and 150 mA for 3 min) anchors at
 *   100 %; VBAT below voltage-min-design for 30 s anchors at 1 %. An error in the estimate
 *   can't stay for good (the lesson from the vendor kernel, patch 0005).
 * - Between an anchor and the next full anchor the counted charge gives the real capacity;
 *   it is learnt within 70..110 % of the design capacity.
 *
 * Left out: the vendor's temperature-dependent profiles, ZCV/NAG interrupts, the battery
 * cycle counter, and the battery temperature (it needs the HK auxadc, no driver yet).
 */

#include <linux/bits.h>
#include <linux/delay.h>
#include <linux/devm-helpers.h>
#include <linux/iio/consumer.h>
#include <linux/kernel.h>
#include <linux/math64.h>
#include <linux/minmax.h>
#include <linux/mod_devicetable.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/platform_device.h>
#include <linux/power_supply.h>
#include <linux/property.h>
#include <linux/regmap.h>
#include <linux/version.h>
#include <linux/workqueue.h>

#define MT6375_REG_FGADC_CON2	0x26F
#define MT6375_LATCHDATA_ST	BIT(7)
#define MT6375_REG_FGADC_CON3	0x270
#define MT6375_SW_CLEAR		BIT(3)
#define MT6375_SW_READ_PRE	BIT(0)
#define MT6375_REG_FGADC_CAR	0x278	/* 4 bytes, little endian */
#define MT6375_REG_FGADC_CUR	0x2E7	/* 2 bytes, little endian */

#define MT6375_CUR_NA_PER_LSB	610352	/* 20 mOhm sense resistor */
#define MT6375_CAR_PUAH_PER_LSB	85000	/* pico-Ah: 0.085 uAh */

#define POLL_MS			10000
#define REST_UA			50000
#define REST_POLLS		(30 * 60 * 1000 / POLL_MS)
#define FULL_POLLS		(3 * 60 * 1000 / POLL_MS)
#define EMPTY_POLLS		(30 * 1000 / POLL_MS)
#define FULL_BELOW_CV_UV	90000
#define FULL_MAX_UA		150000
#define FULL_MIN_UA		(-50000)
#define DEFAULT_RBAT_UOHM	150000

struct mt6375_gauge {
	struct device *dev;
	struct regmap *regmap;
	struct iio_channel *vbat;
	struct iio_channel *baton;
	struct power_supply *psy;
	struct power_supply_battery_info *info;
	struct delayed_work work;
	/* the charge state below, shared by the poll and property reads */
	struct mutex lock;

	s64 full_uah;		/* capacity: design, or learnt */
	s64 charge_uah;		/* remaining charge */
	s64 car_uah;		/* coulomb counter at the last poll */
	int rest_polls, full_polls, empty_polls;
	bool full;		/* anchored full and not discharged since */
	bool charging;
	bool ready;		/* the battery data and the first estimate are there */
	/* the last anchor, for learning the capacity */
	bool anchored;
	s64 anchor_car_uah;
	s64 anchor_charge_uah;
	int capacity;		/* last reported, to notify on change */
};

/* Latch the gauge's counters, read them, release the latch (as the vendor does) */
static int mt6375_gauge_read(struct mt6375_gauge *g, unsigned int reg, void *buf, size_t len)
{
	unsigned int st;
	int ret, ret2;

	ret = regmap_update_bits(g->regmap, MT6375_REG_FGADC_CON3,
				 MT6375_SW_READ_PRE | MT6375_SW_CLEAR, MT6375_SW_READ_PRE);
	if (ret)
		return ret;
	ret = regmap_read_poll_timeout(g->regmap, MT6375_REG_FGADC_CON2, st,
				       st & MT6375_LATCHDATA_ST, 50, 1000);
	if (!ret)
		ret = regmap_raw_read(g->regmap, reg, buf, len);

	ret2 = regmap_update_bits(g->regmap, MT6375_REG_FGADC_CON3,
				  MT6375_SW_READ_PRE | MT6375_SW_CLEAR, MT6375_SW_CLEAR);
	if (!ret2)
		ret2 = regmap_read_poll_timeout(g->regmap, MT6375_REG_FGADC_CON2, st,
						!(st & MT6375_LATCHDATA_ST), 50, 1000);
	regmap_update_bits(g->regmap, MT6375_REG_FGADC_CON3, MT6375_SW_CLEAR, 0);
	return ret ? ret : ret2;
}

static int mt6375_gauge_current(struct mt6375_gauge *g, int *ua)
{
	__le16 raw;
	int ret = mt6375_gauge_read(g, MT6375_REG_FGADC_CUR, &raw, sizeof(raw));

	if (ret)
		return ret;
	*ua = div_s64((s64)(s16)le16_to_cpu(raw) * MT6375_CUR_NA_PER_LSB, 1000);
	return 0;
}

static int mt6375_gauge_car(struct mt6375_gauge *g, s64 *uah)
{
	__le32 raw;
	int ret = mt6375_gauge_read(g, MT6375_REG_FGADC_CAR, &raw, sizeof(raw));

	if (ret)
		return ret;
	*uah = div_s64((s64)(s32)le32_to_cpu(raw) * MT6375_CAR_PUAH_PER_LSB, 1000000);
	return 0;
}

static int mt6375_gauge_vbat(struct mt6375_gauge *g, int *uv)
{
	int mv, ret = iio_read_channel_processed(g->vbat, &mv);

	if (ret < 0)
		return ret;
	*uv = mv * 1000;
	return 0;
}


/*
 * Battery NTC thermistor conversion from vendor mtk_battery_table.h (BAT_NTC_10 = 1)
 * and mt6878_battery_prop.dtsi: 10 kOhm NTC at 25 C with 24 kOhm pull-up to 1840 mV.
 */
#define MT6375_RBAT_PULL_UP_R		24000
#define MT6375_RBAT_PULL_UP_MV		1840

static const struct {
	int temp_c;
	int res_ohm;
} mt6375_ntc_table[] = {
	{ -40, 195652 }, { -35, 148171 }, { -30, 113347 }, { -25,  87559 },
	{ -20,  68237 }, { -15,  53650 }, { -10,  42506 }, {  -5,  33892 },
	{   0,  27219 }, {   5,  22021 }, {  10,  17926 }, {  15,  14674 },
	{  20,  12081 }, {  25,  10000 }, {  30,   8315 }, {  35,   6948 },
	{  40,   5834 }, {  45,   4917 }, {  50,   4161 }, {  55,   3535 },
	{  60,   3014 }, {  65,   2586 }, {  70,   2227 }, {  75,   1924 },
};

static int mt6375_gauge_temp(struct mt6375_gauge *g, int *temp_decideg)
{
	int mv, delta_mv, res, i, ret;

	if (!g->baton)
		return -ENODATA;

	ret = iio_read_channel_processed(g->baton, &mv);
	if (ret < 0)
		return ret;
	if (mv < 0)
		mv = 0;

	delta_mv = MT6375_RBAT_PULL_UP_MV - mv;
	if (delta_mv <= 0)
		delta_mv = 1;
	res = (int)div_s64((s64)MT6375_RBAT_PULL_UP_R * mv, delta_mv);

	if (res >= mt6375_ntc_table[0].res_ohm) {
		*temp_decideg = mt6375_ntc_table[0].temp_c * 10;
		return 0;
	}
	if (res <= mt6375_ntc_table[ARRAY_SIZE(mt6375_ntc_table) - 1].res_ohm) {
		*temp_decideg = mt6375_ntc_table[ARRAY_SIZE(mt6375_ntc_table) - 1].temp_c * 10;
		return 0;
	}

	for (i = 1; i < ARRAY_SIZE(mt6375_ntc_table); i++) {
		if (res >= mt6375_ntc_table[i].res_ohm) {
			int r1 = mt6375_ntc_table[i - 1].res_ohm;
			int r2 = mt6375_ntc_table[i].res_ohm;
			int t1 = mt6375_ntc_table[i - 1].temp_c * 10;
			int t2 = mt6375_ntc_table[i].temp_c * 10;

			*temp_decideg = t1 + (r1 - res) * (t2 - t1) / (r1 - r2);
			return 0;
		}
	}

	return -ERANGE;
}

static int mt6375_gauge_ocv_charge(struct mt6375_gauge *g, int vbat_uv, int ua, s64 *uah)
{
	int rbat = g->info->factory_internal_resistance_uohm > 0 ?
		   g->info->factory_internal_resistance_uohm : DEFAULT_RBAT_UOHM;
	/* the current is positive while charging: the terminal voltage is above the OCV */
	int ocv = vbat_uv - (int)div_s64((s64)ua * rbat, 1000000);
	int pct = power_supply_batinfo_ocv2cap(g->info, ocv, 25);

	if (pct < 0)
		return pct;
	*uah = div_s64(g->full_uah * pct, 100);
	return 0;
}

static int mt6375_gauge_capacity(struct mt6375_gauge *g)
{
	int pct = (int)div64_s64(g->charge_uah * 100 + g->full_uah / 2, g->full_uah);

	/* while charging, 100 % only once the charger has finished */
	if (g->charging && !g->full)
		pct = min(pct, 99);
	return clamp(pct, 0, 100);
}

static void mt6375_gauge_anchor(struct mt6375_gauge *g, s64 charge_uah, bool learn)
{
	/* the charge counted since the last anchor tells the real capacity */
	if (learn && g->anchored) {
		s64 counted = g->car_uah - g->anchor_car_uah;
		s64 span = g->full_uah - g->anchor_charge_uah;

		/* only from a long enough charge: at least half the capacity */
		if (counted > 0 && span > g->full_uah / 2) {
			s64 design = g->info->charge_full_design_uah;
			s64 learnt = div64_s64(counted * g->full_uah, span);

			learnt = clamp_t(s64, learnt, design * 7 / 10, design * 11 / 10);
			dev_info(g->dev, "capacity learnt: %lld mAh\n", div_s64(learnt, 1000));
			g->full_uah = learnt;
			charge_uah = learnt;
		}
	}
	g->charge_uah = clamp_t(s64, charge_uah, 0, g->full_uah);
	g->anchored = true;
	g->anchor_car_uah = g->car_uah;
	g->anchor_charge_uah = g->charge_uah;
}

static void mt6375_gauge_poll(struct work_struct *work)
{
	struct mt6375_gauge *g = container_of(work, struct mt6375_gauge, work.work);
	int ua, uv, cv, cap;
	s64 car;

	if (mt6375_gauge_current(g, &ua) || mt6375_gauge_car(g, &car) ||
	    mt6375_gauge_vbat(g, &uv)) {
		dev_warn_ratelimited(g->dev, "cannot read the gauge\n");
		goto out;
	}

	mutex_lock(&g->lock);
	g->charge_uah = clamp_t(s64, g->charge_uah + car - g->car_uah, 0, g->full_uah);
	g->car_uah = car;
	if (ua < -REST_UA)
		g->full = false;
	g->charging = ua > REST_UA / 2;

	/* at rest: pull a quarter of the way towards the OCV estimate */
	g->rest_polls = abs(ua) < REST_UA ? g->rest_polls + 1 : 0;
	if (g->rest_polls >= REST_POLLS) {
		s64 ocv_uah;

		g->rest_polls = 0;
		if (!g->full && !mt6375_gauge_ocv_charge(g, uv, ua, &ocv_uah))
			mt6375_gauge_anchor(g, g->charge_uah + (ocv_uah - g->charge_uah) / 4,
					    false);
	}

	/* end of charge */
	cv = g->info->constant_charge_voltage_max_uv > 0 ?
	     g->info->constant_charge_voltage_max_uv : 4400000 + FULL_BELOW_CV_UV;
	if (uv >= cv - FULL_BELOW_CV_UV && ua > FULL_MIN_UA && ua < FULL_MAX_UA)
		g->full_polls++;
	else
		g->full_polls = 0;
	if (g->full_polls == FULL_POLLS) {
		mt6375_gauge_anchor(g, g->full_uah, true);
		g->full = true;
	}

	/* empty, whatever the count says */
	if (g->info->voltage_min_design_uv > 0 && uv < g->info->voltage_min_design_uv)
		g->empty_polls++;
	else
		g->empty_polls = 0;
	if (g->empty_polls == EMPTY_POLLS && g->charge_uah > g->full_uah / 100)
		mt6375_gauge_anchor(g, g->full_uah / 100, false);

	cap = mt6375_gauge_capacity(g);
	mutex_unlock(&g->lock);
	if (cap != g->capacity) {
		g->capacity = cap;
		power_supply_changed(g->psy);
	}
out:
	queue_delayed_work(system_freezable_wq, &g->work, msecs_to_jiffies(POLL_MS));
}

static const enum power_supply_property mt6375_gauge_props[] = {
	POWER_SUPPLY_PROP_STATUS,
	POWER_SUPPLY_PROP_PRESENT,
	POWER_SUPPLY_PROP_TECHNOLOGY,
	POWER_SUPPLY_PROP_VOLTAGE_NOW,
	POWER_SUPPLY_PROP_CURRENT_NOW,
	POWER_SUPPLY_PROP_TEMP,
	POWER_SUPPLY_PROP_CAPACITY,
	POWER_SUPPLY_PROP_CHARGE_NOW,
	POWER_SUPPLY_PROP_CHARGE_FULL,
	POWER_SUPPLY_PROP_CHARGE_FULL_DESIGN,
	POWER_SUPPLY_PROP_CHARGE_COUNTER,
	POWER_SUPPLY_PROP_SCOPE,
};

static int mt6375_gauge_get(struct power_supply *psy, enum power_supply_property psp,
			    union power_supply_propval *val)
{
	struct mt6375_gauge *g = power_supply_get_drvdata(psy);
	int ret = 0, ua;

	if (!READ_ONCE(g->ready))
		return -ENODATA;

	switch (psp) {
	case POWER_SUPPLY_PROP_STATUS:
		ret = mt6375_gauge_current(g, &ua);
		if (ret)
			break;
		if (g->full)
			val->intval = POWER_SUPPLY_STATUS_FULL;
		else if (ua > REST_UA / 2)
			val->intval = POWER_SUPPLY_STATUS_CHARGING;
		else if (ua < -REST_UA / 2)
			val->intval = POWER_SUPPLY_STATUS_DISCHARGING;
		else
			val->intval = POWER_SUPPLY_STATUS_NOT_CHARGING;
		break;
	case POWER_SUPPLY_PROP_PRESENT:
		val->intval = 1;
		break;
	case POWER_SUPPLY_PROP_TECHNOLOGY:
		val->intval = POWER_SUPPLY_TECHNOLOGY_LION;
		break;
	case POWER_SUPPLY_PROP_VOLTAGE_NOW:
		ret = mt6375_gauge_vbat(g, &val->intval);
		break;
	case POWER_SUPPLY_PROP_CURRENT_NOW:
		ret = mt6375_gauge_current(g, &val->intval);
		break;
	case POWER_SUPPLY_PROP_TEMP:
		ret = mt6375_gauge_temp(g, &val->intval);
		break;
	case POWER_SUPPLY_PROP_CAPACITY:
		mutex_lock(&g->lock);
		val->intval = mt6375_gauge_capacity(g);
		mutex_unlock(&g->lock);
		break;
	case POWER_SUPPLY_PROP_CHARGE_NOW:
		mutex_lock(&g->lock);
		val->intval = (int)g->charge_uah;
		mutex_unlock(&g->lock);
		break;
	case POWER_SUPPLY_PROP_CHARGE_FULL:
		mutex_lock(&g->lock);
		val->intval = (int)g->full_uah;
		mutex_unlock(&g->lock);
		break;
	case POWER_SUPPLY_PROP_CHARGE_FULL_DESIGN:
		val->intval = g->info->charge_full_design_uah;
		break;
	case POWER_SUPPLY_PROP_CHARGE_COUNTER: {
		s64 car;

		ret = mt6375_gauge_car(g, &car);
		val->intval = (int)car;
		break;
	}
	case POWER_SUPPLY_PROP_SCOPE:
		val->intval = POWER_SUPPLY_SCOPE_SYSTEM;
		break;
	default:
		ret = -EINVAL;
	}
	return ret;
}

static const struct power_supply_desc mt6375_gauge_desc = {
	.name = "mt6375-battery",
	.type = POWER_SUPPLY_TYPE_BATTERY,
	.properties = mt6375_gauge_props,
	.num_properties = ARRAY_SIZE(mt6375_gauge_props),
	.get_property = mt6375_gauge_get,
};

static int mt6375_gauge_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;
	struct power_supply_config cfg = {};
	struct mt6375_gauge *g;
	int ret, ua, uv;
	s64 charge;

	g = devm_kzalloc(dev, sizeof(*g), GFP_KERNEL);
	if (!g)
		return -ENOMEM;
	g->dev = dev;
	mutex_init(&g->lock);

	g->regmap = dev_get_regmap(dev->parent, NULL);
	if (!g->regmap)
		return dev_err_probe(dev, -ENODEV, "no regmap from the MT6375 core\n");

	g->vbat = devm_iio_channel_get(dev, "vbat");
	if (IS_ERR(g->vbat))
		return dev_err_probe(dev, PTR_ERR(g->vbat), "no vbat channel\n");

	g->baton = devm_iio_channel_get(dev, "baton");
	if (IS_ERR(g->baton)) {
		ret = PTR_ERR(g->baton);
		if (ret == -EPROBE_DEFER)
			return ret;
		g->baton = NULL;
	}

	cfg.drv_data = g;
	cfg.fwnode = dev_fwnode(dev);
	g->psy = devm_power_supply_register(dev, &mt6375_gauge_desc, &cfg);
	if (IS_ERR(g->psy))
		return dev_err_probe(dev, PTR_ERR(g->psy), "cannot register the battery\n");

	ret = power_supply_get_battery_info(g->psy, &g->info);
	if (ret)
		return dev_err_probe(dev, ret, "no monitored-battery\n");
	if (g->info->charge_full_design_uah <= 0 || !g->info->ocv_table_size[0])
		return dev_err_probe(dev, -EINVAL,
				     "the battery needs charge-full-design and an OCV table\n");
	g->full_uah = g->info->charge_full_design_uah;

	ret = mt6375_gauge_current(g, &ua);
	if (!ret)
		ret = mt6375_gauge_car(g, &g->car_uah);
	if (!ret)
		ret = mt6375_gauge_vbat(g, &uv);
	if (!ret)
		ret = mt6375_gauge_ocv_charge(g, uv, ua, &charge);
	if (ret)
		return dev_err_probe(dev, ret, "cannot read the gauge\n");
	g->charging = ua > REST_UA / 2;
	mt6375_gauge_anchor(g, charge, false);
	g->capacity = mt6375_gauge_capacity(g);
	WRITE_ONCE(g->ready, true);
	dev_info(dev, "%d mV, %d mA: %d %% of %lld mAh\n", uv / 1000, ua / 1000, g->capacity,
		 div_s64(g->full_uah, 1000));

	ret = devm_delayed_work_autocancel(dev, &g->work, mt6375_gauge_poll);
	if (ret)
		return ret;
	queue_delayed_work(system_freezable_wq, &g->work, msecs_to_jiffies(POLL_MS));
	return 0;
}

static const struct of_device_id mt6375_gauge_of_match[] = {
	{ .compatible = "mediatek,mt6375-gauge" },
	{ }
};
MODULE_DEVICE_TABLE(of, mt6375_gauge_of_match);

static struct platform_driver mt6375_gauge_driver = {
	.driver = {
		.name = "mt6375-gauge",
		.of_match_table = mt6375_gauge_of_match,
	},
	.probe = mt6375_gauge_probe,
};
module_platform_driver(mt6375_gauge_driver);

MODULE_DESCRIPTION("MediaTek MT6375 fuel gauge");
#if LINUX_VERSION_CODE >= KERNEL_VERSION(6, 13, 0)
MODULE_IMPORT_NS("IIO_CONSUMER");
#endif
MODULE_LICENSE("GPL");
