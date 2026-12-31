/*
 * lcd-dashboard - draw an Android-style status dashboard on the ST7735R SPI LCD.
 *
 * Reads two plain key=value files produced by /usr/sbin/lcd-dashboard-collect:
 *   /var/run/lcd-dashboard/view   slot->source mapping, theme colours
 *   /var/run/lcd-dashboard/state  current values for every source
 * and paints /dev/fb0 (128x128 or larger, 32bpp XRGB8888 or 16bpp
 * RGB565) directly.  No libc font or graphics library is used: two embedded
 * anti-aliased bitmap font sizes (generated from Noto Sans) and a few rect
 * icons are below.  After drawing,
 * FBIOPAN_DISPLAY flushes the deferred-IO pages to the panel.
 *
 * This program never touches the backlight - that is owned by lcd-control.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <time.h>
#include <linux/fb.h>

#include "lcd-dashboard-font.h"
#include "lcd-dashboard-icons.h"

#define RUN_DIR   "/var/run/lcd-dashboard"
#define VIEW_FILE RUN_DIR "/view"
#define STATE_FILE RUN_DIR "/state"
#define NOTIFY_FILE RUN_DIR "/notify"
#define READER_FILE RUN_DIR "/reader"

#define FB_PATH   "/dev/fb0"
#define W         128
#define H         128

/* ---- framebuffer -------------------------------------------------------- */

static uint8_t *fb;
static int fb_fd;
static struct fb_var_screeninfo vinfo;
static struct fb_fix_screeninfo finfo;

/* Display orientation, in degrees clockwise.  Set from the UCI "rotation"
 * option via the collector's view file.  The renderer always draws in a
 * logical 128x128 landscape frame; pixel() maps that onto the panel. */
static int rotation;

/* Panel colour order.  "bgr" is the default and swaps red and blue, which is
 * what the BGR-wired ST7735S modules need; "rgb" passes the colour through
 * unchanged (the JZ08C V50's okaya,rh128128t).  Set from the UCI
 * "colour_order" option via the collector's view file. */
static int colour_order_rgb;

static int fb_open(void)
{
	fb_fd = open(FB_PATH, O_RDWR);
	if (fb_fd < 0)
		return -1;
	if (ioctl(fb_fd, FBIOGET_VSCREENINFO, &vinfo) < 0 ||
	    ioctl(fb_fd, FBIOGET_FSCREENINFO, &finfo) < 0) {
		close(fb_fd);
		return -1;
	}
	/* This dashboard is written for 128x128-or-larger panels.  The
	 * tinydrm st7735r fbdev is 32bpp, while panel-mipi-dbi's default
	 * RGB565 client is 16bpp; support both. */
	if (vinfo.xres < W || vinfo.yres < H ||
	    (vinfo.bits_per_pixel != 32 && vinfo.bits_per_pixel != 16)) {
		close(fb_fd);
		return -1;
	}
	fb = mmap(NULL, finfo.smem_len, PROT_READ | PROT_WRITE, MAP_SHARED, fb_fd, 0);
	if (fb == MAP_FAILED) {
		close(fb_fd);
		return -1;
	}
	return 0;
}

static void fb_close(void)
{
	if (fb && fb != MAP_FAILED)
		munmap(fb, finfo.smem_len);
	if (fb_fd >= 0)
		close(fb_fd);
}

/* These ST7735R panels are usually wired BGR, so a value written as
 * 0x00RRGGBB appears with red and blue exchanged on the panel (green is the
 * middle byte and is unaffected -- this is exactly the reporter's symptom in
 * issue #77).  Every colour in this file is authored as RRGGBB: UCI values via
 * parse_colour(), the tile colours, and derived dim shades of top_bg.  Convert
 * here, at the single point all pixels pass through, so all of them are fixed.
 * Genuinely RGB-wired panels (JZ08C V50, MF800B-LCD and MF601STC_V02) set
 * colour_order=rgb via their board profile and the value is written through
 * unchanged.
 */
static inline uint32_t rgb_to_panel(uint32_t c)
{
	if (colour_order_rgb)
		return c;
	return ((c & 0x0000ffu) << 16) | (c & 0x00ff00u) | ((c & 0xff0000u) >> 16);
}

/* Force the panel to update by writing the framebuffer content back.
 * The panel-mipi-dbi driver tracks write() as a dirty page update and
 * pushes the updated pixels to the SPI panel. This is the working
 * combination for MF601STC-V02 (E17). */
static void fb_flush_panel(void)
{
	/* Write the current framebuffer content back to itself to mark it dirty.
	 * The panel-mipi-dbi driver's write() handler triggers a full update. */
	static char *buf = NULL;
	static size_t size = 0;
	ssize_t n;

	if (fb_fd < 0)
		return;

	/* Allocate buffer on first call if not already done */
	if (buf == NULL && finfo.smem_len > 0) {
		size = finfo.smem_len;
		buf = malloc(size);
		if (buf == NULL)
			return;
	}

	if (buf == NULL || size == 0)
		return;

	/* Read current framebuffer content */
	if (lseek(fb_fd, 0, SEEK_SET) < 0)
		return;
	n = read(fb_fd, buf, size);
	if (n != (ssize_t)size)
		return;

	/* Write it back to trigger a dirty page update */
	if (lseek(fb_fd, 0, SEEK_SET) < 0)
		return;
	write(fb_fd, buf, size);
}

static inline void pixel(int x, int y, uint32_t c)
{
	int px, py;
	uint32_t col;

	if (x < 0 || y < 0 || x >= W || y >= H)
		return;

	/* Map the logical 128x128 frame onto the panel at the chosen angle. */
	switch (rotation) {
	case 90:			/* quarter turn clockwise */
		px = H - 1 - y;
		py = x;
		break;
	case 180:
		px = W - 1 - x;
		py = H - 1 - y;
		break;
	case 270:			/* quarter turn counter-clockwise */
		px = y;
		py = W - 1 - x;
		break;
	default:			/* 0, or any unrecognised value */
		px = x;
		py = y;
		break;
	}

	col = rgb_to_panel(c);
	if (vinfo.bits_per_pixel == 16) {
		/* Convert 0xRRGGBB to RGB565: R=5 bits, G=6 bits, B=5 bits */
		uint8_t r = (col >> 16) & 0xff;
		uint8_t g = (col >> 8) & 0xff;
		uint8_t b = col & 0xff;
		uint16_t c565 = ((r >> 3) << 11) |   /* R5: bits 15-11 */
				((g >> 2) << 5) |   /* G6: bits 10-5 */
				((b >> 3));         /* B5: bits 4-0 */
		((uint16_t *)(fb + (size_t)py * finfo.line_length))[px] = c565;
	} else {
		((uint32_t *)(fb + (size_t)py * finfo.line_length))[px] = col;
	}
}

/* Blend one anti-aliased glyph sample (a = 0..15 coverage) over the pixel
 * already in the framebuffer.  The existing value is in panel colour order, so
 * read it back, blend channel-wise (5/6/5 for RGB565, 8-bit for XRGB8888),
 * and write it in place. */
static inline void pixel_alpha(int x, int y, uint32_t c, uint8_t a)
{
	int px, py;
	uint32_t col;

	if (x < 0 || y < 0 || x >= W || y >= H || a == 0)
		return;
	if (a >= 15) {
		pixel(x, y, c);
		return;
	}

	switch (rotation) {
	case 90:
		px = H - 1 - y;
		py = x;
		break;
	case 180:
		px = W - 1 - x;
		py = H - 1 - y;
		break;
	case 270:
		px = y;
		py = W - 1 - x;
		break;
	default:
		px = x;
		py = y;
		break;
	}

	col = rgb_to_panel(c);
	if (vinfo.bits_per_pixel == 16) {
		uint16_t *p = (uint16_t *)(fb + (size_t)py * finfo.line_length) + px;
		uint16_t old = *p;
		unsigned or_ = (old >> 11) & 31;
		unsigned og = (old >> 5) & 63;
		unsigned ob = old & 31;
		unsigned nr = ((col >> 16) & 0xff) >> 3;
		unsigned ng = ((col >> 8) & 0xff) >> 2;
		unsigned nb = (col & 0xff) >> 3;
		unsigned rr = (or_ * (15 - a) + nr * a + 7) / 15;
		unsigned rg = (og * (15 - a) + ng * a + 7) / 15;
		unsigned rb = (ob * (15 - a) + nb * a + 7) / 15;

		*p = (uint16_t)((rr << 11) | (rg << 5) | rb);
	} else {
		uint32_t *p = (uint32_t *)(fb + (size_t)py * finfo.line_length) + px;
		uint32_t old = *p;
		unsigned rr = (((old >> 16) & 0xff) * (15 - a) +
			       ((col >> 16) & 0xff) * a + 7) / 15;
		unsigned rg = (((old >> 8) & 0xff) * (15 - a) +
			       ((col >> 8) & 0xff) * a + 7) / 15;
		unsigned rb = ((old & 0xff) * (15 - a) +
			       (col & 0xff) * a + 7) / 15;

		*p = (rr << 16) | (rg << 8) | rb;
	}
}

static void rect(int x, int y, int w, int h, uint32_t c)
{
	int i, j;
	for (j = y; j < y + h; j++)
		for (i = x; i < x + w; i++)
			pixel(i, j, c);
}

static void hline(int x, int y, int w, uint32_t c)
{
	rect(x, y, w, 1, c);
}

/* ---- anti-aliased font -------------------------------------------------- */

static uint32_t next_utf8(const char **p)
{
	const unsigned char *s = (const unsigned char *)*p;
	uint32_t cp;
	if (!*s)
		return 0;
	if (s[0] < 0x80) {
		*p += 1;
		return s[0];
	}
	if ((s[0] & 0xE0) == 0xC0 && (s[1] & 0xC0) == 0x80) {
		cp = ((uint32_t)(s[0] & 0x1F) << 6) | (s[1] & 0x3F);
		*p += 2;
		return cp;
	}
	if ((s[0] & 0xF0) == 0xE0 && (s[1] & 0xC0) == 0x80 && (s[2] & 0xC0) == 0x80) {
		*p += 3;
		return ' ';
	}
	if ((s[0] & 0xF8) == 0xF0 && (s[1] & 0xC0) == 0x80 &&
	    (s[2] & 0xC0) == 0x80 && (s[3] & 0xC0) == 0x80) {
		*p += 4;
		return ' ';
	}
	*p += 1;
	return ' ';
}

static const struct lcd_glyph *font_glyph(const struct lcd_font *f, uint32_t cp)
{
	if (cp >= 0x20 && cp <= 0x7e)
		return &f->ascii[cp - 0x20];
	if (cp >= 0x410 && cp <= 0x44f)
		return &f->cyr[cp - 0x410];
	if (cp == 0x401)
		return &f->cyr[64];
	if (cp == 0x451)
		return &f->cyr[65];
	return &f->ascii[0];
}

static const struct lcd_font *font_for_scale(int scale)
{
	if (scale >= 3)
		return &lcd_font_tile;
	if (scale >= 2)
		return &lcd_font_large;
	return &lcd_font_small;
}

static int text_width(const char *s, int scale)
{
	const struct lcd_font *f = font_for_scale(scale);
	int w = 0;

	while (*s) {
		uint32_t cp = next_utf8(&s);
		w += font_glyph(f, cp)->advance;
	}
	return w ? w - 1 : 0;
}

static int draw_text(int x, int y, const char *s, int scale, uint32_t c)
{
	const struct lcd_font *f = font_for_scale(scale);
	int cx = x;

	while (*s) {
		uint32_t cp = next_utf8(&s);
		const struct lcd_glyph *g = font_glyph(f, cp);
		const uint8_t *src = f->bitmap + g->offset;
		int row, col;

		for (row = 0; row < g->height; row++) {
			const uint8_t *line = src + row * g->rowbytes;
			for (col = 0; col < g->width; col++) {
				uint8_t a = (col & 1) ? (line[col / 2] & 0x0f)
						      : (line[col / 2] >> 4);
				if (a)
					pixel_alpha(cx + g->left + col,
						    y + g->top + row, c, a);
			}
		}
		cx += g->advance;
	}
	return cx;
}

static void draw_text_centred(int x, int y, int w, const char *s, int scale, uint32_t c)
{
	int tw = text_width(s, scale);
	int n = 0, over, slots;

	if (tw > w && scale > 1) {
		const char *p = s;
		const struct lcd_font *f = font_for_scale(scale);

		while (*p) {
			next_utf8(&p);
			n++;
		}
		over = tw - w;
		slots = n - 1;
		/* Condense by up to one pixel per inter-glyph gap before
		 * dropping the whole line to the small fallback font.  A long
		 * SSID such as SSID:mf601-router is only one pixel too wide;
		 * shrinking it whole makes the panel look noticeably softer. */
		if (slots > 0 && over <= slots) {
			const char *q = s;
			int cx = x, i = 0, reduced = 0;

			while (*q) {
				uint32_t cp = next_utf8(&q);
				const struct lcd_glyph *g = font_glyph(f, cp);
				const uint8_t *src = f->bitmap + g->offset;
				int row, col;

				for (row = 0; row < g->height; row++) {
					const uint8_t *line = src + row * g->rowbytes;
					for (col = 0; col < g->width; col++) {
						uint8_t a = (col & 1) ?
							(line[col / 2] & 0x0f) :
							(line[col / 2] >> 4);
						if (a)
							pixel_alpha(cx + g->left + col,
								    y + g->top + row,
								    c, a);
					}
				}
				cx += g->advance;
				if (i < slots) {
					int target = ((i + 1) * over) / slots;
					cx -= target - reduced;
					reduced = target;
				}
				i++;
			}
			return;
		}
		scale = 1;
		tw = text_width(s, scale);
	} else if (tw > w) {
		scale = 1;
		tw = text_width(s, scale);
	}
	draw_text(x + (w - tw) / 2, y, s, scale, c);
}

/* Draw whole leading characters that fit within max_width pixels. */
static void draw_text_fitted(int x, int y, const char *s, int scale,
			     uint32_t c, int max_width)
{
	const struct lcd_font *f = font_for_scale(scale);
	int cx = x;

	while (*s) {
		uint32_t cp = next_utf8(&s);
		const struct lcd_glyph *g = font_glyph(f, cp);
		const uint8_t *src = f->bitmap + g->offset;
		int row, col;

		if (cx + g->left + g->width > x + max_width)
			break;
		for (row = 0; row < g->height; row++) {
			const uint8_t *line = src + row * g->rowbytes;
			for (col = 0; col < g->width; col++) {
				uint8_t a = (col & 1) ? (line[col / 2] & 0x0f)
						      : (line[col / 2] >> 4);
				if (a)
					pixel_alpha(cx + g->left + col,
						    y + g->top + row, c, a);
			}
		}
		cx += g->advance;
	}
}

/* ---- key=value parsing -------------------------------------------------- */

#define KV_VAL_MAX 256

struct kv {
	char key[32];
	char val[KV_VAL_MAX];
};

static int load_kv(const char *path, struct kv *out, int max)
{
	static char buf[16384];
	int fd, n, count = 0;
	size_t len = 0;
	char *p, *end;

	fd = open(path, O_RDONLY);
	if (fd < 0)
		return 0;
	while ((n = read(fd, buf + len, sizeof(buf) - 1 - len)) > 0)
		len += n;
	close(fd);
	buf[len] = 0;

	p = buf;
	while (p && *p && count < max) {
		char *eol = strchr(p, '\n');
		char *eq;
		end = eol ? eol : p + strlen(p);
		*end = 0;
		if (*p && *p != '#') {
			eq = strchr(p, '=');
			if (eq) {
				size_t kl = (size_t)(eq - p);
				if (kl >= sizeof(out[count].key))
					kl = sizeof(out[count].key) - 1;
				memcpy(out[count].key, p, kl);
				out[count].key[kl] = 0;
				strncpy(out[count].val, eq + 1, sizeof(out[count].val) - 1);
				out[count].val[sizeof(out[count].val) - 1] = 0;
				count++;
			}
		}
		p = eol ? eol + 1 : NULL;
	}
	return count;
}

static const char *kv_get(struct kv *kv, int n, const char *key, const char *def)
{
	int i;
	for (i = 0; i < n; i++)
		if (!strcmp(kv[i].key, key))
			return kv[i].val;
	return def;
}

static uint32_t parse_colour(const char *s, uint32_t def)
{
	uint32_t r, g, b;
	if (!s)
		return def;
	if (*s == '#')
		s++;
	if (strlen(s) != 6 || sscanf(s, "%2x%2x%2x", &r, &g, &b) != 3)
		return def;
	return ((r & 0xff) << 16) | ((g & 0xff) << 8) | (b & 0xff);
}

/* ---- icons -------------------------------------------------------------- */

static void blit_icon(int x, int y, const struct lcd_icon *m, uint32_t c)
{
	const uint8_t *src = lcd_icon_bitmap + m->offset;
	int row, col;

	for (row = 0; row < m->height; row++) {
		const uint8_t *line = src + row * m->rowbytes;
		for (col = 0; col < m->width; col++) {
			uint8_t a = (col & 1) ? (line[col / 2] & 0x0f)
					      : (line[col / 2] >> 4);
			if (a)
				pixel_alpha(x + col, y + row, c, a);
		}
	}
}

static const struct lcd_icon *const signal_bars[4] = {
	&ico_signal_5, &ico_signal_9, &ico_signal_13, &ico_signal_17,
};

static void icon_signal(int x, int y, int level, uint32_t on, uint32_t off)
{
	static const int heights[] = {5, 9, 13, 17};
	int b;

	for (b = 0; b < 4; b++) {
		uint32_t c = (level >= b + 1) ? on : off;

		blit_icon(x + b * 7, y + 17 - heights[b], signal_bars[b], c);
	}
}

static void icon_sim(int x, int y, uint32_t c)
{
	blit_icon(x, y, &ico_sim_classic, c);
}

static void icon_sim_card(int x, int y, uint32_t c, int present, uint32_t bg)
{
	uint32_t g = present ? c : 0x7a7a7au;

	(void)bg;
	blit_icon(x, y, &ico_sim_modern, g);
	if (!present)
		blit_icon(x, y, &ico_slash, c);
}

static void icon_wifi(int x, int y, uint32_t c)
{
	blit_icon(x - 5, y, &ico_wifi, c);
}

static void icon_wifi_clients(int x, int y, uint32_t c, int connected, int error)
{
	const struct lcd_icon *m;

	if (error)
		m = &ico_wifi_devices_error;
	else if (connected)
		m = &ico_wifi_devices_connected;
	else
		m = &ico_wifi_devices_idle;
	blit_icon(x, y, m, c);
}

#define BATT_W 24
#define BATT_H 20

/* Large 24x20 battery body + 2x10 terminal.  The empty part is white and the
 * charged part is green, filled from the bottom in proportion to pct (20 rows
 * makes 5% exactly one row and 95% exactly nineteen rows).  While charging a
 * yellow lightning bolt with a mid_bg halo sits over the cell. */
static void icon_battery(int x, int y, int pct, int charging,
			 uint32_t fill_c, uint32_t empty_c,
			 uint32_t bolt_c, uint32_t bg)
{
	int h, i;

	if (pct < 0)
		pct = 0;
	if (pct > 100)
		pct = 100;
	rect(x, y, BATT_W, BATT_H, empty_c);
	rect(x + BATT_W, y + 5, 2, 10, empty_c);
	h = (pct * BATT_H + 50) / 100;
	if (pct > 0 && h < 1)
		h = 1;
	if (h > BATT_H)
		h = BATT_H;
	if (h > 0)
		rect(x, y + BATT_H - h, BATT_W, h, fill_c);
	/* One-pixel rounded corners on the body. */
	pixel(x, y, bg);
	pixel(x + BATT_W - 1, y, bg);
	pixel(x, y + BATT_H - 1, bg);
	pixel(x + BATT_W - 1, y + BATT_H - 1, bg);
	if (charging) {
		static const int ox[8] = { -1, 0, 1, -1, 1, -1, 0, 1 };
		static const int oy[8] = { -1, -1, -1, 0, 0, 1, 1, 1 };

		for (i = 0; i < 8; i++)
			blit_icon(x + 7 + ox[i], y + 4 + oy[i], &ico_bolt, bg);
		blit_icon(x + 7, y + 4, &ico_bolt, bolt_c);
	}
}

static void icon_thermometer(int x, int y, uint32_t c)
{
	blit_icon(x, y, &ico_temp, c);
}

static void icon_arrow(int x, int y, int up, int active, uint32_t c)
{
	const struct lcd_icon *m;

	if (active)
		m = up ? &ico_arrow_up_thick : &ico_arrow_down_thick;
	else
		m = up ? &ico_arrow_up_thin : &ico_arrow_down_thin;
	blit_icon(x, y, m, c);
}

static void icon_sms(int x, int y, uint32_t c)
{
	blit_icon(x, y, &ico_sms, c);
}

static void icon_sms_modern(int x, int y, int alert, uint32_t c)
{
	if (alert)
		blit_icon(x + 4, y - 7, &ico_down_arrow, c);
	blit_icon(x, y - 3, &ico_sms, c);
}

static void icon_phone(int x, int y, uint32_t c)
{
	blit_icon(x + 1, y, &ico_phone_classic, c);
}

static void icon_phone_modern(int x, int y, int alert, uint32_t c)
{
	if (alert)
		blit_icon(x + 4, y - 7, &ico_down_arrow, c);
	blit_icon(x, y, &ico_phone_modern, c);
}

/* Padlock for the VPN tile: shackle above, body below, keyhole knocked out. */
static void icon_vpn(int x, int y, uint32_t c)
{
	blit_icon(x, y, &ico_vpn_lock, c);
}

static void icon_vpn_shield(int x, int y, uint32_t c, uint32_t bg)
{
	(void)bg;
	blit_icon(x, y, &ico_vpn_shield, c);
}

/* Pick the plate colour with the better contrast against the configured
 * top band: white on dark bands, black on bright bands. The squared-channel
 * luminance gives at least about 4:1 band contrast across the 8-bit RGB cube,
 * and the opposite text colour keeps 21:1 on the plate. */
static int alert_plate_dark(uint32_t band)
{
	int r = (band >> 16) & 0xff;
	int g = (band >> 8) & 0xff;
	int b = band & 0xff;
	int y = 2126 * r * r + 7152 * g * g + 722 * b * b;

	return y >= 116394750;
}

/* Top-band alert plate: 2x text on a high-contrast plate, square for SMS and
 * chamfered for a call. The widths follow the text so the plate clears the
 * signal bars. */
static void draw_alert_badge(int kind, const char *text, uint32_t band,
			     int compact)
{
	int dark = alert_plate_dark(band);
	uint32_t bg = dark ? 0x000000u : 0xffffffu;
	uint32_t fg = dark ? 0xffffffu : 0x000000u;
	int tw = text_width(text, 2);
	int bw = tw + 4;
	int bh = compact ? 13 : 16;
	int ty = compact ? 1 : 3;
	int x = W - 1 - bw;
	int i;

	if (kind == 2) {
		for (i = 0; i < bh; i++) {
			int edge = i < bh / 2 ? i : bh - 1 - i;
			int inset = 3 - edge;

			if (inset < 0)
				inset = 0;
			hline(x + inset, i, bw - 2 * inset, bg);
		}
	} else {
		rect(x, 0, bw, bh, bg);
	}
	draw_text(x + 2, ty, text, 2, fg);
}


static int atoi_safe(const char *s, int def);

/* Full-screen SMS / missed-call reader page, prepared by lcd-reader.
 * The reader file carries title, header, up to eight body lines and a
 * footer hint; when it exists it takes precedence over the dashboard and
 * the transient notification overlay. */
static void draw_reader(struct kv *rd, int nrd, uint32_t top_bg, uint32_t top_fg,
			uint32_t mid_bg, uint32_t bot_bg, uint32_t bot_fg)
{
	static const char *keys[8] = {
		"line1", "line2", "line3", "line4",
		"line5", "line6", "line7", "line8"
	};
	const char *title = kv_get(rd, nrd, "title", "INBOX");
	const char *header = kv_get(rd, nrd, "header", "");
	const char *footer = kv_get(rd, nrd, "footer", "");
	const char *hint1 = kv_get(rd, nrd, "hint1", "");
	const char *hint2 = kv_get(rd, nrd, "hint2", "");
	int sel = atoi_safe(kv_get(rd, nrd, "select", "0"), 0);
	int i;
	char buf[KV_VAL_MAX];

	rect(0, 0, W, H, mid_bg);
	rect(0, 0, W, 28, top_bg);
	draw_text_centred(0, 0, W, title, 2, top_fg);
	if (*header)
		draw_text_centred(0, 18, W, header, 3, top_fg);
	for (i = 0; i < 8; i++) {
		const char *line = kv_get(rd, nrd, keys[i], "");
		int y = 30 + i * 9;

		if (!*line)
			continue;
		/* "=" inside a message body survives key=value parsing. */
		snprintf(buf, sizeof(buf), "%s", line);
		if (sel == i + 1) {
			rect(2, y - 1, W - 4, 9, bot_bg);
			draw_text_centred(0, y, W, buf, 3, bot_fg);
		} else {
			draw_text_centred(0, y, W, buf, 3, top_fg);
		}
	}
	rect(0, 106, W, 22, bot_bg);
	if (*hint1 || *hint2) {
		/* Two-line context legend: what single and double tap do now. */
		if (*hint1)
			draw_text_centred(0, 107, W, hint1, 3, bot_fg);
		if (*hint2)
			draw_text_centred(0, 117, W, hint2, 3, bot_fg);
	} else {
		draw_text_centred(0, 114, W, footer, 3, bot_fg);
	}
}

/* One-shot boot splash.  The dashboard daemon repaints the same framebuffer
 * when it starts (S96), so no handshake or state file is needed. */
static void draw_logo(int lang_ru)
{
	rect(0, 0, W, H, 0x101010);
	rect(0, 0, W, 32, 0x3fb34f);
	draw_text_centred(0, 8, W, "OpenWrt", 2, 0xffffff);
	draw_text_centred(0, 52, W, lang_ru ? "загрузка" : "booting", 2, 0xffffff);
	rect(16, 80, 96, 8, 0x1e6fe0);
	rect(16, 98, 96, 1, 0x3fb34f);
}

/* One-shot shutdown/reboot message (called from lcd-dashboard.init's
 * stop_service()).  Paints over the dashboard, then the caller unbinds
 * fbcon from tty0 so the kernel's shutdown messages take the panel. */
static void draw_msg(const char *text)
{
	/* Scale 2 fits 10 chars on a 128 px panel (6 px/char); the English
	 * fallback words are shorter than "shutting down", so shrink to 1
	 * when the text would overflow. */
	int scale = 2;
	rect(0, 0, W, H, 0x101010);
	rect(0, 0, W, 32, 0x3fb34f);
	draw_text_centred(0, 8, W, "OpenWrt", 2, 0xffffff);
	if (text_width(text, 2) > W - 4)
		scale = 1;
	draw_text_centred(0, 52, W, text, scale, 0xffffff);
	rect(16, 80, 96, 8, 0x1e6fe0);
	rect(16, 98, 96, 1, 0x3fb34f);
}

/* ---- render ------------------------------------------------------------- */

static int atoi_safe(const char *s, int def)
{
	char *end;
	long v;
	if (!s || !*s)
		return def;
	errno = 0;
	v = strtol(s, &end, 10);
	if (errno || *end)
		return def;
	return (int)v;
}

static void format_speed(int bps, char *out, size_t outlen)
{
	if (bps < 0)
		bps = 0;
	if (bps < 1000) {
		snprintf(out, outlen, "%dB/s", bps);
	} else if (bps < 99950) {
		if (bps < 10000) {
			int k10 = (bps + 50) / 100;
			snprintf(out, outlen, "%d.%dK/s", k10 / 10, k10 % 10);
		} else {
			snprintf(out, outlen, "%dK/s", (bps + 500) / 1000);
		}
	} else if (bps < 999500) {
		snprintf(out, outlen, "%dK/s", (bps + 500) / 1000);
	} else if (bps < 9950000) {
		int m10 = (bps + 50000) / 100000;
		snprintf(out, outlen, "%d.%dM/s", m10 / 10, m10 % 10);
	} else {
		int mb = (bps + 500000) / 1000000;
		if (mb > 999)
			mb = 999;
		snprintf(out, outlen, "%dM/s", mb);
	}
}

static int select_page(const char *list, int enable, int interval,
		       int zone_count, const char **slot, char *buf, size_t buflen)
{
	const char *p;
	char *start, *s, *comma, *semi;
	int pages = 1, idx = 0, page = 0, z = 0;
	size_t len;

	if (!enable || !list || !*list || interval < 1 || zone_count < 1)
		return 0;
	len = strlen(list);
	if (len >= buflen)
		return 0;
	memcpy(buf, list, len + 1);
	for (p = list; *p; p++)
		if (*p == ';')
			pages++;
	idx = (int)(time(NULL) / interval) % pages;

	start = buf;
	while (page < idx) {
		semi = strchr(start, ';');
		if (!semi)
			return 0;
		start = semi + 1;
		page++;
	}
	semi = strchr(start, ';');
	if (semi)
		*semi = '\0';

	s = start;
	while (z < zone_count && s && *s) {
		comma = strchr(s, ',');
		if (comma) {
			*comma = '\0';
			slot[z] = s;
			s = comma + 1;
		} else {
			slot[z] = s;
			s = NULL;
		}
		z++;
	}
	for (; z < zone_count; z++)
		slot[z] = "none";
	return z;
}

int main(int argc, char **argv)
{
	struct kv view[64], state[128], reader[32];
	int nv, ns, nreader;
	const char *v;
	uint32_t top_bg, top_fg, mid_bg, bot_bg, bot_fg;
	uint32_t tile_on, tile_off, tile_warn, pop_bg, pop_fg;
	const char *slot[8];
	char tile_rot[KV_VAL_MAX], bot_rot[KV_VAL_MAX];
	char alert_text[16] = "";
	int i, lang_ru = 0, modern_icons, alert_kind = 0;
	int left_scale = 2, left_max_width = 0;
	int compact, layout_status, top_h, mid_y, mid_h, bot_y, bot_h;
	int top_text_y, label_y, icon_shift, bot_line1, bot_line2;

	/* Board gate: the renderer is harmless if fb0 is missing or not ours. */
	if (fb_open() < 0)
		return 0;

	/* --logo <rotation> [lang] [order] is the one-shot early-boot splash. */
	if (argc > 1 && !strcmp(argv[1], "--logo")) {
		rotation = atoi_safe(argc > 2 ? argv[2] : "0", 0);
		switch (rotation) {
		case 0: case 90: case 180: case 270: break;
		default: rotation = 0;
		}
		lang_ru = (argc > 3 && !strcmp(argv[3], "ru"));
		colour_order_rgb = (argc > 4 && !strcmp(argv[4], "rgb"));
		draw_logo(lang_ru);
		fb_flush_panel();
		fb_close();
		return 0;
	}

	/* --msg <text> [lang] is the one-shot shutdown/reboot message. */
	if (argc > 1 && !strcmp(argv[1], "--msg")) {
		draw_msg(argc > 2 ? argv[2] : "rebooting");
		fb_flush_panel();
		fb_close();
		return 0;
	}

	nv = load_kv(VIEW_FILE, view, 64);
	ns = load_kv(STATE_FILE, state, 128);
	nreader = load_kv(READER_FILE, reader, 32);

#define V(k, d) kv_get(view, nv, (k), (d))
#define S(k, d) kv_get(state, ns, (k), (d))

	lang_ru = !strcmp(V("lang", "en"), "ru");

	/* Panel orientation.  Anything outside the four legal angles falls back
	 * to landscape so a bad UCI value can never rotate the dashboard away. */
	rotation = atoi_safe(V("rotation", "0"), 0);
	switch (rotation) {
	case 0:
	case 90:
	case 180:
	case 270:
		break;
	default:
		rotation = 0;
	}

	/* Colour order: "bgr" (the default) swaps red and blue, "rgb" does not. */
	colour_order_rgb = !strcmp(V("colour_order", "bgr"), "rgb");

	/* Compact layout fits the whole dashboard in the top 104 rows, for
	 * housings whose bezel covers the bottom ~24 px of the panel.
	 * layout=status keeps those three bands and uses the remaining 24
	 * rows for a VPN/call/SMS summary strip on fully visible panels. */
	layout_status = !strcmp(V("layout", "standard"), "status");
	compact = layout_status ||
	          !strcmp(V("layout", "standard"), "compact");
	top_h = compact ? 28 : 32;
	mid_y = compact ? 28 : 32;
	mid_h = compact ? 39 : 48;
	bot_y = compact ? 67 : 80;
	bot_h = compact ? 37 : 48;
	top_text_y = compact ? 7 : 12;
	label_y = compact ? 58 : 63;
	icon_shift = compact ? -5 : 0;
	bot_line1 = compact ? 71 : 92;
	bot_line2 = compact ? 87 : 112;

	top_bg   = parse_colour(V("color_top_bg",   "#3fb34f"), 0x3fb34f);
	top_fg   = parse_colour(V("color_top_fg",   "#ffffff"), 0xffffff);
	mid_bg   = parse_colour(V("color_mid_bg",   "#101010"), 0x101010);
	bot_bg   = parse_colour(V("color_bottom_bg","#1e6fe0"), 0x1e6fe0);
	bot_fg   = parse_colour(V("color_bottom_fg","#ffffff"), 0xffffff);
	tile_on  = parse_colour(V("color_tile_on",  "#3fb34f"), 0x3fb34f);
	tile_off = parse_colour(V("color_tile_off", "#ff5252"), 0xff5252);
	tile_warn = parse_colour(V("color_tile_warn", "#f9a825"), 0xf9a825);
	pop_bg   = parse_colour(V("color_popup_bg", "#b71c1c"), 0xb71c1c);
	pop_fg   = parse_colour(V("color_popup_fg", "#ffffff"), 0xffffff);

	/* The SMS / missed-call reader owns the panel while active. */
	if (nreader > 0 && *kv_get(reader, nreader, "title", "")) {
		draw_reader(reader, nreader, top_bg, top_fg, mid_bg, bot_bg, bot_fg);
		fb_flush_panel();
		fb_close();
		return 0;
	}

	slot[0] = V("top_left",  "signal");
	slot[1] = V("top_right", "operator");
	slot[2] = V("tile1", "sim");
	slot[3] = V("tile2", "wifi");
	slot[4] = V("tile3", "traffic");
	slot[5] = V("tile4", "battery");
	slot[6] = V("bottom1", "ssid");
	slot[7] = V("bottom2", "key");

	/* Optional rotating pages.  Disabled, empty or oversized lists leave
	 * the fixed tile1..4 / bottom1..2 configuration unchanged. */
	select_page(V("tile_pages", ""),
	            !strcmp(V("tile_rotate", "0"), "1"),
	            atoi_safe(V("rotate_interval", "10"), 10),
	            4, slot + 2, tile_rot, sizeof(tile_rot));
	select_page(V("bottom_pages", ""),
	            !strcmp(V("bottom_rotate", "0"), "1"),
	            atoi_safe(V("rotate_interval", "10"), 10),
	            2, slot + 6, bot_rot, sizeof(bot_rot));

	/* Hidden-alert plate state, decided before the top band draws so the
	 * operator line can move below it.  Only unread SMS and live calls
	 * raise alerts. */
	{
		int sms_n = atoi_safe(S("sms_unread", "-1"), -1);
		int ring = atoi_safe(S("call_active", "0"), 0);
		int missed_n = atoi_safe(S("missed_calls", "0"), 0);
		int sms_shown = 0, call_shown = 0, bi;

		for (bi = 2; bi < 6; bi++) {
			if (!strcmp(slot[bi], "sms"))
				sms_shown = 1;
			if (!strcmp(slot[bi], "missed"))
				call_shown = 1;
		}
		if (ring && !call_shown) {
			alert_kind = 2;
			snprintf(alert_text, sizeof(alert_text), "%s",
				 lang_ru ? "ВЫЗОВ" : "CALL");
		} else if (sms_n > 0 && !sms_shown && !layout_status) {
			alert_kind = 1;
			if (sms_n > 99)
				snprintf(alert_text, sizeof(alert_text), "%s 99+",
					 lang_ru ? "СМС" : "SMS");
			else
				snprintf(alert_text, sizeof(alert_text), "%s %d",
					 lang_ru ? "СМС" : "SMS", sms_n);
		} else if (missed_n > 0 && !call_shown) {
			alert_kind = 2;
			if (missed_n > 99)
				snprintf(alert_text, sizeof(alert_text), "%s 99+",
					 lang_ru ? "ПРОП" : "MISS");
			else
				snprintf(alert_text, sizeof(alert_text), "%s %d",
					 lang_ru ? "ПРОП" : "MISS", missed_n);
		}
		if (alert_kind && strcmp(slot[0], "none") &&
		    strcmp(slot[0], "signal")) {
			int bx = W - 1 - (text_width(alert_text, 2) + 4);

			left_scale = 1;
			left_max_width = bx - 7;
			if (left_max_width < 0)
				left_max_width = 0;
		}
	}

	/* clear + three bands */
	rect(0, 0, W, H, 0);
	rect(0, 0,    W, top_h, top_bg);
	rect(0, mid_y, W, mid_h, mid_bg);
	rect(0, bot_y, W, bot_h, bot_bg);
	if (layout_status)
		rect(0, 104, W, 24, mid_bg);

	/* top band: signal bars on the left, status text on the right */
	v = slot[0];
	if (!strcmp(v, "none")) {
		/* blank zone */
	} else if (!strcmp(v, "signal")) {
		int lvl = atoi_safe(S("signal", "-1"), -1);
		/* Bars only: the operator zone to the right owns the text area. */
		icon_signal(3, compact ? 3 : 5, lvl, top_fg,
			    (top_bg >> 1) & 0x7f7f7f);
	} else {
		/* With an alert plate the operator moves below it, so lift the
		 * small left label to the top row to keep the two lines clear. */
		int ty = alert_kind ? 2 : top_text_y;

		if (left_scale == 1)
			draw_text_fitted(3, ty, S(v, ""), 1, top_fg, left_max_width);
		else
			draw_text(3, ty, S(v, ""), 2, top_fg);
	}
	{
		const char *r = slot[1];
		char buf[96];
		const char *t = S(r, "");
		int op_x = 64, op_w = 60;

		if (!strcmp(r, "operator")) {
			const char *op = S("operator", "No Network");
			if (lang_ru) {
				if (!strcmp(op, "No SIM") || !strcmp(op, "NO SIM"))
					op = "НЕТ СИМ";
				else if (!strcmp(op, "No Network") ||
					 !strcmp(op, "NO NETWORK"))
					op = "НЕТ СЕТИ";
			}
			if (!*op)
				op = lang_ru ? "НЕТ СЕТИ" : "No Network";
			snprintf(buf, sizeof(buf), "%s", op);
			t = buf;
		}
		/* With signal bars on the left, the operator/network text owns the
		 * rest of the top band; this lets "No Network" stay on the large
		 * font instead of collapsing to the tiny fallback. */
		if (!strcmp(slot[0], "signal")) {
			op_x = 44;
			op_w = 84;
		}
		draw_text_centred(op_x, alert_kind ? (compact ? 14 : 17) : top_text_y,
				  op_w, t, 2, top_fg);
	}

	/* A hidden SMS or call source gets the readable top-band plate.  An
	 * active call takes the single plate. */
	if (alert_kind)
		draw_alert_badge(alert_kind, alert_text, top_bg, compact);

	/* LTE signal strength in dBm, under the signal bars on a dark plate so
	 * green/yellow/red stays legible on the green top band:
	 * >= -90 dBm green, >= -105 yellow, weaker red. */
	if (!strcmp(slot[0], "signal") || !strcmp(slot[0], "none")) {
		const char *dbm_s = S("lte_dbm", "");
		int dbm = atoi_safe(dbm_s, 999);

		if (*dbm_s && dbm >= -140 && dbm <= -40) {
			uint32_t dc = dbm >= -90 ? tile_on :
				      (dbm >= -105 ? tile_warn : tile_off);
			char dbm_txt[16];
			int py = compact ? 20 : 22;

			snprintf(dbm_txt, sizeof(dbm_txt), "%d dBm", dbm);
			rect(0, py, 43, 8, mid_bg);
			draw_text_centred(0, py + 1, 43, dbm_txt, 1, dc);
		}
	}

	/* middle band: up to four tiles, 32 px wide */
	modern_icons = !strcmp(V("icon_set", "classic"), "modern");
	for (i = 0; i < 4; i++) {
		const char *src = slot[2 + i];
		int tx = i * 32;
		int icon_y = (modern_icons ? 37 : 34) + icon_shift;
		int on = 0, pct = 0;
		char label[16] = "";
		uint32_t ic;

		if (!strcmp(src, "none"))
			continue;

		if (!strcmp(src, "sim")) {
			on = strcmp(S("sim", "absent"), "absent") != 0;
			ic = on ? tile_on : tile_off;
			if (modern_icons)
				icon_sim_card(tx + 9, icon_y, ic, on, mid_bg);
			else
				icon_sim(tx + 9, icon_y, ic);
			snprintf(label, sizeof(label), "%s", lang_ru ? "СИМ" : "SIM");
		} else if (!strcmp(src, "wifi")) {
			int clients = atoi_safe(S("clients", "0"), 0);
			int connected = clients > 0;
			int wifi_error = atoi_safe(S("wifi_error", "-1"), -1);
			uint32_t icon_col, label_col;

			if (wifi_error < 0)
				wifi_error = strcmp(S("wifi_mode", "AP"), "AP") != 0;
			/* The AP icon is green whenever the AP is healthy, even with
			 * zero clients; the client count turns red to show nobody is
			 * associated (and red on an AP error). */
			icon_col = wifi_error ? tile_off : tile_on;
			label_col = (wifi_error || !connected) ? tile_off : tile_on;
			if (modern_icons) {
				icon_wifi_clients(tx + 5, icon_y, icon_col, connected,
						  wifi_error);
				snprintf(label, sizeof(label), "%d", clients);
			} else {
				icon_wifi(tx + 9, icon_y, icon_col);
				snprintf(label, sizeof(label), "W%d", clients);
			}
			ic = label_col;
		} else if (!strcmp(src, "traffic")) {
			int rx = atoi_safe(S("rx_active", "0"), 0);
			int tx_ = atoi_safe(S("tx_active", "0"), 0);
			int speed = atoi_safe(S("speed", "-1"), -1);
			int up_x = tx + (modern_icons ? 17 : 4);
			int down_x = tx + (modern_icons ? 4 : 17);
			/* Keep the data tile at the same full brightness as the
			 * other tiles; activity is shown by the thicker arrows. */
			ic = tile_on;
			icon_arrow(up_x, icon_y, 1, rx, tile_on);
			icon_arrow(down_x, icon_y, 0, tx_, tile_on);
			if (speed >= 0)
				format_speed(speed, label, sizeof(label));
			else
				snprintf(label, sizeof(label), "%s", lang_ru ? "СЕТЬ" : "DATA");
		} else if (!strcmp(src, "battery")) {
			int charging = atoi_safe(S("charging", "0"), 0);
			pct = atoi_safe(S("battery", "0"), 0);
			ic = (pct < 20) ? tile_off : tile_on;
			icon_battery(tx + 3, icon_y, pct, charging,
				     tile_on, top_fg, tile_warn, mid_bg);
			snprintf(label, sizeof(label), "%d%%", pct);
		} else if (!strcmp(src, "vpn")) {
			const char *vpn_state = S("vpn", "off");
			int vpn_on = !strcmp(vpn_state, "on");
			int vpn_down = !strcmp(vpn_state, "down");

			on = vpn_on;
			/* off: idle blue, connected: green, enabled but down: red */
			ic = vpn_on ? tile_on : (vpn_down ? tile_off : 0x1e6fe0u);
			if (modern_icons)
				icon_vpn_shield(tx + 7, icon_y, ic, mid_bg);
			else
				icon_vpn(tx + 8, (modern_icons ? 37 : 30) + icon_shift, ic);
			snprintf(label, sizeof(label), "%s", on ? "VPN" : (lang_ru ? "ВЫКЛ" : "OFF"));
		} else if (!strcmp(src, "cpu_temp")) {
			int t = atoi_safe(S("cpu_temp", "-1"), -1);
			if (t < 0) {
				ic = 0x808080u;
				snprintf(label, sizeof(label), "%s", lang_ru ? "Н/Д" : "N/A");
			} else if (t >= 75) {
				ic = tile_off;
				snprintf(label, sizeof(label), "%dC", t);
			} else if (t >= 60) {
				ic = tile_warn;
				snprintf(label, sizeof(label), "%dC", t);
			} else {
				ic = tile_on;
				snprintf(label, sizeof(label), "%dC", t);
			}
			icon_thermometer(tx + 9, icon_y, ic);
		} else if (!strcmp(src, "sms")) {
			int n = atoi_safe(S("sms_unread", "-1"), -1);
			if (modern_icons) {
				ic = n > 0 ? tile_on : 0x1e6fe0u;
				icon_sms_modern(tx + 8, icon_y + 5, n > 0, ic);
			} else {
				ic = (n > 0) ? tile_on : tile_off;
				icon_sms(tx + 9, icon_y, ic);
			}
			snprintf(label, sizeof(label), n < 0 ? (lang_ru ? "СМС" : "SMS") : "S%d", n);
		} else if (!strcmp(src, "missed")) {
			int ring = atoi_safe(S("call_active", "0"), 0);
			int missed = atoi_safe(S("missed_calls", "0"), 0);
			if (ring) {
				ic = tile_on;
				if (modern_icons)
					icon_phone_modern(tx + 8, icon_y + 4, 1, ic);
				else
					icon_phone(tx + 9, icon_y, ic);
				snprintf(label, sizeof(label), "%s",
					 lang_ru ? "ЗВОН" : "RING");
			} else if (missed > 0) {
				ic = tile_off;
				if (modern_icons)
					icon_phone_modern(tx + 8, icon_y + 4, 0, ic);
				else
					icon_phone(tx + 9, icon_y, ic);
				if (missed > 99)
					snprintf(label, sizeof(label), "M99+");
				else
					snprintf(label, sizeof(label), "M%d", missed);
			} else {
				ic = modern_icons ? 0x1e6fe0u : tile_off;
				if (modern_icons)
					icon_phone_modern(tx + 8, icon_y + 4, 0, ic);
				else
					icon_phone(tx + 9, icon_y, ic);
				snprintf(label, sizeof(label), "%s",
					 lang_ru ? "ВЫЗОВ" : "CALL");
			}
		} else {
			ic = tile_on;
			snprintf(label, sizeof(label), "%.12s", S(src, ""));
			draw_text_centred(tx + 1, 40 + icon_shift, 30, label, 3, ic);
			continue;
		}
		draw_text_centred(tx + 1, label_y, 30, label, 3, ic);
	}

	/* bottom band: two text lines */
	{
		const char *a = slot[6], *b = slot[7];
		char bufa[96], bufb[96];
		const char *ta = S(a, ""), *tb = S(b, "");
		if (!strcmp(a, "ssid")) {
			snprintf(bufa, sizeof(bufa), "%s:%s", lang_ru ? "СЕТЬ" : "SSID", S("ssid", ""));
			ta = bufa;
		} else if (!strcmp(a, "key")) {
			snprintf(bufa, sizeof(bufa), "%s:%s", lang_ru ? "КЛЮЧ" : "KEY", S("key", ""));
			ta = bufa;
		}
		if (!strcmp(b, "ssid")) {
			snprintf(bufb, sizeof(bufb), "%s:%s", lang_ru ? "СЕТЬ" : "SSID", S("ssid", ""));
			tb = bufb;
		} else if (!strcmp(b, "key")) {
			snprintf(bufb, sizeof(bufb), "%s:%s", lang_ru ? "КЛЮЧ" : "KEY", S("key", ""));
			tb = bufb;
		}
		draw_text_centred(0, bot_line1, W, ta, 2, bot_fg);
		draw_text_centred(0, bot_line2, W, tb, 2, bot_fg);
	}

	/* optional fourth strip (layout=status): VPN / call / SMS summary */
	if (layout_status) {
		const char *vpn_state = S("vpn", "off");
		int vpn_on = !strcmp(vpn_state, "on");
		int vpn_down = !strcmp(vpn_state, "down");
		int ring = atoi_safe(S("call_active", "0"), 0);
		int missed_n = atoi_safe(S("missed_calls", "0"), 0);
		int sms_n = atoi_safe(S("sms_unread", "-1"), -1);
		char sms_val[16], call_buf[16];
		const char *vpn_lbl = "VPN";
		const char *call_lbl = lang_ru ? "ВЫЗОВ" : "CALL";
		const char *sms_lbl = lang_ru ? "СМС" : "SMS";
		const char *vpn_val = lang_ru ? (vpn_on ? "ВКЛ" : "ВЫКЛ")
					      : (vpn_on ? "ON" : "OFF");
		const char *call_val;
		uint32_t vpn_col = vpn_on ? tile_on : (vpn_down ? tile_off : 0x1e6fe0u);
		uint32_t call_col;

		if (ring) {
			call_val = lang_ru ? "ЗВОН" : "RING";
			call_col = tile_on;
		} else if (missed_n > 0) {
			snprintf(call_buf, sizeof(call_buf), "M%d",
				 missed_n > 99 ? 99 : missed_n);
			call_val = call_buf;
			call_col = tile_off;
		} else {
			call_val = lang_ru ? "НЕТ" : "IDLE";
			call_col = top_fg;
		}
		uint32_t sms_col = sms_n > 0 ? tile_on : top_fg;

		if (sms_n < 0)
			snprintf(sms_val, sizeof(sms_val), "--");
		else if (sms_n > 99)
			snprintf(sms_val, sizeof(sms_val), "99+");
		else
			snprintf(sms_val, sizeof(sms_val), "%d", sms_n);

		draw_text_centred(0, 108, 42, vpn_lbl, 1, top_fg);
		draw_text_centred(43, 108, 42, call_lbl, 1, top_fg);
		draw_text_centred(86, 108, 42, sms_lbl, 1, top_fg);
		draw_text_centred(0, 117, 42, vpn_val, 1, vpn_col);
		draw_text_centred(43, 117, 42, call_val, 1, call_col);
		draw_text_centred(86, 117, 42, sms_val, 1, sms_col);
	}

	/* notification overlay: expiry<TAB>text */
	{
		static char nb[512];
		int fd = open(NOTIFY_FILE, O_RDONLY);
		if (fd >= 0) {
			ssize_t n = read(fd, nb, sizeof(nb) - 1);
			close(fd);
			if (n > 0) {
				char *tab;
				nb[n] = 0;
				tab = strchr(nb, '\t');
				if (tab) {
					long expiry = strtol(nb, NULL, 10);
					long left = expiry - (long)time(NULL);
					if (left > 0) {
						char tail[48];

						*tab = 0;
						snprintf(tail, sizeof(tail), lang_ru ? "СКРЫТЬ %ldс" : "AUTO-HIDE %lds", left);
						rect(0, 0, W, H, pop_bg);
						draw_text_centred(0, 20, W, lang_ru ? "УВЕДОМЛЕНИЕ" : "NOTIFICATION", 2, pop_fg);
						draw_text_centred(0, 56, W, tab + 1, 2, pop_fg);
						draw_text_centred(0, 100, W, tail, 1, pop_fg);
					}
				}
			}
		}
	}

	/* Force a full panel update: the tinydrm fbdev does not track mmap
	 * writes as dirty pages, so FBIOPAN_DISPLAY alone commits nothing.
	 * FBIOBLANK power-down then unblank forces a full atomic commit
	 * that includes the updated framebuffer, pushing pixels to the
	 * SPI panel via mipi_dbi_pipe_update. */
	fb_flush_panel();
	fb_close();
	return 0;

#undef V
#undef S
}
