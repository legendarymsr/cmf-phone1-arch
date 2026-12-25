/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef __SOC_MEDIATEK_MT6878_PM_DOMAINS_H
#define __SOC_MEDIATEK_MT6878_PM_DOMAINS_H

#include "mtk-pm-domains.h"
#include <dt-bindings/power/mediatek,mt6878-power.h>

/*
 * MT6878 power domain support. Only the domains of the radios (Wi-Fi, Bluetooth, GNSS, FM), of
 * the audio front end and of the display so far. The others stay as the bootloader set them.
 */

/* TOP_AXI registers */
#define MT6878_TOP_AXI_PROT_EN_MMSYS_STA_0_SET		0x0c14
#define MT6878_TOP_AXI_PROT_EN_MMSYS_STA_0_CLR		0x0c18
#define MT6878_TOP_AXI_PROT_EN_MMSYS_STA_0_RDY		0x0c1c
#define MT6878_TOP_AXI_PROT_EN_MMSYS_STA_0_DISP		(BIT(0) | BIT(1) | BIT(18))

#define MT6878_TOP_AXI_PROT_EN_INFRASYS_STA_0_SET	0x0c44
#define MT6878_TOP_AXI_PROT_EN_INFRASYS_STA_0_CLR	0x0c48
#define MT6878_TOP_AXI_PROT_EN_INFRASYS_STA_0_RDY	0x0c4c
#define MT6878_TOP_AXI_PROT_EN_INFRASYS_STA_0_CONN	BIT(8)

#define MT6878_TOP_AXI_PROT_EN_INFRASYS_STA_1_SET	0x0c54
#define MT6878_TOP_AXI_PROT_EN_INFRASYS_STA_1_CLR	0x0c58
#define MT6878_TOP_AXI_PROT_EN_INFRASYS_STA_1_RDY	0x0c5c
#define MT6878_TOP_AXI_PROT_EN_INFRASYS_STA_1_CONN	BIT(12)

#define MT6878_TOP_AXI_PROT_EN_PERISYS_STA_0_SET	0x0c84
#define MT6878_TOP_AXI_PROT_EN_PERISYS_STA_0_CLR	0x0c88
#define MT6878_TOP_AXI_PROT_EN_PERISYS_STA_0_RDY	0x0c8c
#define MT6878_TOP_AXI_PROT_EN_PERISYS_STA_0_AUDIO	BIT(6)

#define MT6878_TOP_AXI_PROT_EN_MCU_STA_0_SET		0x0c94
#define MT6878_TOP_AXI_PROT_EN_MCU_STA_0_CLR		0x0c98
#define MT6878_TOP_AXI_PROT_EN_MCU_STA_0_RDY		0x0c9c
#define MT6878_TOP_AXI_PROT_EN_MCU_STA_0_CONN		BIT(1)
#define MT6878_TOP_AXI_PROT_EN_MCU_STA_0_CONN_2ND	BIT(0)

/* PWR_CON registers */
#define MT6878_PWR_ACK					BIT(30)
#define MT6878_PWR_ACK_2ND				BIT(31)

static enum scpsys_bus_prot_block scpsys_bus_prot_blocks_mt6878[] = {
	BUS_PROT_BLOCK_INFRA,
};

static const struct scpsys_domain_data scpsys_domain_data_mt6878[] = {
	[MT6878_POWER_DOMAIN_CONN] = {
		.name = "conn",
		.sta_mask = MT6878_PWR_ACK,
		.sta2nd_mask = MT6878_PWR_ACK_2ND,
		.ctl_offs = 0xe04,
		.pwr_sta_offs = 0xe04,
		.pwr_sta2nd_offs = 0xe04,
		.bp_cfg = {
			BUS_PROT_WR_IGN(INFRA,
					MT6878_TOP_AXI_PROT_EN_MCU_STA_0_CONN,
					MT6878_TOP_AXI_PROT_EN_MCU_STA_0_SET,
					MT6878_TOP_AXI_PROT_EN_MCU_STA_0_CLR,
					MT6878_TOP_AXI_PROT_EN_MCU_STA_0_RDY),
			BUS_PROT_WR_IGN(INFRA,
					MT6878_TOP_AXI_PROT_EN_INFRASYS_STA_1_CONN,
					MT6878_TOP_AXI_PROT_EN_INFRASYS_STA_1_SET,
					MT6878_TOP_AXI_PROT_EN_INFRASYS_STA_1_CLR,
					MT6878_TOP_AXI_PROT_EN_INFRASYS_STA_1_RDY),
			BUS_PROT_WR_IGN(INFRA,
					MT6878_TOP_AXI_PROT_EN_MCU_STA_0_CONN_2ND,
					MT6878_TOP_AXI_PROT_EN_MCU_STA_0_SET,
					MT6878_TOP_AXI_PROT_EN_MCU_STA_0_CLR,
					MT6878_TOP_AXI_PROT_EN_MCU_STA_0_RDY),
			BUS_PROT_WR_IGN(INFRA,
					MT6878_TOP_AXI_PROT_EN_INFRASYS_STA_0_CONN,
					MT6878_TOP_AXI_PROT_EN_INFRASYS_STA_0_SET,
					MT6878_TOP_AXI_PROT_EN_INFRASYS_STA_0_CLR,
					MT6878_TOP_AXI_PROT_EN_INFRASYS_STA_0_RDY),
		},
		.caps = MTK_SCPD_KEEP_DEFAULT_OFF,
	},
	[MT6878_POWER_DOMAIN_AUDIO] = {
		.name = "audio",
		.sta_mask = MT6878_PWR_ACK,
		.sta2nd_mask = MT6878_PWR_ACK_2ND,
		.ctl_offs = 0xe18,
		.pwr_sta_offs = 0xe18,
		.pwr_sta2nd_offs = 0xe18,
		.sram_pdn_bits = BIT(8),
		.sram_pdn_ack_bits = BIT(12),
		.bp_cfg = {
			BUS_PROT_WR_IGN(INFRA,
					MT6878_TOP_AXI_PROT_EN_PERISYS_STA_0_AUDIO,
					MT6878_TOP_AXI_PROT_EN_PERISYS_STA_0_SET,
					MT6878_TOP_AXI_PROT_EN_PERISYS_STA_0_CLR,
					MT6878_TOP_AXI_PROT_EN_PERISYS_STA_0_RDY),
		},
	},
	[MT6878_POWER_DOMAIN_DISP] = {
		.name = "disp",
		.sta_mask = MT6878_PWR_ACK,
		.sta2nd_mask = MT6878_PWR_ACK_2ND,
		.ctl_offs = 0xe70,
		.pwr_sta_offs = 0xe70,
		.pwr_sta2nd_offs = 0xe70,
		.sram_pdn_bits = BIT(8),
		.sram_pdn_ack_bits = BIT(12),
		.bp_cfg = {
			BUS_PROT_WR_IGN(INFRA,
					MT6878_TOP_AXI_PROT_EN_MMSYS_STA_0_DISP,
					MT6878_TOP_AXI_PROT_EN_MMSYS_STA_0_SET,
					MT6878_TOP_AXI_PROT_EN_MMSYS_STA_0_CLR,
					MT6878_TOP_AXI_PROT_EN_MMSYS_STA_0_RDY),
		},
		/*
		 * Its reset closes the routes between the display blocks for the kernel, and only
		 * the firmware can open them again, through the command engine (GCE).
		 */
		.caps = MTK_SCPD_ALWAYS_ON,
	},
};

static const struct scpsys_soc_data mt6878_scpsys_data = {
	.domains_data = scpsys_domain_data_mt6878,
	.num_domains = ARRAY_SIZE(scpsys_domain_data_mt6878),
	.bus_prot_blocks = scpsys_bus_prot_blocks_mt6878,
	.num_bus_prot_blocks = ARRAY_SIZE(scpsys_bus_prot_blocks_mt6878),
	.type = SCPSYS_MTCMOS_TYPE_DIRECT_CTL,
};

#endif /* __SOC_MEDIATEK_MT6878_PM_DOMAINS_H */
