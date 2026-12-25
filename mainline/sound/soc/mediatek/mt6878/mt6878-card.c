// SPDX-License-Identifier: GPL-2.0
/*
 * Sound card of phones with the MediaTek MT6878
 *
 * The codecs come from the device tree, one dai-link node per port of the AFE.
 */

#include <linux/mfd/syscon.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/pinctrl/consumer.h>
#include <linux/platform_device.h>
#include <linux/pm_runtime.h>
#include <linux/regmap.h>

#include <sound/pcm_params.h>
#include <sound/soc.h>

#include "../../codecs/mt6369.h"
#include "mt6878-reg.h"
#include "mtk-base-afe.h"
#include "mtk-soc-card.h"
#include "mtk-soundcard-driver.h"

SND_SOC_DAILINK_DEFS(playback,
		     DAILINK_COMP_ARRAY(COMP_CPU("DL0")),
		     DAILINK_COMP_ARRAY(COMP_DUMMY()),
		     DAILINK_COMP_ARRAY(COMP_EMPTY()));

SND_SOC_DAILINK_DEFS(capture,
		     DAILINK_COMP_ARRAY(COMP_CPU("UL0")),
		     DAILINK_COMP_ARRAY(COMP_DUMMY()),
		     DAILINK_COMP_ARRAY(COMP_EMPTY()));

SND_SOC_DAILINK_DEFS(adda,
		     DAILINK_COMP_ARRAY(COMP_CPU("ADDA")),
		     DAILINK_COMP_ARRAY(COMP_DUMMY()),
		     DAILINK_COMP_ARRAY(COMP_EMPTY()));

SND_SOC_DAILINK_DEFS(i2sout4,
		     DAILINK_COMP_ARRAY(COMP_CPU("I2SOUT4")),
		     DAILINK_COMP_ARRAY(COMP_DUMMY()),
		     DAILINK_COMP_ARRAY(COMP_EMPTY()));

/* the ports have two slots of 32 bits, whatever the application plays */
static int mt6878_be_fixup(struct snd_soc_pcm_runtime *rtd, struct snd_pcm_hw_params *params)
{
	struct snd_interval *channels = hw_param_interval(params, SNDRV_PCM_HW_PARAM_CHANNELS);

	channels->min = 2;
	channels->max = 2;
	snd_mask_none(hw_param_mask(params, SNDRV_PCM_HW_PARAM_FORMAT));
	params_set_format(params, SNDRV_PCM_FORMAT_S32_LE);
	return 0;
}

/* the delay of the two data lines from the PMIC in clock cycles, -1 if there is no answer */
static int mt6878_mtkaif_cycles(struct regmap *topckgen, int *cycles)
{
	unsigned int val;
	int ret;

	regmap_set_bits(topckgen, CKSYS_AUD_TOP_CFG, BIT(0));
	ret = regmap_read_poll_timeout(topckgen, CKSYS_AUD_TOP_MON, val,
				       (val & GENMASK(29, 28)) == GENMASK(29, 28), 1, 1000);
	regmap_clear_bits(topckgen, CKSYS_AUD_TOP_CFG, BIT(0));
	cycles[0] = val & 0xf;
	cycles[1] = (val >> 4) & 0xf;
	return ret;
}

/*
 * The data from the PMIC is sampled with a clock whose phase the PMIC can shift. Take the last
 * phase before the data arrives one cycle later.
 */
static int mt6878_mtkaif_calibrate(struct mtk_base_afe *afe, struct snd_soc_component *codec)
{
	int first[2], cycles[2], chosen[2] = { -1, -1 };
	struct regmap *topckgen;
	int i, phase, ret;

	topckgen = syscon_regmap_lookup_by_phandle(afe->dev->of_node, "mediatek,topckgen");
	if (IS_ERR(topckgen))
		return PTR_ERR(topckgen);

	ret = pm_runtime_resume_and_get(afe->dev);
	if (ret)
		return ret;

	/* ASoC puts the pins to sleep again when the card is complete */
	pinctrl_pm_select_default_state(afe->dev);

	ret = mt6369_mtkaif_calibration_enable(codec);
	if (ret)
		goto out;

	regmap_write(afe->regmap, AFE_AUD_PAD_TOP_CFG0, AUD_PAD_TOP_PROTOCOL_2_P2);
	regmap_set_bits(afe->regmap, AFE_AUD_PAD_TOP_CFG0, BIT(AUD_PAD_TOP_RX_FIFO_ON_SFT));
	regmap_update_bits(topckgen, CKSYS_AUD_TOP_CFG, 0xffff, 0x4);

	/* the first result may still be from the phase before, drop it */
	mt6369_set_mtkaif_phase(codec, 0, 0);
	mt6878_mtkaif_cycles(topckgen, cycles);

	for (phase = 0; phase < MT6369_MTKAIF_PHASES; phase++) {
		mt6369_set_mtkaif_phase(codec, phase, phase);
		ret = mt6878_mtkaif_cycles(topckgen, phase ? cycles : first);
		if (ret)
			break;

		for (i = 0; phase && i < 2; i++)
			if (chosen[i] < 0 && cycles[i] != first[i])
				chosen[i] = phase - 1;
	}

	if (ret || chosen[0] < 0 || chosen[1] < 0)
		dev_warn(afe->dev, "no calibration of the PMIC's data lines (%d, %d): %d\n",
			 chosen[0], chosen[1], ret);
	else
		dev_dbg(afe->dev, "phases of the PMIC's data lines: %d, %d\n",
			chosen[0], chosen[1]);

	mt6369_set_mtkaif_phase(codec, max(chosen[0], 0), max(chosen[1], 0));
	regmap_clear_bits(afe->regmap, AFE_AUD_PAD_TOP_CFG0, BIT(AUD_PAD_TOP_RX_FIFO_ON_SFT));
	mt6369_mtkaif_calibration_disable(codec);
	ret = 0;
out:
	pm_runtime_put(afe->dev);
	return ret;
}

static int mt6878_adda_init(struct snd_soc_pcm_runtime *rtd)
{
	struct snd_soc_component *afe = snd_soc_rtd_to_cpu(rtd, 0)->component;
	struct snd_soc_dai *codec = snd_soc_rtd_to_codec(rtd, 0);

	/* boards may do without the PMIC's codec */
	if (strcmp(codec->name, MT6369_CODEC_DAI))
		return 0;

	return mt6878_mtkaif_calibrate(snd_soc_component_get_drvdata(afe), codec->component);
}

static struct snd_soc_dai_link mt6878_dai_links[] = {
	{
		.name = "Playback",
		.stream_name = "Playback",
		.trigger = { SND_SOC_DPCM_TRIGGER_PRE, SND_SOC_DPCM_TRIGGER_PRE },
		.dynamic = 1,
		.playback_only = 1,
		SND_SOC_DAILINK_REG(playback),
	}, {
		.name = "Capture",
		.stream_name = "Capture",
		.trigger = { SND_SOC_DPCM_TRIGGER_PRE, SND_SOC_DPCM_TRIGGER_PRE },
		.dynamic = 1,
		.capture_only = 1,
		SND_SOC_DAILINK_REG(capture),
	}, {
		.name = "I2SOUT4",
		.no_pcm = 1,
		.playback_only = 1,
		.dai_fmt = SND_SOC_DAIFMT_I2S | SND_SOC_DAIFMT_NB_NF | SND_SOC_DAIFMT_CBC_CFC,
		.be_hw_params_fixup = mt6878_be_fixup,
		SND_SOC_DAILINK_REG(i2sout4),
	}, {
		.name = "ADDA",
		.no_pcm = 1,
		.init = mt6878_adda_init,
		.be_hw_params_fixup = mt6878_be_fixup,
		SND_SOC_DAILINK_REG(adda),
	},
};

static const struct snd_soc_dapm_widget mt6878_card_widgets[] = {
	SND_SOC_DAPM_SPK("Loudspeaker", NULL),
	SND_SOC_DAPM_SPK("Earpiece", NULL),
	SND_SOC_DAPM_HP("Headphone", NULL),
	SND_SOC_DAPM_MIC("Microphone", NULL),
	SND_SOC_DAPM_MIC("Headset Microphone", NULL),
};

static const struct snd_kcontrol_new mt6878_card_controls[] = {
	SOC_DAPM_PIN_SWITCH("Loudspeaker"),
};

static struct snd_soc_card mt6878_card = {
	.owner = THIS_MODULE,
	.driver_name = "mt6878",	/* for UCM: the same profile for all models */
	.dapm_widgets = mt6878_card_widgets,
	.num_dapm_widgets = ARRAY_SIZE(mt6878_card_widgets),
	.controls = mt6878_card_controls,
	.num_controls = ARRAY_SIZE(mt6878_card_controls),
	.dai_link = mt6878_dai_links,
	.num_links = ARRAY_SIZE(mt6878_dai_links),
	.fully_routed = true,
};

static struct mtk_platform_card_data mt6878_card_data = {
	.card = &mt6878_card,
};

static const struct mtk_soundcard_pdata mt6878_card_pdata = {
	.card_name = "mt6878",
	.card_data = &mt6878_card_data,
};

static const struct of_device_id mt6878_card_of_match[] = {
	{ .compatible = "mediatek,mt6878-sound", .data = &mt6878_card_pdata },
	{ }
};
MODULE_DEVICE_TABLE(of, mt6878_card_of_match);

static struct platform_driver mt6878_card_driver = {
	.driver = {
		.name = "mt6878-sound",
		.of_match_table = mt6878_card_of_match,
		.pm = &snd_soc_pm_ops,
	},
	.probe = mtk_soundcard_common_probe,
};
module_platform_driver(mt6878_card_driver);

MODULE_DESCRIPTION("MediaTek MT6878 sound card driver");
MODULE_LICENSE("GPL");
