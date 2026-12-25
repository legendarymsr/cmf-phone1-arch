// SPDX-License-Identifier: BSD-3-Clause-Clear
/*
 * Calibration data of the MT7921 (CONNAC2) Wi-Fi core inside MediaTek phone SoCs
 *
 * A phone has no EEPROM or efuse with the data of its radio. The factory writes them into a file
 * on the storage ("NVRAM"): 256 bytes with the MAC address and the supported bands, followed by
 * tagged blocks. User space provides this file as firmware. The part about the front end goes to
 * the boot ROM, which calibrates the radio with it, and later everything to the firmware.
 */

#include <linux/etherdevice.h>
#include <linux/firmware.h>
#include <linux/unaligned.h>

#include "soc.h"
#include "../mt76_connac2_mac.h"
#include "mcu.h"

#define MT_SOC_NVRAM_FILE		"mediatek/mt6878_wifi_nvram.bin"

#define MT_SOC_CMD_PHY_ACTION		FIELD_PREP(__MCU_CMD_FIELD_ID, 0x08)
#define MT_SOC_CMD_SET_NVRAM		(__MCU_CMD_FIELD_CE | FIELD_PREP(__MCU_CMD_FIELD_ID, 0x48))

#define NVRAM_MAC_ADDR			4
#define NVRAM_TAGS			256
#define NVRAM_TAG_2G_COMMON		7
#define NVRAM_TAG_5G_COMMON		8
#define NVRAM_TAG_SYSTEM		9
#define NVRAM_TAG_6G_COMMON		21
#define NVRAM_TAG_VALID			BIT(7)
#define NVRAM_FRAGMENT			1500

#define PHY_ACTION_MAGIC		0x556789aa
#define PHY_ACTION_VERSION		1
#define PHY_ACTION_MAX_NVRAM		1024

enum {
	PHY_ACTION_NVRAM,
	PHY_ACTION_CAL,
	PHY_ACTION_FEM,
	PHY_ACTION_LAA,
};

struct phy_action_hdr {
	__le32 magic;
	u8 n_tags;
	u8 version;
	__le16 len;
} __packed;

struct phy_action_tlv {
	__le16 tag;
	__le16 len;
} __packed;

struct phy_action_cal {
	u8 cmd;			/* 1: calibrate now */
	u8 save;		/* leave the result in memory for the firmware */
	u8 skip;
	u8 rsv;
} __packed;

/* an external front end chip; all zero without one */
struct phy_action_fem {
	__le32 id;
	__le32 n_pins;
	u8 pins[32][3];
} __packed;

struct phy_action_laa {
	__le32 chip_id;
	__le32 n_pins;
	__le32 pins[8];
} __packed;

struct phy_action_event {
	struct phy_action_hdr hdr;
	struct phy_action_tlv tlv;
	u8 event;
	u8 status;
	u8 rsv[2];
	__le32 addr;
	__le32 len;
	__le32 temperature;
} __packed;

struct nvram_tag {
	u8 id;
	__le16 len;
	u8 data[];
} __packed;

/* returns the tag at *offset and moves on to the next one */
static const struct nvram_tag *mt7921_soc_nvram_tag(const struct firmware *fw, size_t *offset)
{
	const struct nvram_tag *tag;
	size_t len;

	if (*offset + sizeof(*tag) > fw->size)
		return NULL;

	tag = (const struct nvram_tag *)(fw->data + *offset);
	len = sizeof(*tag) + le16_to_cpu(tag->len);
	if ((!tag->id && !tag->len) || *offset + len > fw->size)
		return NULL;

	*offset += len;

	return tag;
}

static bool mt7921_soc_nvram_for_rom(const struct nvram_tag *tag)
{
	switch (tag->id) {
	case NVRAM_TAG_2G_COMMON:
	case NVRAM_TAG_5G_COMMON:
	case NVRAM_TAG_6G_COMMON:
	case NVRAM_TAG_SYSTEM:
		return true;
	default:
		return tag->id & NVRAM_TAG_VALID;
	}
}

static void *mt7921_soc_put_tlv(struct sk_buff *skb, u16 tag, u16 len)
{
	struct phy_action_tlv tlv = {
		.tag = cpu_to_le16(tag),
		.len = cpu_to_le16(len),
	};

	skb_put_data(skb, &tlv, sizeof(tlv));

	return skb_put_zero(skb, len);
}

/* let the boot ROM calibrate the radio, before the firmware starts */
static int mt7921_soc_calibrate(struct mt792x_dev *dev)
{
	struct phy_action_hdr hdr = {
		.magic = cpu_to_le32(PHY_ACTION_MAGIC),
		.version = PHY_ACTION_VERSION,
		.n_tags = 4,
	};
	const struct firmware *fw = mt7921_soc(&dev->mt76)->nvram;
	const struct phy_action_event *event;
	const struct nvram_tag *tag;
	struct phy_action_cal *cal;
	struct sk_buff *skb, *ret_skb;
	size_t offset, len = 0;
	u8 *data;
	int ret;

	offset = NVRAM_TAGS;
	while ((tag = mt7921_soc_nvram_tag(fw, &offset)))
		if (mt7921_soc_nvram_for_rom(tag))
			len += sizeof(*tag) + le16_to_cpu(tag->len);
	len = ALIGN(len, 4);
	if (!len || len > PHY_ACTION_MAX_NVRAM)
		return -EINVAL;

	hdr.len = cpu_to_le16(4 * sizeof(struct phy_action_tlv) + sizeof(*cal) + len +
			      sizeof(struct phy_action_fem) + sizeof(struct phy_action_laa));
	skb = mt76_mcu_msg_alloc(&dev->mt76, NULL, sizeof(hdr) + le16_to_cpu(hdr.len));
	if (!skb)
		return -ENOMEM;

	skb_put_data(skb, &hdr, sizeof(hdr));
	cal = mt7921_soc_put_tlv(skb, PHY_ACTION_CAL, sizeof(*cal));
	cal->cmd = 1;
	cal->save = 1;

	data = mt7921_soc_put_tlv(skb, PHY_ACTION_NVRAM, len);
	offset = NVRAM_TAGS;
	while ((tag = mt7921_soc_nvram_tag(fw, &offset))) {
		if (!mt7921_soc_nvram_for_rom(tag))
			continue;
		len = sizeof(*tag) + le16_to_cpu(tag->len);
		memcpy(data, tag, len);
		data += len;
	}

	mt7921_soc_put_tlv(skb, PHY_ACTION_FEM, sizeof(struct phy_action_fem));
	mt7921_soc_put_tlv(skb, PHY_ACTION_LAA, sizeof(struct phy_action_laa));

	ret = mt76_mcu_skb_send_and_get_msg(&dev->mt76, skb, MT_SOC_CMD_PHY_ACTION, true,
					    &ret_skb);
	if (ret)
		return ret;

	/* the header of the boot ROM's events is 4 bytes shorter than the firmware's */
	skb_push(ret_skb, 4);
	event = (const struct phy_action_event *)ret_skb->data;
	if (ret_skb->len < sizeof(*event) ||
	    event->hdr.magic != cpu_to_le32(PHY_ACTION_MAGIC) || event->status)
		ret = -EIO;
	dev_kfree_skb(ret_skb);

	return ret;
}

/* before the firmware starts */
void mt7921_soc_nvram_load(struct mt792x_dev *dev)
{
	struct mt7921_soc *soc = mt7921_soc(&dev->mt76);
	int ret;

	/* kept for the next start, which can be at the resume from suspend */
	ret = soc->nvram ? 0 : firmware_request_nowarn(&soc->nvram, MT_SOC_NVRAM_FILE,
						       dev->mt76.dev);
	if (!ret && soc->nvram->size <= NVRAM_TAGS) {
		mt7921_soc_nvram_release(dev);
		ret = -EINVAL;
	}
	if (ret) {
		dev_warn(dev->mt76.dev, "no calibration data (%s): %d\n",
			 MT_SOC_NVRAM_FILE, ret);
		return;
	}

	ret = mt7921_soc_calibrate(dev);
	if (ret)
		dev_warn(dev->mt76.dev, "calibration failed: %d\n", ret);
}

/*
 * The firmware runs: hand over all data, every tag in a command of its own. The firmware does not
 * answer these commands and hangs when they come faster than it can take them, so each is
 * followed by a query it does answer.
 */
int mt7921_soc_nvram_send(struct mt792x_dev *dev)
{
	const struct firmware *fw = mt7921_soc(&dev->mt76)->nvram;
	size_t start = 0, offset = NVRAM_TAGS;
	struct sk_buff *skb;
	int ret;

	if (!fw)
		return 0;

	if (is_valid_ether_addr(fw->data + NVRAM_MAC_ADDR))
		ether_addr_copy(dev->mphy.macaddr, fw->data + NVRAM_MAC_ADDR);

	while (mt7921_soc_nvram_tag(fw, &offset)) {
		if (offset - start > NVRAM_FRAGMENT)
			return -EINVAL;

		skb = mt76_mcu_msg_alloc(&dev->mt76, NULL, NVRAM_FRAGMENT);
		if (!skb)
			return -ENOMEM;

		skb_put_data(skb, fw->data + start, offset - start);
		skb_put_zero(skb, NVRAM_FRAGMENT - skb->len);
		ret = mt76_mcu_skb_send_msg(&dev->mt76, skb, MT_SOC_CMD_SET_NVRAM, false);
		if (!ret)
			ret = mt76_mcu_send_msg(&dev->mt76, MCU_CE_CMD(GET_NIC_CAPAB),
						NULL, 0, true);
		if (ret)
			return ret;

		start = offset;
	}

	return 0;
}

void mt7921_soc_nvram_release(struct mt792x_dev *dev)
{
	struct mt7921_soc *soc = mt7921_soc(&dev->mt76);

	release_firmware(soc->nvram);
	soc->nvram = NULL;
}

MODULE_FIRMWARE(MT_SOC_NVRAM_FILE);
