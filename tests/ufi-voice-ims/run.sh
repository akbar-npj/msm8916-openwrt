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

# --- board-specific IMS service policy --------------------------------------
# 90-ufi-voice-services decides, from the board profile, whether the AP-side
# IMS data service may run:
#   - native-IMS boards (battery or batteryless, e.g. mifib-v12, UF896): no
#     AP-side IMS service is enabled; the early ims WDS profile setup stays
#     enabled for the modem's own IMS stack.
#   - explicit ap_ims boards (currently only hmuf02v5): the AP-side services
#     are enabled in rc.d, but ufivoice.main.volte defaults to 0 so they stay
#     off until the user opts in.
IMS_ROOT="$TMP/ims-policy"
IMS_LOG="$IMS_ROOT/actions.log"
mkdir -p "$IMS_ROOT/bin" "$IMS_ROOT/etc/init.d" "$IMS_ROOT/etc/rc.d" "$IMS_ROOT/state"
sed "s#/etc/init.d/#$IMS_ROOT/etc/init.d/#g; s#/etc/rc.d/#$IMS_ROOT/etc/rc.d/#g" \
    "$ROOT/packages/ufi-voice/files/90-ufi-voice-services" \
    > "$IMS_ROOT/90-ufi-voice-services"

cat > "$IMS_ROOT/bin/board-profile" <<EOF
#!/bin/sh
BOARD_PROFILE_DB="$ROOT/msm89xx/base-files/usr/share/board-profiles.sh" \\
BOARD_NAME_FILE="$IMS_ROOT/board_name" \\
exec sh "$ROOT/msm89xx/base-files/usr/bin/board-profile" "\$@"
EOF
chmod +x "$IMS_ROOT/bin/board-profile"

cat > "$IMS_ROOT/bin/uci" <<'EOF'
#!/bin/sh
[ "${1:-}" = "-q" ] && shift
cmd="${1:-}"; shift || true
state="${IMS_STATE:?}"
log="${IMS_LOG:?}"
case "$cmd" in
    get)
        case "${1:-}" in
            ufivoice.main) [ -f "$state/main" ] && echo ufivoice || exit 1 ;;
            ufivoice.main.volte) [ -f "$state/volte" ] && cat "$state/volte" || exit 1 ;;
            *) exit 1 ;;
        esac
        ;;
    set)
        case "${1:-}" in
            ufivoice.main=ufivoice) : > "$state/main" ;;
            ufivoice.main.volte=*) printf '%s\n' "${1#ufivoice.main.volte=}" > "$state/volte" ;;
        esac
        echo "uci set $1" >> "$log"
        ;;
    commit)
        echo "uci commit $*" >> "$log"
        ;;
esac
exit 0
EOF
chmod +x "$IMS_ROOT/bin/uci"

for svc in ufi-voiced hfp-ag asterisk imsdcm ims-profile ims-profile-watch; do
    cat > "$IMS_ROOT/etc/init.d/$svc" <<EOF
#!/bin/sh
echo "$svc \$*" >> "\${IMS_LOG:?}"
case "\${1:-}" in
    enable)  : > "\${IMS_STATE:?}/enabled.$svc" ;;
    disable) rm -f "\${IMS_STATE:?}/enabled.$svc" ;;
esac
exit 0
EOF
    chmod +x "$IMS_ROOT/etc/init.d/$svc"
done

ims_prepare() {
    rm -rf "$IMS_ROOT/state"
    mkdir -p "$IMS_ROOT/state"
    : > "$IMS_LOG"
    printf '%s\n' "$1" > "$IMS_ROOT/board_name"
}

ims_run_defaults() {
    PATH="$IMS_ROOT/bin:$PATH" IMS_STATE="$IMS_ROOT/state" IMS_LOG="$IMS_LOG" \
        sh "$IMS_ROOT/90-ufi-voice-services"
}

ims_enabled() { [ -e "$IMS_ROOT/state/enabled.$1" ]; }
ims_action()  { grep -qx "$1" "$IMS_LOG"; }

# `start_service` from an init script must not reach procd for a board/service
# pair that the profile/volte gate rejects.
ims_start_reaches_procd() {
    local init="$1" log="$IMS_ROOT/procd.log"
    : > "$log"
    PATH="$IMS_ROOT/bin:$PATH" IMS_STATE="$IMS_ROOT/state" IMS_LOG="$IMS_LOG" \
        LOG="$log" sh -c '
            procd_open_instance() { echo open >> "$LOG"; }
            procd_set_param() { :; }
            procd_close_instance() { :; }
            . "$1"
            start_service
        ' sh "$ROOT/packages/ufi-voice/files/$init"
    grep -qx open "$log"
}

# Battery / native-IMS board (mifib-v12): AP-side IMS unavailable and disabled.
ims_prepare "mifib-v12,generic"
ims_run_defaults
[ "$(cat "$IMS_ROOT/state/volte" 2>/dev/null)" = "1" ] \
    && ok "battery board keeps native VoLTE default on" \
    || bad "battery board keeps native VoLTE default on"
if ims_enabled imsdcm || ims_enabled ims-profile-watch; then
    bad "battery board leaves an AP-side IMS service enabled"
else
    ok "battery board leaves AP-side IMS services disabled"
fi
ims_action 'imsdcm disable' && ims_action 'ims-profile-watch disable' \
    && ok "battery board disables imsdcm and ims-profile-watch" \
    || bad "battery board does not disable both AP-side IMS services"
ims_enabled ims-profile && ims_action 'ims-profile enable' \
    && ok "battery board keeps the early ims WDS profile setup enabled" \
    || bad "battery board disables the early ims WDS profile setup"
if ims_start_reaches_procd imsdcm.init || ims_start_reaches_procd ims-profile-watch.init; then
    bad "battery board can start an AP-side IMS service despite volte=1"
else
    ok "battery board cannot start AP-side IMS services even with volte=1"
fi

# Batteryless native-IMS board (UF896) upgrade path: an existing volte=1 from
# r1/r3/r4 configs is preserved, but must not enable or start the AP-side
# stack on a non-ap_ims board; only the early WDS profile setup stays on.
ims_prepare "uf896,v1.1"
printf '1\n' > "$IMS_ROOT/state/volte"
ims_run_defaults
[ "$(cat "$IMS_ROOT/state/volte" 2>/dev/null)" = "1" ] \
    && ok "uf896 upgrade preserves existing volte=1" \
    || bad "uf896 upgrade overwrites existing volte=1"
if ims_enabled imsdcm || ims_enabled ims-profile-watch; then
    bad "uf896 leaves an AP-side IMS service enabled"
else
    ok "uf896 keeps AP-side IMS services disabled"
fi
ims_action 'imsdcm disable' && ims_action 'ims-profile-watch disable' \
    && ok "uf896 disables imsdcm and ims-profile-watch despite legacy volte=1" \
    || bad "uf896 does not disable both AP-side IMS services"
ims_enabled ims-profile && ims_action 'ims-profile enable' \
    && ok "uf896 keeps the early ims WDS profile setup enabled" \
    || bad "uf896 disables the early ims WDS profile setup"
if ims_start_reaches_procd imsdcm.init || ims_start_reaches_procd ims-profile-watch.init; then
    bad "uf896 can start AP-side IMS with legacy volte=1"
else
    ok "uf896 cannot start AP-side IMS even with legacy volte=1"
fi

# Batteryless ap_ims board (hmuf02v5): services enabled but off by default.
ims_prepare "hmuf02v5,250605v0s"
ims_run_defaults
[ "$(cat "$IMS_ROOT/state/volte" 2>/dev/null)" = "0" ] \
    && ok "batteryless board defaults AP-side IMS off" \
    || bad "batteryless board does not default AP-side IMS off"
if ims_enabled imsdcm && ims_enabled ims-profile && ims_enabled ims-profile-watch; then
    ok "batteryless board enables AP-side IMS services in rc.d"
else
    bad "batteryless board does not enable all AP-side IMS services"
fi
ims_action 'imsdcm enable' && ims_action 'ims-profile enable' \
    && ims_action 'ims-profile-watch enable' \
    && ok "batteryless board calls enable for AP-side IMS services" \
    || bad "batteryless board misses an AP-side IMS enable call"
if ims_start_reaches_procd imsdcm.init || ims_start_reaches_procd ims-profile-watch.init; then
    bad "batteryless board starts AP-side IMS with the default volte=0"
else
    ok "batteryless board keeps AP-side IMS off at default volte=0"
fi

# Existing user opt-in is preserved, not overwritten by uci-defaults.
ims_prepare "hmuf02v5,250605v0s"
printf '1\n' > "$IMS_ROOT/state/volte"
ims_run_defaults
[ "$(cat "$IMS_ROOT/state/volte")" = "1" ] \
    && ims_start_reaches_procd imsdcm.init \
    && ok "batteryless board preserves volte=1 and can start imsdcm" \
    || bad "batteryless board overwrites or fails to honour user volte=1"

# The early ims WDS profile setup is the other requirement: native-IMS boards
# must run it even though the AP-side data service is disabled, while ap_ims
# boards only run it when their AP-side IMS service is enabled.
IMS_PROFILE_RAN="$IMS_ROOT/ims-profile-ran"
cat > "$IMS_ROOT/ims-profile-stub" <<EOF
#!/bin/sh
: > "$IMS_PROFILE_RAN"
EOF
chmod +x "$IMS_ROOT/ims-profile-stub"
sed "s#/usr/sbin/ims-profile-setup#$IMS_ROOT/ims-profile-stub#g" \
    "$ROOT/packages/ufi-voice/files/ims-profile.init" \
    > "$IMS_ROOT/ims-profile.init"
sed "s#/usr/sbin/ims-profile-setup#$IMS_ROOT/ims-profile-stub#g" \
    "$ROOT/packages/ufi-voice/files/hotplug.d/wwan/20-ims-profile" \
    > "$IMS_ROOT/20-ims-profile"

ims_profile_init_starts() {
    rm -f "$IMS_PROFILE_RAN"
    PATH="$IMS_ROOT/bin:$PATH" IMS_STATE="$IMS_ROOT/state" IMS_LOG="$IMS_LOG" \
        sh -c '. "$1"; start' sh "$IMS_ROOT/ims-profile.init"
    local i=0
    while [ "$i" -lt 20 ]; do
        [ -e "$IMS_PROFILE_RAN" ] && return 0
        sleep 0.05
        i=$((i + 1))
    done
    return 1
}

ims_profile_hotplug_runs() {
    rm -f "$IMS_PROFILE_RAN"
    PATH="$IMS_ROOT/bin:$PATH" IMS_STATE="$IMS_ROOT/state" IMS_LOG="$IMS_LOG" \
        ACTION=add DEVTYPE=wwan_port DEVNAME=wwan0qmi0 \
        sh "$IMS_ROOT/20-ims-profile"
    [ -e "$IMS_PROFILE_RAN" ]
}

# Native-IMS battery board: both paths run even when the AP-side flag is 0.
ims_prepare "mifib-v12,generic"
printf '0\n' > "$IMS_ROOT/state/volte"
ims_profile_init_starts \
    && ok "battery board runs ims-profile init with AP-side IMS off" \
    || bad "battery board does not run ims-profile init with AP-side IMS off"
ims_profile_hotplug_runs \
    && ok "battery board runs the wwan ims-profile hotplug with AP-side IMS off" \
    || bad "battery board does not run the wwan ims-profile hotplug with AP-side IMS off"

# Native-IMS batteryless board (UF896): both early WDS setup paths run
# without battery or ap_ims, even with a legacy volte=1 config.
ims_prepare "uf896,v1.1"
printf '1\n' > "$IMS_ROOT/state/volte"
ims_profile_init_starts \
    && ok "uf896 runs ims-profile init without battery or ap_ims" \
    || bad "uf896 does not run ims-profile init without battery or ap_ims"
ims_profile_hotplug_runs \
    && ok "uf896 runs the wwan ims-profile hotplug without battery or ap_ims" \
    || bad "uf896 does not run the wwan ims-profile hotplug without battery or ap_ims"

# ap_ims board: the same setup stays off until the AP-side service is enabled.
ims_prepare "hmuf02v5,250605v0s"
printf '0\n' > "$IMS_ROOT/state/volte"
if ims_profile_init_starts; then
    bad "ap_ims board runs ims-profile init with AP-side IMS off"
else
    ok "ap_ims board skips ims-profile init with AP-side IMS off"
fi
if ims_profile_hotplug_runs; then
    bad "ap_ims board runs the wwan ims-profile hotplug with AP-side IMS off"
else
    ok "ap_ims board skips the wwan ims-profile hotplug with AP-side IMS off"
fi
printf '1\n' > "$IMS_ROOT/state/volte"
ims_profile_init_starts && ims_profile_hotplug_runs \
    && ok "ap_ims board runs ims-profile setup when enabled" \
    || bad "ap_ims board does not run ims-profile setup when enabled"

# volte-setup: native batteryless boards (UF896) may run the native cleanup
# and must refuse the AP-side hybrid apply, even with legacy volte=1.
ims_prepare "uf896,v1.1"
printf '1\n' > "$IMS_ROOT/state/volte"
vs_out=$(PATH="$IMS_ROOT/bin:$PATH" IMS_STATE="$IMS_ROOT/state" IMS_LOG="$IMS_LOG" \
    sh "$ROOT/packages/ufi-voice/files/volte-setup" native 2>&1)
vs_rc=$?
if [ "$vs_rc" -eq 0 ] && printf '%s\n' "$vs_out" | grep -q 'nothing to change'; then
    ok "uf896 allows volte-setup native cleanup"
else
    bad "uf896 allows volte-setup native cleanup" "$vs_out"
fi
vs_out=$(PATH="$IMS_ROOT/bin:$PATH" IMS_STATE="$IMS_ROOT/state" IMS_LOG="$IMS_LOG" \
    sh "$ROOT/packages/ufi-voice/files/volte-setup" apply 2>&1)
vs_rc=$?
if [ "$vs_rc" -ne 0 ] && printf '%s\n' "$vs_out" | grep -q 'AP-side IMS is only'; then
    ok "uf896 refuses volte-setup apply"
else
    bad "uf896 refuses volte-setup apply" "$vs_out"
fi

echo
echo "Passed: $pass, Failed: $fail"
[ "$fail" -eq 0 ]
