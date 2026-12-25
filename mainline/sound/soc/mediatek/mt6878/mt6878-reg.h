/* SPDX-License-Identifier: GPL-2.0 */
/*
 * MediaTek MT6878 audio front end: the registers the driver uses
 *
 * Copyright (c) 2023 MediaTek Inc.
 */
#ifndef _MT6878_REG_H_
#define _MT6878_REG_H_

#include <linux/bits.h>

/* clock gates, 1 = off */
#define AUDIO_TOP_CON0			0x0000
#define AUDIO_TOP_CON1			0x0004
#define AUDIO_TOP_CON2			0x0008
#define AUDIO_TOP_CON3			0x000c
#define AUDIO_TOP_CON4			0x0010
#define AUDIO_TOP_CON4_ALL_OFF		0x3fff

#define AUDIO_ENGEN_CON0		0x0014
#define AUDIO_APLL2_EN_ON		BIT(3)
#define AUDIO_F3P25M_EN_ON_SFT		1
#define AUDIO_26M_EN_ON			BIT(0)
#define AFE_APLL2_TUNER_CFG		0x0038
#define AFE_APLL2_TUNER_MASK		0xfff7
#define AFE_APLL2_TUNER_48K		0x0374
#define AFE_APLL2_TUNER_EN		BIT(0)
#define AUDIO_ENGEN_CON0_MON		0x007c

#define AFE_IRQ_MCU_EN			0x0100
#define AFE_IRQ_MCU_STATUS		0x0120
#define AFE_IRQ_MCU_CFG0(n)		(0x0140 + 0x8 * (n))
#define AFE_IRQ_MCU_ON_SFT		0
#define AFE_IRQ_MCU_FS_SFT		4
#define AFE_IRQ_MCU_FS_MASK		0x1f
#define AFE_IRQ_MCU_CFG1(n)		(0x0144 + 0x8 * (n))
#define AFE_IRQ_CNT_MASK		0xffffff
#define AFE_IRQ_CLR			BIT(31)
#define AFE_IRQ_MISS_CLR		BIT(30)

/* DAC and ADC of the PMIC, 48 kHz */
#define AFE_ADDA_DL_SRC_CON0		0x04d0
#define AFE_ADDA_DL_SRC_CON1		0x04d4
#define AFE_ADDA_DL_PREDIS_CON0		0x04dc
#define AFE_ADDA_DL_PREDIS_CON1		0x04e0
#define AFE_ADDA_DL_SDM_DCCOMP_CON	0x04ec
#define AFE_ADDA_DL_SDM_AUTO_RESET_CON	0x0510
#define AFE_ADDA_UL0_SRC_CON0		0x0bd0
#define AFE_ADDA_UL0_IIR_COEF_02_01	0x0bec
#define AFE_ADDA_UL0_IIR_COEF_04_03	0x0bf0
#define AFE_ADDA_UL0_IIR_COEF_06_05	0x0bf4
#define AFE_ADDA_UL0_IIR_COEF_08_07	0x0bf8
#define AFE_ADDA_UL0_IIR_COEF_10_09	0x0bfc
#define ADDA_SRC_ON_SFT			0

/* MTKAIF, the connection to the PMIC */
#define AFE_MTKAIF0_CFG0		0x1190
#define AFE_MTKAIF0_RX_CFG0		0x1198
#define AFE_MTKAIF0_RX_DMIC		BIT(0)
#define AFE_AUD_PAD_TOP_CFG0		0x1204
#define AUD_PAD_TOP_PROTOCOL_2_P2	0xb8
#define AUD_PAD_TOP_RX_FIFO_ON_SFT	0

#define ETDM_IN4_CON0			0x13c0
#define ETDM_IN4_CON1			0x13c4
#define ETDM_IN4_CON2			0x13c8
#define ETDM_IN4_CON3			0x13cc
#define ETDM_IN4_CON4			0x13d0
#define ETDM_IN4_CON8			0x13e0
#define ETDM_IN4_CON9			0x13e4
#define ETDM_OUT4_CON0			0x1580
#define ETDM_OUT4_CON1			0x1584
#define ETDM_OUT4_CON2			0x1588
#define ETDM_OUT4_CON4			0x1590
#define ETDM_EN_SFT			0
#define ETDM_4_7_COWORK_CON0		0x1690
#define ETDM_IN4_SLAVE_SEL		GENMASK(27, 24)
#define ETDM_OUT4_SLAVE_SEL		GENMASK(11, 8)

/* interconnect: one bit per source, in a bank of registers per sink */
#define AFE_CONN014_1			0x2244	/* DAC channel 1, sources 32..63 */
#define AFE_CONN015_1			0x2264	/* DAC channel 2, sources 32..63 */
#define AFE_CONN018_0			0x22c0	/* UL0 channel 1, sources 0..31 */
#define AFE_CONN019_0			0x22e0	/* UL0 channel 2, sources 0..31 */
#define AFE_CONN116_1			0x2f04	/* I2SOUT4 channel 1, sources 32..63 */
#define AFE_CONN117_1			0x2f24	/* I2SOUT4 channel 2, sources 32..63 */
#define I_ADDA_UL_CH1			16
#define I_ADDA_UL_CH2			17
#define I_DL0_CH1			0
#define I_DL0_CH2			1

#define AFE_CBIP_CFG0			0x4380
#define AFE_MEMIF_CON0			0x4400
#define CPU_HD_ALIGN			BIT(1)

#define AFE_DL0_BASE_MSB		0x4440
#define AFE_DL0_BASE			0x4444
#define AFE_DL0_CUR_MSB			0x4448
#define AFE_DL0_CUR			0x444c
#define AFE_DL0_END_MSB			0x4450
#define AFE_DL0_END			0x4454
#define AFE_DL0_CON0			0x4460
#define AFE_DL_ON_SFT			28
#define AFE_DL_MINLEN_SFT		20
#define AFE_DL_FS_SFT			8
#define AFE_DL_FS_MASK			0x1f
#define AFE_DL_PBUF_SFT			5
#define AFE_DL_MONO_SFT			4
#define AFE_DL_HALIGN_SFT		2
#define AFE_DL_HD_SFT			0

#define AFE_VUL0_BASE_MSB		0x4d60
#define AFE_VUL0_BASE			0x4d64
#define AFE_VUL0_CUR_MSB		0x4d68
#define AFE_VUL0_CUR			0x4d6c
#define AFE_VUL0_END_MSB		0x4d70
#define AFE_VUL0_END			0x4d74
#define AFE_VUL0_CON0			0x4d80	/* like AFE_DL0_CON0, without the buffer size */

#define AFE_MAX_REGISTER		0x8ffc

/* test of MTKAIF in topckgen */
#define CKSYS_AUD_TOP_CFG		0x032c
#define CKSYS_AUD_TOP_MON		0x0330

#endif
