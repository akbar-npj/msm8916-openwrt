/*
 * lcd-dashboard - draw an Android-style status dashboard on the ST7735R SPI LCD.
 *
 * Reads two plain key=value files produced by /usr/sbin/lcd-dashboard-collect:
 *   /var/run/lcd-dashboard/view   slot->source mapping, theme colours
 *   /var/run/lcd-dashboard/state  current values for every source
 * and paints /dev/fb0 (128x128 or larger, 32bpp XRGB8888 or 16bpp
 * RGB565) directly.  No libc font or graphics library is used: a compact 5x7
 * bitmap font and a few rect icons are embedded below.  After drawing,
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

#define RUN_DIR   "/var/run/lcd-dashboard"
#define VIEW_FILE RUN_DIR "/view"
#define STATE_FILE RUN_DIR "/state"
#define NOTIFY_FILE RUN_DIR "/notify"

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
 * A module that is genuinely RGB-wired (JZ08C V50) sets colour_order=rgb and
 * the value is written through unchanged.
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

/* ---- 5x7 font (public domain, bits 4..0 = left..right) ------------------ */

static const uint8_t FONT[][7] = {
	[' '] = {0,0,0,0,0,0,0},
	['!'] = {4,4,4,4,4,0,4},
	['"'] = {10,10,0,0,0,0,0},
	['#'] = {10,31,10,10,31,10,0},
	['$'] = {4,15,20,14,5,30,4},
	['%'] = {25,25,2,4,8,19,19},
	['&'] = {12,18,20,8,21,18,13},
	['\'']= {4,4,0,0,0,0,0},
	['('] = {2,4,8,8,8,4,2},
	[')'] = {8,4,2,2,2,4,8},
	['*'] = {0,21,14,31,14,21,0},
	['+'] = {0,4,4,31,4,4,0},
	[','] = {0,0,0,0,12,12,8},
	['-'] = {0,0,0,31,0,0,0},
	['.'] = {0,0,0,0,0,12,12},
	['/'] = {1,2,2,4,8,8,16},
	['0'] = {14,17,19,21,25,17,14},
	['1'] = {4,12,4,4,4,4,14},
	['2'] = {14,17,1,2,4,8,31},
	['3'] = {31,2,4,2,1,17,14},
	['4'] = {2,6,10,18,31,2,2},
	['5'] = {31,16,30,1,1,17,14},
	['6'] = {6,8,16,30,17,17,14},
	['7'] = {31,1,2,4,8,8,8},
	['8'] = {14,17,17,14,17,17,14},
	['9'] = {14,17,17,15,1,2,12},
	[':'] = {0,4,4,0,4,4,0},
	[';'] = {0,4,4,0,4,4,8},
	['<'] = {2,4,8,16,8,4,2},
	['='] = {0,31,0,31,0,0,0},
	['>'] = {8,4,2,1,2,4,8},
	['?'] = {14,17,1,2,4,0,4},
	['@'] = {14,17,23,21,23,16,14},
	['['] = {14,8,8,8,8,8,14},
	['\\']= {16,8,8,4,2,2,1},
	[']'] = {14,2,2,2,2,2,14},
	['^'] = {4,10,17,0,0,0,0},
	['`'] = {8,4,0,0,0,0,0},
	['A'] = {14,17,17,31,17,17,17},
	['B'] = {30,17,17,30,17,17,30},
	['C'] = {14,17,16,16,16,17,14},
	['D'] = {30,17,17,17,17,17,30},
	['E'] = {31,16,16,30,16,16,31},
	['F'] = {31,16,16,30,16,16,16},
	['G'] = {14,17,16,23,17,17,15},
	['H'] = {17,17,17,31,17,17,17},
	['I'] = {14,4,4,4,4,4,14},
	['J'] = {7,2,2,2,2,18,12},
	['K'] = {17,18,20,24,20,18,17},
	['L'] = {16,16,16,16,16,16,31},
	['M'] = {17,27,21,21,17,17,17},
	['N'] = {17,25,21,19,17,17,17},
	['O'] = {14,17,17,17,17,17,14},
	['P'] = {30,17,17,30,16,16,16},
	['Q'] = {14,17,17,17,21,18,13},
	['R'] = {30,17,17,30,20,18,17},
	['S'] = {15,16,16,14,1,1,30},
	['T'] = {31,4,4,4,4,4,4},
	['U'] = {17,17,17,17,17,17,14},
	['V'] = {17,17,17,17,17,10,4},
	['W'] = {17,17,17,21,21,27,17},
	['X'] = {17,17,10,4,10,17,17},
	['Y'] = {17,17,10,4,4,4,4},
	['Z'] = {31,1,2,4,8,16,31},
	['_'] = {0,0,0,0,0,0,31},
	/* lower-case: x-height on rows 2..6, ascenders reach row 0; the
	 * descenders of g/j/p/q/y are compressed into row 6 (7-row cell). */
	['a'] = {0,0,14,1,15,17,15},
	['b'] = {16,16,22,25,17,17,30},
	['c'] = {0,0,14,17,16,17,14},
	['d'] = {1,1,13,19,17,17,15},
	['e'] = {0,0,14,17,31,16,14},
	['f'] = {6,9,8,28,8,8,8},
	['g'] = {0,0,15,17,15,1,14},
	['h'] = {16,16,22,25,17,17,17},
	['i'] = {4,0,12,4,4,4,14},
	['j'] = {2,0,6,2,2,18,12},
	['k'] = {16,16,18,20,24,20,18},
	['l'] = {12,4,4,4,4,4,14},
	['m'] = {0,0,26,21,21,17,17},
	['n'] = {0,0,22,25,17,17,17},
	['o'] = {0,0,14,17,17,17,14},
	['p'] = {0,0,30,17,30,16,16},
	['q'] = {0,0,15,17,15,1,1},
	['r'] = {0,0,22,25,16,16,16},
	['s'] = {0,0,15,16,14,1,30},
	['t'] = {8,8,28,8,8,9,6},
	['u'] = {0,0,17,17,17,19,13},
	['v'] = {0,0,17,17,17,10,4},
	['w'] = {0,0,17,17,21,21,10},
	['x'] = {0,0,17,10,4,10,17},
	['y'] = {0,0,17,17,15,1,14},
	['z'] = {0,0,31,2,4,8,31},
	['{'] = {6,8,8,16,8,8,6},
	['|'] = {4,4,4,4,4,4,4},
	['}'] = {12,2,2,1,2,2,12},
	['~'] = {0,0,9,22,0,0,0},
};

/* 5x7 Cyrillic glyphs (bits 4..0 = left..right): U+0410..U+044F (64) + Ё, ё */
static const uint8_t FONT_CYR[66][7] = {
	/* А..Я (U+0410..U+042F) */
	{4,10,17,17,31,17,17},   /* А */
	{31,16,16,30,17,17,30},  /* Б */
	{30,17,17,30,17,17,30},  /* В */
	{31,16,16,16,16,16,16},  /* Г */
	{6,10,10,10,10,31,17},   /* Д */
	{31,16,16,30,16,16,31},  /* Е */
	{21,21,14,4,14,21,21},   /* Ж */
	{14,17,1,6,1,17,14},     /* З */
	{17,17,19,21,25,17,17},  /* И */
	{14,4,17,19,21,25,17},   /* Й */
	{17,18,20,24,20,18,17},  /* К */
	{7,9,9,9,9,9,17},        /* Л */
	{17,27,21,21,17,17,17},  /* М */
	{17,17,17,31,17,17,17},  /* Н */
	{14,17,17,17,17,17,14},  /* О */
	{31,17,17,17,17,17,17},  /* П */
	{30,17,17,30,16,16,16},  /* Р */
	{14,17,16,16,16,17,14},  /* С */
	{31,4,4,4,4,4,4},        /* Т */
	{17,17,17,15,1,2,12},    /* У */
	{14,21,21,21,14,4,4},    /* Ф */
	{17,17,10,4,10,17,17},   /* Х */
	{18,18,18,18,18,31,1},   /* Ц */
	{17,17,17,15,1,1,1},     /* Ч */
	{21,21,21,21,21,21,31},  /* Ш */
	{21,21,21,21,21,31,1},   /* Щ */
	{24,8,8,14,9,9,14},      /* Ъ */
	{17,17,17,29,19,19,29},  /* Ы */
	{16,16,16,30,17,17,30},  /* Ь */
	{14,17,1,7,1,17,14},     /* Э */
	{18,21,21,29,21,21,18},  /* Ю */
	{15,17,17,15,5,9,17},    /* Я */
	/* а..я (U+0430..U+044F) */
	{0,0,14,1,15,17,15},     /* а */
	{2,4,14,16,30,17,14},    /* б */
	{0,0,30,17,30,17,30},    /* в */
	{0,0,31,16,16,16,16},    /* г */
	{0,0,6,10,10,31,17},     /* д */
	{0,0,14,17,31,16,14},    /* е */
	{0,0,21,14,4,14,21},     /* ж */
	{0,0,14,17,6,17,14},     /* з */
	{0,0,17,19,21,25,17},    /* и */
	{4,0,17,19,21,25,17},    /* й */
	{0,0,17,18,28,18,17},    /* к */
	{0,0,7,9,9,9,17},        /* л */
	{0,0,17,27,21,17,17},    /* м */
	{0,0,17,17,31,17,17},    /* н */
	{0,0,14,17,17,17,14},    /* о */
	{0,0,31,17,17,17,17},    /* п */
	{0,0,30,17,17,30,16},    /* р */
	{0,0,14,17,16,17,14},    /* с */
	{0,0,31,4,4,4,4},        /* т */
	{0,0,17,17,15,1,14},     /* у */
	{0,4,14,21,14,4,4},      /* ф */
	{0,0,17,10,4,10,17},     /* х */
	{0,0,18,18,18,31,1},     /* ц */
	{0,0,17,17,15,1,1},      /* ч */
	{0,0,21,21,21,21,31},    /* ш */
	{0,0,21,21,21,31,1},     /* щ */
	{0,0,24,8,14,9,14},      /* ъ */
	{0,0,17,17,29,19,29},    /* ы */
	{0,0,16,16,30,17,30},    /* ь */
	{0,0,14,17,7,17,14},     /* э */
	{0,0,18,21,29,21,18},    /* ю */
	{0,0,15,17,15,5,17},     /* я */
	/* Ё, ё */
	{10,0,31,16,30,16,31},   /* Ё */
	{10,0,14,17,31,16,14},   /* ё */
};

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

/* unknown -> space; lower-case and Cyrillic have their own glyphs */
static const uint8_t *glyph_cp(uint32_t cp)
{
	if (cp < sizeof(FONT) / sizeof(FONT[0]))
		return FONT[cp];
	if (cp >= 0x0410 && cp <= 0x044F)
		return FONT_CYR[cp - 0x0410];
	if (cp == 0x0401)
		return FONT_CYR[64];
	if (cp == 0x0451)
		return FONT_CYR[65];
	return FONT[' '];
}

static int text_width(const char *s, int scale)
{
	int n = 0;
	while (*s) {
		next_utf8(&s);
		n += 6 * scale;
	}
	return n ? n - scale : 0;
}

static int draw_text(int x, int y, const char *s, int scale, uint32_t c)
{
	int cx = x;
	while (*s) {
		uint32_t cp = next_utf8(&s);
		const uint8_t *g = glyph_cp(cp);
		int row, col;
		for (row = 0; row < 7; row++)
			for (col = 0; col < 5; col++)
				if (g[row] & (1 << (4 - col)))
					rect(cx + col * scale, y + row * scale, scale, scale, c);
		cx += 6 * scale;
	}
	return cx;
}

static void draw_text_centred(int x, int y, int w, const char *s, int scale, uint32_t c)
{
	int tw = text_width(s, scale);
	if (tw > w)              /* fall back one scale to fit */
		scale = 1, tw = text_width(s, scale);
	draw_text(x + (w - tw) / 2, y, s, scale, c);
}

/* Draw whole leading characters that fit within max_width pixels. */
static void draw_text_fitted(int x, int y, const char *s, int scale,
			     uint32_t c, int max_width)
{
	int cx = x;

	while (*s) {
		uint32_t cp = next_utf8(&s);
		const uint8_t *g = glyph_cp(cp);
		int row, col;

		if (cx + 5 * scale > x + max_width)
			break;
		for (row = 0; row < 7; row++)
			for (col = 0; col < 5; col++)
				if (g[row] & (1 << (4 - col)))
					rect(cx + col * scale, y + row * scale,
					     scale, scale, c);
		cx += 6 * scale;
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

static void icon_signal(int x, int y, int level, uint32_t on, uint32_t off)
{
	static const int heights[] = {5, 9, 13, 17};
	int b, yy;
	for (b = 0; b < 4; b++) {
		uint32_t c = (level >= b + 1) ? on : off;
		for (yy = 0; yy < heights[b]; yy++)
			rect(x + b * 7, y + 17 - heights[b] + yy, 5, 1, c);
	}
}

static void icon_sim(int x, int y, uint32_t c)
{
	rect(x + 1, y + 1, 13, 17, c);
	rect(x + 2, y + 2, 11, 15, 0);
	/* clipped top-right corner and three contact lines */
	rect(x + 10, y + 2, 3, 3, 0);
	hline(x + 3, y + 7, 3, c);
	hline(x + 3, y + 10, 3, c);
	hline(x + 3, y + 13, 3, c);
}

static void icon_sim_card(int x, int y, uint32_t c, int present, uint32_t bg)
{
	int i;
	/* When absent, dim the card itself so the red prohibition stroke and
	 * label carry the error instead of red detail fighting red slash. */
	uint32_t g = present ? c : 0x7a7a7au;
	hline(x + 1, y + 1, 9, g);
	rect(x + 1, y + 2, 1, 15, g);
	for (i = 0; i < 4; i++)
		pixel(x + 10 + i, y + 2 + i, g);
	rect(x + 13, y + 6, 1, 11, g);
	hline(x + 1, y + 17, 13, g);
	for (i = 0; i < 3; i++) {
		rect(x + 4, y + 7 + i * 3, 3, 2, g);
		rect(x + 8, y + 7 + i * 3, 3, 2, g);
	}
	if (!present) {
		for (i = 0; i < 13; i++) {
			int ax = x + 12 - i, ay = y + 3 + i;
			pixel(ax, ay - 1, bg); pixel(ax, ay + 1, bg); pixel(ax, ay, bg);
			pixel(ax - 1, ay - 1, bg); pixel(ax - 1, ay + 1, bg); pixel(ax - 1, ay, bg);
		}
		for (i = 0; i < 13; i++) {
			int ax = x + 12 - i, ay = y + 3 + i;
			pixel(ax, ay, c); pixel(ax - 1, ay, c);
		}
	}
}

static void icon_wifi(int x, int y, uint32_t c)
{
	/* three nested arcs approximated by stepped rows */
	hline(x + 4, y + 5, 6, c);
	hline(x + 2, y + 7, 10, c);
	hline(x + 0, y + 9, 14, c);
	rect(x + 6, y + 12, 2, 3, c);
	rect(x + 4, y + 14, 6, 2, c);
}

static void icon_wifi_clients(int x, int y, uint32_t c, int connected, int error)
{
	int i;
	hline(x, y + 1, 13, c);
	rect(x, y + 2, 1, 8, c);
	rect(x + 12, y + 2, 1, 8, c);
	hline(x, y + 10, 13, c);
	rect(x + 5, y + 11, 3, 2, c);
	hline(x + 2, y + 13, 9, c);
	rect(x + 3, y + 3, 2, 2, c);
	rect(x + 8, y + 3, 2, 2, c);
	if (error) {
		hline(x + 4, y + 6, 5, c);
		pixel(x + 3, y + 7, c);
		pixel(x + 9, y + 7, c);
	} else if (connected) {
		pixel(x + 3, y + 6, c);
		hline(x + 4, y + 7, 5, c);
		pixel(x + 9, y + 6, c);
	} else {
		hline(x + 4, y + 7, 5, c);
	}
	hline(x + 15, y + 3, 7, c);
	rect(x + 15, y + 4, 1, 9, c);
	rect(x + 21, y + 4, 1, 9, c);
	hline(x + 15, y + 13, 7, c);
	if (error) {
		for (i = 0; i < 9; i++)
			pixel(x + 16 + (i * 4) / 8, y + 12 - i, c);
	}
}

static void icon_battery(int x, int y, int pct, uint32_t c)
{
	int fill;
	rect(x + 1, y + 4, 12, 12, c);
	rect(x + 2, y + 5, 10, 10, 0);
	rect(x + 13, y + 8, 2, 4, c);
	fill = (pct * 10) / 100;
	if (fill > 10)
		fill = 10;
	rect(x + 2, y + 5 + 10 - fill, 10, fill, c);
}

static void icon_bolt(int x, int y, uint32_t c)
{
	static const uint8_t rows[10] = {
		0x1E, 0x3E, 0x7C, 0xF0, 0xFE,
		0x7E, 0x1E, 0x38, 0x70, 0x40
	};
	int r, b;
	for (r = 0; r < 10; r++)
		for (b = 0; b < 8; b++)
			if (rows[r] & (1 << (7 - b)))
				pixel(x + b, y + r, c);
}

static void icon_arrow(int x, int y, int up, int modern, int active, uint32_t c)
{
	int tip_w, step, shaft, sx, i;
	if (modern) {
		tip_w = 2; step = 2; shaft = active ? 4 : 2;
	} else {
		tip_w = 1; step = 2; shaft = 2;
	}
	sx = x + 3 - (shaft - 2) / 2;
	if (up) {
		for (i = 0; i < 5; i++)
			hline(x + 3 - i, y + i, tip_w + i * step, c);
		rect(sx, y + 5, shaft, 9, c);
	} else {
		rect(sx, y, shaft, 9, c);
		for (i = 4; i >= 0; i--)
			hline(x + 3 - i, y + 9 + (4 - i), tip_w + i * step, c);
	}
}

static void icon_sms(int x, int y, uint32_t c)
{
	rect(x, y + 3, 15, 11, c);
	rect(x + 1, y + 4, 13, 9, 0);
	hline(x + 1, y + 4, 13, c);
	hline(x + 3, y + 7, 3, c);
	hline(x + 6, y + 8, 3, c);
	hline(x + 9, y + 7, 3, c);
}

static void icon_down_arrow(int x, int y, uint32_t c)
{
	rect(x + 2, y, 2, 3, c);
	hline(x, y + 3, 6, c);
	hline(x + 1, y + 4, 4, c);
	hline(x + 2, y + 5, 2, c);
}

static void icon_sms_modern(int x, int y, int alert, uint32_t c)
{
	int i;
	if (alert)
		icon_down_arrow(x + 5, y - 6, c);
	hline(x, y, 16, c);
	rect(x, y + 1, 1, 8, c);
	rect(x + 15, y + 1, 1, 8, c);
	hline(x, y + 9, 16, c);
	for (i = 0; i < 7; i++) {
		pixel(x + 1 + i, y + 1 + i, c);
		pixel(x + 14 - i, y + 1 + i, c);
	}
}

static void icon_phone(int x, int y, uint32_t c)
{
	rect(x + 2, y + 1, 10, 17, c);
	rect(x + 3, y + 2, 8, 15, 0);
	rect(x + 6, y + 3, 2, 3, c);
	rect(x + 6, y + 14, 2, 2, c);
}

static void icon_phone_modern(int x, int y, int alert, uint32_t c)
{
	static const uint16_t rows[16] = {
		0x7000, 0xF800, 0xFC00, 0xFC00,
		0xFC00, 0x7C00, 0x7800, 0x3800,
		0x3C00, 0x1E18, 0x0F3C, 0x07FE,
		0x03FF, 0x01FF, 0x007E, 0x001C
	};
	int r, b;
	if (alert)
		icon_down_arrow(x + 5, y - 6, c);
	for (r = 0; r < 16; r++)
		for (b = 0; b < 16; b++)
			if (rows[r] & (1 << (15 - b)))
				pixel(x + b, y + r, c);
}

/* Padlock for the VPN tile: shackle above, body below, keyhole knocked out. */
static void icon_vpn(int x, int y, uint32_t c)
{
	rect(x + 2, y, 10, 9, c);
	rect(x + 5, y + 2, 4, 5, 0);
	rect(x, y + 8, 14, 11, c);
	rect(x + 6, y + 11, 2, 4, 0);
}

static void icon_vpn_shield(int x, int y, uint32_t c, uint32_t bg)
{
	hline(x + 2, y, 14, c);
	rect(x + 1, y + 1, 1, 6, c);
	rect(x + 16, y + 1, 1, 6, c);
	rect(x + 2, y + 7, 1, 2, c);
	rect(x + 15, y + 7, 1, 2, c);
	rect(x + 3, y + 9, 1, 2, c);
	rect(x + 14, y + 9, 1, 2, c);
	rect(x + 4, y + 11, 1, 2, c);
	rect(x + 13, y + 11, 1, 2, c);
	pixel(x + 5, y + 13, c);
	pixel(x + 12, y + 13, c);
	pixel(x + 6, y + 14, c);
	pixel(x + 11, y + 14, c);
	pixel(x + 7, y + 15, c);
	pixel(x + 10, y + 15, c);
	pixel(x + 8, y + 16, c);
	pixel(x + 9, y + 16, c);
	hline(x + 7, y + 3, 4, c);
	rect(x + 7, y + 4, 1, 3, c);
	rect(x + 10, y + 4, 1, 3, c);
	rect(x + 6, y + 6, 6, 7, c);
	rect(x + 8, y + 8, 2, 3, bg);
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
static void draw_alert_badge(int kind, const char *text, uint32_t band)
{
	int dark = alert_plate_dark(band);
	uint32_t bg = dark ? 0x000000u : 0xffffffu;
	uint32_t fg = dark ? 0xffffffu : 0x000000u;
	int tw = text_width(text, 2);
	int bw = tw + 4;
	int bh = 16;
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
	draw_text(x + 2, 1, text, 2, fg);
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
	struct kv view[64], state[128];
	int nv, ns;
	const char *v;
	uint32_t top_bg, top_fg, mid_bg, bot_bg, bot_fg;
	uint32_t tile_on, tile_off, pop_bg, pop_fg;
	const char *slot[8];
	char tile_rot[KV_VAL_MAX], bot_rot[KV_VAL_MAX];
	char alert_text[16] = "";
	int i, lang_ru = 0, icons_128x128, alert_kind = 0;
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
	label_y = compact ? 59 : 64;
	icon_shift = compact ? -5 : 0;
	bot_line1 = compact ? 71 : 92;
	bot_line2 = compact ? 87 : 112;

	top_bg   = parse_colour(V("color_top_bg",   "#3fb34f"), 0x3fb34f);
	top_fg   = parse_colour(V("color_top_fg",   "#ffffff"), 0xffffff);
	mid_bg   = parse_colour(V("color_mid_bg",   "#101010"), 0x101010);
	bot_bg   = parse_colour(V("color_bottom_bg","#1e6fe0"), 0x1e6fe0);
	bot_fg   = parse_colour(V("color_bottom_fg","#ffffff"), 0xffffff);
	tile_on  = parse_colour(V("color_tile_on",  "#3fb34f"), 0x3fb34f);
	tile_off = parse_colour(V("color_tile_off", "#c62828"), 0xc62828);
	pop_bg   = parse_colour(V("color_popup_bg", "#b71c1c"), 0xb71c1c);
	pop_fg   = parse_colour(V("color_popup_fg", "#ffffff"), 0xffffff);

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
		} else if (sms_n > 0 && !sms_shown) {
			alert_kind = 1;
			if (sms_n > 99)
				snprintf(alert_text, sizeof(alert_text), "%s 99+",
					 lang_ru ? "СМС" : "SMS");
			else
				snprintf(alert_text, sizeof(alert_text), "%s %d",
					 lang_ru ? "СМС" : "SMS", sms_n);
		}
		if (alert_kind && strcmp(slot[0], "none") &&
		    strcmp(slot[0], "signal")) {
			int lw = text_width(S(slot[0], ""), 2);
			int bx = W - 1 - (text_width(alert_text, 2) + 4);

			if (lw > 0 && bx < 3 + lw) {
				left_scale = 1;
				left_max_width = bx - 7;
			}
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
	} else if (left_scale == 1) {
		draw_text_fitted(3, top_text_y, S(v, ""), 1, top_fg, left_max_width);
	} else {
		draw_text(3, top_text_y, S(v, ""), 2, top_fg);
	}
	{
		const char *r = slot[1];
		char buf[96];
		const char *t = S(r, "");
		if (!strcmp(r, "operator")) {
			const char *op = S("operator", "NO SIM");
			if (lang_ru && !strcmp(op, "NO SIM"))
				op = "НЕТ СИМ";
			snprintf(buf, sizeof(buf), "%s", op);
			t = buf;
		}
		draw_text_centred(64, alert_kind ? (compact ? 13 : 17) : top_text_y,
				  60, t, 2, top_fg);
	}

	/* A hidden SMS or call source gets the readable top-band plate.  An
	 * active call takes the single plate. */
	if (alert_kind)
		draw_alert_badge(alert_kind, alert_text, top_bg);

	/* middle band: up to four tiles, 32 px wide */
	icons_128x128 = vinfo.xres == W && vinfo.yres == H &&
	                !strcmp(V("icon_set", "classic"), "modern");
	for (i = 0; i < 4; i++) {
		const char *src = slot[2 + i];
		int tx = i * 32;
		int icon_y = (icons_128x128 ? 37 : 34) + icon_shift;
		int on = 0, pct = 0;
		char label[16] = "";
		uint32_t ic;

		if (!strcmp(src, "none"))
			continue;

		if (!strcmp(src, "sim")) {
			on = strcmp(S("sim", "absent"), "absent") != 0;
			ic = on ? tile_on : tile_off;
			if (icons_128x128)
				icon_sim_card(tx + 9, icon_y, ic, on, mid_bg);
			else
				icon_sim(tx + 9, icon_y, ic);
			snprintf(label, sizeof(label), "%s", lang_ru ? "СИМ" : "SIM");
		} else if (!strcmp(src, "wifi")) {
			int clients = atoi_safe(S("clients", "0"), 0);
			int connected = clients > 0;
			ic = connected ? tile_on : tile_off;
			if (icons_128x128) {
				int wifi_error = atoi_safe(S("wifi_error", "-1"), -1);
				if (wifi_error < 0)
					wifi_error = strcmp(S("wifi_mode", "AP"), "AP") != 0;
				ic = wifi_error ? tile_off : (connected ? tile_on : 0x1e6fe0u);
				icon_wifi_clients(tx + 5, icon_y, ic, connected, wifi_error);
				snprintf(label, sizeof(label), "%d", clients);
			} else {
				icon_wifi(tx + 9, icon_y, ic);
				snprintf(label, sizeof(label), "W%d", clients);
			}
		} else if (!strcmp(src, "traffic")) {
			int rx = atoi_safe(S("rx_active", "0"), 0);
			int tx_ = atoi_safe(S("tx_active", "0"), 0);
			int up_x = tx + (icons_128x128 ? 17 : 6);
			int down_x = tx + (icons_128x128 ? 7 : 18);
			uint32_t dim = (top_bg >> 1) & 0x7f7f7f;
			uint32_t idle = 0x808080u;
			ic = (rx || tx_) ? tile_on : dim;
			if (icons_128x128) {
				icon_arrow(up_x, icon_y, 1, 1, rx, rx ? tile_on : idle);
				icon_arrow(down_x, icon_y, 0, 1, tx_, tx_ ? tile_on : idle);
			} else {
				icon_arrow(up_x, icon_y, 1, 0, 0, rx ? tile_on : ic);
				icon_arrow(down_x, icon_y, 0, 0, 0, tx_ ? tile_on : ic);
			}
			snprintf(label, sizeof(label), "%s", lang_ru ? "СЕТЬ" : "DATA");
		} else if (!strcmp(src, "battery")) {
			int charging = atoi_safe(S("charging", "0"), 0);
			pct = atoi_safe(S("battery", "0"), 0);
			ic = (pct < 20) ? tile_off : tile_on;
			icon_battery(tx + 9, icon_y, pct, ic);
			if (icons_128x128 && charging)
				icon_bolt(tx + 12, icon_y + 5, top_fg);
			snprintf(label, sizeof(label), "%d%%", pct);
		} else if (!strcmp(src, "vpn")) {
			on = !strcmp(S("vpn", "off"), "on");
			ic = on ? tile_on : tile_off;
			if (icons_128x128)
				icon_vpn_shield(tx + 7, icon_y, ic, mid_bg);
			else
				icon_vpn(tx + 8, (icons_128x128 ? 37 : 30) + icon_shift, ic);
			snprintf(label, sizeof(label), "%s", on ? "VPN" : (lang_ru ? "ВЫКЛ" : "OFF"));
		} else if (!strcmp(src, "cpu_temp")) {
			int t = atoi_safe(S("cpu_temp", "-1"), -1);
			char val[16];
			ic = (t >= 80) ? tile_off : tile_on;
			if (t < 0)
				snprintf(val, sizeof(val), "%s", lang_ru ? "Н/Д" : "N/A");
			else
				snprintf(val, sizeof(val), "%dC", t);
			draw_text_centred(tx + 1, (icons_128x128 ? 43 : 40) + icon_shift,
					  30, val, 1, ic);
			snprintf(label, sizeof(label), "%s", lang_ru ? "ТЕМП" : "TEMP");
		} else if (!strcmp(src, "sms")) {
			int n = atoi_safe(S("sms_unread", "-1"), -1);
			if (icons_128x128) {
				ic = n > 0 ? tile_on : 0x1e6fe0u;
				icon_sms_modern(tx + 8, icon_y + 5, n > 0, ic);
			} else {
				ic = (n > 0) ? tile_on : tile_off;
				icon_sms(tx + 9, icon_y, ic);
			}
			snprintf(label, sizeof(label), n < 0 ? (lang_ru ? "СМС" : "SMS") : "S%d", n);
		} else if (!strcmp(src, "missed")) {
			int ring = atoi_safe(S("call_active", "0"), 0);
			if (icons_128x128) {
				ic = ring ? tile_on : 0x1e6fe0u;
				icon_phone_modern(tx + 8, icon_y + 4, ring, ic);
			} else {
				ic = ring ? tile_on : tile_off;
				icon_phone(tx + 9, icon_y, ic);
			}
			snprintf(label, sizeof(label), "%s",
				 ring ? (lang_ru ? "ЗВОН" : "RING")
				      : (lang_ru ? "ВЫЗОВ" : "CALL"));
		} else {
			ic = tile_on;
			snprintf(label, sizeof(label), "%.12s", S(src, ""));
			draw_text_centred(tx + 1, 40 + icon_shift, 30, label, 1, ic);
			continue;
		}
		draw_text_centred(tx + 1, label_y, 30, label, 1, ic);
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
		int vpn_on = !strcmp(S("vpn", "off"), "on");
		int ring = atoi_safe(S("call_active", "0"), 0);
		int sms_n = atoi_safe(S("sms_unread", "-1"), -1);
		char sms_val[16];
		const char *vpn_lbl = "VPN";
		const char *call_lbl = lang_ru ? "ВЫЗОВ" : "CALL";
		const char *sms_lbl = lang_ru ? "СМС" : "SMS";
		const char *vpn_val = lang_ru ? (vpn_on ? "ВКЛ" : "ВЫКЛ")
					      : (vpn_on ? "ON" : "OFF");
		const char *call_val = lang_ru ? (ring ? "ЗВОН" : "НЕТ")
					       : (ring ? "RING" : "IDLE");
		uint32_t vpn_col = vpn_on ? tile_on : tile_off;
		uint32_t call_col = ring ? tile_on : top_fg;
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
