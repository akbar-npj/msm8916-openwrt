#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Hardware-free pixel-format test for lcd-dashboard.
#
# Compiles the renderer with a small harness and checks pixel() on a synthetic
# framebuffer for 32bpp XRGB8888 (st7735r) and 16bpp RGB565 (panel-mipi-dbi),
# in both BGR and RGB panel colour order.  No /dev/fb0 is required.
#
#   bash tests/lcd-dashboard/run.sh

set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SRC="$ROOT/packages/lcd-dashboard/src/lcd-dashboard.c"

pass=0
fail=0
ok()  { pass=$((pass + 1)); printf '  ok   %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$*"; }

if [ ! -f "$SRC" ]; then
	bad "missing $SRC"
	exit 1
fi

T=$(mktemp -d /tmp/lcd-dashboard-test.XXXXXX) || exit 1
trap 'rm -rf "$T"' EXIT

# Rename the renderer's main() so the harness can define its own.
sed 's/^int main(int argc, char \*\*argv)$/int dashboard_real_main(int argc, char **argv)/' \
	"$SRC" > "$T/lcd-dashboard.c"

cat > "$T/test.c" <<'EOF'
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <sys/mman.h>

/* Same translation unit, so the renderer's static functions are visible. */
#include "lcd-dashboard.c"

static uint8_t test_fb[132 * 132 * 4];
static struct fb_var_screeninfo test_vinfo;
static struct fb_fix_screeninfo test_finfo;

static int failures;

static void reset_fb(int bpp, int line_length)
{
	memset(test_fb, 0, sizeof(test_fb));
	memset(&test_vinfo, 0, sizeof(test_vinfo));
	memset(&test_finfo, 0, sizeof(test_finfo));
	test_vinfo.bits_per_pixel = bpp;
	test_finfo.line_length = line_length;
	fb = test_fb;
	fb_fd = -1;
	vinfo = test_vinfo;
	finfo = test_finfo;
	colour_order_rgb = 0;
	rotation = 0;
}

static void check_pixel(const char *name, int x, int y, uint32_t colour,
			int bpp, int rgb_order, uint32_t want)
{
	reset_fb(bpp, 132 * (bpp / 8));
	colour_order_rgb = rgb_order;
	pixel(x, y, colour);
	uint32_t got = bpp == 16
		? ((uint16_t *)(test_fb + (size_t)y * finfo.line_length))[x]
		: ((uint32_t *)(test_fb + (size_t)y * finfo.line_length))[x];
	if (got != want) {
		printf("FAIL: %s (got 0x%x, want 0x%x)\n", name, got, want);
		failures++;
	}
}

int main(void)
{
	/* 32bpp XRGB8888, BGR panel: red and blue swap. */
	check_pixel("32bpp BGR red", 0, 0, 0xff0000, 32, 0, 0x000000ff);
	check_pixel("32bpp BGR stride", 64, 127, 0x123456, 32, 0, 0x563412);
	/* 32bpp RGB panel: passes through unchanged. */
	check_pixel("32bpp RGB red", 1, 1, 0xff0000, 32, 1, 0x00ff0000);

	/* 16bpp RGB565, BGR panel: swap first, then pack R5/G6/B5. */
	check_pixel("16bpp BGR red", 1, 2, 0xff0000, 16, 0, 0x001f);
	check_pixel("16bpp BGR green", 5, 5, 0x00ff00, 16, 0, 0x07e0);
	check_pixel("16bpp BGR blue", 10, 10, 0x0000ff, 16, 0, 0xf800);
	check_pixel("16bpp BGR arbitrary", 64, 64, 0x123456, 16, 0, 0x51a2);
	check_pixel("16bpp BGR white edge", 127, 127, 0xffffff, 16, 0, 0xffff);
	/* 16bpp RGB panel: no swap, so red packs as 0xf800. */
	check_pixel("16bpp RGB red", 3, 4, 0xff0000, 16, 1, 0xf800);

	/* Out-of-bounds pixels must not touch the buffer. */
	reset_fb(16, 132 * 2);
	memset(test_fb, 0xa5, sizeof(test_fb));
	pixel(-1, 0, 0xffffff);
	pixel(0, -1, 0xffffff);
	pixel(128, 0, 0xffffff);
	pixel(0, 128, 0xffffff);
	for (size_t i = 0; i < sizeof(test_fb); i++) {
		if (test_fb[i] != 0xa5) {
			printf("FAIL: out-of-bounds pixel changed framebuffer\n");
			failures++;
			break;
		}
	}

	return failures ? 1 : 0;
}
EOF

if ! gcc -o "$T/test" "$T/test.c" -Wall -Wno-unused-function; then
	bad "compile failed"
	exit 1
fi

if "$T/test"; then
	ok "pixel format tests passed"
else
	bad "pixel format tests failed"
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
