// SPDX-License-Identifier: BSD-3-Clause-Clear
/*
 * Firmware commands of the MT7921 (CONNAC2) Wi-Fi core inside MediaTek phone SoCs
 *
 * The firmware of the phones does not know the "unified" commands (MCU_UNI_CMD) which the
 * firmware of the MT7921 card uses for interfaces, stations, keys and channels. It has the older
 * "CE" command for each of them. This file translates the unified commands of the common code, as
 * far as a station needs them.
 */

#include <linux/unaligned.h>

#include "soc.h"
#include "../mt76_connac2_mac.h"
#include "mcu.h"

#define MT_SOC_SCAN_TIMEOUT		(20 * HZ)

/* commands without a name in the common code */
#define CE_CMD(_id)			(__MCU_CMD_FIELD_CE | FIELD_PREP(__MCU_CMD_FIELD_ID, _id))
#define CE_CMD_KEY			CE_CMD(0x07)
#define CE_CMD_BSS_ACTIVATE		CE_CMD(0x11)
#define CE_CMD_BSS_INFO			CE_CMD(0x12)
#define CE_CMD_STA_UPDATE		CE_CMD(0x13)
#define CE_CMD_STA_REMOVE		CE_CMD(0x14)
#define CE_CMD_BSS_CREATED		CE_CMD(0x15)
#define CE_CMD_BEACON			CE_CMD(0x18)

#define CE_EVENT_SLEEPY_INFO		0x07
#define CE_EVENT_RX_ADDBA		0x0a
#define CE_EVENT_RX_DELBA		0x0b
#define CE_EVENT_STA_ACTIVATED		0x0c
#define CE_EVENT_CH_PRIVILEGE		0x10
#define CE_EVENT_BSS_ABSENCE		0x11
#define CE_EVENT_ADD_KEY_DONE		0x24
#define CE_EVENT_TX_ADDBA		0x2e

#define CE_NETWORK_STA			0
#define CE_NETWORK_AP			1	/* also Wi-Fi Direct */
#define CE_OP_MODE_AP			2

#define CE_AUTH_OPEN			0
#define CE_AUTH_WPA2_PSK		7
#define CE_ENC_NONE			1
#define CE_ENC_CCMP			6

#define CE_BEACON_UPDATE_ALL		1
#define CE_BEACON_MAX_IES		600
/* the firmware fills in the bitmap of the sleeping stations and expects room for all of them */
#define CE_BEACON_TIM_LEN		(3 + DIV_ROUND_UP(CE_MAX_STATIONS, 8))
#define CE_MAX_STATIONS			27

/* directed, all multicast and broadcast frames; the requests an access point has to answer */
#define CE_RX_FILTER_AP			(GENMASK(31, 28) | BIT(3) | BIT(2) | BIT(0))

#define CE_STA_NONE			0xfe
#define CE_WLAN_IDX_NONE		0xff
#define CE_BAND_AUTO			4

#define CE_STA_TYPE_AP			(BIT(6) | BIT(0))	/* AP, not Wi-Fi Direct */
#define CE_STA_TYPE_CLIENT		(BIT(5) | BIT(1))	/* of an interface of type AP */

#define CE_RATE_CCK_1M			0x00
#define CE_RATE_OFDM_6M			0x4b
#define CE_RATES_2G			(GENMASK(13, 6) | GENMASK(3, 0))
#define CE_RATES_5G			GENMASK(13, 6)
#define CE_BASIC_RATES_2G		GENMASK(3, 0)
#define CE_BASIC_RATES_5G		(BIT(6) | BIT(8) | BIT(10))	/* 6, 12, 24 Mbit/s */

#define CE_RTS_POLICY_LEGACY		3
#define CE_MAX_AMSDU_IN_AMPDU_LEN	11454

#define CE_BIP_KEY_ID			3

struct ce_bss_activate {
	u8 bss_idx;
	u8 active;
	u8 network;
	u8 omac_idx;
	u8 addr[ETH_ALEN];
	u8 bmc_wlan_idx;
	u8 link_idx;
} __packed;

struct ce_bss_rlm {
	u8 bss_idx;
	u8 band;
	u8 channel;
	u8 sco;
	u8 erp_protect;
	u8 ht_protect;
	u8 gf_mode;
	u8 rifs_mode;
	__le16 ht_op_info3;
	__le16 ht_op_info2;
	u8 ht_op_info1;
	u8 short_preamble;
	u8 short_slot;
	u8 vht_width;
	u8 center;
	u8 center2;
	__le16 basic_rates;
	u8 nss_tx;
	u8 nss_rx;
} __packed;

struct ce_bss_info {
	u8 bss_idx;
	u8 disconnected;
	u8 op_mode;
	u8 ssid_len;
	u8 ssid[32];
	u8 bssid[ETH_ALEN];
	u8 qos;
	u8 version;
	__le16 rates;
	__le16 basic_rates;
	u8 ap_sta;
	u8 pad0;
	__le16 fixed_rate;
	u8 nonht_phy;
	u8 auth;
	u8 enc;
	u8 phy_set;
	u8 wapi;
	u8 is_ap;
	u8 bmc_wlan_idx;
	u8 hidden_ssid;
	u8 disconnect_threshold;
	u8 iot_action;
	u8 pad1[2];
	__le32 priv;
	struct ce_bss_rlm rlm;
	u8 dbdc_band;
	u8 wmm_idx;
	u8 dbdc_action;
	u8 nss;
	u8 pad2[2];
	u8 he_op_params[3];
	u8 color;
	__le16 he_basic_mcs;
	u8 max_bssid_indicator;
	u8 mbssid_idx;
	u8 pad3[12];
} __packed;
static_assert(sizeof(struct ce_bss_info) == 116);

struct ce_sta_update {
	u8 sta_idx;
	u8 type;
	u8 addr[ETH_ALEN];
	__le16 aid;
	__le16 listen_interval;
	u8 bss_idx;
	u8 phy_set;
	__le16 rates;
	__le16 basic_rates;
	u8 qos;
	u8 uapsd;
	u8 state;
	u8 mcs_set;
	u8 mcs32;
	u8 version;
	u8 rx_mcs[10];
	__le16 rx_highest_rate;
	__le32 tx_rate_info;
	__le16 ht_cap;
	__le16 ht_ext_cap;
	__le32 txbf_cap;
	u8 ampdu;
	u8 asel;
	u8 rcpi;
	u8 need_resp;
	u8 uapsd_ac;
	u8 uapsd_sp;
	u8 wlan_idx;
	u8 bmc_wlan_idx;
	__le32 vht_cap;
	__le16 vht_rx_mcs;
	__le16 vht_rx_highest;
	__le16 vht_tx_mcs;
	__le16 vht_tx_highest;
	u8 rts_policy;
	u8 vht_opmode;
	u8 traffic_type;
	u8 tx_gf;
	u8 tx_sgi;
	u8 tx_stbc;
	__le16 fixed_rate;
	u8 tx_ampdu;
	u8 rx_ampdu;
	__le32 fixed_phy_rate;
	__le16 max_link_speed;
	__le16 min_link_speed;
	u8 pad0[2];
	__le32 flags;
	union {
		struct {
			u8 tx;
			u8 rx;
			u8 rsv[2];
		} __packed ht;
		struct {
			__le16 tx;
			__le16 rx;
		} __packed he;
	} ba_size;
	u8 txbf[29];
	u8 pad1;
	u8 mlr_mode;
	u8 mlr_state;
	u8 tx_amsdu_in_ampdu;
	u8 rx_amsdu_in_ampdu;
	u8 pad2[2];
	__le32 tx_max_amsdu_in_ampdu_len;
	/* version 1 */
	u8 he_mac_cap[6];
	u8 he_phy_cap[11];
	u8 pad3[3];
	__le16 he_rx_mcs_80;
	__le16 he_tx_mcs_80;
	__le16 he_rx_mcs_160;
	__le16 he_tx_mcs_160;
	__le16 he_rx_mcs_8080;
	__le16 he_tx_mcs_8080;
	__le16 he_6g_cap;
	u8 pad4[2 + 28];
	u8 rx_smm;
	u8 pad5[3];
} __packed;
static_assert(offsetof(struct ce_sta_update, he_rx_mcs_80) == 156);
static_assert(sizeof(struct ce_sta_update) == 204);

struct ce_sta_remove {
	u8 action;		/* 0: one station */
	u8 sta_idx;
	u8 bss_idx;
	u8 rsv;
} __packed;

struct ce_key {
	u8 add;
	u8 tx_key;
	u8 pairwise;
	u8 authenticator;
	u8 addr[ETH_ALEN];
	u8 bss_idx;
	u8 cipher;
	u8 key_id;
	u8 key_len;
	u8 wlan_idx;
	u8 mgmt_protection;
	u8 key[32];
	u8 rsc[16];
} __packed;
static_assert(sizeof(struct ce_key) == 64);

struct ce_domain {
	__le16 country;
	__le16 passive;
	struct {
		u8 reg_class;
		u8 band;
		u8 span;
		u8 first;
		u8 num;
		u8 rsv[3];
	} __packed sub[8];
	u8 bw_2g;
	u8 bw_5g;
	u8 reg_category;
	u8 rsv;
} __packed;
static_assert(sizeof(struct ce_domain) == 72);

struct ce_ch_request {
	u8 bss_idx;
	u8 token;
	u8 abort;
	u8 channel;
	u8 sco;
	u8 band;
	u8 width;
	u8 center;
	u8 center2;
	u8 type;
	u8 dbdc_band;
	u8 rsv;
	__le32 max_interval;
	u8 rsv2[8];
} __packed;

struct ce_ch_grant {
	u8 bss_idx;
	u8 token;
	u8 status;
	u8 channel;
	u8 sco;
	u8 band;
	u8 width;
	u8 center;
	u8 center2;
	u8 type;
	u8 dbdc_band;
	u8 rsv;
	__le32 interval;
	u8 rsv2[8];
} __packed;

struct ce_pm_connected {
	u8 bss_idx;
	u8 dtim_period;
	__le16 aid;
	__le16 bcn_interval;
	__le16 atim_window;
	u8 uapsd;
	u8 bmp_delivered_ac;
	u8 bmp_triggered_ac;
	u8 pad;
} __packed;

struct ce_bss_created {
	u8 bss_idx;
	u8 dtim_period;
	__le16 bcn_interval;
	__le16 atim_window;
	u8 rsv[2];
} __packed;

struct ce_beacon {
	u8 method;
	u8 bss_idx;
	u8 rsv[2];
	__le16 capab;
	__le16 len;
	u8 ies[CE_BEACON_MAX_IES];
} __packed;

struct ce_rx_filter {
	__le32 filter;
	u8 rsv[64];
} __packed;

struct ce_sta_activated {
	u8 addr[ETH_ALEN];
	u8 sta_idx;
	u8 bss_idx;
} __packed;

struct ce_rx_addba {
	u8 sta_idx;
	u8 dialog_token;
	__le16 param;
	__le16 timeout;
	__le16 ssn;
} __packed;

struct ce_rx_delba {
	u8 sta_idx;
	u8 tid;
	u8 rsv[2];
} __packed;

/* the MCU mutex is held */
static int mt7921_soc_ce_send(struct mt76_dev *mdev, int cmd, const void *data, int len)
{
	struct sk_buff *skb;
	int ret;

	skb = mt76_mcu_msg_alloc(mdev, data, len);
	if (!skb)
		return -ENOMEM;

	ret = mt76_connac2_mcu_fill_message(mdev, skb, cmd, NULL);
	if (ret) {
		dev_kfree_skb(skb);
		return ret;
	}

	return mt76_tx_queue_skb_raw(&mt7921_soc(mdev)->dev,
					     mdev->q_mcu[MT_MCUQ_WM], skb, 0);
}

/* the firmware does not answer the CE commands, so give the waiting caller its answer */
static int mt7921_soc_answer(struct mt76_dev *mdev, int cmd, int *seq)
{
	struct mt76_connac_mcu_uni_event event = {
		.cid = FIELD_GET(__MCU_CMD_FIELD_ID, cmd),
	};
	struct mt76_connac2_mcu_rxd rxd = {};
	struct sk_buff *skb;

	if (!seq)
		return 0;

	skb = alloc_skb(sizeof(rxd) + sizeof(event), GFP_KERNEL);
	if (!skb)
		return -ENOMEM;

	*seq = ++mdev->mcu.msg_seq & 0xf;
	if (!*seq)
		*seq = ++mdev->mcu.msg_seq & 0xf;
	rxd.seq = *seq;
	mdev->mcu.timeout = HZ;

	skb_put_data(skb, &rxd, sizeof(rxd));
	skb_put_data(skb, &event, sizeof(event));
	mt76_mcu_rx_event(mdev, skb);

	return 0;
}

static const struct tlv *mt7921_soc_next_tlv(const u8 **pos, const u8 *end)
{
	const struct tlv *tlv = (const struct tlv *)*pos;
	int len;

	if (end - *pos < (int)sizeof(*tlv))
		return NULL;

	len = le16_to_cpu(tlv->len);
	if (len < (int)sizeof(*tlv) || len > end - *pos)
		return NULL;

	*pos += len;
	return tlv;
}

#define for_each_soc_tlv(_tlv, _pos, _end)				\
	while (((_tlv) = mt7921_soc_next_tlv(&(_pos), _end)))

static u16 mt7921_soc_fixed_rate(const struct mt7921_soc_bss *bss)
{
	return bss->band == 1 ? CE_RATE_CCK_1M : CE_RATE_OFDM_6M;
}

static int mt7921_soc_bss_activate(struct mt76_dev *mdev, u8 idx, bool active)
{
	struct mt7921_soc_bss *bss = &mt7921_soc(mdev)->bss[idx];
	struct ce_bss_activate req = {
		.bss_idx = idx,
		.active = active,
		.network = bss->ap ? CE_NETWORK_AP : CE_NETWORK_STA,
		.omac_idx = bss->omac_idx,
		.bmc_wlan_idx = bss->bmc_wlan_idx,
	};

	if (active)
		ether_addr_copy(req.addr, bss->addr);
	bss->active = active;

	return mt7921_soc_ce_send(mdev, CE_CMD_BSS_ACTIVATE, &req, sizeof(req));
}

static int mt7921_soc_bss_update(struct mt76_dev *mdev, u8 idx)
{
	struct mt7921_soc_bss *bss = &mt7921_soc(mdev)->bss[idx];
	bool is_2g = bss->band == 1;
	u16 basic = bss->basic_rates;
	struct ce_bss_info req = {
		.bss_idx = idx,
		.disconnected = !bss->connected,
		.qos = bss->qos,
		.rates = cpu_to_le16(is_2g ? CE_RATES_2G : CE_RATES_5G),
		.ap_sta = bss->ap_sta,
		.fixed_rate = cpu_to_le16(mt7921_soc_fixed_rate(bss)),
		.nonht_phy = is_2g ? PHY_TYPE_ERP_INDEX : PHY_TYPE_OFDM_INDEX,
		.auth = bss->open ? CE_AUTH_OPEN : CE_AUTH_WPA2_PSK,
		.enc = bss->open ? CE_ENC_NONE : CE_ENC_CCMP,
		.phy_set = bss->phy_set,
		.bmc_wlan_idx = bss->bmc_wlan_idx,
		.rlm = {
			.bss_idx = idx,
			.band = bss->band,
			.channel = bss->channel,
			.sco = bss->sco,
			.ht_op_info1 = bss->ht_op_info,
			.short_preamble = 1,
			.short_slot = 1,
			.vht_width = bss->width,
			.center = bss->width ? bss->center : 0,
			.center2 = bss->width ? bss->center2 : 0,
			.nss_tx = bss->nss_tx,
			.nss_rx = bss->nss_rx,
		},
		.dbdc_band = CE_BAND_AUTO,
		.wmm_idx = bss->wmm_idx,
		.nss = bss->nss_tx,
		.color = bss->color,
	};

	if (!basic)
		basic = is_2g ? CE_BASIC_RATES_2G : CE_BASIC_RATES_5G;
	req.basic_rates = cpu_to_le16(basic);
	req.rlm.basic_rates = req.basic_rates;
	ether_addr_copy(req.bssid, bss->bssid);

	if (bss->ap) {
		req.op_mode = CE_OP_MODE_AP;
		req.is_ap = 1;
		req.ssid_len = bss->ssid_len;
		memcpy(req.ssid, bss->ssid, bss->ssid_len);
	}

	return mt7921_soc_ce_send(mdev, CE_CMD_BSS_INFO, &req, sizeof(req));
}

static u8 mt7921_soc_phy_set(u8 mode)
{
	u8 set = 0;

	if (mode & PHY_MODE_A)
		set |= PHY_TYPE_BIT_OFDM;
	if (mode & PHY_MODE_B)
		set |= PHY_TYPE_BIT_HR_DSSS;
	if (mode & PHY_MODE_G)
		set |= PHY_TYPE_BIT_ERP;
	if (mode & (PHY_MODE_GN | PHY_MODE_AN))
		set |= PHY_TYPE_BIT_HT;
	if (mode & PHY_MODE_AC)
		set |= PHY_TYPE_BIT_VHT;
	if (mode & (PHY_MODE_AX_24G | PHY_MODE_AX_5G))
		set |= PHY_TYPE_BIT_HE;

	return set;
}

static int mt7921_soc_bss_basic(struct mt76_dev *mdev, u8 idx,
				const struct mt76_connac_bss_basic_tlv *basic)
{
	struct mt7921_soc_bss *bss = &mt7921_soc(mdev)->bss[idx];
	bool connected = basic->active && !basic->conn_state;
	bool ap = basic->conn_type == cpu_to_le32(CONNECTION_INFRA_AP);
	int ret;

	if (!ap && basic->conn_type != cpu_to_le32(CONNECTION_INFRA_STA))
		return -EOPNOTSUPP;

	if (!bss->active) {
		bss->ap = ap;
		bss->open = false;
		bss->ssid_len = 0;
		bss->basic_rates = 0;
		bss->clients = 0;
	}
	if (ap) {
		connected = bss->clients;
		bss->dtim_period = basic->dtim_period;
		bss->bcn_interval = le16_to_cpu(basic->bcn_interval);
	}

	if (!ap && bss->connected && !connected) {
		u8 abort[4] = { idx };

		ret = mt7921_soc_ce_send(mdev, MCU_CE_CMD(SET_BSS_ABORT),
					 abort, sizeof(abort));
		if (ret)
			return ret;
	}

	bss->connected = connected;
	bss->omac_idx = basic->omac_idx;
	bss->wmm_idx = basic->wmm_idx;
	/* the common code sets the index in the command only after the activation */
	bss->bmc_wlan_idx = MT792x_WTBL_RESERVED - idx;
	if (!bss->active)
		bss->ap_sta = CE_STA_NONE;
	if (basic->phymode)
		bss->phy_set = mt7921_soc_phy_set(basic->phymode);
	ether_addr_copy(bss->bssid, basic->bssid);

	if (!basic->active) {
		if (!bss->active)
			return 0;

		ret = mt7921_soc_bss_update(mdev, idx);
		return ret ?: mt7921_soc_bss_activate(mdev, idx, false);
	}

	return bss->active ? 0 : mt7921_soc_bss_activate(mdev, idx, true);
}

static bool mt7921_soc_has_ap(struct mt7921_soc *soc)
{
	int i;

	for (i = 0; i < ARRAY_SIZE(soc->bss); i++)
		if (soc->bss[i].beaconing)
			return true;

	return false;
}

/* with an access point the requests of the stations have to come through */
static int mt7921_soc_rx_filter(struct mt76_dev *mdev)
{
	struct ce_rx_filter req = {};

	if (mt7921_soc_has_ap(mt7921_soc(mdev)))
		req.filter = cpu_to_le32(CE_RX_FILTER_AP);

	return mt7921_soc_ce_send(mdev, MCU_CE_CMD(SET_RX_FILTER), &req, sizeof(req));
}

/* as filled in by mt7921_mcu_uni_add_beacon_offload() */
struct mt7921_soc_beacon_tlv {
	__le16 tag;
	__le16 len;
	__le16 tim_ie_pos;
	__le16 csa_ie_pos;
	__le16 bcc_ie_pos;
	u8 enable;
	u8 type;
	__le16 pkt_len;
	u8 pkt[];
} __packed;

/* the firmware builds the header of the beacon itself and wants only the elements */
static int mt7921_soc_beacon(struct mt76_dev *mdev, u8 idx,
			     const struct mt7921_soc_beacon_tlv *tlv)
{
	struct mt7921_soc_bss *bss = &mt7921_soc(mdev)->bss[idx];
	int len = le16_to_cpu(tlv->pkt_len) - MT_TXD_SIZE, ret;
	const struct ieee80211_mgmt *mgmt = (const void *)(tlv->pkt + MT_TXD_SIZE);
	const struct element *elem;
	struct ce_beacon *req;
	bool update = !bss->beaconing, open;
	u16 capab, pos = 0;

	if (!bss->ap || !bss->active)
		return -EINVAL;
	if (le16_to_cpu(tlv->len) < sizeof(*tlv) + le16_to_cpu(tlv->pkt_len) ||
	    len < (int)offsetof(struct ieee80211_mgmt, u.beacon.variable))
		return -EINVAL;
	len -= offsetof(struct ieee80211_mgmt, u.beacon.variable);

	req = kzalloc_obj(*req);
	if (!req)
		return -ENOMEM;

	for_each_element(elem, mgmt->u.beacon.variable, len) {
		u8 size = elem->datalen;

		if (elem->id == WLAN_EID_TIM)
			size = max_t(u8, size, CE_BEACON_TIM_LEN);
		if (pos + 2 + size > sizeof(req->ies)) {
			ret = -E2BIG;
			goto out;
		}
		if (elem->id == WLAN_EID_SSID && elem->datalen <= sizeof(bss->ssid)) {
			update |= bss->ssid_len != elem->datalen ||
				  memcmp(bss->ssid, elem->data, elem->datalen);
			bss->ssid_len = elem->datalen;
			memcpy(bss->ssid, elem->data, elem->datalen);
		}
		req->ies[pos] = elem->id;
		req->ies[pos + 1] = size;
		memcpy(&req->ies[pos + 2], elem->data, elem->datalen);
		pos += 2 + size;
	}

	capab = le16_to_cpu(mgmt->u.beacon.capab_info);
	open = !(capab & WLAN_CAPABILITY_PRIVACY);
	update |= bss->open != open;
	bss->open = open;
	req->method = CE_BEACON_UPDATE_ALL;
	req->bss_idx = idx;
	req->capab = cpu_to_le16(capab);
	req->len = cpu_to_le16(pos);

	/*
	 * The name of the network and its encryption are known only now. Later
	 * beacons, such as those for a station that joins, rarely change them.
	 */
	ret = update ? mt7921_soc_bss_update(mdev, idx) : 0;
	if (!ret)
		ret = mt7921_soc_ce_send(mdev, CE_CMD_BEACON, req,
					 offsetof(struct ce_beacon, ies) + pos);
	if (!ret && !bss->beaconing) {
		struct ce_bss_created created = {
			.bss_idx = idx,
			.dtim_period = bss->dtim_period,
			.bcn_interval = cpu_to_le16(bss->bcn_interval),
		};

		ret = mt7921_soc_ce_send(mdev, CE_CMD_BSS_CREATED, &created, sizeof(created));
		bss->beaconing = !ret;
		if (!ret)
			ret = mt7921_soc_rx_filter(mdev);
	}
out:
	kfree(req);

	return ret;
}

/*
 * mt7921_mcu_set_bss_pm() wakes up the power management of an access point like that of a
 * station. Here it gets a command of its own, which mt7921_soc_beacon() sends.
 */
static int mt7921_soc_ap_pm(struct mt76_dev *mdev, int cmd, u8 idx)
{
	struct mt7921_soc_bss *bss = &mt7921_soc(mdev)->bss[idx];
	u8 abort[4] = { idx };
	int ret;

	if (cmd != MCU_CE_CMD(SET_BSS_ABORT) || !bss->beaconing)
		return 0;

	bss->beaconing = false;
	ret = mt7921_soc_ce_send(mdev, MCU_CE_CMD(SET_BSS_ABORT), abort, sizeof(abort));

	return ret ?: mt7921_soc_rx_filter(mdev);
}

/* as filled in by mt76_connac_mcu_uni_set_chctx() */
struct mt7921_soc_rlm_tlv {
	__le16 tag;
	__le16 len;
	u8 control_channel;
	u8 center_chan;
	u8 center_chan2;
	u8 bw;
	u8 tx_streams;
	u8 rx_streams;
	u8 short_st;
	u8 ht_op_info;
	u8 sco;
	u8 band;
	u8 pad[2];
} __packed;

static u8 mt7921_soc_width(u8 bw)
{
	switch (bw) {
	case CMD_CBW_80MHZ:
		return 1;
	case CMD_CBW_160MHZ:
		return 2;
	case CMD_CBW_8080MHZ:
		return 3;
	default:
		return 0;
	}
}

static int mt7921_soc_bss_info(struct mt76_dev *mdev, const u8 *data, const u8 *end)
{
	struct mt7921_soc *soc = mt7921_soc(mdev);
	const struct tlv *tlv;
	struct mt7921_soc_bss *bss;
	bool update = false;
	u8 idx = data[0];
	int ret;

	if (idx >= ARRAY_SIZE(soc->bss))
		return -EINVAL;
	bss = &soc->bss[idx];
	data += 4;

	for_each_soc_tlv(tlv, data, end) {
		switch (le16_to_cpu(tlv->tag)) {
		case UNI_BSS_INFO_BASIC:
			ret = mt7921_soc_bss_basic(mdev, idx, (const void *)tlv);
			if (ret)
				return ret;
			update = true;
			break;
		case UNI_BSS_INFO_QBSS: {
			const struct mt76_connac_bss_qos_tlv *qos = (const void *)tlv;

			bss->qos = qos->qos;
			update = true;
			break;
		}
		case UNI_BSS_INFO_RLM: {
			const struct mt7921_soc_rlm_tlv *rlm = (const void *)tlv;

			bss->channel = rlm->control_channel;
			bss->center = rlm->center_chan;
			bss->center2 = rlm->center_chan2;
			bss->width = mt7921_soc_width(rlm->bw);
			bss->sco = rlm->sco;
			bss->ht_op_info = rlm->ht_op_info;
			bss->nss_tx = rlm->tx_streams;
			bss->nss_rx = hweight8(rlm->rx_streams);
			bss->band = rlm->band == NL80211_BAND_6GHZ ? 3 : rlm->band + 1;
			update = true;
			break;
		}
		case UNI_BSS_INFO_BSS_COLOR: {
			const struct bss_info_uni_bss_color *color = (const void *)tlv;

			bss->color = color->bss_color | (color->enable ? 0 : BIT(7));
			update = true;
			break;
		}
		case UNI_BSS_INFO_PS: {
			u8 req[4] = { idx, *(const u8 *)(tlv + 1) };

			ret = mt7921_soc_ce_send(mdev, MCU_CE_CMD(SET_PS_PROFILE),
						 req, sizeof(req));
			if (ret)
				return ret;
			break;
		}
		case UNI_BSS_INFO_BCNFT: {
			const u8 *ft = (const u8 *)(tlv + 1);
			struct ce_pm_connected req = {
				.bss_idx = idx,
				.dtim_period = ft[2],
				.aid = cpu_to_le16(bss->aid),
				.bcn_interval = cpu_to_le16(get_unaligned_le16(ft)),
			};

			ret = mt7921_soc_ce_send(mdev, MCU_CE_CMD(SET_BSS_CONNECTED),
						 &req, sizeof(req));
			if (ret)
				return ret;
			break;
		}
		case UNI_BSS_INFO_BCN_CONTENT:
			return mt7921_soc_beacon(mdev, idx, (const void *)tlv);
		case UNI_BSS_INFO_HE_BASIC:
		case UNI_BSS_INFO_11V_MBSSID:
			break;
		default:
			return -EOPNOTSUPP;
		}
	}

	return update && bss->active ? mt7921_soc_bss_update(mdev, idx) : 0;
}

/* the address reaches the firmware when the interface is activated */
static int mt7921_soc_dev_info(struct mt76_dev *mdev, const u8 *data, const u8 *end)
{
	struct mt7921_soc *soc = mt7921_soc(mdev);
	const struct {
		u8 omac_idx;
		u8 band_idx;
		__le16 pad;
		__le16 tag;
		__le16 len;
		u8 active;
		u8 link_idx;
		u8 omac_addr[ETH_ALEN];
	} __packed *req = (const void *)data;

	if (end - data < (int)sizeof(*req) || req->link_idx >= ARRAY_SIZE(soc->bss))
		return -EINVAL;

	if (req->active)
		ether_addr_copy(soc->bss[req->link_idx].addr, req->omac_addr);

	return 0;
}

static u8 mt7921_soc_cipher(u8 cipher)
{
	switch (cipher) {
	case MCU_CIPHER_WEP40:
		return 1;
	case MCU_CIPHER_TKIP:
		return 2;
	case MCU_CIPHER_AES_CCMP:
		return 4;
	case MCU_CIPHER_WEP104:
		return 5;
	case MCU_CIPHER_BIP_CMAC_128:
		return 6;
	case MCU_CIPHER_WEP128:
		return 7;
	case MCU_CIPHER_WAPI:
		return 8;
	case MCU_CIPHER_CCMP_256:
		return 10;
	case MCU_CIPHER_GCMP:
		return 11;
	case MCU_CIPHER_GCMP_256:
		return 12;
	default:
		return 0;
	}
}

static int mt7921_soc_set_key(struct mt76_dev *mdev, u8 bss_idx, u8 wlan_idx,
			      const struct sta_rec_sec *sec)
{
	struct mt7921_soc *soc = mt7921_soc(mdev);
	struct mt7921_soc_bss *bss = &soc->bss[bss_idx];
	bool pairwise = wlan_idx != bss->bmc_wlan_idx;	/* an AP also sends with its group key */
	struct ce_key req = {
		.add = sec->add == SET_KEY,
		.pairwise = pairwise,
		.tx_key = pairwise || bss->ap,
		.authenticator = bss->ap,
		.bss_idx = bss_idx,
		.wlan_idx = wlan_idx,
	};
	const struct sec_key *key;
	int ret;

	ether_addr_copy(req.addr, pairwise ? soc->sta[wlan_idx].addr : bss->bssid);

	if (!req.add)
		return mt7921_soc_ce_send(mdev, CE_CMD_KEY, &req, sizeof(req));

	if (!sec->n_cipher || sec->n_cipher > ARRAY_SIZE(sec->key))
		return -EINVAL;

	/* two entries: the group key, which the firmware has already, and the BIP key */
	key = &sec->key[sec->n_cipher - 1];
	req.cipher = mt7921_soc_cipher(key->cipher_id);
	if (!req.cipher || key->key_len > sizeof(req.key))
		return -EOPNOTSUPP;
	req.key_id = key->cipher_id == MCU_CIPHER_BIP_CMAC_128 ? CE_BIP_KEY_ID : key->key_id;
	req.key_len = key->key_len;
	memcpy(req.key, key->key, key->key_len);

	ret = mt7921_soc_ce_send(mdev, CE_CMD_KEY, &req, sizeof(req));
	memzero_explicit(&req, sizeof(req));

	return ret;
}

/* bitmap of the band's rates as in mac80211 -> bitmap with a fixed place for each rate */
static u16 mt7921_soc_rates(const struct mt7921_soc_bss *bss, u16 rates)
{
	if (bss->band == 1)
		return (rates & 0xf) | (rates >> 4) << 6;
	return rates << 6;
}

/* to the firmware an access point is connected as long as it has a station */
static int mt7921_soc_ap_client(struct mt76_dev *mdev, u8 bss_idx, u8 idx, bool assoc)
{
	struct mt7921_soc *soc = mt7921_soc(mdev);
	struct mt7921_soc_bss *bss = &soc->bss[bss_idx];

	if (soc->sta[idx].assoc == assoc)
		return 0;

	soc->sta[idx].assoc = assoc;
	bss->clients += assoc ? 1 : -1;
	if (bss->connected == !!bss->clients)
		return 0;

	bss->connected = bss->clients;

	return bss->active ? mt7921_soc_bss_update(mdev, bss_idx) : 0;
}

/*
 * The firmware needs about a millisecond to set up a station that joins an access point, and drops
 * the frames for it until then: the answer to the request to associate would get lost.
 */
static int mt7921_soc_sta_activate(struct mt76_dev *mdev, struct ce_sta_update *req)
{
	struct mt7921_soc *soc = mt7921_soc(mdev);
	int ret;

	req->need_resp = 1;
	WRITE_ONCE(soc->sta_wait, req->sta_idx);
	reinit_completion(&soc->sta_done);

	ret = mt7921_soc_ce_send(mdev, CE_CMD_STA_UPDATE, req, sizeof(*req));
	if (ret)
		return ret;

	if (!wait_for_completion_timeout(&soc->sta_done, msecs_to_jiffies(200)))
		dev_warn(mdev->dev, "no answer to the setup of station %u\n", req->sta_idx);

	return 0;
}

static int mt7921_soc_sta_rec(struct mt76_dev *mdev, const u8 *data, const u8 *end)
{
	const struct sta_req_hdr *hdr = (const void *)data;
	struct mt7921_soc *soc = mt7921_soc(mdev);
	u8 idx = hdr->wlan_idx_lo, bss_idx = hdr->bss_idx;
	struct ce_sta_update req = {
		.sta_idx = idx,
		.type = CE_STA_TYPE_AP,
		.wlan_idx = idx,
		.bss_idx = bss_idx,
		.bmc_wlan_idx = CE_WLAN_IDX_NONE,
		.listen_interval = cpu_to_le16(1),
		.rts_policy = CE_RTS_POLICY_LEGACY,
		.tx_gf = 1,
		.tx_sgi = 1,
		.tx_stbc = 1,
		.tx_ampdu = 1,
		.rx_ampdu = 1,
		.tx_amsdu_in_ampdu = 1,
		.rx_amsdu_in_ampdu = 1,
		.tx_max_amsdu_in_ampdu_len = cpu_to_le32(CE_MAX_AMSDU_IN_AMPDU_LEN),
		.ba_size.ht = { .tx = 64, .rx = 64 },
	};
	const struct sta_rec_basic *basic = NULL;
	struct mt7921_soc_bss *bss;
	const struct tlv *tlv;
	bool update = false;
	int ret;

	if (end - data < (int)sizeof(*hdr) || hdr->wlan_idx_hi ||
	    idx >= ARRAY_SIZE(soc->sta) || bss_idx >= ARRAY_SIZE(soc->bss))
		return -EINVAL;
	bss = &soc->bss[bss_idx];
	data += sizeof(*hdr);

	for_each_soc_tlv(tlv, data, end) {
		switch (le16_to_cpu(tlv->tag)) {
		case STA_REC_BASIC:
			basic = (const void *)tlv;
			break;
		case STA_REC_KEY_V2:
			return mt7921_soc_set_key(mdev, bss_idx, idx, (const void *)tlv);
		case STA_REC_HT: {
			const struct sta_rec_ht *ht = (const void *)tlv;

			req.ht_cap = ht->ht_cap;
			break;
		}
		case STA_REC_VHT: {
			const struct sta_rec_vht *vht = (const void *)tlv;

			req.vht_cap = vht->vht_cap;
			req.vht_rx_mcs = vht->vht_rx_mcs_map;
			req.vht_tx_mcs = vht->vht_tx_mcs_map;
			break;
		}
		case STA_REC_HE_V2: {
			const struct sta_rec_he_v2 *he = (const void *)tlv;

			req.version = 1;
			memcpy(req.he_mac_cap, he->he_mac_cap, sizeof(req.he_mac_cap));
			memcpy(req.he_phy_cap, he->he_phy_cap, sizeof(req.he_phy_cap));
			req.he_rx_mcs_80 = he->max_nss_mcs[CMD_HE_MCS_BW80];
			req.he_tx_mcs_80 = req.he_rx_mcs_80;
			req.he_rx_mcs_160 = he->max_nss_mcs[CMD_HE_MCS_BW160];
			req.he_tx_mcs_160 = req.he_rx_mcs_160;
			req.he_rx_mcs_8080 = he->max_nss_mcs[CMD_HE_MCS_BW8080];
			req.he_tx_mcs_8080 = req.he_rx_mcs_8080;
			req.ba_size.he.tx = cpu_to_le16(256);
			req.ba_size.he.rx = cpu_to_le16(256);
			break;
		}
		case STA_REC_PHY: {
			const struct sta_rec_phy *phy = (const void *)tlv;
			u16 rates = le16_to_cpu(phy->basic_rate);

			req.phy_set = phy->phy_type;
			req.basic_rates = cpu_to_le16(mt7921_soc_rates(bss, rates));
			req.ampdu = phy->ampdu;
			req.rcpi = phy->rcpi;
			break;
		}
		case STA_REC_RA: {
			const struct sta_rec_ra_info *ra = (const void *)tlv;

			req.rates = ra->legacy;
			memcpy(req.rx_mcs, ra->rx_mcs_bitmask, sizeof(req.rx_mcs));
			req.mcs_set = ra->rx_mcs_bitmask[0];
			break;
		}
		case STA_REC_STATE: {
			const struct sta_rec_state *state = (const void *)tlv;

			req.state = state->state;
			req.vht_opmode = state->vht_opmode;
			update = true;
			break;
		}
		default:	/* the firmware takes care of the rest itself */
			break;
		}
	}

	/* nothing about the station itself, or the entry for broadcasts */
	if (!basic || idx == bss->bmc_wlan_idx)
		return 0;

	if (basic->conn_state == CONN_STATE_DISCONNECT) {
		struct ce_sta_remove rem = {
			.sta_idx = idx,
			.bss_idx = bss_idx,
		};

		if (!soc->sta[idx].used)
			return 0;
		soc->sta[idx].used = false;
		if (bss->ap_sta == idx)
			bss->ap_sta = CE_STA_NONE;

		ret = mt7921_soc_ce_send(mdev, CE_CMD_STA_REMOVE, &rem, sizeof(rem));
		return ret ?: mt7921_soc_ap_client(mdev, bss_idx, idx, false);
	}

	if (!update)
		return 0;

	if (basic->conn_type != cpu_to_le32(bss->ap ? CONNECTION_INFRA_STA : CONNECTION_INFRA_AP))
		return -EOPNOTSUPP;
	if (bss->ap)
		req.type = CE_STA_TYPE_CLIENT;

	soc->sta[idx].used = true;
	ether_addr_copy(soc->sta[idx].addr, basic->peer_addr);

	ether_addr_copy(req.addr, basic->peer_addr);
	req.aid = basic->aid;
	req.qos = basic->qos;
	req.fixed_rate = cpu_to_le16(mt7921_soc_fixed_rate(bss));

	if (bss->ap && req.state >= MT76_STA_INFO_STATE_ASSOC)
		ret = mt7921_soc_sta_activate(mdev, &req);
	else
		ret = mt7921_soc_ce_send(mdev, CE_CMD_STA_UPDATE, &req, sizeof(req));
	if (ret)
		return ret;

	if (bss->ap)
		return req.state < MT76_STA_INFO_STATE_ASSOC ? 0 :
		       mt7921_soc_ap_client(mdev, bss_idx, idx, true);

	/* the interface refers to the station of its access point */
	bss->ap_sta = idx;
	bss->aid = le16_to_cpu(basic->aid);
	bss->basic_rates = le16_to_cpu(req.basic_rates);

	return bss->connected ? mt7921_soc_bss_update(mdev, bss_idx) : 0;
}

/* as filled in by mt7921_mcu_set_roc() and mt7921_mcu_abort_roc() */
static int mt7921_soc_roc(struct mt76_dev *mdev, const u8 *data, const u8 *end)
{
	const struct tlv *tlv;
	struct ce_ch_request req = { .dbdc_band = CE_BAND_AUTO };
	const u8 *roc;

	data += 4;
	tlv = mt7921_soc_next_tlv(&data, end);
	if (!tlv)
		return -EINVAL;

	roc = (const u8 *)(tlv + 1);
	req.bss_idx = roc[0];
	req.token = roc[1];
	if (le16_to_cpu(tlv->tag) == UNI_ROC_ACQUIRE) {
		req.channel = roc[2];
		req.sco = roc[3];
		req.band = roc[4];
		req.width = mt7921_soc_width(roc[5]);
		req.center = req.width ? roc[6] : 0;
		req.center2 = req.width ? roc[7] : 0;
		req.type = roc[11];
		req.max_interval = cpu_to_le32(get_unaligned_le32(roc + 12));
	} else {
		req.abort = 1;
	}

	return mt7921_soc_ce_send(mdev, MCU_CE_CMD(SET_ROC), &req, sizeof(req));
}

static u8 mt7921_soc_reg_class(u8 channel)
{
	if (channel < 14)
		return 81;
	if (channel == 14)
		return 82;
	if (channel < 52)
		return 115;
	if (channel < 100)
		return 118;
	if (channel < 149)
		return 121;
	return 125;
}

/*
 * The channel list of the common code crashes this firmware: it knows an older format with ranges
 * of channels, once for all channels and once for those without active scans.
 */
static int mt7921_soc_channel_domain(struct mt76_dev *mdev, const u8 *data, const u8 *end)
{
	const struct {
		u8 alpha2[4];
		u8 bw_2g;
		u8 bw_5g;
		u8 bw_6g;
		u8 pad;
		u8 n_2ch;
		u8 n_5ch;
		u8 n_6ch;
		u8 pad2;
		struct {
			__le16 channel;
			__le16 pad;
			__le32 flags;
		} __packed chan[];
	} __packed *list = (const void *)data;
	int passive, i, n, ret;

	if (end - data < (int)sizeof(*list))
		return -EINVAL;
	n = min_t(int, list->n_2ch + list->n_5ch,
		  (end - data - sizeof(*list)) / sizeof(list->chan[0]));

	for (passive = 0; passive < 2; passive++) {
		struct ce_domain req = {
			.passive = cpu_to_le16(passive),
		};
		int sub = -1;

		if (isalpha(list->alpha2[0]))
			req.country = cpu_to_le16(list->alpha2[0] << 8 | list->alpha2[1]);

		for (i = 0; i < n; i++) {
			u8 channel = le16_to_cpu(list->chan[i].channel);
			u8 class = mt7921_soc_reg_class(channel);
			u8 span = i < list->n_2ch ? 1 : 4;

			if (passive && !(le32_to_cpu(list->chan[i].flags) &
					 (IEEE80211_CHAN_NO_IR | IEEE80211_CHAN_RADAR)))
				continue;

			if (sub < 0 || req.sub[sub].reg_class != class ||
			    req.sub[sub].first + req.sub[sub].num * span != channel) {
				if (sub + 1 == ARRAY_SIZE(req.sub))
					break;
				sub++;
				req.sub[sub].reg_class = class;
				req.sub[sub].band = i < list->n_2ch ? 1 : 2;
				req.sub[sub].span = span;
				req.sub[sub].first = channel;
			}
			req.sub[sub].num++;
		}

		ret = mt7921_soc_ce_send(mdev, MCU_CE_CMD(SET_CHAN_DOMAIN),
					 &req, sizeof(req));
		if (ret)
			return ret;
	}

	return 0;
}

int mt7921_soc_mcu_send_message(struct mt76_dev *mdev, struct sk_buff *skb,
				int cmd, int *seq)
{
	const u8 *data = skb->data, *end = skb_tail_pointer(skb);
	int ret;

	if (cmd == MCU_CE_CMD(SET_CHAN_DOMAIN)) {
		ret = mt7921_soc_channel_domain(mdev, data, end);
	} else if (cmd == MCU_CE_CMD(SET_RATE_TX_POWER)) {
		ret = 0;	/* not supported: the firmware keeps its own limits */
	} else if ((cmd == MCU_CE_CMD(SET_BSS_ABORT) || cmd == MCU_CE_CMD(SET_BSS_CONNECTED)) &&
		   data[0] < ARRAY_SIZE(mt7921_soc(mdev)->bss) &&
		   mt7921_soc(mdev)->bss[data[0]].ap) {
		ret = mt7921_soc_ap_pm(mdev, cmd, data[0]);
	} else if (cmd == MCU_CE_CMD(SET_RX_FILTER) && mt7921_soc_has_ap(mt7921_soc(mdev))) {
		ret = mt7921_soc_rx_filter(mdev);
	} else if (cmd == MCU_UNI_CMD(DEV_INFO_UPDATE)) {
		ret = mt7921_soc_dev_info(mdev, data, end);
	} else if (cmd == MCU_UNI_CMD(BSS_INFO_UPDATE)) {
		ret = mt7921_soc_bss_info(mdev, data, end);
	} else if (cmd == MCU_UNI_CMD(STA_REC_UPDATE)) {
		ret = mt7921_soc_sta_rec(mdev, data, end);
	} else if (cmd == MCU_UNI_CMD(ROC)) {
		ret = mt7921_soc_roc(mdev, data, end);
	} else if (cmd & __MCU_CMD_FIELD_UNI) {
		ret = -EOPNOTSUPP;
	} else {
		ret = mt76_connac2_mcu_fill_message(mdev, skb, cmd, seq);
		if (ret) {
			dev_kfree_skb(skb);
			return ret;
		}
		mdev->mcu.timeout = 5 * HZ;	/* the calibration takes the longest */

		if (cmd == MCU_CE_CMD(START_HW_SCAN))
			mod_delayed_work(mdev->wq, &mt7921_soc(mdev)->scan_timeout,
					 MT_SOC_SCAN_TIMEOUT);

		return mt76_tx_queue_skb_raw(&mt7921_soc(mdev)->dev,
					     mdev->q_mcu[MT_MCUQ_WM], skb, 0);
	}

	dev_kfree_skb(skb);

	return ret ?: mt7921_soc_answer(mdev, cmd, seq);
}

/*
 * The end of a scan is an event, no command waits for it. Without this a firmware that crashed
 * during a scan would go unnoticed, and mac80211 would not start another one.
 */
void mt7921_soc_scan_timeout(struct work_struct *work)
{
	struct mt7921_soc *soc = container_of(work, struct mt7921_soc, scan_timeout.work);
	struct mt792x_dev *dev = &soc->dev;

	if (!test_bit(MT76_HW_SCANNING, &dev->mphy.state))
		return;

	dev_err(dev->mt76.dev, "scan does not end, starting the firmware again\n");
	mt792x_reset(&dev->mt76);
}

static void mt7921_soc_ch_grant(struct mt792x_dev *dev, const struct ce_ch_grant *grant)
{
	if (grant->type == MT7921_ROC_REQ_ROC)
		ieee80211_ready_on_channel(dev->mt76.phy.hw);

	dev->phy.roc_grant = true;
	wake_up(&dev->phy.roc_wait);
	mod_timer(&dev->phy.roc_timer,
		  jiffies + msecs_to_jiffies(le32_to_cpu(grant->interval)));
}

/*
 * The firmware answers requests for block ack sessions itself and only tells the host, which has
 * to put the frames into order.
 */
void mt7921_soc_ba_work(struct work_struct *work)
{
	struct mt7921_soc *soc = container_of(work, struct mt7921_soc, ba_work);
	struct mt792x_dev *dev = &soc->dev;
	struct sk_buff *skb;

	while ((skb = skb_dequeue(&soc->ba_events))) {
		const struct mt76_connac2_mcu_rxd *rxd = (const void *)skb->data;
		struct mt76_wcid *wcid;
		u8 idx = rxd->tlv[0];

		mt792x_mutex_acquire(dev);
		wcid = idx < MT792x_WTBL_STA ?
		       rcu_dereference_protected(dev->mt76.wcid[idx],
						 lockdep_is_held(&dev->mt76.mutex)) : NULL;
		if (wcid && wcid->sta && rxd->eid == CE_EVENT_RX_ADDBA) {
			const struct ce_rx_addba *ba = (const void *)rxd->tlv;
			u16 param = le16_to_cpu(ba->param);
			u16 size = FIELD_GET(IEEE80211_ADDBA_PARAM_BUF_SIZE_MASK, param);

			mt76_rx_aggr_start(&dev->mt76, wcid,
					   FIELD_GET(IEEE80211_ADDBA_PARAM_TID_MASK, param),
					   IEEE80211_SEQ_TO_SN(le16_to_cpu(ba->ssn)),
					   size ?: IEEE80211_MAX_AMPDU_BUF_HT);
		} else if (wcid && wcid->sta) {
			const struct ce_rx_delba *ba = (const void *)rxd->tlv;

			if (ba->tid < IEEE80211_NUM_TIDS)
				mt76_rx_aggr_stop(&dev->mt76, wcid, ba->tid);
		}
		mt792x_mutex_release(dev);
		dev_kfree_skb(skb);
	}
}

/* events the common code does not know; returns true if it has taken the buffer */
bool mt7921_soc_mcu_rx_event(struct mt7921_soc *soc, struct sk_buff *skb)
{
	const struct mt76_connac2_mcu_rxd *rxd;
	int len;

	if (skb_linearize(skb))
		return false;

	rxd = (const void *)skb->data;
	len = skb->len - sizeof(*rxd);
	if (len < 0)
		return false;

	switch (rxd->eid) {
	case CE_EVENT_CH_PRIVILEGE:
		if (len >= (int)sizeof(struct ce_ch_grant))
			mt7921_soc_ch_grant(&soc->dev, (const void *)rxd->tlv);
		break;
	case CE_EVENT_RX_ADDBA:
	case CE_EVENT_RX_DELBA:
		if (len < (int)(rxd->eid == CE_EVENT_RX_ADDBA ? sizeof(struct ce_rx_addba) :
								sizeof(struct ce_rx_delba)))
			break;
		skb_queue_tail(&soc->ba_events, skb);
		queue_work(soc->dev.mt76.wq, &soc->ba_work);
		return true;
	case MCU_EVENT_SCAN_DONE:
		cancel_delayed_work(&soc->scan_timeout);
		return false;
	case MCU_EVENT_DBG_MSG:
		/* it dumps its registers every minute, whatever log level it is told */
		if (soc->dev.fw_debug)
			return false;
		break;
	case CE_EVENT_STA_ACTIVATED:
		if (len >= (int)sizeof(struct ce_sta_activated)) {
			const struct ce_sta_activated *sta = (const void *)rxd->tlv;

			if (sta->sta_idx == READ_ONCE(soc->sta_wait))
				complete(&soc->sta_done);
		}
		break;
	case CE_EVENT_SLEEPY_INFO:
	case CE_EVENT_BSS_ABSENCE:
	case CE_EVENT_ADD_KEY_DONE:
	case CE_EVENT_TX_ADDBA:
		break;
	default:
		return false;
	}

	dev_kfree_skb(skb);
	return true;
}
