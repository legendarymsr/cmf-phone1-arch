// SPDX-License-Identifier: GPL-2.0-only
/*
 * Southchip SC8541 2:1 / 4:1 switched-capacitor charge pump (CMF Phone 1 / Tetris).
 *
 * Mainline-style port of the vendor drivers/power/supply/sc8541_charger.c.
 * Sits on I2C11 at 0x6a with interrupt on GPIO 12. Exposes live ADC telemetry
 * (VBUS, IBUS, die temperature) and hardware protection thresholds through the
 * power_supply class.
 *
 * Safety: the charge pump stays disabled (CHG_EN = 0) at probe, thermal shutdown
 * (TSHUT) is kept enabled, and conservative hardware OVP/OCP defaults are applied
 * (VBAT OVP 4.60 V, VBUS OVP 8.90 V, IBUS OCP 3.00 A, IBAT OCP 6.00 A, TDIE alarm
 * 80 C). Enabling switching via POWER_SUPPLY_PROP_ONLINE is rejected if VBUS is out
 * of range or die temperature is >= 80 C.
 */

#include <linux/bits.h>
#include <linux/delay.h>
#include <linux/i2c.h>
#include <linux/interrupt.h>
#include <linux/kernel.h>
#include <linux/mod_devicetable.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/of.h>
#include <linux/power_supply.h>
#include <linux/regmap.h>
#include <linux/version.h>

#define SC8541_DEVICE_ID		0x41
#define SC8541_REG_INT_FLAG0		0x18
#define SC8541_NUM_INT_FLAGS		5
#define SC8541_REG_ADC_BASE		0x25
#define SC8541_REG_MAX			0x42

#define SC8541_VBAT_OVP_MIN_MV		3840
#define SC8541_VBAT_OVP_MAX_MV		5110
#define SC8541_VBAT_OVP_STEP_MV		10

#define SC8541_IBAT_OCP_MIN_MA		0
#define SC8541_IBAT_OCP_MAX_MA		12700
#define SC8541_IBAT_OCP_STEP_MA		100

#define SC8541_VBUS_OVP_MIN_MV		7000
#define SC8541_VBUS_OVP_MAX_MV		13350
#define SC8541_VBUS_OVP_STEP_MV		50

#define SC8541_IBUS_OCP_MIN_MA		1000
#define SC8541_IBUS_OCP_MAX_MA		8000
#define SC8541_IBUS_OCP_STEP_MA		250

/* Conservative safety defaults (tighter than vendor DTS where applicable) */
#define SC8541_SAFE_VBAT_OVP_MV		4600
#define SC8541_SAFE_IBAT_OCP_MA		6000
#define SC8541_SAFE_VBUS_OVP_MV		8900
#define SC8541_SAFE_IBUS_OCP_MA		3000
#define SC8541_SAFE_TDIE_MAX_DECIDEG	800	/* 80.0 C */

enum sc8541_adc_ch {
	SC8541_ADC_IBUS = 0,
	SC8541_ADC_VBUS,
	SC8541_ADC_VAC1,
	SC8541_ADC_VAC2,
	SC8541_ADC_VOUT,
	SC8541_ADC_VBAT,
	SC8541_ADC_IBAT,
	SC8541_ADC_TSBUS,
	SC8541_ADC_TSBAT,
	SC8541_ADC_TDIE,
	SC8541_ADC_MAX,
};

static const int sc8541_adc_mul[SC8541_ADC_MAX] = {
	[SC8541_ADC_IBUS]	= 25,
	[SC8541_ADC_VBUS]	= 375,
	[SC8541_ADC_VAC1]	= 5,
	[SC8541_ADC_VAC2]	= 5,
	[SC8541_ADC_VOUT]	= 125,
	[SC8541_ADC_VBAT]	= 125,
	[SC8541_ADC_IBAT]	= 3125,
	[SC8541_ADC_TSBUS]	= 9766,
	[SC8541_ADC_TSBAT]	= 9766,
	[SC8541_ADC_TDIE]	= 5,
};

static const int sc8541_adc_div[SC8541_ADC_MAX] = {
	[SC8541_ADC_IBUS]	= 10,
	[SC8541_ADC_VBUS]	= 100,
	[SC8541_ADC_VAC1]	= 1,
	[SC8541_ADC_VAC2]	= 1,
	[SC8541_ADC_VOUT]	= 100,
	[SC8541_ADC_VBAT]	= 100,
	[SC8541_ADC_IBAT]	= 1000,
	[SC8541_ADC_TSBUS]	= 100000,
	[SC8541_ADC_TSBAT]	= 100000,
	[SC8541_ADC_TDIE]	= 10,
};

enum sc8541_field {
	F_VBAT_OVP_DIS, F_VBAT_OVP,
	F_VBAT_OVP_ALM_DIS, F_VBAT_OVP_ALM,
	F_IBAT_OCP_DIS, F_IBAT_OCP,
	F_IBAT_OCP_ALM_DIS, F_IBAT_OCP_ALM,
	F_IBUS_UCP_DIS, F_VBUS_IN_RANGE_DIS,
	F_VBUS_PD_EN, F_VBUS_OVP,
	F_VBUS_OVP_ALM_DIS, F_VBUS_OVP_ALM,
	F_IBUS_OCP_DIS, F_IBUS_OCP,
	F_TSHUT_DIS, F_TSBUS_FLT_DIS, F_TSBAT_FLT_DIS,
	F_TDIE_ALM,
	F_VAC1_OVP, F_VAC2_OVP, F_VAC1_PD_EN, F_VAC2_PD_EN,
	F_REG_RST, F_OTG_EN, F_CHG_EN, F_MODE,
	F_FSW_SET, F_WD_TIMEOUT, F_WD_TIMEOUT_DIS,
	F_SET_IBAT_SNS_RES, F_SS_TIMEOUT, F_IBUS_UCP_FALL_DG,
	F_VOUT_OVP_DIS, F_VOUT_OVP,
	F_CP_SWITCHING_STAT, F_VBUS_ERRORHI_STAT, F_VBUS_ERRORLO_STAT,
	F_DEVICE_ID,
	F_ADC_EN, F_ADC_RATE,
	F_PMID2OUT_UVP, F_PMID2OUT_OVP,
	F_MAX,
};

static const struct reg_field sc8541_fields[F_MAX] = {
	[F_VBAT_OVP_DIS]	= REG_FIELD(0x00, 7, 7),
	[F_VBAT_OVP]		= REG_FIELD(0x00, 0, 6),
	[F_VBAT_OVP_ALM_DIS]	= REG_FIELD(0x01, 7, 7),
	[F_VBAT_OVP_ALM]	= REG_FIELD(0x01, 0, 6),
	[F_IBAT_OCP_DIS]	= REG_FIELD(0x02, 7, 7),
	[F_IBAT_OCP]		= REG_FIELD(0x02, 0, 6),
	[F_IBAT_OCP_ALM_DIS]	= REG_FIELD(0x03, 7, 7),
	[F_IBAT_OCP_ALM]	= REG_FIELD(0x03, 0, 6),
	[F_IBUS_UCP_DIS]	= REG_FIELD(0x05, 7, 7),
	[F_VBUS_IN_RANGE_DIS]	= REG_FIELD(0x05, 2, 2),
	[F_VBUS_PD_EN]		= REG_FIELD(0x06, 7, 7),
	[F_VBUS_OVP]		= REG_FIELD(0x06, 0, 6),
	[F_VBUS_OVP_ALM_DIS]	= REG_FIELD(0x07, 7, 7),
	[F_VBUS_OVP_ALM]	= REG_FIELD(0x07, 0, 6),
	[F_IBUS_OCP_DIS]	= REG_FIELD(0x08, 7, 7),
	[F_IBUS_OCP]		= REG_FIELD(0x08, 0, 4),
	[F_TSHUT_DIS]		= REG_FIELD(0x0A, 7, 7),
	[F_TSBUS_FLT_DIS]	= REG_FIELD(0x0A, 3, 3),
	[F_TSBAT_FLT_DIS]	= REG_FIELD(0x0A, 2, 2),
	[F_TDIE_ALM]		= REG_FIELD(0x0B, 0, 7),
	[F_VAC1_OVP]		= REG_FIELD(0x0E, 5, 7),
	[F_VAC2_OVP]		= REG_FIELD(0x0E, 2, 4),
	[F_VAC1_PD_EN]		= REG_FIELD(0x0E, 1, 1),
	[F_VAC2_PD_EN]		= REG_FIELD(0x0E, 0, 0),
	[F_REG_RST]		= REG_FIELD(0x0F, 7, 7),
	[F_OTG_EN]		= REG_FIELD(0x0F, 5, 5),
	[F_CHG_EN]		= REG_FIELD(0x0F, 4, 4),
	[F_MODE]		= REG_FIELD(0x0F, 3, 3),
	[F_FSW_SET]		= REG_FIELD(0x10, 5, 7),
	[F_WD_TIMEOUT]		= REG_FIELD(0x10, 3, 4),
	[F_WD_TIMEOUT_DIS]	= REG_FIELD(0x10, 2, 2),
	[F_SET_IBAT_SNS_RES]	= REG_FIELD(0x11, 7, 7),
	[F_SS_TIMEOUT]		= REG_FIELD(0x11, 4, 6),
	[F_IBUS_UCP_FALL_DG]	= REG_FIELD(0x11, 2, 3),
	[F_VOUT_OVP_DIS]	= REG_FIELD(0x12, 7, 7),
	[F_VOUT_OVP]		= REG_FIELD(0x12, 5, 6),
	[F_CP_SWITCHING_STAT]	= REG_FIELD(0x17, 6, 6),
	[F_VBUS_ERRORHI_STAT]	= REG_FIELD(0x17, 4, 4),
	[F_VBUS_ERRORLO_STAT]	= REG_FIELD(0x17, 3, 3),
	[F_DEVICE_ID]		= REG_FIELD(0x22, 0, 7),
	[F_ADC_EN]		= REG_FIELD(0x23, 7, 7),
	[F_ADC_RATE]		= REG_FIELD(0x23, 6, 6),
	[F_PMID2OUT_UVP]	= REG_FIELD(0x42, 5, 7),
	[F_PMID2OUT_OVP]	= REG_FIELD(0x42, 2, 4),
};

static const struct regmap_config sc8541_regmap_config = {
	.reg_bits = 8,
	.val_bits = 8,
	.max_register = SC8541_REG_MAX,
};

struct sc8541 {
	struct device *dev;
	struct regmap *regmap;
	struct regmap_field *fields[F_MAX];
	struct power_supply *psy;
	struct mutex lock;
};

static int sc8541_read_adc(struct sc8541 *sc, enum sc8541_adc_ch ch, int *val)
{
	__be16 raw;
	int ret;

	if (ch >= SC8541_ADC_MAX)
		return -EINVAL;

	ret = regmap_raw_read(sc->regmap, SC8541_REG_ADC_BASE + (ch * 2), &raw, sizeof(raw));
	if (ret)
		return ret;

	*val = (int)be16_to_cpu(raw) * sc8541_adc_mul[ch] / sc8541_adc_div[ch];
	return 0;
}

static int sc8541_read_die_temp_decideg(struct sc8541 *sc, int *decideg)
{
	__be16 raw;
	int ret;

	ret = regmap_raw_read(sc->regmap, SC8541_REG_ADC_BASE + (SC8541_ADC_TDIE * 2),
			      &raw, sizeof(raw));
	if (ret)
		return ret;

	/* 0.5 C per LSB -> 5 tenths of a degree C per LSB */
	*decideg = (int)be16_to_cpu(raw) * 5;
	return 0;
}

static int sc8541_set_enable(struct sc8541 *sc, bool enable)
{
	unsigned int err_hi, err_lo;
	int tdie, ret;

	mutex_lock(&sc->lock);
	if (!enable) {
		ret = regmap_field_write(sc->fields[F_CHG_EN], 0);
		mutex_unlock(&sc->lock);
		return ret;
	}

	ret = regmap_field_read(sc->fields[F_VBUS_ERRORHI_STAT], &err_hi);
	if (!ret)
		ret = regmap_field_read(sc->fields[F_VBUS_ERRORLO_STAT], &err_lo);
	if (!ret)
		ret = sc8541_read_die_temp_decideg(sc, &tdie);
	if (ret) {
		mutex_unlock(&sc->lock);
		return ret;
	}

	if (err_hi || err_lo) {
		dev_warn(sc->dev, "refusing to enable CP: VBUS out of range (hi=%u lo=%u)\n",
			 err_hi, err_lo);
		mutex_unlock(&sc->lock);
		return -EINVAL;
	}
	if (tdie >= SC8541_SAFE_TDIE_MAX_DECIDEG) {
		dev_warn(sc->dev, "refusing to enable CP: die temperature %d.%d C\n",
			 tdie / 10, abs(tdie % 10));
		mutex_unlock(&sc->lock);
		return -EOVERFLOW;
	}

	ret = regmap_field_write(sc->fields[F_CHG_EN], 1);
	mutex_unlock(&sc->lock);
	return ret;
}

static int sc8541_get_property(struct power_supply *psy, enum power_supply_property psp,
			       union power_supply_propval *val)
{
	struct sc8541 *sc = power_supply_get_drvdata(psy);
	unsigned int regval;
	int v, ret;

	switch (psp) {
	case POWER_SUPPLY_PROP_ONLINE:
		ret = regmap_field_read(sc->fields[F_CP_SWITCHING_STAT], &regval);
		if (ret)
			return ret;
		val->intval = regval ? 1 : 0;
		return 0;
	case POWER_SUPPLY_PROP_STATUS:
		ret = regmap_field_read(sc->fields[F_CP_SWITCHING_STAT], &regval);
		if (ret)
			return ret;
		val->intval = regval ? POWER_SUPPLY_STATUS_CHARGING :
				       POWER_SUPPLY_STATUS_NOT_CHARGING;
		return 0;
	case POWER_SUPPLY_PROP_VOLTAGE_NOW:
		ret = sc8541_read_adc(sc, SC8541_ADC_VBUS, &v);
		if (ret)
			return ret;
		val->intval = v * 1000;
		return 0;
	case POWER_SUPPLY_PROP_CURRENT_NOW:
		ret = sc8541_read_adc(sc, SC8541_ADC_IBUS, &v);
		if (ret)
			return ret;
		val->intval = v * 1000;
		return 0;
	case POWER_SUPPLY_PROP_TEMP:
		return sc8541_read_die_temp_decideg(sc, &val->intval);
	case POWER_SUPPLY_PROP_INPUT_VOLTAGE_LIMIT:
		ret = regmap_field_read(sc->fields[F_VBUS_OVP], &regval);
		if (ret)
			return ret;
		val->intval = (SC8541_VBUS_OVP_MIN_MV + regval * SC8541_VBUS_OVP_STEP_MV) * 1000;
		return 0;
	case POWER_SUPPLY_PROP_INPUT_CURRENT_LIMIT:
		ret = regmap_field_read(sc->fields[F_IBUS_OCP], &regval);
		if (ret)
			return ret;
		val->intval = (SC8541_IBUS_OCP_MIN_MA + regval * SC8541_IBUS_OCP_STEP_MA) * 1000;
		return 0;
	case POWER_SUPPLY_PROP_CONSTANT_CHARGE_VOLTAGE_MAX:
		ret = regmap_field_read(sc->fields[F_VBAT_OVP], &regval);
		if (ret)
			return ret;
		val->intval = (SC8541_VBAT_OVP_MIN_MV + regval * SC8541_VBAT_OVP_STEP_MV) * 1000;
		return 0;
	case POWER_SUPPLY_PROP_CONSTANT_CHARGE_CURRENT_MAX:
		ret = regmap_field_read(sc->fields[F_IBAT_OCP], &regval);
		if (ret)
			return ret;
		val->intval = (SC8541_IBAT_OCP_MIN_MA + regval * SC8541_IBAT_OCP_STEP_MA) * 1000;
		return 0;
	default:
		return -EINVAL;
	}
}

static int sc8541_set_property(struct power_supply *psy, enum power_supply_property psp,
			       const union power_supply_propval *val)
{
	struct sc8541 *sc = power_supply_get_drvdata(psy);

	if (psp == POWER_SUPPLY_PROP_ONLINE)
		return sc8541_set_enable(sc, val->intval != 0);
	return -EINVAL;
}

static int sc8541_property_is_writeable(struct power_supply *psy, enum power_supply_property psp)
{
	return psp == POWER_SUPPLY_PROP_ONLINE;
}

static const enum power_supply_property sc8541_props[] = {
	POWER_SUPPLY_PROP_ONLINE,
	POWER_SUPPLY_PROP_STATUS,
	POWER_SUPPLY_PROP_VOLTAGE_NOW,
	POWER_SUPPLY_PROP_CURRENT_NOW,
	POWER_SUPPLY_PROP_TEMP,
	POWER_SUPPLY_PROP_INPUT_VOLTAGE_LIMIT,
	POWER_SUPPLY_PROP_INPUT_CURRENT_LIMIT,
	POWER_SUPPLY_PROP_CONSTANT_CHARGE_VOLTAGE_MAX,
	POWER_SUPPLY_PROP_CONSTANT_CHARGE_CURRENT_MAX,
};

static const struct power_supply_desc sc8541_psy_desc = {
	.name = "sc8541-cp",
	.type = POWER_SUPPLY_TYPE_MAINS,
	.properties = sc8541_props,
	.num_properties = ARRAY_SIZE(sc8541_props),
	.get_property = sc8541_get_property,
	.set_property = sc8541_set_property,
	.property_is_writeable = sc8541_property_is_writeable,
};

static irqreturn_t sc8541_irq_handler(int irq, void *data)
{
	struct sc8541 *sc = data;
	u8 flags[SC8541_NUM_INT_FLAGS];
	int ret;

	ret = regmap_bulk_read(sc->regmap, SC8541_REG_INT_FLAG0, flags, sizeof(flags));
	if (ret) {
		dev_err(sc->dev, "failed to read interrupt flags: %d\n", ret);
		return IRQ_HANDLED;
	}

	dev_dbg(sc->dev, "irq flags: %*ph\n", (int)sizeof(flags), flags);
	if (sc->psy)
		power_supply_changed(sc->psy);
	return IRQ_HANDLED;
}

static int sc8541_init_device(struct sc8541 *sc)
{
	unsigned int vbat_ovp = (SC8541_SAFE_VBAT_OVP_MV - SC8541_VBAT_OVP_MIN_MV) /
				SC8541_VBAT_OVP_STEP_MV;
	unsigned int ibat_ocp = (SC8541_SAFE_IBAT_OCP_MA - SC8541_IBAT_OCP_MIN_MA) /
				SC8541_IBAT_OCP_STEP_MA;
	unsigned int vbus_ovp = (SC8541_SAFE_VBUS_OVP_MV - SC8541_VBUS_OVP_MIN_MV) /
				SC8541_VBUS_OVP_STEP_MV;
	unsigned int ibus_ocp = (SC8541_SAFE_IBUS_OCP_MA - SC8541_IBUS_OCP_MIN_MA) /
				SC8541_IBUS_OCP_STEP_MA;
	int ret;

	ret = regmap_field_write(sc->fields[F_REG_RST], 1);
	if (ret)
		return ret;
	usleep_range(10000, 12000);

	/* Keep charge pump disabled at boot; enforce hardware OVP/OCP/TSHUT protections */
	ret = regmap_field_write(sc->fields[F_CHG_EN], 0);
	ret = ret ?: regmap_field_write(sc->fields[F_OTG_EN], 0);
	ret = ret ?: regmap_field_write(sc->fields[F_VBAT_OVP_DIS], 0);
	ret = ret ?: regmap_field_write(sc->fields[F_VBAT_OVP], vbat_ovp);
	ret = ret ?: regmap_field_write(sc->fields[F_VBAT_OVP_ALM_DIS], 1);
	ret = ret ?: regmap_field_write(sc->fields[F_IBAT_OCP_DIS], 0);
	ret = ret ?: regmap_field_write(sc->fields[F_IBAT_OCP], ibat_ocp);
	ret = ret ?: regmap_field_write(sc->fields[F_IBAT_OCP_ALM_DIS], 1);
	ret = ret ?: regmap_field_write(sc->fields[F_IBUS_UCP_DIS], 0);
	ret = ret ?: regmap_field_write(sc->fields[F_VBUS_IN_RANGE_DIS], 0);
	ret = ret ?: regmap_field_write(sc->fields[F_VBUS_PD_EN], 0);
	ret = ret ?: regmap_field_write(sc->fields[F_VBUS_OVP], vbus_ovp);
	ret = ret ?: regmap_field_write(sc->fields[F_VBUS_OVP_ALM_DIS], 1);
	ret = ret ?: regmap_field_write(sc->fields[F_IBUS_OCP_DIS], 0);
	ret = ret ?: regmap_field_write(sc->fields[F_IBUS_OCP], ibus_ocp);
	ret = ret ?: regmap_field_write(sc->fields[F_TSHUT_DIS], 0);	/* thermal shutdown on */
	ret = ret ?: regmap_field_write(sc->fields[F_TSBUS_FLT_DIS], 1);
	ret = ret ?: regmap_field_write(sc->fields[F_TSBAT_FLT_DIS], 1);
	ret = ret ?: regmap_field_write(sc->fields[F_TDIE_ALM], 110);	/* 25 + 110 * 0.5 = 80 C */
	ret = ret ?: regmap_field_write(sc->fields[F_VAC1_OVP], 2);	/* 12 V */
	ret = ret ?: regmap_field_write(sc->fields[F_VAC2_OVP], 2);	/* 12 V */
	ret = ret ?: regmap_field_write(sc->fields[F_VAC1_PD_EN], 0);
	ret = ret ?: regmap_field_write(sc->fields[F_VAC2_PD_EN], 0);
	ret = ret ?: regmap_field_write(sc->fields[F_FSW_SET], 4);	/* 600 kHz */
	ret = ret ?: regmap_field_write(sc->fields[F_WD_TIMEOUT], 2);	/* 5 s */
	ret = ret ?: regmap_field_write(sc->fields[F_WD_TIMEOUT_DIS], 0);
	ret = ret ?: regmap_field_write(sc->fields[F_SET_IBAT_SNS_RES], 0); /* 2 mOhm */
	ret = ret ?: regmap_field_write(sc->fields[F_SS_TIMEOUT], 7);	/* 10 s */
	ret = ret ?: regmap_field_write(sc->fields[F_IBUS_UCP_FALL_DG], 1);
	ret = ret ?: regmap_field_write(sc->fields[F_VOUT_OVP_DIS], 0);
	ret = ret ?: regmap_field_write(sc->fields[F_VOUT_OVP], 3);	/* 5.0 V */
	ret = ret ?: regmap_field_write(sc->fields[F_PMID2OUT_UVP], 7);
	ret = ret ?: regmap_field_write(sc->fields[F_PMID2OUT_OVP], 7);
	ret = ret ?: regmap_field_write(sc->fields[F_ADC_EN], 1);
	return ret;
}

#if LINUX_VERSION_CODE >= KERNEL_VERSION(6, 3, 0)
static int sc8541_probe(struct i2c_client *client)
#else
static int sc8541_probe(struct i2c_client *client, const struct i2c_device_id *id)
#endif
{
	struct device *dev = &client->dev;
	struct power_supply_config psy_cfg = {};
	struct sc8541 *sc;
	unsigned int dev_id;
	int i, ret;

	sc = devm_kzalloc(dev, sizeof(*sc), GFP_KERNEL);
	if (!sc)
		return -ENOMEM;

	sc->dev = dev;
	mutex_init(&sc->lock);
	i2c_set_clientdata(client, sc);

	sc->regmap = devm_regmap_init_i2c(client, &sc8541_regmap_config);
	if (IS_ERR(sc->regmap))
		return dev_err_probe(dev, PTR_ERR(sc->regmap), "cannot init regmap\n");

	for (i = 0; i < F_MAX; i++) {
		sc->fields[i] = devm_regmap_field_alloc(dev, sc->regmap, sc8541_fields[i]);
		if (IS_ERR(sc->fields[i]))
			return dev_err_probe(dev, PTR_ERR(sc->fields[i]), "regmap field %d\n", i);
	}

	ret = regmap_field_read(sc->fields[F_DEVICE_ID], &dev_id);
	if (ret)
		return dev_err_probe(dev, ret, "cannot read SC8541 device ID\n");
	if (dev_id != SC8541_DEVICE_ID)
		return dev_err_probe(dev, -ENODEV, "unexpected device ID 0x%02x\n", dev_id);

	ret = sc8541_init_device(sc);
	if (ret)
		return dev_err_probe(dev, ret, "cannot initialize SC8541\n");

	psy_cfg.drv_data = sc;
	psy_cfg.fwnode = dev_fwnode(dev);
	sc->psy = devm_power_supply_register(dev, &sc8541_psy_desc, &psy_cfg);
	if (IS_ERR(sc->psy))
		return dev_err_probe(dev, PTR_ERR(sc->psy), "cannot register power supply\n");

	if (client->irq > 0) {
		ret = devm_request_threaded_irq(dev, client->irq, NULL, sc8541_irq_handler,
						IRQF_ONESHOT, "sc8541", sc);
		if (ret)
			return dev_err_probe(dev, ret, "cannot request IRQ\n");
	}

	dev_info(dev, "SC8541 charge pump (ID 0x%02x), disabled at boot (OVP %u/%u mV, OCP %u/%u mA)\n",
		 dev_id, SC8541_SAFE_VBUS_OVP_MV, SC8541_SAFE_VBAT_OVP_MV,
		 SC8541_SAFE_IBUS_OCP_MA, SC8541_SAFE_IBAT_OCP_MA);
	return 0;
}

static void sc8541_shutdown(struct i2c_client *client)
{
	struct sc8541 *sc = i2c_get_clientdata(client);

	if (sc && sc->fields[F_CHG_EN])
		regmap_field_write(sc->fields[F_CHG_EN], 0);
}

static const struct of_device_id sc8541_of_match[] = {
	{ .compatible = "southchip,sc8541" },
	{ }
};
MODULE_DEVICE_TABLE(of, sc8541_of_match);

static struct i2c_driver sc8541_driver = {
	.driver = {
		.name = "sc8541-charger",
		.of_match_table = sc8541_of_match,
	},
	.probe = sc8541_probe,
	.shutdown = sc8541_shutdown,
};
module_i2c_driver(sc8541_driver);

MODULE_DESCRIPTION("Southchip SC8541 switched-capacitor charge pump");
MODULE_LICENSE("GPL");
