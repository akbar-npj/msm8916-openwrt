#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Hardware-free guard for fast LCD boot text:
#   - panel-mipi-dbi is a boot-stage kmod (modules-boot.d, loaded before
#     preinit's failsafe wait) so fb0/fbcon appear at ~2.4 s not ~14 s
#   - /lib/preinit/06_lcd_early_logo creates /dev/fb0 in preinit's tmpfs and
#     paints the OpenWrt logo as soon as fb0 exists, before lighting the panel
#   - recovery loads panel-mipi-dbi first and starts its LCD renderer before
#     USB gadget / network setup.
#
#   bash tests/lcd-early-boot/run.sh

set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
MODULES="$ROOT/msm89xx/modules.mk"
HOOK="$ROOT/msm89xx/base-files/lib/preinit/06_lcd_early_logo"
RINIT="$ROOT/msm89xx/recovery/irfs/init"

pass=0
fail=0
ok()  { pass=$((pass + 1)); printf '  ok   %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$*"; }

if sed -n '/define KernelPackage\/drm-panel-mipi-dbi/,/^endef/p' "$MODULES" |
   grep -q 'AUTOLOAD:=$(call AutoLoad,10,panel-mipi-dbi,1)'; then
    ok "panel-mipi-dbi loads from /etc/modules-boot.d"
else
    bad "panel-mipi-dbi is not a boot-stage module"
fi

if [ -x "$HOOK" ]; then
    ok "early logo preinit hook is executable"
else
    bad "early logo preinit hook missing or not executable"
fi
for pat in \
    'boot_hook_add preinit_main lcd_early_logo' \
    'mknod /dev/fb0 c' \
    'lcd-dashboard --logo 0 en' \
    '/sys/class/graphics/fb0' \
    'backlight'; do
    if grep -Fq -- "$pat" "$HOOK" 2>/dev/null; then
        ok "hook contains: $pat"
    else
        bad "hook missing: $pat"
    fi
done

if grep -Fq 'panel-mipi-dbi mdt_loader qcom_common qcom_pil_info qcom_wcnss_pil' "$RINIT"; then
    ok "recovery loads panel-mipi-dbi first in its module loop"
else
    bad "recovery module loop does not put panel-mipi-dbi first"
fi
lcd_ln=$(grep -n '^# Backlight + LCD status as soon as' "$RINIT" | head -1 | cut -d: -f1)
gadget_ln=$(grep -n '^G=/sys/kernel/config/usb_gadget/g1' "$RINIT" | head -1 | cut -d: -f1)
if [ -n "$lcd_ln" ] && [ -n "$gadget_ln" ] && [ "$lcd_ln" -lt "$gadget_ln" ]; then
    ok "recovery starts LCD renderer before USB gadget setup"
else
    bad "recovery LCD renderer starts after USB gadget setup"
fi
paint_ln=$(grep -n '/usr/sbin/lcd-dashboard >/dev/null 2>&1' "$RINIT" | head -1 | cut -d: -f1)
ctl_ln=$(grep -n '/usr/sbin/lcd-control start' "$RINIT" | head -1 | cut -d: -f1)
if [ -n "$paint_ln" ] && [ -n "$ctl_ln" ] && [ "$paint_ln" -lt "$ctl_ln" ]; then
    ok "recovery paints the first frame before lighting the backlight"
else
    bad "recovery lights backlight before first frame"
fi

echo
echo "Passed: $pass, Failed: $fail"
[ "$fail" -eq 0 ]
