#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Hardware-free guard for the MSM8916 PM8916 PS_HOLD reset-type fix:
#   - normal restart must program PON_PS_HOLD_RESET_CTL to HARD_RESET (0x07)
#     before dropping PS_HOLD, matching lk2nd's reboot_device() for normal
#     reboots; WARM (0x01) resets the MSM but not all PMIC/SoC peripherals, so
#     live modem/WCNSS state can survive and corrupt the next boot
#   - poweroff must program SHUTDOWN explicitly rather than inheriting state
#   - both paths must use the qcom-pon callback, not hardcoded warm reset only
#
#   bash tests/power-reset-type/run.sh

set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
PATCH="$ROOT/msm89xx/patches/813-msm8916-reboot-to-edl-support.patch"

pass=0
fail=0
ok()  { pass=$((pass + 1)); printf '  ok   %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$*"; }

[ -r "$PATCH" ] || { echo "missing $PATCH"; exit 1; }

have() {
    if grep -Fq -- "$1" "$PATCH"; then ok "patch has: $1"; else bad "patch missing: $1"; fi
}

have '#define MSM_PON_RESET_WARM'
have '#define MSM_PON_RESET_SHUTDOWN'
have '#define MSM_PON_RESET_HARD'
have 'static int do_msm_restart(struct sys_off_data *data)'
have 'static int do_msm_poweroff(struct sys_off_data *data)'
have 'msm_pon_configure_reset_fn(MSM_PON_RESET_WARM);'
have 'msm_pon_configure_reset_fn(MSM_PON_RESET_HARD);'
have 'msm_pon_configure_reset_fn(MSM_PON_RESET_SHUTDOWN);'
have 'SYS_OFF_MODE_RESTART,'
have '130, do_msm_restart, NULL);'
have 'SYS_OFF_PRIO_DEFAULT, do_msm_poweroff,'
have 'msm_poweroff_register_pon_fn(pm8916_pon_configure_reset);'

if grep -Fq 'static int pm8916_pon_configure_reset(u32 reset_type)' "$PATCH" &&
   grep -Fq 'QPNP_PON_POWER_OFF_MASK, reset_type);' "$PATCH"; then
    ok "qcom-pon programs the requested reset type"
else
    bad "qcom-pon still hardcodes warm reset"
fi

if grep -Fq 'qcom_scm_halt_pmic_arbiter();' "$PATCH" &&
   grep -Fq 'msm_write_emergency_dload_magic();' "$PATCH"; then
    ok "EDL sequence preserved"
else
    bad "EDL reboot sequence regressed"
fi

# The EDL branch must still configure WARM, while the normal branch must use HARD.
if awk '/do_msm_restart\(/,/^\+\}/' "$PATCH" |
   grep -B4 'MSM_PON_RESET_HARD' | grep -Fq 'msm_pon_configure_reset_fn'; then
    ok "normal restart uses HARD reset"
else
    bad "normal restart does not use HARD reset"
fi

echo
echo "Passed: $pass, Failed: $fail"
[ "$fail" -eq 0 ]
