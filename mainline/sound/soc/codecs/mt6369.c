// SPDX-License-Identifier: GPL-2.0
/*
 * MediaTek MT6369 PMIC audio codec: headphones or earpiece, and one microphone channel
 *
 * The codec is connected to the SoC through MTKAIF (protocol 2, the data to the SoC comes with
 * a clock of its own). Microphones are expected to be AC coupled, analog ones.
 *
 * Based on the vendor driver, Copyright (c) 2023 MediaTek Inc.
 */

#include <linux/clk.h>
#include <linux/delay.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/platform_device.h>
#include <linux/regmap.h>
#include <linux/regulator/consumer.h>

#include <sound/pcm_params.h>
#include <sound/soc.h>
#include <sound/tlv.h>

#include "mt6369.h"

enum {
	OUTPUT_NONE,
	OUTPUT_HEADPHONE,
	OUTPUT_EARPIECE,
	OUTPUT_NUM,
};

/* the order in which supplies go on, those of the SoC's side included */
enum {
	SUPPLY_SEQ_AUD_GLB,
	SUPPLY_SEQ_GPIO,
	SUPPLY_SEQ_CLKSQ,
	SUPPLY_SEQ_ADC_CLKGEN,
	SUPPLY_SEQ_TOP_CK,
	SUPPLY_SEQ_TOP_CK_LAST,
	SUPPLY_SEQ_MIC_BIAS,
	SUPPLY_SEQ_AUD_TOP,
	SUPPLY_SEQ_AUD_TOP_LAST,
	SUPPLY_SEQ_SDM_FIFO_CLK,
	SUPPLY_SEQ_SDM,
	SUPPLY_SEQ_NCP,
	SUPPLY_SEQ_AFE,
	SUPPLY_SEQ_DL_SRC,
	SUPPLY_SEQ_ESD_RESIST,
	SUPPLY_SEQ_REFGEN,
	SUPPLY_SEQ_LDO_REMOTE_SENSE,
	SUPPLY_SEQ_LDO,
	SUPPLY_SEQ_NV,
	SUPPLY_SEQ_IBIST,
	SUPPLY_SEQ_PGA,
	SUPPLY_SEQ_ADC,
	SUPPLY_SEQ_MTKAIF,
	SUPPLY_SEQ_UL_SRC,
};

struct mt6369_priv {
	struct device *dev;
	struct regmap *regmap;
	struct clk *clk;
	int output;			/* the output that is on, under the DAPM mutex */
	unsigned int gain[OUTPUT_NUM];	/* register value while the output is on */
};

static void mt6369_playback_pads(struct mt6369_priv *priv, bool on)
{
	/* the data pads are inputs for the boot configuration, so they are only borrowed */
	regmap_write(priv->regmap, MT6369_GPIO_MODE5_CLR, 0x3f);
	if (on)
		regmap_write(priv->regmap, MT6369_GPIO_MODE5_SET, 0x09);
	else
		regmap_clear_bits(priv->regmap, MT6369_GPIO_DIR1, 0x3 << 2);
}

static void mt6369_capture_pads(struct mt6369_priv *priv, bool on)
{
	regmap_write(priv->regmap, MT6369_GPIO_MODE7_CLR, 0x3f);
	if (on)
		regmap_write(priv->regmap, MT6369_GPIO_MODE7_SET, 0x09);
	else
		regmap_clear_bits(priv->regmap, MT6369_GPIO_DIR1, 0x3 << 6);
}

static void mt6369_mtkaif_tx(struct mt6369_priv *priv, bool on)
{
	if (on) {
		regmap_write(priv->regmap, MT6369_AFE_ADDA_MTKAIF_CFG0, 0x10);
		regmap_write(priv->regmap, MT6369_AFE_ADDA_MTKAIF_CFG1, 0x02);
		regmap_write(priv->regmap, MT6369_AFE_AUD_PAD_TOP, 0x12);
		regmap_write(priv->regmap, MT6369_AFE_AUD_PAD_TOP, 0x13);
	} else {
		regmap_write(priv->regmap, MT6369_AFE_AUD_PAD_TOP, 0x10);
	}
}

/**
 * mt6369_mtkaif_calibration_enable - send test pulses from the SoC back to it
 * @component: the codec
 *
 * The SoC then measures at which phase the data lines to it are sampled one cycle later, see
 * mt6369_set_mtkaif_phase().
 */
int mt6369_mtkaif_calibration_enable(struct snd_soc_component *component)
{
	struct mt6369_priv *priv = snd_soc_component_get_drvdata(component);
	int ret;

	ret = clk_prepare_enable(priv->clk);
	if (ret)
		return ret;

	mt6369_playback_pads(priv, true);
	mt6369_capture_pads(priv, true);
	mt6369_mtkaif_tx(priv, true);

	regmap_clear_bits(priv->regmap, MT6369_AUDDEC_ANA_CON24, BIT(AUDGLB_PWRDN_SFT));
	regmap_set_bits(priv->regmap, MT6369_AUDENC_ANA_CON12, BIT(CLKSQ_EN_SFT));
	regmap_clear_bits(priv->regmap, MT6369_AUD_TOP_CKPDN_CON0, 0x66);

	regmap_set_bits(priv->regmap, MT6369_AUDIO_DIG_CFG0, PAD_TOP_LOOPBACK);
	regmap_set_bits(priv->regmap, MT6369_AUDIO_DIG_CFG1, PAD_TOP_LOOPBACK);
	return 0;
}
EXPORT_SYMBOL_GPL(mt6369_mtkaif_calibration_enable);

void mt6369_mtkaif_calibration_disable(struct snd_soc_component *component)
{
	struct mt6369_priv *priv = snd_soc_component_get_drvdata(component);

	regmap_clear_bits(priv->regmap, MT6369_AUDIO_DIG_CFG1, PAD_TOP_LOOPBACK);
	regmap_clear_bits(priv->regmap, MT6369_AUDIO_DIG_CFG0, PAD_TOP_LOOPBACK);

	regmap_set_bits(priv->regmap, MT6369_AUD_TOP_CKPDN_CON0, 0x66);
	regmap_clear_bits(priv->regmap, MT6369_AUDENC_ANA_CON12, BIT(CLKSQ_EN_SFT));
	regmap_set_bits(priv->regmap, MT6369_AUDDEC_ANA_CON24, BIT(AUDGLB_PWRDN_SFT));

	mt6369_mtkaif_tx(priv, false);
	mt6369_playback_pads(priv, false);
	mt6369_capture_pads(priv, false);
	clk_disable_unprepare(priv->clk);
}
EXPORT_SYMBOL_GPL(mt6369_mtkaif_calibration_disable);

void mt6369_set_mtkaif_phase(struct snd_soc_component *component, int phase_1, int phase_2)
{
	struct mt6369_priv *priv = snd_soc_component_get_drvdata(component);

	regmap_update_bits(priv->regmap, MT6369_AUDIO_DIG_CFG0, PAD_TOP_PHASE_MASK, phase_1);
	regmap_update_bits(priv->regmap, MT6369_AUDIO_DIG_CFG1, PAD_TOP_PHASE_MASK, phase_2);
}
EXPORT_SYMBOL_GPL(mt6369_set_mtkaif_phase);

/* changes of the gain wait for a zero crossing of the signal */
static void mt6369_zcd(struct mt6369_priv *priv, unsigned int mux)
{
	regmap_update_bits(priv->regmap, MT6369_AUDDEC_ANA_CON20, ZCD_MUX_MASK, mux);
	regmap_write(priv->regmap, MT6369_ZCD_CON0, mux == ZCD_MUX_OFF ? 0x00 : 0x0b);
}

/* moves the field @mask from one value to another in single steps, which @mult puts in place */
static void mt6369_ramp(struct mt6369_priv *priv, unsigned int reg, unsigned int mask,
			unsigned int mult, int from, int to)
{
	int step = to > from ? 1 : -1;
	int i;

	for (i = from; ; i += step) {
		regmap_update_bits(priv->regmap, reg, mask, i * mult);
		usleep_range(100, 150);
		if (i == to)
			return;
	}
}

static void mt6369_hp_gain_ramp(struct mt6369_priv *priv, int from, int to)
{
	int step = to > from ? 1 : -1;
	int i;

	for (i = from; ; i += step) {
		regmap_write(priv->regmap, MT6369_ZCD_CON3, i);
		regmap_write(priv->regmap, MT6369_ZCD_CON4, i);
		usleep_range(100, 150);
		if (i == to)
			return;
	}
}

static void mt6369_hp_pull_down(struct mt6369_priv *priv, bool on)
{
	mt6369_ramp(priv, MT6369_AUDDEC_ANA_CON8, HP_PULL_DOWN_MASK, 0x01, on ? 0 : 7, on ? 7 : 0);
}

static void mt6369_hp_main_stage(struct mt6369_priv *priv, bool on)
{
	mt6369_ramp(priv, MT6369_AUDDEC_ANA_CON3, 0x77, 0x11, on ? 0 : 7, on ? 7 : 0);
}

static void mt6369_hp_aux_loop_gain(struct mt6369_priv *priv, bool on)
{
	mt6369_ramp(priv, MT6369_AUDDEC_ANA_CON17, 0xf0, 0x10, on ? 0 : 15, on ? 15 : 0);
}

/*
 * The headphone driver starts on a small auxiliary output stage and moves over to the main one,
 * so that nothing is heard of it.
 */
static const struct reg_sequence mt6369_hp_on_aux[] = {
	{ MT6369_AUDDEC_ANA_CON1, 0x30 },	/* no short-circuit protection */
	{ MT6369_AUDDEC_ANA_CON4, 0x33 },	/* stability enhancement */
	{ MT6369_AUDDEC_ANA_CON2, 0x0c },	/* auxiliary output stage */
	{ MT6369_AUDDEC_ANA_CON2, 0x3c },	/* ... its feedback loop */
	{ MT6369_AUDDEC_ANA_CON17, 0x0c },	/* ... its common mode loop */
	{ MT6369_AUDDEC_ANA_CON0, 0xc0 },	/* driver bias */
	{ MT6369_AUDDEC_ANA_CON0, 0xf0 },	/* driver core */
	{ MT6369_AUDDEC_ANA_CON2, 0xfc },	/* connect main and auxiliary output */
	{ MT6369_AUDDEC_ANA_CON17, 0x0e },	/* main common mode loop on */
	{ MT6369_AUDDEC_ANA_CON17, 0x02 },	/* auxiliary common mode loop off */
	{ MT6369_AUDDEC_ANA_CON18, 0x00 },
	{ MT6369_AUDDEC_ANA_CON19, 0x00 },
	{ MT6369_AUDDEC_ANA_CON2, 0xff },	/* main output stage */
};

static const struct reg_sequence mt6369_hp_off_aux[] = {
	{ MT6369_AUDDEC_ANA_CON17, 0x0e },	/* auxiliary common mode loop on */
	{ MT6369_AUDDEC_ANA_CON17, 0x0c },	/* main common mode loop off */
	{ MT6369_AUDDEC_ANA_CON2, 0x3c },	/* disconnect main and auxiliary output */
	{ MT6369_AUDDEC_ANA_CON0, 0xc0 },	/* driver core off */
	{ MT6369_AUDDEC_ANA_CON0, 0x00 },	/* driver bias off */
	{ MT6369_AUDDEC_ANA_CON17, 0x00 },	/* auxiliary common mode loop off */
	{ MT6369_AUDDEC_ANA_CON2, 0x0c },	/* auxiliary feedback loop off */
	{ MT6369_AUDDEC_ANA_CON2, 0x00 },	/* auxiliary output stage off */
};

static void mt6369_hp_on(struct mt6369_priv *priv)
{
	struct regmap *map = priv->regmap;

	mt6369_hp_pull_down(priv, true);
	regmap_set_bits(map, MT6369_AUDDEC_ANA_CON8, HP_CMFB_RSTB);
	regmap_write(map, MT6369_ZCD_CON3, DL_GAIN_N_10DB);
	regmap_write(map, MT6369_ZCD_CON4, DL_GAIN_N_10DB);
	mt6369_zcd(priv, ZCD_MUX_HP);

	regmap_multi_reg_write(map, mt6369_hp_on_aux, ARRAY_SIZE(mt6369_hp_on_aux));
	mt6369_hp_main_stage(priv, true);
	mt6369_hp_aux_loop_gain(priv, true);
	regmap_write(map, MT6369_AUDDEC_ANA_CON2, 0xcf);
	mt6369_hp_gain_ramp(priv, DL_GAIN_N_10DB, priv->gain[OUTPUT_HEADPHONE]);
	regmap_write(map, MT6369_AUDDEC_ANA_CON2, 0xc3);
	regmap_write(map, MT6369_AUDDEC_ANA_CON2, 0x03);
	usleep_range(100, 120);

	/* both DACs, in low-noise mode, and only then to the driver */
	regmap_set_bits(map, MT6369_AUDDEC_ANA_CON24, RSTB_DECODER);
	regmap_set_bits(map, MT6369_AUDDEC_ANA_CON0, 0x0f);
	regmap_set_bits(map, MT6369_AUDDEC_ANA_CON16, 0x01);
	usleep_range(100, 120);
	regmap_update_bits(map, MT6369_AUDDEC_ANA_CON1, 0x03, 0x02);
	regmap_update_bits(map, MT6369_AUDDEC_ANA_CON1, 0x0c, 0x08);

	mt6369_hp_pull_down(priv, false);
}

static void mt6369_hp_off(struct mt6369_priv *priv)
{
	struct regmap *map = priv->regmap;

	mt6369_hp_pull_down(priv, true);

	regmap_clear_bits(map, MT6369_AUDDEC_ANA_CON1, 0x0f);
	regmap_clear_bits(map, MT6369_AUDDEC_ANA_CON16, 0x01);
	regmap_clear_bits(map, MT6369_AUDDEC_ANA_CON0, 0x0f);
	regmap_clear_bits(map, MT6369_AUDDEC_ANA_CON24, RSTB_DECODER);

	regmap_write(map, MT6369_AUDDEC_ANA_CON2, 0xc3);
	regmap_write(map, MT6369_AUDDEC_ANA_CON2, 0xcf);
	mt6369_hp_gain_ramp(priv, priv->gain[OUTPUT_HEADPHONE], DL_GAIN_N_10DB);
	regmap_write(map, MT6369_AUDDEC_ANA_CON17, 0xf2);
	regmap_write(map, MT6369_AUDDEC_ANA_CON2, 0xff);
	mt6369_hp_aux_loop_gain(priv, false);
	mt6369_hp_main_stage(priv, false);
	regmap_write(map, MT6369_AUDDEC_ANA_CON2, 0xfc);
	regmap_multi_reg_write(map, mt6369_hp_off_aux, ARRAY_SIZE(mt6369_hp_off_aux));

	mt6369_zcd(priv, ZCD_MUX_OFF);
	regmap_write(map, MT6369_ZCD_CON3, DL_GAIN_MUTE);
	regmap_write(map, MT6369_ZCD_CON4, DL_GAIN_MUTE);
	regmap_clear_bits(map, MT6369_AUDDEC_ANA_CON8, HP_CMFB_RSTB);
	mt6369_hp_pull_down(priv, false);
}

static const struct reg_sequence mt6369_earpiece_on_regs[] = {
	{ MT6369_AUDDEC_ANA_CON10, 0x90 },	/* stability enhancement, no short protection */
	{ MT6369_AUDDEC_ANA_CON17, 0x00 },
	{ MT6369_AUDDEC_ANA_CON18, 0x00 },
	{ MT6369_AUDDEC_ANA_CON19, 0x00 },
	{ MT6369_AUDDEC_ANA_CON10, 0x92 },	/* driver bias */
	{ MT6369_AUDDEC_ANA_CON10, 0x93 },	/* driver core */
};

static void mt6369_earpiece_on(struct mt6369_priv *priv)
{
	struct regmap *map = priv->regmap;

	regmap_multi_reg_write(map, mt6369_earpiece_on_regs, ARRAY_SIZE(mt6369_earpiece_on_regs));
	regmap_write(map, MT6369_ZCD_CON5, priv->gain[OUTPUT_EARPIECE]);

	/* the left DAC, in low-noise mode, and only then to the driver */
	regmap_set_bits(map, MT6369_AUDDEC_ANA_CON24, RSTB_DECODER);
	regmap_set_bits(map, MT6369_AUDDEC_ANA_CON0, 0x09);
	regmap_write(map, MT6369_AUDDEC_ANA_CON16, 0x01);
	regmap_update_bits(map, MT6369_AUDDEC_ANA_CON10, HS_MUX_MASK, HS_MUX_DACL);
	mt6369_zcd(priv, ZCD_MUX_HS);
}

static void mt6369_earpiece_off(struct mt6369_priv *priv)
{
	struct regmap *map = priv->regmap;

	regmap_clear_bits(map, MT6369_AUDDEC_ANA_CON10, HS_MUX_MASK);
	regmap_clear_bits(map, MT6369_AUDDEC_ANA_CON0, 0x09);
	regmap_clear_bits(map, MT6369_AUDDEC_ANA_CON24, RSTB_DECODER);
	regmap_write(map, MT6369_ZCD_CON5, DL_GAIN_MUTE);
	regmap_clear_bits(map, MT6369_AUDDEC_ANA_CON10, HS_PWRUP);
	regmap_clear_bits(map, MT6369_AUDDEC_ANA_CON10, HS_PWRUP_IBIAS);
	mt6369_zcd(priv, ZCD_MUX_OFF);
}

static struct mt6369_priv *mt6369_from_widget(struct snd_soc_dapm_widget *w)
{
	return snd_soc_component_get_drvdata(snd_soc_dapm_to_component(w->dapm));
}

static int mt6369_hp_event(struct snd_soc_dapm_widget *w, struct snd_kcontrol *kcontrol, int event)
{
	struct mt6369_priv *priv = mt6369_from_widget(w);

	if (event == SND_SOC_DAPM_PRE_PMU) {
		mt6369_hp_on(priv);
		priv->output = OUTPUT_HEADPHONE;
	} else {
		priv->output = OUTPUT_NONE;
		mt6369_hp_off(priv);
	}

	return 0;
}

static int mt6369_earpiece_event(struct snd_soc_dapm_widget *w, struct snd_kcontrol *kcontrol,
				 int event)
{
	struct mt6369_priv *priv = mt6369_from_widget(w);

	if (event == SND_SOC_DAPM_PRE_PMU) {
		mt6369_earpiece_on(priv);
		priv->output = OUTPUT_EARPIECE;
	} else {
		priv->output = OUTPUT_NONE;
		mt6369_earpiece_off(priv);
	}

	return 0;
}

static int mt6369_settle_event(struct snd_soc_dapm_widget *w, struct snd_kcontrol *kcontrol,
			       int event)
{
	usleep_range(250, 270);
	return 0;
}

static int mt6369_playback_pads_event(struct snd_soc_dapm_widget *w, struct snd_kcontrol *kcontrol,
				      int event)
{
	mt6369_playback_pads(mt6369_from_widget(w), event == SND_SOC_DAPM_PRE_PMU);
	return 0;
}

static int mt6369_capture_pads_event(struct snd_soc_dapm_widget *w, struct snd_kcontrol *kcontrol,
				     int event)
{
	mt6369_capture_pads(mt6369_from_widget(w), event == SND_SOC_DAPM_PRE_PMU);
	return 0;
}

static int mt6369_mtkaif_tx_event(struct snd_soc_dapm_widget *w, struct snd_kcontrol *kcontrol,
				  int event)
{
	mt6369_mtkaif_tx(mt6369_from_widget(w), event == SND_SOC_DAPM_PRE_PMU);
	return 0;
}

/* sigma-delta modulator of the DACs: its FIFO clock is a supply of its own (bit 1) */
static int mt6369_sdm_event(struct snd_soc_dapm_widget *w, struct snd_kcontrol *kcontrol, int event)
{
	struct regmap *map = mt6369_from_widget(w)->regmap;

	if (event == SND_SOC_DAPM_PRE_PMU) {
		regmap_update_bits(map, MT6369_AFUNC_AUD_CON4, 0xfd, 0x04);
		regmap_write(map, MT6369_AFUNC_AUD_CON1, 0xcb);
		regmap_write(map, MT6369_AFUNC_AUD_CON0, 0xa1);
		regmap_update_bits(map, MT6369_AFUNC_AUD_CON4, 0xfd, 0x01);
		regmap_update_bits(map, MT6369_AFUNC_AUD_CON4, 0xfd, 0x09);
	} else {
		regmap_update_bits(map, MT6369_AFUNC_AUD_CON4, 0xfd, 0x00);
		regmap_write(map, MT6369_AFUNC_AUD_CON1, 0xcb);
		regmap_write(map, MT6369_AFUNC_AUD_CON0, 0xa0);
	}

	return 0;
}

/* charge pump for the negative supply of the drivers, at 26 MHz / 43 */
static int mt6369_ncp_event(struct snd_soc_dapm_widget *w, struct snd_kcontrol *kcontrol, int event)
{
	struct regmap *map = mt6369_from_widget(w)->regmap;

	if (event == SND_SOC_DAPM_PRE_PMU) {
		regmap_write(map, MT6369_AUDNCP_CLKDIV_CON1, 0x01);
		regmap_write(map, MT6369_AUDNCP_CLKDIV_CON2, 0x2c);
		regmap_write(map, MT6369_AUDNCP_CLKDIV_CON0, 0x01);
		regmap_write(map, MT6369_AUDNCP_CLKDIV_CON4, 0x03);
		regmap_write(map, MT6369_AUDNCP_CLKDIV_CON3, 0x00);
		usleep_range(250, 270);
	} else {
		regmap_write(map, MT6369_AUDNCP_CLKDIV_CON3, 0x01);
		regmap_write(map, MT6369_AUDNCP_CLKDIV_CON1, 0x00);
	}

	return 0;
}

static int mt6369_adc_clkgen_event(struct snd_soc_dapm_widget *w, struct snd_kcontrol *kcontrol,
				   int event)
{
	struct regmap *map = mt6369_from_widget(w)->regmap;

	if (event == SND_SOC_DAPM_PRE_PMU) {
		regmap_set_bits(map, MT6369_AUDDEC_ANA_CON24, RSTB_ENCODER);
		regmap_clear_bits(map, MT6369_AUDENC_ANA_CON6, ADC_CLK_MASK);
		regmap_set_bits(map, MT6369_AUDDEC_ANA_CON26, LCLDO_ENC_EN);
		regmap_set_bits(map, MT6369_AUDDEC_ANA_CON26, LCLDO_ENC_REMOTE_SENSE);
		regmap_set_bits(map, MT6369_AUDDEC_ANA_CON26, VA28REFGEN_EN);
	} else {
		regmap_clear_bits(map, MT6369_AUDDEC_ANA_CON26, LCLDO_ENC_REMOTE_SENSE);
		regmap_clear_bits(map, MT6369_AUDDEC_ANA_CON26, VA28REFGEN_EN);
		regmap_clear_bits(map, MT6369_AUDDEC_ANA_CON26, LCLDO_ENC_EN);
		regmap_clear_bits(map, MT6369_AUDDEC_ANA_CON24, RSTB_ENCODER);
	}

	return 0;
}

static int mt6369_pga_event(struct snd_soc_dapm_widget *w, struct snd_kcontrol *kcontrol, int event)
{
	usleep_range(1000, 1050);
	return 0;
}

static int mt6369_adc_event(struct snd_soc_dapm_widget *w, struct snd_kcontrol *kcontrol, int event)
{
	struct regmap *map = mt6369_from_widget(w)->regmap;
	unsigned int tune;

	/* the ADC tunes itself when it goes on; a result at either end means it failed */
	usleep_range(500, 520);
	if (!regmap_read(map, MT6369_AUDENC_ANA_CON10, &tune)) {
		tune &= 0x1f;
		if (tune == 0 || tune == 0x1f) {
			regmap_clear_bits(map, MT6369_AUDENC_ANA_CON1, BIT(ADCL_PWRUP_SFT));
			regmap_set_bits(map, MT6369_AUDENC_ANA_CON1, BIT(ADCL_PWRUP_SFT));
		}
	}
	usleep_range(500, 520);
	return 0;
}

static int mt6369_micbias0_event(struct snd_soc_dapm_widget *w, struct snd_kcontrol *kcontrol,
				 int event)
{
	struct regmap *map = mt6369_from_widget(w)->regmap;

	regmap_write(map, MT6369_AUDENC_ANA_CON18, 0x00);
	regmap_update_bits(map, MT6369_AUDENC_ANA_CON17, MICBIAS_VREF_MASK | MICBIAS_LOWPEN,
			   MICBIAS_VREF_1P9);
	return 0;
}

static int mt6369_micbias1_event(struct snd_soc_dapm_widget *w, struct snd_kcontrol *kcontrol,
				 int event)
{
	struct regmap *map = mt6369_from_widget(w)->regmap;

	regmap_write(map, MT6369_AUDENC_ANA_CON20, 0x00);
	regmap_update_bits(map, MT6369_AUDENC_ANA_CON19, MICBIAS_VREF_MASK | MICBIAS_LOWPEN,
			   MICBIAS_VREF_2P7);
	return 0;
}

static int mt6369_get_gain(struct snd_kcontrol *kcontrol, struct snd_ctl_elem_value *ucontrol)
{
	struct snd_soc_component *component = snd_kcontrol_chip(kcontrol);
	struct mt6369_priv *priv = snd_soc_component_get_drvdata(component);
	struct soc_mixer_control *mc = (struct soc_mixer_control *)kcontrol->private_value;

	ucontrol->value.integer.value[0] = mc->max - priv->gain[mc->shift];
	return 0;
}

static int mt6369_put_gain(struct snd_kcontrol *kcontrol, struct snd_ctl_elem_value *ucontrol)
{
	struct snd_soc_component *component = snd_kcontrol_chip(kcontrol);
	struct mt6369_priv *priv = snd_soc_component_get_drvdata(component);
	struct soc_mixer_control *mc = (struct soc_mixer_control *)kcontrol->private_value;
	struct snd_soc_dapm_context *dapm = snd_soc_component_to_dapm(component);
	long val = ucontrol->value.integer.value[0];
	int output = mc->shift;
	int old, new;

	if (val < 0 || val > mc->max)
		return -EINVAL;

	snd_soc_dapm_mutex_lock(dapm);
	old = priv->gain[output];
	new = mc->max - val;
	priv->gain[output] = new;
	if (priv->output == output && old != new) {
		if (output == OUTPUT_HEADPHONE)
			mt6369_hp_gain_ramp(priv, old, new);
		else
			regmap_write(priv->regmap, MT6369_ZCD_CON5, new);
	}
	snd_soc_dapm_mutex_unlock(dapm);

	return old != new;
}

static const DECLARE_TLV_DB_SCALE(mt6369_playback_tlv, -1000, 100, 0);
static const DECLARE_TLV_DB_SCALE(mt6369_capture_tlv, 0, 600, 0);

static const struct snd_kcontrol_new mt6369_controls[] = {
	SOC_SINGLE_EXT_TLV("Headphone Playback Volume", SND_SOC_NOPM, OUTPUT_HEADPHONE,
			   DL_GAIN_N_10DB, 0, mt6369_get_gain, mt6369_put_gain,
			   mt6369_playback_tlv),
	SOC_SINGLE_EXT_TLV("Earpiece Playback Volume", SND_SOC_NOPM, OUTPUT_EARPIECE,
			   DL_GAIN_N_10DB, 0, mt6369_get_gain, mt6369_put_gain,
			   mt6369_playback_tlv),
	SOC_SINGLE_TLV("Mic Capture Volume", MT6369_AUDENC_ANA_CON1, PREAMPL_GAIN_SFT,
		       PREAMPL_GAIN_MAX, 0, mt6369_capture_tlv),
};

static const char * const mt6369_output_texts[] = { "Off", "Headphone", "Earpiece" };

static SOC_ENUM_SINGLE_VIRT_DECL(mt6369_output_enum, mt6369_output_texts);

static const struct snd_kcontrol_new mt6369_output_control =
	SOC_DAPM_ENUM("Output", mt6369_output_enum);

static const char * const mt6369_input_texts[] = { "Off", "AIN0", "AIN1", "AIN2" };

static SOC_ENUM_SINGLE_DECL(mt6369_input_enum, MT6369_AUDENC_ANA_CON0, PREAMPL_INPUTSEL_SFT,
			    mt6369_input_texts);

static const struct snd_kcontrol_new mt6369_input_control =
	SOC_DAPM_ENUM("Input", mt6369_input_enum);

static const struct snd_soc_dapm_widget mt6369_widgets[] = {
	/* both directions; dcxo is the 26 MHz clock of the analog half */
	SND_SOC_DAPM_CLOCK_SUPPLY("dcxo"),
	SND_SOC_DAPM_SUPPLY_S("AUDGLB", SUPPLY_SEQ_AUD_GLB, MT6369_AUDDEC_ANA_CON24,
			      AUDGLB_PWRDN_SFT, 1, NULL, 0),
	SND_SOC_DAPM_SUPPLY_S("CLKSQ", SUPPLY_SEQ_CLKSQ, MT6369_AUDENC_ANA_CON12,
			      CLKSQ_EN_SFT, 0, NULL, 0),
	SND_SOC_DAPM_SUPPLY_S("AUDIF_CK", SUPPLY_SEQ_TOP_CK, MT6369_AUD_TOP_CKPDN_CON0,
			      AUDIF_CK_PDN_SFT, 1, NULL, 0),
	SND_SOC_DAPM_SUPPLY_S("AUD_CK", SUPPLY_SEQ_TOP_CK_LAST, MT6369_AUD_TOP_CKPDN_CON0,
			      AUD_CK_PDN_SFT, 1, mt6369_settle_event,
			      SND_SOC_DAPM_POST_PMU | SND_SOC_DAPM_PRE_PMD),
	SND_SOC_DAPM_SUPPLY_S("PWR_CLK", SUPPLY_SEQ_AUD_TOP, MT6369_AUDIO_TOP_CON0,
			      PWR_CLK_DIS_CTL_SFT, 1, NULL, 0),
	SND_SOC_DAPM_SUPPLY_S("PREDIST_CK", SUPPLY_SEQ_AUD_TOP, MT6369_AUDIO_TOP_CON0,
			      PDN_DL_PREDIST_CTL_SFT, 1, NULL, 0),
	SND_SOC_DAPM_SUPPLY_S("AFE_CK", SUPPLY_SEQ_AUD_TOP_LAST, MT6369_AUDIO_TOP_CON0,
			      PDN_AFE_CTL_SFT, 1, mt6369_settle_event,
			      SND_SOC_DAPM_POST_PMU | SND_SOC_DAPM_PRE_PMD),
	SND_SOC_DAPM_SUPPLY_S("AFE_ON", SUPPLY_SEQ_AFE, MT6369_AFE_UL_DL_CON0, AFE_ON_SFT, 0,
			      NULL, 0),

	/* playback, digital half */
	SND_SOC_DAPM_SUPPLY_S("DL_PADS", SUPPLY_SEQ_GPIO, SND_SOC_NOPM, 0, 0,
			      mt6369_playback_pads_event,
			      SND_SOC_DAPM_PRE_PMU | SND_SOC_DAPM_POST_PMD),
	SND_SOC_DAPM_SUPPLY_S("DAC_CK", SUPPLY_SEQ_AUD_TOP, MT6369_AUDIO_TOP_CON0,
			      PDN_DAC_CTL_SFT, 1, NULL, 0),
	SND_SOC_DAPM_SUPPLY_S("SDM_FIFO_CLK", SUPPLY_SEQ_SDM_FIFO_CLK, MT6369_AFUNC_AUD_CON4,
			      SDM_FIFO_CLK_SFT, 0, NULL, 0),
	SND_SOC_DAPM_SUPPLY_S("SDM", SUPPLY_SEQ_SDM, SND_SOC_NOPM, 0, 0, mt6369_sdm_event,
			      SND_SOC_DAPM_PRE_PMU | SND_SOC_DAPM_POST_PMD),
	SND_SOC_DAPM_SUPPLY_S("DL_SRC", SUPPLY_SEQ_DL_SRC, MT6369_AFE_DL_SRC2_CON0,
			      DL_SRC_ON_SFT, 0, NULL, 0),
	SND_SOC_DAPM_AIF_IN("AIF1RX", "AIF1 Playback", 0, SND_SOC_NOPM, 0, 0),

	/* playback, analog half */
	SND_SOC_DAPM_SUPPLY_S("AUDNCP_CK", SUPPLY_SEQ_TOP_CK, MT6369_AUD_TOP_CKPDN_CON0,
			      AUDNCP_CK_PDN_SFT, 1, NULL, 0),
	SND_SOC_DAPM_SUPPLY_S("ZCD13M_CK", SUPPLY_SEQ_TOP_CK, MT6369_AUD_TOP_CKPDN_CON0,
			      ZCD13M_CK_PDN_SFT, 1, NULL, 0),
	SND_SOC_DAPM_SUPPLY_S("NCP", SUPPLY_SEQ_NCP, SND_SOC_NOPM, 0, 0, mt6369_ncp_event,
			      SND_SOC_DAPM_PRE_PMU | SND_SOC_DAPM_POST_PMD),
	SND_SOC_DAPM_SUPPLY_S("ESD_RESIST", SUPPLY_SEQ_ESD_RESIST, MT6369_AUDDEC_ANA_CON5,
			      REFN_DERES_EN_SFT, 0, mt6369_settle_event, SND_SOC_DAPM_POST_PMU),
	SND_SOC_DAPM_SUPPLY_S("VA33REFGEN", SUPPLY_SEQ_REFGEN, MT6369_AUDDEC_ANA_CON26,
			      VA33REFGEN_EN_SFT, 0, NULL, 0),
	SND_SOC_DAPM_SUPPLY_S("LCLDO_SENSE", SUPPLY_SEQ_LDO_REMOTE_SENSE, MT6369_AUDDEC_ANA_CON25,
			      LCLDO_REMOTE_SENSE_SFT, 0, NULL, 0),
	SND_SOC_DAPM_SUPPLY_S("HCLDO_SENSE", SUPPLY_SEQ_LDO_REMOTE_SENSE, MT6369_AUDDEC_ANA_CON25,
			      HCLDO_REMOTE_SENSE_SFT, 0, NULL, 0),
	SND_SOC_DAPM_SUPPLY_S("LCLDO", SUPPLY_SEQ_LDO, MT6369_AUDDEC_ANA_CON25, LCLDO_EN_SFT, 0,
			      NULL, 0),
	SND_SOC_DAPM_SUPPLY_S("HCLDO", SUPPLY_SEQ_LDO, MT6369_AUDDEC_ANA_CON25, HCLDO_EN_SFT, 0,
			      NULL, 0),
	SND_SOC_DAPM_SUPPLY_S("NV_REGULATOR", SUPPLY_SEQ_NV, MT6369_AUDDEC_ANA_CON27,
			      NVREG_EN_SFT, 0, mt6369_settle_event, SND_SOC_DAPM_POST_PMU),
	SND_SOC_DAPM_SUPPLY_S("IBIST", SUPPLY_SEQ_IBIST, MT6369_AUDDEC_ANA_CON22,
			      IBIAS_PWRDN_SFT, 1, NULL, 0),
	SND_SOC_DAPM_DAC("DAC", NULL, SND_SOC_NOPM, 0, 0),
	SND_SOC_DAPM_DEMUX("Output Select", SND_SOC_NOPM, 0, 0, &mt6369_output_control),
	SND_SOC_DAPM_OUT_DRV_E("Headphone Driver", SND_SOC_NOPM, 0, 0, NULL, 0, mt6369_hp_event,
			       SND_SOC_DAPM_PRE_PMU | SND_SOC_DAPM_PRE_PMD),
	SND_SOC_DAPM_OUT_DRV_E("Earpiece Driver", SND_SOC_NOPM, 0, 0, NULL, 0,
			       mt6369_earpiece_event, SND_SOC_DAPM_PRE_PMU | SND_SOC_DAPM_PRE_PMD),
	SND_SOC_DAPM_OUTPUT("HPOUT"),
	SND_SOC_DAPM_OUTPUT("RCVOUT"),

	/* capture, analog half */
	SND_SOC_DAPM_INPUT("AIN0"),
	SND_SOC_DAPM_INPUT("AIN1"),
	SND_SOC_DAPM_INPUT("AIN2"),
	SND_SOC_DAPM_SUPPLY_S("MICBIAS0", SUPPLY_SEQ_MIC_BIAS, MT6369_AUDENC_ANA_CON17,
			      MICBIAS_ON_SFT, 0, mt6369_micbias0_event, SND_SOC_DAPM_PRE_PMU),
	SND_SOC_DAPM_SUPPLY_S("MICBIAS1", SUPPLY_SEQ_MIC_BIAS, MT6369_AUDENC_ANA_CON19,
			      MICBIAS_ON_SFT, 0, mt6369_micbias1_event, SND_SOC_DAPM_PRE_PMU),
	SND_SOC_DAPM_MUX("Input Select", SND_SOC_NOPM, 0, 0, &mt6369_input_control),
	SND_SOC_DAPM_SUPPLY_S("ADC_CLKGEN", SUPPLY_SEQ_ADC_CLKGEN, SND_SOC_NOPM, 0, 0,
			      mt6369_adc_clkgen_event,
			      SND_SOC_DAPM_PRE_PMU | SND_SOC_DAPM_POST_PMD),
	SND_SOC_DAPM_SUPPLY_S("PGA_EN", SUPPLY_SEQ_PGA, MT6369_AUDENC_ANA_CON0, PREAMPL_ON_SFT, 0,
			      mt6369_pga_event, SND_SOC_DAPM_POST_PMU),
	SND_SOC_DAPM_SUPPLY_S("ADC_EN", SUPPLY_SEQ_ADC, MT6369_AUDENC_ANA_CON1, ADCL_PWRUP_SFT, 0,
			      mt6369_adc_event, SND_SOC_DAPM_POST_PMU),
	SND_SOC_DAPM_ADC("ADC", NULL, SND_SOC_NOPM, 0, 0),

	/* capture, digital half */
	SND_SOC_DAPM_SUPPLY_S("UL_PADS", SUPPLY_SEQ_GPIO, SND_SOC_NOPM, 0, 0,
			      mt6369_capture_pads_event,
			      SND_SOC_DAPM_PRE_PMU | SND_SOC_DAPM_POST_PMD),
	SND_SOC_DAPM_SUPPLY_S("ADC_CK", SUPPLY_SEQ_AUD_TOP, MT6369_AUDIO_TOP_CON0,
			      PDN_ADC_CTL_SFT, 1, NULL, 0),
	SND_SOC_DAPM_SUPPLY_S("ADDA6_ADC_CK", SUPPLY_SEQ_AUD_TOP, MT6369_AUDIO_TOP_CON0,
			      PDN_ADDA6_ADC_CTL_SFT, 1, NULL, 0),
	SND_SOC_DAPM_SUPPLY_S("MTKAIF_TX", SUPPLY_SEQ_MTKAIF, SND_SOC_NOPM, 0, 0,
			      mt6369_mtkaif_tx_event, SND_SOC_DAPM_PRE_PMU | SND_SOC_DAPM_POST_PMD),
	SND_SOC_DAPM_SUPPLY_S("UL_SRC", SUPPLY_SEQ_UL_SRC, MT6369_AFE_UL_SRC_CON1, UL_SRC_ON_SFT,
			      0, NULL, 0),
	SND_SOC_DAPM_AIF_OUT("AIF1TX", "AIF1 Capture", 0, SND_SOC_NOPM, 0, 0),
};

static const struct snd_soc_dapm_route mt6369_routes[] = {
	{ "AIF1RX", NULL, "dcxo" },
	{ "AIF1RX", NULL, "AUDGLB" },
	{ "AIF1RX", NULL, "CLKSQ" },
	{ "AIF1RX", NULL, "AUDIF_CK" },
	{ "AIF1RX", NULL, "AUD_CK" },
	{ "AIF1RX", NULL, "PWR_CLK" },
	{ "AIF1RX", NULL, "PREDIST_CK" },
	{ "AIF1RX", NULL, "AFE_CK" },
	{ "AIF1RX", NULL, "AFE_ON" },
	{ "AIF1RX", NULL, "DL_PADS" },
	{ "AIF1RX", NULL, "DAC_CK" },
	{ "AIF1RX", NULL, "SDM_FIFO_CLK" },
	{ "AIF1RX", NULL, "SDM" },
	{ "AIF1RX", NULL, "DL_SRC" },

	{ "DAC", NULL, "AIF1RX" },
	{ "DAC", NULL, "AUDNCP_CK" },
	{ "DAC", NULL, "ZCD13M_CK" },
	{ "DAC", NULL, "NCP" },
	{ "DAC", NULL, "ESD_RESIST" },
	{ "DAC", NULL, "VA33REFGEN" },
	{ "DAC", NULL, "LCLDO_SENSE" },
	{ "DAC", NULL, "HCLDO_SENSE" },
	{ "DAC", NULL, "LCLDO" },
	{ "DAC", NULL, "HCLDO" },
	{ "DAC", NULL, "NV_REGULATOR" },
	{ "DAC", NULL, "IBIST" },

	{ "Output Select", NULL, "DAC" },
	{ "Headphone Driver", "Headphone", "Output Select" },
	{ "Earpiece Driver", "Earpiece", "Output Select" },
	{ "HPOUT", NULL, "Headphone Driver" },
	{ "RCVOUT", NULL, "Earpiece Driver" },

	{ "AIN0", NULL, "MICBIAS0" },
	{ "AIN1", NULL, "MICBIAS1" },
	{ "AIN2", NULL, "MICBIAS0" },
	{ "Input Select", "AIN0", "AIN0" },
	{ "Input Select", "AIN1", "AIN1" },
	{ "Input Select", "AIN2", "AIN2" },

	{ "ADC", NULL, "Input Select" },
	{ "ADC", NULL, "ADC_CLKGEN" },
	{ "ADC", NULL, "PGA_EN" },
	{ "ADC", NULL, "ADC_EN" },

	{ "AIF1TX", NULL, "ADC" },
	{ "AIF1TX", NULL, "dcxo" },
	{ "AIF1TX", NULL, "AUDGLB" },
	{ "AIF1TX", NULL, "CLKSQ" },
	{ "AIF1TX", NULL, "AUDIF_CK" },
	{ "AIF1TX", NULL, "AUD_CK" },
	{ "AIF1TX", NULL, "PWR_CLK" },
	{ "AIF1TX", NULL, "PREDIST_CK" },
	{ "AIF1TX", NULL, "AFE_CK" },
	{ "AIF1TX", NULL, "AFE_ON" },
	{ "AIF1TX", NULL, "UL_PADS" },
	{ "AIF1TX", NULL, "ADC_CK" },
	{ "AIF1TX", NULL, "ADDA6_ADC_CK" },
	{ "AIF1TX", NULL, "MTKAIF_TX" },
	{ "AIF1TX", NULL, "UL_SRC" },
};

#define MT6369_FORMATS	(SNDRV_PCM_FMTBIT_S16_LE | SNDRV_PCM_FMTBIT_S24_LE | \
			 SNDRV_PCM_FMTBIT_S32_LE)

static struct snd_soc_dai_driver mt6369_dai = {
	.name = MT6369_CODEC_DAI,
	.playback = {
		.stream_name = "AIF1 Playback",
		.channels_min = 1,
		.channels_max = 2,
		.rates = SNDRV_PCM_RATE_8000_48000 | SNDRV_PCM_RATE_96000 | SNDRV_PCM_RATE_192000,
		.formats = MT6369_FORMATS,
	},
	.capture = {
		.stream_name = "AIF1 Capture",
		.channels_min = 1,
		.channels_max = 2,
		.rates = SNDRV_PCM_RATE_8000 | SNDRV_PCM_RATE_16000 | SNDRV_PCM_RATE_32000 |
			 SNDRV_PCM_RATE_48000,
		.formats = MT6369_FORMATS,
	},
};

static const struct reg_sequence mt6369_init_regs[] = {
	/* pads: Schmitt trigger, 4 mA; clock and sync from the SoC stay connected */
	{ MT6369_SMT_CON2, 0xfc },
	{ MT6369_SMT_CON3, 0x0f },
	{ MT6369_DRV_CON3, 0x88 },
	{ MT6369_DRV_CON4, 0x88 },
	{ MT6369_DRV_CON5, 0x88 },
	{ MT6369_DRV_CON6, 0x88 },
	{ MT6369_GPIO_MODE4_CLR, 0x38 },
	{ MT6369_GPIO_MODE4_SET, 0x08 },
	{ MT6369_GPIO_MODE6_CLR, 0x07 },
	{ MT6369_GPIO_MODE6_SET, 0x01 },
	/* all outputs open, without short-circuit protection */
	{ MT6369_AUDDEC_ANA_CON1, 0x30 },
	{ MT6369_AUDDEC_ANA_CON10, 0x10 },
	{ MT6369_AUDDEC_ANA_CON12, 0x10 },
	/* bias currents of the drivers */
	{ MT6369_AUDDEC_ANA_CON21, 0x22 },
	{ MT6369_AUDDEC_ANA_CON23, 0x55 },
	/* the one ADC feeds both channels */
	{ MT6369_AFE_MTKAIF_MUX_CFG0, 0x00 },
};

static int mt6369_component_probe(struct snd_soc_component *component)
{
	struct mt6369_priv *priv = snd_soc_component_get_drvdata(component);
	int ret;

	snd_soc_component_init_regmap(component, priv->regmap);

	ret = clk_prepare_enable(priv->clk);
	if (ret)
		return ret;

	ret = regmap_multi_reg_write(priv->regmap, mt6369_init_regs, ARRAY_SIZE(mt6369_init_regs));
	if (ret)
		goto out;

	regmap_clear_bits(priv->regmap, MT6369_AUDENC_ANA_CON12, CLKSQ_IN_SEL_TEST);
	regmap_clear_bits(priv->regmap, MT6369_AUDENC_ANA_CON0,
			  PREAMPL_DCCEN | PREAMPL_DCPRECHARGE);
	regmap_update_bits(priv->regmap, MT6369_AUDENC_ANA_CON1, ADCL_INPUTSEL_MASK,
			   ADCL_INPUTSEL_PREAMP);
	mt6369_playback_pads(priv, false);
	mt6369_capture_pads(priv, false);
	mt6369_zcd(priv, ZCD_MUX_OFF);
out:
	clk_disable_unprepare(priv->clk);
	return ret;
}

static const struct snd_soc_component_driver mt6369_component = {
	.probe = mt6369_component_probe,
	.controls = mt6369_controls,
	.num_controls = ARRAY_SIZE(mt6369_controls),
	.dapm_widgets = mt6369_widgets,
	.num_dapm_widgets = ARRAY_SIZE(mt6369_widgets),
	.dapm_routes = mt6369_routes,
	.num_dapm_routes = ARRAY_SIZE(mt6369_routes),
	.endianness = 1,
};

static int mt6369_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;
	struct mt6369_priv *priv;
	int ret;

	priv = devm_kzalloc(dev, sizeof(*priv), GFP_KERNEL);
	if (!priv)
		return -ENOMEM;

	priv->dev = dev;
	priv->gain[OUTPUT_HEADPHONE] = 8;	/* 0 dB */
	priv->gain[OUTPUT_EARPIECE] = 8;
	platform_set_drvdata(pdev, priv);

	priv->regmap = dev_get_regmap(dev->parent, NULL);
	if (!priv->regmap)
		return -ENODEV;

	priv->clk = devm_clk_get(dev, "dcxo");
	if (IS_ERR(priv->clk))
		return dev_err_probe(dev, PTR_ERR(priv->clk), "no clock\n");

	ret = devm_regulator_get_enable(dev, "vaud28");
	if (ret)
		return dev_err_probe(dev, ret, "no supply\n");

	return devm_snd_soc_register_component(dev, &mt6369_component, &mt6369_dai, 1);
}

static const struct of_device_id mt6369_of_match[] = {
	{ .compatible = "mediatek,mt6369-codec" },
	{ }
};
MODULE_DEVICE_TABLE(of, mt6369_of_match);

static struct platform_driver mt6369_driver = {
	.driver = {
		.name = "mt6369-codec",
		.of_match_table = mt6369_of_match,
	},
	.probe = mt6369_probe,
};
module_platform_driver(mt6369_driver);

MODULE_DESCRIPTION("MediaTek MT6369 PMIC audio codec driver");
MODULE_LICENSE("GPL");
