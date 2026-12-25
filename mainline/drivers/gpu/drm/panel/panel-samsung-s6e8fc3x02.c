// SPDX-License-Identifier: GPL-2.0-only
/*
 * Panels with the Samsung S6E8FC3X02 display driver IC (AMOLED, compressed video mode), as in
 * the CMF Phone 1. The commands are those of the driver in Nothing's kernel.
 */

#include <linux/backlight.h>
#include <linux/delay.h>
#include <linux/gpio/consumer.h>
#include <linux/mod_devicetable.h>
#include <linux/module.h>
#include <linux/regulator/consumer.h>

#include <video/mipi_display.h>

#include <drm/display/drm_dsc.h>
#include <drm/display/drm_dsc_helper.h>
#include <drm/drm_connector.h>
#include <drm/drm_crtc.h>
#include <drm/drm_mipi_dsi.h>
#include <drm/drm_modes.h>
#include <drm/drm_panel.h>
#include <drm/drm_probe_helper.h>

#define MCS_COMPRESSION		0x9d
#define MCS_PPS			0x9e
#define MCS_REFRESH_RATE	0x60
#define REFRESH_RATE_120HZ		0x01
#define REFRESH_RATE_60HZ		0x21
#define MCS_OFFSET		0xb0
#define MCS_UPDATE		0xf7

/* what the panel reads of the picture parameter set */
#define PPS_LEN			88

/* above it the panel goes on in its high brightness mode, which wears it out faster */
#define MAX_BRIGHTNESS		2047

struct s6e8fc3x02 {
	struct drm_panel panel;
	struct mipi_dsi_device *dsi;
	struct drm_connector *connector;
	struct regulator_bulk_data *supplies;
	struct gpio_desc *reset_gpio;
	struct drm_dsc_config dsc;
	bool on;
};

static const struct regulator_bulk_data s6e8fc3x02_supplies[] = {
	{ .supply = "vddio" },
	{ .supply = "vci" },
};

static struct s6e8fc3x02 *to_s6e8fc3x02(struct drm_panel *panel)
{
	return container_of(panel, struct s6e8fc3x02, panel);
}

static u8 s6e8fc3x02_refresh_rate(struct s6e8fc3x02 *ctx)
{
	struct drm_connector *connector = ctx->connector;

	if (connector && connector->state && connector->state->crtc &&
	    drm_mode_vrefresh(&connector->state->crtc->state->adjusted_mode) > 60)
		return REFRESH_RATE_120HZ;

	return REFRESH_RATE_60HZ;
}

static int s6e8fc3x02_on(struct s6e8fc3x02 *ctx)
{
	struct mipi_dsi_multi_context dsi = { .dsi = ctx->dsi };
	struct drm_dsc_picture_parameter_set pps;
	u8 pps_cmd[1 + PPS_LEN] = { MCS_PPS };

	drm_dsc_pps_payload_pack(&pps, &ctx->dsc);
	memcpy(pps_cmd + 1, &pps, PPS_LEN);

	mipi_dsi_dcs_write_seq_multi(&dsi, 0x9f, 0xa5, 0xa5);
	mipi_dsi_dcs_write_seq_multi(&dsi, 0xf0, 0x5a, 0x5a);
	mipi_dsi_dcs_write_seq_multi(&dsi, 0xfc, 0x5a, 0x5a);

	mipi_dsi_dcs_exit_sleep_mode_multi(&dsi);
	mipi_dsi_msleep(&dsi, 20);

	mipi_dsi_dcs_set_tear_on_multi(&dsi, MIPI_DSI_DCS_TEAR_MODE_VBLANK);
	mipi_dsi_dcs_write_seq_multi(&dsi, 0xb2, 0x01, 0x31);
	mipi_dsi_dcs_write_seq_multi(&dsi, 0xdf, 0x09, 0x30, 0x95, 0x41, 0x3a, 0x41, 0x3a);

	mipi_dsi_dcs_write_seq_multi(&dsi, MCS_COMPRESSION, 0x01);
	mipi_dsi_dcs_write_buffer_multi(&dsi, pps_cmd, sizeof(pps_cmd));

	mipi_dsi_dcs_write_seq_multi(&dsi, MCS_OFFSET, 0x00, 0x89, 0xb1);
	mipi_dsi_dcs_write_seq_multi(&dsi, 0xb1, 0x2d);
	mipi_dsi_dcs_write_var_seq_multi(&dsi, MCS_REFRESH_RATE, s6e8fc3x02_refresh_rate(ctx));
	mipi_dsi_dcs_write_seq_multi(&dsi, MCS_UPDATE, 0x0b);

	mipi_dsi_dcs_write_seq_multi(&dsi, MCS_OFFSET, 0x00, 0x11, 0xfe);
	mipi_dsi_dcs_write_seq_multi(&dsi, 0xfe, 0x00);
	mipi_dsi_dcs_write_seq_multi(&dsi, MCS_OFFSET, 0x00, 0x0d, 0xb2);
	mipi_dsi_dcs_write_seq_multi(&dsi, 0xb2, 0x01);
	mipi_dsi_dcs_write_seq_multi(&dsi, MCS_OFFSET, 0x00, 0x0c, 0xb2);
	mipi_dsi_dcs_write_seq_multi(&dsi, 0xb2, 0x20);

	/* black until the backlight is on */
	mipi_dsi_dcs_write_seq_multi(&dsi, MIPI_DCS_WRITE_CONTROL_DISPLAY, 0x20);
	mipi_dsi_dcs_write_seq_multi(&dsi, MIPI_DCS_SET_DISPLAY_BRIGHTNESS, 0x00, 0x00);
	mipi_dsi_dcs_write_seq_multi(&dsi, MCS_UPDATE, 0x0b);

	mipi_dsi_dcs_write_seq_multi(&dsi, 0xed, 0x01, 0xcd, 0x00);
	mipi_dsi_dcs_write_seq_multi(&dsi, 0xe1, 0x83);
	mipi_dsi_dcs_write_seq_multi(&dsi, MCS_OFFSET, 0x00, 0x06, 0xf4);
	mipi_dsi_dcs_write_seq_multi(&dsi, 0xf4, 0x1f);
	mipi_dsi_msleep(&dsi, 100);

	mipi_dsi_dcs_set_display_on_multi(&dsi);
	mipi_dsi_dcs_write_seq_multi(&dsi, 0xf0, 0xa5, 0xa5);
	mipi_dsi_dcs_write_seq_multi(&dsi, 0xfc, 0xa5, 0xa5);

	return dsi.accum_err;
}

static int s6e8fc3x02_prepare(struct drm_panel *panel)
{
	struct s6e8fc3x02 *ctx = to_s6e8fc3x02(panel);
	int ret;

	ret = regulator_bulk_enable(ARRAY_SIZE(s6e8fc3x02_supplies), ctx->supplies);
	if (ret)
		return ret;

	gpiod_set_value_cansleep(ctx->reset_gpio, 1);
	usleep_range(10000, 11000);
	gpiod_set_value_cansleep(ctx->reset_gpio, 0);
	usleep_range(10000, 11000);

	ret = s6e8fc3x02_on(ctx);
	if (ret) {
		gpiod_set_value_cansleep(ctx->reset_gpio, 1);
		regulator_bulk_disable(ARRAY_SIZE(s6e8fc3x02_supplies), ctx->supplies);
	}

	return ret;
}

static int s6e8fc3x02_unprepare(struct drm_panel *panel)
{
	struct s6e8fc3x02 *ctx = to_s6e8fc3x02(panel);

	gpiod_set_value_cansleep(ctx->reset_gpio, 1);
	usleep_range(1000, 2000);
	regulator_bulk_disable(ARRAY_SIZE(s6e8fc3x02_supplies), ctx->supplies);

	return 0;
}

static int s6e8fc3x02_enable(struct drm_panel *panel)
{
	to_s6e8fc3x02(panel)->on = true;

	return 0;
}

static int s6e8fc3x02_disable(struct drm_panel *panel)
{
	struct s6e8fc3x02 *ctx = to_s6e8fc3x02(panel);
	struct mipi_dsi_multi_context dsi = { .dsi = ctx->dsi };

	ctx->on = false;

	mipi_dsi_dcs_set_display_off_multi(&dsi);
	mipi_dsi_msleep(&dsi, 20);
	mipi_dsi_dcs_enter_sleep_mode_multi(&dsi);
	mipi_dsi_msleep(&dsi, 160);

	return dsi.accum_err;
}

/* the rates differ in the front porch only, the time of a line is the same */
#define S6E8FC3X02_MODE(rate, vfp)						\
	.clock = (1080 + 173 + 16 + 24) * (2400 + (vfp) + 2 + 10) * (rate) / 1000,	\
	.hdisplay = 1080,							\
	.hsync_start = 1080 + 173,						\
	.hsync_end = 1080 + 173 + 16,						\
	.htotal = 1080 + 173 + 16 + 24,						\
	.vdisplay = 2400,							\
	.vsync_start = 2400 + (vfp),						\
	.vsync_end = 2400 + (vfp) + 2,						\
	.vtotal = 2400 + (vfp) + 2 + 10,					\
	.width_mm = 69,								\
	.height_mm = 154

static const struct drm_display_mode s6e8fc3x02_modes[] = {
	{ S6E8FC3X02_MODE(120, 20), .type = DRM_MODE_TYPE_DRIVER | DRM_MODE_TYPE_PREFERRED },
	{ S6E8FC3X02_MODE(60, 2452), .type = DRM_MODE_TYPE_DRIVER },
};

static int s6e8fc3x02_get_modes(struct drm_panel *panel, struct drm_connector *connector)
{
	struct s6e8fc3x02 *ctx = to_s6e8fc3x02(panel);
	int i;

	for (i = 0; i < ARRAY_SIZE(s6e8fc3x02_modes); i++) {
		struct drm_display_mode *mode;

		mode = drm_mode_duplicate(connector->dev, &s6e8fc3x02_modes[i]);
		if (!mode)
			return -ENOMEM;

		drm_mode_set_name(mode);
		drm_mode_probed_add(connector, mode);
	}

	connector->display_info.width_mm = s6e8fc3x02_modes[0].width_mm;
	connector->display_info.height_mm = s6e8fc3x02_modes[0].height_mm;
	connector->display_info.bpc = 8;
	ctx->connector = connector;

	return i;
}

static const struct drm_panel_funcs s6e8fc3x02_panel_funcs = {
	.prepare = s6e8fc3x02_prepare,
	.enable = s6e8fc3x02_enable,
	.disable = s6e8fc3x02_disable,
	.unprepare = s6e8fc3x02_unprepare,
	.get_modes = s6e8fc3x02_get_modes,
};

static int s6e8fc3x02_bl_update_status(struct backlight_device *bl)
{
	struct s6e8fc3x02 *ctx = bl_get_data(bl);
	struct mipi_dsi_multi_context dsi = { .dsi = ctx->dsi };
	u16 level = backlight_get_brightness(bl);

	/* the host has no clocks while the panel is off */
	if (!ctx->on)
		return 0;

	mipi_dsi_dcs_write_seq_multi(&dsi, MIPI_DCS_WRITE_CONTROL_DISPLAY, 0x20);
	mipi_dsi_dcs_write_var_seq_multi(&dsi, MIPI_DCS_SET_DISPLAY_BRIGHTNESS,
					 level >> 8, level & 0xff);
	mipi_dsi_dcs_write_seq_multi(&dsi, MCS_UPDATE, 0x0b);

	return dsi.accum_err;
}

static const struct backlight_ops s6e8fc3x02_bl_ops = {
	.update_status = s6e8fc3x02_bl_update_status,
};

static int s6e8fc3x02_init_dsc(struct drm_dsc_config *dsc)
{
	dsc->dsc_version_major = 1;
	dsc->dsc_version_minor = 1;
	dsc->bits_per_component = 8;
	dsc->bits_per_pixel = 8 << 4;
	dsc->line_buf_depth = 9;
	dsc->block_pred_enable = true;
	dsc->convert_rgb = true;
	dsc->pic_width = 1080;
	dsc->pic_height = 2400;
	dsc->slice_width = 540;
	dsc->slice_height = 40;
	dsc->slice_count = 2;

	drm_dsc_set_const_params(dsc);
	drm_dsc_set_rc_buf_thresh(dsc);
	drm_dsc_setup_rc_params(dsc, DRM_DSC_1_1_PRE_SCR);
	dsc->initial_scale_value = drm_dsc_initial_scale_value(dsc);

	return drm_dsc_compute_rc_parameters(dsc);
}

static int s6e8fc3x02_probe(struct mipi_dsi_device *dsi)
{
	const struct backlight_properties props = {
		.type = BACKLIGHT_RAW,
		.scale = BACKLIGHT_SCALE_NON_LINEAR,
		.brightness = 1024,
		.max_brightness = MAX_BRIGHTNESS,
	};
	struct device *dev = &dsi->dev;
	struct s6e8fc3x02 *ctx;
	int ret;

	ctx = devm_drm_panel_alloc(dev, struct s6e8fc3x02, panel, &s6e8fc3x02_panel_funcs,
				   DRM_MODE_CONNECTOR_DSI);
	if (IS_ERR(ctx))
		return PTR_ERR(ctx);

	ret = devm_regulator_bulk_get_const(dev, ARRAY_SIZE(s6e8fc3x02_supplies),
					    s6e8fc3x02_supplies, &ctx->supplies);
	if (ret)
		return dev_err_probe(dev, ret, "Failed to get regulators\n");

	/* the bootloader's picture stays until the display driver takes over */
	ctx->reset_gpio = devm_gpiod_get(dev, "reset", GPIOD_OUT_LOW);
	if (IS_ERR(ctx->reset_gpio))
		return dev_err_probe(dev, PTR_ERR(ctx->reset_gpio), "Failed to get reset GPIO\n");

	ret = s6e8fc3x02_init_dsc(&ctx->dsc);
	if (ret)
		return dev_err_probe(dev, ret, "Failed to set up the compression\n");

	ctx->dsi = dsi;
	mipi_dsi_set_drvdata(dsi, ctx);

	dsi->lanes = 4;
	dsi->format = MIPI_DSI_FMT_RGB888;
	dsi->mode_flags = MIPI_DSI_MODE_VIDEO | MIPI_DSI_MODE_VIDEO_BURST |
			  MIPI_DSI_MODE_NO_EOT_PACKET | MIPI_DSI_CLOCK_NON_CONTINUOUS |
			  MIPI_DSI_MODE_LPM;
	dsi->hs_rate = 1140000000;
	dsi->dsc = &ctx->dsc;

	ctx->panel.prepare_prev_first = true;
	ctx->panel.backlight = devm_backlight_device_register(dev, dev_name(dev), dev, ctx,
							      &s6e8fc3x02_bl_ops, &props);
	if (IS_ERR(ctx->panel.backlight))
		return dev_err_probe(dev, PTR_ERR(ctx->panel.backlight),
				     "Failed to register backlight\n");

	ret = devm_drm_panel_add(dev, &ctx->panel);
	if (ret)
		return ret;

	ret = devm_mipi_dsi_attach(dev, dsi);
	if (ret)
		return dev_err_probe(dev, ret, "Failed to attach to DSI host\n");

	return 0;
}

static const struct of_device_id s6e8fc3x02_of_match[] = {
	{ .compatible = "samsung,s6e8fc3x02" },
	{ /* sentinel */ }
};
MODULE_DEVICE_TABLE(of, s6e8fc3x02_of_match);

static struct mipi_dsi_driver s6e8fc3x02_driver = {
	.probe = s6e8fc3x02_probe,
	.driver = {
		.name = "panel-samsung-s6e8fc3x02",
		.of_match_table = s6e8fc3x02_of_match,
	},
};
module_mipi_dsi_driver(s6e8fc3x02_driver);

MODULE_DESCRIPTION("DRM driver for panels with the Samsung S6E8FC3X02 display driver IC");
MODULE_LICENSE("GPL");
