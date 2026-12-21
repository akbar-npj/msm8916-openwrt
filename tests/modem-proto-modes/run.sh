#!/usr/bin/env bash
# Tests for the connection handler's mode decision. The real setup function is
# sourced with INCLUDE_ONLY and driven with controlled modem and netifd I/O.
#
#   bash tests/modem-proto-modes/run.sh [--self-check]

set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
SCRIPT="${MODEM_PROTO:-$ROOT/openwrt-overlay/feeds/packages/net/modemmanager/files/lib/netifd/proto/modemmanager.sh}"

PASS=0
FAIL=0

ok()  { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$1"; [ $# -gt 1 ] && printf '       %s\n' "$2"; }

has()   { grep -q -- "$2" "$1" 2>/dev/null && ok "$3" || bad "$3" "missing: $2"; }
lacks() { grep -q -- "$2" "$1" 2>/dev/null && bad "$3" "unexpected: $2" || ok "$3"; }

IMMUTABLE_4G='modem.generic.supported-modes.length          : 1
modem.generic.supported-modes.value[1]      : allowed: 4g; preferred: none
modem.generic.current-modes                 : allowed: 4g; preferred: none'
IMMUTABLE_MULTI='modem.generic.supported-modes.length          : 1
modem.generic.supported-modes.value[1]      : allowed: 3g, 4g; preferred: 4g
modem.generic.current-modes                 : allowed: 3g, 4g; preferred: 4g'
CONFIGURABLE='modem.generic.supported-modes.length          : 2
modem.generic.supported-modes.value[1]      : allowed: 4g; preferred: none
modem.generic.supported-modes.value[2]      : allowed: 3g, 4g; preferred: 4g
modem.generic.current-modes                 : allowed: 3g, 4g; preferred: 4g'
MALFORMED='modem.generic.supported-modes.length          : 0
modem.generic.supported-modes.value[1]      : allowed: 4g; preferred: none
modem.generic.current-modes                 : allowed: 4g; preferred: none'
MISSING='modem.generic.current-modes                 : allowed: 4g; preferred: none'

setup() {
    TMP="$(mktemp -d)"
    trap 'rm -rf "$TMP"' EXIT
    export CALLS="$TMP/calls" NOTIFY="$TMP/notify"
    : > "$CALLS"
    : > "$NOTIFY"
    export MODEM_KV="$IMMUTABLE_4G" MODE_RC=0 SNAPSHOT_COUNT=0
    export fixture_device=qcom-soc fixture_apn=internet fixture_init_epsbearer=none
    export fixture_allowedmode= fixture_preferredmode=
    # The real file exits on missing host binaries before INCLUDE_ONLY is
    # reached; strip only those two environment guards.
    sed '/^\[ -x \/usr\/bin\/mmcli \]/d; /^\[ -x \/usr\/sbin\/pppd \]/d' \
        "$SCRIPT" > "$TMP/proto.sh"
}

# The stub takes a fresh snapshot on every --output-keyvalue call, so a stale
# snapshot cannot satisfy the immutable check after the modem object changes.
load_script() {
    INCLUDE_ONLY=1 . "$TMP/proto.sh"

    json_get_vars() {
        local key
        for key in "$@"; do
            eval "$key=\${fixture_$key-}"
        done
    }

    modemmanager_get_field() {
        [ "$2" = modem.dbus-path ] && { printf '/org/freedesktop/ModemManager1/Modem/0\n'; return 0; }
        [ "$2" = modem.generic.bearers.length ] && { printf '0\n'; return 0; }
        FIELD_KV="${SNAPSHOT_KV:-$MODEM_KV}"
        printf '%s\n' "$FIELD_KV" | awk -v want="$2" '
            { gsub(/\\/, "", want) }
            {
                i = index($0, ":")
                if (!i) next
                k = substr($0, 1, i - 1)
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", k)
                if (k != want) next
                v = substr($0, i + 1)
                sub(/^[[:space:]]+/, "", v)
                print v
                exit
            }'
    }

    mmcli() {
        printf 'MMCLI %s\n' "$*"
        case "$*" in
            *--output-keyvalue*)
                SNAPSHOT_COUNT=$((SNAPSHOT_COUNT + 1))
                printf '%s\n' "${SNAPSHOT_KV:-$MODEM_KV}"
                return 0
                ;;
            *--set-allowed-modes=*|*--set-preferred-mode=*)
                [ "$MODE_RC" = 1 ] || return 0
                printf 'fixture error: Cannot change modes: only one combination supported\n' >&2
                return 1
                ;;
        esac
        return 0
    }

    modemmanager_check_pin_state() { return 0; }
    modemmanager_set_plmn() { printf 'REACHED_REGISTRATION\n' >> "$CALLS"; return 91; }
    proto_notify_error() { printf 'NOTIFY %s\n' "$*" >> "$NOTIFY"; }
    proto_block_restart() { printf 'BLOCK_RESTART %s\n' "$*" >> "$NOTIFY"; }
    proto_set_available() { return 0; }
    uci() { return 1; }
}

run_setup() {
    ( load_script; proto_modemmanager_setup modem ) >> "$CALLS" 2>/dev/null
    return 0
}

# --- tests -------------------------------------------------------------------

t_fixed_lte_with_stale_mode() {
    setup
    fixture_allowedmode=4g
    run_setup
    lacks "$CALLS" 'MMCLI .*--set-allowed-modes' 'a fixed LTE modem gets no allowed-mode setter'
    lacks "$CALLS" 'MMCLI .*--set-preferred-mode' 'a fixed LTE modem gets no preferred-mode setter'
    lacks "$NOTIFY" BLOCK_RESTART 'a fixed LTE modem does not block on a setter it cannot use'
    has "$CALLS" 'skipping mode change' 'the immutable decision is reported'
}

t_fixed_lte_with_absent_mode() {
    setup
    run_setup
    lacks "$CALLS" 'MMCLI .*--set-allowed-modes' 'an absent mode setting gets no setter on a fixed modem'
    lacks "$NOTIFY" BLOCK_RESTART 'an absent mode setting does not block on a fixed modem'
}

t_fixed_multi_rat_combination() {
    setup
    export MODEM_KV="$IMMUTABLE_MULTI"
    fixture_allowedmode='3g|4g'
    fixture_preferredmode=4g
    run_setup
    lacks "$CALLS" 'MMCLI .*--set-allowed-modes' 'one combination with several RATs is immutable'
    lacks "$CALLS" 'MMCLI .*--set-preferred-mode' 'one combination with several RATs skips the preferred setter'
    lacks "$NOTIFY" BLOCK_RESTART 'one combination with several RATs does not block'
}

t_configurable_policy_applied() {
    setup
    export MODEM_KV="$CONFIGURABLE"
    fixture_allowedmode=4g
    run_setup
    has "$CALLS" 'MMCLI .*--set-allowed-modes=4g' 'a configurable modem still gets a supported policy'
    lacks "$NOTIFY" BLOCK_RESTART 'a supported setter succeeds without blocking'
}

t_configurable_preferred_applied() {
    setup
    export MODEM_KV="$CONFIGURABLE"
    fixture_allowedmode='3g|4g'
    fixture_preferredmode=4g
    run_setup
    has "$CALLS" 'MMCLI .*--set-preferred-mode=4g --set-allowed-modes=3g|4g' 'an explicit preferred mode is passed to the setter'
    lacks "$NOTIFY" BLOCK_RESTART 'a supported preferred mode succeeds'
}

t_incompatible_explicit_policy_reported() {
    setup
    export MODE_RC=1
    fixture_allowedmode='3g|4g'
    fixture_preferredmode=3g
    run_setup
    has "$CALLS" 'MMCLI .*--set-allowed-modes=3g|4g' 'an incompatible explicit policy still reaches the setter'
    has "$NOTIFY" BLOCK_RESTART 'an incompatible explicit policy is not a silent success'
    lacks "$CALLS" 'skipping mode change' 'an incompatible policy is not skipped'
}

t_unrelated_setter_failure_reported() {
    setup
    export MODEM_KV="$CONFIGURABLE" MODE_RC=1
    fixture_allowedmode=4g
    run_setup
    has "$NOTIFY" BLOCK_RESTART 'an unrelated setter failure is still reported'
    has "$NOTIFY" MM_INVALID_ALLOWED_MODES_LIST 'the setter error keeps its exact notification'
}

t_unreadable_capability_keeps_setter() {
    local kv
    for kv in "$MALFORMED" "$MISSING" ''; do
        setup
        export MODEM_KV="$kv" MODE_RC=1
        fixture_allowedmode=4g
        run_setup
        has "$CALLS" 'MMCLI .*--set-allowed-modes=4g' 'unreadable capability does not suppress the setter'
        has "$NOTIFY" BLOCK_RESTART 'unreadable capability is not treated as a confirmed single combination'
    done
}

t_changed_modem_object_gets_fresh_snapshot() {
    setup
    export MODEM_KV="$CONFIGURABLE" SNAPSHOT_KV="$IMMUTABLE_4G"
    fixture_allowedmode=4g
    run_setup
    has "$CALLS" 'skipping mode change' 'the mode decision uses the fresh snapshot'
    lacks "$CALLS" 'MMCLI .*--set-allowed-modes' 'a stale multi-combination snapshot does not trigger a setter'
}

# --- runner ------------------------------------------------------------------

run_suite() {
    echo "== modem-proto-modes =="
    t_fixed_lte_with_stale_mode
    t_fixed_lte_with_absent_mode
    t_fixed_multi_rat_combination
    t_configurable_policy_applied
    t_configurable_preferred_applied
    t_incompatible_explicit_policy_reported
    t_unrelated_setter_failure_reported
    t_unreadable_capability_keeps_setter
    t_changed_modem_object_gets_fresh_snapshot
    echo
    printf '%d passed, %d failed\n' "$PASS" "$FAIL"
    [ "$FAIL" -eq 0 ]
}

self_check() {
    local mutant failed=0
    mutant="$(mktemp)"

    try_mutant() {
        local label="$1"
        if cmp -s "$SCRIPT" "$mutant"; then
            echo "  FAIL mutant '$label' did not apply"
            failed=$((failed + 1))
        elif MODEM_PROTO="$mutant" bash "$0" >/dev/null 2>&1; then
            echo "  FAIL mutant '$label' was not caught"
            failed=$((failed + 1))
        else
            echo "  ok   mutant '$label' caught"
        fi
    }

    cp "$SCRIPT" "$mutant"
    sed -i 's/if \[ -n "\$mode_combo" \] &&/if [ -z "$mode_combo" ] \&\&/' "$mutant"
    try_mutant 'immutable combination still calls the setter'

    cp "$SCRIPT" "$mutant"
    sed -i 's/\[ "\$count" = "1" \] || return 1/[ -z "$count" ] || [ "$count" = "1" ] || return 1/' "$mutant"
    try_mutant 'zero-length capability treated as confirmed'

    cp "$SCRIPT" "$mutant"
    sed -i 's/\*" \$token "\*) ;;/*" $token "*) return 1 ;;/' "$mutant"
    try_mutant 'explicit policy never checked against capability'

    cp "$SCRIPT" "$mutant"
    sed -i '/2>\/dev\/null) || modemstatus=""/d' "$mutant"
    try_mutant 'stale snapshot reused'

    rm -f "$mutant"
    [ "$failed" -eq 0 ]
}

case "${1:-}" in
    --self-check)
        run_suite || exit 1
        self_check
        ;;
    '') run_suite ;;
    *) echo "usage: $0 [--self-check]" >&2; exit 2 ;;
esac
