#!/usr/bin/env bash
# Tests for the keepalive logic in
# packages/msm89xx-scripts/root/usr/sbin/modem-led-monitor.
#
# The monitor is a while-true loop, so the suite sources it with
# MODEM_LED_MONITOR_LIB_ONLY=1 (functions and globals only) and drives
# run_watchdog_cycle against stub ubus/jsonfilter/uci/ping/mmcli/ifdown/ifup/
# logger commands and synthetic per-interface (wwan0/wwan1) counters.  No device,
# no root.
#
#   bash tests/modem-led-monitor/run.sh [--self-check]
#
# --self-check mutates the script and requires the suite to notice.

set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
UM="${MODEM_LED_MONITOR:-$ROOT/packages/msm89xx-scripts/root/usr/sbin/modem-led-monitor}"
CONF="$ROOT/packages/msm89xx-scripts/root/etc/config/modem-led-monitor"
MK="$ROOT/packages/msm89xx-scripts/Makefile"

PASS=0
FAIL=0

ok()   { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; return 0; }
bad()  { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$1"; [ $# -gt 1 ] && printf '       %s\n' "$2"; return 0; }

# --- fixture -----------------------------------------------------------------

setup() {
    TMP="$(mktemp -d)"
    trap 'rm -rf "$TMP"' EXIT
    mkdir -p "$TMP/bin"
    export PATH="$TMP/bin:$PATH"

    export TMP
    export UCI_FILE="$TMP/uci"
    export CALLS="$TMP/calls"
    export PING_LOG="$TMP/ping.log"
    export LOG="$TMP/log"
    export UBUS_JSON="$TMP/ubus.json"
    export JSONFILTER_LOG="$TMP/jsonfilter.log"
    export PING_FAIL_ALL=""
    export PING_FAIL_TARGETS=""
    export PING_FAIL_DEV=""
    export PING_REQUIRE_DEV=""
    export PS_STATE=""
    : > "$UCI_FILE"
    : > "$CALLS"
    : > "$PING_LOG"
    : > "$LOG"
    : > "$JSONFILTER_LOG"

    # ubus: modem status is whatever the test last wrote; the down flag is
    # toggled by the ifdown/ifup stubs so the reconnect wait loop breaks at once.
    cat > "$TMP/bin/ubus" <<'EOF'
#!/bin/sh
echo "ubus $*" >> "$CALLS"
if [ -f "$TMP/modem_down" ]; then
    echo '{"up":false,"pending":false,"uptime":0}'
else
    cat "$UBUS_JSON"
fi
EOF

    # jsonfilter: the small subset modem-led-monitor uses.  Logs each -e expr so
    # a test can assert which lookups a cycle performed.
    cat > "$TMP/bin/jsonfilter" <<'PYEOF'
#!/usr/bin/env python3
import json, os, re, sys

args = sys.argv[1:]
expr = None
path = None
i = 0
while i < len(args):
    if args[i] == "-e" and i + 1 < len(args):
        expr = args[i + 1]
        i += 2
    elif args[i] == "-i" and i + 1 < len(args):
        path = args[i + 1]
        i += 2
    else:
        i += 1

logf = os.environ.get("JSONFILTER_LOG")
if logf and expr:
    with open(logf, "a") as f:
        f.write(expr + "\n")

try:
    data = json.load(open(path)) if path else json.load(sys.stdin)
except Exception:
    sys.exit(3)


class EvalError(Exception):
    pass


def tokenize(s):
    if not s.startswith("@"):
        raise EvalError("root")
    s = s[1:]
    toks = []
    i = 0
    n = len(s)
    while i < n:
        c = s[i]
        if c == ".":
            i += 1
            m = re.match(r'([A-Za-z0-9_]+)', s[i:])
            if not m:
                raise EvalError("name")
            toks.append(("member", m.group(1)))
            i += m.end()
        elif c == "[":
            j = s.find("]", i)
            if j < 0:
                raise EvalError("bracket")
            inner = s[i + 1:j]
            i = j + 1
            if inner == "*":
                toks.append(("wildcard", None))
            elif re.match(r'^-?[0-9]+$', inner):
                toks.append(("index", int(inner)))
            else:
                qm = re.match(r'^"([^"]+)"$', inner)
                if qm:
                    toks.append(("member", qm.group(1)))
                else:
                    pm = re.match(r'^@\.([A-Za-z0-9_]+)="([^"]*)"$', inner)
                    if pm:
                        toks.append(("predicate", (pm.group(1), pm.group(2))))
                    else:
                        raise EvalError("bracket-inner")
        else:
            raise EvalError("char")
    return toks


def evaluate(data, toks):
    nodes = [data]
    for kind, val in toks:
        out = []
        if kind == "member":
            for node in nodes:
                if isinstance(node, dict) and val in node:
                    out.append(node[val])
        elif kind == "wildcard":
            for node in nodes:
                if isinstance(node, list):
                    out.extend(node)
                elif isinstance(node, dict):
                    out.extend(node.values())
        elif kind == "index":
            for node in nodes:
                if isinstance(node, list) and 0 <= val < len(node):
                    out.append(node[val])
        elif kind == "predicate":
            key, fval = val
            for node in nodes:
                if isinstance(node, list):
                    for el in node:
                        if isinstance(el, dict) and str(el.get(key)) == fval:
                            out.append(el)
        nodes = out
    return nodes


try:
    results = evaluate(data, tokenize(expr or ""))
except Exception:
    sys.exit(3)

for v in results:
    if isinstance(v, bool):
        print("true" if v else "false")
    elif v is None:
        print("null")
    elif isinstance(v, (dict, list)):
        print(json.dumps(v))
    else:
        print(v)
PYEOF

    cat > "$TMP/bin/ping" <<'EOF'
#!/bin/sh
target=""
dev=""
prev=""
for a in "$@"; do
    if [ "$prev" = "-I" ]; then dev="$a"; fi
    prev="$a"
    target="$a"
done
echo "ping $target" >> "$PING_LOG"
echo "ping $*" >> "$CALLS"
[ "$PING_FAIL_ALL" = "1" ] && exit 1
case " $PING_FAIL_TARGETS " in
    *" $target "*) exit 1 ;;
esac
if [ -n "$PING_FAIL_DEV" ] && [ "$dev" = "$PING_FAIL_DEV" ]; then exit 1; fi
# Binding pin: when set, only the expected bearer device gets through.  A probe
# on the stale default device, or one with no -I bind, fails here.
if [ -n "$PING_REQUIRE_DEV" ] && [ "$dev" != "$PING_REQUIRE_DEV" ]; then exit 1; fi
exit 0
EOF

    # The watchdog only consumes the packet-service-state keyvalue line.
    cat > "$TMP/bin/mmcli" <<'EOF'
#!/bin/sh
echo "mmcli $*" >> "$CALLS"
case "$*" in
    *"--output-keyvalue"*)
        echo "modem.3gpp.packet-service-state : ${PS_STATE:-}"
        echo "modem.3gpp.registration-state : home"
        ;;
esac
exit 0
EOF

    cat > "$TMP/bin/ifdown" <<'EOF'
#!/bin/sh
echo "ifdown $*" >> "$CALLS"
touch "$TMP/modem_down"
EOF

    cat > "$TMP/bin/ifup" <<'EOF'
#!/bin/sh
echo "ifup $*" >> "$CALLS"
rm -f "$TMP/modem_down"
EOF

    cat > "$TMP/bin/logger" <<'EOF'
#!/bin/sh
shift 2>/dev/null
echo "$*" >> "$LOG"
EOF

    cat > "$TMP/bin/uci" <<'EOF'
#!/bin/sh
F="$UCI_FILE"
[ "${1:-}" = "-q" ] && shift
[ "${1:-}" = "get" ] && shift
key="${1:-}"
line="$(grep -m1 "^${key}=" "$F" 2>/dev/null)" || exit 1
[ -n "$line" ] || exit 1
printf '%s\n' "${line#*=}"
EOF

    printf '#!/bin/sh\nexit 0\n' > "$TMP/bin/sleep"
    chmod +x "$TMP/bin"/*
}

# OpenWrt shell library stubs.  The real /lib/functions.sh is absent on the
# host and CI runner, so the sourced script's `. /lib/functions.sh ... || true`
# leaves these in place.
LOADED_PKG=""
config_load() { LOADED_PKG="$1"; }
config_get() {
    local __v="$1" __s="$2" __o="$3" __d="$4" __val
    __val="$(uci -q get "${LOADED_PKG:-modem-led-monitor}.$__s.$__o" 2>/dev/null)"
    [ -n "$__val" ] || __val="$__d"
    eval "$__v=\"\$__val\""
}
board_name() { echo "hmuf02v5"; }
led_role_lamp() { echo "fake-lamp"; }
led_role_spec() { echo "none"; }
led_apply() { echo "led_apply $*" >> "$CALLS"; return 0; }

# Source the monitor once per test so globals start clean.
load_daemon() {
    export PING_FAIL_ALL="" PING_FAIL_TARGETS="" PING_FAIL_DEV="" PING_REQUIRE_DEV="" PS_STATE=""
    export UBUS_JSON="$TMP/ubus.json" JSONFILTER_LOG="$TMP/jsonfilter.log"
    export CALLS="$TMP/calls" PING_LOG="$TMP/ping.log" LOG="$TMP/log" UCI_FILE="$TMP/uci"
    MODEM_LED_MONITOR_LIB_ONLY=1 . "$UM"
    NET_SYS="$TMP/net"
    DATA_IF="wwan0"
    STAT0="$NET_SYS/wwan0/statistics"
    STAT1="$NET_SYS/wwan1/statistics"
    LOCKFILE="$TMP/modem-recovery.lock"
    rm -f "$TMP/modem-recovery.lock" "$TMP/modem_down"
    : > "$CALLS"; : > "$PING_LOG"; : > "$LOG"; : > "$JSONFILTER_LOG"; : > "$UCI_FILE"
    mkdir -p "$STAT0" "$STAT1"
    for sd in "$STAT0" "$STAT1"; do
        echo 0 > "$sd/rx_packets"
        echo 0 > "$sd/tx_packets"
        echo 0 > "$sd/rx_bytes"
        echo 0 > "$sd/tx_bytes"
    done
    LAST_RX_PKTS=0
    LAST_TX_PKTS=0
    FAIL_COUNT=0
    KEEPALIVE_TIMER=0
    LAST_RECOVERY=0
    KEEPALIVE_ENABLED=1
    KEEPALIVE_PROBE_OVERRIDE=""
    KEEPALIVE_TARGETS=""
}

uci_set() { printf '%s=%s\n' "$1" "$2" >> "$UCI_FILE"; }
calls() { grep -c "$1" "$CALLS" 2>/dev/null || true; }
ping_targets() { sed -n 's/^ping //p' "$PING_LOG"; }

# netifd modem status with DNS, an IPv6/invalid entry to filter, and a default route.
# $1 is the l3_device netifd reports; a renumbered bearer passes wwan1.
seed_up_json() {
    local dev="${1:-wwan0}"
    cat > "$UBUS_JSON" <<EOF
{"up":true,"pending":false,"uptime":100,"l3_device":"$dev","dns-server":["10.0.0.5","2001:db8::1","","999.1.1.1","8.8.4.4"],"route":[{"target":"10.226.182.196","mask":30,"nexthop":"0.0.0.0"},{"target":"0.0.0.0","mask":0,"nexthop":"10.226.182.198"}]}
EOF
}

# --- checks ------------------------------------------------------------------

t_shipped_config() {
    grep -q "config modem-led-monitor 'keepalive'" "$CONF" \
        && ok "shipped config has the keepalive section" \
        || bad "shipped config has the keepalive section" "missing $CONF"
    grep -qE "^[[:space:]]*option enabled '1'" "$CONF" \
        && ok "shipped keepalive enabled defaults to 1" \
        || bad "shipped keepalive enabled defaults to 1"
    grep -qE "^[[:space:]]*option probe_targets ''" "$CONF" \
        && ok "shipped probe_targets is an empty override" \
        || bad "shipped probe_targets is an empty override"
    grep -q "^/etc/config/modem-led-monitor$" "$MK" \
        && ok "/etc/config/modem-led-monitor is a conffile" \
        || bad "/etc/config/modem-led-monitor is a conffile"
    # Floor, not an exact pin: the next unrelated package bump must not fail
    # this suite.  The pre-PR release was 29; this change ships at >= 30.
    rel="$(sed -n 's/^PKG_RELEASE:=\([0-9][0-9]*\)$/\1/p' "$MK" | head -n1)"
    if [ -n "$rel" ] && [ "$rel" -ge 30 ]; then
        ok "PKG_RELEASE is bumped ($rel >= 30)"
    else
        bad "PKG_RELEASE is bumped at least to 30" "rel='${rel:-unset}'"
    fi
}

t_missing_config_defaults() {
    load_daemon
    : > "$UCI_FILE"
    load_keepalive_config
    [ "$KEEPALIVE_ENABLED" = "1" ] \
        && ok "missing config defaults enabled to 1" \
        || bad "missing config defaults enabled to 1" "got '$KEEPALIVE_ENABLED'"
    [ -z "$KEEPALIVE_PROBE_OVERRIDE" ] \
        && ok "missing config leaves probe_targets empty" \
        || bad "missing config leaves probe_targets empty" "got '$KEEPALIVE_PROBE_OVERRIDE'"
}

t_help_documents_options() {
    out="$(sh "$UM" --help 2>&1)"
    echo "$out" | grep -q "probe_targets" \
        && ok "--help documents probe_targets" \
        || bad "--help documents probe_targets"
    echo "$out" | grep -q "enabled" \
        && ok "--help documents enabled" \
        || bad "--help documents enabled"
    echo "$out" | grep -q "1.1.1.1" && echo "$out" | grep -q "8.8.8.8" \
        && ok "--help documents the public fallback order" \
        || bad "--help documents the public fallback order"
}

t_configured_targets_order() {
    load_daemon
    seed_up_json
    uci_set modem-led-monitor.keepalive.enabled 1
    uci_set modem-led-monitor.keepalive.probe_targets "9.9.9.9 1.0.0.1"
    PING_FAIL_ALL=""
    PING_FAIL_TARGETS=""
    run_watchdog_cycle
    got="$(ping_targets)"
    [ "$got" = "9.9.9.9" ] \
        && ok "configured targets are probed in order and stop at first success" \
        || bad "configured targets are probed in order and stop at first success" "ping: $(echo "$got" | tr '\n' ' ')"
    if grep -q "dns-server" "$JSONFILTER_LOG"; then
        bad "override does no dns-server auto lookup"
    else
        ok "override does no dns-server auto lookup"
    fi
    if grep -q '@.route' "$JSONFILTER_LOG"; then
        bad "override does no gateway route lookup"
    else
        ok "override does no gateway route lookup"
    fi
    if grep -qE 'ping (1\.1\.1\.1|8\.8\.8\.8)' "$PING_LOG"; then
        bad "override does not append public fallbacks"
    else
        ok "override does not append public fallbacks"
    fi

    # A failed first target falls through to the next, still in order.
    load_daemon
    seed_up_json
    uci_set modem-led-monitor.keepalive.enabled 1
    uci_set modem-led-monitor.keepalive.probe_targets "9.9.9.9 1.0.0.1"
    PING_FAIL_ALL=""
    PING_FAIL_TARGETS="9.9.9.9"
    run_watchdog_cycle
    got="$(ping_targets | tr '\n' ' ' | sed 's/ $//')"
    [ "$got" = "9.9.9.9 1.0.0.1" ] \
        && ok "a failed first target falls through to the next in order" \
        || bad "a failed first target falls through to the next in order" "ping: $got"
}

t_auto_derivation() {
    load_daemon
    seed_up_json
    uci_set modem-led-monitor.keepalive.enabled 1
    PING_FAIL_ALL=1
    PING_FAIL_TARGETS=""
    run_watchdog_cycle
    got="$(ping_targets | tr '\n' ' ' | sed 's/ $//')"
    want="10.0.0.5 8.8.4.4 10.226.182.198 1.1.1.1 8.8.8.8"
    [ "$got" = "$want" ] \
        && ok "auto order is DNS servers, gateway, then public fallbacks" \
        || bad "auto order is DNS servers, gateway, then public fallbacks" "got: $got"
    if ping_targets | grep -qE '2001:|999\.1\.1\.1'; then
        bad "IPv6 and bad-octet derived values are skipped"
    else
        ok "IPv6 and bad-octet derived values are skipped"
    fi
}

# F-239-1/F-239-3: after a reconnect bam-dmux may renumber the bearer to wwan1.
# The monitor must resolve l3_device and bind both stats and probes to it; a
# stale wwan0 bind (or no -I at all) fails every probe on the live bearer.
t_data_interface_binding() {
    load_daemon
    seed_up_json wwan1
    uci_set modem-led-monitor.keepalive.enabled 1
    PING_FAIL_ALL=""
    PING_FAIL_TARGETS=""
    PING_FAIL_DEV=""
    PING_REQUIRE_DEV="wwan1"
    PS_STATE=""
    LAST_RX_PKTS=0
    LAST_TX_PKTS=0
    : > "$PING_LOG"; : > "$CALLS"; : > "$LOG"
    run_watchdog_cycle
    [ "$DATA_IF" = "wwan1" ] \
        && ok "l3_device resolves the modem data interface to wwan1" \
        || bad "l3_device resolves the modem data interface to wwan1" "DATA_IF=$DATA_IF"
    if grep -q -- "-I wwan1" "$CALLS" && ! grep -q -- "-I wwan0" "$CALLS"; then
        ok "keepalive probes bind to the resolved wwan1 interface"
    else
        bad "keepalive probes bind to the resolved wwan1 interface" "ping calls: $(grep '^ping' "$CALLS" | tr '\n' ';')"
    fi
    if grep -q "Keepalive ping failed" "$LOG"; then
        bad "probes on the resolved bearer succeed" "$(tail -3 "$LOG")"
    else
        ok "probes on the resolved bearer succeed"
    fi
    [ "$(calls 'ifdown modem')" -eq 0 ] && [ "$(calls 'ifup modem')" -eq 0 ] \
        && ok "no reconnect while the resolved bearer answers" \
        || bad "no reconnect while the resolved bearer answers" "ifdown=$(calls 'ifdown modem') ifup=$(calls 'ifup modem')"
}

# wwan_traffic sums the byte counters of the resolved data interface.  After a
# bam-dmux renumber to wwan1, STAT1 must be the source, not the stale wwan0 dir.
t_wwan_traffic_bytes_follow_data_if() {
    load_daemon
    DATA_IF="wwan1"
    echo 1000 > "$STAT1/rx_bytes"
    echo 2000 > "$STAT1/tx_bytes"
    echo 1 > "$STAT0/rx_bytes"
    echo 1 > "$STAT0/tx_bytes"
    out="$(wwan_traffic)"
    [ "$out" = "3000" ] \
        && ok "wwan_traffic sums byte counters from the resolved wwan1 interface" \
        || bad "wwan_traffic sums byte counters from the resolved wwan1 interface" "got '$out' (want 3000 from STAT1)"
}

# RX/TX packet counters on the resolved wwan1 bearer drive the traffic reset even
# after failures begin.  Distinct STAT1-high / STAT0-low values make a wwan0-stuck
# read miss the reset and fall through to ping/recovery.
t_wwan1_packet_counters_reset() {
    load_daemon
    seed_up_json wwan1
    uci_set modem-led-monitor.keepalive.enabled 1
    PING_FAIL_ALL=1
    PING_FAIL_TARGETS=""
    PING_REQUIRE_DEV=""
    PS_STATE=""
    FAIL_COUNT=3
    echo 5000 > "$STAT1/rx_packets"
    echo 4000 > "$STAT1/tx_packets"
    echo 0 > "$STAT0/rx_packets"
    echo 0 > "$STAT0/tx_packets"
    LAST_RX_PKTS=0
    LAST_TX_PKTS=0
    : > "$PING_LOG"; : > "$CALLS"; : > "$LOG"
    run_watchdog_cycle
    [ "$DATA_IF" = "wwan1" ] \
        && ok "packet-counter test runs on the resolved wwan1 interface" \
        || bad "packet-counter test runs on the resolved wwan1 interface" "DATA_IF=$DATA_IF"
    [ "$FAIL_COUNT" -eq 0 ] \
        && ok "wwan1 RX traffic resets failures from resolved packet counters" \
        || bad "wwan1 RX traffic resets failures from resolved packet counters" "FAIL_COUNT=$FAIL_COUNT"
    [ ! -s "$PING_LOG" ] \
        && ok "wwan1 traffic reset skips probing" \
        || bad "wwan1 traffic reset skips probing" "ping: $(cat "$PING_LOG")"
    if grep -q "Keepalive ping failed" "$LOG"; then
        bad "wwan1 traffic reset logs no probe failure"
    else
        ok "wwan1 traffic reset logs no probe failure"
    fi
    [ "$(calls 'ifdown modem')" -eq 0 ] && [ "$(calls 'ifup modem')" -eq 0 ] \
        && ok "wwan1 traffic reset avoids reconnect" \
        || bad "wwan1 traffic reset avoids reconnect" "ifdown=$(calls 'ifdown modem') ifup=$(calls 'ifup modem')"
}

t_all_fail_recovery_cooldown() {
    load_daemon
    seed_up_json
    uci_set modem-led-monitor.keepalive.enabled 1
    PING_FAIL_ALL=1
    PING_FAIL_TARGETS=""
    PS_STATE=""
    local i
    for i in 1 2 3 4 5; do run_watchdog_cycle; done
    [ "$(calls 'ifdown modem')" -eq 1 ] && [ "$(calls 'ifup modem')" -eq 1 ] \
        && ok "five failed probes produce one ifdown/ifup pair" \
        || bad "five failed probes produce one ifdown/ifup pair" "ifdown=$(calls 'ifdown modem') ifup=$(calls 'ifup modem')"

    for i in 1 2 3 4 5; do run_watchdog_cycle; done
    [ "$(calls 'ifdown modem')" -eq 1 ] && [ "$(calls 'ifup modem')" -eq 1 ] \
        && ok "cooldown bounds the second reconnect to one pair" \
        || bad "cooldown bounds the second reconnect to one pair" "ifdown=$(calls 'ifdown modem') ifup=$(calls 'ifup modem')"
    grep -q "within cooldown" "$LOG" \
        && ok "the skipped reconnect is logged as cooldown" \
        || bad "the skipped reconnect is logged as cooldown" "$(tail -5 "$LOG" 2>/dev/null)"
}

t_traffic_resets_failures() {
    load_daemon
    seed_up_json
    uci_set modem-led-monitor.keepalive.enabled 1
    PING_FAIL_ALL=1
    PING_FAIL_TARGETS=""
    PS_STATE=""
    FAIL_COUNT=3
    echo 5000 > "$STAT0/rx_packets"
    echo 0 > "$STAT0/tx_packets"
    LAST_RX_PKTS=0
    LAST_TX_PKTS=0
    : > "$PING_LOG"; : > "$CALLS"; : > "$LOG"
    run_watchdog_cycle
    [ "$FAIL_COUNT" -eq 0 ] \
        && ok "RX traffic after failures resets FAIL_COUNT" \
        || bad "RX traffic after failures resets FAIL_COUNT" "FAIL_COUNT=$FAIL_COUNT"
    [ ! -s "$PING_LOG" ] \
        && ok "working RX skips probing and recovery" \
        || bad "working RX skips probing and recovery" "ping: $(cat "$PING_LOG")"
    [ "$(calls 'ifdown modem')" -eq 0 ] && [ "$(calls 'ifup modem')" -eq 0 ] \
        && ok "working RX never calls ifdown/ifup" \
        || bad "working RX never calls ifdown/ifup" "ifdown=$(calls 'ifdown modem') ifup=$(calls 'ifup modem')"
    if grep -q "Keepalive ping failed" "$LOG"; then
        bad "working RX logs no probe failure"
    else
        ok "working RX logs no probe failure"
    fi
}

t_enabled_zero() {
    load_daemon
    seed_up_json
    uci_set modem-led-monitor.keepalive.enabled 0
    PING_FAIL_ALL=1
    PING_FAIL_TARGETS=""
    PS_STATE=""
    FAIL_COUNT=5
    echo 0 > "$STAT0/rx_packets"
    echo 0 > "$STAT0/tx_packets"
    LAST_RX_PKTS=0
    LAST_TX_PKTS=0
    : > "$PING_LOG"; : > "$CALLS"; : > "$LOG"
    run_watchdog_cycle
    [ ! -s "$PING_LOG" ] \
        && ok "enabled=0 sends no probes" \
        || bad "enabled=0 sends no probes" "$(cat "$PING_LOG")"
    [ "$(calls 'ifdown modem')" -eq 0 ] && [ "$(calls 'ifup modem')" -eq 0 ] \
        && ok "enabled=0 triggers no reconnect" \
        || bad "enabled=0 triggers no reconnect" "ifdown=$(calls 'ifdown modem') ifup=$(calls 'ifup modem')"
    if grep -q "Keepalive ping failed" "$LOG"; then
        bad "enabled=0 logs no probe failure"
    else
        ok "enabled=0 logs no probe failure"
    fi
    [ "$FAIL_COUNT" -eq 5 ] \
        && ok "enabled=0 leaves the failure count untouched" \
        || bad "enabled=0 leaves the failure count untouched" "FAIL_COUNT=$FAIL_COUNT"
    if grep -q "led_apply" "$CALLS"; then
        ok "LED monitoring still runs with keepalive disabled"
    else
        bad "LED monitoring still runs with keepalive disabled"
    fi
}

t_detached_recovery() {
    load_daemon
    seed_up_json
    uci_set modem-led-monitor.keepalive.enabled 1
    PING_FAIL_ALL=1
    PING_FAIL_TARGETS=""
    PS_STATE="detached"
    echo 0 > "$STAT0/rx_packets"
    echo 0 > "$STAT0/tx_packets"
    LAST_RX_PKTS=0
    LAST_TX_PKTS=0
    : > "$CALLS"; : > "$LOG"
    run_watchdog_cycle
    grep -q "Packet service detached" "$LOG" \
        && ok "detached packet service is logged" \
        || bad "detached packet service is logged" "$(cat "$LOG")"
    [ "$(calls 'ifdown modem')" -eq 1 ] && [ "$(calls 'ifup modem')" -eq 1 ] \
        && ok "detached still triggers one reconnect pair" \
        || bad "detached still triggers one reconnect pair" "ifdown=$(calls 'ifdown modem') ifup=$(calls 'ifup modem')"
}

run_suite() {
    setup
    echo "== modem-led-monitor =="
    t_shipped_config
    t_missing_config_defaults
    t_help_documents_options
    t_configured_targets_order
    t_auto_derivation
    t_data_interface_binding
    t_wwan_traffic_bytes_follow_data_if
    t_wwan1_packet_counters_reset
    t_all_fail_recovery_cooldown
    t_traffic_resets_failures
    t_enabled_zero
    t_detached_recovery
    echo
    printf '%d passed, %d failed\n' "$PASS" "$FAIL"
    [ "$FAIL" -eq 0 ]
}

# --- self-check --------------------------------------------------------------

self_check() {
    local mutant failed=0
    mutant="$(mktemp)"

    cp "$UM" "$mutant"
    sed -i 's|if \[ "\$delta_rx" -gt 1 \]; then|if [ "$delta_rx" -gt 1000000 ]; then|' "$mutant"
    if MODEM_LED_MONITOR="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'traffic shortcut disabled' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'traffic shortcut disabled' caught"
    fi

    cp "$UM" "$mutant"
    sed -i 's|if \[ "\$KEEPALIVE_ENABLED" != "1" \]; then|if [ "$KEEPALIVE_ENABLED" = "__guard_off__" ]; then|' "$mutant"
    if MODEM_LED_MONITOR="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'enabled guard disabled' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'enabled guard disabled' caught"
    fi

    cp "$UM" "$mutant"
    sed -i 's|@\["dns-server"\]\[\*\]|@["dns-server-X"][*]|' "$mutant"
    if MODEM_LED_MONITOR="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'dns-server lookup broken' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'dns-server lookup broken' caught"
    fi

    cp "$UM" "$mutant"
    sed -i 's|^COOLDOWN_SECS=60$|COOLDOWN_SECS=0|' "$mutant"
    if MODEM_LED_MONITOR="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'cooldown disabled' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'cooldown disabled' caught"
    fi

    # F-239-3: removing the interface bind must be caught by the binding test.
    cp "$UM" "$mutant"
    sed -i 's| -I "\$DATA_IF" | |' "$mutant"
    if MODEM_LED_MONITOR="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'interface bind removed' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'interface bind removed' caught"
    fi

    # Counter paths must follow DATA_IF; a wwan0-stuck revert is caught by the
    # wwan1 byte/packet counter tests.
    cp "$UM" "$mutant"
    sed -i '/_bytes/s|\$DATA_IF|wwan0|' "$mutant"
    if MODEM_LED_MONITOR="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'stats-stay-wwan0' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'stats-stay-wwan0' caught"
    fi

    cp "$UM" "$mutant"
    sed -i '/_packets/s|\$DATA_IF|wwan0|' "$mutant"
    if MODEM_LED_MONITOR="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'counters-stay-wwan0' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'counters-stay-wwan0' caught"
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
