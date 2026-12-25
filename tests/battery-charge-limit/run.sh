#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Hardware-free tests for battery-charge-limit:
#   - 85% stop / 80% resume hysteresis and charge_enabled control
#   - Null-Spectra adaptive current policy (456/900 mA caps, 90 mA steps,
#     360 mA floor, VBUS and die-temperature thresholds, over-voltage cap)
#
#   bash tests/battery-charge-limit/run.sh [--self-check]

set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
SCRIPT="$ROOT/packages/luci-app-battery/root/usr/sbin/battery-charge-limit"

pass=0
fail=0
ok()  { pass=$((pass + 1)); printf '  ok   %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$*"; }

[ -r "$SCRIPT" ] || { echo "missing $SCRIPT"; exit 1; }
if sh -n "$SCRIPT" 2>/dev/null; then ok "battery-charge-limit is valid shell"; else bad "battery-charge-limit is not valid shell"; fi

TMP="$(mktemp -d /tmp/battery-charge-limit.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin"

cat > "$TMP/bin/uci" <<'EOS'
#!/bin/sh
key="${3:-}"
case "$key" in
    "battery.@charge[0].enabled")  printf '%s\n' "${UCI_ENABLED-}" ;;
    "battery.@charge[0].limit")    printf '%s\n' "${UCI_LIMIT-}" ;;
    "battery.@charge[0].resume")   printf '%s\n' "${UCI_RESUME-}" ;;
    "battery.@charge[0].adaptive") printf '%s\n' "${UCI_ADAPTIVE-}" ;;
esac
exit 0
EOS
cat > "$TMP/bin/logger" <<'EOS'
#!/bin/sh
printf '%s\n' "$*" >> "${FAKE_LOG:-/dev/null}"
EOS
chmod +x "$TMP/bin/uci" "$TMP/bin/logger"

run_case() {
    local name=$1; shift
    local enabled=1 limit=85 resume=80 adaptive=1 online=1
    local cap=50 cur=900000 ce=1 udc=0 vusb=5000000 die=40000
    local vbat=3800000 health=Good safe=900000
    local want_cur="" want_ce="" kv key val

    for kv in "$@"; do
        key=${kv%%=*}; val=${kv#*=}
        local "$key=$val"
    done

    local root="$TMP/$name"
    mkdir -p "$root/sys/class/power_supply/pm8916-bms-vm" \
             "$root/sys/class/power_supply/pm8916-lbc-chgr" \
             "$root/sys/bus/iio/devices/iio:device0" \
             "$root/sys/class/udc"
    printf 'Battery\n' > "$root/sys/class/power_supply/pm8916-bms-vm/type"
    printf '%s\n' "$cap" > "$root/sys/class/power_supply/pm8916-bms-vm/capacity"
    printf '%s\n' "$vbat" > "$root/sys/class/power_supply/pm8916-bms-vm/voltage_now"
    printf '%s\n' "$health" > "$root/sys/class/power_supply/pm8916-bms-vm/health"
    printf 'USB\n' > "$root/sys/class/power_supply/pm8916-lbc-chgr/type"
    printf '%s\n' "$online" > "$root/sys/class/power_supply/pm8916-lbc-chgr/online"
    printf '%s\n' "$ce" > "$root/sys/class/power_supply/pm8916-lbc-chgr/charge_enabled"
    printf '%s\n' "$cur" > "$root/sys/class/power_supply/pm8916-lbc-chgr/constant_charge_current"
    printf '%s\n' "$vusb" > "$root/sys/bus/iio/devices/iio:device0/in_voltage0_input"
    printf '%s\n' "$die" > "$root/sys/bus/iio/devices/iio:device0/in_temp8_input"
    if [ "$udc" = "1" ]; then
        mkdir -p "$root/sys/class/udc/ci_hdrc.0"
        printf 'configured\n' > "$root/sys/class/udc/ci_hdrc.0/state"
    fi
    [ "$safe" = "none" ] || printf '%s\n' "$safe" > "$root/safe_current"

    env -i PATH="$TMP/bin:/usr/bin:/bin" \
        SYSFS="$root/sys" SAFE_FILE="$root/safe_current" MAX_ITERATIONS=1 \
        UCI_ENABLED="$enabled" UCI_LIMIT="$limit" UCI_RESUME="$resume" UCI_ADAPTIVE="$adaptive" \
        FAKE_LOG="$root/log" \
        sh "$SCRIPT" >/dev/null 2>&1
    local rc=$?
    if [ "$rc" -ne 0 ]; then
        bad "$name exited $rc"
        return
    fi
    local got_cur got_ce
    got_cur=$(cat "$root/sys/class/power_supply/pm8916-lbc-chgr/constant_charge_current" 2>/dev/null)
    got_ce=$(cat "$root/sys/class/power_supply/pm8916-lbc-chgr/charge_enabled" 2>/dev/null)
    if [ -n "$want_cur" ] && [ "$got_cur" != "$want_cur" ]; then
        bad "$name current=$got_cur expected=$want_cur"
    elif [ -n "$want_ce" ] && [ "$got_ce" != "$want_ce" ]; then
        bad "$name charge_enabled=$got_ce expected=$want_ce"
    else
        ok "$name"
    fi
}

run_case pc-cap cur=900000 udc=1 want_cur=450000
run_case weak-vbus cur=450000 udc=1 vusb=4300000 want_cur=360000
run_case hot-die cur=450000 udc=1 die=60000 want_cur=360000
run_case hot-floor cur=360000 udc=1 die=60000 want_cur=360000
run_case pc-step-up cur=360000 udc=1 vusb=4580000 die=50000 want_cur=450000
run_case pc-step-up-lowv cur=360000 udc=1 vusb=4400000 die=50000 want_cur=360000
run_case ac-step-up cur=810000 udc=0 vusb=4460000 die=50000 want_cur=900000
run_case ac-cap-high cur=1000000 udc=0 vusb=5000000 want_cur=900000
run_case vbat-high-pc cur=450000 udc=1 vbat=4230000 want_cur=360000
run_case health-ov-pc cur=450000 udc=1 health="Over voltage" vbat=4100000 want_cur=360000
run_case hold-85 cap=90 cur=900000 want_cur=90000 want_ce=0
run_case resume-pc cap=75 cur=90000 ce=0 udc=1 want_cur=450000 want_ce=1
run_case hysteresis cap=83 cur=90000 ce=0 udc=1 want_cur=90000 want_ce=0
run_case disabled-adapt enabled=0 cur=90000 ce=0 udc=1 want_cur=450000 want_ce=1
run_case adaptive-off adaptive=0 cur=810000 ce=1 udc=1 want_cur=900000 want_ce=1
run_case unplugged online=0 cur=450000 udc=1 want_cur=450000 want_ce=1

echo
echo "Passed: $pass, Failed: $fail"
[ "$fail" -eq 0 ]
