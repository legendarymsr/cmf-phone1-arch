/* SPDX-License-Identifier: GPL-2.0 */
/*
 * MediaTek MT6369 PMIC audio codec
 *
 * Copyright (c) 2023 MediaTek Inc.
 */
#ifndef _MT6369_H_
#define _MT6369_H_

#include <linux/bits.h>

#define MT6369_CODEC_DAI		"mt6369-aif1"

/* phases of the data to the SoC that the calibration tries */
#define MT6369_MTKAIF_PHASES		43

/* pads */
#define MT6369_SMT_CON2			0x0023
#define MT6369_SMT_CON3			0x0024
#define MT6369_DRV_CON3			0x002a
#define MT6369_DRV_CON4			0x002b
#define MT6369_DRV_CON5			0x002c
#define MT6369_DRV_CON6			0x002d
#define MT6369_GPIO_DIR1		0x008b
#define MT6369_GPIO_MODE4_SET		0x00c8	/* bits 3-5: clock from the SoC */
#define MT6369_GPIO_MODE4_CLR		0x00c9
#define MT6369_GPIO_MODE5_SET		0x00cb	/* data from the SoC */
#define MT6369_GPIO_MODE5_CLR		0x00cc
#define MT6369_GPIO_MODE6_SET		0x00ce	/* bits 0-2: sync from the SoC */
#define MT6369_GPIO_MODE6_CLR		0x00cf
#define MT6369_GPIO_MODE7_SET		0x00d1	/* data to the SoC */
#define MT6369_GPIO_MODE7_CLR		0x00d2

/* clocks of the digital half, 1 = off */
#define MT6369_AUD_TOP_CKPDN_CON0	0x230c
#define AUDNCP_CK_PDN_SFT		6
#define ZCD13M_CK_PDN_SFT		5
#define AUDIF_CK_PDN_SFT		2
#define AUD_CK_PDN_SFT			1
#define MT6369_AUDIO_TOP_CON0		0x238f
#define PDN_AFE_CTL_SFT			7
#define PDN_DAC_CTL_SFT			6
#define PDN_ADC_CTL_SFT			5
#define PDN_ADDA6_ADC_CTL_SFT		4
#define PWR_CLK_DIS_CTL_SFT		2
#define PDN_DL_PREDIST_CTL_SFT		0

/* digital half */
#define MT6369_AFE_UL_DL_CON0		0x2388
#define AFE_ON_SFT			0
#define MT6369_AFE_DL_SRC2_CON0		0x2389
#define DL_SRC_ON_SFT			0
#define MT6369_AFE_UL_SRC_CON1		0x238b
#define UL_SRC_ON_SFT			0
#define MT6369_AFUNC_AUD_CON0		0x2392
#define MT6369_AFUNC_AUD_CON1		0x2393
#define MT6369_AFUNC_AUD_CON4		0x2396
#define SDM_FIFO_CLK_SFT		1
#define MT6369_AFE_ADDA_MTKAIF_CFG0	0x23bc
#define MT6369_AFE_ADDA_MTKAIF_CFG1	0x23bd
#define MT6369_AUDIO_DIG_CFG0		0x23d0	/* data line 0 to the SoC */
#define MT6369_AUDIO_DIG_CFG1		0x23d1	/* data line 1 to the SoC */
#define PAD_TOP_LOOPBACK		BIT(7)
#define PAD_TOP_PHASE_MASK		0x7f
#define MT6369_AFE_AUD_PAD_TOP		0x23d3
#define MT6369_AFE_MTKAIF_MUX_CFG0	0x23de
#define MT6369_AUDNCP_CLKDIV_CON0	0x248d
#define MT6369_AUDNCP_CLKDIV_CON1	0x248e
#define MT6369_AUDNCP_CLKDIV_CON2	0x248f
#define MT6369_AUDNCP_CLKDIV_CON3	0x2490
#define MT6369_AUDNCP_CLKDIV_CON4	0x2491

/* analog half, capture */
#define MT6369_AUDENC_ANA_CON0		0x2508
#define PREAMPL_ON_SFT			0
#define PREAMPL_DCCEN			BIT(1)
#define PREAMPL_DCPRECHARGE		BIT(2)
#define PREAMPL_INPUTSEL_SFT		6
#define PREAMPL_INPUTSEL_MASK		0x3
#define MT6369_AUDENC_ANA_CON1		0x2509
#define PREAMPL_GAIN_SFT		0
#define PREAMPL_GAIN_MAX		4
#define ADCL_PWRUP_SFT			4
#define ADCL_INPUTSEL_MASK		(0x3 << 5)
#define ADCL_INPUTSEL_PREAMP		(0x2 << 5)
#define MT6369_AUDENC_ANA_CON6		0x250e
#define ADC_CLK_MASK			(0x7 << 1)
#define MT6369_AUDENC_ANA_CON10		0x2512
#define MT6369_AUDENC_ANA_CON12		0x2514
#define CLKSQ_EN_SFT			0
#define CLKSQ_IN_SEL_TEST		BIT(1)
#define MT6369_AUDENC_ANA_CON17		0x2519
#define MT6369_AUDENC_ANA_CON18		0x251a
#define MT6369_AUDENC_ANA_CON19		0x251b
#define MT6369_AUDENC_ANA_CON20		0x251c
#define MICBIAS_ON_SFT			0
#define MICBIAS_LOWPEN			BIT(2)
#define MICBIAS_VREF_MASK		(0x7 << 4)
#define MICBIAS_VREF_1P9		(0x2 << 4)
#define MICBIAS_VREF_2P7		(0x7 << 4)

/* analog half, playback */
#define MT6369_AUDDEC_ANA_CON0		0x2588
#define MT6369_AUDDEC_ANA_CON1		0x2589
#define MT6369_AUDDEC_ANA_CON2		0x258a
#define MT6369_AUDDEC_ANA_CON3		0x258b
#define MT6369_AUDDEC_ANA_CON4		0x258c
#define MT6369_AUDDEC_ANA_CON5		0x258d
#define REFN_DERES_EN_SFT		0
#define MT6369_AUDDEC_ANA_CON8		0x2590
#define HP_PULL_DOWN_MASK		0x7
#define HP_CMFB_RSTB			BIT(6)
#define MT6369_AUDDEC_ANA_CON10		0x2592
#define HS_PWRUP			BIT(0)
#define HS_PWRUP_IBIAS			BIT(1)
#define HS_MUX_MASK			(0x3 << 2)
#define HS_MUX_DACL			(0x2 << 2)
#define MT6369_AUDDEC_ANA_CON12		0x2594
#define MT6369_AUDDEC_ANA_CON16		0x2598
#define MT6369_AUDDEC_ANA_CON17		0x2599
#define MT6369_AUDDEC_ANA_CON18		0x259a
#define MT6369_AUDDEC_ANA_CON19		0x259b
#define MT6369_AUDDEC_ANA_CON20		0x259c
#define ZCD_MUX_MASK			0x7
#define ZCD_MUX_HP			0x1
#define ZCD_MUX_HS			0x2
#define ZCD_MUX_OFF			0x4
#define MT6369_AUDDEC_ANA_CON21		0x259d
#define MT6369_AUDDEC_ANA_CON22		0x259e
#define IBIAS_PWRDN_SFT			4
#define MT6369_AUDDEC_ANA_CON23		0x259f
#define MT6369_AUDDEC_ANA_CON24		0x25a0
#define RSTB_DECODER			BIT(0)
#define AUDGLB_PWRDN_SFT		4
#define RSTB_ENCODER			BIT(5)
#define MT6369_AUDDEC_ANA_CON25		0x25a1
#define HCLDO_EN_SFT			0
#define HCLDO_REMOTE_SENSE_SFT		2
#define LCLDO_EN_SFT			4
#define LCLDO_REMOTE_SENSE_SFT		6
#define MT6369_AUDDEC_ANA_CON26		0x25a2
#define LCLDO_ENC_EN			BIT(0)
#define LCLDO_ENC_REMOTE_SENSE		BIT(2)
#define VA33REFGEN_EN_SFT		4
#define VA28REFGEN_EN			BIT(5)
#define MT6369_AUDDEC_ANA_CON27		0x25a3
#define NVREG_EN_SFT			0

/* gains: 0 = +8 dB, 1 dB per step, 18 = -10 dB, 31 = mute */
#define MT6369_ZCD_CON0			0x2608
#define MT6369_ZCD_CON3			0x260b	/* headphone left */
#define MT6369_ZCD_CON4			0x260c	/* headphone right */
#define MT6369_ZCD_CON5			0x260d	/* earpiece */
#define DL_GAIN_N_10DB			18
#define DL_GAIN_MUTE			0x1f

struct snd_soc_component;

int mt6369_mtkaif_calibration_enable(struct snd_soc_component *component);
void mt6369_mtkaif_calibration_disable(struct snd_soc_component *component);
void mt6369_set_mtkaif_phase(struct snd_soc_component *component, int phase_1, int phase_2);

#endif
