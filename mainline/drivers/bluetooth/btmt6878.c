// SPDX-License-Identifier: GPL-2.0-only
/*
 * Bluetooth core of the MediaTek MT6878 (Dimensity 7300)
 *
 * The core is part of the radio subsystem (mt6878-consys): the parent device supplies it with
 * power, and its reset line switches the core on and starts its boot ROM. The bootloader has
 * already put the firmware into memory. HCI packets go through two rings behind the firmware,
 * one for each direction, as a byte stream in the H:4 format; a doorbell register on each side
 * tells about new data.
 *
 * Voice does not go through the rings: the core shares a small memory with the host for it and
 * raises an interrupt of its own every 22.5 ms (the same interface as in sound/soc/mediatek/
 * common/mtk-btcvsd.c). The data in it is what goes over the air, so only "transparent"
 * connections work, for which the host does the coding (mSBC). The driver makes HCI packets of it.
 *
 * The core is off while the HCI device is closed, and loses its setup then. It does not sleep
 * by itself while it is on.
 */

#include <linux/bitfield.h>
#include <linux/bits.h>
#include <linux/interrupt.h>
#include <linux/io.h>
#include <linux/iopoll.h>
#include <linux/kfifo.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/of.h>
#include <linux/of_reserved_mem.h>
#include <linux/platform_device.h>
#include <linux/pm_runtime.h>
#include <linux/reset.h>
#include <linux/unaligned.h>
#include <linux/usb.h>		/* for btmtk.h */

#include <net/bluetooth/bluetooth.h>
#include <net/bluetooth/hci_core.h>

#include "btmtk.h"

/* doorbells */
#define DB_TO_CORE		0x0c
#define DB_TO_CORE_DATA		(BIT(0) | BIT(1))
#define DB_STATUS		0x10
#define DB_ACK			0x14
#define DB_LOG			BIT(0)
#define DB_CORE_RESET		BIT(1)	/* the firmware has crashed */
#define DB_CHIP_RESET		BIT(2)
#define DB_DATA			BIT(3)
#define DB_ALL			GENMASK(3, 0)
#define DB_DEAD			0xdeadfeed	/* read while the bus is off */

/* the rings: header, control block of each side, then two buffers with a guard behind each */
#define RING_OFFSET		0xba0000
#define RING_SIZE		0x8000
#define RING_KEY		0x55665566
#define RING_GUARD		0xdeadbeef
#define RING_GUARD_SIZE		32
#define RING_HOST		0x20
#define RING_CORE		0x40
#define RING_TX_PUSH		0x00	/* in both control blocks */
#define RING_RX_POP		0x04
#define RING_CTRL_GUARD		0x1c
#define RING_BUF_SIZE		((RING_SIZE - 0x60 - 2 * RING_GUARD_SIZE) / 2)
#define RING_TX_BUF		0x60
#define RING_RX_BUF		(RING_TX_BUF + RING_BUF_SIZE + RING_GUARD_SIZE)

/* voice */
#define SCO_RX_ADDR		0x140	/* where the core has put the received data */
#define SCO_TX_ADDR		0x144	/* where it takes the next data from */
#define SCO_ADDR		GENMASK(15, 0)
#define SCO_CTRL		0x148
/* bits 0 to 17: the radio packets that arrived intact */
#define SCO_CTRL_TYPE		GENMASK(20, 18)
#define SCO_CTRL_TX_NREADY	BIT(21)
#define SCO_CTRL_RX_READY	BIT(22)
#define SCO_CTRL_TX_UNDERFLOW	BIT(23)
#define SCO_CTRL_RX_OVERFLOW	BIT(24)
#define SCO_CTRL_INT		BIT(31)
#define SCO_CTRL_CLEAR		(SCO_CTRL_TX_NREADY | SCO_CTRL_RX_READY | SCO_CTRL_RX_OVERFLOW | \
				 SCO_CTRL_INT)
#define SCO_MEM_SIZE		0x10000
#define SCO_MAX			180	/* bytes for each interrupt */
#define SCO_FRAME		60	/* bytes in an HCI packet, one mSBC frame */
#define SCO_AIR_TRANSPARENT	3

#define HCI_OP_MTK_WMT		0xfc6f
#define WMT_TIMEOUT		msecs_to_jiffies(2000)
#define WMT_OFF_TIMEOUT		msecs_to_jiffies(100)
#define WMT_FROM_CORE		2

struct btmt6878 {
	struct device *dev;
	struct hci_dev *hdev;
	void __iomem *db;
	void __iomem *ring;
	struct reset_control *rst;
	int irq;
	unsigned long irq_on;		/* bit 0 */
	bool opened;
	bool dead;			/* no more access until the next open */

	struct mutex tx_lock;		/* the ring towards the core */

	void __iomem *sco_reg;
	void __iomem *sco_mem;
	int sco_irq;
	unsigned long sco_on;		/* bit 0 */
	u16 sco_handle;
	bool sco_first;			/* no interrupt yet */
	bool sco_filled;		/* enough data to send without a gap */
	DECLARE_KFIFO(sco_tx, u8, 1024);

	struct completion wmt_done;
	u8 wmt_op;			/* the answer that is awaited, or 0 */
	u8 wmt_status;
};

static void btmt6878_irq_enable(struct btmt6878 *bt)
{
	if (!test_and_set_bit(0, &bt->irq_on))
		enable_irq(bt->irq);
}

static void btmt6878_irq_disable(struct btmt6878 *bt)
{
	if (test_and_clear_bit(0, &bt->irq_on))
		disable_irq(bt->irq);
	else
		synchronize_irq(bt->irq);
}

static void btmt6878_ring_init(struct btmt6878 *bt)
{
	const u32 header[] = {
		RING_KEY, 0, RING_HOST, RING_CORE,
		RING_TX_BUF, RING_BUF_SIZE, RING_RX_BUF, RING_BUF_SIZE,
	};
	int i;

	memset_io(bt->ring, 0, RING_SIZE);
	for (i = 0; i < ARRAY_SIZE(header); i++)
		writel(header[i], bt->ring + i * 4);
	writel(RING_GUARD, bt->ring + RING_HOST + RING_CTRL_GUARD);
	writel(RING_GUARD, bt->ring + RING_CORE + RING_CTRL_GUARD);
	for (i = 0; i < RING_GUARD_SIZE; i += 4) {
		writel(RING_GUARD, bt->ring + RING_TX_BUF + RING_BUF_SIZE + i);
		writel(RING_GUARD, bt->ring + RING_RX_BUF + RING_BUF_SIZE + i);
	}
}

static u32 btmt6878_tx_space(struct btmt6878 *bt, u32 push)
{
	u32 pop = readl(bt->ring + RING_CORE + RING_RX_POP);

	if (pop >= RING_BUF_SIZE)
		return 0;

	return (pop + RING_BUF_SIZE - push - 1) % RING_BUF_SIZE;
}

static int btmt6878_tx(struct btmt6878 *bt, const u8 *data, u32 len)
{
	u32 push, first, space;
	int ret;

	guard(mutex)(&bt->tx_lock);

	if (READ_ONCE(bt->dead))
		return -ENODEV;

	push = readl(bt->ring + RING_HOST + RING_TX_PUSH);
	ret = read_poll_timeout(btmt6878_tx_space, space, space >= len, 100, 100000, false,
				bt, push);
	if (ret)
		return ret;

	first = min(len, RING_BUF_SIZE - push);
	memcpy_toio(bt->ring + RING_TX_BUF + push, data, first);
	memcpy_toio(bt->ring + RING_TX_BUF, data + first, len - first);
	/* the data has to arrive before the pointer, and that before the doorbell */
	writel((push + len) % RING_BUF_SIZE, bt->ring + RING_HOST + RING_TX_PUSH);
	writel(DB_TO_CORE_DATA, bt->db + DB_TO_CORE);

	return 0;
}

static void btmt6878_rx_copy(struct btmt6878 *bt, u32 pop, void *data, u32 len)
{
	u32 first = min(len, RING_BUF_SIZE - pop);

	memcpy_fromio(data, bt->ring + RING_RX_BUF + pop, first);
	memcpy_fromio(data + first, bt->ring + RING_RX_BUF, len - first);
}

/* the size of a radio packet and their number for each interrupt */
static const struct {
	u8 len;
	u8 num;
} btmt6878_sco_types[] = {
	{ 30, 6 }, { 60, 3 }, { 90, 2 }, { 120, 1 }, { 10, 18 }, { 20, 9 },
};

static void btmt6878_sco_start(struct btmt6878 *bt, u16 handle)
{
	if (test_and_set_bit(0, &bt->sco_on))
		return;

	bt->sco_handle = handle;
	bt->sco_first = true;
	bt->sco_filled = false;
	kfifo_reset_out(&bt->sco_tx);
	enable_irq(bt->sco_irq);
}

static void btmt6878_sco_stop(struct btmt6878 *bt)
{
	if (test_and_clear_bit(0, &bt->sco_on))
		disable_irq(bt->sco_irq);
}

static void btmt6878_sco_rx(struct btmt6878 *bt, u32 ctrl, u32 len, u32 num)
{
	void __iomem *src = bt->sco_mem + (readl(bt->sco_reg + SCO_RX_ADDR) & SCO_ADDR);
	u32 stride = ALIGN(len, 4), i;
	u8 data[SCO_MAX];

	for (i = 0; i < num; i++) {
		u32 block[120 / 4];

		__ioread32_copy(block, src + i * stride, stride / 4);
		memcpy(data + i * len, block, len);
	}

	for (i = 0; i < len * num; i += SCO_FRAME) {
		struct hci_sco_hdr *hdr;
		struct sk_buff *skb;
		bool good = true;
		u32 j;

		for (j = i / len; j <= (i + SCO_FRAME - 1) / len; j++)
			good &= !!(ctrl & BIT(j));

		skb = bt_skb_alloc(HCI_SCO_HDR_SIZE + SCO_FRAME, GFP_KERNEL);
		if (!skb) {
			bt->hdev->stat.err_rx++;
			return;
		}
		hci_skb_pkt_type(skb) = HCI_SCODATA_PKT;
		hdr = skb_put(skb, HCI_SCO_HDR_SIZE);
		/* 1: possibly invalid data */
		hdr->handle = cpu_to_le16(hci_handle_pack(bt->sco_handle, good ? 0 : 1));
		hdr->dlen = SCO_FRAME;
		skb_put_data(skb, data + i, SCO_FRAME);
		bt->hdev->stat.byte_rx += skb->len;
		hci_recv_frame(bt->hdev, skb);
	}
}

static bool btmt6878_sco_send(struct btmt6878 *bt, u32 len, u32 num)
{
	void __iomem *dst = bt->sco_mem + (readl(bt->sco_reg + SCO_TX_ADDR) & SCO_ADDR);
	u32 stride = ALIGN(len, 4), avail = kfifo_len(&bt->sco_tx), i;

	/* after a gap, wait for the data of two interrupts */
	bt->sco_filled = avail >= (bt->sco_filled ? 1 : 2) * len * num;
	if (!bt->sco_filled)
		return false;

	for (i = 0; i < num; i++) {
		u32 block[120 / 4] = {};

		if (kfifo_out(&bt->sco_tx, (u8 *)block, len) != len)
			return false;
		__iowrite32_copy(dst + i * stride, block, stride / 4);
	}

	return true;
}

static irqreturn_t btmt6878_sco_irq(int irq, void *data)
{
	struct btmt6878 *bt = data;
	u32 ctrl = readl(bt->sco_reg + SCO_CTRL), type, len, num;
	bool sent = false;

	if (ctrl == DB_DEAD) {
		if (test_and_clear_bit(0, &bt->sco_on))
			disable_irq_nosync(irq);
		return IRQ_HANDLED;
	}

	type = FIELD_GET(SCO_CTRL_TYPE, ctrl);
	if ((ctrl & SCO_CTRL_INT) && type < ARRAY_SIZE(btmt6878_sco_types)) {
		len = btmt6878_sco_types[type].len;
		num = btmt6878_sco_types[type].num;
		/* the first one comes before there is any data */
		if (!bt->sco_first)
			btmt6878_sco_rx(bt, ctrl, len, num);
		bt->sco_first = false;
		sent = btmt6878_sco_send(bt, len, num);
	}

	ctrl = readl(bt->sco_reg + SCO_CTRL) & ~(SCO_CTRL_CLEAR | SCO_CTRL_TX_UNDERFLOW);
	writel(ctrl | (sent ? 0 : SCO_CTRL_TX_UNDERFLOW), bt->sco_reg + SCO_CTRL);

	return IRQ_HANDLED;
}

/* start and stop the exchange of voice data with the connection */
static void btmt6878_sco_event(struct btmt6878 *bt, const struct sk_buff *skb)
{
	const void *ev = skb->data + HCI_EVENT_HDR_SIZE;
	u32 len = skb->len - HCI_EVENT_HDR_SIZE;

	if (skb->data[0] == HCI_EV_SYNC_CONN_COMPLETE) {
		const struct hci_ev_sync_conn_complete *sync = ev;

		if (len < sizeof(*sync) || sync->status)
			return;
		if (sync->air_mode == SCO_AIR_TRANSPARENT)
			btmt6878_sco_start(bt, hci_handle(le16_to_cpu(sync->handle)));
		else
			bt_dev_warn(bt->hdev, "no sound with air mode %u", sync->air_mode);
	} else if (skb->data[0] == HCI_EV_DISCONN_COMPLETE) {
		const struct hci_ev_disconn_complete *disc = ev;

		if (len >= sizeof(*disc) && !disc->status &&
		    hci_handle(le16_to_cpu(disc->handle)) == bt->sco_handle)
			btmt6878_sco_stop(bt);
	}
}

/* length of the packet with its type byte, 0 if there is too little of it to know */
static int btmt6878_packet_len(const u8 *h, u32 avail)
{
	switch (h[0]) {
	case HCI_EVENT_PKT:
		return avail < 1 + HCI_EVENT_HDR_SIZE ? 0 : 1 + HCI_EVENT_HDR_SIZE + h[2];
	case HCI_SCODATA_PKT:
		return avail < 1 + HCI_SCO_HDR_SIZE ? 0 : 1 + HCI_SCO_HDR_SIZE + h[3];
	case HCI_ACLDATA_PKT:
		if (avail < 1 + HCI_ACL_HDR_SIZE)
			return 0;
		return 1 + HCI_ACL_HDR_SIZE + get_unaligned_le16(h + 3);
	case HCI_ISODATA_PKT:
		if (avail < 1 + HCI_ISO_HDR_SIZE)
			return 0;
		return 1 + HCI_ISO_HDR_SIZE + hci_iso_data_len(get_unaligned_le16(h + 3));
	default:
		return -EILSEQ;
	}
}

/*
 * The core claims to support two things, but refuses the commands for them: synchronization
 * trains, whose parameters the setup wants to read and would fail (page 2 of the features), and
 * the newer commands that read the codecs and their abilities. Hide both.
 */
static void btmt6878_fix_features(struct sk_buff *skb)
{
	const struct hci_ev_cmd_complete *ev = (void *)(skb->data + HCI_EVENT_HDR_SIZE);
	u8 *rp = skb->data + HCI_EVENT_HDR_SIZE + sizeof(*ev);
	int len = skb->len - HCI_EVENT_HDR_SIZE - (int)sizeof(*ev);

	if (len < 1 || skb->data[0] != HCI_EV_CMD_COMPLETE || rp[0])
		return;

	switch (le16_to_cpu(ev->opcode)) {
	case HCI_OP_READ_LOCAL_EXT_FEATURES: {
		struct hci_rp_read_local_ext_features *f = (void *)rp;

		if (len >= sizeof(*f) && f->page == 2)
			f->features[0] &= ~LMP_SYNC_TRAIN;
		break;
	}
	case HCI_OP_READ_LOCAL_COMMANDS: {
		struct hci_rp_read_local_commands *c = (void *)rp;

		if (len >= sizeof(*c))
			c->commands[45] &= ~(BIT(2) | BIT(3));
		break;
	}
	}
}

static void btmt6878_recv_event(struct btmt6878 *bt, struct sk_buff *skb)
{
	const struct btmtk_hci_wmt_evt *wmt = (void *)skb->data;
	u8 op = READ_ONCE(bt->wmt_op);

	/* the last header byte is already the first one of the answer */
	if (op && skb->len >= sizeof(*wmt) && wmt->hhdr.evt == HCI_EV_WMT &&
	    wmt->whdr.dir == WMT_FROM_CORE && wmt->whdr.op == op) {
		WRITE_ONCE(bt->wmt_op, 0);
		bt->wmt_status = wmt->whdr.flag;
		complete(&bt->wmt_done);
		kfree_skb(skb);
		return;
	}

	btmt6878_fix_features(skb);
	btmt6878_sco_event(bt, skb);
	hci_recv_frame(bt->hdev, skb);
}

/* the firmware sends its own reports as data for connections that do not exist */
static void btmt6878_recv_acl(struct btmt6878 *bt, struct sk_buff *skb)
{
	switch (le16_to_cpu(hci_acl_hdr(skb)->handle)) {
	case 0x05fe:	/* log */
	case 0x05ff:	/* log */
	case 0x2efd:	/* state of the radio, after a connection was made */
		hci_recv_diag(bt->hdev, skb);
		return;
	}

	hci_recv_frame(bt->hdev, skb);
}

/* stop the use of a core that does not work any more, and start it anew */
static void btmt6878_fail(struct btmt6878 *bt)
{
	if (bt->dead)
		return;

	WRITE_ONCE(bt->dead, true);
	btmt6878_sco_stop(bt);
	hci_reset_dev(bt->hdev);
}

static void btmt6878_rx(struct btmt6878 *bt)
{
	u32 pop = readl(bt->ring + RING_HOST + RING_RX_POP);

	for (;;) {
		u32 push = readl(bt->ring + RING_CORE + RING_TX_PUSH), avail;
		struct sk_buff *skb;
		u8 h[5] = {};
		int len;

		if (push >= RING_BUF_SIZE) {
			bt_dev_err(bt->hdev, "broken ring: %#x", push);
			btmt6878_fail(bt);
			return;
		}
		avail = (push + RING_BUF_SIZE - pop) % RING_BUF_SIZE;
		if (!avail)
			return;

		btmt6878_rx_copy(bt, pop, h, min_t(u32, avail, sizeof(h)));
		len = btmt6878_packet_len(h, avail);
		if (len < 0 || len >= RING_BUF_SIZE) {
			bt_dev_err(bt->hdev, "unknown packet %*ph", (int)sizeof(h), h);
			bt->hdev->stat.err_rx++;
			btmt6878_fail(bt);
			return;
		}
		/* the doorbell rings again for the rest */
		if (!len || avail < len)
			return;

		skb = bt_skb_alloc(len - 1, GFP_KERNEL);
		if (skb) {
			hci_skb_pkt_type(skb) = h[0];
			btmt6878_rx_copy(bt, (pop + 1) % RING_BUF_SIZE,
					 skb_put(skb, len - 1), len - 1);
		} else {
			bt->hdev->stat.err_rx++;
		}
		pop = (pop + len) % RING_BUF_SIZE;
		writel(pop, bt->ring + RING_HOST + RING_RX_POP);
		if (!skb)
			continue;

		bt->hdev->stat.byte_rx += len;
		if (h[0] == HCI_EVENT_PKT)
			btmt6878_recv_event(bt, skb);
		else if (h[0] == HCI_ACLDATA_PKT)
			btmt6878_recv_acl(bt, skb);
		else
			hci_recv_frame(bt->hdev, skb);
	}
}

static irqreturn_t btmt6878_irq(int irq, void *data)
{
	struct btmt6878 *bt = data;
	u32 status = readl(bt->db + DB_STATUS);

	if (status == DB_DEAD) {
		bt_dev_err(bt->hdev, "no access to the core");
		if (test_and_clear_bit(0, &bt->irq_on))
			disable_irq_nosync(irq);
		btmt6878_fail(bt);
		return IRQ_HANDLED;
	}

	status &= DB_ALL;
	if (!status)
		return IRQ_NONE;
	writel(status, bt->db + DB_ACK);

	if (bt->dead)
		return IRQ_HANDLED;

	if (status & (DB_CORE_RESET | DB_CHIP_RESET)) {
		bt_dev_err(bt->hdev, "the firmware has crashed (%#x)", status);
		btmt6878_fail(bt);
		return IRQ_HANDLED;
	}
	if (status & DB_DATA)
		btmt6878_rx(bt);

	return IRQ_HANDLED;
}

static int btmt6878_send(struct hci_dev *hdev, struct sk_buff *skb)
{
	struct btmt6878 *bt = hci_get_drvdata(hdev);
	u8 type = hci_skb_pkt_type(skb);
	int ret;

	if (type == HCI_SCODATA_PKT) {
		/* without a transparent connection there is no place for it */
		if (test_bit(0, &bt->sco_on) && skb->len > HCI_SCO_HDR_SIZE &&
		    kfifo_avail(&bt->sco_tx) >= skb->len - HCI_SCO_HDR_SIZE) {
			kfifo_in(&bt->sco_tx, skb->data + HCI_SCO_HDR_SIZE,
				 skb->len - HCI_SCO_HDR_SIZE);
			hdev->stat.byte_tx += skb->len;
			hdev->stat.sco_tx++;
		} else {
			hdev->stat.err_tx++;
		}
		kfree_skb(skb);
		return 0;
	}

	ret = skb_cow_head(skb, 1);
	if (ret)
		return ret;
	*(u8 *)skb_push(skb, 1) = type;

	ret = btmt6878_tx(bt, skb->data, skb->len);
	if (ret) {
		hdev->stat.err_tx++;
		skb_pull(skb, 1);
		return ret;		/* the caller frees the packet */
	}

	hdev->stat.byte_tx += skb->len;
	switch (type) {
	case HCI_COMMAND_PKT:
		hdev->stat.cmd_tx++;
		break;
	case HCI_ACLDATA_PKT:
		hdev->stat.acl_tx++;
		break;
	}
	kfree_skb(skb);

	return 0;
}

/* MediaTek's own commands are answered with an event of their own, not with the usual ones */
static int btmt6878_wmt(struct hci_dev *hdev, const void *cmd, u32 len, unsigned long timeout)
{
	struct btmt6878 *bt = hci_get_drvdata(hdev);
	const struct btmtk_wmt_hdr *hdr = cmd;
	int ret;

	reinit_completion(&bt->wmt_done);
	WRITE_ONCE(bt->wmt_op, hdr->op);
	ret = __hci_cmd_send(hdev, HCI_OP_MTK_WMT, len, cmd);
	if (!ret && !wait_for_completion_timeout(&bt->wmt_done, timeout))
		ret = -ETIMEDOUT;
	WRITE_ONCE(bt->wmt_op, 0);

	return ret;
}

static int btmt6878_setup(struct hci_dev *hdev)
{
	struct btmt6878 *bt = hci_get_drvdata(hdev);
	/* the settings for this SoC with the radio chip MT6631 from the vendor's configuration */
	static const u8 antenna[] = { 1, 0x55, 4, 0, 0, 0x84, 1, 3 };
	static const u8 tx_power[] = { 1, 0x02, 4, 0, 0x10, 3, 0xc0, 0x0e };
	static const u8 func_on[] = { 1, BTMTK_WMT_FUNC_CTRL, 2, 0, 0, 1 };
	int ret;

	ret = btmt6878_wmt(hdev, antenna, sizeof(antenna), WMT_TIMEOUT);
	ret = ret ?: btmt6878_wmt(hdev, tx_power, sizeof(tx_power), WMT_TIMEOUT);
	/* this calibrates the radio as well */
	ret = ret ?: btmt6878_wmt(hdev, func_on, sizeof(func_on), WMT_TIMEOUT);
	if (ret) {
		bt_dev_err(hdev, "setup command failed: %pe", ERR_PTR(ret));
		return ret;
	}
	if (bt->wmt_status) {
		bt_dev_err(hdev, "the core does not start: %#x", bt->wmt_status);
		return -EIO;
	}

	return 0;
}

static int btmt6878_shutdown(struct hci_dev *hdev)
{
	struct btmt6878 *bt = hci_get_drvdata(hdev);
	static const u8 func_off[] = { 1, BTMTK_WMT_FUNC_CTRL, 2, 0, 0, 0 };

	/* the core is often off before its answer is out; its power goes off next anyway */
	if (!bt->dead)
		btmt6878_wmt(hdev, func_off, sizeof(func_off), WMT_OFF_TIMEOUT);

	return 0;
}

static int btmt6878_open(struct hci_dev *hdev)
{
	struct btmt6878 *bt = hci_get_drvdata(hdev);
	int ret;

	/* this switches the parent on */
	ret = pm_runtime_resume_and_get(bt->dev);
	if (ret)
		return ret;

	btmt6878_ring_init(bt);
	ret = reset_control_deassert(bt->rst);
	if (ret) {
		pm_runtime_put_sync(bt->dev);
		return ret;
	}
	WRITE_ONCE(bt->dead, false);
	bt->opened = true;
	btmt6878_irq_enable(bt);

	return 0;
}

static int btmt6878_close(struct hci_dev *hdev)
{
	struct btmt6878 *bt = hci_get_drvdata(hdev);

	if (!bt->opened)
		return 0;

	scoped_guard(mutex, &bt->tx_lock)
		WRITE_ONCE(bt->dead, true);
	btmt6878_irq_disable(bt);
	btmt6878_sco_stop(bt);
	bt->opened = false;
	reset_control_assert(bt->rst);
	pm_runtime_put_sync(bt->dev);

	return 0;
}

static int btmt6878_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;
	struct reserved_mem *mem;
	struct device_node *np;
	struct hci_dev *hdev;
	struct btmt6878 *bt;
	struct resource *res;
	int ret;

	bt = devm_kzalloc(dev, sizeof(*bt), GFP_KERNEL);
	if (!bt)
		return -ENOMEM;
	bt->dev = dev;
	bt->dead = true;
	mutex_init(&bt->tx_lock);
	init_completion(&bt->wmt_done);
	INIT_KFIFO(bt->sco_tx);
	platform_set_drvdata(pdev, bt);

	bt->irq = platform_get_irq(pdev, 0);
	if (bt->irq < 0)
		return bt->irq;
	bt->sco_irq = platform_get_irq(pdev, 1);
	if (bt->sco_irq < 0)
		return bt->sco_irq;

	/* the parent uses the registers around them, so they are not requested here */
	res = platform_get_resource(pdev, IORESOURCE_MEM, 0);
	if (!res)
		return -EINVAL;
	bt->db = devm_ioremap(dev, res->start, resource_size(res));
	if (!bt->db)
		return -ENOMEM;

	bt->sco_reg = devm_platform_ioremap_resource(pdev, 1);
	if (IS_ERR(bt->sco_reg))
		return PTR_ERR(bt->sco_reg);
	bt->sco_mem = devm_platform_get_and_ioremap_resource(pdev, 2, &res);
	if (IS_ERR(bt->sco_mem))
		return PTR_ERR(bt->sco_mem);
	if (resource_size(res) < SCO_MEM_SIZE)
		return -EINVAL;

	np = of_parse_phandle(dev->of_node, "memory-region", 0);
	mem = np ? of_reserved_mem_lookup(np) : NULL;
	of_node_put(np);
	if (!mem || mem->size < RING_OFFSET + RING_SIZE)
		return dev_err_probe(dev, -EINVAL, "no firmware memory\n");
	bt->ring = devm_ioremap(dev, mem->base + RING_OFFSET, RING_SIZE);
	if (!bt->ring)
		return -ENOMEM;

	bt->rst = devm_reset_control_get_exclusive(dev, NULL);
	if (IS_ERR(bt->rst))
		return dev_err_probe(dev, PTR_ERR(bt->rst), "no reset line\n");

	ret = devm_pm_runtime_enable(dev);
	if (ret)
		return ret;

	hdev = hci_alloc_dev();
	if (!hdev)
		return -ENOMEM;
	bt->hdev = hdev;
	hdev->bus = HCI_IPC;
	hci_set_drvdata(hdev, bt);
	SET_HCIDEV_DEV(hdev, dev);
	hdev->manufacturer = 70;
	hdev->open = btmt6878_open;
	hdev->close = btmt6878_close;
	hdev->setup = btmt6878_setup;
	hdev->shutdown = btmt6878_shutdown;
	hdev->send = btmt6878_send;
	hdev->set_bdaddr = btmtk_set_bdaddr;
	hci_set_quirk(hdev, HCI_QUIRK_NON_PERSISTENT_SETUP);
	/* the core is off during the system's sleep, see below */
	hci_set_quirk(hdev, HCI_QUIRK_NO_SUSPEND_NOTIFIER);
	/* the core has no address of its own; it comes from the device tree or from user space */
	if (device_property_present(dev, "local-bd-address"))
		hci_set_quirk(hdev, HCI_QUIRK_USE_BDADDR_PROPERTY);
	else
		hci_set_quirk(hdev, HCI_QUIRK_INVALID_BDADDR);

	ret = devm_request_threaded_irq(dev, bt->irq, NULL, btmt6878_irq,
					IRQF_ONESHOT | IRQF_NO_AUTOEN, dev_name(dev), bt);
	if (ret)
		goto err_free;

	ret = devm_request_threaded_irq(dev, bt->sco_irq, NULL, btmt6878_sco_irq,
					IRQF_ONESHOT | IRQF_NO_AUTOEN, "btmt6878-voice", bt);
	if (ret)
		goto err_irq;

	ret = hci_register_dev(hdev);
	if (ret < 0)
		goto err_sco_irq;

	return 0;

err_sco_irq:
	devm_free_irq(dev, bt->sco_irq, bt);
err_irq:
	devm_free_irq(dev, bt->irq, bt);
err_free:
	hci_free_dev(hdev);
	return ret;
}

static void btmt6878_remove(struct platform_device *pdev)
{
	struct btmt6878 *bt = platform_get_drvdata(pdev);

	hci_unregister_dev(bt->hdev);
	devm_free_irq(&pdev->dev, bt->sco_irq, bt);
	devm_free_irq(&pdev->dev, bt->irq, bt);
	hci_free_dev(bt->hdev);
}

/* the subsystem loses its power during the sleep; the core starts anew afterwards */
static int btmt6878_suspend(struct device *dev)
{
	struct btmt6878 *bt = dev_get_drvdata(dev);
	struct hci_dev *hdev = bt->hdev;

	/*
	 * Going to sleep again right after a resume: let the restart from there end first, or any
	 * other start. Without its power it would fail, and the controller stay off.
	 */
	flush_work(&hdev->rx_work);
	flush_work(&hdev->error_reset);
	hci_req_sync_lock(hdev);
	hci_req_sync_unlock(hdev);

	if (bt->opened) {
		scoped_guard(mutex, &bt->tx_lock)
			WRITE_ONCE(bt->dead, true);
		btmt6878_irq_disable(bt);
		btmt6878_sco_stop(bt);
		reset_control_assert(bt->rst);
	}

	return pm_runtime_force_suspend(dev);
}

static int btmt6878_resume(struct device *dev)
{
	struct btmt6878 *bt = dev_get_drvdata(dev);
	int ret;

	ret = pm_runtime_force_resume(dev);
	if (bt->opened)
		hci_reset_dev(bt->hdev);

	return ret;
}

static DEFINE_SIMPLE_DEV_PM_OPS(btmt6878_pm_ops, btmt6878_suspend, btmt6878_resume);

static const struct of_device_id btmt6878_of_match[] = {
	{ .compatible = "mediatek,mt6878-bluetooth" },
	{ }
};
MODULE_DEVICE_TABLE(of, btmt6878_of_match);

static struct platform_driver btmt6878_driver = {
	.probe = btmt6878_probe,
	.remove = btmt6878_remove,
	.driver = {
		.name = "btmt6878",
		.of_match_table = btmt6878_of_match,
		.pm = pm_sleep_ptr(&btmt6878_pm_ops),
	},
};
module_platform_driver(btmt6878_driver);

MODULE_DESCRIPTION("MediaTek MT6878 Bluetooth driver");
MODULE_LICENSE("GPL");
