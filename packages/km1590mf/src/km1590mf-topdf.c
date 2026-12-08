// SPDX-License-Identifier: GPL-2.0-only
/*
 * km1590mf-topdf -- CUPS filter: text/plain, image/jpeg, image/png -> PDF.
 *
 * CUPS 2.4 carries no filter that turns text or a bitmap into something a
 * PPD filter can consume: texttopdf, imagetoraster and psftoraster all live
 * in cups-filters, which this feed does not carry, and ghostscript cannot
 * read JPEG or PNG at all.  Without this filter "lp notes.txt" and
 * "lp photo.jpg" are rejected with "Unsupported document-format".
 *
 * The output is PDF because the ghostscript package already turns PDF into
 * the CUPS raster the pagepro 1590MF filter wants, and because a PDF stream
 * carries an explicit /Length: the binary image data is delimited exactly,
 * with none of the read-ahead ambiguity of a PostScript "currentfile" image
 * source.
 *
 * JPEG is passed through untouched as /DCTDecode -- no decode, no re-encode,
 * so a large photo costs no memory and loses no quality.  PNG is decoded
 * with libpng (palette, 16-bit, alpha and interlaced files all handled by
 * the simplified API) and re-deflated.
 *
 * Called by CUPS as:
 *   km1590mf-topdf job-id user title copies options [file]
 */

#define _GNU_SOURCE             /* fmemopen */

#include <errno.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <png.h>
#include <zlib.h>

#define MARGIN_PT   36          /* half an inch */
#define FONT_SIZE   10
#define LEADING_PT  12
#define COURIER_ADV 6           /* Courier advance width at 10 pt */

static const char *progname = "km1590mf-topdf";

static void die(const char *fmt, ...)
{
	va_list ap;

	fprintf(stderr, "ERROR: %s: ", progname);
	va_start(ap, fmt);
	vfprintf(stderr, fmt, ap);
	va_end(ap);
	fputc('\n', stderr);
	exit(1);
}

static void *xmalloc(size_t n)
{
	void *p = malloc(n ? n : 1);

	if (!p)
		die("out of memory");
	return p;
}

static void *xrealloc(void *p, size_t n)
{
	void *q = realloc(p, n ? n : 1);

	if (!q)
		die("out of memory");
	return q;
}

/* ------------------------------------------------------------------ */
/* growable byte buffer                                               */

struct buf {
	unsigned char *d;
	size_t n, cap;
};

static void b_reserve(struct buf *b, size_t extra)
{
	size_t cap;

	if (b->n + extra <= b->cap)
		return;
	cap = b->cap ? b->cap : 8192;
	while (cap < b->n + extra)
		cap *= 2;
	b->d = xrealloc(b->d, cap);
	b->cap = cap;
}

static void b_add(struct buf *b, const void *p, size_t n)
{
	if (!n)
		return;
	b_reserve(b, n);
	memcpy(b->d + b->n, p, n);
	b->n += n;
}

static void b_puts(struct buf *b, const char *s)
{
	b_add(b, s, strlen(s));
}

static void b_printf(struct buf *b, const char *fmt, ...)
{
	va_list ap;
	char tmp[512];
	int n;

	va_start(ap, fmt);
	n = vsnprintf(tmp, sizeof(tmp), fmt, ap);
	va_end(ap);
	if (n < 0)
		die("vsnprintf failed");
	if ((size_t)n < sizeof(tmp)) {
		b_add(b, tmp, (size_t)n);
		return;
	}
	b_reserve(b, (size_t)n + 1);
	va_start(ap, fmt);
	vsnprintf((char *)b->d + b->n, (size_t)n + 1, fmt, ap);
	va_end(ap);
	b->n += (size_t)n;
}

static void b_free(struct buf *b)
{
	free(b->d);
	b->d = NULL;
	b->n = b->cap = 0;
}

/* ------------------------------------------------------------------ */
/* document model                                                     */

struct page {
	struct buf content;     /* page content stream */
	struct buf image;       /* encoded image bytes (JPEG or deflated RGB) */
	const char *filter;     /* "/DCTDecode" or "/FlateDecode" */
	const char *cs;         /* "/DeviceRGB", "/DeviceGray", "/DeviceCMYK" */
	int iw, ih;             /* image size in pixels */
	int has_content;        /* something was actually drawn on this page */
};

struct doc {
	struct page *pages;
	int npages, cap;
	int pw, ph;             /* page size in points */
};

static struct page *new_page(struct doc *d)
{
	struct page *p;

	if (d->npages == d->cap) {
		d->cap = d->cap ? d->cap * 2 : 8;
		d->pages = xrealloc(d->pages, (size_t)d->cap * sizeof(*d->pages));
	}
	p = &d->pages[d->npages++];
	memset(p, 0, sizeof(*p));
	return p;
}

/* ------------------------------------------------------------------ */
/* page geometry                                                      */

/*
 * The same table pdftoraster uses, so a job laid out here is clipped by
 * ghostscript's -dFIXEDMEDIA at exactly the size we drew on.
 */
static void page_size(const char *page, int *w, int *h)
{
	static const struct {
		const char *name;
		int w, h;
	} sizes[] = {
		{ "A4", 595, 842 },        { "A5", 420, 595 },
		{ "A6", 297, 420 },        { "B5", 516, 729 },
		{ "B6", 363, 516 },        { "Executive", 522, 756 },
		{ "Legal", 612, 1008 },    { "Letter", 612, 792 },
		{ "EnvC5", 459, 649 },     { "EnvDL", 312, 624 },
		{ "EnvMonarch", 279, 540 },{ "Env10", 297, 684 },
	};
	size_t i;

	for (i = 0; i < sizeof(sizes) / sizeof(sizes[0]); i++) {
		if (!strcmp(page, sizes[i].name)) {
			*w = sizes[i].w;
			*h = sizes[i].h;
			return;
		}
	}
	*w = 595;
	*h = 842;
}

static void parse_options(const char *opts, char *page, size_t pagesz)
{
	const char *o = opts;

	snprintf(page, pagesz, "%s", "A4");
	while (o && *o) {
		const char *end = strchr(o, ' ');

		if (!strncmp(o, "PageSize=", 9)) {
			size_t n = end ? (size_t)(end - o - 9) : strlen(o + 9);

			if (n && n < pagesz) {
				memcpy(page, o + 9, n);
				page[n] = '\0';
			}
		}
		if (!end)
			break;
		o = end + 1;
	}
}

/* ------------------------------------------------------------------ */
/* text                                                               */

/*
 * A PDF literal string: backslash, the two parentheses and every byte
 * outside printable ASCII are escaped, so the result is always safe inside
 * "(...)".
 */
static void put_string(struct buf *b, const char *s, size_t n)
{
	size_t i;

	for (i = 0; i < n; i++) {
		unsigned char c = (unsigned char)s[i];

		if (c == '(' || c == ')' || c == '\\')
			b_printf(b, "\\%c", c);
		else if (c < 32 || c > 126)
			b_printf(b, "\\%03o", c);
		else
			b_add(b, &c, 1);
	}
}

static void text_page_header(struct doc *d, struct page *p)
{
	b_printf(&p->content, "BT\n/F1 %d Tf\n%d %d Td\n",
		 FONT_SIZE, MARGIN_PT, d->ph - MARGIN_PT);
}

static void emit_text_line(struct page *p, const char *line, size_t len,
			   int first)
{
	if (!first)
		b_puts(&p->content, "0 -12 Td\n");
	b_puts(&p->content, "(");
	put_string(&p->content, line, len);
	b_puts(&p->content, ") Tj\n");
	p->has_content = 1;
}

static void text_add(struct doc *d, const unsigned char *s, size_t n)
{
	int rows = (d->ph - 2 * MARGIN_PT) / LEADING_PT;
	int cols = (d->pw - 2 * MARGIN_PT) / COURIER_ADV;
	struct page *p;
	char line[1024];
	size_t line_len = 0;
	int row = 0, col = 0;
	size_t i;

	if (cols < 8)
		cols = 8;

	p = new_page(d);
	text_page_header(d, p);

	for (i = 0; i < n; i++) {
		unsigned char c = s[i];

		if (c == '\r') {
			if (i + 1 < n && s[i + 1] == '\n')
				continue;
			c = '\n';
		}
		if (c == '\n' || c == '\f') {
			emit_text_line(p, line, line_len, row == 0);
			line_len = 0;
			col = 0;
			row++;
			if (c == '\f' || row >= rows) {
				b_puts(&p->content, "ET\n");
				p = new_page(d);
				text_page_header(d, p);
				row = 0;
			}
			continue;
		}
		if (c == '\t') {
			int next = (col / 8 + 1) * 8;

			while (col < next && line_len + 1 < sizeof(line)) {
				line[line_len++] = ' ';
				col++;
			}
			continue;
		}
		if (c == '\b' || c == '\0')
			continue;
		if (col >= cols) {
			emit_text_line(p, line, line_len, row == 0);
			line_len = 0;
			col = 0;
			row++;
			if (row >= rows) {
				b_puts(&p->content, "ET\n");
				p = new_page(d);
				text_page_header(d, p);
				row = 0;
			}
		}
		if (line_len + 1 < sizeof(line))
			line[line_len++] = (char)c;
		col++;
	}

	if (line_len)
		emit_text_line(p, line, line_len, row == 0);
	b_puts(&p->content, "ET\n");

	/* A trailing newline may have opened a page that never got content. */
	while (d->npages > 1 && !d->pages[d->npages - 1].has_content) {
		b_free(&d->pages[d->npages - 1].content);
		d->npages--;
	}
}

/* ------------------------------------------------------------------ */
/* JPEG                                                               */

struct jpeg_info {
	int w, h, comps;
};

/*
 * Walk the marker chain to the first SOFn.  Everything before it (APPn,
 * DQT, DHT, COM) has a length field, so this needs no entropy decoder.
 */
static int jpeg_probe(const unsigned char *d, size_t n, struct jpeg_info *ji)
{
	size_t i = 2;

	if (n < 4 || d[0] != 0xff || d[1] != 0xd8)
		return -1;

	while (i + 9 < n) {
		unsigned char m;
		size_t len;

		if (d[i] != 0xff) {
			i++;
			continue;
		}
		m = d[i + 1];
		if (m == 0xff) {
			i++;
			continue;
		}
		if (m == 0xd8 || m == 0x01 || (m >= 0xd0 && m <= 0xd7)) {
			i += 2;
			continue;
		}
		if (m == 0xd9 || m == 0xda)   /* EOI, SOS: no SOF found */
			return -1;
		len = ((size_t)d[i + 2] << 8) | d[i + 3];
		if (len < 2)
			return -1;
		if ((m >= 0xc0 && m <= 0xc3) || (m >= 0xc5 && m <= 0xc7) ||
		    (m >= 0xc9 && m <= 0xcb) || (m >= 0xcd && m <= 0xcf)) {
			if (i + 9 >= n)
				return -1;
			ji->h = (d[i + 5] << 8) | d[i + 6];
			ji->w = (d[i + 7] << 8) | d[i + 8];
			ji->comps = d[i + 9];
			return (ji->w > 0 && ji->h > 0) ? 0 : -1;
		}
		i += 2 + len;
	}
	return -1;
}

/* ------------------------------------------------------------------ */
/* PNG                                                                */

static int png_decode(FILE *fp, unsigned char **out, size_t *outlen,
		      int *w, int *h)
{
	png_image img;
	png_color background;
	size_t size;
	unsigned char *pixels;
	uLongf zlen;
	unsigned char *z;

	memset(&img, 0, sizeof(img));
	img.version = PNG_IMAGE_VERSION;
	if (!png_image_begin_read_from_stdio(&img, fp))
		return -1;

	img.format = PNG_FORMAT_RGB;
	size = PNG_IMAGE_SIZE(img);
	pixels = xmalloc(size);

	background.red = 0xff;
	background.green = 0xff;
	background.blue = 0xff;
	if (!png_image_finish_read(&img, &background, pixels, 0, NULL)) {
		png_image_free(&img);
		free(pixels);
		return -1;
	}
	*w = (int)img.width;
	*h = (int)img.height;
	png_image_free(&img);

	zlen = compressBound((uLong)size);
	z = xmalloc(zlen);
	if (compress2(z, &zlen, pixels, (uLong)size, Z_DEFAULT_COMPRESSION)
	    != Z_OK) {
		free(z);
		free(pixels);
		return -1;
	}
	free(pixels);
	*out = z;
	*outlen = (size_t)zlen;
	return 0;
}

/* ------------------------------------------------------------------ */
/* PDF writer                                                         */

static long wr(FILE *f, long pos, const void *p, size_t n)
{
	if (n && fwrite(p, 1, n, f) != n)
		die("write failed: %s", strerror(errno));
	return pos + (long)n;
}

static long wr_str(FILE *f, long pos, const char *s)
{
	return wr(f, pos, s, strlen(s));
}

static void write_pdf(FILE *out, struct doc *d)
{
	int n = d->npages;
	int next = 4 + 2 * n;
	int *img = xmalloc((size_t)n * sizeof(int));
	long *off;
	long pos = 0;
	int i;

	for (i = 0; i < n; i++)
		img[i] = d->pages[i].image.n ? next++ : 0;

	off = xmalloc((size_t)next * sizeof(long));
	memset(off, 0, (size_t)next * sizeof(long));

	pos = wr_str(out, pos, "%PDF-1.4\n%\xe2\xe3\xcf\xd3\n");

	/* 1: catalog */
	off[1] = pos;
	pos = wr_str(out, pos, "1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n");

	/* 2: page tree */
	off[2] = pos;
	pos = wr_str(out, pos, "2 0 obj\n<< /Type /Pages /Kids [");
	for (i = 0; i < n; i++) {
		char k[16];

		snprintf(k, sizeof(k), "%d 0 R", 4 + 2 * i);
		pos = wr_str(out, pos, k);
		pos = wr_str(out, pos, " ");
	}
	pos = wr_str(out, pos, "] /Count ");
	{
		char c[16];

		snprintf(c, sizeof(c), "%d", n);
		pos = wr_str(out, pos, c);
	}
	pos = wr_str(out, pos, " >>\nendobj\n");

	/* 3: the text font */
	off[3] = pos;
	pos = wr_str(out, pos,
		"3 0 obj\n<< /Type /Font /Subtype /Type1 /BaseFont /Courier"
		" /Encoding /WinAnsiEncoding >>\nendobj\n");

	for (i = 0; i < n; i++) {
		struct page *p = &d->pages[i];
		char num[256];

		/* page object */
		off[4 + 2 * i] = pos;
		snprintf(num, sizeof(num),
			 "%d 0 obj\n<< /Type /Page /Parent 2 0 R"
			 " /MediaBox [0 0 %d %d]\n",
			 4 + 2 * i, d->pw, d->ph);
		pos = wr_str(out, pos, num);
		if (p->image.n) {
			snprintf(num, sizeof(num),
				 " /Resources << /XObject << /Im0 %d 0 R >> >>\n",
				 img[i]);
			pos = wr_str(out, pos, num);
		} else {
			pos = wr_str(out, pos,
				 " /Resources << /Font << /F1 3 0 R >> >>\n");
		}
		snprintf(num, sizeof(num), " /Contents %d 0 R >>\nendobj\n",
			 5 + 2 * i);
		pos = wr_str(out, pos, num);

		/* content stream */
		off[5 + 2 * i] = pos;
		snprintf(num, sizeof(num), "%d 0 obj\n<< /Length %lu >>\nstream\n",
			 5 + 2 * i, (unsigned long)p->content.n);
		pos = wr_str(out, pos, num);
		pos = wr(out, pos, p->content.d, p->content.n);
		pos = wr_str(out, pos, "endstream\nendobj\n");
	}

	for (i = 0; i < n; i++) {
		struct page *p = &d->pages[i];
		char num[256];

		if (!img[i])
			continue;
		off[img[i]] = pos;
		snprintf(num, sizeof(num),
			 "%d 0 obj\n<< /Type /XObject /Subtype /Image"
			 " /Width %d /Height %d /ColorSpace %s"
			 " /BitsPerComponent 8 /Filter %s /Length %lu >>\nstream\n",
			 img[i], p->iw, p->ih, p->cs, p->filter,
			 (unsigned long)p->image.n);
		pos = wr_str(out, pos, num);
		pos = wr(out, pos, p->image.d, p->image.n);
		pos = wr_str(out, pos, "\nendstream\nendobj\n");
	}

	/* cross-reference table */
	{
		long xref = pos;
		char num[64];

		snprintf(num, sizeof(num), "xref\n0 %d\n", next);
		pos = wr_str(out, pos, num);
		pos = wr_str(out, pos, "0000000000 65535 f \n");
		for (i = 1; i < next; i++) {
			snprintf(num, sizeof(num), "%010ld 00000 n \n", off[i]);
			pos = wr_str(out, pos, num);
		}
		snprintf(num, sizeof(num),
			 "trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%ld\n%%%%EOF\n",
			 next, xref);
		pos = wr_str(out, pos, num);
	}

	free(off);
	free(img);
}

/* ------------------------------------------------------------------ */
/* image placement                                                    */

static void add_image_page(struct doc *d, int iw, int ih, const char *cs,
			   const char *filter, struct buf *data)
{
	int avail_w = d->pw - 2 * MARGIN_PT;
	int avail_h = d->ph - 2 * MARGIN_PT;
	double scale = 1.0;
	double sw, sh, x, y;
	struct page *p;

	if (iw > avail_w)
		scale = (double)avail_w / iw;
	if ((double)ih * scale > avail_h)
		scale = (double)avail_h / ih;

	sw = iw * scale;
	sh = ih * scale;
	x = (d->pw - sw) / 2.0;
	y = (d->ph - sh) / 2.0;

	p = new_page(d);
	p->image = *data;
	memset(data, 0, sizeof(*data));
	p->filter = filter;
	p->cs = cs;
	p->iw = iw;
	p->ih = ih;

	b_printf(&p->content, "q\n%.4f 0 0 %.4f %.4f %.4f cm\n/Im0 Do\nQ\n",
		 sw, sh, x, y);
}

/* ------------------------------------------------------------------ */

static unsigned char *slurp(FILE *fp, size_t *lenp)
{
	struct buf b = { 0 };
	unsigned char tmp[65536];
	size_t n;

	while ((n = fread(tmp, 1, sizeof(tmp), fp)) > 0)
		b_add(&b, tmp, n);
	if (ferror(fp))
		die("read failed: %s", strerror(errno));
	*lenp = b.n;
	return b.d ? b.d : xmalloc(0);
}

int main(int argc, char **argv)
{
	const char *opts = argc > 5 ? argv[5] : "";
	const char *path = argc > 6 ? argv[6] : NULL;
	char page[32];
	unsigned char *data;
	size_t len;
	FILE *fp;
	struct doc d;
	int i;

	(void)argc;
	memset(&d, 0, sizeof(d));
	parse_options(opts, page, sizeof(page));
	page_size(page, &d.pw, &d.ph);

	if (path) {
		fp = fopen(path, "rb");
		if (!fp)
			die("cannot open %s: %s", path, strerror(errno));
	} else {
		fp = stdin;
	}

	data = slurp(fp, &len);
	if (fp != stdin)
		fclose(fp);

	if (len == 0)
		die("empty input");

	if (len >= 8 && !memcmp(data, "\x89PNG\r\n\x1a\n", 8)) {
		struct buf z = { 0 };
		int w, h;

		fp = fmemopen(data, len, "rb");
		if (!fp)
			die("fmemopen failed");
		if (png_decode(fp, &z.d, &z.n, &w, &h) < 0)
			die("not a readable PNG (corrupt, or interlaced in a "
			    "way libpng cannot convert)");
		fclose(fp);
		free(data);
		add_image_page(&d, w, h, "/DeviceRGB", "/FlateDecode", &z);
	} else if (len >= 2 && data[0] == 0xff && data[1] == 0xd8) {
		struct jpeg_info ji;
		struct buf b = { 0 };

		if (jpeg_probe(data, len, &ji) < 0)
			die("not a readable JPEG (no SOF marker)");
		b.d = data;
		b.n = b.cap = len;
		switch (ji.comps) {
		case 1:
			add_image_page(&d, ji.w, ji.h, "/DeviceGray",
				       "/DCTDecode", &b);
			break;
		case 3:
			add_image_page(&d, ji.w, ji.h, "/DeviceRGB",
				       "/DCTDecode", &b);
			break;
		case 4:
			add_image_page(&d, ji.w, ji.h, "/DeviceCMYK",
				       "/DCTDecode", &b);
			break;
		default:
			die("unsupported JPEG with %d components", ji.comps);
		}
	} else if (len >= 4 && !memcmp(data, "%PDF", 4)) {
		/* Already PDF: copy through, no layout needed. */
		if (fwrite(data, 1, len, stdout) != len)
			die("write failed");
		free(data);
		return 0;
	} else if (len >= 2 && data[0] == '%' && data[1] == '!') {
		/* Already PostScript: pass it to the postscript rule. */
		if (fwrite(data, 1, len, stdout) != len)
			die("write failed");
		free(data);
		return 0;
	} else {
		text_add(&d, data, len);
		free(data);
	}

	if (d.npages == 0)
		die("nothing to print");

	write_pdf(stdout, &d);
	if (fflush(stdout) != 0)
		die("write failed: %s", strerror(errno));

	for (i = 0; i < d.npages; i++) {
		b_free(&d.pages[i].content);
		b_free(&d.pages[i].image);
	}
	free(d.pages);
	return 0;
}
