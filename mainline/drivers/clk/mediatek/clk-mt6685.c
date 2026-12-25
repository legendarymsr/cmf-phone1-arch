// SPDX-License-Identifier: GPL-2.0-only
/*
 * MediaTek MT6685 clock chip: the 26 MHz buffer outputs that Linux switches
 *
 * The bootloader and the power management firmware look after the other outputs, so only
 * XO_BBCK5, the clock of the audio codec in the PMIC, is offered.
 */

#include <linux/clk-provider.h>
#include <linux/delay.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/platform_device.h>
#include <linux/regmap.h>

#include <dt-bindings/clock/mediatek,mt6685-clk.h>

#define MT6685_DCXO_EXTBUF5_CW0		0x79e
#define XO_BBCK5_MODE_MASK		GENMASK(1, 0)	/* 0: switched by the next bit */
#define XO_BBCK5_EN			BIT(2)

struct mt6685_clk {
	struct clk_hw hw;
	struct regmap *regmap;
};

#define to_mt6685_clk(_hw) container_of(_hw, struct mt6685_clk, hw)

static int mt6685_clk_prepare(struct clk_hw *hw)
{
	int ret;

	ret = regmap_update_bits(to_mt6685_clk(hw)->regmap, MT6685_DCXO_EXTBUF5_CW0,
				 XO_BBCK5_MODE_MASK | XO_BBCK5_EN, XO_BBCK5_EN);
	if (ret)
		return ret;

	usleep_range(400, 420);
	return 0;
}

static void mt6685_clk_unprepare(struct clk_hw *hw)
{
	regmap_clear_bits(to_mt6685_clk(hw)->regmap, MT6685_DCXO_EXTBUF5_CW0, XO_BBCK5_EN);
}

static int mt6685_clk_is_prepared(struct clk_hw *hw)
{
	unsigned int val;

	if (regmap_read(to_mt6685_clk(hw)->regmap, MT6685_DCXO_EXTBUF5_CW0, &val))
		return 0;

	return !!(val & XO_BBCK5_EN);
}

static const struct clk_ops mt6685_clk_ops = {
	.prepare = mt6685_clk_prepare,
	.unprepare = mt6685_clk_unprepare,
	.is_prepared = mt6685_clk_is_prepared,
};

static int mt6685_clk_probe(struct platform_device *pdev)
{
	static const struct clk_parent_data parent = { .index = 0 };
	const struct clk_init_data init = {
		.name = "xo_bbck5",
		.ops = &mt6685_clk_ops,
		.parent_data = &parent,
		.num_parents = 1,
	};
	struct clk_hw_onecell_data *data;
	struct device *dev = &pdev->dev;
	struct mt6685_clk *clk;
	int ret;

	clk = devm_kzalloc(dev, sizeof(*clk), GFP_KERNEL);
	data = devm_kzalloc(dev, struct_size(data, hws, MT6685_CLK_NUM), GFP_KERNEL);
	if (!clk || !data)
		return -ENOMEM;

	clk->regmap = dev_get_regmap(dev->parent, NULL);
	if (!clk->regmap)
		return -ENODEV;

	clk->hw.init = &init;
	ret = devm_clk_hw_register(dev, &clk->hw);
	if (ret)
		return ret;

	data->num = MT6685_CLK_NUM;
	data->hws[MT6685_CLK_XO_BBCK5] = &clk->hw;
	return devm_of_clk_add_hw_provider(dev, of_clk_hw_onecell_get, data);
}

static const struct of_device_id mt6685_clk_of_match[] = {
	{ .compatible = "mediatek,mt6685-clk" },
	{ }
};
MODULE_DEVICE_TABLE(of, mt6685_clk_of_match);

static struct platform_driver mt6685_clk_driver = {
	.probe = mt6685_clk_probe,
	.driver = {
		.name = "clk-mt6685",
		.of_match_table = mt6685_clk_of_match,
	},
};
module_platform_driver(mt6685_clk_driver);

MODULE_DESCRIPTION("MediaTek MT6685 clock buffer driver");
MODULE_LICENSE("GPL");
