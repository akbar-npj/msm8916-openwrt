#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Tests for the cellular CLAT hotplug handler (40-clat).
#
# The handler must start CLAT only for a modem bearer without native IPv4,
# cancel any stale pending/autostart CLAT when IPv4 is present, and stop
# netifd retrying a failed 464xlat interface forever on carriers without
# NAT64/DNS64.
#
#   bash tests/clat-hotplug/run.sh [--self-check]

set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
HOTPLUG="${HOTPLUG:-$ROOT/packages/msm89xx-scripts/root/etc/hotplug.d/iface/40-clat}"

PASS=0
FAIL=0
SKIP=0
TMP=""
MARKER=""

ok()   { PASS=$((PASS + 1)); printf '  ok   %s\n' "$*"; }
bad()  { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$*"; }
skip() { SKIP=$((SKIP + 1)); printf '  skip %s\n' "$*"; }

cleanup() {
    [ -n "$TMP" ] && rm -rf "$TMP"
}
trap cleanup EXIT

setup() {
    TMP="$(mktemp -d)"
    mkdir -p "$TMP/bin"
    MARKER="$TMP/modem-watchdog.clat-fallback"
    export TMP
    export CALLS="$TMP/calls"

    cat > "$TMP/bin/uci" <<'EOF'
#!/bin/sh
echo "uci $*" >> "$CALLS"
[ "${1:-}" = "-q" ] && shift
[ "${1:-}" = "get" ] || exit 1
shift
case "${1:-}" in
    network.clat)
        [ "${CLAT_MISSING:-0}" = "1" ] && exit 1
        printf 'interface\n'
        ;;
    network.clat.disabled)
        [ "${CLAT_DISABLED:-0}" = "1" ] && printf '1\n' || exit 1
        ;;
    *) exit 1 ;;
esac
EOF

    cat > "$TMP/bin/ifstatus" <<'EOF'
#!/bin/sh
echo "ifstatus $*" >> "$CALLS"
case "${1:-}" in
    clat)
        if [ -f "$TMP/clat_up" ]; then
            printf '%s\n' '{"up": true}'
        elif [ -f "$TMP/clat_pending" ]; then
            printf '%s\n' '{"up": false, "pending": true, "autostart": true}'
        else
            printf '%s\n' '{"up": false}'
        fi
        ;;
    modem)
        printf '{"l3_device": "%s"}\n' "${MODEM_DEV:-wwan0}"
        ;;
esac
EOF

    cat > "$TMP/bin/jsonfilter" <<'EOF'
#!/bin/sh
[ "${1:-}" = "-e" ] && shift
[ "${1:-}" = "@.l3_device" ] && [ -n "${MODEM_DEV:-}" ] && printf '%s\n' "$MODEM_DEV"
exit 0
EOF

    cat > "$TMP/bin/ip" <<'EOF'
#!/bin/sh
echo "ip $*" >> "$CALLS"
if [ "${1:-}" = "-4" ] && [ "${2:-}" = "addr" ] && [ "${3:-}" = "show" ] && [ "${4:-}" = "dev" ]; then
    if [ "${HAS_V4:-1}" = "1" ]; then
        printf '    inet 100.64.0.2/30 scope global %s\n' "${5:-wwan0}"
    fi
fi
exit 0
EOF

    cat > "$TMP/bin/ifup" <<'EOF'
#!/bin/sh
echo "ifup $*" >> "$CALLS"
[ "${1:-}" = "clat" ] || exit 0
n=$(cat "$TMP/ifup_count" 2>/dev/null || echo 0)
n=$((n + 1))
printf '%s\n' "$n" > "$TMP/ifup_count"
if [ "${IFUP_UP_AT:-0}" -gt 0 ] && [ "$n" -ge "${IFUP_UP_AT}" ]; then
    : > "$TMP/clat_up"
fi
exit 0
EOF

    cat > "$TMP/bin/ifdown" <<'EOF'
#!/bin/sh
echo "ifdown $*" >> "$CALLS"
if [ "${1:-}" = "clat" ]; then
    rm -f "$TMP/clat_up" "$TMP/clat_pending"
fi
exit 0
EOF

    cat > "$TMP/bin/sleep" <<'EOF'
#!/bin/sh
echo "sleep $*" >> "$CALLS"
exit 0
EOF

    chmod +x "$TMP/bin/"*
    PATH="$TMP/bin:$PATH"
    export PATH
}

reset_state() {
    : > "$CALLS"
    rm -f "$TMP/clat_up" "$TMP/clat_pending" "$TMP/ifup_count" "$MARKER"
    HAS_V4=1
    MODEM_DEV=wwan0
    IFUP_UP_AT=0
    CLAT_MISSING=0
    CLAT_DISABLED=0
}

invoke() { # <interface> <action> [device]
    INTERFACE="$1" ACTION="$2" DEVICE="${3-wwan0}" \
        MODEM_WATCHDOG_CLAT_MARK="$MARKER" \
        PATH="$TMP/bin:$PATH" TMP="$TMP" CALLS="$CALLS" \
        MODEM_DEV="$MODEM_DEV" HAS_V4="$HAS_V4" IFUP_UP_AT="$IFUP_UP_AT" \
        CLAT_MISSING="$CLAT_MISSING" CLAT_DISABLED="$CLAT_DISABLED" \
        sh "$HOTPLUG"
}

calls() {
    grep -Fc -- "$1" "$CALLS" 2>/dev/null || true
}

t_ignores_other_interfaces() {
    reset_state
    invoke wan ifup wwan0
    if [ ! -s "$CALLS" ]; then
        ok "non-modem interface is ignored"
    else
        bad "non-modem interface is ignored" "calls: $(tr '\n' ';' < "$CALLS")"
    fi
}

t_ifdown_clears_marker() {
    reset_state
    : > "$MARKER"
    invoke modem ifdown wwan0
    if [ ! -e "$MARKER" ] && [ "$(calls 'ifdown clat')" -eq 1 ]; then
        ok "ifdown clears fallback marker and tears CLAT down"
    else
        bad "ifdown clears fallback marker and tears CLAT down"
    fi
}

t_watchdog_marker_defers() {
    reset_state
    HAS_V4=0
    : > "$MARKER"
    invoke modem ifup wwan0
    if [ -e "$MARKER" ] && [ "$(calls 'ifup clat')" -eq 0 ] && [ "$(calls 'ifdown clat')" -eq 0 ]; then
        ok "watchdog fallback marker leaves CLAT to the watchdog"
    else
        bad "watchdog fallback marker leaves CLAT to the watchdog"
    fi
    rm -f "$MARKER"
}

t_ipv4_cancels_pending_clat() {
    reset_state
    HAS_V4=1
    : > "$TMP/clat_pending"
    invoke modem ifupdate wwan0
    if [ "$(calls 'ifdown clat')" -eq 1 ] && [ "$(calls 'ifup clat')" -eq 0 ] &&
       [ "$(calls 'sleep')" -eq 0 ]; then
        ok "native IPv4 cancels a pending/autostart CLAT retry"
    else
        bad "native IPv4 cancels a pending/autostart CLAT retry" \
            "ifup=$(calls 'ifup clat') ifdown=$(calls 'ifdown clat') sleep=$(calls 'sleep')"
    fi
}

t_ipv4_cancels_up_clat() {
    reset_state
    HAS_V4=1
    : > "$TMP/clat_up"
    invoke modem ifup wwan0
    if [ "$(calls 'ifdown clat')" -eq 1 ] && [ "$(calls 'ifup clat')" -eq 0 ]; then
        ok "native IPv4 tears down an active CLAT"
    else
        bad "native IPv4 tears down an active CLAT"
    fi
}

t_ipv4_uses_modem_l3_device() {
    reset_state
    HAS_V4=1
    MODEM_DEV=wwan0
    invoke modem ifupdate ""
    if [ "$(calls 'ip -4 addr show dev wwan0')" -eq 1 ] && [ "$(calls 'ifdown clat')" -eq 1 ]; then
        ok "empty DEVICE falls back to modem l3_device"
    else
        bad "empty DEVICE falls back to modem l3_device"
    fi
}

t_ipv6_only_keeps_up_clat() {
    reset_state
    HAS_V4=0
    : > "$TMP/clat_up"
    invoke modem ifup wwan0
    if [ "$(calls 'ifup clat')" -eq 0 ] && [ "$(calls 'ifdown clat')" -eq 0 ] &&
       [ "$(calls 'sleep')" -eq 0 ]; then
        ok "IPv6-only bearer leaves an already-up CLAT alone"
    else
        bad "IPv6-only bearer leaves an already-up CLAT alone"
    fi
}

t_ipv6_only_brings_clat_up() {
    reset_state
    HAS_V4=0
    IFUP_UP_AT=1
    invoke modem ifup wwan0
    if [ -f "$TMP/clat_up" ] && [ "$(calls 'ifup clat')" -eq 1 ] &&
       [ "$(calls 'ifdown clat')" -eq 0 ] && [ "$(calls 'sleep 5')" -eq 1 ]; then
        ok "IPv6-only bearer brings CLAT up on the first attempt"
    else
        bad "IPv6-only bearer brings CLAT up on the first attempt"
    fi
}

t_ipv6_only_retries_once() {
    reset_state
    HAS_V4=0
    IFUP_UP_AT=2
    invoke modem ifup wwan0
    if [ -f "$TMP/clat_up" ] && [ "$(calls 'ifup clat')" -eq 2 ] &&
       [ "$(calls 'ifdown clat')" -eq 0 ] && [ "$(calls 'sleep 5')" -eq 2 ]; then
        ok "IPv6-only bearer retries CLAT once while DNS settles"
    else
        bad "IPv6-only bearer retries CLAT once while DNS settles"
    fi
}

t_ipv6_only_cancels_failed_clat() {
    reset_state
    HAS_V4=0
    IFUP_UP_AT=0
    invoke modem ifup wwan0
    if [ ! -f "$TMP/clat_up" ] && [ "$(calls 'ifup clat')" -eq 2 ] &&
       [ "$(calls 'sleep 5')" -eq 2 ] && [ "$(calls 'ifdown clat')" -eq 1 ]; then
        ok "failed CLAT setup is cancelled after one retry (no retry loop)"
    else
        bad "failed CLAT setup is cancelled after one retry (no retry loop)" \
            "ifup=$(calls 'ifup clat') ifdown=$(calls 'ifdown clat') sleep=$(calls 'sleep 5')"
    fi
}

t_disabled_clat_is_respected() {
    reset_state
    HAS_V4=0
    CLAT_DISABLED=1
    invoke modem ifup wwan0
    if [ "$(calls 'ifup clat')" -eq 0 ] && [ "$(calls 'ifdown clat')" -eq 0 ] &&
       [ "$(calls 'sleep')" -eq 0 ]; then
        ok "disabled CLAT is not started by hotplug"
    else
        bad "disabled CLAT is not started by hotplug"
    fi
}

t_missing_clat_is_respected() {
    reset_state
    HAS_V4=0
    CLAT_MISSING=1
    invoke modem ifup wwan0
    if [ "$(calls 'ifup clat')" -eq 0 ] && [ "$(calls 'ifdown clat')" -eq 0 ] &&
       [ "$(calls 'sleep')" -eq 0 ]; then
        ok "missing CLAT interface is not created or started"
    else
        bad "missing CLAT interface is not created or started"
    fi
}

run_suite() {
    setup
    t_ignores_other_interfaces
    t_ifdown_clears_marker
    t_watchdog_marker_defers
    t_ipv4_cancels_pending_clat
    t_ipv4_cancels_up_clat
    t_ipv4_uses_modem_l3_device
    t_ipv6_only_keeps_up_clat
    t_ipv6_only_brings_clat_up
    t_ipv6_only_retries_once
    t_ipv6_only_cancels_failed_clat
    t_disabled_clat_is_respected
    t_missing_clat_is_respected
    printf '\n%d passed, %d failed, %d skipped\n' "$PASS" "$FAIL" "$SKIP"
    [ "$FAIL" -eq 0 ]
}

if [ "${1:-}" = "--self-check" ]; then
    printf '== clat-hotplug ==\n'
    run_suite || exit 1
    printf '\n== self-check (mutants must be caught) ==\n'

    FAILED=0
    mutant() { # <name> <old text> <new text>
        local name=$1 old=$2 new=$3 file rc
        file=$(mktemp)
        OLD="$old" NEW="$new" python3 - "$HOTPLUG" "$file" <<'PY'
import os
import sys
src, dst = sys.argv[1], sys.argv[2]
data = open(src, encoding="utf-8").read()
old = os.environ["OLD"]
new = os.environ["NEW"]
if old not in data:
    sys.exit(3)
open(dst, "w", encoding="utf-8").write(data.replace(old, new, 1))
PY
        rc=$?
        if [ "$rc" -ne 0 ]; then
            echo "  FAIL mutant '$name' could not be applied"
            FAILED=$((FAILED + 1))
            rm -f "$file"
            return
        fi
        if HOTPLUG="$file" bash "$0" >/dev/null 2>&1; then
            echo "  FAIL mutant '$name' was not caught"
            FAILED=$((FAILED + 1))
        else
            echo "  ok   mutant '$name' caught"
        fi
        rm -f "$file"
    }

    mutant "old pending-CLAT check" \
        $'if ip -4 addr show dev "$dev" 2>/dev/null | grep -q \'inet \'; then\n\t# Native IPv4 is there.  Cancel any CLAT, including one that is only\n\t# pending/autostart: status reports up=false while netifd retries a\n\t# failed setup, so checking clat_up alone would leave the retry loop\n\t# running indefinitely.\n\tifdown clat 2>/dev/null' \
        $'if ip -4 addr show dev "$dev" 2>/dev/null | grep -q \'inet \'; then\n\t# Native IPv4 is there.  Cancel any CLAT, including one that is only\n\t# pending/autostart: status reports up=false while netifd retries a\n\t# failed setup, so checking clat_up alone would leave the retry loop\n\t# running indefinitely.\n\tclat_up && ifdown clat 2>/dev/null'
    mutant "failed CLAT left pending" \
        $'\tclat_up && return 0\n\tifdown clat 2>/dev/null\n\treturn 1' \
        $'\tclat_up && return 0\n\treturn 1'
    mutant "no CLAT retry" \
        $'\tsleep 5\n\tclat_up && return 0\n\tifup clat 2>/dev/null\n\tsleep 5' \
        $'\tsleep 5\n\tclat_up && return 0'
    mutant "watchdog marker ignored" \
        '[ -f "$FALLBACK_MARK" ] && exit 0' \
        ':'
    mutant "interface filter removed" \
        '[ "$INTERFACE" = "modem" ] || exit 0' \
        ':'
    mutant "disabled CLAT ignored" \
        '[ "$(uci -q get network.clat.disabled 2>/dev/null)" = "1" ] && exit 0' \
        ':'

    [ "$FAILED" -eq 0 ] || exit 1
    echo "self-check passed"
    exit 0
fi

run_suite
