// SPDX-License-Identifier: GPL-2.0-only
/*
 * MediaTek MT6685 clock chip on the SPMI bus: 26 MHz clock buffers and the real-time clock
 */

#include <linux/module.h>
#include <linux/of.h>
#include <linux/of_platform.h>
#include <linux/regmap.h>
#include <linux/spmi.h>

static const struct regmap_config mt6685_regmap_config = {
	.reg_bits = 16,
	.val_bits = 8,
	.max_register = 0x2000,
	.use_single_read = true,
	.use_single_write = true,
};

static int mt6685_probe(struct spmi_device *sdev)
{
	struct regmap *regmap;

	regmap = devm_regmap_init_spmi_ext(sdev, &mt6685_regmap_config);
	if (IS_ERR(regmap))
		return dev_err_probe(&sdev->dev, PTR_ERR(regmap), "no regmap\n");

	return devm_of_platform_populate(&sdev->dev);
}

static const struct of_device_id mt6685_of_match[] = {
	{ .compatible = "mediatek,mt6685" },
	{ }
};
MODULE_DEVICE_TABLE(of, mt6685_of_match);

static struct spmi_driver mt6685_driver = {
	.probe = mt6685_probe,
	.driver = {
		.name = "mt6685",
		.of_match_table = mt6685_of_match,
	},
};
module_spmi_driver(mt6685_driver);

MODULE_DESCRIPTION("MediaTek MT6685 clock chip core driver");
MODULE_LICENSE("GPL");
