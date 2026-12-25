/* SPDX-License-Identifier: BSD-3-Clause-Clear */
#ifndef __MT7921_SOC_H
#define __MT7921_SOC_H

#include "mt7921.h"

struct mt7921_soc_sta {
	u8 addr[ETH_ALEN];
	bool used;
	bool assoc;	/* with an access point of ours */
};

/* the firmware wants everything about an interface in one command, mt76 sends it in parts */
struct mt7921_soc_bss {
	u8 addr[ETH_ALEN];
	u8 bssid[ETH_ALEN];
	u8 omac_idx;
	u8 wmm_idx;
	u8 bmc_wlan_idx;
	u8 phy_set;
	u8 band;
	u8 channel;
	u8 center;
	u8 center2;
	u8 width;
	u8 sco;
	u8 ht_op_info;
	u8 nss_tx;
	u8 nss_rx;
	u8 color;
	u8 ap_sta;
	u16 aid;
	u16 basic_rates;
	/* access points only */
	u16 bcn_interval;
	u8 dtim_period;
	u8 clients;
	u8 ssid_len;
	u8 ssid[IEEE80211_MAX_SSID_LEN];
	bool ap;
	bool open;
	bool beaconing;

	bool qos;
	bool active;
	bool connected;
};

struct mt7921_soc {
	struct mt792x_dev dev;		/* must be first */

	/* protected by the MCU mutex */
	struct mt7921_soc_bss bss[MT792x_MAX_INTERFACES];
	struct mt7921_soc_sta sta[MT792x_WTBL_SIZE];

	const struct firmware *nvram;
	struct reset_control *rst;	/* the core's power and boot ROM */
	int irq;
	bool core_on;

	struct delayed_work scan_timeout;

	struct completion sta_done;	/* the firmware has set up a station */
	u8 sta_wait;

	struct sk_buff_head ba_events;
	struct work_struct ba_work;
};

static inline struct mt7921_soc *mt7921_soc(struct mt76_dev *mdev)
{
	return container_of(mdev, struct mt7921_soc, dev.mt76);
}

int mt7921_soc_mcu_send_message(struct mt76_dev *mdev, struct sk_buff *skb,
				int cmd, int *seq);
bool mt7921_soc_mcu_rx_event(struct mt7921_soc *soc, struct sk_buff *skb);
void mt7921_soc_ba_work(struct work_struct *work);
void mt7921_soc_scan_timeout(struct work_struct *work);

void mt7921_soc_nvram_load(struct mt792x_dev *dev);
int mt7921_soc_nvram_send(struct mt792x_dev *dev);
void mt7921_soc_nvram_release(struct mt792x_dev *dev);

#endif
