#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Hardware-free guard for the recovery LCD dashboard and the recovery DTB
# invariants.  The actual boot is hardware-verified (see the MF601 progress
# log T17/T18); this pins the source pieces those runs depended on.
#
#   bash tests/recovery-dashboard/run.sh

set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
INIT="$ROOT/msm89xx/recovery/irfs/init"
COLLECT="$ROOT/msm89xx/recovery/irfs/usr/sbin/lcd-recovery-collect"
BUILD="$ROOT/build-recovery.sh"

pass=0
fail=0
ok()  { pass=$((pass + 1)); printf '  ok   %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$*"; }

if sh -n "$INIT"; then ok "recovery /init passes sh -n"; else bad "recovery /init syntax error"; fi
if sh -n "$COLLECT"; then ok "lcd-recovery-collect passes sh -n"; else bad "lcd-recovery-collect syntax error"; fi
if bash -n "$BUILD"; then ok "build-recovery.sh passes bash -n"; else bad "build-recovery.sh syntax error"; fi

if [ -x "$COLLECT" ]; then ok "lcd-recovery-collect is executable"; else bad "lcd-recovery-collect is not executable"; fi

for pat in \
    'mount -t pstore pstore /sys/fs/pstore' \
    'lcd-recovery-collect' \
    'lcd-dashboard' \
    'lcd_banner' \
    'panel-mipi-dbi' \
    'ra_start_rate=-1'; do
    if grep -Fq -- "$pat" "$INIT"; then
        ok "/init contains: $pat"
    else
        bad "/init is missing: $pat"
    fi
done

for pat in \
    'top_left=signal' \
    'tile1=wifi' \
    'tile2=battery' \
    'tile3=cpu_temp' \
    'tile4=traffic' \
    'bottom_pages=ssid,key;ip,ssh;ps,edl' \
    'hostapd.conf' \
    'colour_order=rgb' \
    'icon_set=modern'; do
    if grep -Fq -- "$pat" "$COLLECT"; then
        ok "collector contains: $pat"
    else
        bad "collector is missing: $pat"
    fi
done

if grep -Fq 'RECOVERY_CMDLINE="earlycon ignore_loglevel console=tty0 console=ttyMSM0,115200 panic=5"' "$BUILD"; then
    ok "recovery cmdline binds console=tty0"
else
    bad "recovery cmdline does not bind console=tty0"
fi
if grep -Fq 'install_dashboard' "$BUILD"; then
    ok "build-recovery.sh copies the lcd-dashboard renderer"
else
    bad "build-recovery.sh does not copy lcd-dashboard"
fi
if grep -Fq 'irfs/usr/sbin/lcd-dashboard' "$ROOT/msm89xx/recovery/.gitignore"; then
    ok "copied lcd-dashboard binary is git-ignored"
else
    bad "copied lcd-dashboard binary is not git-ignored"
fi

RAMOOPS_PATCH="$ROOT/msm89xx/patches/893-arm64-dts-qcom-add-ramoops-to-uf02-uz801.patch"
if [ -f "$RAMOOPS_PATCH" ] &&
   grep -Fxq '893-arm64-dts-qcom-add-ramoops-to-uf02-uz801.patch' "$ROOT/msm89xx/patches/series"; then
    ok "uf02/uz801 ramoops patch is queued"
else
    bad "uf02/uz801 ramoops patch is missing or not queued"
fi
if grep -Fq 'ramoops@8db00000' "$RAMOOPS_PATCH" 2>/dev/null &&
   grep -Fq 'msm8916-generic-uf02.dts' "$RAMOOPS_PATCH" &&
   grep -Fq 'msm8916-yiming-uz801v3.dts' "$RAMOOPS_PATCH"; then
    ok "patch 893 adds ramoops to both uf02 and uz801"
else
    bad "patch 893 does not cover both missing boards"
fi

echo
echo "Passed: $pass, Failed: $fail"
[ "$fail" -eq 0 ]
