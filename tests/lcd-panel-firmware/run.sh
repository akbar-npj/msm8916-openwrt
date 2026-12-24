#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Regression test: the MF601STC_V02 panel firmware blob must ship in the
# image. The DT node (patch 889) uses
#   compatible = "st7735s-128128", "panel-mipi-dbi-spi";
# and panel-mipi-dbi-spi loads its init command sequence from
# /lib/firmware/st7735s-128128.bin (the compatible string, with a ".bin"
# suffix). The driver is a module precisely so it probes after the rootfs
# is mounted (msm89xx/modules.mk). If the blob is missing, the probe fails
# at ~85 s ("Direct firmware load for st7735s-128128.bin failed with error
# -2"), no /dev/fb0 is created, and the dashboard can never paint -- even
# though the module, the DTS node and the dashboard package are all present.
# The blob was dropped when the board was ported to origin/main (PR #251);
# this test pins it back.
#
# Asserts:
#   - the blob exists at msm89xx/base-files/lib/firmware/st7735s-128128.bin
#   - it is exactly the proven 140-byte blob from E17 (sha256 pinned)
#   - it starts with the "MIPI DBI" magic (the panel-mipi-dbi format)
#   - the mf601stc-v02 device block selects kmod-drm-panel-mipi-dbi
#   - patch 889 (the DT node) is queued in msm89xx/patches/series
#   - the blob sits in the msm89xx/base-files tree that build.sh syncs into
#     openwrt/target/linux/msm89xx (OpenWrt copies target base-files into the
#     rootfs wholesale) -- else the blob would sit in the repo but never ship
#
#   bash tests/lcd-panel-firmware/run.sh

set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
BLOB="$ROOT/msm89xx/base-files/lib/firmware/st7735s-128128.bin"
EXPECTED_SHA256="b45878f3da42157aa7ce441a0bb6c4256b16f1fc6be413afbe5549412451f3b9"
EXPECTED_SIZE=140
EXPECTED_MAGIC="4d 49 50 49 20 44 42 49" # "MIPI DBI"

pass=0
fail=0
ok()  { pass=$((pass + 1)); printf '  ok   %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$*"; }

# --------------------------------------------------------------------------
# 1. Blob presence, size and content
# --------------------------------------------------------------------------

if [ -f "$BLOB" ]; then
	ok "blob exists: msm89xx/base-files/lib/firmware/st7735s-128128.bin"
else
	bad "blob MISSING: msm89xx/base-files/lib/firmware/st7735s-128128.bin"
fi

# A blob that exists only on disk (e.g. copied by hand) is invisible to a
# fresh clone. It must be tracked in git.
if git -C "$ROOT" ls-files --error-unmatch \
		"msm89xx/base-files/lib/firmware/st7735s-128128.bin" >/dev/null 2>&1; then
	ok "blob is tracked in git (fresh clones get it)"
else
	bad "blob is NOT tracked in git - fresh clones will lack it"
fi

if [ -f "$BLOB" ]; then
	size=$(stat -c %s "$BLOB")
	if [ "$size" = "$EXPECTED_SIZE" ]; then
		ok "blob size is $EXPECTED_SIZE bytes"
	else
		bad "blob size is $size, expected $EXPECTED_SIZE"
	fi

	magic=$(od -An -tx1 -N 8 "$BLOB" | tr -s ' ' | sed 's/^ //; s/ $//')
	if [ "$magic" = "$EXPECTED_MAGIC" ]; then
		ok "blob starts with 'MIPI DBI' magic"
	else
		bad "blob magic is '$magic', expected '$EXPECTED_MAGIC'"
	fi

	actual=$(sha256sum "$BLOB" | awk '{print $1}')
	if [ "$actual" = "$EXPECTED_SHA256" ]; then
		ok "blob sha256 matches the proven E17 blob"
	else
		bad "blob sha256 $actual, expected $EXPECTED_SHA256"
	fi
else
	bad "cannot check size/magic/sha256: blob missing"
fi

# --------------------------------------------------------------------------
# 2. Driver module selected for mf601stc-v02
# --------------------------------------------------------------------------

if sed -n '/define Device\/generic-mf601stc-v02/,/^endef/p' \
		"$ROOT/msm89xx/image/msm8916.mk" | grep -qw "kmod-drm-panel-mipi-dbi"; then
	ok "mf601stc-v02 DEVICE_PACKAGES includes kmod-drm-panel-mipi-dbi"
else
	bad "mf601stc-v02 DEVICE_PACKAGES does NOT include kmod-drm-panel-mipi-dbi"
fi

# --------------------------------------------------------------------------
# 3. DT node patch queued (the node that names the firmware file)
# --------------------------------------------------------------------------

if grep -qx "889-arm64-dts-qcom-add-msm8916-generic-mf601stc-v02.patch" \
		"$ROOT/msm89xx/patches/series"; then
	ok "patch 889 (panel DT node) is queued in msm89xx/patches/series"
else
	bad "patch 889 is NOT queued in msm89xx/patches/series"
fi

# --------------------------------------------------------------------------
# 4. base-files tree is the one synced into the build (rootfs source)
# --------------------------------------------------------------------------

# build.sh syncs "msm89xx:target/linux/msm89xx"; the blob must live under
# msm89xx/base-files (not elsewhere in the repo) so the copy picks it up.
case "$BLOB" in
	"$ROOT"/msm89xx/base-files/lib/firmware/st7735s-128128.bin)
		ok "blob lives in the synced msm89xx/base-files/lib/firmware tree"
		;;
	*)
		bad "blob path is not under msm89xx/base-files/lib/firmware"
		;;
esac

if grep -q '"msm89xx:target/linux/msm89xx"' "$ROOT/build.sh"; then
	ok "build.sh syncs msm89xx/ into openwrt/target/linux/msm89xx"
else
	bad "build.sh does not sync msm89xx/ into openwrt/target/linux/msm89xx"
fi

echo
echo "Passed: $pass, Failed: $fail"
[ "$fail" -eq 0 ]
