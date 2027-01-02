#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Hardware-free checks for the r2 shared-rootfs release build and the runtime
# board gating that makes one rootfs safe for every board.
#
#   bash tests/shared-rootfs/run.sh

set -u

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
pass=0
fail=0
ok()  { pass=$((pass + 1)); printf '  ok   %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$*"; }
check() {
    local label="$1"; shift
    if "$@"; then ok "$label"; else bad "$label"; fi
}
contains() {
    local pat="$1" file="$2"
    grep -Fq -- "$pat" "$file"
}
not_contains() {
    local pat="$1" file="$2"
    ! grep -Fq -- "$pat" "$file"
}

MK="$ROOT/msm89xx/image/msm8916.mk"
IMGMK="$ROOT/msm89xx/image/Makefile"
WF="$ROOT/.github/workflows/build-and-release.yml"
FLASH="$ROOT/msm89xx/image/flash.sh"

# ---- shared-rootfs image build ---------------------------------------------
check "multi-profile shared mode disables per-device system images" \
    contains 'IMAGES := boot.img $(if $(SHARED_ROOTFS),,system.img) sysupgrade.bin' "$IMGMK"
check "image Makefile builds one shared rootfs target" \
    contains 'install-images: $(SHARED_ROOTFS_IMAGE)' "$IMGMK"
check "shared system image has a stable board-neutral name" \
    contains 'SHARED_ROOTFS_IMAGE := $(BIN_DIR)/$(IMG_PREFIX)-shared-squashfs-system.img' "$MK"
check "shared image metadata lists every board compatible" \
    contains 'STICK_SUPPORTED_DEVICES :=' "$MK"
check "shared metadata uses late-bound STICK_SUPPORTED_DEVICES" \
    contains '$(SHARED_ROOTFS_IMAGE): SUPPORTED_DEVICES = $(STICK_SUPPORTED_DEVICES)' "$MK"

# ---- flash.sh consumes the shared rootfs -----------------------------------
check "flash.sh prefers the shared rootfs image" \
    contains "find_rootfs()" "$FLASH"
check "flash.sh keeps per-board rootfs fallback" \
    contains 'find_image "$dir" "*-squashfs-system.img"' "$FLASH"
check "flash.sh detects shared rootfs in update and migrate" \
    test "$(grep -c 'rootfs_path=$(find_rootfs "\.")' "$FLASH")" -eq 2

# ---- runtime gating for packages installed on every board ------------------
check "lcd-dashboard service gates on lcd feature" \
    contains 'board-profile has lcd' "$ROOT/packages/lcd-dashboard/files/lcd-dashboard.init"
check "lcd early boot gated by lcd feature" \
    contains 'board-profile has lcd' "$ROOT/msm89xx/base-files/lib/preinit/06_lcd_early_logo"
check "battery charge service gates on battery feature" \
    contains 'board-profile has battery' "$ROOT/packages/luci-app-battery/root/etc/init.d/battery-charge-limit"
check "battery LED service gates on battery feature" \
    contains 'board-profile has battery' "$ROOT/packages/luci-app-battery/root/etc/init.d/battery-led-monitor"
check "battery LuCI controller hides on non-battery boards" \
    contains 'board-profile has battery' "$ROOT/packages/luci-app-battery/root/usr/lib/lua/luci/controller/battery.lua"
for f in imsdcm.init ims-profile-watch.init 90-ufi-voice-services \
         ims-profile-setup ims-profile-watch hotplug.d/wwan/20-ims-profile volte-setup; do
    check "AP IMS gate present in $f" \
        contains 'board-profile has ap_ims' "$ROOT/packages/ufi-voice/files/$f"
done
for f in ims-profile.init ims-profile-setup hotplug.d/wwan/20-ims-profile; do
    check "native-IMS WDS profile does not depend on battery in $f" \
        not_contains 'board-profile has battery' "$ROOT/packages/ufi-voice/files/$f"
done
check "ims-profile init does not block rcS waiting for the modem" \
    contains '( /usr/sbin/ims-profile-setup ) </dev/null >/dev/null 2>&1 &' \
    "$ROOT/packages/ufi-voice/files/ims-profile.init"
check "ims-profile setup serialises init and hotplug runs" \
    contains 'LOCK=/var/run/ims-profile.lock' \
    "$ROOT/packages/ufi-voice/files/ims-profile-setup"
check "USB host fallback service gates on usb_host_fallback feature" \
    contains 'board-profile has usb_host_fallback' \
    "$ROOT/packages/uci-usb-gadget/files/usb-host-fallback.init"
check "USB host fallback service is opt-in" \
    contains 'usbgadget.usb.host_fallback' \
    "$ROOT/packages/uci-usb-gadget/files/usb-host-fallback.init"
check "UF896 opts into usb_host_fallback" \
    contains '"usb_host_fallback"' "$ROOT/msm89xx/boards/uf896.json"
for f in hfp-ag.init ufi-voiced.init 91-ufi-voice-asterisk ufi-voice-asterisk-apply; do
    check "voice gate present in $f" \
        contains 'board-profile has voice' "$ROOT/packages/ufi-voice/files/$f"
done
check "ufivoice.config has no global volte default" \
    not_contains 'option volte' "$ROOT/packages/ufi-voice/files/ufivoice.config"
check "uci-defaults seeds AP IMS off on ap_ims boards" \
    contains "uci set ufivoice.main.volte='0'" "$ROOT/packages/ufi-voice/files/90-ufi-voice-services"
check "uci-defaults seeds VoLTE on for native-IMS boards" \
    contains "uci set ufivoice.main.volte='1'" "$ROOT/packages/ufi-voice/files/90-ufi-voice-services"
check "ufi-voice-apply gates AP IMS on ap_ims" \
    contains 'board-profile has ap_ims' "$ROOT/packages/ufi-voice/files/ufi-voice-apply"
check "battery boards do not get ap_ims" \
    not_contains '"ap_ims"' "$ROOT/msm89xx/boards/mifib-v12.json"
check "hmuf02v5 (no native IMS) gets ap_ims" \
    contains '"ap_ims"' "$ROOT/msm89xx/boards/hmuf02v5.json"
for b in jz0145 uf02 uf896 ufi001b ufi001c ufi003 uz801; do
    check "$b native-IMS board does not get ap_ims" \
        not_contains '"ap_ims"' "$ROOT/msm89xx/boards/$b.json"
done
check "MF601 has no board-specific wcn36xx workaround package" \
    not_contains 'wcn36xx-mf601' "$ROOT/msm89xx/boards/mf601stc-v02.json"
check "runtime profile database has no wcn36xx-mf601 entry" \
    not_contains 'wcn36xx-mf601' "$ROOT/msm89xx/base-files/usr/share/board-profiles.sh"
check "wcn36xx-mf601 package directory removed" \
    test ! -e "$ROOT/packages/wcn36xx-mf601"
check "recovery image keeps default wcn36xx RA start rate" \
    not_contains 'ra_start_rate=-1' "$ROOT/msm89xx/recovery/irfs/init"

# ---- release pipeline ------------------------------------------------------
check "release workflow has a single shared-rootfs build job" \
    not_contains 'matrix:' "$WF"
check "release calls build-all" \
    contains 'run: ./build.sh build-all' "$WF"
check "release stages one shared system image and skips stale per-board ones" \
    contains 'name.endswith("-squashfs-system.img")' "$WF"
check "release checksums include the shared rootfs" \
    contains '*-shared-squashfs-system.img' "$WF"
check "build.sh build-all is not labelled experimental" \
    not_contains 'Experimental:' "$ROOT/build.sh"

echo
printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
