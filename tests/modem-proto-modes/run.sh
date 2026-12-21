#!/usr/bin/env bash
# bash tests/modem-proto-modes/run.sh [--self-check]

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

BASE_KV='modem.dbus-path                           : /org/freedesktop/ModemManager1/Modem/0
modem.generic.bearers.length                  : 0'
IMMUTABLE_4G="$BASE_KV
modem.generic.supported-modes.length          : 1
modem.generic.supported-modes.value[1]        : allowed: 4g; preferred: none
modem.generic.current-modes                   : allowed: 4g; preferred: none"
IMMUTABLE_MULTI="$BASE_KV
modem.generic.supported-modes.length          : 1
modem.generic.supported-modes.value[1]        : allowed: 3g, 4g; preferred: 4g
modem.generic.current-modes                   : allowed: 3g, 4g; preferred: 4g"
CONFIGURABLE="$BASE_KV
modem.generic.supported-modes.length          : 2
modem.generic.supported-modes.value[1]        : allowed: 4g; preferred: none
modem.generic.supported-modes.value[2]        : allowed: 3g, 4g; preferred: 4g
modem.generic.current-modes                   : allowed: 3g, 4g; preferred: 4g"
MALFORMED="$BASE_KV
modem.generic.supported-modes.length          : 0
modem.generic.supported-modes.value[1]        : allowed: 4g; preferred: none
modem.generic.current-modes                   : allowed: 4g; preferred: none"
MISSING="$BASE_KV
modem.generic.current-modes                   : allowed: 4g; preferred: none"
NO_COUNT="$BASE_KV
modem.generic.supported-modes.value[1]        : allowed: 4g; preferred: none
modem.generic.current-modes                   : allowed: 4g; preferred: none"

setup() {
    TMP="$(mktemp -d)"
    trap 'rm -rf "$TMP"' EXIT
    export CALLS="$TMP/calls" NOTIFY="$TMP/notify"
    : > "$CALLS"
    : > "$NOTIFY"
    printf 0 > "$TMP/query_count"
    unset SNAPSHOT_KV
    export MODEM_KV="$IMMUTABLE_4G" MODE_RC=0 SNAPSHOT_COUNT=0
    export fixture_device=qcom-soc fixture_apn=internet fixture_init_epsbearer=none
    export fixture_allowedmode= fixture_preferredmode=
    sed '/^\[ -x \/usr\/bin\/mmcli \]/d; /^\[ -x \/usr\/sbin\/pppd \]/d' \
        "$SCRIPT" > "$TMP/proto.sh"
}

load_script() {
    INCLUDE_ONLY=1 . "$TMP/proto.sh"

    json_get_vars() {
        local key
        for key in "$@"; do
            eval "$key=\${fixture_$key-}"
        done
    }

    modemmanager_get_field() {
        printf '%s\n' "$1" | awk -v want="$2" '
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
                local n
                n=$(cat "$TMP/query_count")
                n=$((n + 1))
                printf '%s\n' "$n" > "$TMP/query_count"
                printf 'QUERY %s\n' "$n" >> "$CALLS"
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

t_fixed_lte_with_any_policy() {
    setup
    fixture_allowedmode=any
    run_setup
    lacks "$CALLS" 'MMCLI .*--set-allowed-modes' 'an any policy gets no setter on a fixed modem'
    lacks "$NOTIFY" BLOCK_RESTART 'an any policy does not block on a fixed modem'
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

t_proper_subset_restriction_reported() {
    local restriction
    for restriction in 4g 3g; do
        setup
        export MODEM_KV="$IMMUTABLE_MULTI" MODE_RC=1
        fixture_allowedmode="$restriction"
        run_setup
        has "$CALLS" "MMCLI .*--set-allowed-modes=$restriction" "a proper $restriction restriction still reaches the setter"
        has "$NOTIFY" BLOCK_RESTART "a proper $restriction restriction is not a silent success"
        lacks "$CALLS" 'skipping mode change' "a proper $restriction restriction is not skipped"
    done
}

t_matching_preferred_none_skips() {
    setup
    fixture_allowedmode=4g
    fixture_preferredmode=none
    run_setup
    lacks "$CALLS" 'MMCLI .*--set-allowed-modes' 'matching preferredmode none gets no setter'
    lacks "$CALLS" 'MMCLI .*--set-preferred-mode' 'matching preferredmode none gets no preferred setter'
    lacks "$NOTIFY" BLOCK_RESTART 'matching preferredmode none does not block'
}

t_wrong_preferred_reported() {
    setup
    export MODEM_KV="$IMMUTABLE_MULTI" MODE_RC=1
    fixture_allowedmode='3g|4g'
    fixture_preferredmode=none
    run_setup
    has "$CALLS" 'MMCLI .*--set-preferred-mode=none --set-allowed-modes=3g|4g' 'a mismatched preferred mode still reaches the setter'
    has "$NOTIFY" BLOCK_RESTART 'a mismatched preferred mode is not a silent success'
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
    for kv in "$MALFORMED" "$MISSING" "$NO_COUNT" "$BASE_KV"; do
        setup
        export MODEM_KV="$kv" MODE_RC=1
        fixture_allowedmode=4g
        run_setup
        has "$CALLS" 'MMCLI .*--set-allowed-modes=4g' 'unreadable capability does not suppress the setter'
        has "$NOTIFY" BLOCK_RESTART 'unreadable capability is not treated as a confirmed single combination'
    done
}

t_generated_value_with_unreadable_fresh_snapshot() {
    setup
    export MODEM_KV="$IMMUTABLE_MULTI" SNAPSHOT_KV="$BASE_KV" MODE_RC=1
    fixture_allowedmode='3g|4g'
    fixture_preferredmode=4g
    run_setup
    has "$CALLS" 'MMCLI .*--set-preferred-mode=4g --set-allowed-modes=3g|4g' 'a canonical generated value is forwarded when capability is unreadable'
    has "$NOTIFY" BLOCK_RESTART 'an unreadable fresh snapshot keeps setter failures visible'
}

t_changed_modem_object_gets_fresh_snapshot() {
    setup
    export MODEM_KV="$CONFIGURABLE" SNAPSHOT_KV="$IMMUTABLE_4G"
    fixture_allowedmode=4g
    run_setup
    has "$CALLS" 'QUERY 2' 'the fresh capability snapshot is read'
    has "$CALLS" 'skipping mode change' 'the mode decision uses the fresh snapshot'
    lacks "$CALLS" 'MMCLI .*--set-allowed-modes' 'a stale multi-combination snapshot does not trigger a setter'
}

run_suite() {
    echo "== modem-proto-modes =="
    t_fixed_lte_with_stale_mode
    t_fixed_lte_with_absent_mode
    t_fixed_lte_with_any_policy
    t_fixed_multi_rat_combination
    t_proper_subset_restriction_reported
    t_matching_preferred_none_skips
    t_wrong_preferred_reported
    t_configurable_policy_applied
    t_configurable_preferred_applied
    t_incompatible_explicit_policy_reported
    t_unrelated_setter_failure_reported
    t_unreadable_capability_keeps_setter
    t_generated_value_with_unreadable_fresh_snapshot
    t_changed_modem_object_gets_fresh_snapshot
    echo
    printf '%d passed, %d failed\n' "$PASS" "$FAIL"
    [ "$FAIL" -eq 0 ]
}

self_check() {
    local mutant failed=0 out rc first
    mutant="$(mktemp)"

    try_mutant() {
        local label="$1" expected="$2"
        if cmp -s "$SCRIPT" "$mutant"; then
            echo "  FAIL mutant '$label' did not apply"
            failed=$((failed + 1))
            return
        fi
        out=$(MODEM_PROTO="$mutant" bash "$0" '' 2>&1)
        rc=$?
        if [ "$rc" -eq 0 ]; then
            echo "  FAIL mutant '$label' was not caught"
            failed=$((failed + 1))
            return
        fi
        first=$(printf '%s\n' "$out" | grep -m1 '^  FAIL ' || true)
        if ! printf '%s\n' "$out" | grep -q -- "FAIL $expected"; then
            echo "  FAIL mutant '$label' failed a different assertion: ${first:-no assertion}"
            failed=$((failed + 1))
            return
        fi
        echo "  ok   mutant '$label' caught by '$expected'"
    }

    if MODEM_PROTO="$SCRIPT" bash "$0" '' >/dev/null 2>&1; then
        echo "  ok   unmodified recursive control passed"
    else
        echo "  FAIL unmodified recursive control failed"
        failed=$((failed + 1))
    fi

    cp "$SCRIPT" "$mutant"
    sed -i 's/if \[ -n "\$mode_combo" \] &&/if [ -z "$mode_combo" ] \&\&/' "$mutant"
    try_mutant 'immutable combination still calls the setter' 'a fixed LTE modem gets no allowed-mode setter'

    cp "$SCRIPT" "$mutant"
    sed -i 's/\[ "\$count" = "1" \] || return 1/[ -z "$count" ] || [ "$count" = "1" ] || return 1/' "$mutant"
    try_mutant 'zero-length capability treated as confirmed' 'unreadable capability does not suppress the setter'

    cp "$SCRIPT" "$mutant"
    sed -i 's/supported=\$(modemmanager_mode_tokens "\$supported")/supported="$allowedmode"/' "$mutant"
    try_mutant 'a proper subset passes as an exact policy' 'a proper 4g restriction still reaches the setter'

    cp "$SCRIPT" "$mutant"
    sed -i 's/\[ "\$preferredmode" = "\$supported_preferred" \] || return 1/:/' "$mutant"
    try_mutant 'preferred mode comparison removed' 'a mismatched preferred mode still reaches the setter'

    cp "$SCRIPT" "$mutant"
    sed -i '/2>\/dev\/null) || modemstatus=""/d' "$mutant"
    try_mutant 'stale snapshot reused' 'the fresh capability snapshot is read'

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
