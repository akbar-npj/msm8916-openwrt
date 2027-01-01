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
    'panel-mipi-dbi'; do
    if grep -Fq -- "$pat" "$INIT"; then
        ok "/init contains: $pat"
    else
        bad "/init is missing: $pat"
    fi
done
if grep -Fq 'ra_start_rate=-1' "$INIT"; then
    bad "/init still forces the MF601 ra_start_rate=-1 workaround"
else
    ok "/init keeps the default wcn36xx RA start rate"
fi

for pat in \
    'top_left=ap' \
    'top_right=operator' \
    'tile1=wifi' \
    'tile2=battery' \
    'tile3=cpu_temp' \
    'tile4=svc' \
    'bottom_pages=ssid,key;ip,ssh;ps,edl' \
    'svc=${pstore_count}LOG' \
    'hostapd.conf' \
    'colour_order=rgb' \
    'mf601stc-v02|jz08c-v50|mf800b-lcd) colour_order=rgb' \
    'icon_set=modern'; do
    if grep -Fq -- "$pat" "$COLLECT"; then
        ok "collector contains: $pat"
    else
        bad "collector is missing: $pat"
    fi
done
if grep -qE '(^|[[:space:]])(sim=|signal=|sms_unread=|call_active=|vpn=|tile4=traffic)' "$COLLECT"; then
    bad "collector still emits SIM/cellular/traffic dashboard state"
else
    ok "collector emits no SIM/cellular/traffic dashboard state"
fi

if grep -Fq 'RECOVERY_CMDLINE="earlycon ignore_loglevel console=tty0 console=ttyMSM0,115200 panic=5 init_on_alloc=1 init_on_free=1"' "$BUILD"; then
    ok "recovery cmdline binds console=tty0 and zeroes heap allocations"
else
    bad "recovery cmdline missing console=tty0 or heap init"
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

for pat in \
    'pwrkey-monitor' \
    '/usr/sbin/lcd-control start' \
    'lcd-dashboardd' \
    'seek=2047' \
    'mmcblk0p16'; do
    if grep -Fq -- "$pat" "$INIT"; then
        ok "/init contains: $pat"
    else
        bad "/init is missing: $pat"
    fi
done

for pat in \
    'install_power' \
    'etc/rc.button/power' \
    'sbin/pwrkey-monitor' \
    'usr/sbin/lcd-control' \
    'usr/bin/board-profile' \
    'usr/share/board-profiles.sh'; do
    if grep -Fq -- "$pat" "$BUILD"; then
        ok "build-recovery.sh contains: $pat"
    else
        bad "build-recovery.sh is missing: $pat"
    fi
done

LCD_CONTROL="$ROOT/msm89xx/base-files/usr/sbin/lcd-control"
if grep -Fq 'board-profile get lcd_timeout' "$LCD_CONTROL" &&
   grep -Fq 'default_timeout' "$LCD_CONTROL" &&
   grep -Fq '"lcd_timeout": "60"' "$ROOT/msm89xx/boards/mf601stc-v02.json"; then
    ok "lcd-control gets 60 s for mf601stc-v02 from the board profile"
else
    bad "lcd-control has no 60 s recovery fallback"
fi
if grep -Fq 'lcd-dashboardd' "$ROOT/msm89xx/recovery/irfs/usr/sbin/lcd-dashboardd" &&
   grep -Fq '!= 0' "$ROOT/msm89xx/recovery/irfs/usr/sbin/lcd-dashboardd"; then
    ok "recovery dashboardd process is killable and skips blanked panel"
else
    bad "recovery dashboardd process contract broken"
fi

if grep -Fq 'reboot-bootloader' "$INIT"; then
    ok "/init mentions reboot-bootloader"
else
    bad "/init does not mention reboot-bootloader"
fi
if [ -x "$ROOT/msm89xx/recovery/irfs/sbin/reboot-bootloader" ] &&
   grep -Fq '/sbin/reboot-mode-raw bootloader' "$ROOT/msm89xx/recovery/irfs/sbin/reboot-bootloader"; then
    ok "recovery reboot-bootloader wrapper invokes bootloader mode"
else
    bad "recovery reboot-bootloader wrapper missing or wrong mode"
fi
if grep -Fq 'fastboot)' "$ROOT/msm89xx/recovery/irfs/www/cgi-bin/power" &&
   grep -Fq '/sbin/reboot-bootloader' "$ROOT/msm89xx/recovery/irfs/www/cgi-bin/power"; then
    ok "recovery web power CGI supports fastboot"
else
    bad "recovery web power CGI has no fastboot action"
fi
if grep -Fq 'b-fastboot' "$ROOT/msm89xx/recovery/irfs/www/index.html" &&
   grep -Fq 'Reboot to Fastboot' "$ROOT/msm89xx/recovery/irfs/www/index.html" &&
   grep -Fq 'power("fastboot"' "$ROOT/msm89xx/recovery/irfs/www/index.html"; then
    ok "recovery web UI exposes Reboot to Fastboot"
else
    bad "recovery web UI is missing Reboot to Fastboot"
fi

RESET_CGI="$ROOT/msm89xx/recovery/irfs/www/cgi-bin/reset"
if [ -x "$RESET_CGI" ] && sh -n "$RESET_CGI"; then
    ok "recovery reset CGI is executable and passes sh -n"
else
    bad "recovery reset CGI missing, not executable or syntax error"
fi
if grep -Fq 'find_part rootfs_data' "$RESET_CGI" &&
   grep -Fq 'dd if=/dev/zero of="$data"' "$RESET_CGI" &&
   grep -Fq 'conv=fsync' "$RESET_CGI" &&
   grep -Fq '/bin/reboot' "$RESET_CGI"; then
    ok "recovery reset CGI erases rootfs_data and reboots"
else
    bad "recovery reset CGI does not erase/reboot correctly"
fi
if grep -Fq 'b-reset' "$ROOT/msm89xx/recovery/irfs/www/index.html" &&
   grep -Fq 'Reset to defaults' "$ROOT/msm89xx/recovery/irfs/www/index.html" &&
   grep -Fq '"/cgi-bin/reset"' "$ROOT/msm89xx/recovery/irfs/www/index.html" &&
   grep -Fq 'No firmware is flashed' "$ROOT/msm89xx/recovery/irfs/www/index.html"; then
    ok "recovery web UI exposes Reset to defaults (no flash)"
else
    bad "recovery web UI is missing Reset to defaults"
fi
INFO_CGI="$ROOT/msm89xx/recovery/irfs/www/cgi-bin/info"
if sh -n "$INFO_CGI" &&
   grep -Fq 'runtime_board' "$INFO_CGI" &&
   grep -Fq '"board":"%s"' "$INFO_CGI" &&
   grep -Fq 'id="part-card" hidden' "$ROOT/msm89xx/recovery/irfs/www/index.html" &&
   grep -Fq 'board.split(",").includes("mf800b-lcd")' "$ROOT/msm89xx/recovery/irfs/www/index.html"; then
    ok "recovery web UI hides the raw partition card for mf800b-lcd"
else
    bad "recovery web UI still offers raw partition writes for mf800b-lcd"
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
