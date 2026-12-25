// SPDX-License-Identifier: GPL-2.0-only
/*
 * MediaTek MT6878 radio subsystem (CONNSYS)
 *
 * The digital part of Wi-Fi, Bluetooth, GNSS and FM lies in the SoC, the analog one in a chip of
 * its own (MT6631). This driver supplies both with power and sets them up. The cores of the
 * radios are its child devices: the subsystem is on as long as one of them is in use, and each
 * core is switched on and off through a reset line of this device. The bootloader has already put
 * the firmware of the cores into memory.
 *
 * The order of the steps follows the vendor's driver. Its sleep mode is not used: the subsystem
 * does not sleep by itself while it is on.
 */

#include <linux/arm-smccc.h>
#include <linux/bits.h>
#include <linux/delay.h>
#include <linux/io.h>
#include <linux/iopoll.h>
#include <linux/mfd/syscon.h>
#include <linux/module.h>
#include <linux/of_platform.h>
#include <linux/platform_device.h>
#include <linux/pm_domain.h>
#include <linux/pm_runtime.h>
#include <linux/regmap.h>
#include <linux/regulator/consumer.h>
#include <linux/reset-controller.h>
#include <linux/soc/mediatek/mtk_sip_svc.h>

#include <dt-bindings/reset/mediatek,mt6878-consys.h>

/* offsets of the registers in the subsystem */
#define CFG_ON_ADIE_CTL		0x01010	/* bit 0: radio chip out of reset */
#define WT_SLP_TOP_CK_0		0x03120	/* bit 0: enable, bit 1: busy */
#define SYSRAM_CTL		0x0e120
#define CFG_IP_VERSION		0x11000
#define CFG_EFUSE		0x11020
#define RFSPI_STA		0x42000
#define RFSPI_BT_ADDR		0x42020
#define RFSPI_BT_WDAT		0x42024
#define RFSPI_TOP_ADDR		0x42050
#define RFSPI_TOP_WDAT		0x42054
#define RFSPI_TOP_RDAT		0x42058
#define SEMA_M2_OWN_STA(n)	(0x72000 + (n) * 4)
#define SEMA_M2_OWN_REL(n)	(0x72200 + (n) * 4)

#define IP_VERSION_MT6878	0x02050401
#define IP_VERSION_WF		0x02040300
#define ADIE_CHIP_ID		0x24
#define ADIE_BT_CLK		0xa08
#define ADIE_BT_RCAL		0x064	/* among the registers of the Bluetooth part */
#define ADIE_EFUSE_CTL		0x100
#define ADIE_EFUSE_DATA(n)	(0x11c + (n) * 4)
#define SEMA_RFSPI		12

#define WF_SLP_CTRL		0x01440	/* bit 0: bus protection */
#define WF_SLP_STATUS		0x01444
#define RGU_WF_PWR		0x00010
#define RGU_WF_PWR_KEY		0x57460000
#define RGU_WF_CPU_RST_B	0x00120
#define SYSRAM			0x50000
#define SYSRAM_SIZE		0x5000
#define SW_CR_ADIE_ID		0x53800
#define SW_CR_DDIE_EFUSE	0x53820
#define SW_CR_RADIO_STATUS	0x53834
#define SW_CR_CLOCK_TYPE	0x5383c
#define HOST_WAKEUP_WF		0x601a4
#define HOST_PWR_STATES		0x60a10
#define HOST_WF_MON_EN		0x60b00
#define HOST_WF_MON_SEL		0x60b04
#define HOST_WF_MON_OUT		0x60b10
#define WF_AP2WF_REMAP		0x400120
#define WF_IP_VERSION		0x4b0010
#define WF_SLPPROT_STATUS	0x4c300c
#define WF_BUSHANG		0x4f0440
#define WF_REMAP_WIN		0x500000
#define WF_DEBUG_CTRL_AO	0x810f0000
#define WF_ROM_DONE		0x1d1e

#define RGU_BT_PWR		0x00020
#define RGU_BT_PWR_KEY		0x42540000
#define RGU_BT_CPU_RST_B	0x00124
#define RGU_BT_SEMA_RST_B	0x0015c
#define RGU_BT_OFF_PWR_ACK	0x00424
#define CFG_BT_PWRCTL		0x01208	/* bit 0: function enable */
#define CONN2BT_SLP_CTL		0x01450	/* bus protection, bit 0: TX, bit 4: RX */
#define CONN2BT_SLP_STATUS	0x01454	/* bit 23: TX, bit 22: RX */
#define BT2CONN_SLP_CTL		0x01460
#define BT2CONN_SLP_STATUS	0x01464
#define CFG_BT_HOST_CSR_CLR	0x01600
#define WT_SLP_TOP_CK_2		0x03128
#define CFG_BT_EMI_CTL		0x11118
#define BT_SW_IRQ_ACK		0x3f014
#define HOST_BT_LPCTL		0x60030	/* 1: core may sleep, 2: must not, bit 2: its state */
#define HOST_BT_IRQ_STAT	0x60034
#define HOST_BT_IRQ_STAT2	0x6003c
#define HOST_WAKEUP_BT		0x601a8
#define HOST_BT_MON_OUT		0x60c00
#define HOST_BT_MON_SEL		0x60c04
#define SEMA_M1_OWN_REL(n)	(0x71200 + (n) * 4)

/* offsets in the Bluetooth core */
#define BT_MCCR			0x00100
#define BT_MCCR_SET		0x00104
#define BT_SW_DBG_CTL		0x0016c
#define BT_IP_VERSION		0x12000
#define BT_CKGEN0		0x12100
#define BT_DLY_CHAIN_CTL	0x20284

#define IP_VERSION_BT		0x02090000
#define BT_ROM_DONE		0x1d1e

#define MTK_SIP_CONSYS		MTK_SIP_SMC_CMD(0x534)
#define SIP_CONSYS_EMI_REMAP	70

/* in the clock generator */
#define CKSYS_CONN_REQ		0x504
#define CKSYS_CONN_REQ_EN	BIT(3)

struct consys {
	struct device *dev;
	void __iomem *base;
	void __iomem *bt;
	struct regmap *topckgen;
	struct regulator_bulk_data supplies[3];
	struct reset_controller_dev rcdev;
	struct notifier_block pd_nb;
	bool set_up;		/* the digital part, until its power domain goes off */
	bool wifi_on;
	bool bt_on;
};

static const char * const consys_supplies[] = { "vrfio18", "vcn33-1", "vcn33-2" };

static int consys_top_ck(struct consys *c, bool on)
{
	u32 v = readl(c->base + WT_SLP_TOP_CK_0);

	writel(on ? v | BIT(0) : v & ~BIT(0), c->base + WT_SLP_TOP_CK_0);

	return readl_poll_timeout(c->base + WT_SLP_TOP_CK_0, v, !(v & BIT(1)), 5, 500);
}

static int consys_adie_read(struct consys *c, u32 addr, u32 *val)
{
	u32 v;
	int ret;

	ret = readl_poll_timeout(c->base + RFSPI_STA, v, !(v & BIT(5)), 50, 5000);
	if (ret)
		return ret;
	writel(0xb000 | addr, c->base + RFSPI_TOP_ADDR);
	writel(0, c->base + RFSPI_TOP_WDAT);
	udelay(1);
	ret = readl_poll_timeout(c->base + RFSPI_STA, v, !(v & BIT(5)), 50, 5000);
	if (ret)
		return ret;
	*val = readl(c->base + RFSPI_TOP_RDAT);

	return 0;
}

static int consys_adie_write(struct consys *c, u32 addr, u32 val)
{
	u32 v;
	int ret;

	ret = readl_poll_timeout(c->base + RFSPI_STA, v, !(v & BIT(5)), 50, 5000);
	if (ret)
		return ret;
	writel(0xa000 | addr, c->base + RFSPI_TOP_ADDR);
	writel(val, c->base + RFSPI_TOP_WDAT);
	udelay(1);
	return readl_poll_timeout(c->base + RFSPI_STA, v, !(v & BIT(5)), 50, 5000);
}

/* the Bluetooth part of the radio chip has its own window */
static int consys_adie_write_bt(struct consys *c, u32 addr, u32 val)
{
	u32 v;
	int ret;

	ret = readl_poll_timeout(c->base + RFSPI_STA, v, !(v & BIT(2)), 50, 5000);
	if (ret)
		return ret;
	writel(0x4000 | addr, c->base + RFSPI_BT_ADDR);
	writel(val, c->base + RFSPI_BT_WDAT);
	udelay(1);
	return readl_poll_timeout(c->base + RFSPI_STA, v, !(v & BIT(2)), 50, 5000);
}

struct consys_reg {
	u32 off, mask, val;
};

static void consys_write_table(struct consys *c, const struct consys_reg *r, size_t n)
{
	for (; n; n--, r++) {
		u32 v = r->mask == ~0U ? 0 : readl(c->base + r->off) & ~r->mask;

		writel(v | r->val, c->base + r->off);
	}
}

#define WRITE_TABLE(c, t)	consys_write_table(c, t, ARRAY_SIZE(t))
#define SET(off, bits)		{ off, bits, bits }
#define CLR(off, bits)		{ off, bits, 0 }

static const struct consys_reg digital_cfg[] = {
	{ 0x4b070, ~0U, 0x04000000 },		/* window to memory */
	{ 0x4b074, ~0U, 0x43ffffff },
	{ 0x00050, ~0U, 0 },			/* SRAMs: sleep, but stay powered */
	{ 0x00054, ~0U, 3 },
	{ 0x00070, ~0U, 0 },
	{ 0x00074, ~0U, 1 },
	{ 0x00000, 0xffff0040, 0x494e0000 },
	/* where the radio chip has its clock and wake-up registers */
	{ 0x03070, 0x0fff0fff, 0x0fff0a04 },
	{ 0x03074, 0x0fff0fff, 0x0fff0080 },
	{ 0x03078, 0x0fff0fff, 0x0fff0fff },
	{ 0x0307c, 0xfff, 0xa08 },
	{ 0x03080, 0xfff, 0x084 },
	{ 0x03084, 0xfff, 0xa10 },
	{ 0x03088, 0x0fff0fff, 0x0fff0a0c },
	{ 0x0308c, 0xfff, 0xfff },
	{ 0x03090, 0xfff, 0xfff },
};

/* what the sleep controller writes to the radio chip */
static const struct consys_reg adie_sleep_cfg[] = {
	{ 0x03004, 0x1f, 7 },
	{ 0x03010, ~0U, 0xa0c0 },
	{ 0x03014, ~0U, 0xaa10 },
	{ 0x03018, ~0U, 0xaa04 },
	{ 0x0301c, ~0U, 0xaa08 },
	{ 0x03020, ~0U, 0xa080 },
	{ 0x03024, ~0U, 0xa084 },
	{ 0x03028, ~0U, 0xaa10 },
	{ 0x03030, ~0U, 0x38200001 },
	{ 0x03034, ~0U, 0xffffffff },
	{ 0x03038, ~0U, 0 },
	{ 0x0303c, ~0U, 0 },
	{ 0x03040, ~0U, 0 },
	{ 0x03044, ~0U, 0 },
	{ 0x03048, ~0U, 0xffffffff },
	{ 0x03050, ~0U, 0x20200001 },
	{ 0x03054, ~0U, 0 },
	{ 0x03058, ~0U, 0 },
	{ 0x0305c, ~0U, 0 },
	{ 0x03060, ~0U, 0 },
	{ 0x03064, ~0U, 0 },
	{ 0x03068, ~0U, 0xffffffff },
};

static const struct consys_reg pll_cfg[] = {
	{ 0x410f4, 0x7fff7fff, 0x03140521 },	/* 26 MHz crystal */
	{ 0x41004, 0x300cf, 0x30047 },
	{ 0x4100c, 0x78000, 0x68000 },
};

/* the four users of the clock request, then the switch from the old to the new control */
static const struct consys_reg osc_rc_cfg1[] = {
	{ 0x01354, ~0U, 0x02080706 },
	CLR(0x01350, BIT(15)),
	{ 0x01364, ~0U, 0x02080706 },
	CLR(0x01360, BIT(15)),
	{ 0x01374, ~0U, 0x02080706 },
	CLR(0x01370, BIT(15)),
	{ 0x01384, ~0U, 0x02080706 },
	CLR(0x01380, BIT(15)),
	SET(0x01348, BIT(3)),
};

static const struct consys_reg osc_rc_cfg2[] = {
	SET(0x01348, BIT(0)),
	SET(0x01348, BIT(1)),
	SET(0x01348, BIT(2)),
	SET(0x01340, BIT(4)),
	SET(0x01340, BIT(5)),
	SET(0x01340, BIT(6)),
	SET(0x01348, BIT(20)),
	CLR(0x01340, BIT(31)),
	CLR(0x01340, BIT(0)),
	{ 0x01300, 0xffffff, 0x80706 },
	CLR(0x01304, BIT(16)),
	SET(0x01340, BIT(30)),
	{ 0x01348, 0xf0, 0xc0 },
	SET(0x01348, BIT(21)),
};

static const struct consys_reg bus_clk_cfg[] = {
	{ 0x00020, 0xffff0040, 0x42540000 },
	{ 0x00010, 0xffff0040, 0x57460000 },
	SET(0x11100, BIT(18)),
	{ 0x11100, 0x7ff0, 0x3ff0 },
	SET(0x11100, BIT(15)),
	SET(0x0e110, BIT(14)),
	SET(0x0e110, BIT(16)),
	SET(0x0e104, BIT(14)),
	SET(0x0e104, BIT(16)),
	SET(0x4b374, 0xc63),
	{ 0x4b024, 0x7f8, 0x240 },		/* bus timeouts */
	SET(0x4b024, BIT(0)),
	{ 0x0e038, 0x7f8, 0x188 },
	SET(0x0e038, BIT(0)),
	{ 0x0e024, 0x7f8, 0x498 },
	SET(0x0e024, BIT(0)),
	SET(0x4d000, BIT(9)),
	{ 0x4d000, 0xffff0000, 0x11df0000 },
	SET(0x4d000, BIT(2)),
	SET(0x4d000, BIT(3)),
	SET(0x4d000, BIT(4)),
	CLR(0x4d000, BIT(9)),
	SET(0x12000, BIT(0)),			/* PLL dividers */
	SET(0x12004, BIT(0)),
	SET(0x12008, BIT(0)),
	SET(0x1200c, BIT(0)),
	CLR(0x12038, BIT(7)),
	SET(0x12038, BIT(6)),
	SET(0x12038, BIT(4)),
	SET(0x12034, BIT(0)),
	{ 0x42320, 0x31ff, 0x1ff },
	SET(0x60380, BIT(31)),
	SET(0x60380, BIT(0)),
	{ 0x12064, ~0U, 0xffffffff },
	{ 0x12074, 0xffff, 0xffff },
	CLR(0x12050, BIT(0)),
};

static void consys_afe_cal(struct consys *c)
{
	static const struct consys_reg patch[] = {
		CLR(0x4115c, BIT(31)),
		{ 0x41008, 0x7700, 0x4400 },
		SET(0x41000, BIT(0)),
	};
	static const struct consys_reg rc_done[] = { CLR(0x41000, BIT(0)), SET(0x41008, BIT(21)) };
	static const struct consys_reg wpll[] = { SET(0x41008, BIT(20)) };
	static const struct consys_reg tx[] = {
		SET(0x41000, BIT(21)), SET(0x41000, BIT(20)), SET(0x41000, BIT(19)),
	};
	static const struct consys_reg tx_done[] = {
		CLR(0x41000, BIT(21)), CLR(0x41000, BIT(20)), CLR(0x41000, BIT(19)),
		CLR(0x41008, BIT(21)), CLR(0x41008, BIT(20)),
	};

	WRITE_TABLE(c, patch);
	udelay(60);
	WRITE_TABLE(c, rc_done);
	udelay(30);
	WRITE_TABLE(c, wpll);
	udelay(60);
	WRITE_TABLE(c, tx);
	usleep_range(800, 900);
	WRITE_TABLE(c, tx_done);
}

/* called with the SPI semaphore held and the radio chip's clock on */
static int consys_adie_setup(struct consys *c, u32 id)
{
	static const u8 sw_cr[8] = { 0x04, 0x08, 0x0c, 0x10, 0x48, 0x4c, 0x50, 0x54 };
	u32 v = 0, efuse[8] = {}, rcal;
	int i, ret;

	writel(id, c->base + SW_CR_ADIE_ID);
	ret = consys_adie_write(c, ADIE_EFUSE_CTL, 4);
	udelay(20);
	ret = ret ?: consys_adie_read(c, ADIE_EFUSE_CTL, &v);
	for (i = 0; !ret && (v & 1) && i < 8; i++) {
		ret = consys_adie_read(c, ADIE_EFUSE_DATA(i), &efuse[i]);
		if (!ret)
			writel(efuse[i], c->base + SW_CR_ADIE_ID + sw_cr[i]);
	}

	ret = ret ?: consys_adie_write(c, 0xa04, 0xffffffff);	/* Wi-Fi clock on */
	ret = ret ?: consys_adie_write(c, 0x000, 0xffffffff);
	ret = ret ?: consys_adie_write(c, 0x080, 0xffffffff);
	udelay(150);
	ret = ret ?: consys_adie_write(c, 0x0cc, 0x80);
	ret = ret ?: consys_adie_write(c, 0x080, 0);
	udelay(60);
	ret = ret ?: consys_adie_write(c, 0xa04, 0);
	ret = ret ?: consys_adie_write(c, 0x0c8, 0x64d34700);
	ret = ret ?: consys_adie_write(c, 0xa10, 0);
	writel(0x50b05a10, c->base + 0x40018);

	/* resistor calibration of the Bluetooth part, if there is a valid one */
	rcal = 0xa8;
	if ((efuse[0] & BIT(31)) && !(efuse[2] & BIT(31)))
		rcal = 0xa0 | ((efuse[0] >> 27) & 0xf);
	ret = ret ?: consys_adie_write(c, ADIE_BT_CLK, 0xffffffff);
	ret = ret ?: consys_adie_write_bt(c, ADIE_BT_RCAL, rcal);
	ret = ret ?: consys_adie_write(c, ADIE_BT_CLK, 0);

	return ret;
}

/* called with the clock of the radio chip on */
static int consys_adie_init(struct consys *c)
{
	u32 v, id;
	int ret;

	/* the firmware of the cores uses the SPI bus to the radio chip as well */
	ret = readl_poll_timeout(c->base + SEMA_M2_OWN_STA(SEMA_RFSPI), v, (v & 3) == 1, 1, 1000);
	if (ret)
		return dev_err_probe(c->dev, ret, "SPI bus of the radio chip is busy\n");

	writel(readl(c->base + CFG_ON_ADIE_CTL) | BIT(0), c->base + CFG_ON_ADIE_CTL);
	ret = consys_adie_read(c, ADIE_CHIP_ID, &id);
	if (!ret)
		ret = consys_adie_setup(c, id);
	writel(1, c->base + SEMA_M2_OWN_REL(SEMA_RFSPI));
	if (ret)
		return dev_err_probe(c->dev, ret, "cannot set up the radio chip\n");

	dev_dbg(c->dev, "radio chip %#010x\n", id);

	return 0;
}

static int consys_digital_init(struct consys *c)
{
	struct arm_smccc_res res;
	u32 v;
	int ret;

	ret = readl_poll_timeout(c->base + CFG_IP_VERSION, v, v == IP_VERSION_MT6878, 1000, 11000);
	if (ret)
		return dev_err_probe(c->dev, ret, "unknown version %#010x\n", v);

	/* only the secure firmware may open the window to the memory with the radios' firmware */
	arm_smccc_smc(MTK_SIP_CONSYS, SIP_CONSYS_EMI_REMAP, 0, 0, 0, 0, 0, 0, &res);
	if (res.a0)
		return dev_err_probe(c->dev, -EIO, "cannot open the firmware memory: %ld\n",
				     (long)res.a0);

	writel(readl(c->base + SYSRAM_CTL) | 3, c->base + SYSRAM_CTL);
	memset_io(c->base + SYSRAM, 0, SYSRAM_SIZE);
	writel(readl(c->base + CFG_EFUSE), c->base + SW_CR_DDIE_EFUSE);
	WRITE_TABLE(c, digital_cfg);
	writel(1, c->base + SW_CR_CLOCK_TYPE);	/* 26 MHz, crystal shared with the SoC */

	return 0;
}

static void consys_clock_init(struct consys *c)
{
	WRITE_TABLE(c, adie_sleep_cfg);
	consys_afe_cal(c);
	WRITE_TABLE(c, pll_cfg);
	writel(readl(c->base + SW_CR_RADIO_STATUS) | BIT(3), c->base + SW_CR_RADIO_STATUS);
	WRITE_TABLE(c, osc_rc_cfg1);
	udelay(30);
	WRITE_TABLE(c, osc_rc_cfg2);
	WRITE_TABLE(c, bus_clk_cfg);
}

static int consys_init(struct consys *c)
{
	int ret;

	if (!c->set_up) {
		ret = consys_digital_init(c);
		if (ret)
			return ret;
	}

	ret = consys_top_ck(c, true);
	if (ret)
		return dev_err_probe(c->dev, ret, "no clock for the radio chip\n");
	ret = consys_adie_init(c);
	consys_top_ck(c, false);
	if (ret)
		return ret;

	if (!c->set_up)
		consys_clock_init(c);
	c->set_up = true;

	return 0;
}

/*
 * The power domain stays on when the system does not get as far as sleep. The digital part keeps
 * its setup then, and its clocks are left alone while they run.
 */
static int consys_pd_notify(struct notifier_block *nb, unsigned long action, void *data)
{
	struct consys *c = container_of(nb, struct consys, pd_nb);

	if (action == GENPD_NOTIFY_OFF)
		c->set_up = false;

	return NOTIFY_OK;
}

static void consys_remove_notifier(void *dev)
{
	dev_pm_genpd_remove_notifier(dev);
}

#define consys_wait(c, off, cond, us, what) ({						\
	u32 v;										\
	int _ret = readl_poll_timeout((c)->base + (off), v, cond, 500, us);		\
											\
	if (_ret)									\
		dev_err((c)->dev, "%s: %pe (%#010x)\n", what, ERR_PTR(_ret), v);	\
	_ret; })

static void consys_wifi_stop(struct consys *c)
{
	static const struct consys_reg protect[] = { SET(WF_SLP_CTRL, BIT(0)) };
	static const struct consys_reg off[] = {
		CLR(RGU_WF_CPU_RST_B, BIT(0)),
		{ RGU_WF_PWR, 0xffff0080, RGU_WF_PWR_KEY },
	};

	if (!c->wifi_on)
		return;

	WRITE_TABLE(c, protect);
	consys_wait(c, WF_SLP_STATUS, v & BIT(31), 50000, "Wi-Fi bus protection");
	WRITE_TABLE(c, off);
	consys_wait(c, HOST_PWR_STATES, !(v & BIT(30)), 20000, "Wi-Fi core power off");
	c->wifi_on = false;
}

/* switch the Wi-Fi core on and start its boot ROM */
static int consys_wifi_start(struct consys *c)
{
	static const struct consys_reg prepare[] = {
		{ 0x12064, ~0U, 0x01010101 },
		{ 0x12074, ~0U, 0x00000101 },
		CLR(RGU_WF_CPU_RST_B, BIT(0)),
		CLR(WF_SLP_CTRL, BIT(0)),
		{ RGU_WF_PWR, 0xffff0080, RGU_WF_PWR_KEY | BIT(7) },
	};
	static const struct consys_reg debug[] = {
		{ WF_BUSHANG, 0xff, 3 },
		SET(WF_BUSHANG, BIT(31) | BIT(28)),
		{ WF_AP2WF_REMAP, ~0U, WF_DEBUG_CTRL_AO },
		SET(WF_REMAP_WIN, BIT(3)),
		SET(WF_REMAP_WIN, BIT(9)),
		CLR(WF_REMAP_WIN, BIT(9)),
		{ WF_REMAP_WIN, 0xffff0000, 0x04f50000 },
		SET(WF_REMAP_WIN + 0xc, BIT(8)),
		SET(WF_REMAP_WIN, BIT(4) | BIT(3) | BIT(2)),
		SET(HOST_WF_MON_EN, BIT(0)),
		{ HOST_WF_MON_SEL, 0x1f, 0xc },
		SET(RGU_WF_CPU_RST_B, BIT(0)),
	};
	int ret;

	writel(readl(c->base + HOST_WAKEUP_WF) | BIT(0), c->base + HOST_WAKEUP_WF);
	fsleep(1000);

	WRITE_TABLE(c, prepare);
	c->wifi_on = true;
	ret = consys_wait(c, HOST_PWR_STATES, v & BIT(30), 20000, "Wi-Fi core power");
	ret = ret ?: consys_wait(c, WF_SLP_STATUS, !(v & (BIT(31) | BIT(29))), 50000,
				  "Wi-Fi bus");
	/* no access to the Wi-Fi core before this point, it would hang the bus */
	ret = ret ?: consys_wait(c, WF_SLPPROT_STATUS, !(v & (BIT(23) | BIT(21))), 50000,
				  "Wi-Fi DMA bus");
	ret = ret ?: consys_wait(c, WF_IP_VERSION, v == IP_VERSION_WF, 10000,
				  "Wi-Fi core version");
	if (!ret) {
		WRITE_TABLE(c, debug);
		ret = consys_wait(c, HOST_WF_MON_OUT, v == WF_ROM_DONE, 1000000,
				   "Wi-Fi boot ROM");
	}
	if (ret)
		consys_wifi_stop(c);

	return ret;
}

static int consys_bt_protect(struct consys *c, bool on)
{
	static const struct { u32 ctl, status, en, ack; } step[] = {
		{ CONN2BT_SLP_CTL, CONN2BT_SLP_STATUS, BIT(4), BIT(22) },
		{ CONN2BT_SLP_CTL, CONN2BT_SLP_STATUS, BIT(0), BIT(23) },
		{ BT2CONN_SLP_CTL, BT2CONN_SLP_STATUS, BIT(4), BIT(22) },
		{ BT2CONN_SLP_CTL, BT2CONN_SLP_STATUS, BIT(0), BIT(23) },
	};
	int i, err, ret = 0;

	for (i = 0; i < ARRAY_SIZE(step); i++) {
		/* on in the reverse order of off */
		int n = on ? ARRAY_SIZE(step) - 1 - i : i;
		u32 v = readl(c->base + step[n].ctl) & ~step[n].en;

		writel(on ? v | step[n].en : v, c->base + step[n].ctl);
		err = consys_wait(c, step[n].status, !!(v & step[n].ack) == on, 50000,
				  "Bluetooth bus protection");
		ret = ret ?: err;
		if (ret && !on)
			break;
	}

	return ret;
}

static void consys_bt_stop(struct consys *c)
{
	static const struct consys_reg off[] = {
		CLR(CFG_BT_PWRCTL, BIT(0)),
		{ RGU_BT_PWR, 0xffff0080, RGU_BT_PWR_KEY },
		CLR(RGU_BT_CPU_RST_B, BIT(0)),
	};
	/* what the core may have left requested */
	static const struct consys_reg release[] = {
		CLR(RGU_BT_SEMA_RST_B, BIT(0)),
		SET(RGU_BT_SEMA_RST_B, BIT(0)),
		SET(CFG_BT_EMI_CTL, BIT(0)),
		CLR(CFG_BT_EMI_CTL, BIT(0)),
		SET(CFG_BT_EMI_CTL, BIT(1)),
		CLR(CFG_BT_EMI_CTL, BIT(1)),
		CLR(CFG_BT_EMI_CTL, BIT(2)),
		CLR(CFG_BT_EMI_CTL, BIT(3)),
		SET(CFG_BT_EMI_CTL, BIT(5)),
		CLR(CFG_BT_EMI_CTL, BIT(5)),
		CLR(WT_SLP_TOP_CK_2, BIT(0)),
	};
	int i;

	if (!c->bt_on)
		return;

	consys_bt_protect(c, true);
	WRITE_TABLE(c, off);
	fsleep(1000);
	writel(0xf, c->base + BT_SW_IRQ_ACK);
	for (i = 0; i <= 24; i++)
		writel(1, c->base + SEMA_M1_OWN_REL(i));
	WRITE_TABLE(c, release);
	consys_wait(c, WT_SLP_TOP_CK_2, !(v & BIT(1)), 50000, "Bluetooth radio clock off");
	writel(readl(c->base + HOST_WAKEUP_BT) & ~BIT(0), c->base + HOST_WAKEUP_BT);
	c->bt_on = false;
}

/* switch the Bluetooth core on, start its boot ROM and keep it from sleeping */
static int consys_bt_start(struct consys *c)
{
	static const struct consys_reg power[] = {
		CLR(RGU_BT_CPU_RST_B, BIT(0)),
		{ RGU_BT_PWR, 0xffff0080, RGU_BT_PWR_KEY | BIT(7) },
	};
	static const struct consys_reg run[] = {
		{ HOST_BT_IRQ_STAT, ~0U, 1 },
		{ HOST_BT_IRQ_STAT2, ~0U, 1 },
		SET(RGU_BT_CPU_RST_B, BIT(0)),
		{ HOST_BT_MON_SEL, 0x3fffff, 0 },
	};
	static const struct consys_reg own[] = {
		{ BT_SW_IRQ_ACK, ~0U, 3 },
		{ CFG_BT_HOST_CSR_CLR, ~0U, 0x3ff },
		{ HOST_BT_LPCTL, ~0U, 2 },
	};
	u32 v;
	int ret;

	writel(readl(c->base + HOST_WAKEUP_BT) | BIT(0), c->base + HOST_WAKEUP_BT);
	fsleep(1000);

	c->bt_on = true;
	WRITE_TABLE(c, power);
	ret = consys_wait(c, HOST_PWR_STATES, (v & GENMASK(19, 18)) == BIT(18), 50000,
			  "Bluetooth core power");
	if (ret)
		goto err;
	writel(readl(c->base + CFG_BT_PWRCTL) | BIT(0), c->base + CFG_BT_PWRCTL);
	ret = consys_wait(c, RGU_BT_OFF_PWR_ACK, (v & BIT(24)) && (v & BIT(0)), 50000,
			  "Bluetooth core memory power");
	/* no access to the core before this point, it would hang the bus */
	ret = ret ?: consys_bt_protect(c, false);
	if (ret)
		goto err;
	fsleep(400);

	v = readl(c->bt + BT_IP_VERSION);
	if (v != IP_VERSION_BT) {
		dev_err(c->dev, "unknown Bluetooth core version %#010x\n", v);
		ret = -ENODEV;
		goto err;
	}
	writel(readl(c->bt + BT_MCCR) & ~BIT(31), c->bt + BT_MCCR);
	writel(BIT(8) | BIT(5) | BIT(4), c->bt + BT_MCCR_SET);
	v = readl(c->bt + BT_DLY_CHAIN_CTL) & ~GENMASK(19, 16);
	writel(v | BIT(19), c->bt + BT_DLY_CHAIN_CTL);
	writel(readl(c->bt + BT_CKGEN0) | BIT(2), c->bt + BT_CKGEN0);

	v = readl(c->base + HOST_BT_MON_SEL) & GENMASK(31, 22);
	writel(v | 0x300001, c->base + HOST_BT_MON_SEL);
	ret = consys_wait(c, HOST_BT_MON_OUT, v & BIT(15), 50000, "Bluetooth core ready");
	if (ret)
		goto err;

	WRITE_TABLE(c, run);
	ret = readl_poll_timeout(c->bt + BT_SW_DBG_CTL, v, v == BT_ROM_DONE, 5000, 1000000);
	if (ret) {
		dev_err(c->dev, "Bluetooth boot ROM: %pe (%#010x)\n", ERR_PTR(ret), v);
		goto err;
	}

	WRITE_TABLE(c, own);
	ret = consys_wait(c, HOST_BT_LPCTL, !(v & BIT(2)), 100000, "Bluetooth core wake-up");
	if (ret)
		goto err;
	writel(1, c->base + HOST_BT_IRQ_STAT);

	return 0;

err:
	consys_bt_stop(c);
	return ret;
}

/*
 * The consumers are the child devices, which keep the subsystem on while they use their line; one
 * that is asserted after the subsystem went off has nothing left to do.
 */
static int consys_reset_assert(struct reset_controller_dev *rcdev, unsigned long id)
{
	struct consys *c = container_of(rcdev, struct consys, rcdev);

	if (id == MT6878_CONSYS_RST_BT)
		consys_bt_stop(c);
	else
		consys_wifi_stop(c);

	return 0;
}

static int consys_reset_deassert(struct reset_controller_dev *rcdev, unsigned long id)
{
	struct consys *c = container_of(rcdev, struct consys, rcdev);

	if (!pm_runtime_active(c->dev))
		return -EAGAIN;

	return id == MT6878_CONSYS_RST_BT ? consys_bt_start(c) : consys_wifi_start(c);
}

static const struct reset_control_ops consys_reset_ops = {
	.assert = consys_reset_assert,
	.deassert = consys_reset_deassert,
};

/* the power domain is on already and goes off afterwards */
static int consys_runtime_resume(struct device *dev)
{
	struct consys *c = dev_get_drvdata(dev);
	int ret;

	ret = regulator_bulk_enable(ARRAY_SIZE(c->supplies), c->supplies);
	if (ret)
		return ret;
	fsleep(5000);

	ret = consys_init(c);
	if (ret) {
		writel(readl(c->base + CFG_ON_ADIE_CTL) & ~BIT(0), c->base + CFG_ON_ADIE_CTL);
		regulator_bulk_disable(ARRAY_SIZE(c->supplies), c->supplies);
	}

	return ret;
}

static int consys_runtime_suspend(struct device *dev)
{
	struct consys *c = dev_get_drvdata(dev);

	consys_bt_stop(c);
	consys_wifi_stop(c);
	writel(readl(c->base + CFG_ON_ADIE_CTL) & ~BIT(0), c->base + CFG_ON_ADIE_CTL);

	return regulator_bulk_disable(ARRAY_SIZE(c->supplies), c->supplies);
}

static DEFINE_RUNTIME_DEV_PM_OPS(consys_pm_ops, consys_runtime_suspend, consys_runtime_resume,
				 NULL);

static int consys_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;
	struct consys *c;
	int i, ret;

	c = devm_kzalloc(dev, sizeof(*c), GFP_KERNEL);
	if (!c)
		return -ENOMEM;
	c->dev = dev;
	platform_set_drvdata(pdev, c);

	c->base = devm_platform_ioremap_resource(pdev, 0);
	if (IS_ERR(c->base))
		return PTR_ERR(c->base);

	c->bt = devm_platform_ioremap_resource(pdev, 1);
	if (IS_ERR(c->bt))
		return PTR_ERR(c->bt);

	for (i = 0; i < ARRAY_SIZE(c->supplies); i++)
		c->supplies[i].supply = consys_supplies[i];
	ret = devm_regulator_bulk_get(dev, ARRAY_SIZE(c->supplies), c->supplies);
	if (ret)
		return dev_err_probe(dev, ret, "cannot get the supplies\n");

	c->topckgen = syscon_regmap_lookup_by_phandle(dev->of_node, "mediatek,topckgen");
	if (IS_ERR(c->topckgen))
		return dev_err_probe(dev, PTR_ERR(c->topckgen), "no clock generator\n");
	ret = regmap_clear_bits(c->topckgen, CKSYS_CONN_REQ, CKSYS_CONN_REQ_EN);
	if (ret)
		return ret;

	c->pd_nb.notifier_call = consys_pd_notify;
	ret = dev_pm_genpd_add_notifier(dev, &c->pd_nb);
	if (ret)
		return dev_err_probe(dev, ret, "no power domain\n");
	ret = devm_add_action_or_reset(dev, consys_remove_notifier, dev);
	if (ret)
		return ret;

	ret = devm_pm_runtime_enable(dev);
	if (ret)
		return ret;

	c->rcdev.owner = THIS_MODULE;
	c->rcdev.ops = &consys_reset_ops;
	c->rcdev.of_node = dev->of_node;
	c->rcdev.nr_resets = MT6878_CONSYS_RST_NUM;
	ret = devm_reset_controller_register(dev, &c->rcdev);
	if (ret)
		return dev_err_probe(dev, ret, "cannot register the reset lines\n");

	return devm_of_platform_populate(dev);
}

static const struct of_device_id consys_of_match[] = {
	{ .compatible = "mediatek,mt6878-consys" },
	{ }
};
MODULE_DEVICE_TABLE(of, consys_of_match);

static struct platform_driver consys_driver = {
	.probe = consys_probe,
	.driver = {
		.name = "mt6878-consys",
		.of_match_table = consys_of_match,
		.pm = pm_ptr(&consys_pm_ops),
	},
};
module_platform_driver(consys_driver);

MODULE_DESCRIPTION("MediaTek MT6878 radio subsystem driver");
MODULE_LICENSE("GPL");
