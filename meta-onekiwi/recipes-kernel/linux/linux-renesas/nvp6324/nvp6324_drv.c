// SPDX-License-Identifier: GPL-2.0
/*
 * Nextchip NVP6324 (Jaguar1 / N4) 4ch AHD to MIPI CSI-2 decoder
 * V4L2 subdevice driver for OneKiwi RZ/V2H.
 *
 * The analog front-end setup (per channel video/EQ/coax) is done by the
 * unmodified Nextchip vendor code (jaguar1_video*.c, jaguar1_coax_protocol.c).
 * MIPI TX and arbiter setup is done here, register by register, following
 * the N4 datasheet (Bank 0x20 arbiter, Bank 0x21 MIPI TX).
 *
 * Output: one AHD channel (module param "channel") on CSI-2 VC0,
 * 1920x1080 UYVY (DT 0x1E), 4 data lanes, ~1076 Mbps/lane (4 cameras on VC 0..3).
 */

#include <linux/clk.h>
#include <linux/delay.h>
#include <linux/gpio/consumer.h>
#include <linux/i2c.h>
#include <linux/module.h>
#include <linux/mutex.h>

#include <media/v4l2-ctrls.h>
#include <media/v4l2-device.h>
#include <media/v4l2-subdev.h>

#include "jaguar1_common.h"
#include "jaguar1_video.h"

#define NVP6324_CHIP_ID			0xB0

#define NVP6324_WIDTH			1920
#define NVP6324_HEIGHT			1080
#define NVP6324_LANES			4
/*
 * MIPI PLL Bank21 0x40/0x41 (0x41 = 0: rate ~ 0x40 * 6.9 Mbps/lane).
 * 4 cameras at once (ARB 0xFF, nvp_link4.sh / nvp_link4long.sh, 2026-11-04):
 *   829..994 Mbps : not enough bandwidth, arbiter collisions, frames dropped
 *   1049..1104    : clean, 25 fps on every VC, no collisions, DLST 0
 *   1159 / 1242   : ErrSotHS on lane 3 / lanes 2+3
 * Default = middle of the clean window: 0x9C/0x00 ~1076 Mbps/lane.
 * (Old single-camera default was 0xDC/0x10 ~829 Mbps; mipi_pll overrides.)
 */
#define NVP6324_PLL_0x40		0x9C
#define NVP6324_PLL_0x41		0x00
#define NVP6324_LINK_FREQ		538000000LL	/* ~1076 Mbps DDR */
/* pixel_rate = link_rate * lanes / bpp = 1076M * 4 / 16 -> RX hssettle 0x17 */
#define NVP6324_PIXEL_RATE		269000000LL
#define NVP6324_LINE_BYTES		(NVP6324_WIDTH * 2)

static unsigned int channel;
module_param(channel, uint, 0644);
MODULE_PARM_DESC(channel, "AHD input sent to CSI-2 VC0 (0..3, 4 = all), read at stream on");

static unsigned int ahd_fps = 25;
module_param(ahd_fps, uint, 0644);
MODULE_PARM_DESC(ahd_fps, "AHD 1080p frame rate of the cameras (25 or 30)");

/*
 * Per-channel video standard override, e.g. cam_fmt=ahd25,tvi25,ahd25,ahd25
 * (sysfs: echo ahd25,tvi25,ahd25,ahd25 > .../cam_fmt). Empty or unknown
 * entries fall back to AHD 1080p (ahd_fps). Applied at stream on. A 720p
 * standard on the selected channel makes the pad format 1280x720
 * (see nvp6324_out_size), so set media-ctl / v4l2 to that size.
 */
static char *cam_fmt[4];
module_param_array(cam_fmt, charp, NULL, 0644);
MODULE_PARM_DESC(cam_fmt, "Per channel standard: ahd25 ahd30 tvi25 tvi30 cvi25 cvi30 ahd720p25 ahd720p30 tvi720p25 tvi720p30 cvi720p25 cvi720p30 ahd720p25ex ahd720p30ex ahd720p25exb ahd720p30exb");

/* Line width of the AHD 720p EX formats (expected 2560; 1280 if the chip scales) */
static unsigned int out_ex_w = 2560;
module_param(out_ex_w, uint, 0644);
MODULE_PARM_DESC(out_ex_w, "Output width reported for ahd720p*ex* standards (2560 or 1280)");

static const struct {
	const char *name;
	int fmt;
} nvp6324_fmts[] = {
	{ "ahd25", AHD20_1080P_25P },	{ "ahd30", AHD20_1080P_30P },
	{ "tvi25", TVI_FHD_25P },	{ "tvi30", TVI_FHD_30P },
	{ "cvi25", CVI_FHD_25P },	{ "cvi30", CVI_FHD_30P },
	{ "ahd720p25", AHD20_720P_25P }, { "ahd720p30", AHD20_720P_30P },
	{ "tvi720p25", TVI_HD_25P },	{ "tvi720p30", TVI_HD_30P },
	{ "cvi720p25", CVI_HD_25P },	{ "cvi720p30", CVI_HD_30P },
	/* AHD 720p "EX" (2x horizontal samples, 2560x720) and B-type colour */
	{ "ahd720p25ex", AHD20_720P_25P_EX },	{ "ahd720p30ex", AHD20_720P_30P_EX },
	{ "ahd720p25exb", AHD20_720P_25P_EX_Btype }, { "ahd720p30exb", AHD20_720P_30P_EX_Btype },
};

static int nvp6324_ch_fmt(unsigned int ch, const char **name)
{
	int i;

	if (cam_fmt[ch] && cam_fmt[ch][0]) {
		for (i = 0; i < ARRAY_SIZE(nvp6324_fmts); i++) {
			if (sysfs_streq(cam_fmt[ch], nvp6324_fmts[i].name)) {
				*name = nvp6324_fmts[i].name;
				return nvp6324_fmts[i].fmt;
			}
		}
	}
	*name = ahd_fps == 30 ? "ahd30" : "ahd25";
	return ahd_fps == 30 ? AHD20_1080P_30P : AHD20_1080P_25P;
}

/*
 * Output size of the selected channel: the MIPI TX uses auto byte count, so
 * a 720p camera arrives as 1280x720 and the CRU must be set to that size
 * (otherwise it drops every frame). channel 4 (all) reports 1080p.
 */
static void nvp6324_out_size(u32 *w, u32 *h)
{
	const char *name;
	int fmt;

	*w = NVP6324_WIDTH;
	*h = NVP6324_HEIGHT;
	if (channel > 3)
		return;
	fmt = nvp6324_ch_fmt(channel, &name);
	if (fmt == AHD20_720P_25P || fmt == AHD20_720P_30P ||
	    fmt == TVI_HD_25P || fmt == TVI_HD_30P ||
	    fmt == CVI_HD_25P || fmt == CVI_HD_30P) {
		*w = 1280;
		*h = 720;
	} else if (fmt == AHD20_720P_25P_EX || fmt == AHD20_720P_30P_EX ||
		   fmt == AHD20_720P_25P_EX_Btype || fmt == AHD20_720P_30P_EX_Btype) {
		*w = out_ex_w;
		*h = 720;
	}
}

/*
 * MIPI TX PLL override for the link-rate sweep: (Bank21 0x40 << 8) | 0x41,
 * 0 = NVP6324_PLL_0x40/0x41 (~1076 Mbps). With 0x41 = 0x00 the rate is about
 * 0x40 * 6.9 Mbps (vendor 0xB4 = 1242). Set rzg2l_csi2 force_mbps to match.
 */
static unsigned int mipi_pll;
module_param(mipi_pll, uint, 0644);
MODULE_PARM_DESC(mipi_pll, "MIPI PLL (0x40 << 8 | 0x41), e.g. 0xB400 = 1242 Mbps, 0 = default 0x9C00 (~1076)");

static bool cont_clk;
module_param(cont_clk, bool, 0644);
MODULE_PARM_DESC(cont_clk, "MIPI continuous clock (default: non-continuous, vendor setting)");

static bool vendor_vc = true;	/* manual mode puts FS/FE on VC n but lines on VC 0x0E: unusable */
module_param(vendor_vc, bool, 0644);
MODULE_PARM_DESC(vendor_vc, "Auto VC + auto byte count like the vendor driver (channel N -> VC N)");

static unsigned int mipi_lanes = NVP6324_LANES;
module_param(mipi_lanes, uint, 0644);
MODULE_PARM_DESC(mipi_lanes, "MIPI TX data lanes 1/2/4 (must match rzg2l_csi2 data_lanes)");

static bool test_pattern;
module_param(test_pattern, bool, 0644);
MODULE_PARM_DESC(test_pattern, "Force decoder background color output (MIPI link test)");

static bool start_ch0 = true;
module_param(start_ch0, bool, 0644);
MODULE_PARM_DESC(start_ch0, "Start the arbiter on channel 0, then switch to the selected channel");

/*
 * Bank0 0x1C..0x1F DATA_OUT_MODE[7:4]: 0 = Y 16-235, bytes arrive Y V Y U;
 * 3 = Cb/Cr change, bytes arrive Y U Y V = V4L2 YUYV (verified on board).
 * The CRU runs in full bypass and stores the bytes as received, so capture
 * with pixelformat YUYV. Written at every stream on so a previous test
 * pattern (mode 7, background colour) does not stick.
 */
static unsigned int data_out_mode = 3;
module_param(data_out_mode, uint, 0644);
MODULE_PARM_DESC(data_out_mode, "Bank0 0x1C DATA_OUT_MODE (3 = YUYV in memory, 0 = YVYU)");

/* Globals required by the Nextchip vendor code */
unsigned int jaguar1_i2c_addr[4] = { 0x62, 0xFF, 0xFF, 0xFF };
unsigned int bit8 = 1;

static struct i2c_client *nvp_client;

static const s64 nvp6324_link_freqs[] = { NVP6324_LINK_FREQ };

struct nvp6324 {
	struct i2c_client *client;
	struct v4l2_subdev sd;
	struct media_pad pad;
	struct v4l2_ctrl_handler ctrls;
	struct v4l2_mbus_framefmt fmt;

	struct gpio_desc *reset_gpio;
	struct clk *mclk;

	struct mutex lock;
	bool streaming;
};

static inline struct nvp6324 *to_nvp6324(struct v4l2_subdev *sd)
{
	return container_of(sd, struct nvp6324, sd);
}

/*
 * I2C accessors used by the vendor code (gpio_i2c_write/read).
 * The device address argument is ignored: there is a single chip.
 */
u32 nvp6324_i2c_write(u8 da, u8 reg, u8 val)
{
	int ret = i2c_smbus_write_byte_data(nvp_client, reg, val);

	if (ret < 0)
		dev_err_ratelimited(&nvp_client->dev, "write 0x%02x=0x%02x failed: %d\n",
				    reg, val, ret);
	return ret < 0 ? ret : 0;
}

u32 nvp6324_i2c_read(u8 da, u8 reg)
{
	int ret = i2c_smbus_read_byte_data(nvp_client, reg);

	return ret < 0 ? 0 : ret;
}

static void nvp_write(u8 bank, u8 reg, u8 val)
{
	nvp6324_i2c_write(0, 0xFF, bank);
	nvp6324_i2c_write(0, reg, val);
}

static u8 nvp_read(u8 bank, u8 reg)
{
	nvp6324_i2c_write(0, 0xFF, bank);
	return nvp6324_i2c_read(0, reg);
}

/* Vendor video_decoder_init() */
static void nvp6324_decoder_init(void)
{
	int i;

	for (i = 0; i < 36; i++)
		nvp_write(0x04, 0xA0 + i, 0x24);

	for (i = 0; i < 4; i++)
		nvp_write(0x01, 0xCC + i, 0x64);

	/* MIPI TX PHY power-down pulse */
	nvp_write(0x21, 0x07, 0x80);
	nvp_write(0x21, 0x07, 0x00);

	nvp_write(0x0A, 0x77, 0x8F);
	nvp_write(0x0A, 0xF7, 0x8F);
	nvp_write(0x0B, 0x77, 0x8F);
	nvp_write(0x0B, 0xF7, 0x8F);
}

/* Vendor mipi_tx_init() "SET_MIPI_1242MHZ 1080P" + fixed VC0 / byte count */
static void nvp6324_mipi_tx_init(void)
{
	static const u8 timing[][2] = {
		{ 0x11, 0x08 }, { 0x10, 0x13 }, { 0x12, 0x0B }, { 0x13, 0x12 },
		{ 0x17, 0x02 }, { 0x18, 0x12 }, { 0x15, 0x07 }, { 0x14, 0x2D },
		{ 0x16, 0x0B }, { 0x19, 0x09 }, { 0x1A, 0x15 }, { 0x1B, 0x11 },
		{ 0x1C, 0x0E },
	};
	int i;

	nvp6324_i2c_write(0, 0xFF, 0x21);

	/* MIPI PLL: default ~1076 Mbps (vendor 1080P set 0xB4/0x00 = 1242 Mbps) */
	nvp6324_i2c_write(0, 0x40, mipi_pll ? (mipi_pll >> 8) & 0xFF : NVP6324_PLL_0x40);
	nvp6324_i2c_write(0, 0x41, mipi_pll ? mipi_pll & 0xFF : NVP6324_PLL_0x41);
	nvp6324_i2c_write(0, 0x42, 0x03);
	nvp6324_i2c_write(0, 0x43, 0x43);

	for (i = 0; i < ARRAY_SIZE(timing); i++)
		nvp6324_i2c_write(0, timing[i][0], timing[i][1]);

	nvp6324_i2c_write(0, 0x44, 0x00);
	nvp6324_i2c_write(0, 0x49, 0xF3);
	nvp6324_i2c_write(0, 0x49, 0xF0);
	nvp6324_i2c_write(0, 0x44, 0x02);

	/* LP slew 4; bit3 = continuous clock (vendor default: off) */
	nvp6324_i2c_write(0, 0x08, cont_clk ? 0x48 : 0x40);

	/* Frame counter in FS/FE WC */
	nvp6324_i2c_write(0, 0x0F, 0x01);

	/* Data type YUV422 8-bit for the 4 channels */
	for (i = 0; i < 4; i++)
		nvp6324_i2c_write(0, 0x38 + i, 0x1E);

	/* LANES_ACTIVE [3:2] (0: 1 lane, 1: 2 lanes, 3: 4 lanes), core ready, serial IF on */
	nvp6324_i2c_write(0, 0x07, mipi_lanes == 1 ? 0x03 : mipi_lanes == 2 ? 0x07 : 0x0F);
	nvp6324_i2c_write(0, 0x2D, 0x01);

	if (vendor_vc) {
		/* Chip defaults, as the vendor driver: auto VC, auto byte count */
		nvp6324_i2c_write(0, 0x2E, 0x00);
		nvp6324_i2c_write(0, 0x2F, 0x00);
	} else {
		/* Manual VC: measured FS/FE still on VC n, long packets on 0x0E -> only ch0 works */
		nvp6324_i2c_write(0, 0x2E, 0x01);
		nvp6324_i2c_write(0, 0x0E, 0x00);

		/* Manual line byte count: 1920 * 2 */
		nvp6324_i2c_write(0, 0x2F, 0x01);
		for (i = 0; i < 4; i++) {
			nvp6324_i2c_write(0, 0x30 + i * 2, NVP6324_LINE_BYTES & 0xFF);
			nvp6324_i2c_write(0, 0x31 + i * 2, NVP6324_LINE_BYTES >> 8);
		}
	}

	/* No SD frame options */
	nvp6324_i2c_write(0, 0x3E, 0x00);
	nvp6324_i2c_write(0, 0x3F, 0x00);
}

static void nvp6324_arb_disable(void)
{
	nvp_write(0x20, 0x00, 0x00);
}

/* Vendor arb_init(), with a single channel enabled and no downscale */
static void nvp6324_arb_init(unsigned int ch)
{
	nvp6324_arb_disable();

	nvp6324_i2c_write(0, 0x40, 0x01);	/* arbiter SW reset */
	nvp6324_i2c_write(0, 0x0F, 0x00);	/* YUV422 */
	nvp6324_i2c_write(0, 0x0D, mipi_lanes == 4 ? 0x01 : 0x00);	/* ARB_32BIT: 4 lanes */
	nvp6324_i2c_write(0, 0x40, 0x00);

	nvp6324_i2c_write(0, 0x01, 0x00);	/* SCALE_MODE: original */
	/* ARB_EN | MEM_EN; ch 4 = all channels (vendor default) */
	nvp6324_i2c_write(0, 0x00, ch == 4 ? 0xFF : 0x11 << ch);
}

/* Vendor disable_parallel() */
static void nvp6324_disable_parallel(void)
{
	int i;

	for (i = 0; i < 8; i++)
		nvp_write(0x01, 0xC8 + i, 0x00);
}

static int nvp6324_hw_start(struct nvp6324 *nvp)
{
	struct device *dev = &nvp->client->dev;
	unsigned int ch = channel;
	const char *fmt_name[4];
	u8 novid;
	int i;

	if (ch > 4) {
		dev_err(dev, "invalid channel %u (0..3, 4 = all)\n", ch);
		return -EINVAL;
	}

	nvp6324_decoder_init();
	nvp6324_mipi_tx_init();

	/* Bring up all 4 decoders so switching channel only touches the arbiter */
	for (i = 0; i < 4; i++) {
		video_input_init vin = {
			.ch = i,
			.format = nvp6324_ch_fmt(i, &fmt_name[i]),
			.input = SINGLE_ENDED,
			.interface = YUV_422,
		};

		/* Vendor code caches the active bank; we switched it behind its back */
		current_bank_set(0xFF);
		vd_jaguar1_init_set(&vin);
	}

	current_bank_set(0xFF);

	/*
	 * Starting the MIPI TX with the arbiter on channel 1..3 gave ErrSotHS on
	 * all lanes; starting on channel 0 and switching afterwards keeps the
	 * link clean (measured), so do that.
	 */
	if (start_ch0 && ch != 0 && ch != 4) {
		nvp6324_arb_init(0);
		msleep(100);
	}
	nvp6324_arb_init(ch);
	nvp6324_disable_parallel();

	/* Motion detector off: its overlay darkens 120-px blocks of the image */
	for (i = 0; i < 4; i++)
		nvp_write(0x04, 0x00 + i * 7, 0x01);

	/* DATA_OUT_MODE + BGDCOL 8; mode 7 = background colour (test pattern) */
	for (i = 0; i < 4; i++) {
		u8 mode = (test_pattern && (ch == 4 || i == ch)) ? 7 : (data_out_mode & 0xF);

		nvp_write(0x00, 0x1C + i, (mode << 4) | 0x08);
	}

	/* Same register as vendor vd_jaguar1_get_novideo() */
	novid = nvp_read(0x00, 0xA0);
	nvp6324_i2c_write(0, 0xFF, 0x00);

	{
		u32 w, h;

		nvp6324_out_size(&w, &h);
		dev_info(dev, "output %ux%u (follows channel + cam_fmt), MIPI PLL 0x40/0x41 = 0x%02x/0x%02x%s\n",
			 w, h, nvp_read(0x21, 0x40), nvp_read(0x21, 0x41),
			 mipi_pll ? " (mipi_pll)" : "");
	}
	dev_info(dev, "stream on: ch%u, 1080p%u, %s, %s clock, %u lanes @%lld Mbps%s, NOVID=0x%02x ARB=0x%02x\n",
		 ch, ahd_fps == 30 ? 30 : 25, vendor_vc ? "auto VC = ch" : "MANUAL VC (broken for ch 1..3)",
		 cont_clk ? "continuous" : "non-continuous", mipi_lanes,
		 NVP6324_LINK_FREQ * 2 / 1000000,
		 test_pattern ? ", TEST PATTERN" : "",
		 novid, nvp_read(0x20, 0x00));
	dev_info(dev, "standards: Cam1=%s Cam2=%s Cam3=%s Cam4=%s\n",
		 fmt_name[0], fmt_name[1], fmt_name[2], fmt_name[3]);
	nvp6324_i2c_write(0, 0xFF, 0x00);

	return 0;
}

static int nvp6324_s_stream(struct v4l2_subdev *sd, int enable)
{
	struct nvp6324 *nvp = to_nvp6324(sd);
	int ret = 0;

	mutex_lock(&nvp->lock);

	if (nvp->streaming == !!enable)
		goto out;

	if (enable) {
		ret = nvp6324_hw_start(nvp);
		if (ret)
			goto out;
	} else {
		nvp6324_arb_disable();
		nvp6324_i2c_write(0, 0xFF, 0x00);
		dev_info(&nvp->client->dev, "stream off\n");
	}

	nvp->streaming = !!enable;
out:
	mutex_unlock(&nvp->lock);
	return ret;
}

static int nvp6324_g_frame_interval(struct v4l2_subdev *sd,
				    struct v4l2_subdev_frame_interval *fi)
{
	fi->interval.numerator = 1;
	fi->interval.denominator = ahd_fps == 30 ? 30 : 25;
	return 0;
}

static int nvp6324_enum_mbus_code(struct v4l2_subdev *sd,
				  struct v4l2_subdev_pad_config *cfg,
				  struct v4l2_subdev_mbus_code_enum *code)
{
	if (code->index)
		return -EINVAL;

	code->code = MEDIA_BUS_FMT_UYVY8_2X8;
	return 0;
}

static int nvp6324_enum_frame_size(struct v4l2_subdev *sd,
				   struct v4l2_subdev_pad_config *cfg,
				   struct v4l2_subdev_frame_size_enum *fse)
{
	if (fse->index || fse->code != MEDIA_BUS_FMT_UYVY8_2X8)
		return -EINVAL;

	nvp6324_out_size(&fse->max_width, &fse->max_height);
	fse->min_width = fse->max_width;
	fse->min_height = fse->max_height;
	return 0;
}

/*
 * The output format follows channel + cam_fmt (1080p, or 1280x720 for a
 * 720p standard): get and set both return it.
 */
static int nvp6324_get_fmt(struct v4l2_subdev *sd,
			   struct v4l2_subdev_pad_config *cfg,
			   struct v4l2_subdev_format *fmt)
{
	fmt->format = to_nvp6324(sd)->fmt;
	nvp6324_out_size(&fmt->format.width, &fmt->format.height);
	return 0;
}

static const struct v4l2_subdev_video_ops nvp6324_video_ops = {
	.s_stream = nvp6324_s_stream,
	.g_frame_interval = nvp6324_g_frame_interval,
};

static const struct v4l2_subdev_pad_ops nvp6324_pad_ops = {
	.enum_mbus_code = nvp6324_enum_mbus_code,
	.enum_frame_size = nvp6324_enum_frame_size,
	.get_fmt = nvp6324_get_fmt,
	.set_fmt = nvp6324_get_fmt,
};

static const struct v4l2_subdev_ops nvp6324_subdev_ops = {
	.video = &nvp6324_video_ops,
	.pad = &nvp6324_pad_ops,
};

static int nvp6324_power_on(struct nvp6324 *nvp)
{
	int ret;

	ret = clk_prepare_enable(nvp->mclk);
	if (ret)
		return ret;

	if (nvp->reset_gpio) {
		gpiod_set_value_cansleep(nvp->reset_gpio, 1);
		msleep(20);
		gpiod_set_value_cansleep(nvp->reset_gpio, 0);
		msleep(30);
	}

	return 0;
}

static void nvp6324_power_off(struct nvp6324 *nvp)
{
	if (nvp->reset_gpio)
		gpiod_set_value_cansleep(nvp->reset_gpio, 1);
	clk_disable_unprepare(nvp->mclk);
}

static int nvp6324_init_controls(struct nvp6324 *nvp)
{
	struct v4l2_ctrl_handler *hdl = &nvp->ctrls;
	struct v4l2_ctrl *ctrl;

	v4l2_ctrl_handler_init(hdl, 2);

	v4l2_ctrl_new_std(hdl, NULL, V4L2_CID_PIXEL_RATE,
			  NVP6324_PIXEL_RATE, NVP6324_PIXEL_RATE, 1,
			  NVP6324_PIXEL_RATE);

	ctrl = v4l2_ctrl_new_int_menu(hdl, NULL, V4L2_CID_LINK_FREQ,
				      ARRAY_SIZE(nvp6324_link_freqs) - 1, 0,
				      nvp6324_link_freqs);
	if (ctrl)
		ctrl->flags |= V4L2_CTRL_FLAG_READ_ONLY;

	if (hdl->error) {
		int ret = hdl->error;

		v4l2_ctrl_handler_free(hdl);
		return ret;
	}

	nvp->sd.ctrl_handler = hdl;
	return 0;
}

static int nvp6324_probe(struct i2c_client *client)
{
	struct device *dev = &client->dev;
	struct nvp6324 *nvp;
	u8 id, rev;
	int ret;

	nvp = devm_kzalloc(dev, sizeof(*nvp), GFP_KERNEL);
	if (!nvp)
		return -ENOMEM;

	nvp->client = client;
	nvp_client = client;
	mutex_init(&nvp->lock);

	nvp->mclk = devm_clk_get_optional(dev, "mclk");
	if (IS_ERR(nvp->mclk))
		return dev_err_probe(dev, PTR_ERR(nvp->mclk), "mclk\n");

	nvp->reset_gpio = devm_gpiod_get_optional(dev, "reset", GPIOD_OUT_HIGH);
	if (IS_ERR(nvp->reset_gpio))
		return dev_err_probe(dev, PTR_ERR(nvp->reset_gpio), "reset gpio\n");

	ret = nvp6324_power_on(nvp);
	if (ret)
		return ret;

	id = nvp_read(0x00, 0xF4);
	rev = nvp_read(0x00, 0xF5);
	if (id != NVP6324_CHIP_ID) {
		dev_err(dev, "chip id 0x%02x at 0x%02x, expected 0x%02x\n",
			id, client->addr, NVP6324_CHIP_ID);
		ret = -ENODEV;
		goto err_power;
	}

	/* Keep the MIPI output quiet until stream on */
	nvp6324_arb_disable();
	nvp6324_i2c_write(0, 0xFF, 0x00);

	v4l2_i2c_subdev_init(&nvp->sd, client, &nvp6324_subdev_ops);
	nvp->sd.flags |= V4L2_SUBDEV_FL_HAS_DEVNODE;
	nvp->sd.entity.function = MEDIA_ENT_F_ATV_DECODER;
	nvp->pad.flags = MEDIA_PAD_FL_SOURCE;

	nvp->fmt.width = NVP6324_WIDTH;
	nvp->fmt.height = NVP6324_HEIGHT;
	nvp->fmt.code = MEDIA_BUS_FMT_UYVY8_2X8;
	nvp->fmt.field = V4L2_FIELD_NONE;
	nvp->fmt.colorspace = V4L2_COLORSPACE_REC709;

	ret = nvp6324_init_controls(nvp);
	if (ret)
		goto err_power;

	ret = media_entity_pads_init(&nvp->sd.entity, 1, &nvp->pad);
	if (ret)
		goto err_ctrls;

	ret = v4l2_async_register_subdev(&nvp->sd);
	if (ret)
		goto err_entity;

	dev_info(dev, "NVP6324 id 0x%02x rev 0x%02x, 1080p UYVY, %d lanes @ %lld Mbps\n",
		 id, rev, NVP6324_LANES, NVP6324_LINK_FREQ * 2 / 1000000);
	return 0;

err_entity:
	media_entity_cleanup(&nvp->sd.entity);
err_ctrls:
	v4l2_ctrl_handler_free(&nvp->ctrls);
err_power:
	nvp6324_power_off(nvp);
	return ret;
}

static int nvp6324_remove(struct i2c_client *client)
{
	struct v4l2_subdev *sd = i2c_get_clientdata(client);
	struct nvp6324 *nvp = to_nvp6324(sd);

	v4l2_async_unregister_subdev(sd);
	media_entity_cleanup(&sd->entity);
	v4l2_ctrl_handler_free(&nvp->ctrls);
	nvp6324_power_off(nvp);
	mutex_destroy(&nvp->lock);
	return 0;
}

static const struct of_device_id nvp6324_of_match[] = {
	{ .compatible = "nextchip,nvp6324" },
	{ }
};
MODULE_DEVICE_TABLE(of, nvp6324_of_match);

static struct i2c_driver nvp6324_driver = {
	.driver = {
		.name = "nvp6324",
		.of_match_table = nvp6324_of_match,
	},
	.probe_new = nvp6324_probe,
	.remove = nvp6324_remove,
};
module_i2c_driver(nvp6324_driver);

MODULE_DESCRIPTION("Nextchip NVP6324 AHD to MIPI CSI-2 decoder");
MODULE_LICENSE("GPL v2");
