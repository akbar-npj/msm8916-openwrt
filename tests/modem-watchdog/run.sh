#!/usr/bin/env bash
# Tests for the voice-liveness logic in msm89xx/base-files/usr/sbin/modem-bearer-watchdog.
#
# The daemon itself is a while-true loop, so the suite sources the script with
# MODEM_WATCHDOG_LIB_ONLY=1 (functions only) and drives the functions against
# stub uci/mmcli/ip/logger binaries. No modem, no root, no OpenWrt.
#
#   bash tests/modem-watchdog/run.sh [--self-check]
#
# --self-check mutates the script and requires the suite to notice.

set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
WATCHDOG="${WATCHDOG:-$ROOT/msm89xx/base-files/usr/sbin/modem-bearer-watchdog}"

PASS=0
FAIL=0
SKIP=0

ok()   { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; }
bad()  { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$1"; [ $# -gt 1 ] && printf '       %s\n' "$2"; }
skip() { SKIP=$((SKIP + 1)); printf '  skip %s\n' "$1"; }

# --- fixture -----------------------------------------------------------------

setup() {
    TMP="$(mktemp -d)"
    trap 'rm -rf "$TMP"' EXIT
    mkdir -p "$TMP/bin"

    export UCI_FILE="$TMP/uci"
    export CALLS="$TMP/calls"
    export SIM_ICCID=""
    export CALL_STATE=""
    export REG_STATE="home"
    export CELL_MOVING=0
    export ROUTES=""
    export WWAN_ROUTE=""
    : > "$UCI_FILE"
    : > "$CALLS"

    cat > "$TMP/bin/uci" <<'EOF'
#!/bin/sh
[ "${1:-}" = "-q" ] && shift
[ "${1:-}" = "get" ] && shift
key="${1:-}"
line="$(grep -m1 "^${key}=" "$UCI_FILE" 2>/dev/null)" || exit 1
[ -n "$line" ] || exit 1
printf '%s\n' "${line#*=}"
EOF

    cat > "$TMP/bin/mmcli" <<'EOF'
#!/bin/sh
echo "mmcli $*" >> "$CALLS"
case "$*" in
    *"-i any -K"*)
        [ -n "$SIM_ICCID" ] && echo "sim.properties.iccid : $SIM_ICCID"
        ;;
    *"--voice-list-calls"*)
        [ -n "$CALL_STATE" ] && echo "/org/freedesktop/ModemManager1/Call/1 ($CALL_STATE)"
        ;;
    *"-m any -K"*)
        echo "modem.3gpp.registration-state : ${REG_STATE:-home}"
        ;;
    *"--get-cell-info"*)
        n=$(( $(cat "$TMP/cc" 2>/dev/null || echo 0) + 1 ))
        echo "$n" > "$TMP/cc"
        if [ "$CELL_MOVING" = "1" ]; then
            echo "serving: yes, rsrp: -$((80 + n)) dBm"
        else
            echo "serving: yes, rsrp: -85 dBm"
        fi
        ;;
esac
exit 0
EOF

    # Not an IMS-capable modem: the qmicli branch must fall through to
    # radio_alive(), which is what the 3G/2G and no-IMS boards do.
    cat > "$TMP/bin/qmicli" <<'EOF'
#!/bin/sh
exit 1
EOF

    cat > "$TMP/bin/ip" <<'EOF'
#!/bin/sh
echo "ip $*" >> "$CALLS"
case "$*" in
    *"route show default"*)
        case "$*" in
            *"dev wwan0"*) [ -n "$WWAN_ROUTE" ] && echo "$WWAN_ROUTE" ;;
            *) [ -n "$ROUTES" ] && printf '%s\n' "$ROUTES" ;;
        esac
        ;;
esac
exit 0
EOF

    printf '#!/bin/sh\nexit 0\n' > "$TMP/bin/sleep"
    printf '#!/bin/sh\nexit 0\n' > "$TMP/bin/logger"

    # Network probes: default to failure so real probes never depend on the
    # host's connectivity; tests opt in with PING_OK_PATTERN / NS_LOOKUP_RC.
    cat > "$TMP/bin/ping" <<'EOF'
#!/bin/sh
echo "ping $*" >> "$CALLS"
if [ -n "${PING_OK_PATTERN:-}" ]; then
    case "$*" in
        *"$PING_OK_PATTERN"*) exit 0 ;;
    esac
fi
exit "${PING_RC:-1}"
EOF
    cat > "$TMP/bin/nslookup" <<'EOF'
#!/bin/sh
echo "nslookup $*" >> "$CALLS"
exit "${NS_LOOKUP_RC:-1}"
EOF

    # CLAT fallback stubs: ifstatus reports "up" iff $TMP/clat_up exists; ifup
    # creates it (unless IFUP_FAIL=1), ifdown removes it.
    cat > "$TMP/bin/ifstatus" <<'EOF'
#!/bin/sh
if [ -f "$TMP/clat_up" ]; then echo '{"up": true}'; else echo '{"up": false}'; fi
EOF
    cat > "$TMP/bin/ifup" <<'EOF'
#!/bin/sh
echo "ifup $*" >> "$CALLS"
[ "${IFUP_FAIL:-0}" = "1" ] || : > "$TMP/clat_up"
EOF
    cat > "$TMP/bin/ifdown" <<'EOF'
#!/bin/sh
echo "ifdown $*" >> "$CALLS"
rm -f "$TMP/clat_up"
EOF
    chmod +x "$TMP/bin/"*

    export TMP
    PATH="$TMP/bin:$PATH"
    export PATH
}

# Source the daemon's functions (no loop, no side effects).
load() {
    # shellcheck disable=SC1090
    MODEM_WATCHDOG_LIB_ONLY=1 . "$WATCHDOG"
    DATA_IF="wwan0"           # the data port the stubbed routes/counters use
    RX_SEEN_FLAG="$TMP/rx_seen"
    DROPPED_ROUTES="$TMP/dropped-routes"
    RX_SEEN_SIM=""
    OTHER_UPLINK_AT=0
    NOW=1000
    CLAT_MARK="$TMP/clat-fallback"
    CLAT_ROUTES="$TMP/clat-routes"
    CLAT_LAST_TRY=0
    LAST_CLAT_PROBE=0
    CLAT_RETRY_SECS=0
    # New carrier-IPv4 recovery paths/state (see carrier_v4_maintain).
    MSM_SUBSYS_RESTART="$TMP/subsys-restart"
    : > "$MSM_SUBSYS_RESTART"
    CARRIER_V4_DOWN=0
    CARRIER_V4_RECOVER_SECS=120
    CARRIER_V4_DOWN_SECS=0
    CARRIER_V4_SSR_ATTEMPTS=0
    MAX_CARRIER_V4_SSR_ATTEMPTS=2
    CARRIER_V4_SSR_COOLDOWN=300
    LAST_CARRIER_V4_SSR=0
    CARRIER_V4_HOLD_LOGGED=0
    LAST_V4_HEALTH_PROBE=0
    rm -f "$RX_SEEN_FLAG" "$DROPPED_ROUTES" "$CLAT_MARK" "$CLAT_ROUTES" "$TMP/clat_up"
}

uci_set() { printf '%s=%s\n' "$1" "$2" >> "$UCI_FILE"; }
uci_clear() { : > "$UCI_FILE"; }
calls() { grep -c "$1" "$CALLS" 2>/dev/null || true; }

# --- tests -------------------------------------------------------------------

t_defaults_are_inert() {
    uci_clear
    if voice_alive >/dev/null; then
        bad "default voice_alive=0 holds the ladder"
    else
        ok "default voice_alive=0 holds the ladder"
    fi
    if [ "$(calls mmcli)" -eq 0 ]; then
        ok "default voice_alive=0 asks ModemManager nothing"
    else
        bad "default voice_alive=0 asks ModemManager nothing" "calls: $(tr '\n' ';' < "$CALLS")"
    fi
}

t_rx_tracking_gate() {
    if ! declare -F rx_tracking_enabled >/dev/null; then
        bad "rx_tracking_enabled exists" "the loop calls it unguarded without the helper"
        return
    fi
    uci_clear
    if rx_tracking_enabled; then
        bad "rx_tracking_enabled is off by default"
    else
        ok "rx_tracking_enabled is off by default"
    fi
    uci_set modem-watchdog.recovery.voice_alive 1
    if rx_tracking_enabled; then
        ok "rx_tracking_enabled follows voice_alive=1"
    else
        bad "rx_tracking_enabled follows voice_alive=1"
    fi
}

t_data_plan_data_sim() {
    uci_clear
    uci_set modem-watchdog.recovery.data_plan 1
    if no_data_service; then
        bad "data_plan=1 is never a voice-only SIM"
    else
        ok "data_plan=1 is never a voice-only SIM"
    fi
}

t_data_plan_forced_voice() {
    uci_clear
    uci_set modem-watchdog.recovery.data_plan 0
    if no_data_service && [ "$NO_DATA_WHY" = "data_plan is 0" ]; then
        ok "data_plan=0 is a voice-only SIM"
    else
        bad "data_plan=0 is a voice-only SIM" "why=$NO_DATA_WHY"
    fi
}

t_data_plan_auto() {
    uci_clear
    uci_set modem-watchdog.recovery.data_plan auto
    export SIM_ICCID="89012345678901234567"

    if no_data_service; then
        ok "data_plan=auto, no downlink yet -> voice-only"
    else
        bad "data_plan=auto, no downlink yet -> voice-only"
    fi

    cur="$(sim_id)"
    printf '%s\n' "$cur" > "$RX_SEEN_FLAG"
    if no_data_service; then
        bad "data_plan=auto, downlink seen with this SIM -> data SIM"
    else
        ok "data_plan=auto, downlink seen with this SIM -> data SIM"
    fi

    printf '%s\n' "0000000000000000" > "$RX_SEEN_FLAG"
    if no_data_service; then
        ok "data_plan=auto, downlink seen with another SIM -> voice-only"
    else
        bad "data_plan=auto, downlink seen with another SIM -> voice-only"
    fi
}

t_radio_alive() {
    uci_clear
    REG_STATE=home CELL_MOVING=1
    if radio_alive; then
        ok "radio_alive: registered with moving measurements"
    else
        bad "radio_alive: registered with moving measurements"
    fi

    CELL_MOVING=0
    if radio_alive; then
        bad "radio_alive: registered but frozen measurements -> not alive"
    else
        ok "radio_alive: registered but frozen measurements -> not alive"
    fi

    : > "$CALLS"
    REG_STATE=idle CELL_MOVING=1
    if radio_alive; then
        bad "radio_alive: not registered -> not alive"
    else
        ok "radio_alive: not registered -> not alive"
    fi
    if [ "$(calls get-cell-info)" -eq 0 ]; then
        ok "radio_alive: unregistered modem is not polled for cells"
    else
        bad "radio_alive: unregistered modem is not polled for cells"
    fi
    REG_STATE=home
}

t_call_in_progress() {
    uci_clear
    uci_set modem-watchdog.recovery.voice_alive 1
    uci_set modem-watchdog.recovery.data_plan 1
    CALL_STATE="active"
    out="$(voice_alive)" && rc=0 || rc=$?
    if [ "$rc" -eq 0 ] && [ "$out" = "a call is in progress" ]; then
        ok "voice_alive: a call holds the ladder on a data SIM"
    else
        bad "voice_alive: a call holds the ladder on a data SIM" "rc=$rc out=$out"
    fi
    CALL_STATE=""
}

t_voice_only_hold() {
    uci_clear
    uci_set modem-watchdog.recovery.voice_alive 1
    uci_set modem-watchdog.recovery.data_plan 0
    REG_STATE=home CELL_MOVING=1
    out="$(voice_alive)" && rc=0 || rc=$?
    if [ "$rc" -eq 0 ] && printf '%s' "$out" | grep -q "live cell measurements"; then
        ok "voice_alive: voice-only SIM with a live cell holds the ladder"
    else
        bad "voice_alive: voice-only SIM with a live cell holds the ladder" "rc=$rc out=$out"
    fi

    CELL_MOVING=0
    if voice_alive >/dev/null; then
        bad "voice_alive: voice-only SIM with a dead modem releases the ladder"
    else
        ok "voice_alive: voice-only SIM with a dead modem releases the ladder"
    fi
}

t_other_uplink() {
    ROUTES="" WWAN_ROUTE="default via 10.0.0.1 dev wwan0 proto static"
    OTHER_UPLINK_AT=0
    if other_uplink; then
        bad "other_uplink: modem-only route is not another uplink"
    else
        ok "other_uplink: modem-only route is not another uplink"
    fi

    ROUTES="default via 192.168.8.1 dev wlan0 proto static"
    if other_uplink; then
        ok "other_uplink: a wlan0 default is another uplink"
    else
        bad "other_uplink: a wlan0 default is another uplink"
    fi

    ROUTES="" OTHER_UPLINK_AT=$((NOW - 600))
    if other_uplink; then
        bad "other_uplink: grace window expires"
    else
        ok "other_uplink: grace window expires"
    fi
    OTHER_UPLINK_AT=0
}

t_route_round_trip() {
    WWAN_ROUTE="default via 10.0.0.1 dev wwan0 proto static"
    ROUTES="$WWAN_ROUTE"
    : > "$CALLS"
    drop_modem_routes
    if [ -f "$DROPPED_ROUTES" ] && grep -q "route del default via 10.0.0.1" "$CALLS"; then
        ok "drop_modem_routes records and deletes the wwan0 default"
    else
        bad "drop_modem_routes records and deletes the wwan0 default" "$(cat "$DROPPED_ROUTES" 2>/dev/null)"
    fi

    : > "$CALLS"
    restore_modem_routes
    if [ ! -f "$DROPPED_ROUTES" ] && grep -q "route add default via 10.0.0.1" "$CALLS"; then
        ok "restore_modem_routes puts it back and clears the record"
    else
        bad "restore_modem_routes puts it back and clears the record"
    fi
}

t_data_if_resolution() {
    # l3_device present -> used verbatim (bam-dmux may hand out wwan1..7).
    ubus() { echo '{"l3_device":"wwan3"}'; }
    jsonfilter() { sed -n 's/.*"l3_device":"\([^"]*\)".*/\1/p'; }
    resolve_data_if
    if [ "$DATA_IF" = "wwan3" ]; then
        ok "resolve_data_if uses netifd l3_device"
    else
        bad "resolve_data_if uses netifd l3_device" "got '$DATA_IF'"
    fi

    # No l3_device -> fall back to a UP wwanN, else wwan0.  The host has no
    # /sys/class/net/wwan*, so this exercises the final fallback.
    ubus() { echo '{}'; }
    jsonfilter() { :; }
    resolve_data_if
    if [ "$DATA_IF" = "wwan0" ]; then
        ok "resolve_data_if falls back to wwan0 when unset"
    else
        bad "resolve_data_if falls back to wwan0 when unset" "got '$DATA_IF'"
    fi

    unset -f ubus jsonfilter
    resolve_data_if 2>/dev/null || true
}

t_carrier_v4_gate() {
    # Hermetic: stub the per-family probes and the RX/DNS path so no real
    # ping/ubus/sysfs is touched.
    if_rx()      { echo 100; }          # RX never advances: the v4/DNS probe fails
    nslookup()   { :; }
    modem_dns()  { echo ""; }
    PROBE_ATTEMPTS=1 PROBE_GAP=0
    CARRIER_V4_DOWN=0

    # (1) v6 alive, v4 dead, bearer HAS a v4 address -> hold + flag v4 down.
    have_v4_addr()    { return 0; }
    probe_v4_native() { return 1; }
    probe_v6_native() { return 0; }
    if verify_rx_connectivity && [ "$CARRIER_V4_DOWN" = 1 ]; then
        ok "carrier-v4 gate: v6 alive + v4 dead -> hold, CARRIER_V4_DOWN=1"
    else
        bad "carrier-v4 gate: v6 alive + v4 dead -> hold, CARRIER_V4_DOWN=1" "rc/CARRIER_V4_DOWN wrong"
    fi

    # (2) Both families dead -> genuine stall (escalate).
    probe_v6_native() { return 1; }
    if verify_rx_connectivity; then
        bad "carrier-v4 gate: both dead -> genuine stall" "verify returned 0"
    else
        ok "carrier-v4 gate: both dead -> genuine stall"
    fi

    # (3) IPv6-only bearer (no v4 address) -> hold, but NOT flagged as v4-down.
    have_v4_addr()    { return 1; }
    probe_v6_native() { return 0; }
    CARRIER_V4_DOWN=0
    if verify_rx_connectivity && [ "$CARRIER_V4_DOWN" = 0 ]; then
        ok "carrier-v4 gate: IPv6-only bearer -> hold, no false v4-down"
    else
        bad "carrier-v4 gate: IPv6-only bearer -> hold, no false v4-down" "rc/CARRIER_V4_DOWN wrong"
    fi

    # Restore the real functions and globals for the rest of the suite.
    unset -f if_rx nslookup modem_dns have_v4_addr probe_v4_native probe_v6_native
    # shellcheck disable=SC1090
    MODEM_WATCHDOG_LIB_ONLY=1 . "$WATCHDOG"
    DATA_IF="wwan0"
}

t_clat_fallback() {
    # (a) Disabled by default: a no-op, nothing touched.
    uci_clear
    CLAT_LAST_TRY=0; rm -f "$CLAT_MARK" "$CLAT_ROUTES" "$TMP/clat_up"
    : > "$CALLS"
    if clat_engage && [ ! -f "$CLAT_MARK" ] && [ "$(calls ifup)" -eq 0 ]; then
        ok "clat fallback: disabled by default is a no-op"
    else
        bad "clat fallback: disabled by default is a no-op"
    fi

    # (b) Enabled, NAT64 present: CLAT up, native v4 default removed, marker set.
    uci_clear
    uci_set modem-watchdog.recovery.clat_fallback 1
    uci_set network.clat interface
    CLAT_LAST_TRY=0; rm -f "$CLAT_MARK" "$CLAT_ROUTES" "$TMP/clat_up"
    WWAN_ROUTE="default via 100.64.0.6 metric 50"
    : > "$CALLS"
    if clat_engage && [ -f "$CLAT_MARK" ] && \
       [ "$(calls 'ip -4 route del')" -ge 1 ] && [ "$(calls 'ifup clat')" -ge 1 ]; then
        ok "clat fallback: engage brings CLAT up and removes the native v4 default"
    else
        bad "clat fallback: engage brings CLAT up and removes the native v4 default" \
            "calls: $(tr '\n' ';' < "$CALLS")"
    fi

    # (c) Release: CLAT down, native default restored, marker cleared.
    : > "$CALLS"
    clat_disengage
    if [ ! -f "$CLAT_MARK" ] && [ "$(calls 'ifdown clat')" -ge 1 ] && [ "$(calls 'ip -4 route add')" -ge 1 ]; then
        ok "clat fallback: release restores the native v4 default"
    else
        bad "clat fallback: release restores the native v4 default" \
            "calls: $(tr '\n' ';' < "$CALLS")"
    fi

    # (d) Enabled but no NAT64 (ifup never reaches up): stay on the native path.
    export IFUP_FAIL=1
    CLAT_LAST_TRY=0; rm -f "$CLAT_MARK" "$CLAT_ROUTES" "$TMP/clat_up"
    : > "$CALLS"
    if ! clat_engage && [ ! -f "$CLAT_MARK" ] && [ "$(calls 'ip -4 route del')" -eq 0 ]; then
        ok "clat fallback: no NAT64 -> stays on the native path"
    else
        bad "clat fallback: no NAT64 -> stays on the native path"
    fi
    unset IFUP_FAIL

    # (e) Recovery: clat_maintain releases once the NATIVE path answers.
    CLAT_LAST_TRY=0; rm -f "$CLAT_MARK" "$CLAT_ROUTES" "$TMP/clat_up"
    : > "$CALLS"
    clat_engage >/dev/null 2>&1
    CARRIER_V4_DOWN=1
    LAST_CLAT_PROBE=0
    probe_v4_native() { return 0; }   # native IPv4 recovered
    : > "$CALLS"
    clat_maintain
    if [ "$CARRIER_V4_DOWN" = 0 ] && [ ! -f "$CLAT_MARK" ]; then
        ok "clat fallback: clat_maintain releases when native IPv4 recovers"
    else
        bad "clat fallback: clat_maintain releases when native IPv4 recovers" \
            "CARRIER_V4_DOWN=$CARRIER_V4_DOWN"
    fi
    unset -f probe_v4_native

    # Restore the real functions and globals for the rest of the suite.
    # shellcheck disable=SC1090
    MODEM_WATCHDOG_LIB_ONLY=1 . "$WATCHDOG"
    DATA_IF="wwan0"
    CARRIER_V4_DOWN=0
}


t_carrier_v4_recovery() {
    # Start from a clean bound library (resets globals and temp paths).
    load
    : > "$TMP/ssr-calls"
    have_v4_addr()    { return 0; }
    probe_v6_native() { return 0; }
    probe_v4_native() { return 1; }
    modem_restart()   { echo "modem_restart $*" >> "$TMP/ssr-calls"; return 0; }
    uci_clear

    # (a) Periodic per-family probe notices v4 black-hole with IPv6 alive,
    #     even when aggregate RX keeps advancing (no stall).
    CARRIER_V4_DOWN=0
    LAST_V4_HEALTH_PROBE=0
    clat_maintain
    if [ "$CARRIER_V4_DOWN" = 1 ]; then
        ok "carrier v4: proactive probe flags IPv4 black-hole while IPv6 is alive"
    else
        bad "carrier v4: proactive probe flags IPv4 black-hole while IPv6 is alive"
    fi

    # (b) No SSR before the confirmed-outage threshold.
    : > "$TMP/ssr-calls"
    CARRIER_V4_DOWN=1
    CARRIER_V4_RECOVER_SECS=120
    CARRIER_V4_DOWN_SECS=60
    CARRIER_V4_SSR_ATTEMPTS=0
    LAST_CARRIER_V4_SSR=0
    CARRIER_V4_HOLD_LOGGED=0
    rm -f "$CLAT_MARK" "$TMP/clat_up"
    carrier_v4_maintain
    n=$(grep -c modem_restart "$TMP/ssr-calls" 2>/dev/null || true)
    if [ "$n" -eq 0 ]; then
        ok "carrier v4: no SSR before carrier_v4_recover_secs"
    else
        bad "carrier v4: no SSR before carrier_v4_recover_secs" "ssr count=$n"
    fi

    # (c) At the threshold, one bounded async SSR is attempted.
    CARRIER_V4_DOWN_SECS=120
    carrier_v4_maintain
    n=$(grep -c modem_restart "$TMP/ssr-calls" 2>/dev/null || true)
    if [ "$n" -eq 1 ] && [ "$CARRIER_V4_SSR_ATTEMPTS" -eq 1 ] && \
       [ "$LAST_CARRIER_V4_SSR" -gt 0 ] && [ "$CARRIER_V4_DOWN_SECS" -eq 0 ]; then
        ok "carrier v4: threshold runs one bounded SSR and resets the outage timer"
    else
        bad "carrier v4: threshold runs one bounded SSR and resets the outage timer" \
            "n=$n attempts=$CARRIER_V4_SSR_ATTEMPTS last=$LAST_CARRIER_V4_SSR secs=$CARRIER_V4_DOWN_SECS"
    fi

    # (d) Cooldown blocks an immediate retry.
    CARRIER_V4_DOWN_SECS=120
    carrier_v4_maintain
    n=$(grep -c modem_restart "$TMP/ssr-calls" 2>/dev/null || true)
    if [ "$n" -eq 1 ]; then
        ok "carrier v4: SSR cooldown blocks an immediate retry"
    else
        bad "carrier v4: SSR cooldown blocks an immediate retry" "ssr count=$n"
    fi

    # (e) After cooldown a second attempt is allowed, then the bound holds.
    LAST_CARRIER_V4_SSR=0
    CARRIER_V4_DOWN_SECS=120
    carrier_v4_maintain
    n=$(grep -c modem_restart "$TMP/ssr-calls" 2>/dev/null || true)
    if [ "$n" -eq 2 ] && [ "$CARRIER_V4_SSR_ATTEMPTS" -eq 2 ]; then
        ok "carrier v4: cooldown expiry allows the second bounded SSR attempt"
    else
        bad "carrier v4: cooldown expiry allows the second bounded SSR attempt" \
            "n=$n attempts=$CARRIER_V4_SSR_ATTEMPTS"
    fi
    LAST_CARRIER_V4_SSR=0
    CARRIER_V4_DOWN_SECS=120
    carrier_v4_maintain
    n=$(grep -c modem_restart "$TMP/ssr-calls" 2>/dev/null || true)
    if [ "$n" -eq 2 ]; then
        ok "carrier v4: bounded SSR stops after max attempts"
    else
        bad "carrier v4: bounded SSR stops after max attempts" "ssr count=$n"
    fi

    # (f) A working CLAT carries IPv4 over IPv6, so no SSR is attempted.
    CARRIER_V4_DOWN=1
    CARRIER_V4_DOWN_SECS=120
    CARRIER_V4_SSR_ATTEMPTS=0
    LAST_CARRIER_V4_SSR=0
    CARRIER_V4_HOLD_LOGGED=0
    : > "$CLAT_MARK"
    : > "$TMP/clat_up"
    carrier_v4_maintain
    n=$(grep -c modem_restart "$TMP/ssr-calls" 2>/dev/null || true)
    if [ "$n" -eq 2 ] && [ "$CARRIER_V4_DOWN_SECS" -eq 0 ]; then
        ok "carrier v4: active CLAT suppresses SSR and resets the outage timer"
    else
        bad "carrier v4: active CLAT suppresses SSR and resets the outage timer" \
            "n=$n secs=$CARRIER_V4_DOWN_SECS"
    fi
    rm -f "$CLAT_MARK" "$TMP/clat_up"

    # (g) ssr_enabled=0 holds instead of restarting.
    uci_clear
    uci_set modem-watchdog.recovery.ssr_enabled 0
    CARRIER_V4_DOWN=1
    CARRIER_V4_DOWN_SECS=120
    CARRIER_V4_SSR_ATTEMPTS=0
    LAST_CARRIER_V4_SSR=0
    CARRIER_V4_HOLD_LOGGED=0
    carrier_v4_maintain
    n=$(grep -c modem_restart "$TMP/ssr-calls" 2>/dev/null || true)
    if [ "$n" -eq 2 ]; then
        ok "carrier v4: ssr_enabled=0 holds without restarting"
    else
        bad "carrier v4: ssr_enabled=0 holds without restarting" "ssr count=$n"
    fi
    uci_clear

    # (h) Native IPv4 recovery clears the outage state and attempts counter.
    CARRIER_V4_DOWN=1
    CARRIER_V4_DOWN_SECS=120
    CARRIER_V4_SSR_ATTEMPTS=2
    LAST_CLAT_PROBE=0
    probe_v4_native() { return 0; }
    clat_maintain
    if [ "$CARRIER_V4_DOWN" -eq 0 ] && [ "$CARRIER_V4_DOWN_SECS" -eq 0 ] && \
       [ "$CARRIER_V4_SSR_ATTEMPTS" -eq 0 ]; then
        ok "carrier v4: native IPv4 recovery resets outage and attempt state"
    else
        bad "carrier v4: native IPv4 recovery resets outage and attempt state" \
            "down=$CARRIER_V4_DOWN secs=$CARRIER_V4_DOWN_SECS attempts=$CARRIER_V4_SSR_ATTEMPTS"
    fi

    unset -f have_v4_addr probe_v6_native probe_v4_native modem_restart
    # Restore the real functions for any future test additions.
    # shellcheck disable=SC1090
    MODEM_WATCHDOG_LIB_ONLY=1 . "$WATCHDOG"
    DATA_IF="wwan0"
}

t_probe_health() {
    load
    modem_dns() { [ "$1" = 4 ] && echo "125.22.47.102" || echo "2401:4900:50:9::65"; }
    unset PING_OK_PATTERN PING_RC NS_LOOKUP_RC
    : > "$CALLS"

    # Airtel regression (2026-12-30): the carrier IPv4 resolver drops ICMP
    # while native IPv4 still works via public anchors.  A resolver ping alone
    # must not be reported as an outage.
    export PING_OK_PATTERN=' 1.1.1.1' PING_RC=1 NS_LOOKUP_RC=1
    if probe_v4_native; then
        ok "probe_v4_native succeeds when carrier resolver filters ICMP"
    else
        bad "probe_v4_native succeeds when carrier resolver filters ICMP"
    fi
    if grep -q 'ping -4 .*125.22.47.102' "$CALLS" &&        grep -q 'ping -4 .*1.1.1.1' "$CALLS"; then
        ok "probe_v4_native tries the bearer resolver before public anchors"
    else
        bad "probe_v4_native tries the bearer resolver before public anchors" "$(cat "$CALLS")"
    fi

    export PING_OK_PATTERN=' 2606:4700:4700::1111' PING_RC=1 NS_LOOKUP_RC=1
    if probe_v6_native; then
        ok "probe_v6_native has the same public-anchor fallback"
    else
        bad "probe_v6_native has the same public-anchor fallback"
    fi

    # Networks that filter all ICMP: a DNS query over the family resolver is
    # still a real data-path test while the modem is the only uplink.
    unset PING_OK_PATTERN
    export PING_RC=1 NS_LOOKUP_RC=0
    ROUTES=""
    OTHER_UPLINK_AT=0
    : > "$CALLS"
    if probe_v4_native && probe_v6_native; then
        ok "family probes fall back to DNS when all ICMP is filtered"
    else
        bad "family probes fall back to DNS when all ICMP is filtered"
    fi
    if grep -q '^nslookup .* 125.22.47.102$' "$CALLS" &&        grep -q '^nslookup .* 2401:4900:50:9::65$' "$CALLS"; then
        ok "DNS fallback queries the family-specific resolver"
    else
        bad "DNS fallback queries the family-specific resolver" "$(cat "$CALLS")"
    fi

    # A real IPv4 black-hole still fails both ICMP and DNS.
    export NS_LOOKUP_RC=1
    if ! probe_v4_native; then
        ok "a true IPv4 black-hole still fails the probe"
    else
        bad "a true IPv4 black-hole still fails the probe"
    fi

    # While CLAT owns the IPv4 default, a DNS answer must not fake native IPv4
    # recovery.
    export NS_LOOKUP_RC=0
    : > "$CLAT_MARK"
    : > "$CALLS"
    if ! probe_v4_native && ! grep -q '^nslookup ' "$CALLS"; then
        ok "native IPv4 probe skips route-selected DNS while CLAT is active"
    else
        bad "native IPv4 probe skips route-selected DNS while CLAT is active"
    fi
    rm -f "$CLAT_MARK"

    # Another default uplink must not be able to answer the DNS fallback for
    # the modem path either.
    ROUTES="default via 192.168.1.1 dev eth0"
    OTHER_UPLINK_AT=0
    NOW=1000
    : > "$CALLS"
    if ! probe_v4_native && ! grep -q '^nslookup ' "$CALLS"; then
        ok "family probe skips DNS fallback when another uplink has a default"
    else
        bad "family probe skips DNS fallback when another uplink has a default"
    fi
    ROUTES=""
    OTHER_UPLINK_AT=0

    unset PING_OK_PATTERN PING_RC NS_LOOKUP_RC
    # Restore the real functions (modem_dns was overridden above).
    # shellcheck disable=SC1090
    MODEM_WATCHDOG_LIB_ONLY=1 . "$WATCHDOG"
    DATA_IF="wwan0"
}

t_keepalive_target_and_timeout() {
    # Regression test: verify_rx_connectivity must pass a hostname (not 1.1.1.1)
    # to nslookup and guard it with `timeout 4` even when keepalive.target is unset.
    uci_clear
    : > "$CALLS"
    load
    KEEPALIVE_TARGET=$(uci -q get modem-watchdog.keepalive.target || echo "openwrt.org")
    # Also check the script default line directly when keepalive.target is absent
    if grep -q 'KEEPALIVE_TARGET=$(uci -q get modem-watchdog.keepalive.target || echo "openwrt.org")' "$WATCHDOG"; then
        ok "keepalive.target fallback defaults to hostname openwrt.org"
    else
        bad "keepalive.target fallback defaults to hostname openwrt.org"
    fi
    if grep -q 'timeout 4 nslookup "\${KEEPALIVE_TARGET:-openwrt.org}" "\$dns_server"' "$WATCHDOG"; then
        ok "verify_rx_connectivity guards nslookup with timeout 4"
    else
        bad "verify_rx_connectivity guards nslookup with timeout 4"
    fi
    if grep -q 'timeout 4 nslookup "\${KEEPALIVE_TARGET:-openwrt.org}" "\$DNS_SERVER"' "$WATCHDOG"; then
        ok "keepalive loop guards nslookup with timeout 4"
    else
        bad "keepalive loop guards nslookup with timeout 4"
    fi
}

run_suite() {
    setup
    load
    t_defaults_are_inert
    t_rx_tracking_gate
    t_data_plan_data_sim
    t_data_plan_forced_voice
    t_data_plan_auto
    t_radio_alive
    t_call_in_progress
    t_voice_only_hold
    t_other_uplink
    t_route_round_trip
    t_data_if_resolution
    t_carrier_v4_gate
    t_probe_health
    t_clat_fallback
    t_carrier_v4_recovery
    t_keepalive_target_and_timeout
    printf '\n%d passed, %d failed, %d skipped\n' "$PASS" "$FAIL" "$SKIP"
    [ "$FAIL" -eq 0 ]
}

# --- self-check: the suite must catch a broken gate and a broken default -----

self_check() {
    local mutant
    mutant="$(mktemp)"
    local failed=0

    cp "$WATCHDOG" "$mutant"
    sed -i 's/^    \[ "\$(uci -q get modem-watchdog.recovery.voice_alive || echo 0)" = "1" \]$/    return 0/' "$mutant"
    if WATCHDOG="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'rx gate always on' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'rx gate always on' caught"
    fi

    cp "$WATCHDOG" "$mutant"
    sed -i 's/^        1) return 1 ;;$/        1) return 0 ;;/' "$mutant"
    if WATCHDOG="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'data_plan=1 is voice-only' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'data_plan=1 is voice-only' caught"
    fi

    cp "$WATCHDOG" "$mutant"
    sed -i 's/^    \[ "\$seen" = unknown \] && return 1$/    return 0/' "$mutant"
    if WATCHDOG="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'unknown SIM is voice-only' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'unknown SIM is voice-only' caught"
    fi

    cp "$WATCHDOG" "$mutant"
    sed -i 's/^    \[ "\$CARRIER_V4_DOWN_SECS" -ge "\$CARRIER_V4_RECOVER_SECS" \] || return 0$/    :/' "$mutant"
    if WATCHDOG="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'carrier v4 threshold ignored' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'carrier v4 threshold ignored' caught"
    fi

    cp "$WATCHDOG" "$mutant"
    sed -i 's/^    if \[ "\$CARRIER_V4_SSR_ATTEMPTS" -ge "\$MAX_CARRIER_V4_SSR_ATTEMPTS" \]; then$/    if false; then/' "$mutant"
    if WATCHDOG="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'carrier v4 max attempts ignored' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'carrier v4 max attempts ignored' caught"
    fi

    cp "$WATCHDOG" "$mutant"
    sed -i 's/^    if have_v4_addr && probe_v6_native && ! probe_v4_native; then$/    if false; then/' "$mutant"
    if WATCHDOG="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'carrier v4 proactive probe disabled' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'carrier v4 proactive probe disabled' caught"
    fi

    cp "$WATCHDOG" "$mutant"
    sed -i 's/^        for h in "\$2" 1.1.1.1 8.8.8.8; do$/        for h in "\$2"; do/' "$mutant"
    if WATCHDOG="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'single ICMP resolver probe only' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'single ICMP resolver probe only' caught"
    fi

    rm -f "$mutant"
    return "$failed"
}

if [ "${1:-}" = "--self-check" ]; then
    echo "== self-check =="
    run_suite || exit 1
    echo
    self_check || exit 1
    echo "self-check passed"
    exit 0
fi

run_suite
