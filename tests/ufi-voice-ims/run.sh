#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Regression tests for the ufi-voice IMS bearer fixes (issue #250):
#   - imsdcm must create the IMS bearer with the IP family the modem asks
#     for; forcing ipv4v6 on an IPv4-only IMS PDN breaks the bearer after
#     ~119 s.
#   - 10-report-down must ignore a bearer disconnect with no usable
#     interface ("", "--"), otherwise deleting an IMS bearer restarts the
#     whole modem interface and drops WAN/VPN.
#
#   bash tests/ufi-voice-ims/run.sh [--self-check]

set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
IMSDCM="$ROOT/packages/ufi-voice/files/imsdcm"
REPORT="$ROOT/openwrt-overlay/feeds/packages/net/modemmanager/files/usr/lib/ModemManager/connection.d/10-report-down"

pass=0
fail=0
ok()  { pass=$((pass + 1)); printf '  ok   %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$*"; }

[ -r "$IMSDCM" ] || { echo "missing $IMSDCM"; exit 1; }
[ -r "$REPORT" ] || { echo "missing $REPORT"; exit 1; }

if python3 -c 'import sys; compile(open(sys.argv[1]).read(), sys.argv[1], "exec")' "$IMSDCM" 2>/dev/null; then
    ok "imsdcm is valid Python"
else
    bad "imsdcm is not valid Python"
fi
if sh -n "$REPORT" 2>/dev/null; then
    ok "10-report-down is valid shell"
else
    bad "10-report-down is not valid shell"
fi
if grep -q '/etc/ModemManager/connection.d' "$ROOT/packages/ufi-voice/Makefile"; then
    bad "ufi-voice still installs a duplicate /etc dispatcher"
else
    ok "ufi-voice uses the patched stock dispatcher only"
fi

for spec in "0 ipv4" "1 ipv6" "2 ipv4v6" "3 ipv4v6"; do
    fam=${spec%% *}
    want=${spec##* }
    if python3 - "$IMSDCM" "$fam" "$want" <<'PY'
import sys
path, fam, want = sys.argv[1], int(sys.argv[2]), sys.argv[3]
ns = {'__name__': 'imsdcm_test'}
exec(compile(open(path).read(), path, 'exec'), ns)
calls = []

def fake_mm(*args):
    calls.append(args)
    if any('--create-bearer=' in a for a in args):
        return 0, '/org/freedesktop/ModemManager1/Bearer/9\n'
    return 0, ''

ns['mm'] = fake_mm
ns['bearer_kv'] = lambda p: {
    'bearer.ipv4-config.address': '10.0.0.5' if fam == 0 else '--',
    'bearer.ipv6-config.address': '2001:db8::5' if fam == 1 else '--',
    'bearer.status.interface': 'wwan1',
}
srv = object.__new__(ns['Server'])
srv.bearers = {}
srv.conns = []
srv.clients = set()
srv.send = lambda *a: None
srv.indicate = lambda local, ip: None
srv.save_state = lambda: None
srv.activate_bearer(('node', 1), 1, 'ims', fam, 101, 0)
arg = next((a for c in calls for a in c if '--create-bearer=' in a), '')
if not arg.endswith('ip-type=' + want):
    print(f'got {arg!r}, expected ip-type={want}', file=sys.stderr)
    sys.exit(1)
PY
    then
        ok "imsdcm family $fam -> ip-type=$want"
    else
        bad "imsdcm family $fam did not use ip-type=$want"
    fi
done

TMP="$(mktemp -d /tmp/ufi-voice-ims.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

# Build a copy of 10-report-down with the two platform source lines removed
# and deterministic stubs injected, so each bearer event is tested in isolation.
{
    cat <<'STUBS'
#!/bin/sh
mmcli() {
    case "${1:-}" in
        --modem=*)  printf 'modem.generic.device : fake-device\n' ;;
        --bearer=*) printf 'bearer.properties.apn : %s\n' "${FAKE_APN}" ;;
    esac
}
modemmanager_get_field() {
    case "${2:-}" in
        modem.generic.device)  printf '%s\n' "${FAKE_DEVICE}" ;;
        bearer.properties.apn) printf '%s\n' "${FAKE_APN}" ;;
    esac
}
mm_get_modem_config() { printf '%s\n' "${FAKE_CFG}"; }
ifstatus() { printf '{}\n'; }
jsonfilter() {
    case "${2:-}" in
        @.l3_device) printf '%s\n' "${FAKE_L3}" ;;
        @.up)        printf '%s\n' "${FAKE_IFUP}" ;;
    esac
}
ubus() { printf 'ubus %s\n' "$*" >> "${FAKE_LOG}"; }
mm_log() { printf 'log %s\n' "$*" >> "${FAKE_LOG}"; }
STUBS
    sed '/^\. \/lib\/netifd\/netifd-proto\.sh$/d; /^\. \/usr\/share\/ModemManager\/modemmanager\.common$/d' "$REPORT"
} > "$TMP/report-down"
chmod +x "$TMP/report-down"

run_case() {
    local name=$1 iface=$2 apn=$3 l3=$4 up=$5 expect=$6 state=${7:-disconnected}
    local log="$TMP/$name.log"
    : > "$log"
    FAKE_APN="$apn" FAKE_DEVICE="fake-device" FAKE_CFG="modem" \
    FAKE_L3="$l3" FAKE_IFUP="$up" FAKE_LOG="$log" \
        "$TMP/report-down" /Modem/0 /Bearer/1 "$iface" "$state"
    local rc=$?
    if [ "$rc" -ne 0 ]; then
        bad "10-report-down $name exited $rc"
        return
    fi
    local calls
    calls=$(grep -c 'ubus call network.interface' "$log" 2>/dev/null || true)
    case "$expect" in
        reconnect)
            if [ "$calls" -eq 2 ]; then ok "10-report-down $name reconnects"
            else bad "10-report-down $name expected 2 ubus calls, got $calls"; fi
            ;;
        ignore)
            if [ "$calls" -eq 0 ]; then ok "10-report-down $name ignores event"
            else bad "10-report-down $name made $calls ubus calls"; fi
            ;;
    esac
}

run_case empty-interface "" "" "wwan0" true ignore
run_case dash-interface "--" "" "wwan0" true ignore
run_case other-interface "wwan1" "" "wwan0" true ignore
run_case ims-apn "wwan0" "ims" "wwan0" true ignore
run_case other-bearer "wwan0" "internet" "wwan0" true reconnect
run_case not-connected-event "wwan0" "internet" "wwan0" true ignore connected
run_case iface-down "wwan0" "internet" "wwan0" false ignore

echo
echo "Passed: $pass, Failed: $fail"
[ "$fail" -eq 0 ]
