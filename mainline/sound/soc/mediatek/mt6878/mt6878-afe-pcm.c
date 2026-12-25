// SPDX-License-Identifier: GPL-2.0
/*
 * MediaTek MT6878 audio front end (AFE)
 *
 * Playback from memory (DL0) to the I2S port 4, where phones have their speaker amplifier, and
 * to the DACs of the PMIC (ADDA); capture from the ADCs of the PMIC to memory (UL0). Everything
 * runs at 48 kHz.
 *
 * The I2S port's bit and frame clock leave the SoC on the pins of the input half (I2SIN4), so
 * both halves run for playback, from APLL2. The PMIC runs from the 26 MHz clock.
 *
 * Based on the vendor driver, Copyright (c) 2023 MediaTek Inc.
 */

#include <linux/arm-smccc.h>
#include <linux/bitfield.h>
#include <linux/clk.h>
#include <linux/delay.h>
#include <linux/dma-mapping.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/platform_device.h>
#include <linux/pm_runtime.h>
#include <linux/regmap.h>
#include <linux/soc/mediatek/mtk_sip_svc.h>

#include <sound/pcm_params.h>
#include <sound/soc.h>

#include "mtk-afe-fe-dai.h"
#include "mtk-afe-platform-driver.h"
#include "mtk-base-afe.h"

#include "mt6878-reg.h"

#define MT6878_RATE		48000
#define MT6878_RATE_CODE	10	/* 48 kHz, for memory interfaces and interrupts */
#define MT6878_PBUF_256_BYTES	3

/* a memory interface and its interrupt have the same number */
enum {
	MT6878_MEMIF_DL0,
	MT6878_MEMIF_VUL0,
	MT6878_MEMIF_NUM,
	MT6878_DAI_I2S4 = MT6878_MEMIF_NUM,
	MT6878_DAI_ADDA,
};

enum {
	SUPPLY_SEQ_APLL,
	SUPPLY_SEQ_I2S,
	SUPPLY_SEQ_ADDA = SUPPLY_SEQ_APLL,
	SUPPLY_SEQ_ADDA_DL,
	SUPPLY_SEQ_ADDA_PAD_TOP,
	SUPPLY_SEQ_ADDA_MTKAIF,
	SUPPLY_SEQ_ADDA_UL = 7,
};

/* on whenever the AFE is, and on while something needs a clock from APLL2 */
static const char * const mt6878_main_clks[] = { "intbus", "h", "slv", "mst", "intbus-peri" };
static const char * const mt6878_apll_clks[] = { "apll2", "engen2" };

struct mt6878_afe {
	struct clk_bulk_data main_clks[ARRAY_SIZE(mt6878_main_clks)];
	struct clk_bulk_data apll_clks[ARRAY_SIZE(mt6878_apll_clks)];
};

static const struct snd_pcm_hardware mt6878_afe_hardware = {
	.info = SNDRV_PCM_INFO_MMAP | SNDRV_PCM_INFO_MMAP_VALID | SNDRV_PCM_INFO_INTERLEAVED |
		SNDRV_PCM_INFO_NO_PERIOD_WAKEUP,
	.formats = SNDRV_PCM_FMTBIT_S16_LE | SNDRV_PCM_FMTBIT_S24_LE | SNDRV_PCM_FMTBIT_S32_LE,
	.period_bytes_min = 96,
	.period_bytes_max = 4 * 48 * 1024,
	.periods_min = 2,
	.periods_max = 256,
	.buffer_bytes_max = 256 * 1024,
};

static const struct mtk_base_memif_data mt6878_memif_data[MT6878_MEMIF_NUM] = {
	[MT6878_MEMIF_DL0] = {
		.name = "DL0",
		.id = MT6878_MEMIF_DL0,
		.reg_ofs_base = AFE_DL0_BASE,
		.reg_ofs_cur = AFE_DL0_CUR,
		.reg_ofs_end = AFE_DL0_END,
		.reg_ofs_base_msb = AFE_DL0_BASE_MSB,
		.reg_ofs_cur_msb = AFE_DL0_CUR_MSB,
		.reg_ofs_end_msb = AFE_DL0_END_MSB,
		.fs_reg = AFE_DL0_CON0,
		.fs_shift = AFE_DL_FS_SFT,
		.fs_maskbit = AFE_DL_FS_MASK,
		.mono_reg = AFE_DL0_CON0,
		.mono_shift = AFE_DL_MONO_SFT,
		.enable_reg = AFE_DL0_CON0,
		.enable_shift = AFE_DL_ON_SFT,
		.hd_reg = AFE_DL0_CON0,
		.hd_shift = AFE_DL_HD_SFT,
		.hd_align_reg = AFE_DL0_CON0,
		.hd_align_mshift = AFE_DL_HALIGN_SFT,
		.agent_disable_reg = -1,
		.agent_disable_shift = -1,
		.msb_reg = -1,
		.msb_shift = -1,
		.pbuf_reg = AFE_DL0_CON0,
		.pbuf_mask = 0x3,
		.pbuf_shift = AFE_DL_PBUF_SFT,
		.minlen_reg = AFE_DL0_CON0,
		.minlen_mask = 0x3,
		.minlen_shift = AFE_DL_MINLEN_SFT,
	},
	[MT6878_MEMIF_VUL0] = {
		.name = "VUL0",
		.id = MT6878_MEMIF_VUL0,
		.reg_ofs_base = AFE_VUL0_BASE,
		.reg_ofs_cur = AFE_VUL0_CUR,
		.reg_ofs_end = AFE_VUL0_END,
		.reg_ofs_base_msb = AFE_VUL0_BASE_MSB,
		.reg_ofs_cur_msb = AFE_VUL0_CUR_MSB,
		.reg_ofs_end_msb = AFE_VUL0_END_MSB,
		.fs_reg = AFE_VUL0_CON0,
		.fs_shift = AFE_DL_FS_SFT,
		.fs_maskbit = AFE_DL_FS_MASK,
		.mono_reg = AFE_VUL0_CON0,
		.mono_shift = AFE_DL_MONO_SFT,
		.enable_reg = AFE_VUL0_CON0,
		.enable_shift = AFE_DL_ON_SFT,
		.hd_reg = AFE_VUL0_CON0,
		.hd_shift = AFE_DL_HD_SFT,
		.hd_align_reg = AFE_VUL0_CON0,
		.hd_align_mshift = AFE_DL_HALIGN_SFT,
		.agent_disable_reg = -1,
		.agent_disable_shift = -1,
		.msb_reg = -1,
		.msb_shift = -1,
		.minlen_reg = AFE_VUL0_CON0,
		.minlen_mask = 0x3,
		.minlen_shift = AFE_DL_MINLEN_SFT,
	},
};

#define MT6878_IRQ(n)						\
	[n] = {							\
		.id = n,					\
		.irq_cnt_reg = AFE_IRQ_MCU_CFG1(n),		\
		.irq_cnt_shift = 0,				\
		.irq_cnt_maskbit = AFE_IRQ_CNT_MASK,		\
		.irq_fs_reg = AFE_IRQ_MCU_CFG0(n),		\
		.irq_fs_shift = AFE_IRQ_MCU_FS_SFT,		\
		.irq_fs_maskbit = AFE_IRQ_MCU_FS_MASK,		\
		.irq_en_reg = AFE_IRQ_MCU_CFG0(n),		\
		.irq_en_shift = AFE_IRQ_MCU_ON_SFT,		\
		.irq_clr_reg = -1, /* see mt6878_afe_clear_irq() */ \
	}

static const struct mtk_base_irq_data mt6878_irq_data[MT6878_MEMIF_NUM] = {
	MT6878_IRQ(MT6878_MEMIF_DL0),
	MT6878_IRQ(MT6878_MEMIF_VUL0),
};

static int mt6878_afe_fs(struct snd_pcm_substream *substream, unsigned int rate)
{
	return rate == MT6878_RATE ? MT6878_RATE_CODE : -EINVAL;
}

static int mt6878_afe_pbuf_size(struct snd_pcm_substream *substream)
{
	return MT6878_PBUF_256_BYTES;
}

/*
 * I2S port 4 in standard I2S format, 48 kHz with two slots of 32 bits, clocked by APLL2. The
 * remaining fields (clock divider, sample points) are the vendor driver's values for this case.
 */
static const struct reg_sequence mt6878_i2s4_regs[] = {
	{ ETDM_IN4_CON0, 0x109ff802 },
	{ ETDM_IN4_CON1, 0x80098485 },
	{ ETDM_IN4_CON2, 0x0410c462 },
	{ ETDM_IN4_CON3, 0x15f80000 },
	{ ETDM_IN4_CON4, 0x00a00100 },
	{ ETDM_IN4_CON8, 0x40004000 },
	{ ETDM_IN4_CON9, 0x00001800 },
	{ ETDM_OUT4_CON0, 0x109ff800 },
	{ ETDM_OUT4_CON1, 0x200184c5 },
	{ ETDM_OUT4_CON2, 0x04f00406 },
	{ ETDM_OUT4_CON4, 0x0a000445 },
};

static int mt6878_i2s4_hw_params(struct snd_pcm_substream *substream,
				 struct snd_pcm_hw_params *params, struct snd_soc_dai *dai)
{
	struct mtk_base_afe *afe = snd_soc_dai_get_drvdata(dai);
	int ret;

	if (snd_soc_dai_active(dai) > 1)
		return 0;

	/* the output takes its clocks from the input half (0), which makes them itself (8) */
	ret = regmap_update_bits(afe->regmap, ETDM_4_7_COWORK_CON0,
				 ETDM_IN4_SLAVE_SEL | ETDM_OUT4_SLAVE_SEL,
				 FIELD_PREP(ETDM_IN4_SLAVE_SEL, 8));
	if (ret)
		return ret;

	return regmap_multi_reg_write(afe->regmap, mt6878_i2s4_regs, ARRAY_SIZE(mt6878_i2s4_regs));
}

static int mt6878_i2s4_set_fmt(struct snd_soc_dai *dai, unsigned int fmt)
{
	if ((fmt & SND_SOC_DAIFMT_FORMAT_MASK) != SND_SOC_DAIFMT_I2S ||
	    (fmt & SND_SOC_DAIFMT_INV_MASK) != SND_SOC_DAIFMT_NB_NF ||
	    (fmt & SND_SOC_DAIFMT_CLOCK_PROVIDER_MASK) != SND_SOC_DAIFMT_BP_FP)
		return -EINVAL;

	return 0;
}

static const struct snd_soc_dai_ops mt6878_i2s4_ops = {
	.hw_params = mt6878_i2s4_hw_params,
	.set_fmt = mt6878_i2s4_set_fmt,
};

/* 48 kHz, 8 times oversampled, -0.3 dB; the modulator's values are the vendor driver's */
static const struct reg_sequence mt6878_adda_dl_regs[] = {
	{ AFE_ADDA_DL_PREDIS_CON0, 0x00000000 },
	{ AFE_ADDA_DL_PREDIS_CON1, 0x00000000 },
	{ AFE_ADDA_DL_SRC_CON0, 0x0a0c1802 },
	{ AFE_ADDA_DL_SRC_CON1, 0xf74ff74f },
	{ AFE_ADDA_DL_SDM_DCCOMP_CON, 0x4000701d },
	{ AFE_ADDA_DL_SDM_AUTO_RESET_CON, 0x00190000 },
};

/* 48 kHz with a high-pass filter at 35 Hz */
static const struct reg_sequence mt6878_adda_ul_regs[] = {
	{ AFE_ADDA_UL0_IIR_COEF_02_01, 0x00000000 },
	{ AFE_ADDA_UL0_IIR_COEF_04_03, 0x00003fb8 },
	{ AFE_ADDA_UL0_IIR_COEF_06_05, 0x3fb80000 },
	{ AFE_ADDA_UL0_IIR_COEF_08_07, 0x3fb80000 },
	{ AFE_ADDA_UL0_IIR_COEF_10_09, 0x0000c048 },
	{ AFE_ADDA_UL0_SRC_CON0, 0x00060400 },
};

static int mt6878_adda_hw_params(struct snd_pcm_substream *substream,
				 struct snd_pcm_hw_params *params, struct snd_soc_dai *dai)
{
	struct mtk_base_afe *afe = snd_soc_dai_get_drvdata(dai);
	int ret;

	/* writing the registers again would stop a running stream */
	if (snd_soc_dai_stream_active(dai, substream->stream) > 1)
		return 0;

	if (substream->stream == SNDRV_PCM_STREAM_PLAYBACK)
		return regmap_multi_reg_write(afe->regmap, mt6878_adda_dl_regs,
					      ARRAY_SIZE(mt6878_adda_dl_regs));

	ret = regmap_clear_bits(afe->regmap, AFE_MTKAIF0_RX_CFG0, AFE_MTKAIF0_RX_DMIC);
	if (ret)
		return ret;

	return regmap_multi_reg_write(afe->regmap, mt6878_adda_ul_regs,
				      ARRAY_SIZE(mt6878_adda_ul_regs));
}

static const struct snd_soc_dai_ops mt6878_adda_ops = {
	.hw_params = mt6878_adda_hw_params,
};

static struct snd_soc_dai_driver mt6878_afe_dais[] = {
	{
		.name = "DL0",
		.id = MT6878_MEMIF_DL0,
		.playback = {
			.stream_name = "DL0",
			.channels_min = 1,
			.channels_max = 2,
			.rates = SNDRV_PCM_RATE_48000,
			.formats = SNDRV_PCM_FMTBIT_S16_LE | SNDRV_PCM_FMTBIT_S24_LE |
				   SNDRV_PCM_FMTBIT_S32_LE,
		},
		.ops = &mtk_afe_fe_ops,
	}, {
		.name = "UL0",
		.id = MT6878_MEMIF_VUL0,
		.capture = {
			.stream_name = "UL0",
			.channels_min = 1,
			.channels_max = 2,
			.rates = SNDRV_PCM_RATE_48000,
			.formats = SNDRV_PCM_FMTBIT_S16_LE | SNDRV_PCM_FMTBIT_S24_LE |
				   SNDRV_PCM_FMTBIT_S32_LE,
		},
		.ops = &mtk_afe_fe_ops,
	}, {
		.name = "I2SOUT4",
		.id = MT6878_DAI_I2S4,
		.playback = {
			.stream_name = "I2SOUT4",
			.channels_min = 2,
			.channels_max = 2,
			.rates = SNDRV_PCM_RATE_48000,
			.formats = SNDRV_PCM_FMTBIT_S32_LE,
		},
		.ops = &mt6878_i2s4_ops,
	}, {
		.name = "ADDA",
		.id = MT6878_DAI_ADDA,
		.playback = {
			.stream_name = "ADDA Playback",
			.channels_min = 1,
			.channels_max = 2,
			.rates = SNDRV_PCM_RATE_48000,
			.formats = SNDRV_PCM_FMTBIT_S32_LE,
		},
		.capture = {
			.stream_name = "ADDA Capture",
			.channels_min = 1,
			.channels_max = 2,
			.rates = SNDRV_PCM_RATE_48000,
			.formats = SNDRV_PCM_FMTBIT_S32_LE,
		},
		.ops = &mt6878_adda_ops,
	},
};

static int mt6878_apll2_event(struct snd_soc_dapm_widget *w, struct snd_kcontrol *kcontrol,
			      int event)
{
	struct snd_soc_component *component = snd_soc_dapm_to_component(w->dapm);
	struct mtk_base_afe *afe = snd_soc_component_get_drvdata(component);
	struct mt6878_afe *priv = afe->platform_priv;
	int ret;

	switch (event) {
	case SND_SOC_DAPM_PRE_PMU:
		ret = clk_bulk_prepare_enable(ARRAY_SIZE(priv->apll_clks), priv->apll_clks);
		if (ret)
			return ret;

		/* the tuner keeps the PLL in step with the 26 MHz clock */
		regmap_update_bits(afe->regmap, AFE_APLL2_TUNER_CFG, AFE_APLL2_TUNER_MASK,
				   AFE_APLL2_TUNER_48K);
		regmap_set_bits(afe->regmap, AFE_APLL2_TUNER_CFG, AFE_APLL2_TUNER_EN);
		regmap_set_bits(afe->regmap, AUDIO_ENGEN_CON0, AUDIO_APLL2_EN_ON);
		return 0;
	case SND_SOC_DAPM_POST_PMD:
		regmap_clear_bits(afe->regmap, AUDIO_ENGEN_CON0, AUDIO_APLL2_EN_ON);
		regmap_clear_bits(afe->regmap, AFE_APLL2_TUNER_CFG, AFE_APLL2_TUNER_EN);
		clk_bulk_disable_unprepare(ARRAY_SIZE(priv->apll_clks), priv->apll_clks);
		return 0;
	default:
		return 0;
	}
}

/* protocol 2 with a clock of its own from the PMIC */
static int mt6878_pad_top_event(struct snd_soc_dapm_widget *w, struct snd_kcontrol *kcontrol,
				int event)
{
	struct snd_soc_component *component = snd_soc_dapm_to_component(w->dapm);
	struct mtk_base_afe *afe = snd_soc_component_get_drvdata(component);

	return regmap_write(afe->regmap, AFE_AUD_PAD_TOP_CFG0, AUD_PAD_TOP_PROTOCOL_2_P2);
}

static int mt6878_mtkaif_event(struct snd_soc_dapm_widget *w, struct snd_kcontrol *kcontrol,
			       int event)
{
	struct snd_soc_component *component = snd_soc_dapm_to_component(w->dapm);
	struct mtk_base_afe *afe = snd_soc_component_get_drvdata(component);

	/* protocol 2 and the clock inverted, as in the calibration */
	return regmap_write(afe->regmap, AFE_MTKAIF0_CFG0, 0x80010000);
}

static int mt6878_adda_stop_event(struct snd_soc_dapm_widget *w, struct snd_kcontrol *kcontrol,
				  int event)
{
	/* the last sample still has to pass before the AFE may stop */
	usleep_range(125, 150);
	return 0;
}

static const struct snd_kcontrol_new mt6878_i2sout4_ch1_mix[] = {
	SOC_DAPM_SINGLE_AUTODISABLE("DL0_CH1", AFE_CONN116_1, I_DL0_CH1, 1, 0),
};

static const struct snd_kcontrol_new mt6878_i2sout4_ch2_mix[] = {
	SOC_DAPM_SINGLE_AUTODISABLE("DL0_CH2", AFE_CONN117_1, I_DL0_CH2, 1, 0),
};

static const struct snd_kcontrol_new mt6878_adda_dl_ch1_mix[] = {
	SOC_DAPM_SINGLE_AUTODISABLE("DL0_CH1", AFE_CONN014_1, I_DL0_CH1, 1, 0),
};

static const struct snd_kcontrol_new mt6878_adda_dl_ch2_mix[] = {
	SOC_DAPM_SINGLE_AUTODISABLE("DL0_CH2", AFE_CONN015_1, I_DL0_CH2, 1, 0),
};

static const struct snd_kcontrol_new mt6878_ul0_ch1_mix[] = {
	SOC_DAPM_SINGLE_AUTODISABLE("ADDA_UL_CH1", AFE_CONN018_0, I_ADDA_UL_CH1, 1, 0),
};

static const struct snd_kcontrol_new mt6878_ul0_ch2_mix[] = {
	SOC_DAPM_SINGLE_AUTODISABLE("ADDA_UL_CH2", AFE_CONN019_0, I_ADDA_UL_CH2, 1, 0),
};

static const struct snd_soc_dapm_widget mt6878_afe_widgets[] = {
	SND_SOC_DAPM_MIXER("I2SOUT4_CH1", SND_SOC_NOPM, 0, 0,
			   mt6878_i2sout4_ch1_mix, ARRAY_SIZE(mt6878_i2sout4_ch1_mix)),
	SND_SOC_DAPM_MIXER("I2SOUT4_CH2", SND_SOC_NOPM, 0, 0,
			   mt6878_i2sout4_ch2_mix, ARRAY_SIZE(mt6878_i2sout4_ch2_mix)),
	SND_SOC_DAPM_MIXER("ADDA_DL_CH1", SND_SOC_NOPM, 0, 0,
			   mt6878_adda_dl_ch1_mix, ARRAY_SIZE(mt6878_adda_dl_ch1_mix)),
	SND_SOC_DAPM_MIXER("ADDA_DL_CH2", SND_SOC_NOPM, 0, 0,
			   mt6878_adda_dl_ch2_mix, ARRAY_SIZE(mt6878_adda_dl_ch2_mix)),
	SND_SOC_DAPM_MIXER("UL0_CH1", SND_SOC_NOPM, 0, 0,
			   mt6878_ul0_ch1_mix, ARRAY_SIZE(mt6878_ul0_ch1_mix)),
	SND_SOC_DAPM_MIXER("UL0_CH2", SND_SOC_NOPM, 0, 0,
			   mt6878_ul0_ch2_mix, ARRAY_SIZE(mt6878_ul0_ch2_mix)),
	SND_SOC_DAPM_SUPPLY_S("APLL2", SUPPLY_SEQ_APLL, SND_SOC_NOPM, 0, 0, mt6878_apll2_event,
			      SND_SOC_DAPM_PRE_PMU | SND_SOC_DAPM_POST_PMD),
	SND_SOC_DAPM_SUPPLY_S("I2SIN4_EN", SUPPLY_SEQ_I2S, ETDM_IN4_CON0, ETDM_EN_SFT, 0, NULL, 0),
	SND_SOC_DAPM_SUPPLY_S("I2SOUT4_EN", SUPPLY_SEQ_I2S, ETDM_OUT4_CON0, ETDM_EN_SFT, 0,
			      NULL, 0),
	SND_SOC_DAPM_SUPPLY_S("ADDA_EN", SUPPLY_SEQ_ADDA, AUDIO_ENGEN_CON0,
			      AUDIO_F3P25M_EN_ON_SFT, 0, NULL, 0),
	SND_SOC_DAPM_SUPPLY_S("ADDA_DL_EN", SUPPLY_SEQ_ADDA_DL, AFE_ADDA_DL_SRC_CON0,
			      ADDA_SRC_ON_SFT, 0, mt6878_adda_stop_event, SND_SOC_DAPM_POST_PMD),
	SND_SOC_DAPM_SUPPLY_S("ADDA_PAD_TOP", SUPPLY_SEQ_ADDA_PAD_TOP, AFE_AUD_PAD_TOP_CFG0,
			      AUD_PAD_TOP_RX_FIFO_ON_SFT, 0, mt6878_pad_top_event,
			      SND_SOC_DAPM_PRE_PMU),
	SND_SOC_DAPM_SUPPLY_S("ADDA_MTKAIF", SUPPLY_SEQ_ADDA_MTKAIF, SND_SOC_NOPM, 0, 0,
			      mt6878_mtkaif_event, SND_SOC_DAPM_PRE_PMU),
	SND_SOC_DAPM_SUPPLY_S("ADDA_UL_EN", SUPPLY_SEQ_ADDA_UL, AFE_ADDA_UL0_SRC_CON0,
			      ADDA_SRC_ON_SFT, 0, mt6878_adda_stop_event, SND_SOC_DAPM_POST_PMD),
};

static const struct snd_soc_dapm_route mt6878_afe_routes[] = {
	{ "I2SOUT4_CH1", "DL0_CH1", "DL0" },
	{ "I2SOUT4_CH2", "DL0_CH2", "DL0" },
	{ "I2SOUT4", NULL, "I2SOUT4_CH1" },
	{ "I2SOUT4", NULL, "I2SOUT4_CH2" },
	{ "I2SOUT4", NULL, "APLL2" },
	{ "I2SOUT4", NULL, "I2SIN4_EN" },
	{ "I2SOUT4", NULL, "I2SOUT4_EN" },

	{ "ADDA_DL_CH1", "DL0_CH1", "DL0" },
	{ "ADDA_DL_CH2", "DL0_CH2", "DL0" },
	{ "ADDA Playback", NULL, "ADDA_DL_CH1" },
	{ "ADDA Playback", NULL, "ADDA_DL_CH2" },
	{ "ADDA Playback", NULL, "ADDA_EN" },
	{ "ADDA Playback", NULL, "ADDA_DL_EN" },
	{ "ADDA Playback", NULL, "ADDA_PAD_TOP" },

	{ "UL0_CH1", "ADDA_UL_CH1", "ADDA Capture" },
	{ "UL0_CH2", "ADDA_UL_CH2", "ADDA Capture" },
	{ "UL0", NULL, "UL0_CH1" },
	{ "UL0", NULL, "UL0_CH2" },
	{ "ADDA Capture", NULL, "ADDA_EN" },
	{ "ADDA Capture", NULL, "ADDA_PAD_TOP" },
	{ "ADDA Capture", NULL, "ADDA_MTKAIF" },
	{ "ADDA Capture", NULL, "ADDA_UL_EN" },
};

static int mt6878_afe_component_probe(struct snd_soc_component *component)
{
	struct mtk_base_afe *afe = snd_soc_component_get_drvdata(component);

	snd_soc_component_init_regmap(component, afe->regmap);
	return 0;
}

static const struct snd_soc_component_driver mt6878_afe_component = {
	.name = AFE_PCM_NAME,
	.probe = mt6878_afe_component_probe,
	.pcm_new = mtk_afe_pcm_new,
	.pointer = mtk_afe_pcm_pointer,
	.dapm_widgets = mt6878_afe_widgets,
	.num_dapm_widgets = ARRAY_SIZE(mt6878_afe_widgets),
	.dapm_routes = mt6878_afe_routes,
	.num_dapm_routes = ARRAY_SIZE(mt6878_afe_routes),
};

static bool mt6878_afe_volatile_reg(struct device *dev, unsigned int reg)
{
	switch (reg) {
	case AUDIO_TOP_CON0:
	case AUDIO_TOP_CON1:
	case AUDIO_TOP_CON2:
	case AUDIO_TOP_CON3:
	case AUDIO_TOP_CON4:
	case AUDIO_ENGEN_CON0_MON:
	case AFE_IRQ_MCU_STATUS:
	case AFE_DL0_CUR_MSB:
	case AFE_DL0_CUR:
	case AFE_VUL0_CUR_MSB:
	case AFE_VUL0_CUR:
		return true;
	default:
		return false;
	}
}

/* what DAPM and the mixer controls read while the AFE is off */
static const struct reg_default mt6878_afe_reg_defaults[] = {
	{ AUDIO_ENGEN_CON0, 0 },
	{ AFE_ADDA_DL_SRC_CON0, 0 },
	{ AFE_ADDA_UL0_SRC_CON0, 0 },
	{ AFE_AUD_PAD_TOP_CFG0, 0 },
	{ ETDM_IN4_CON0, 0 },
	{ ETDM_OUT4_CON0, 0 },
	{ AFE_CONN014_1, 0 },
	{ AFE_CONN015_1, 0 },
	{ AFE_CONN018_0, 0 },
	{ AFE_CONN019_0, 0 },
	{ AFE_CONN116_1, 0 },
	{ AFE_CONN117_1, 0 },
};

static const struct regmap_config mt6878_afe_regmap_config = {
	.reg_bits = 32,
	.reg_stride = 4,
	.val_bits = 32,
	.max_register = AFE_MAX_REGISTER,
	.volatile_reg = mt6878_afe_volatile_reg,
	.reg_defaults = mt6878_afe_reg_defaults,
	.num_reg_defaults = ARRAY_SIZE(mt6878_afe_reg_defaults),
	.cache_type = REGCACHE_MAPLE,
};

/* the interrupt is cleared by a change of these bits, not by their value */
static void mt6878_afe_clear_irq(struct mtk_base_afe *afe, int id)
{
	unsigned int val;

	if (!regmap_read(afe->regmap, AFE_IRQ_MCU_CFG1(id), &val))
		regmap_write(afe->regmap, AFE_IRQ_MCU_CFG1(id),
			     val ^ (AFE_IRQ_CLR | AFE_IRQ_MISS_CLR));
}

static irqreturn_t mt6878_afe_irq(int irq, void *data)
{
	struct mtk_base_afe *afe = data;
	unsigned long pending;
	unsigned int status;
	int i;

	if (regmap_read(afe->regmap, AFE_IRQ_MCU_STATUS, &status))
		return IRQ_NONE;

	pending = status & GENMASK(MT6878_MEMIF_NUM - 1, 0);
	if (!pending)
		return IRQ_NONE;

	for_each_set_bit(i, &pending, MT6878_MEMIF_NUM) {
		mt6878_afe_clear_irq(afe, i);
		if (afe->memif[i].substream)
			snd_pcm_period_elapsed(afe->memif[i].substream);
	}

	return IRQ_HANDLED;
}

/* the pins are left to ASoC, which switches them when streams open and close, in other threads */
static int mt6878_afe_runtime_suspend(struct device *dev)
{
	struct mtk_base_afe *afe = dev_get_drvdata(dev);
	struct mt6878_afe *priv = afe->platform_priv;
	unsigned int val;
	int i, ret;

	regmap_clear_bits(afe->regmap, AUDIO_ENGEN_CON0, AUDIO_26M_EN_ON);
	ret = regmap_read_poll_timeout(afe->regmap, AUDIO_ENGEN_CON0_MON, val,
				       !(val & AUDIO_26M_EN_ON), 20, 100 * USEC_PER_MSEC);
	if (ret)
		dev_warn(dev, "does not stop: %#x\n", val);

	for (i = 0; i < MT6878_MEMIF_NUM; i++)
		mt6878_afe_clear_irq(afe, i);

	regmap_write(afe->regmap, AUDIO_TOP_CON4, AUDIO_TOP_CON4_ALL_OFF);

	regcache_cache_only(afe->regmap, true);
	regcache_mark_dirty(afe->regmap);

	clk_bulk_disable_unprepare(ARRAY_SIZE(priv->main_clks), priv->main_clks);
	return 0;
}

static int mt6878_afe_runtime_resume(struct device *dev)
{
	struct mtk_base_afe *afe = dev_get_drvdata(dev);
	struct mt6878_afe *priv = afe->platform_priv;
	struct arm_smccc_res res;
	int ret;

	ret = clk_bulk_prepare_enable(ARRAY_SIZE(priv->main_clks), priv->main_clks);
	if (ret)
		return ret;

	/* the firmware sets which bus domain the memory interfaces belong to */
	arm_smccc_smc(MTK_SIP_AUDIO_CONTROL, MTK_AUDIO_SMC_OP_DOMAIN_SIDEBANDS,
		      0, 0, 0, 0, 0, 0, &res);

	regcache_cache_only(afe->regmap, false);

	/* all clock gates open, the clocks behind them are switched at their source */
	regmap_write(afe->regmap, AUDIO_TOP_CON4, 0);
	regmap_write(afe->regmap, AUDIO_TOP_CON0, 0);
	regmap_write(afe->regmap, AUDIO_TOP_CON1, 0);
	regmap_write(afe->regmap, AUDIO_TOP_CON2, 0);
	regmap_write(afe->regmap, AUDIO_TOP_CON3, 0);

	ret = regcache_sync(afe->regmap);
	if (ret)
		goto err;

	regmap_set_bits(afe->regmap, AFE_CBIP_CFG0, BIT(0));
	regmap_clear_bits(afe->regmap, AFE_MEMIF_CON0, CPU_HD_ALIGN);
	regmap_write(afe->regmap, AFE_IRQ_MCU_EN, GENMASK(MT6878_MEMIF_NUM - 1, 0));
	regmap_set_bits(afe->regmap, AUDIO_ENGEN_CON0, AUDIO_26M_EN_ON);
	return 0;

err:
	regcache_cache_only(afe->regmap, true);
	regcache_mark_dirty(afe->regmap);
	clk_bulk_disable_unprepare(ARRAY_SIZE(priv->main_clks), priv->main_clks);
	return ret;
}

static int mt6878_afe_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;
	struct arm_smccc_res res;
	struct mt6878_afe *priv;
	struct mtk_base_afe *afe;
	int i, irq, ret;

	ret = dma_set_mask_and_coherent(dev, DMA_BIT_MASK(34));
	if (ret)
		return ret;

	afe = devm_kzalloc(dev, sizeof(*afe), GFP_KERNEL);
	priv = devm_kzalloc(dev, sizeof(*priv), GFP_KERNEL);
	if (!afe || !priv)
		return -ENOMEM;

	afe->dev = dev;
	afe->platform_priv = priv;
	platform_set_drvdata(pdev, afe);

	afe->base_addr = devm_platform_ioremap_resource(pdev, 0);
	if (IS_ERR(afe->base_addr))
		return PTR_ERR(afe->base_addr);

	for (i = 0; i < ARRAY_SIZE(priv->main_clks); i++)
		priv->main_clks[i].id = mt6878_main_clks[i];
	for (i = 0; i < ARRAY_SIZE(priv->apll_clks); i++)
		priv->apll_clks[i].id = mt6878_apll_clks[i];

	ret = devm_clk_bulk_get(dev, ARRAY_SIZE(priv->main_clks), priv->main_clks);
	if (!ret)
		ret = devm_clk_bulk_get(dev, ARRAY_SIZE(priv->apll_clks), priv->apll_clks);
	if (ret)
		return dev_err_probe(dev, ret, "no clocks\n");

	/* no access before the first resume */
	afe->regmap = devm_regmap_init_mmio(dev, afe->base_addr, &mt6878_afe_regmap_config);
	if (IS_ERR(afe->regmap))
		return PTR_ERR(afe->regmap);
	regcache_cache_only(afe->regmap, true);
	regcache_mark_dirty(afe->regmap);

	afe->memif_32bit_supported = 1;
	afe->memif_size = MT6878_MEMIF_NUM;
	afe->memif = devm_kcalloc(dev, afe->memif_size, sizeof(*afe->memif), GFP_KERNEL);
	afe->irqs_size = MT6878_MEMIF_NUM;
	afe->irqs = devm_kcalloc(dev, afe->irqs_size, sizeof(*afe->irqs), GFP_KERNEL);
	if (!afe->memif || !afe->irqs)
		return -ENOMEM;

	mutex_init(&afe->irq_alloc_lock);
	for (i = 0; i < MT6878_MEMIF_NUM; i++) {
		afe->memif[i].data = &mt6878_memif_data[i];
		afe->memif[i].irq_usage = i;
		afe->memif[i].const_irq = 1;
		afe->irqs[i].irq_data = &mt6878_irq_data[i];
	}

	afe->mtk_afe_hardware = &mt6878_afe_hardware;
	afe->memif_fs = mt6878_afe_fs;
	afe->irq_fs = mt6878_afe_fs;
	afe->get_memif_pbuf_size = mt6878_afe_pbuf_size;

	irq = platform_get_irq(pdev, 0);
	if (irq < 0)
		return irq;

	ret = devm_request_irq(dev, irq, mt6878_afe_irq, 0, dev_name(dev), afe);
	if (ret)
		return ret;

	arm_smccc_smc(MTK_SIP_AUDIO_CONTROL, MTK_AUDIO_SMC_OP_INIT, 0, 0, 0, 0, 0, 0, &res);

	ret = devm_pm_runtime_enable(dev);
	if (ret)
		return ret;

	return devm_snd_soc_register_component(dev, &mt6878_afe_component, mt6878_afe_dais,
					       ARRAY_SIZE(mt6878_afe_dais));
}

static const struct dev_pm_ops mt6878_afe_pm_ops = {
	RUNTIME_PM_OPS(mt6878_afe_runtime_suspend, mt6878_afe_runtime_resume, NULL)
	SYSTEM_SLEEP_PM_OPS(pm_runtime_force_suspend, pm_runtime_force_resume)
};

static const struct of_device_id mt6878_afe_of_match[] = {
	{ .compatible = "mediatek,mt6878-afe" },
	{ }
};
MODULE_DEVICE_TABLE(of, mt6878_afe_of_match);

static struct platform_driver mt6878_afe_driver = {
	.driver = {
		.name = "mt6878-afe",
		.of_match_table = mt6878_afe_of_match,
		.pm = pm_ptr(&mt6878_afe_pm_ops),
	},
	.probe = mt6878_afe_probe,
};
module_platform_driver(mt6878_afe_driver);

MODULE_DESCRIPTION("MediaTek MT6878 audio front end driver");
MODULE_LICENSE("GPL");
