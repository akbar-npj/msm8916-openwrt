#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Hardware-free test for lcd-dashboard 16bpp RGB565 support.
#
# Compiles the C source with a small harness that exercises the pixel()
# function against a synthetic framebuffer, verifying that both 32bpp XRGB8888
# and 16bpp RGB565 write pixels correctly.  No real /dev/fb0 required.
#
#   bash tests/lcd-dashboard/run.sh [--self-check]

set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SRC="$ROOT/packages/lcd-dashboard/src/lcd-dashboard.c"
SELF_CHECK=0
[ "${1:-}" = "--self-check" ] && SELF_CHECK=1

pass=0
fail=0
ok()  { pass=$((pass + 1)); printf '  ok   %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$*"; }

# --------------------------------------------------------------------------
# Fixture: compile the source with a test harness that replaces main()
# --------------------------------------------------------------------------

make_harness() {
	T=$(mktemp -d /tmp/lcd-dashboard-test.XXXXXX)

	# Copy the source; rename its main() so the harness can define its own
	sed 's/^int main(int argc, char \*\*argv)$/int dashboard_real_main(int argc, char **argv)/' \
		"$SRC" > "$T/lcd-dashboard.c"
	cp "$(dirname "$SRC")/lcd-dashboard-font.h" "$(dirname "$SRC")/lcd-dashboard-icons.h" "$T/"

	cat > "$T/test.c" <<'EOF'
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <sys/mman.h>

/* Make the dashboard's statics visible to this file's tests */
#define static
#define inline

/* Include the dashboard source */
#include "lcd-dashboard.c"
#undef static
#undef inline

/* Test globals we can set from outside */
extern uint8_t *fb;
extern int fb_fd;
extern struct fb_var_screeninfo vinfo;
extern struct fb_fix_screeninfo finfo;
extern int rotation;
extern int colour_order_rgb;

/* Our test buffer and fake fb_var/fb_fix */
static uint8_t test_fb[128 * 128 * 4]; /* large enough for either format */
static struct fb_var_screeninfo test_vinfo;
static struct fb_fix_screeninfo test_finfo;

int test_pixel(int x, int y, uint32_t col)
{
	/* Set up the fake fb structures */
	fb = test_fb;
	fb_fd = -1;  /* not used by pixel() */
	vinfo = test_vinfo;
	finfo = test_finfo;
	colour_order_rgb = 0;
	rotation = 0;

	/* Draw one pixel */
	pixel(x, y, col);

	return 0;
}

uint16_t test_read16(int x, int y)
{
	size_t off = (size_t)y * finfo.line_length + (size_t)x * 2;
	return *(uint16_t *)(test_fb + off);
}

uint32_t test_read32(int x, int y)
{
	size_t off = (size_t)y * finfo.line_length + (size_t)x * 4;
	return *(uint32_t *)(test_fb + off);
}

/* Force pixel() to be emitted by taking its address */
static void (*force_pixel_ref)(int, int, uint32_t) = pixel;

int main(void)
{
	int rc = 0;

	/* Test 1: 32bpp, red pixel (0xff0000) at (0,0) */
	memset(test_fb, 0, sizeof(test_fb));
	test_vinfo.bits_per_pixel = 32;
	test_finfo.line_length = 128 * 4;
	test_pixel(0, 0, 0xff0000);
	/* BGR order: expected 0x000000ff */
	if (test_read32(0, 0) != 0x000000ff) {
		printf("FAIL: 32bpp red pixel wrong\n");
		rc = 1;
	}

	/* Test 2: 16bpp, red pixel (0xff0000) at (1,2) */
	memset(test_fb, 0, sizeof(test_fb));
	test_vinfo.bits_per_pixel = 16;
	test_finfo.line_length = 128 * 2;
	test_pixel(1, 2, 0xff0000);
	/* BGR swap: 0xff0000 -> 0x0000ff (blue)
	 * RGB565: R=0, G=0, B=0xff -> (0xff >> 3) = 0x1f -> 0x001f */
	uint16_t got = test_read16(1, 2);
	if (got != 0x001f) {
		printf("FAIL: 16bpp red pixel wrong (got 0x%04x, want 0x001f)\n", got);
		rc = 1;
	}

	/* Test 3: 16bpp, green pixel (0x00ff00) at (5,5) */
	memset(test_fb, 0, sizeof(test_fb));
	test_vinfo.bits_per_pixel = 16;
	test_finfo.line_length = 128 * 2;
	test_pixel(5, 5, 0x00ff00);
	/* BGR swap: green unchanged (0x00ff00)
	 * RGB565: R=0, G=0xff -> (0xff >> 2) = 0x3f = 111111, shifted to bits 10-5: 0x3f << 5 = 0x07e0
	 *         B=0 -> 0
	 * Result: 0x07e0 (standard RGB565 green)
	 */
	got = test_read16(5, 5);
	if (got != 0x07e0) {
		printf("FAIL: 16bpp green pixel wrong (got 0x%04x, want 0x07e0)\n", got);
		rc = 1;
	}

	/* Test 4: 16bpp, blue pixel (0x0000ff) at (10,10) */
	memset(test_fb, 0, sizeof(test_fb));
	test_vinfo.bits_per_pixel = 16;
	test_finfo.line_length = 128 * 2;
	test_pixel(10, 10, 0x0000ff);
	/* BGR swap: 0x0000ff -> 0xff0000 (red)
	 * RGB565: R=0xff -> (0xff >> 3) = 0x1f = 11111, shifted to bits 15-11: 0x1f << 11 = 0xf800
	 *         G=0, B=0
	 * Result: 0xf800 (standard RGB565 red)
	 */
	got = test_read16(10, 10);
	if (got != 0xf800) {
		printf("FAIL: 16bpp blue pixel wrong (got 0x%04x, want 0xf800)\n", got);
		rc = 1;
	}

	/* Test 5: 16bpp, white (0xffffff) at (127,127) */
	memset(test_fb, 0, sizeof(test_fb));
	test_vinfo.bits_per_pixel = 16;
	test_finfo.line_length = 128 * 2;
	test_pixel(127, 127, 0xffffff);
	/* BGR swap: white unchanged (0xffffff)
	 * RGB565: R=0xff, G=0xff, B=0xff
	 *   R: (0xff >> 3) = 0x1f, << 11 = 0xf800
	 *   G: (0xff >> 2) = 0x3f, << 5 = 0x07e0
	 *   B: (0xff >> 3) = 0x1f, = 0x001f
	 *   OR: 0xf800 | 0x07e0 | 0x001f = 0xffff
	 */
	got = test_read16(127, 127);
	if (got != 0xffff) {
		printf("FAIL: 16bpp white pixel wrong (got 0x%04x, want 0xffff)\n", got);
		rc = 1;
	}

	/* Test 6: 16bpp, arbitrary colour 0x123456 at (64,64) */
	memset(test_fb, 0, sizeof(test_fb));
	test_vinfo.bits_per_pixel = 16;
	test_finfo.line_length = 128 * 2;
	test_pixel(64, 64, 0x123456);
	/* BGR swap: 0x123456 -> 0x563412
	 * RGB565: R=0x56, G=0x34, B=0x12
	 *   R: (0x56 >> 3) = 0x0a, << 11 = 0x5000
	 *   G: (0x34 >> 2) = 0x0d, << 5 = 0x01a0
	 *   B: (0x12 >> 3) = 0x02, kept at 0 = 0x0002
	 *   OR: 0x5000 | 0x01a0 | 0x0002 = 0x51a2
	 */
	got = test_read16(64, 64);
	if (got != 0x51a2) {
		printf("FAIL: 16bpp arbitrary colour pixel wrong (got 0x%04x, want 0x51a2)\n", got);
		rc = 1;
	}

	/* Test 7: space glyphs carry an advance, not the height field. */
	if (lcd_font_small.ascii[' ' - 0x20].advance != 3 ||
	    lcd_font_large.ascii[' ' - 0x20].advance != 6 ||
	    lcd_font_tile.ascii[' ' - 0x20].advance != 4) {
		printf("FAIL: space advance wrong (small=%u tile=%u large=%u)\n",
		       lcd_font_small.ascii[' ' - 0x20].advance,
		       lcd_font_tile.ascii[' ' - 0x20].advance,
		       lcd_font_large.ascii[' ' - 0x20].advance);
		rc = 1;
	}

	return rc;
}
EOF

	# Compile the test harness
	gcc -o "$T/test" "$T/test.c" -Wall -Wno-unused-function || {
		bad "compile failed"
		rm -rf "$T"
		exit 1
	}

	echo "$T"
}

# --------------------------------------------------------------------------
# Main test runner
# --------------------------------------------------------------------------

main() {
	echo "Testing lcd-dashboard 16bpp RGB565 support..."

	T=$(make_harness)
	if [ $? -ne 0 ]; then
		bad "harness setup failed"
		return
	fi

	# Run the compiled test
	if "$T/test"; then
		ok "pixel format tests passed"
	else
		bad "pixel format tests failed"
	fi

	# Daemon startup paint: lcd-dashboardd must collect+render once BEFORE
	# the first sleep, so the panel shows real data (not stale/blank fb0)
	# the moment lcd-control lights it.  Regression: the port dropped this
	# paint and the board came up lit with no dashboard.
	DAEMON="$ROOT/packages/lcd-dashboard/files/lcd-dashboardd"
	if grep -qE '^paint$' "$DAEMON" && grep -q 'while true' "$DAEMON"; then
		paint_ln=$(grep -nE '^paint$' "$DAEMON" | head -1 | cut -d: -f1)
		loop_ln=$(grep -n 'while true' "$DAEMON" | head -1 | cut -d: -f1)
		if [ "$paint_ln" -lt "$loop_ln" ]; then
			ok "dashboardd paints immediately before first loop iteration"
		else
			bad "dashboardd startup paint is inside the loop (panel comes up blank)"
		fi
	else
		bad "dashboardd has no startup paint call"
	fi
	# The paint must be a collect+render pair, not a render of stale data.
	if grep -A 3 '^paint() {' "$DAEMON" | grep -q 'COLLECT' && \
	   grep -A 3 '^paint() {' "$DAEMON" | grep -q 'RENDER'; then
		ok "startup paint collects then renders"
	else
		bad "startup paint() does not collect+render"
	fi
	if grep -Fq 'migrate_board_colour_order' "$DAEMON" && \
	   grep -Fq 'colour_order_defaults' "$DAEMON"; then
		ok "dashboardd migrates the MF601 RGB colour-order default"
	else
		bad "dashboardd has no MF601 RGB colour-order migration"
	fi
	if grep -Fq 'migrate_bright_red' "$DAEMON" && \
	   grep -Fq 'color_tile_red_defaults' "$DAEMON"; then
		ok "dashboardd migrates the old dark red tile colour"
	else
		bad "dashboardd has no bright-red migration"
	fi

	# Clean up
	rm -rf "$T"

	# Summary
	echo ""
	printf 'Passed: %d\n' "$pass"
	printf 'Failed: %d\n' "$fail"

	[ "$fail" -eq 0 ] && return 0 || return 1
}

main "$@"