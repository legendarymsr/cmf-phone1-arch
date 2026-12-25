// SPDX-License-Identifier: BSD-3-Clause-Clear
/*
 * MT7921 (CONNAC2) Wi-Fi core inside MediaTek phone SoCs
 *
 * The same core as on the MT7921 PCIe card, but its registers lie on the SoC's bus, and
 * the bootloader has already put the firmware into memory: the host only starts it.
 * The parent device (consys) supplies the core with power; its reset line switches the core on
 * and starts the boot ROM.
 *
 * The core may only access the memory region the bootloader has opened for it, so all DMA
 * goes through a restricted DMA pool there.
 */

#include <linux/module.h>
#include <linux/of.h>
#include <linux/of_reserved_mem.h>
#include <linux/platform_device.h>
#include <linux/pm_runtime.h>
#include <linux/reset.h>

#include "soc.h"
#include "../mt76_connac2_mac.h"
#include "../dma.h"
#include "mcu.h"

#define MT_SOC_WF_BASE			0x400000	/* the Wi-Fi core in the CONNSYS space */

/*
 * mt76 accesses the ring registers and the interrupt mask directly at their offset in the
 * PCIe card's BAR (0xd4xxx), without the address translation below. The WFDMA is at 0x24000
 * here, so the register base is moved by the difference.
 */
#define MT_SOC_BASE_SHIFT		0xb0000

#define MT_SOC_TXQ_MCU_WM		15
#define MT_SOC_RXQ_DATA			0
#define MT_SOC_RXQ_EVENT		2		/* and TX done of band 0 */
#define MT_SOC_RXQ_TXDONE1		3		/* TX done of band 1 */

/* interrupt bits: the RX rings start at bit 0 */
#define MT_SOC_INT_RX(_n)		BIT(_n)
#define MT_SOC_INT_TX_MCU		(BIT(25) | HOST_TX_DONE_INT_ENA16)	/* 15, 16 */

struct mt7921_soc_map {
	u32 phys;
	u32 offs;
	u32 size;
};

/* chip address -> offset in the CONNSYS register space */
static const struct mt7921_soc_map mt7921_soc_map[] = {
	{ 0x7c000000, 0x000000, 0x100000 }, /* CONN_INFRA with WFDMA and conn_host_csr_top */
	{ 0x18000000, 0x000000, 0x700000 }, /* the same as seen from the application processor */
	{ 0x54000000, 0x402000, 0x01000 }, /* WFDMA PCIE0 MCU DMA0 */
	{ 0x55000000, 0x403000, 0x01000 }, /* WFDMA PCIE0 MCU DMA1 */
	{ 0x58000000, 0x406000, 0x01000 }, /* WFDMA PCIE1 MCU DMA0 (MEM_DMA) */
	{ 0x59000000, 0x407000, 0x01000 }, /* WFDMA PCIE1 MCU DMA1 */
	{ 0x820c0000, 0x408000, 0x04000 }, /* WF_UMAC_TOP (PLE) */
	{ 0x820c8000, 0x40c000, 0x02000 }, /* WF_UMAC_TOP (PSE) */
	{ 0x820cc000, 0x40e000, 0x02000 }, /* WF_UMAC_TOP (PP), WF_MDP_TOP */
	{ 0x820e0000, 0x420000, 0x00400 }, /* WF_LMAC_TOP BN0 (WF_CFG) */
	{ 0x820e1000, 0x420400, 0x00200 }, /* WF_LMAC_TOP BN0 (WF_TRB) */
	{ 0x820e2000, 0x420800, 0x00400 }, /* WF_LMAC_TOP BN0 (WF_AGG) */
	{ 0x820e3000, 0x420c00, 0x00400 }, /* WF_LMAC_TOP BN0 (WF_ARB) */
	{ 0x820e4000, 0x421000, 0x00400 }, /* WF_LMAC_TOP BN0 (WF_TMAC) */
	{ 0x820e5000, 0x421400, 0x00800 }, /* WF_LMAC_TOP BN0 (WF_RMAC) */
	{ 0x820ce000, 0x421c00, 0x00200 }, /* WF_LMAC_TOP (WF_SEC) */
	{ 0x820e7000, 0x421e00, 0x00200 }, /* WF_LMAC_TOP BN0 (WF_DMA) */
	{ 0x820cf000, 0x422000, 0x01000 }, /* WF_LMAC_TOP (WF_PF) */
	{ 0x820e9000, 0x423400, 0x00200 }, /* WF_LMAC_TOP BN0 (WF_WTBLOFF) */
	{ 0x820ea000, 0x424000, 0x00200 }, /* WF_LMAC_TOP BN0 (WF_ETBF) */
	{ 0x820eb000, 0x424200, 0x00400 }, /* WF_LMAC_TOP BN0 (WF_LPON) */
	{ 0x820ec000, 0x424600, 0x00200 }, /* WF_LMAC_TOP BN0 (WF_INT) */
	{ 0x820ed000, 0x424800, 0x00800 }, /* WF_LMAC_TOP BN0 (WF_MIB) */
	{ 0x820d0000, 0x430000, 0x10000 }, /* WF_LMAC_TOP (WF_WTBLON) */
	{ 0x40000000, 0x470000, 0x10000 }, /* WF_UMAC_SYSRAM */
	{ 0x00400000, 0x480000, 0x10000 }, /* WF_MCU_SYSRAM */
	{ 0x00410000, 0x490000, 0x10000 }, /* WF_MCU_SYSRAM (configure register) */
	{ 0x820f0000, 0x4a0000, 0x00400 }, /* WF_LMAC_TOP BN1 (WF_CFG) */
	{ 0x820f1000, 0x4a0600, 0x00200 }, /* WF_LMAC_TOP BN1 (WF_TRB) */
	{ 0x820f2000, 0x4a0800, 0x00400 }, /* WF_LMAC_TOP BN1 (WF_AGG) */
	{ 0x820f3000, 0x4a0c00, 0x00400 }, /* WF_LMAC_TOP BN1 (WF_ARB) */
	{ 0x820f4000, 0x4a1000, 0x00400 }, /* WF_LMAC_TOP BN1 (WF_TMAC) */
	{ 0x820f5000, 0x4a1400, 0x00800 }, /* WF_LMAC_TOP BN1 (WF_RMAC) */
	{ 0x820f7000, 0x4a1e00, 0x00200 }, /* WF_LMAC_TOP BN1 (WF_DMA) */
	{ 0x820f9000, 0x4a3400, 0x00200 }, /* WF_LMAC_TOP BN1 (WF_WTBLOFF) */
	{ 0x820fa000, 0x4a4000, 0x00200 }, /* WF_LMAC_TOP BN1 (WF_ETBF) */
	{ 0x820fb000, 0x4a4200, 0x00400 }, /* WF_LMAC_TOP BN1 (WF_LPON) */
	{ 0x820fc000, 0x4a4600, 0x00200 }, /* WF_LMAC_TOP BN1 (WF_INT) */
	{ 0x820fd000, 0x4a4800, 0x00800 }, /* WF_LMAC_TOP BN1 (WF_MIB) */
	{ 0x80020000, 0x4b0000, 0x10000 }, /* WF_TOP_MISC_OFF */
	{ 0x81020000, 0x4c0000, 0x10000 }, /* WF_TOP_MISC_ON */
};

static u32 mt7921_soc_map_addr(struct mt792x_dev *dev, u32 addr)
{
	int i;

	/* offsets in the PCIe card's BAR, as the common code uses them */
	if (addr < 0x100000) {
		switch (addr & 0xf0000) {
		case 0x10000:	/* PCIe MAC: not here */
			return U32_MAX;
		case 0xd0000:	/* WFDMA */
			return 0x20000 + (addr & 0xffff);
		case 0xe0000:	/* conn_host_csr_top */
			return 0x60000 + (addr & 0xffff);
		case 0xf0000:	/* CONN_INFRA */
			return addr & 0xffff;
		default:
			return MT_SOC_WF_BASE + addr;
		}
	}

	for (i = 0; i < ARRAY_SIZE(mt7921_soc_map); i++) {
		const struct mt7921_soc_map *map = &mt7921_soc_map[i];

		if (addr >= map->phys && addr - map->phys < map->size)
			return map->offs + (addr - map->phys);
	}

	dev_err_ratelimited(dev->mt76.dev, "access to unknown address %08x\n", addr);
	return U32_MAX;
}

static u32 mt7921_soc_reg_addr(struct mt792x_dev *dev, u32 addr)
{
	addr = mt7921_soc_map_addr(dev, addr);

	/* an access to the core hangs the bus while it is off */
	if (addr >= MT_SOC_WF_BASE && !mt7921_soc(&dev->mt76)->core_on)
		return U32_MAX;

	return addr;
}

static u32 mt7921_soc_rr(struct mt76_dev *mdev, u32 offset)
{
	struct mt792x_dev *dev = container_of(mdev, struct mt792x_dev, mt76);
	u32 addr = mt7921_soc_reg_addr(dev, offset);

	return addr == U32_MAX ? 0 :
	       dev->bus_ops->rr(mdev, addr + MT_SOC_BASE_SHIFT);
}

static void mt7921_soc_wr(struct mt76_dev *mdev, u32 offset, u32 val)
{
	struct mt792x_dev *dev = container_of(mdev, struct mt792x_dev, mt76);
	u32 addr = mt7921_soc_reg_addr(dev, offset);

	if (addr != U32_MAX)
		dev->bus_ops->wr(mdev, addr + MT_SOC_BASE_SHIFT, val);
}

static u32 mt7921_soc_rmw(struct mt76_dev *mdev, u32 offset, u32 mask, u32 val)
{
	struct mt792x_dev *dev = container_of(mdev, struct mt792x_dev, mt76);
	u32 addr = mt7921_soc_reg_addr(dev, offset);

	if (addr == U32_MAX)
		return 0;

	return dev->bus_ops->rmw(mdev, addr + MT_SOC_BASE_SHIFT, mask, val);
}

static int mt7921_soc_dma_init(struct mt792x_dev *dev)
{
	static const struct mt792x_dma_layout layout = {
		.tx_data0 = mt792x_dma_ring(MT7921_TXQ_BAND0, MT7921_TX_RING_SIZE,
					    MT_TX_RING_BASE),
		.tx_mcu = mt792x_dma_ring(MT_SOC_TXQ_MCU_WM, MT7921_TX_MCU_RING_SIZE,
					  MT_TX_RING_BASE),
		.tx_fwdl = mt792x_dma_ring(MT7921_TXQ_FWDL, MT7921_TX_FWDL_RING_SIZE,
					   MT_TX_RING_BASE),
		.tx_done = mt792x_dma_ring(MT_SOC_RXQ_TXDONE1, MT7921_RX_MCU_WA_RING_SIZE,
					   MT_RX_EVENT_RING_BASE),
		.rx_mcu = mt792x_dma_ring(MT_SOC_RXQ_EVENT, MT7921_RX_MCU_WA_RING_SIZE,
					  MT_RX_EVENT_RING_BASE),
		.rx_data = mt792x_dma_ring(MT_SOC_RXQ_DATA, MT7921_RX_RING_SIZE,
					   MT_RX_EVENT_RING_BASE),
	};
	int ret;

	ret = mt792x_dma_alloc_queues(dev, &layout);
	if (ret)
		return ret;

	ret = mt76_init_queues(dev, mt792x_poll_rx);
	if (ret < 0)
		return ret;

	netif_napi_add_tx(dev->mt76.tx_napi_dev, &dev->mt76.tx_napi,
			  mt792x_poll_tx);
	napi_enable(&dev->mt76.tx_napi);

	return mt792x_dma_enable(dev);
}

/* the firmware is in memory already: tell the boot ROM to run it */
static int mt7921_soc_start_firmware(struct mt792x_dev *dev)
{
	struct {
		__le32 override;
		__le32 addr;
	} __packed req = {};
	int ret;

	ret = mt76_mcu_send_msg(&dev->mt76, MCU_CMD(FW_IMAGE_START),
				&req, sizeof(req), true);
	if (ret) {
		dev_err(dev->mt76.dev, "cannot start the firmware: %d\n", ret);
		return ret;
	}

	if (!mt76_poll_msec(dev, MT_CONN_ON_MISC, MT_TOP_MISC2_FW_N9_RDY,
			    MT_TOP_MISC2_FW_N9_RDY, 1500)) {
		dev_err(dev->mt76.dev, "firmware not ready: %#x\n",
			mt76_rr(dev, MT_CONN_ON_MISC));
		return -EIO;
	}

	return 0;
}

static int mt7921_soc_mcu_init(struct mt792x_dev *dev)
{
	static const struct mt76_mcu_ops mcu_ops = {
		.headroom = sizeof(struct mt76_connac2_mcu_txd),
		.mcu_skb_send_msg = mt7921_soc_mcu_send_message,
		.mcu_parse_response = mt7921_mcu_parse_response,
	};
	int ret;

	dev->mt76.mcu_ops = &mcu_ops;

	ret = __mt792xe_mcu_drv_pmctrl(dev);
	if (ret)
		return ret;

	mt7921_soc_nvram_load(dev);

	ret = mt7921_soc_start_firmware(dev);
	if (!ret)
		ret = mt7921_mcu_firmware_started(dev, NULL);
	if (!ret)
		ret = mt7921_soc_nvram_send(dev);

	return ret;
}

static int mt7921_soc_core_on(struct mt7921_soc *soc)
{
	int ret;

	ret = reset_control_deassert(soc->rst);
	soc->core_on = !ret;

	return ret;
}

static void mt7921_soc_core_off(struct mt7921_soc *soc)
{
	soc->core_on = false;
	reset_control_assert(soc->rst);
}

/* stop everything that uses the core and switch it off */
static void mt7921_soc_stop(struct mt792x_dev *dev)
{
	struct mt7921_soc *soc = mt7921_soc(&dev->mt76);
	int i;

	mt76_connac_free_pending_tx_skbs(&dev->pm, NULL);

	mt76_wr(dev, dev->irq_map->host_irq_enable, 0);
	disable_irq(soc->irq);
	tasklet_kill(&dev->mt76.irq_tasklet);

	set_bit(MT76_MCU_RESET, &dev->mphy.state);
	wake_up(&dev->mt76.mcu.wait);
	skb_queue_purge(&dev->mt76.mcu.res_q);

	mt76_txq_schedule_all(&dev->mphy);

	mt76_worker_disable(&dev->mt76.tx_worker);
	mt76_for_each_q_rx(&dev->mt76, i)
		napi_disable(&dev->mt76.napi[i]);
	napi_disable(&dev->mt76.tx_napi);

	mt76_connac2_tx_token_put(&dev->mt76);
	idr_init(&dev->mt76.token);

	skb_queue_purge(&soc->ba_events);
	mt7921_soc_core_off(soc);
}

/* the way back; NAPI and the interrupt are on again also after an error */
static int mt7921_soc_start(struct mt792x_dev *dev)
{
	struct mt7921_soc *soc = mt7921_soc(&dev->mt76);
	int i, ret;

	/* the firmware starts without interfaces and stations */
	memset(soc->bss, 0, sizeof(soc->bss));
	memset(soc->sta, 0, sizeof(soc->sta));

	ret = mt7921_soc_core_on(soc);
	if (!ret)
		ret = __mt792xe_mcu_drv_pmctrl(dev);
	if (!ret)
		ret = mt792x_wpdma_reset(dev, true);

	mt76_for_each_q_rx(&dev->mt76, i)
		napi_enable(&dev->mt76.napi[i]);
	napi_enable(&dev->mt76.tx_napi);

	local_bh_disable();
	mt76_for_each_q_rx(&dev->mt76, i)
		napi_schedule(&dev->mt76.napi[i]);
	napi_schedule(&dev->mt76.tx_napi);
	local_bh_enable();

	dev->fw_assert = false;
	clear_bit(MT76_MCU_RESET, &dev->mphy.state);
	enable_irq(soc->irq);

	if (!ret)
		ret = mt7921_soc_mcu_init(dev);
	if (!ret)
		ret = mt7921_mac_init(dev);

	mt76_worker_enable(&dev->mt76.tx_worker);

	return ret;
}

static int mt7921_soc_init_reset(struct mt792x_dev *dev)
{
	return -EOPNOTSUPP;	/* a start that fails at the probe is not repeated */
}

static int mt7921_soc_reset(struct mt792x_dev *dev)
{
	int ret;

	mt7921_soc_stop(dev);
	ret = mt7921_soc_start(dev);

	return ret ?: __mt7921_start(&dev->phy);
}

static void mt7921_soc_rx_skb(struct mt76_dev *mdev, enum mt76_rxq_id q,
			      struct sk_buff *skb, u32 *info)
{
	u32 rxd0 = le32_to_cpu(*(__le32 *)skb->data);

	/* flag 1: a frame, not an event */
	if (FIELD_GET(MT_RXD0_PKT_TYPE, rxd0) == PKT_TYPE_RX_EVENT &&
	    FIELD_GET(MT_RXD0_PKT_FLAG, rxd0) != 0x1) {
		if (mt7921_soc_mcu_rx_event(mt7921_soc(mdev), skb))
			return;
	}

	mt7921_queue_rx_skb(mdev, q, skb, info);
}

static int mt7921_soc_probe(struct platform_device *pdev)
{
	static const struct mt76_driver_ops drv_ops = {
		/* txwi_size = txd size + txp size */
		.txwi_size = MT_TXD_SIZE + sizeof(struct mt76_connac_hw_txp),
		.drv_flags = MT_DRV_TXWI_NO_FREE | MT_DRV_HW_MGMT_TXQ |
			     MT_DRV_AMSDU_OFFLOAD,
		.survey_flags = SURVEY_INFO_TIME_TX |
				SURVEY_INFO_TIME_RX |
				SURVEY_INFO_TIME_BSS_RX,
		.token_size = MT7921_TOKEN_SIZE,
		.tx_prepare_skb = mt7921e_tx_prepare_skb,
		.tx_complete_skb = mt76_connac_tx_complete_skb,
		.rx_check = mt7921_rx_check,
		.rx_skb = mt7921_soc_rx_skb,
		.rx_poll_complete = mt792x_rx_poll_complete,
		.sta_add = mt7921_mac_sta_add,
		.sta_event = mt7921_mac_sta_event,
		.sta_remove = mt7921_mac_sta_remove,
		.update_survey = mt792x_update_channel,
		.set_channel = mt7921_set_channel,
	};
	static const struct mt792x_hif_ops hif_ops = {
		.init_reset = mt7921_soc_init_reset,
		.reset = mt7921_soc_reset,
		.mcu_init = mt7921_soc_mcu_init,
		.drv_own = mt792xe_mcu_drv_pmctrl,
		.fw_own = mt792xe_mcu_fw_pmctrl,
	};
	static const struct mt792x_irq_map irq_map = {
		.host_irq_enable = MT_WFDMA0_HOST_INT_ENA,
		.tx = {
			.all_complete_mask = MT_INT_TX_DONE_BAND0 | MT_SOC_INT_TX_MCU,
			.mcu_complete_mask = MT_SOC_INT_TX_MCU,
		},
		.rx = {
			.all_complete_mask = MT_SOC_INT_RX(MT_SOC_RXQ_DATA) |
					     MT_SOC_INT_RX(MT_SOC_RXQ_EVENT) |
					     MT_SOC_INT_RX(MT_SOC_RXQ_TXDONE1),
			.data_complete_mask = MT_SOC_INT_RX(MT_SOC_RXQ_DATA),
			.wm_complete_mask = MT_SOC_INT_RX(MT_SOC_RXQ_EVENT),
			.wm2_complete_mask = MT_SOC_INT_RX(MT_SOC_RXQ_TXDONE1),
		},
	};
	struct device *device = &pdev->dev;
	struct mt76_bus_ops *bus_ops;
	struct mt792x_dev *dev;
	struct reset_control *rst;
	struct mt76_dev *mdev;
	struct mt7921_soc *soc;
	struct resource *res;
	void __iomem *regs;
	int irq, ret;

	irq = platform_get_irq(pdev, 0);
	if (irq < 0)
		return irq;

	/* the parent uses the same registers, so they are not requested here */
	res = platform_get_resource(pdev, IORESOURCE_MEM, 0);
	if (!res)
		return -EINVAL;
	regs = devm_ioremap(device, res->start, resource_size(res));
	if (!regs)
		return -ENOMEM;

	rst = devm_reset_control_get_exclusive(device, "consys");
	if (IS_ERR(rst))
		return dev_err_probe(device, PTR_ERR(rst), "no reset line\n");

	ret = of_reserved_mem_device_init(device);
	if (ret)
		return dev_err_probe(device, ret, "no DMA memory\n");

	ret = dma_set_mask_and_coherent(device, DMA_BIT_MASK(32));
	if (ret)
		goto err_mem;

	mdev = mt76_alloc_device(device, sizeof(struct mt7921_soc), &mt7921_ops, &drv_ops);
	if (!mdev) {
		ret = -ENOMEM;
		goto err_mem;
	}
	platform_set_drvdata(pdev, mdev);

	dev = container_of(mdev, struct mt792x_dev, mt76);
	dev->fw_features = MT792x_FW_CAP_CNM;	/* the firmware shares out the channel time */
	dev->is_soc = true;
	dev->hif_ops = &hif_ops;
	dev->irq_map = &irq_map;
	mt76_mmio_init(mdev, regs - MT_SOC_BASE_SHIFT);
	tasklet_init(&mdev->irq_tasklet, mt792x_irq_tasklet, (unsigned long)dev);

	soc = mt7921_soc(mdev);
	soc->rst = rst;
	soc->irq = irq;
	init_completion(&soc->sta_done);
	skb_queue_head_init(&soc->ba_events);
	INIT_WORK(&soc->ba_work, mt7921_soc_ba_work);
	INIT_DELAYED_WORK(&soc->scan_timeout, mt7921_soc_scan_timeout);

	dev->phy.dev = dev;
	dev->phy.mt76 = &mdev->phy;
	mdev->phy.priv = &dev->phy;
	dev->bus_ops = mdev->bus;
	bus_ops = devm_kmemdup(device, dev->bus_ops, sizeof(*bus_ops), GFP_KERNEL);
	if (!bus_ops) {
		ret = -ENOMEM;
		goto err_free_dev;
	}
	bus_ops->rr = mt7921_soc_rr;
	bus_ops->wr = mt7921_soc_wr;
	bus_ops->rmw = mt7921_soc_rmw;
	mdev->bus = bus_ops;

	/* this switches the parent on */
	pm_runtime_enable(device);
	ret = pm_runtime_resume_and_get(device);
	if (ret) {
		dev_err_probe(device, ret, "cannot switch the radio subsystem on\n");
		goto err_pm;
	}

	ret = mt7921_soc_core_on(soc);
	if (ret) {
		dev_err_probe(device, ret, "cannot start the core\n");
		goto err_put;
	}

	ret = __mt792xe_mcu_drv_pmctrl(dev);
	if (ret)
		goto err_core;

	/* the ID register is out of reach here; the vendor driver assumes this ID as well */
	mdev->rev = 0x7961 << 16;

	mt76_wr(dev, irq_map.host_irq_enable, 0);
	ret = devm_request_irq(device, irq, mt792x_irq_handler, 0, KBUILD_MODNAME, dev);
	if (ret)
		goto err_core;

	ret = mt7921_soc_dma_init(dev);
	if (ret)
		goto err_dma;

	/* the firmware negotiates the aggregation of sent frames itself */
	ieee80211_hw_set(mdev->hw, TX_AMPDU_SETUP_IN_HW);

	ret = mt7921_register_device(dev);
	if (ret)
		goto err_dma;

	return 0;

err_dma:
	mt76_wr(dev, irq_map.host_irq_enable, 0);
	devm_free_irq(device, irq, dev);
	tasklet_kill(&mdev->irq_tasklet);
	mt792x_dma_cleanup(dev);
err_core:
	mt7921_soc_core_off(soc);
	mt7921_soc_nvram_release(dev);
err_put:
	pm_runtime_put_sync(device);
err_pm:
	pm_runtime_disable(device);
err_free_dev:
	mt76_free_device(mdev);
err_mem:
	of_reserved_mem_device_release(device);
	return ret;
}

static void mt7921_soc_remove(struct platform_device *pdev)
{
	struct mt76_dev *mdev = platform_get_drvdata(pdev);
	struct mt792x_dev *dev = container_of(mdev, struct mt792x_dev, mt76);
	struct mt7921_soc *soc = mt7921_soc(mdev);
	struct mt76_connac_pm *pm = &dev->pm;
	int i;

	cancel_work_sync(&dev->init_work);
	/* a command that fails from now on must not start a reset */
	dev->hw_init_done = false;
	cancel_work_sync(&dev->reset_work);
	mt76_unregister_device(mdev);
	mt76_for_each_q_rx(mdev, i)
		napi_disable(&mdev->napi[i]);
	cancel_delayed_work_sync(&pm->ps_work);
	cancel_work_sync(&pm->wake_work);
	cancel_work_sync(&soc->ba_work);
	cancel_delayed_work_sync(&soc->scan_timeout);
	skb_queue_purge(&soc->ba_events);

	mt76_connac2_tx_token_put(mdev);
	__mt792x_mcu_drv_pmctrl(dev);
	mt76_wr(dev, dev->irq_map->host_irq_enable, 0);
	mt792x_dma_cleanup(dev);
	skb_queue_purge(&mdev->mcu.res_q);

	set_bit(MT76_REMOVED, &mdev->phy.state);
	devm_free_irq(&pdev->dev, soc->irq, dev);
	tasklet_kill(&mdev->irq_tasklet);
	mt7921_soc_core_off(soc);
	mt7921_soc_nvram_release(dev);
	pm_runtime_put_sync(&pdev->dev);
	pm_runtime_disable(&pdev->dev);
	mt76_free_device(mdev);
	of_reserved_mem_device_release(&pdev->dev);
}

/*
 * Without wake-up over Wi-Fi mac80211 has closed all connections and interfaces by now, so the
 * core goes off and starts anew at the resume.
 */
static int mt7921_soc_suspend(struct device *device)
{
	struct mt76_dev *mdev = dev_get_drvdata(device);
	struct mt792x_dev *dev = container_of(mdev, struct mt792x_dev, mt76);
	struct mt76_connac_pm *pm = &dev->pm;

	pm->suspended = true;
	flush_work(&dev->init_work);
	flush_work(&dev->reset_work);
	cancel_delayed_work_sync(&pm->ps_work);
	cancel_work_sync(&pm->wake_work);
	cancel_work_sync(&mt7921_soc(mdev)->ba_work);
	cancel_delayed_work_sync(&mt7921_soc(mdev)->scan_timeout);

	mt7921_soc_stop(dev);

	return pm_runtime_force_suspend(device);
}

static int mt7921_soc_resume(struct device *device)
{
	struct mt76_dev *mdev = dev_get_drvdata(device);
	struct mt792x_dev *dev = container_of(mdev, struct mt792x_dev, mt76);
	int ret;

	ret = pm_runtime_force_resume(device);
	if (ret)
		return ret;

	ret = mt7921_soc_start(dev);
	dev->pm.suspended = false;
	if (ret)
		mt792x_reset(mdev);

	return ret;
}

static DEFINE_SIMPLE_DEV_PM_OPS(mt7921_soc_pm_ops, mt7921_soc_suspend, mt7921_soc_resume);

static const struct of_device_id mt7921_soc_of_match[] = {
	{ .compatible = "mediatek,mt6878-wmac" },
	{ }
};
MODULE_DEVICE_TABLE(of, mt7921_soc_of_match);

struct platform_driver mt7921_soc_driver = {
	.driver = {
		.name = "mt7921-soc",
		.of_match_table = mt7921_soc_of_match,
		.pm = pm_sleep_ptr(&mt7921_soc_pm_ops),
	},
	.probe = mt7921_soc_probe,
	.remove = mt7921_soc_remove,
};
