// SPDX-License-Identifier: GPL-2.0-only
/*
 * Copyright (c) 2023 MediaTek Inc.
 * Author: Chuan-wen Chen <chuan-wen.chen@mediatek.com>
 *
 * Generated from the vendor driver by mainline/tools/gen-mt6878-clk.py.
 */

#include <dt-bindings/clock/mediatek,mt6878-clk.h>
#include <linux/clk-provider.h>
#include <linux/mod_devicetable.h>
#include <linux/module.h>
#include <linux/platform_device.h>

#include "clk-mtk.h"
#include "clk-gate.h"

static const struct mtk_gate_regs ifrao0_cg_regs = {
	.set_ofs = 0x80,
	.clr_ofs = 0x84,
	.sta_ofs = 0x90,
};

static const struct mtk_gate_regs ifrao1_cg_regs = {
	.set_ofs = 0x88,
	.clr_ofs = 0x8c,
	.sta_ofs = 0x94,
};

static const struct mtk_gate_regs ifrao2_cg_regs = {
	.set_ofs = 0xa4,
	.clr_ofs = 0xa8,
	.sta_ofs = 0xac,
};

static const struct mtk_gate_regs ifrao3_cg_regs = {
	.set_ofs = 0xc0,
	.clr_ofs = 0xc4,
	.sta_ofs = 0xc8,
};

static const struct mtk_gate_regs ifrao4_cg_regs = {
	.set_ofs = 0xe0,
	.clr_ofs = 0xe4,
	.sta_ofs = 0xe8,
};

#define GATE_IFRAO0(_id, _name, _parent, _shift)	\
	GATE_MTK(_id, _name, _parent, &ifrao0_cg_regs, _shift, &mtk_clk_gate_ops_setclr)

#define GATE_IFRAO1(_id, _name, _parent, _shift)	\
	GATE_MTK(_id, _name, _parent, &ifrao1_cg_regs, _shift, &mtk_clk_gate_ops_setclr)

#define GATE_IFRAO2(_id, _name, _parent, _shift)	\
	GATE_MTK(_id, _name, _parent, &ifrao2_cg_regs, _shift, &mtk_clk_gate_ops_setclr)

#define GATE_IFRAO3(_id, _name, _parent, _shift)	\
	GATE_MTK(_id, _name, _parent, &ifrao3_cg_regs, _shift, &mtk_clk_gate_ops_setclr)

#define GATE_IFRAO4(_id, _name, _parent, _shift)	\
	GATE_MTK(_id, _name, _parent, &ifrao4_cg_regs, _shift, &mtk_clk_gate_ops_setclr)

static const struct mtk_gate ifrao_clks[] = {
	GATE_IFRAO0(CLK_IFRAO_CQ_DMA_FPC, "ifrao_dma", "top_f26m_ck", 28),
	GATE_IFRAO1(CLK_IFRAO_CCIF1_AP, "ifrao_ccif1_ap", "top_axi_ck", 12),
	GATE_IFRAO1(CLK_IFRAO_CCIF1_MD, "ifrao_ccif1_md", "top_axi_ck", 13),
	GATE_IFRAO1(CLK_IFRAO_CCIF_AP, "ifrao_ccif_ap", "top_axi_ck", 23),
	GATE_IFRAO1(CLK_IFRAO_CCIF_MD, "ifrao_ccif_md", "top_axi_ck", 26),
	GATE_IFRAO2(CLK_IFRAO_CLDMA_BCLK, "ifrao_cldmabclk", "top_axi_ck", 3),
	GATE_IFRAO2(CLK_IFRAO_CQ_DMA, "ifrao_cq_dma", "top_axi_ck", 27),
	GATE_IFRAO3(CLK_IFRAO_CCIF5_MD, "ifrao_ccif5_md", "top_axi_ck", 10),
	GATE_IFRAO3(CLK_IFRAO_CCIF2_AP, "ifrao_ccif2_ap", "top_axi_ck", 16),
	GATE_IFRAO3(CLK_IFRAO_CCIF2_MD, "ifrao_ccif2_md", "top_axi_ck", 17),
	GATE_IFRAO3(CLK_IFRAO_DPMAIF_MAIN, "ifrao_dpmaif_main", "top_dpmaif_main_ck", 26),
	GATE_IFRAO3(CLK_IFRAO_CCIF4_MD, "ifrao_ccif4_md", "top_axi_ck", 29),
	GATE_IFRAO4(CLK_IFRAO_RG_MMW_DPMAIF26M, "ifrao_dpmaif_26m", "top_f26m_ck", 17),
};

static const struct mtk_clk_desc ifrao_desc = {
	.clks = ifrao_clks,
	.num_clks = ARRAY_SIZE(ifrao_clks),
};

static const struct mtk_gate_regs perao0_cg_regs = {
	.set_ofs = 0x24,
	.clr_ofs = 0x28,
	.sta_ofs = 0x10,
};

static const struct mtk_gate_regs perao1_cg_regs = {
	.set_ofs = 0x2c,
	.clr_ofs = 0x30,
	.sta_ofs = 0x14,
};

static const struct mtk_gate_regs perao2_cg_regs = {
	.set_ofs = 0x34,
	.clr_ofs = 0x38,
	.sta_ofs = 0x18,
};

#define GATE_PERAO0(_id, _name, _parent, _shift)	\
	GATE_MTK(_id, _name, _parent, &perao0_cg_regs, _shift, &mtk_clk_gate_ops_setclr)

#define GATE_PERAO1(_id, _name, _parent, _shift)	\
	GATE_MTK(_id, _name, _parent, &perao1_cg_regs, _shift, &mtk_clk_gate_ops_setclr)

#define GATE_PERAO2(_id, _name, _parent, _shift)	\
	GATE_MTK(_id, _name, _parent, &perao2_cg_regs, _shift, &mtk_clk_gate_ops_setclr)

static const struct mtk_gate perao_clks[] = {
	GATE_PERAO0(CLK_PERAOP_UART0, "peraop_uart0", "top_uart_ck", 0),
	GATE_PERAO0(CLK_PERAOP_UART1, "peraop_uart1", "top_uart_ck", 1),
	GATE_PERAO0(CLK_PERAOP_UART2, "peraop_uart2", "top_uart_ck", 2),
	GATE_PERAO0(CLK_PERAOP_PWM_H, "peraop_pwm_h", "top_axip_ck", 4),
	GATE_PERAO0(CLK_PERAOP_PWM_B, "peraop_pwm_b", "top_pwm_ck", 5),
	GATE_PERAO0(CLK_PERAOP_PWM_FB1, "peraop_pwm_fb1", "top_pwm_ck", 6),
	GATE_PERAO0(CLK_PERAOP_PWM_FB2, "peraop_pwm_fb2", "top_pwm_ck", 7),
	GATE_PERAO0(CLK_PERAOP_PWM_FB3, "peraop_pwm_fb3", "top_pwm_ck", 8),
	GATE_PERAO0(CLK_PERAOP_PWM_FB4, "peraop_pwm_fb4", "top_pwm_ck", 9),
	GATE_PERAO0(CLK_PERAOP_SPI0_B, "peraop_spi0_b", "top_spi0_ck", 12),
	GATE_PERAO0(CLK_PERAOP_SPI1_B, "peraop_spi1_b", "top_spi1_ck", 13),
	GATE_PERAO0(CLK_PERAOP_SPI2_B, "peraop_spi2_b", "top_spi2_ck", 14),
	GATE_PERAO0(CLK_PERAOP_SPI3_B, "peraop_spi3_b", "top_spi3_ck", 15),
	GATE_PERAO0(CLK_PERAOP_SPI4_B, "peraop_spi4_b", "top_spi4_ck", 16),
	GATE_PERAO0(CLK_PERAOP_SPI5_B, "peraop_spi5_b", "top_spi5_ck", 17),
	GATE_PERAO0(CLK_PERAOP_SPI6_B, "peraop_spi6_b", "top_spi6_ck", 18),
	GATE_PERAO0(CLK_PERAOP_SPI7_B, "peraop_spi7_b", "top_spi7_ck", 19),
	GATE_PERAO0(CLK_PERAOP_DMA_B, "peraop_dma_b", "top_axip_ck", 29),
	GATE_PERAO1(CLK_PERAOP_SSUSB0_FRMCNT, "peraop_ssusb0_frmcnt", "da_univ_48m_div_ck", 1),
	GATE_PERAO1(CLK_PERAOP_MSDC0, "peraop_msdc0", "top_msdc50_0_ck", 7),
	GATE_PERAO1(CLK_PERAOP_MSDC0_H, "peraop_msdc0_h", "top_msdc5hclk_ck", 8),
	GATE_PERAO1(CLK_PERAOP_MSDC0_FAES, "peraop_msdc0_faes", "top_aes_msdcfde_ck", 9),
	GATE_PERAO1(CLK_PERAOP_MSDC0_MST_F, "peraop_msdc0_mst_f", "top_axip_ck", 10),
	GATE_PERAO1(CLK_PERAOP_MSDC0_SLV_H, "peraop_msdc0_slv_h", "top_axip_ck", 11),
	GATE_PERAO1(CLK_PERAOP_MSDC1, "peraop_msdc1", "top_msdc30_1_ck", 12),
	GATE_PERAO1(CLK_PERAOP_MSDC1_H, "peraop_msdc1_h", "top_msdc30_1_h_ck", 13),
	GATE_PERAO1(CLK_PERAOP_MSDC1_MST_F, "peraop_msdc1_mst_f", "top_axip_ck", 14),
	GATE_PERAO1(CLK_PERAOP_MSDC1_SLV_H, "peraop_msdc1_slv_h", "top_axip_ck", 15),
	GATE_PERAO2(CLK_PERAOP_AUDIO0, "peraop_audio0", "top_axip_ck", 0),
	GATE_PERAO2(CLK_PERAOP_AUDIO1, "peraop_audio1", "top_axip_ck", 1),
	GATE_PERAO2(CLK_PERAOP_AUDIO2, "peraop_audio2", "top_aud_intbus_ck", 2),
};

static const struct mtk_clk_desc perao_desc = {
	.clks = perao_clks,
	.num_clks = ARRAY_SIZE(perao_clks),
};

static const struct mtk_gate_regs im_c_s_cg_regs = {
	.set_ofs = 0xe08,
	.clr_ofs = 0xe04,
	.sta_ofs = 0xe00,
};

/* The I2C wrapper registers only answer while top_i2c_sel runs. */
#define GATE_IM_C_S(_id, _name, _parent, _shift)	\
	GATE_MTK_FLAGS(_id, _name, _parent, &im_c_s_cg_regs, _shift,	\
		       &mtk_clk_gate_ops_setclr, CLK_OPS_PARENT_ENABLE)

static const struct mtk_gate im_c_s_clks[] = {
	GATE_IM_C_S(CLK_IM_C_S_I3C5_W1S, "im_c_s_i3c5_w1s", "top_i2c_ck", 0),
	GATE_IM_C_S(CLK_IM_C_S_SEC_EN_W1S, "im_c_s_sec_w1s", "top_i2c_ck", 1),
};

static const struct mtk_clk_desc im_c_s_desc = {
	.clks = im_c_s_clks,
	.num_clks = ARRAY_SIZE(im_c_s_clks),
};

static const struct mtk_gate_regs imp_e_s_cg_regs = {
	.set_ofs = 0xe08,
	.clr_ofs = 0xe04,
	.sta_ofs = 0xe00,
};

#define GATE_IMP_E_S(_id, _name, _parent, _shift)	\
	GATE_MTK_FLAGS(_id, _name, _parent, &imp_e_s_cg_regs, _shift,	\
		       &mtk_clk_gate_ops_setclr, CLK_OPS_PARENT_ENABLE)

static const struct mtk_gate imp_e_s_clks[] = {
	GATE_IMP_E_S(CLK_IMP_E_S_I3C0_W1S, "imp_e_s_i3c0_w1s", "top_i2c_ck", 0),
	GATE_IMP_E_S(CLK_IMP_E_S_I3C1_W1S, "imp_e_s_i3c1_w1s", "top_i2c_ck", 1),
	GATE_IMP_E_S(CLK_IMP_E_S_I3C2_W1S, "imp_e_s_i3c2_w1s", "top_i2c_ck", 2),
	GATE_IMP_E_S(CLK_IMP_E_S_I3C4_W1S, "imp_e_s_i3c4_w1s", "top_i2c_ck", 3),
	GATE_IMP_E_S(CLK_IMP_E_S_I3C9_W1S, "imp_e_s_i3c9_w1s", "top_i2c_ck", 4),
	GATE_IMP_E_S(CLK_IMP_E_S_SEC_EN_W1S, "imp_e_s_sec_w1s", "top_i2c_ck", 5),
};

static const struct mtk_clk_desc imp_e_s_desc = {
	.clks = imp_e_s_clks,
	.num_clks = ARRAY_SIZE(imp_e_s_clks),
};

static const struct mtk_gate_regs imp_es_s_cg_regs = {
	.set_ofs = 0xe08,
	.clr_ofs = 0xe04,
	.sta_ofs = 0xe00,
};

#define GATE_IMP_ES_S(_id, _name, _parent, _shift)	\
	GATE_MTK_FLAGS(_id, _name, _parent, &imp_es_s_cg_regs, _shift,	\
		       &mtk_clk_gate_ops_setclr, CLK_OPS_PARENT_ENABLE)

static const struct mtk_gate imp_es_s_clks[] = {
	GATE_IMP_ES_S(CLK_IMP_ES_S_I3C10_W1S, "imp_es_s_i3c10_w1s", "top_i2c_ck", 0),
	GATE_IMP_ES_S(CLK_IMP_ES_S_I3C11_W1S, "imp_es_s_i3c11_w1s", "top_i2c_ck", 1),
	GATE_IMP_ES_S(CLK_IMP_ES_S_I3C12_W1S, "imp_es_s_i3c12_w1s", "top_i2c_ck", 2),
	GATE_IMP_ES_S(CLK_IMP_ES_S_SEC_EN_W1S, "imp_es_s_sec_w1s", "top_i2c_ck", 3),
};

static const struct mtk_clk_desc imp_es_s_desc = {
	.clks = imp_es_s_clks,
	.num_clks = ARRAY_SIZE(imp_es_s_clks),
};

static const struct mtk_gate_regs imp_w_s_cg_regs = {
	.set_ofs = 0xe08,
	.clr_ofs = 0xe04,
	.sta_ofs = 0xe00,
};

#define GATE_IMP_W_S(_id, _name, _parent, _shift)	\
	GATE_MTK_FLAGS(_id, _name, _parent, &imp_w_s_cg_regs, _shift,	\
		       &mtk_clk_gate_ops_setclr, CLK_OPS_PARENT_ENABLE)

static const struct mtk_gate imp_w_s_clks[] = {
	GATE_IMP_W_S(CLK_IMP_W_S_I3C3_W1S, "imp_w_s_i3c3_w1s", "top_i2c_ck", 0),
	GATE_IMP_W_S(CLK_IMP_W_S_I3C6_W1S, "imp_w_s_i3c6_w1s", "top_i2c_ck", 1),
	GATE_IMP_W_S(CLK_IMP_W_S_I3C7_W1S, "imp_w_s_i3c7_w1s", "top_i2c_ck", 2),
	GATE_IMP_W_S(CLK_IMP_W_S_I3C8_W1S, "imp_w_s_i3c8_w1s", "top_i2c_ck", 3),
	GATE_IMP_W_S(CLK_IMP_W_S_SEC_EN_W1S, "imp_w_s_sec_w1s", "top_i2c_ck", 4),
};

static const struct mtk_clk_desc imp_w_s_desc = {
	.clks = imp_w_s_clks,
	.num_clks = ARRAY_SIZE(imp_w_s_clks),
};

static const struct mtk_gate_regs ufsao_cg_regs = {
	.set_ofs = 0x8,
	.clr_ofs = 0xc,
	.sta_ofs = 0x4,
};

#define GATE_UFSAO(_id, _name, _parent, _shift)	\
	GATE_MTK(_id, _name, _parent, &ufsao_cg_regs, _shift, &mtk_clk_gate_ops_setclr)

static const struct mtk_gate ufsao_clks[] = {
	GATE_UFSAO(CLK_UFSAO_UNIPRO_TX_SYM, "ufsao_unipro_tx_sym", "top_f26m_ck", 0),
	GATE_UFSAO(CLK_UFSAO_UNIPRO_RX_SYM0, "ufsao_unipro_rx_sym0", "top_f26m_ck", 1),
	GATE_UFSAO(CLK_UFSAO_UNIPRO_RX_SYM1, "ufsao_unipro_rx_sym1", "top_f26m_ck", 2),
	GATE_UFSAO(CLK_UFSAO_UNIPRO_SYS, "ufsao_unipro_sys", "top_ufs_ck", 3),
	GATE_UFSAO(CLK_UFSAO_UNIPRO_SAP_CFG, "ufsao_unipro_sap_cfg", "top_f26m_ck", 8),
	GATE_UFSAO(CLK_UFSAO_PHY_TOP_AHB_S_BUS, "ufsao_phy_ahb_s_bus", "top_axi_ufs_ck", 9),
};

static const struct mtk_clk_desc ufsao_desc = {
	.clks = ufsao_clks,
	.num_clks = ARRAY_SIZE(ufsao_clks),
};

static const struct mtk_gate_regs ufspdn_cg_regs = {
	.set_ofs = 0x8,
	.clr_ofs = 0xc,
	.sta_ofs = 0x4,
};

#define GATE_UFSPDN(_id, _name, _parent, _shift)	\
	GATE_MTK(_id, _name, _parent, &ufspdn_cg_regs, _shift, &mtk_clk_gate_ops_setclr)

static const struct mtk_gate ufspdn_clks[] = {
	GATE_UFSPDN(CLK_UFSPDN_UFSHCI, "ufspdn_UFSHCI", "top_ufs_ck", 0),
	GATE_UFSPDN(CLK_UFSPDN_UFSHCI_AES, "ufspdn_ufshci_aes", "top_aes_ufsfde_ck", 1),
	GATE_UFSPDN(CLK_UFSPDN_UFSHCI_AHB, "ufspdn_UFSHCI_ahb", "top_axi_ufs_ck", 3),
	GATE_UFSPDN(CLK_UFSPDN_UFSHCI_AXI, "ufspdn_UFSHCI_axi", "top_mem_sub_ufs_ck", 5),
};

/* bit 0: UniPro, 1: crypto, 2: UFSHCI */
static u16 ufspdn_rst_ofs[] = { 0x48 };

static const struct mtk_clk_rst_desc ufspdn_rst_desc = {
	.version = MTK_RST_SET_CLR,
	.rst_bank_ofs = ufspdn_rst_ofs,
	.rst_bank_nr = ARRAY_SIZE(ufspdn_rst_ofs),
};

static const struct mtk_clk_desc ufspdn_desc = {
	.clks = ufspdn_clks,
	.num_clks = ARRAY_SIZE(ufspdn_clks),
	.rst_desc = &ufspdn_rst_desc,
};

static const struct of_device_id of_match_clk_mt6878_peri[] = {
	{ .compatible = "mediatek,mt6878-infracfg-ao", .data = &ifrao_desc },
	{ .compatible = "mediatek,mt6878-pericfg-ao", .data = &perao_desc },
	{ .compatible = "mediatek,mt6878-imp-iic-wrap-c", .data = &im_c_s_desc },
	{ .compatible = "mediatek,mt6878-imp-iic-wrap-e", .data = &imp_e_s_desc },
	{ .compatible = "mediatek,mt6878-imp-iic-wrap-es", .data = &imp_es_s_desc },
	{ .compatible = "mediatek,mt6878-imp-iic-wrap-w", .data = &imp_w_s_desc },
	{ .compatible = "mediatek,mt6878-ufscfg-ao", .data = &ufsao_desc },
	{ .compatible = "mediatek,mt6878-ufscfg-pdn", .data = &ufspdn_desc },
	{ /* sentinel */ }
};
MODULE_DEVICE_TABLE(of, of_match_clk_mt6878_peri);

static struct platform_driver clk_mt6878_peri_drv = {
	.probe = mtk_clk_simple_probe,
	.remove = mtk_clk_simple_remove,
	.driver = {
		.name = "clk-mt6878-peri",
		.of_match_table = of_match_clk_mt6878_peri,
	},
};
module_platform_driver(clk_mt6878_peri_drv);

MODULE_DESCRIPTION("MediaTek MT6878 infra, peri, I2C and UFS clock gates driver");
MODULE_LICENSE("GPL");
