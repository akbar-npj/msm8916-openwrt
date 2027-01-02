#!/usr/bin/env bash
# Tests for provision_network() in
# packages/qcom-carrier-autocfg/files/qcom-carrier-autocfg.sh.
#
# The daemon is a while-true loop, so the suite sources it with
# QCOM_CARRIER_AUTOCFG_LIB_ONLY=1 (functions only) and drives provision_network
# against a stub uci.  No modem, no root, no OpenWrt.
#
# The case that matters is the one in issue #112: a device whose operator
# deleted network.modem.dns must not have it written back, and a device still
# carrying the pair this script used to write must lose it.
#
#   bash tests/qcom-carrier-autocfg/run.sh [--self-check]
#
# --self-check mutates the script and requires the suite to notice.

set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
SCRIPT="${CARRIER_AUTOCFG:-$ROOT/packages/qcom-carrier-autocfg/files/qcom-carrier-autocfg.sh}"

PASS=0
FAIL=0

ok()  { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$1"; [ $# -gt 1 ] && printf '       %s\n' "$2"; }

# --- fixture -----------------------------------------------------------------

setup() {
    [ -n "${TMP:-}" ] && rm -rf "$TMP"
    TMP="$(mktemp -d)"
    trap 'rm -rf "$TMP"' EXIT
    mkdir -p "$TMP/bin"

    export UCI_FILE="$TMP/uci"
    export UCI_CALLS="$TMP/ucicalls"
    export LOG="$TMP/log"
    export NETWORK_INIT="$TMP/network"
    export BOARD_NAME_FILE="$TMP/board_name"
    export BOARD_PROFILE_DB="$ROOT/msm89xx/base-files/usr/share/board-profiles.sh"
    printf 'mf800b,generic\n' > "$BOARD_NAME_FILE"
    : > "$UCI_FILE"
    : > "$UCI_CALLS"
    : > "$LOG"

    # uci stub: "conf.sec.opt=value" lines.  get/delete/commit only.
    cat > "$TMP/bin/uci" <<'EOF'
#!/bin/sh
[ "${1:-}" = "-q" ] && shift
cmd="${1:-}"
shift || true
case "$cmd" in
    get)
        line="$(grep -m1 "^${1}=" "$UCI_FILE" 2>/dev/null)" || exit 1
        [ -n "$line" ] || exit 1
        printf '%s\n' "${line#*=}"
        ;;
    set)
        key="${1%%=*}"
        val="${1#*=}"
        printf '%s\n' "$key" >> "$UCI_CALLS"
        grep -v "^${key}=" "$UCI_FILE" > "$UCI_FILE.tmp" 2>/dev/null
        mv "$UCI_FILE.tmp" "$UCI_FILE"
        printf '%s=%s\n' "$key" "$val" >> "$UCI_FILE"
        ;;
    delete)
        grep -v "^${1}=" "$UCI_FILE" > "$UCI_FILE.tmp" 2>/dev/null
        mv "$UCI_FILE.tmp" "$UCI_FILE"
        ;;
    commit)
        ;;
esac
exit 0
EOF

    # logger stub: record the message, like the log() echo.
    cat > "$TMP/bin/logger" <<'EOF'
#!/bin/sh
shift 2 2>/dev/null || true
printf '%s\n' "$*" >> "$LOG"
EOF

    # sleep stub: provision_network waits 3 s after a reload.
    cat > "$TMP/bin/sleep" <<'EOF'
#!/bin/sh
exit 0
EOF

    # network init stub, so the suite never touches the host's networking.
    cat > "$NETWORK_INIT" <<'EOF'
#!/bin/sh
printf 'network %s\n' "$*" >> "$CALLS"
EOF
    cp "$ROOT/msm89xx/base-files/usr/bin/board-profile" "$TMP/bin/board-profile"
    chmod +x "$TMP/bin/uci" "$TMP/bin/logger" "$TMP/bin/sleep" "$NETWORK_INIT" \
        "$TMP/bin/board-profile"
    export CALLS="$TMP/calls"
    : > "$CALLS"

    PATH="$TMP/bin:$PATH"
    export PATH
}

# Load the functions into this shell.  Each test calls provision_network in a
# subshell so the uci stub's file state is the only thing carried between them.
load_script() {
    QCOM_CARRIER_AUTOCFG_LIB_ONLY=1 . "$SCRIPT"
    carrier_modem_kv() { printf '%s\n' "${FIXTURE_MODEM_KV:-}"; }
}

# A configuration that provision_network considers already correct.
seed_good() {
    cat > "$UCI_FILE" <<'EOF'
network.modem.apn=3gnet
network.modem.iptype=ipv4v6
network.modem.proto=modemmanager
network.modem.allowedmode=3g|4g
network.modem.preferredmode=4g
network.modem.init_epsbearer=default
network.modem.peerdns=1
EOF
}

run_provision() {
    ( load_script; provision_network "$1" "$2" "$3" ) >/dev/null 2>&1
}

uci_get() {
    grep -m1 "^$1=" "$UCI_FILE" 2>/dev/null | sed 's/^[^=]*=//'
}

has()  { if grep -q -- "$2" "$1" 2>/dev/null; then ok "$3"; else bad "$3" "missing: $2"; fi; }
lacks() { if grep -q -- "$2" "$1" 2>/dev/null; then bad "$3" "unexpected: $2"; else ok "$3"; fi; }

# --- tests -------------------------------------------------------------------

# A fresh device gets an interface, and no static resolver pair.
t_fresh() {
    setup
    : > "$UCI_FILE"
    run_provision 3gnet ipv4v6 '3g|4g'
    [ "$(uci_get network.modem.apn)" = 3gnet ] \
        && ok "a fresh device gets its APN" || bad "a fresh device gets its APN" "$(cat "$UCI_FILE")"
    [ "$(uci_get network.modem.peerdns)" = 1 ] \
        && ok "a fresh device gets peerdns=1" || bad "a fresh device gets peerdns=1"
    [ -z "$(uci_get network.modem.dns)" ] \
        && ok "a fresh device gets no static DNS" || bad "a fresh device gets no static DNS" "dns=$(uci_get network.modem.dns)"
    lacks "$UCI_CALLS" "network.modem.dns" "the script never writes network.modem.dns"
}

# Issue #112: deleting the DNS must survive.  Before the fix, the empty value
# was itself a trigger, so every boot re-entered the block.
t_empty_dns_is_stable() {
    setup
    seed_good
    run_provision 3gnet ipv4v6 '3g|4g'
    lacks "$LOG" "Configuring" "an empty dns does not force a reconfigure"
    [ -z "$(uci_get network.modem.dns)" ] \
        && ok "an empty dns stays empty" || bad "an empty dns stays empty" "dns=$(uci_get network.modem.dns)"
    lacks "$CALLS" "reload" "an empty dns does not reload netifd"
}

# A real change still reconfigures.
t_change_reconfigures() {
    setup
    seed_good
    run_provision other.apn ipv4v6 4g
    has "$LOG" "Configuring" "a changed APN reconfigures"
    [ "$(uci_get network.modem.apn)" = other.apn ] \
        && ok "a changed APN is written" || bad "a changed APN is written"
}

# The pair this script used to write is removed from units that still have it.
t_legacy_pair_removed() {
    setup
    seed_good
    printf 'network.modem.dns=8.8.8.8 1.1.1.1\n' >> "$UCI_FILE"
    run_provision 3gnet ipv4v6 '3g|4g'
    [ -z "$(uci_get network.modem.dns)" ] \
        && ok "the shipped DNS pair is removed" || bad "the shipped DNS pair is removed" "dns=$(uci_get network.modem.dns)"
    has "$LOG" "Removed the fixed DNS pair" "the removal is logged"
}

# The operator's own resolvers are not the script's to remove.
t_user_dns_kept() {
    setup
    seed_good
    printf 'network.modem.dns=222.85.85.85 222.88.88.88\n' >> "$UCI_FILE"
    run_provision 3gnet ipv4v6 '3g|4g'
    [ "$(uci_get network.modem.dns)" = "222.85.85.85 222.88.88.88" ] \
        && ok "an operator's own DNS is kept" || bad "an operator's own DNS is kept" "dns=$(uci_get network.modem.dns)"
    lacks "$LOG" "Removed the fixed DNS pair" "no removal is logged for a foreign DNS"
}

# With peerdns off the static list is load-bearing, even if it is our old pair.
t_peerdns_off_keeps_pair() {
    setup
    seed_good
    sed -i 's/^network\.modem\.peerdns=1$/network.modem.peerdns=0/' "$UCI_FILE"
    printf 'network.modem.dns=8.8.8.8 1.1.1.1\n' >> "$UCI_FILE"
    run_provision 3gnet ipv4v6 '3g|4g'
    [ "$(uci_get network.modem.dns)" = "8.8.8.8 1.1.1.1" ] \
        && ok "the pair is kept when peerdns is off" || bad "the pair is kept when peerdns is off"
}

# The carrier table's Mode column is the per-carrier policy: '4g' pins the
# modem to LTE (a CS call would be silent -- the DSP session follows the IMS
# registration), '3g|4g' keeps the fallback.
t_table_mode_pins_lte() {
    setup
    : > "$UCI_FILE"
    run_provision 3gnet ipv4v6 4g
    [ "$(uci_get network.modem.allowedmode)" = 4g ] \
        && ok "a '4g' row pins allowedmode" \
        || bad "a '4g' row pins allowedmode" "$(uci_get network.modem.allowedmode)"
    [ -z "$(uci_get network.modem.preferredmode)" ] \
        && ok "a '4g' row drops the preferred mode" \
        || bad "a '4g' row drops the preferred mode" "$(uci_get network.modem.preferredmode)"
}

# The default row keeps 4G preferred with 3G fallback.
t_table_mode_allows_3g() {
    setup
    : > "$UCI_FILE"
    run_provision 3gnet ipv4v6 '3g|4g'
    [ "$(uci_get network.modem.allowedmode)" = "3g|4g" ] \
        && ok "a '3g|4g' row allows the fallback" \
        || bad "a '3g|4g' row allows the fallback" "$(uci_get network.modem.allowedmode)"
    [ "$(uci_get network.modem.preferredmode)" = 4g ] \
        && ok "a '3g|4g' row prefers 4G" \
        || bad "a '3g|4g' row prefers 4G" "$(uci_get network.modem.preferredmode)"
}

# allowed_mode in uci wins over the table for every carrier.
t_uci_overrides_table() {
    setup
    : > "$UCI_FILE"
    printf 'qcom-carrier-autocfg.main.allowed_mode=4g\n' >> "$UCI_FILE"
    run_provision 3gnet ipv4v6 '3g|4g'
    [ "$(uci_get network.modem.allowedmode)" = 4g ] \
        && ok "allowed_mode overrides the table" \
        || bad "allowed_mode overrides the table" "$(uci_get network.modem.allowedmode)"
    [ -z "$(uci_get network.modem.preferredmode)" ] \
        && ok "an overriding single-RAT policy drops the preferred mode" \
        || bad "an overriding single-RAT policy drops the preferred mode" "$(uci_get network.modem.preferredmode)"
}

# allowed_mode=auto leaves the decision to the table.
t_uci_auto_uses_table() {
    setup
    : > "$UCI_FILE"
    printf 'qcom-carrier-autocfg.main.allowed_mode=auto\n' >> "$UCI_FILE"
    run_provision 3gnet ipv4v6 4g
    [ "$(uci_get network.modem.allowedmode)" = 4g ] \
        && ok "allowed_mode=auto follows the table" \
        || bad "allowed_mode=auto follows the table" "$(uci_get network.modem.allowedmode)"
}

# A preferred mode outside the allowed set is dropped, not written.
t_bad_preferred_dropped() {
    setup
    : > "$UCI_FILE"
    printf 'qcom-carrier-autocfg.main.preferred_mode=2g\n' >> "$UCI_FILE"
    run_provision 3gnet ipv4v6 '3g|4g'
    [ -z "$(uci_get network.modem.preferredmode)" ] \
        && ok "an invalid preferred mode is dropped" \
        || bad "an invalid preferred mode is dropped" "$(uci_get network.modem.preferredmode)"
}

# UZ801 / UF02 share the HiMI baseband family whose firmware rejects
# mmcli --3gpp-set-initial-eps-bearer-settings with QMI error 81.  The
# provisioner must remove init_epsbearer instead of writing 'default', or the
# modemmanager proto keeps rejecting it on every connect.
t_himi_board_drops_init_epsbearer() {
    local board
    for board in 'yiming,uz801-v3' 'uz801' 'uf02,250605v0s'; do
        setup
        printf '%s\n' "$board" > "$BOARD_NAME_FILE"
        seed_good
        run_provision 3gnet ipv4v6 '3g|4g'
        [ -z "$(uci_get network.modem.init_epsbearer)" ] \
            && ok "$board drops init_epsbearer" \
            || bad "$board drops init_epsbearer" "init_epsbearer=$(uci_get network.modem.init_epsbearer)"
        has "$LOG" "Configuring" "$board reconfigures the stale default EPS setting"
        lacks "$UCI_CALLS" "network.modem.init_epsbearer=default" "$board never writes init_epsbearer=default"
    done
}

# Once removed, the missing init_epsbearer is the settled state and must not
# make the daemon reload netifd every 10 seconds.
t_himi_board_settled_without_init_epsbearer() {
    setup
    printf 'yiming,uz801-v3\n' > "$BOARD_NAME_FILE"
    seed_good
    sed -i '/^network\.modem\.init_epsbearer=/d' "$UCI_FILE"
    run_provision 3gnet ipv4v6 '3g|4g'
    lacks "$LOG" "Configuring" "a settled UZ801 does not reconfigure"
    lacks "$CALLS" "reload" "a settled UZ801 does not reload netifd"
}

# Boards outside the HiMI/HM02 family keep the upstream default behaviour.
t_other_board_keeps_init_epsbearer() {
    setup
    printf 'mf800b-lcd,generic\n' > "$BOARD_NAME_FILE"
    seed_good
    run_provision 3gnet ipv4v6 '3g|4g'
    [ "$(uci_get network.modem.init_epsbearer)" = default ] \
        && ok "a non-HiMI board keeps init_epsbearer=default" \
        || bad "a non-HiMI board keeps init_epsbearer=default" "init_epsbearer=$(uci_get network.modem.init_epsbearer)"
    lacks "$LOG" "Configuring" "a seeded non-HiMI board needs no reconfigure"
}

# Rows selecting the tested Commercial-Reliance profile must resolve to it.
# The MCFG activation path below also treats it as mandatory for those rows.
t_reliance_rows_map_to_reliance() {
    setup
    local pair op name got
    for pair in \
        "405861|Carrier A" \
        "42902|Carrier B"; do
        op=${pair%%|*}
        name=${pair#*|}
        got=$(
            (
                load_script
                CUSTOM_APN_DB="$TMP/none"
                SYSTEM_APN_DB="$ROOT/packages/qcom-carrier-autocfg/files/apns.tsv"
                lookup_carrier_profile "$op" "$name" ""
                printf '%s\n' "$CARRIER_MBN"
            ) 2>/dev/null | tail -n1
        )
        if [ "$got" = "generic/apac/reliance/commerci/mcfg_sw.mbn" ]; then
            ok "$op maps to Commercial-Reliance"
        else
            bad "$op maps to Commercial-Reliance" "$got"
        fi
    done
}

# Airtel rows and the operator-name fallback must select the packaged hybrid.
t_airtel_rows_map_to_airtel_hybrid() {
    setup
    local pair op name got
    for pair in \
        "40410|Carrier A" \
        "40445|Carrier B" \
        "405054|Carrier C" \
        "99999|Airtel"; do
        op=${pair%%|*}
        name=${pair#*|}
        got=$(
            (
                load_script
                CUSTOM_APN_DB="$TMP/none"
                SYSTEM_APN_DB="$ROOT/packages/qcom-carrier-autocfg/files/apns.tsv"
                lookup_carrier_profile "$op" "$name" ""
                printf '%s\n' "$CARRIER_MBN"
            ) 2>/dev/null | tail -n1
        )
        if [ "$got" = "generic/apac/airtel/commerci/mcfg_sw.mbn" ]; then
            ok "$op/$name maps to Airtel hybrid"
        else
            bad "$op/$name maps to Airtel hybrid" "$got"
        fi
    done
}

# NTC rows and the operator-name fallback must select the packaged hybrid.
t_ntc_rows_map_to_ntc_hybrid() {
    setup
    local pair op name got
    for pair in \
        "42901|Carrier A" \
        "99998|NTC" \
        "99997|Namaste" \
        "99996|Nepal Telecom"; do
        op=${pair%%|*}
        name=${pair#*|}
        got=$(
            (
                load_script
                CUSTOM_APN_DB="$TMP/none"
                SYSTEM_APN_DB="$ROOT/packages/qcom-carrier-autocfg/files/apns.tsv"
                lookup_carrier_profile "$op" "$name" ""
                printf '%s\n' "$CARRIER_MBN"
            ) 2>/dev/null | tail -n1
        )
        if [ "$got" = "generic/apac/ntc/commerci/mcfg_sw.mbn" ]; then
            ok "$op/$name maps to NTC hybrid"
        else
            bad "$op/$name maps to NTC hybrid" "$got"
        fi
    done
}

# lookup_carrier_profile() must not confuse a '3g|4g' mode with a field
# separator.  It used to join the columns with '|' and cut them apart again,
# which made the MBN path the fifth pipe-field -- "4g".
t_lookup_mode_with_pipe() {
    setup
    printf '42902\tNcell\tweb\tipv4\t3g|4g\tgeneric/x/mcfg_sw.mbn\n' > "$TMP/custom.tsv"
    out="$(
        load_script
        CUSTOM_APN_DB="$TMP/custom.tsv"
        SYSTEM_APN_DB="$TMP/none"
        lookup_carrier_profile 42902 "Ncell" ""
        printf '%s|%s|%s\n' "$CARRIER_APN" "$CARRIER_MODE" "$CARRIER_MBN"
    )"
    last="$(printf '%s\n' "$out" | tail -n1)"
    [ "$last" = "web|3g|4g|generic/x/mcfg_sw.mbn" ] \
        && ok "a '3g|4g' mode survives the lookup" \
        || bad "a '3g|4g' mode survives the lookup" "$last"
}

FIXED_LTE_KV='modem.generic.supported-modes.length            : 1
modem.generic.supported-modes.value[1]        : allowed: 4g; preferred: none'
ELEVEN_MODE_KV='modem.generic.supported-modes.length : 11
modem.generic.supported-modes.value[1] : allowed: 2g; preferred: none
modem.generic.supported-modes.value[2] : allowed: 3g; preferred: none
modem.generic.supported-modes.value[3] : allowed: 2g, 3g; preferred: 3g
modem.generic.supported-modes.value[4] : allowed: 2g, 3g; preferred: 2g
modem.generic.supported-modes.value[5] : allowed: 2g, 4g; preferred: 4g
modem.generic.supported-modes.value[6] : allowed: 2g, 4g; preferred: 2g
modem.generic.supported-modes.value[7] : allowed: 3g, 4g; preferred: 4g
modem.generic.supported-modes.value[8] : allowed: 3g, 4g; preferred: 3g
modem.generic.supported-modes.value[9] : allowed: 2g, 3g, 4g; preferred: 4g
modem.generic.supported-modes.value[10] : allowed: 2g, 3g, 4g; preferred: 3g
modem.generic.supported-modes.value[11] : allowed: 2g, 3g, 4g; preferred: 2g
modem.generic.current-modes : allowed: 2g, 3g, 4g; preferred: 2g'

MULTI_KV='modem.generic.supported-modes.length            : 2
modem.generic.supported-modes.value[1]        : allowed: 4g; preferred: none
modem.generic.supported-modes.value[2]        : allowed: 3g, 4g; preferred: 4g'

run_provision_with_kv() {
    (
        load_script
        carrier_modem_kv() { printf '%s\n' "$FIXTURE_MODEM_KV"; }
        provision_network "$1" "$2" "$3"
    ) >/dev/null 2>&1
}

run_provision_with_kv_flag() {
    (
        load_script
        carrier_modem_kv() {
            [ -f "$FIXTURE_KV_FAIL" ] && return 1
            printf '%s\n' "$FIXTURE_MODEM_KV"
        }
        provision_network "$1" "$2" "$3"
    ) >/dev/null 2>&1
}

run_lookup() {
    (
        load_script
        lookup_carrier_profile "$1" "$2" ""
        printf '%s|%s|%s\n' "$CARRIER_APN" "$CARRIER_IPTYPE" "$CARRIER_MODE"
    ) 2>/dev/null | tail -n1
}

setup_cache() {
    setup
    export STORED_IMSI_FILE="$TMP/stored-imsi"
    printf 'fixture-sim\n' > "$STORED_IMSI_FILE"
    printf 'network.modem.apn=internet.tele2.ru\n' > "$UCI_FILE"
    : > "$CALLS"
    cat > "$TMP/bin/mmcli" <<'EOF'
#!/bin/sh
printf 'MMCLI %s\n' "$*" >> "$CALLS"
printf '%s\n' "$CACHE_KV"
EOF
    chmod +x "$TMP/bin/mmcli"
}

cache_kv() {
    printf '%s\n' \
        "modem.generic.current-modes                     : $1" \
        'modem.3gpp.operator-code                        : 25020' \
        'modem.3gpp.eps.initial-bearer.settings.apn        : internet.tele2.ru' \
        'modem.generic.bearers.length                    : 0' \
        'modem.generic.state                            : connected'
}

run_cache_check() {
    local is_jio="$1" mode="$2" target_op="${3:-25020}"
    (
        load_script
        STORED_IMSI_FILE="$TMP/stored-imsi"
        flush_bearer_cache() { printf 'flush %s\n' "$*" >> "$CALLS"; }
        reset_baseband_cache() { printf 'reset %s\n' "$*" >> "$CALLS"; }
        check_and_flush_radio_cache modem internet.tele2.ru ipv4 fixture-sim \
            "$target_op" Generic "$is_jio" "$mode"
    ) >/dev/null 2>&1
}

t_unknown_carrier_preserves_ip_type() {
    setup
    printf 'network.modem.apn=internet.tele2.ru\nnetwork.modem.iptype=ipv4\n' > "$UCI_FILE"
    [ "$(run_lookup 25020 'TELE2 RU')" = 'internet.tele2.ru|ipv4|4g' ] \
        && ok 'an unknown carrier keeps a selected IPv4 family' \
        || bad 'an unknown carrier keeps a selected IPv4 family' "$(run_lookup 25020 'TELE2 RU')"
}

t_unknown_carrier_first_boot_defaults_ip_type() {
    setup
    : > "$UCI_FILE"
    [ "$(run_lookup 25020 'TELE2 RU')" = 'internet|ipv4v6|4g' ] \
        && ok 'a first boot without a selection uses dual stack' \
        || bad 'a first boot without a selection uses dual stack' "$(run_lookup 25020 'TELE2 RU')"
}

t_custom_row_ip_authoritative() {
    setup
    printf '25020\tTELE2 custom\tsomeapn\tipv6\t4g\tgeneric/x/mcfg_sw.mbn\n' > "$TMP/custom.tsv"
    out=$(
        load_script
        CUSTOM_APN_DB="$TMP/custom.tsv"
        SYSTEM_APN_DB="$TMP/none"
        lookup_carrier_profile 25020 'TELE2 RU' ''
        printf '%s|%s\n' "$CARRIER_APN" "$CARRIER_IPTYPE"
    )
    [ "$(printf '%s\n' "$out" | tail -n1)" = 'someapn|ipv6' ] \
        && ok 'an explicit custom row stays authoritative' \
        || bad 'an explicit custom row stays authoritative' "$out"
}

t_immutable_modem_drives_generated_policy() {
    setup
    export FIXTURE_MODEM_KV="$FIXED_LTE_KV"
    run_provision_with_kv internet ipv4 '3g|4g'
    [ "$(uci_get network.modem.allowedmode)" = 4g ] \
        && ok 'the generated policy follows the supported combination' \
        || bad 'the generated policy follows the supported combination' "$(uci_get network.modem.allowedmode)"
    [ -z "$(uci_get network.modem.preferredmode)" ] \
        && ok 'an obsolete generated preference is cleared' \
        || bad 'an obsolete generated preference is cleared' "$(uci_get network.modem.preferredmode)"
}

t_explicit_incompatible_policy_reported() {
    setup
    printf 'qcom-carrier-autocfg.main.allowed_mode=3g|4g\n' >> "$UCI_FILE"
    export FIXTURE_MODEM_KV="$FIXED_LTE_KV"
    run_provision_with_kv internet ipv4 4g
    has "$LOG" 'cannot be applied' 'an unsatisfiable explicit policy is reported'
    [ "$(uci_get network.modem.allowedmode)" = '3g|4g' ] \
        && ok 'an explicit policy is not silently cleared' \
        || bad 'an explicit policy is not silently cleared' "$(uci_get network.modem.allowedmode)"
}

t_unreadable_capability_keeps_generated_policy() {
    setup
    export FIXTURE_MODEM_KV='modem.generic.supported-modes.length            : 0'
    run_provision_with_kv internet ipv4 '3g|4g'
    [ "$(uci_get network.modem.allowedmode)" = '3g|4g' ] \
        && ok 'unreadable capability leaves the generated policy alone' \
        || bad 'unreadable capability leaves the generated policy alone' "$(uci_get network.modem.allowedmode)"
}

t_cache_fixed_lte_no_flush() {
    setup_cache
    export CACHE_KV="$(cache_kv 'allowed: 4g; preferred: none')
modem.generic.supported-modes.length            : 1
modem.generic.supported-modes.value[1]        : allowed: 4g; preferred: none"
    run_cache_check 0 4g
    lacks "$CALLS" '^flush ' 'a fixed LTE cache needs no bearer flush'
    lacks "$CALLS" '^reset ' 'a fixed LTE cache needs no power cycle'
}

t_cache_immutable_no_3g_no_flush() {
    setup_cache
    export CACHE_KV="$(cache_kv 'allowed: 4g; preferred: none')
modem.generic.supported-modes.length            : 1
modem.generic.supported-modes.value[1]        : allowed: 4g; preferred: none"
    run_cache_check 0 '3g|4g'
    lacks "$CALLS" '^flush ' 'an immutable LTE-only modem is not a stale cache'
    lacks "$CALLS" '^reset ' 'an immutable LTE-only modem needs no power cycle'
}

t_cache_multi_mode_no_flush() {
    setup_cache
    export CACHE_KV="$(cache_kv 'allowed: 3g, 4g; preferred: 4g')
modem.generic.supported-modes.length            : 2
modem.generic.supported-modes.value[1]        : allowed: 4g; preferred: none
modem.generic.supported-modes.value[2]        : allowed: 3g, 4g; preferred: 4g"
    run_cache_check 0 '3g|4g'
    lacks "$CALLS" '^flush ' 'a matching multi-mode cache needs no flush'
    lacks "$CALLS" '^reset ' 'a matching multi-mode cache needs no power cycle'
}

t_cache_lte_only_policy_no_flush() {
    setup_cache
    export CACHE_KV="$(cache_kv 'allowed: 4g; preferred: none')
modem.generic.supported-modes.length            : 2
modem.generic.supported-modes.value[1]        : allowed: 4g; preferred: none
modem.generic.supported-modes.value[2]        : allowed: 3g, 4g; preferred: 4g"
    run_cache_check 0 4g
    lacks "$CALLS" '^flush ' 'an intentional LTE-only policy needs no flush'
}

t_cache_real_mismatch_still_flushes() {
    setup_cache
    export CACHE_KV="$(cache_kv 'allowed: 3g, 4g; preferred: 4g')
modem.generic.supported-modes.length            : 2
modem.generic.supported-modes.value[1]        : allowed: 4g; preferred: none
modem.generic.supported-modes.value[2]        : allowed: 3g, 4g; preferred: 4g"
    printf 'other-sim\n' > "$STORED_IMSI_FILE"
    run_cache_check 0 4g
    has "$CALLS" '^flush ' 'a SIM change still flushes the cache'
    lacks "$CALLS" '^reset ' 'a padded connected key is read as connected'
}

t_cache_jio_control_still_flushes() {
    setup_cache
    export CACHE_KV="$(cache_kv 'allowed: 3g, 4g; preferred: 4g')
modem.generic.supported-modes.length            : 2
modem.generic.supported-modes.value[1]        : allowed: 4g; preferred: none
modem.generic.supported-modes.value[2]        : allowed: 3g, 4g; preferred: 4g"
    run_cache_check 1 4g
    has "$CALLS" '^flush ' 'a configurable Jio modem with 3G still flushes'
}

# Issue #261: modem.3gpp.operator-code is the serving PLMN, so a roaming
# network legitimately differs from the SIM's home operator-code.
t_cache_roaming_operator_mismatch_no_flush() {
    setup_cache
    export CACHE_KV="$(cache_kv 'allowed: 3g, 4g; preferred: 4g')
modem.3gpp.registration-state                     : roaming
modem.generic.supported-modes.length            : 2
modem.generic.supported-modes.value[1]        : allowed: 4g; preferred: none
modem.generic.supported-modes.value[2]        : allowed: 3g, 4g; preferred: 4g"
    run_cache_check 0 '3g|4g' 20801
    lacks "$CALLS" '^flush ' 'a roaming serving PLMN does not trigger a flush'
    lacks "$CALLS" '^reset ' 'a roaming serving PLMN does not power-cycle the modem'
}

t_cache_home_operator_mismatch_flushes() {
    setup_cache
    export CACHE_KV="$(cache_kv 'allowed: 3g, 4g; preferred: 4g')
modem.3gpp.registration-state                     : home
modem.generic.supported-modes.length            : 2
modem.generic.supported-modes.value[1]        : allowed: 4g; preferred: none
modem.generic.supported-modes.value[2]        : allowed: 3g, 4g; preferred: 4g"
    run_cache_check 0 '3g|4g' 20801
    has "$CALLS" '^flush ' 'a non-roaming operator mismatch still flushes'
}

# Issue #261: --set-power-state-on restores power but leaves the modem
# disabled in ModemManager; cycle_modem_radio must explicitly enable it.
t_cycle_modem_radio_enables_modem() {
    setup
    export STATE_FILE="$TMP/power-state"
    cat > "$TMP/bin/mmcli" <<'EOF'
#!/bin/sh
printf 'MMCLI %s\n' "$*" >> "$CALLS"
for a in "$@"; do
    case "$a" in
        --set-power-state-low) echo disabled > "$STATE_FILE" ;;
        --set-power-state-on) : ;;
        -e|--enable) echo enabled > "$STATE_FILE" ;;
    esac
done
exit 0
EOF
    cat > "$TMP/bin/qmicli" <<'EOF'
#!/bin/sh
printf 'QMICLI %s\n' "$*" >> "$CALLS"
[ "$(cat "$STATE_FILE" 2>/dev/null)" = enabled ]
EOF
    chmod +x "$TMP/bin/mmcli" "$TMP/bin/qmicli"
    if ( load_script; cycle_modem_radio /org/freedesktop/ModemManager1/Modem/0 /dev/wwan0qmi0 ) >/dev/null 2>&1; then
        ok 'cycle_modem_radio re-enables the disabled modem'
    else
        bad 'cycle_modem_radio left the modem disabled'
    fi
    has "$CALLS" 'MMCLI .* -e$' 'cycle_modem_radio invokes mmcli -e'
}

# Issue #249: the deliberate teardown/radio cycle must be marked while it is
# in progress so the proto handler can suppress the expected DISCONNECT_FAILED,
# and the marker must be removed once the cycle ends.
t_cycle_cache_marks_deliberate_teardown() {
    setup_cache
    export QCOM_CARRIER_CYCLE_MARKER="$TMP/cycle-marker"
    printf 'different-sim\n' > "$STORED_IMSI_FILE"
    (
        load_script
        STORED_IMSI_FILE="$TMP/stored-imsi"
        ifdown() {
            printf 'ifdown marker=%s\n' "$(sed -n '1p' "$QCOM_CARRIER_CYCLE_MARKER" 2>/dev/null)" >> "$CALLS"
        }
        ls() { printf '/dev/wwan0qmi0\n'; }
        mmcli() {
            case "$*" in
                *"--simple-disconnect"*) return 0 ;;
                *-K*|*"--output-keyvalue"*) printf 'modem.generic.state : disabled\n' ;;
                *) return 0 ;;
            esac
        }
        qmicli() {
            case "$*" in
                *--wds-modify-profile=*) echo 'successfully modified' ;;
                *--wds-get-lte-attach-parameters*)
                    printf "APN: 'internet.tele2.ru'\nIP support type: 'ipv4'\n" ;;
                *) return 0 ;;
            esac
        }
        reset_baseband_cache() {
            printf 'reset marker=%s\n' "$(sed -n '1p' "$QCOM_CARRIER_CYCLE_MARKER" 2>/dev/null)" >> "$CALLS"
        }
        check_and_flush_radio_cache modem internet.tele2.ru ipv4 different-sim 25020 Generic 0 4g
    ) >/dev/null 2>&1
    [ "$(sed -n 's/^ifdown marker=//p' "$CALLS" | head -n1)" = "$$" ] \
        && ok 'the cache flush runs with the carrier-cycle marker set' \
        || bad 'the cache flush runs with the carrier-cycle marker set' "$(cat "$CALLS")"
    [ "$(sed -n 's/^reset marker=//p' "$CALLS" | head -n1)" = "$$" ] \
        && ok 'the baseband reset runs with the carrier-cycle marker set' \
        || bad 'the baseband reset runs with the carrier-cycle marker set' "$(cat "$CALLS")"
    [ ! -e "$QCOM_CARRIER_CYCLE_MARKER" ] \
        && ok 'the carrier-cycle marker is removed after the flush' \
        || bad 'the carrier-cycle marker is removed after the flush'
}

t_uz801_migration_two_passes() {
    setup
    printf 'yiming,uz801-v3\n' > "$BOARD_NAME_FILE"
    cat > "$UCI_FILE" <<'EOF'
network.modem.apn=internet.tele2.ru
network.modem.iptype=ipv4
network.modem.proto=modemmanager
network.modem.allowedmode=4g
network.modem.preferredmode=4g
network.modem.init_epsbearer=default
network.modem.peerdns=1
EOF
    export FIXTURE_MODEM_KV="$FIXED_LTE_KV"
    run_provision_with_kv internet.tele2.ru ipv4 '3g|4g'
    [ "$(uci_get network.modem.iptype)" = ipv4 ] \
        && ok 'the migration preserves IPv4' || bad 'the migration preserves IPv4' "$(uci_get network.modem.iptype)"
    [ -z "$(uci_get network.modem.init_epsbearer)" ] \
        && ok 'the migration removes stale EPS' || bad 'the migration removes stale EPS' "$(uci_get network.modem.init_epsbearer)"
    [ "$(uci_get network.modem.allowedmode)" = 4g ] \
        && ok 'the migration keeps the supported combination' \
        || bad 'the migration keeps the supported combination' "$(uci_get network.modem.allowedmode)"
    [ -z "$(uci_get network.modem.preferredmode)" ] \
        && ok 'the migration clears the obsolete preference' \
        || bad 'the migration clears the obsolete preference' "$(uci_get network.modem.preferredmode)"
    [ "$(grep -c reload "$CALLS")" -le 1 ] \
        && ok 'the migration reloads netifd at most once' \
        || bad 'the migration reloads netifd at most once' "$(grep -c reload "$CALLS")"
    local before
    before=$(wc -l < "$UCI_CALLS")
    run_provision_with_kv internet.tele2.ru ipv4 '3g|4g'
    [ "$(wc -l < "$UCI_CALLS")" = "$before" ] \
        && ok 'the settled pass writes nothing' \
        || bad 'the settled pass writes nothing' "$(wc -l < "$UCI_CALLS")"
    [ "$(grep -c reload "$CALLS")" -le 1 ] \
        && ok 'the settled pass does not reload netifd' \
        || bad 'the settled pass does not reload netifd'
}

# Issue #261: LAST_OPERATOR_CODE/LAST_IMSI used to be overwritten before the
# if/elif that compares them.  An operator change with an unchanged IMSI must
# take the HOT-SWAP branch, not the cache-mismatch branch.
t_main_loop_detects_operator_change() {
    setup
    export STORED_IMSI_FILE="$TMP/stored-imsi" SCRIPT TMP
    export OP_FILE="$TMP/op" IMSI_FILE="$TMP/imsi"
    export LOOP_COUNT="$TMP/loop-count" MAIN_OUT="$TMP/main-out"
    printf '25020\n' > "$OP_FILE"
    printf 'fixture-imsi\n' > "$IMSI_FILE"
    echo 0 > "$LOOP_COUNT"
    cat > "$TMP/main-preamble" <<'EOF'
QCOM_CARRIER_AUTOCFG_LIB_ONLY=1 . "$SCRIPT"
STORED_IMSI_FILE="$TMP/stored-imsi"
mmcli() {
    case "$*" in
        -L) printf '/org/freedesktop/ModemManager1/Modem/0\n' ;;
        -i*) printf 'sim.properties.operator-code : %s\nsim.properties.operator-name : Test\nsim.properties.imsi : %s\n' "$(cat "$OP_FILE")" "$(cat "$IMSI_FILE")" ;;
        -m*) printf 'modem.generic.sim : /org/freedesktop/ModemManager1/SIM/0\n' ;;
    esac
}
lookup_carrier_profile() {
    CARRIER_NAME=Generic
    CARRIER_APN=internet
    CARRIER_IPTYPE=ipv4
    CARRIER_MODE=4g
    CARRIER_MBN=generic/common/row/gen_3gpp/mcfg_sw.mbn
}
provision_carrier_mbn() { :; }
check_and_flush_radio_cache() { :; }
provision_network() { :; }
provision_carrier_bands() { :; }
connect_bearer() {
    printf 'CONNECT %s\n' "$*" >> "$MAIN_OUT"
    [ -n "$3" ] && printf '%s\n' "$3" > "$STORED_IMSI_FILE"
}
sleep() {
    n=$(cat "$LOOP_COUNT")
    n=$((n + 1))
    echo "$n" > "$LOOP_COUNT"
    if [ "$n" = 1 ]; then
        echo 25002 > "$OP_FILE"
        return 0
    fi
    exit 0
}
EOF
    {
        cat "$TMP/main-preamble"
        sed -n '/^INITIAL_BOOT_PROVISION=1/,$p' "$SCRIPT"
    } | bash -s > "$MAIN_OUT" 2>&1
    has "$MAIN_OUT" 'HOT-SWAP: Live APN' 'an operator change with the same IMSI takes the hot-swap branch'
    lacks "$MAIN_OUT" 'RADIO CACHE MISMATCH' 'an operator change is not misread as a cache mismatch'
}

# --- carrier MCFG fixtures (issue #206) --------------------------------------

# Stubs for provision_carrier_mbn(): a QMI device, a PDC list, the NV item and
# the IMS service.  The test rewrites $LISTFILE to describe the store.
setup_mcfg() {
    setup
    export LISTFILE="$TMP/pdc" NVDIR="$TMP/nv"
    export MCFG_DIR="$TMP/mcfg" PKG_MCFG_DIR="$TMP/pkgmcfg"
    export MCFG_ATTEMPTS="$TMP/attempts" MCFG_OWNED="$TMP/owned"
    export MCFG_UPLOADED="$TMP/uploaded"
    export MODEM_ONLINE_BIN="$TMP/bin/uf896-modem-online"
    mkdir -p "$NVDIR" "$MCFG_DIR/mcfg_sw/generic/china/cu/csfb/ss/commerci"
    echo 05 > "$NVDIR/val"
    echo 01 > "$NVDIR/ims_enable"
    : > "$LISTFILE"
    : > "$LOG"
    # The packaged MBN: 19132 bytes, as on the reporting unit.
    dd if=/dev/zero of="$MCFG_DIR/mcfg_sw/generic/china/cu/csfb/ss/commerci/mcfg_sw.mbn" \
        bs=19132 count=1 2>/dev/null

    cat > "$TMP/bin/ls" <<'EOF'
#!/bin/sh
printf '/dev/wwan0qmi0\n'
EOF
    cat > "$TMP/bin/qmicli" <<'EOF'
#!/bin/sh
for a in "$@"; do
    case "$a" in
        --pdc-list-configs=software)
            if [ "${LIST_FAIL:-0}" = 1 ]; then
                echo "error: couldn't get config info: Internal" >&2
                exit 1
            fi
            cat "$LISTFILE"
            exit 0
            ;;
        --pdc-load-config=*)
            echo "LOAD" >> "$LOG"
            printf '\tDescription: %s\n\tSize:        %s\n\tStatus:      Inactive\n\tVersion:     %s\n\tID:          33:33\n' \
                "${LOAD_DESC:-Commercial-CSFB-SS-CU}" "${LOAD_SIZE:-19132}" \
                "${LOAD_VERSION:-0x2011555}" >> "$LISTFILE"
            ;;
        --pdc-activate-config=*)
            echo "ACTIVATE ${a#*=}" >> "$LOG"
            id="${a#*=}"; id="${id#software,}"
            python3 - "$LISTFILE" "$id" <<'PY'
import sys
path, wid = sys.argv[1], sys.argv[2]
blocks, cur = [], []
for line in open(path).read().splitlines():
    if line.lstrip().startswith("Description:") and cur:
        blocks.append(cur); cur = []
    cur.append(line)
if cur:
    blocks.append(cur)
out = []
for block in blocks:
    bid = None
    for line in block:
        if line.lstrip().startswith("ID:"):
            bid = line.strip().split(None, 1)[1]
    for line in block:
        if line.lstrip().startswith("Status:"):
            line = "\tStatus:      " + ("Active" if bid == wid else "Inactive")
        out.append(line)
open(path, "w").write("\n".join(out) + "\n")
PY
            ;;
        --pdc-deactivate-config=*) echo "DEACTIVATE ${a#*=}" >> "$LOG" ;;
        --pdc-delete-config=*)
            id="${a#*=}"; id="${id#software,}"
            awk -v id="$id" '
                /^[[:space:]]*Description:/ { blk = ""; keep = 1 }
                { blk = blk $0 "\n" }
                /^[[:space:]]*ID:/ { if ($2 == id) keep = 0; if (keep) printf "%s", blk }
            ' "$LISTFILE" > "$LISTFILE.new" && mv "$LISTFILE.new" "$LISTFILE"
            echo "DELETE software,$id" >> "$LOG"
            echo "[/dev/wwan0qmi0] Successfully deleted config"
            ;;
    esac
done
exit 0
EOF
    cat > "$TMP/bin/diag_efs" <<'EOF'
#!/bin/sh
case "$1" in
    get)
        case "$2" in
            */IMS_enable) echo "value == $(cat "$NVDIR/ims_enable" 2>/dev/null)" ;;
            *) echo "value == $(cat "$NVDIR/val")" ;;
        esac
        ;;
    put)
        val="$(od -An -tu1 "$2" 2>/dev/null | tr -d ' ')"
        case "$3" in
            */IMS_enable)
                if [ "$val" = 1 ]; then
                    printf '01' > "$NVDIR/ims_enable"
                else
                    printf '00' > "$NVDIR/ims_enable"
                fi
                ;;
            *)
                # The written byte is the new value: 0x05 restores, 0x00 disables.
                if [ "$val" = 5 ]; then
                    printf '05' > "$NVDIR/val"
                else
                    printf '00' > "$NVDIR/val"
                fi
                ;;
        esac
        echo "PUT" >> "$LOG"
        ;;
esac
exit 0
EOF
    cat > "$TMP/bin/diag_logtool" <<'EOF'
#!/bin/sh
exit 0
EOF
    cat > "$TMP/bin/qrtr-lookup" <<'EOF'
#!/bin/sh
[ "${IMS:-0}" = 1 ] && echo "33 0 0 0 ims"
exit 0
EOF
    cat > "$TMP/bin/volte-setup" <<'EOF'
#!/bin/sh
printf 'VOLTE %s\n' "$*" >> "$VOLTE_LOG"
exit 0
EOF
    chmod +x "$TMP/bin/ls" "$TMP/bin/qmicli" "$TMP/bin/diag_efs" \
        "$TMP/bin/diag_logtool" "$TMP/bin/qrtr-lookup" "$TMP/bin/volte-setup"
}

run_mcfg() {
    ( load_script; provision_carrier_mbn "$1" ) >/dev/null 2>&1
}

# Issue #206: the board already runs a factory config for this carrier, at a
# different size.  It must be left alone -- no upload, no activation, no NV
# write.  Before the fix the size mismatch uploaded a second, higher-version
# entry and the modem then ran a profile that baseband could not drive.
t_generated_multi_rat_is_canonical() {
    setup
    export FIXTURE_MODEM_KV='modem.generic.supported-modes.length            : 1
modem.generic.supported-modes.value[1]        : allowed: 3g, 4g; preferred: 4g'
    run_provision_with_kv internet ipv4 '3g|4g'
    local value
    value=$(uci_get network.modem.allowedmode)
    [ "$value" = '3g|4g' ] \
        && ok 'an immutable multi-RAT combination is stored canonically' \
        || bad 'an immutable multi-RAT combination is stored canonically' "$value"
    case "$value" in
        ''|*[!2345g|]*) bad 'the stored value parses as an mmcli mode list' "$value" ;;
        *) ok 'the stored value parses as an mmcli mode list' ;;
    esac
}

t_explicit_subset_not_accepted() {
    setup
    printf 'qcom-carrier-autocfg.main.allowed_mode=4g\n' >> "$UCI_FILE"
    export FIXTURE_MODEM_KV='modem.generic.supported-modes.length            : 1
modem.generic.supported-modes.value[1]        : allowed: 3g, 4g; preferred: 4g'
    run_provision_with_kv internet ipv4 '3g|4g'
    has "$LOG" 'cannot be applied' 'a proper 4g restriction is reported against a 3g|4g modem'
}

t_eleven_pair_unsupported_automatic_policy_unset() {
    setup
    printf 'yiming,uz801-v3\n' > "$BOARD_NAME_FILE"
    cat > "$UCI_FILE" <<'EOF'
network.modem.apn=internet.tele2.ru
network.modem.iptype=ipv4
network.modem.proto=modemmanager
network.modem.allowedmode=4g
network.modem.preferredmode=4g
network.modem.init_epsbearer=default
network.modem.peerdns=1
EOF
    export FIXTURE_MODEM_KV="$ELEVEN_MODE_KV"
    run_provision_with_kv internet.tele2.ru ipv4 4g
    [ -z "$(uci_get network.modem.allowedmode)" ] \
        && ok 'unsupported automatic policy leaves allowedmode unset' \
        || bad 'unsupported automatic policy leaves allowedmode unset' "$(uci_get network.modem.allowedmode)"
    [ -z "$(uci_get network.modem.preferredmode)" ] \
        && ok 'unsupported automatic policy leaves preferredmode unset' \
        || bad 'unsupported automatic policy leaves preferredmode unset' "$(uci_get network.modem.preferredmode)"
    [ "$(uci_get network.modem.iptype)" = ipv4 ] \
        && ok 'the eleven-pair repair preserves IPv4' || bad 'the eleven-pair repair preserves IPv4' "$(uci_get network.modem.iptype)"
    [ -z "$(uci_get network.modem.init_epsbearer)" ] \
        && ok 'the eleven-pair repair keeps the UZ801 EPS exemption' \
        || bad 'the eleven-pair repair keeps the UZ801 EPS exemption' "$(uci_get network.modem.init_epsbearer)"
    has "$LOG" "not among the modem's supported combinations" 'an unsupported generated pair is reported'
    lacks "$UCI_CALLS" '^network.modem.allowedmode$' 'an unsupported automatic policy deletes allowedmode'
    lacks "$UCI_CALLS" '^network.modem.preferredmode$' 'an unsupported automatic policy deletes preferredmode'
    local before
    before=$(wc -l < "$UCI_CALLS")
    run_provision_with_kv internet.tele2.ru ipv4 4g
    [ "$(wc -l < "$UCI_CALLS")" = "$before" ] \
        && ok 'the eleven-pair settled second pass writes nothing' \
        || bad 'the eleven-pair settled second pass writes nothing' "$(wc -l < "$UCI_CALLS")"
    [ "$(grep -c reload "$CALLS")" -le 1 ] \
        && ok 'the eleven-pair settled second pass does not reload netifd' \
        || bad 'the eleven-pair settled second pass does not reload netifd'
}

t_eleven_pair_supported_automatic_policy_written() {
    setup
    export FIXTURE_MODEM_KV="$ELEVEN_MODE_KV"
    run_provision_with_kv internet ipv4 '3g|4g'
    [ "$(uci_get network.modem.allowedmode)" = '3g|4g' ] \
        && ok 'a supported generated pair is still written' \
        || bad 'a supported generated pair is still written' "$(uci_get network.modem.allowedmode)"
    [ "$(uci_get network.modem.preferredmode)" = 4g ] \
        && ok 'a supported generated preference is still written' \
        || bad 'a supported generated preference is still written' "$(uci_get network.modem.preferredmode)"
}

t_eleven_pair_explicit_policy_not_relaxed() {
    setup
    printf 'qcom-carrier-autocfg.main.allowed_mode=4g\n' >> "$UCI_FILE"
    export FIXTURE_MODEM_KV="$ELEVEN_MODE_KV"
    run_provision_with_kv internet ipv4 4g
    [ "$(uci_get network.modem.allowedmode)" = 4g ] \
        && ok 'an explicit unsupported operator restriction is not relaxed' \
        || bad 'an explicit unsupported operator restriction is not relaxed' "$(uci_get network.modem.allowedmode)"
}

t_mcfg_mode_inventory_change_reprovisioned() {
    setup
    printf 'yiming,uz801-v3\n' > "$BOARD_NAME_FILE"
    export FIXTURE_MODEM_KV="$ELEVEN_MODE_KV"
    run_provision_with_kv internet.tele2.ru ipv4 4g
    [ -z "$(uci_get network.modem.allowedmode)" ] \
        && ok 'the first MCFG inventory leaves mode unset' \
        || bad 'the first MCFG inventory leaves mode unset' "$(uci_get network.modem.allowedmode)"
    export FIXTURE_MODEM_KV="$FIXED_LTE_KV"
    run_provision_with_kv internet.tele2.ru ipv4 4g
    [ "$(uci_get network.modem.allowedmode)" = 4g ] \
        && ok 'a changed MCFG inventory can select LTE-only' \
        || bad 'a changed MCFG inventory can select LTE-only' "$(uci_get network.modem.allowedmode)"
    export FIXTURE_MODEM_KV="$ELEVEN_MODE_KV"
    run_provision_with_kv internet.tele2.ru ipv4 4g
    [ -z "$(uci_get network.modem.allowedmode)" ] \
        && ok 'a later MCFG inventory rechecks the pair' \
        || bad 'a later MCFG inventory rechecks the pair' "$(uci_get network.modem.allowedmode)"
}

t_failed_capability_read_keeps_valid_state_and_recovers() {
    setup
    printf 'yiming,uz801-v3\n' > "$BOARD_NAME_FILE"
    cat > "$UCI_FILE" <<'EOF'
network.modem.apn=internet.tele2.ru
network.modem.iptype=ipv4
network.modem.proto=modemmanager
network.modem.allowedmode=4g
network.modem.preferredmode=4g
network.modem.init_epsbearer=default
network.modem.peerdns=1
EOF
    export FIXTURE_MODEM_KV="$ELEVEN_MODE_KV"
    export FIXTURE_KV_FAIL="$TMP/kv-fail"
    rm -f "$FIXTURE_KV_FAIL"
    run_provision_with_kv_flag internet.tele2.ru ipv4 4g
    [ -z "$(uci_get network.modem.allowedmode)" ] \
        && ok 'known eleven pairs migrate to unset allowedmode' \
        || bad 'known eleven pairs migrate to unset allowedmode' "$(uci_get network.modem.allowedmode)"
    [ "$(uci_get network.modem.iptype)" = ipv4 ] \
        && ok 'known eleven pairs preserve IPv4' || bad 'known eleven pairs preserve IPv4' "$(uci_get network.modem.iptype)"
    [ "$(grep -c reload "$CALLS")" -le 1 ] \
        && ok 'known eleven pairs reload netifd once' \
        || bad 'known eleven pairs reload netifd once' "$(grep -c reload "$CALLS")"
    local before
    before=$(wc -l < "$UCI_CALLS")
    run_provision_with_kv_flag internet.tele2.ru ipv4 4g
    [ "$(wc -l < "$UCI_CALLS")" = "$before" ] \
        && ok 'the settled second pass writes nothing' \
        || bad 'the settled second pass writes nothing' "$(wc -l < "$UCI_CALLS")"
    : > "$FIXTURE_KV_FAIL"
    run_provision_with_kv_flag internet.tele2.ru ipv4 4g
    [ "$(wc -l < "$UCI_CALLS")" = "$before" ] \
        && ok 'a failed capability read writes nothing' \
        || bad 'a failed capability read writes nothing' "$(wc -l < "$UCI_CALLS")"
    [ -z "$(uci_get network.modem.allowedmode)" ] \
        && ok 'a failed capability read keeps unrestricted mode' \
        || bad 'a failed capability read keeps unrestricted mode' "$(uci_get network.modem.allowedmode)"
    [ "$(uci_get network.modem.iptype)" = ipv4 ] \
        && ok 'a failed capability read preserves IPv4' \
        || bad 'a failed capability read preserves IPv4' "$(uci_get network.modem.iptype)"
    [ "$(grep -c reload "$CALLS")" -le 1 ] \
        && ok 'a failed capability read does not reload netifd' \
        || bad 'a failed capability read does not reload netifd' "$(grep -c reload "$CALLS")"
    rm -f "$FIXTURE_KV_FAIL"
    run_provision_with_kv_flag internet.tele2.ru ipv4 4g
    [ "$(wc -l < "$UCI_CALLS")" = "$before" ] \
        && ok 'a recovered read settles without a write' \
        || bad 'a recovered read settles without a write' "$(wc -l < "$UCI_CALLS")"
    export FIXTURE_MODEM_KV="$FIXED_LTE_KV"
    run_provision_with_kv_flag internet.tele2.ru ipv4 4g
    [ "$(uci_get network.modem.allowedmode)" = 4g ] \
        && ok 'normal automatic selection resumes when the read recovers' \
        || bad 'normal automatic selection resumes when the read recovers' "$(uci_get network.modem.allowedmode)"
    [ -z "$(uci_get network.modem.init_epsbearer)" ] \
        && ok 'the failed-read path keeps the UZ801 EPS exemption' \
        || bad 'the failed-read path keeps the UZ801 EPS exemption' "$(uci_get network.modem.init_epsbearer)"
}

t_failed_capability_read_keeps_explicit_policy() {
    setup
    printf 'qcom-carrier-autocfg.main.allowed_mode=2g|3g\n' >> "$UCI_FILE"
    export FIXTURE_MODEM_KV="$ELEVEN_MODE_KV"
    export FIXTURE_KV_FAIL="$TMP/kv-fail"
    : > "$FIXTURE_KV_FAIL"
    run_provision_with_kv_flag internet ipv4 4g
    [ "$(uci_get network.modem.allowedmode)" = '2g|3g' ] \
        && ok 'an explicit operator restriction stays explicit on read failure' \
        || bad 'an explicit operator restriction stays explicit on read failure' "$(uci_get network.modem.allowedmode)"
}

t_jio_entry_honours_resolved_policy() {
    local desired="$1" flush_count
    setup
    export STORED_IMSI_FILE="$TMP/stored-imsi" DESIRED_MODE="$desired" SCRIPT TMP
    printf 'fixture-sim\n' > "$STORED_IMSI_FILE"
    printf 'mf800b,generic\n' > "$BOARD_NAME_FILE"
    printf '405861\tReliance Jio\tjionet\tipv4v6\t3g|4g\tgeneric/apac/reliance/commerci/mcfg_sw.mbn\n' > "$TMP/custom.tsv"
    printf 'network.modem.apn=jionet\nnetwork.modem.iptype=ipv4v6\nnetwork.modem.proto=modemmanager\nnetwork.modem.allowedmode=%s\nnetwork.modem.preferredmode=4g\nnetwork.modem.init_epsbearer=default\nnetwork.modem.peerdns=1\nqcom-carrier-autocfg.main.allowed_mode=%s\n' \
        "$desired" "$desired" > "$UCI_FILE"
    export CUSTOM_APN_DB="$TMP/custom.tsv" SYSTEM_APN_DB="$TMP/none"
    cat > "$TMP/jio-preamble" <<'EOF'
QCOM_CARRIER_AUTOCFG_LIB_ONLY=1 . "$SCRIPT"
STORED_IMSI_FILE="$TMP/stored-imsi"
MODEM_KV='modem.generic.sim : /org/freedesktop/ModemManager1/SIM/0
modem.generic.current-modes : allowed: 3g, 4g; preferred: 4g
modem.generic.supported-modes.length : 2
modem.generic.supported-modes.value[1] : allowed: 4g; preferred: none
modem.generic.supported-modes.value[2] : allowed: 3g, 4g; preferred: 4g
modem.3gpp.operator-code : 405861
modem.3gpp.eps.initial-bearer.settings.apn : jionet
modem.generic.bearers.length : 0
modem.generic.state : connected'
mmcli() {
    case "$*" in
        -L) printf '/org/freedesktop/ModemManager1/Modem/0\n' ;;
        -i*) printf 'sim.properties.operator-code : 405861\nsim.properties.operator-name : Reliance Jio\nsim.properties.imsi : fixture-sim\n' ;;
        *) printf '%s\n' "$MODEM_KV" ;;
    esac
}
provision_carrier_mbn() { return 0; }
provision_carrier_bands() { return 0; }
connect_bearer() { printf 'connect %s\n' "$*" >> "$CALLS"; }
flush_bearer_cache() { printf 'flush %s\n' "$*" >> "$CALLS"; }
reset_baseband_cache() { printf 'reset %s\n' "$*" >> "$CALLS"; }
sleep() {
    [ "$1" = 10 ] || return 0
    printf 'CLASSIFICATION carrier=%s jio=%s table_mode=%s configured=%s\n' \
        "$CARRIER_NAME" "$is_jio" "$CARRIER_MODE" "$DESIRED_MODE"
    cat "$CALLS"
    exit 0
}
EOF
    {
        cat "$TMP/jio-preamble"
        sed -n '/^INITIAL_BOOT_PROVISION=1/,$p' "$SCRIPT"
    } | bash -s > "$TMP/jio-out" 2>&1
    has "$TMP/jio-out" 'carrier=Reliance Jio jio=1' "mode $desired is classified as Jio"
    flush_count=$(grep -c '^flush ' "$CALLS" || true)
    if [ "$desired" = '3g|4g' ]; then
        [ "$flush_count" -eq 0 ] \
            && ok 'a matching explicit Jio policy requests no flush' \
            || bad 'a matching explicit Jio policy requests no flush' "flushes=$flush_count"
    else
        has "$CALLS" '^flush ' 'a Jio LTE-only restriction still requests recovery'
    fi
}

t_mcfg_factory_carrier_left_alone() {
    setup_mcfg
    cat > "$LISTFILE" <<'EOF'
	Description: ROW_Generic_3GPP
	Size:        8984
	Status:      Inactive
	Version:     0x2010801
	ID:          11:11
	Description: Commercial-CSFB-SS-CU
	Size:        19024
	Status:      Active
	Version:     0x2011550
	ID:          22:22
EOF
    run_mcfg generic/china/cu/csfb/ss/commerci/mcfg_sw.mbn
    lacks "$LOG" "LOAD" "no upload when the carrier config is already active"
    lacks "$LOG" "ACTIVATE" "no activation when the carrier config is already active"
    [ "$(cat "$NVDIR/val")" = 05 ] \
        && ok "auto-selection is left alone" || bad "auto-selection is left alone" "$(cat "$NVDIR/val")"
    has "$LOG" "already serves this carrier" "the decision is logged"
}

# A carrier config exists but is not Active: activate it, never upload.
t_mcfg_activates_existing_without_upload() {
    setup_mcfg
    cat > "$LISTFILE" <<'EOF'
	Description: ROW_Generic_3GPP
	Size:        8984
	Status:      Active
	Version:     0x2010801
	ID:          11:11
	Description: Commercial-CSFB-SS-CU
	Size:        19024
	Status:      Inactive
	Version:     0x2011550
	ID:          22:22
EOF
    run_mcfg generic/china/cu/csfb/ss/commerci/mcfg_sw.mbn
    lacks "$LOG" "LOAD" "no upload when the carrier config exists"
    has "$LOG" "ACTIVATE software,22:22" "the existing config is activated"
}

# Two entries for the carrier (an older build's duplicate): the factory one,
# which is the lower version, is the one that gets activated.
t_mcfg_prefers_factory_config() {
    setup_mcfg
    cat > "$LISTFILE" <<'EOF'
	Description: ROW_Generic_3GPP
	Size:        8984
	Status:      Active
	Version:     0x2010801
	ID:          11:11
	Description: Commercial-CSFB-SS-CU
	Size:        19024
	Status:      Inactive
	Version:     0x2011550
	ID:          22:22
	Description: Commercial-CSFB-SS-CU
	Size:        19132
	Status:      Inactive
	Version:     0x2011555
	ID:          33:33
EOF
    run_mcfg generic/china/cu/csfb/ss/commerci/mcfg_sw.mbn
    lacks "$LOG" "LOAD" "no upload when any carrier config exists"
    has "$LOG" "ACTIVATE software,22:22" "the lower (factory) version is activated"
    lacks "$LOG" "ACTIVATE software,33:33" "the higher (uploaded) version is not"
}

# Issue #206 follow-up: on the China Telecom board the entry r10 uploaded
# carries the *lower* version (factory 0x2011389, upload 0x2011360), so
# "lowest version" picks the upload.  Provenance must win instead.
t_mcfg_provenance_beats_version() {
    setup_mcfg
    mkdir -p "$MCFG_DIR/mcfg_sw/generic/china/ct/srlte/ss/commerci"
    dd if=/dev/zero of="$MCFG_DIR/mcfg_sw/generic/china/ct/srlte/ss/commerci/mcfg_sw.mbn" \
        bs=24952 count=1 2>/dev/null
    printf '55:55 0x2011360 24952\n' > "$MCFG_UPLOADED"
    cat > "$LISTFILE" <<'EOF'
	Description: ROW_Generic_3GPP
	Size:        8984
	Status:      Active
	Version:     0x2010801
	ID:          11:11
	Description: Commercial-SRLTE-SS-CT
	Size:        25008
	Status:      Inactive
	Version:     0x2011389
	ID:          44:44
	Description: Commercial-SRLTE-SS-CT
	Size:        24952
	Status:      Inactive
	Version:     0x2011360
	ID:          55:55
EOF
    run_mcfg generic/china/ct/srlte/ss/commerci/mcfg_sw.mbn
    lacks "$LOG" "LOAD" "no upload when the carrier config exists"
    has "$LOG" "ACTIVATE software,44:44" "the factory config wins over the recorded upload"
    lacks "$LOG" "ACTIVATE software,55:55" "the recorded upload is not activated"
}

# With every matching entry uploaded by this package there is nothing to
# prefer: activate the lowest of ours instead of uploading a duplicate.
t_mcfg_all_ours_activates_ours() {
    setup_mcfg
    printf '33:33 0x2011555 19132\n' > "$MCFG_UPLOADED"
    cat > "$LISTFILE" <<'EOF'
	Description: ROW_Generic_3GPP
	Size:        8984
	Status:      Active
	Version:     0x2010801
	ID:          11:11
	Description: Commercial-CSFB-SS-CU
	Size:        19132
	Status:      Inactive
	Version:     0x2011555
	ID:          33:33
EOF
    run_mcfg generic/china/cu/csfb/ss/commerci/mcfg_sw.mbn
    lacks "$LOG" "LOAD" "an uploaded entry is reused, not uploaded again"
    has "$LOG" "ACTIVATE software,33:33" "the recorded upload is activated"
}

# The upload is recorded with its version and size, so a recycled ID cannot
# be mistaken for ours later.
t_mcfg_records_upload() {
    setup_mcfg
    cat > "$LISTFILE" <<'EOF'
	Description: ROW_Generic_3GPP
	Size:        8984
	Status:      Active
	Version:     0x2010801
	ID:          11:11
EOF
    run_mcfg generic/china/cu/csfb/ss/commerci/mcfg_sw.mbn
    [ "$(cat "$MCFG_UPLOADED" 2>/dev/null)" = "33:33 0x2011555 19132" ] \
        && ok "the upload is recorded with version and size" \
        || bad "the upload is recorded with version and size" "$(cat "$MCFG_UPLOADED" 2>/dev/null)"
}

# --restore-mcfg must delete what this package uploaded, never the factory
# entry, even when the factory one is the higher version.
t_mcfg_restore_names_only_uploaded() {
    setup_mcfg
    : > "$MCFG_OWNED"
    echo 00 > "$NVDIR/val"
    printf '55:55 0x2011360 24952\n' > "$MCFG_UPLOADED"
    cat > "$LISTFILE" <<'EOF'
	Description: Commercial-SRLTE-SS-CT
	Size:        25008
	Status:      Inactive
	Version:     0x2011389
	ID:          44:44
	Description: Commercial-SRLTE-SS-CT
	Size:        24952
	Status:      Active
	Version:     0x2011360
	ID:          55:55
EOF
    out=$(sh "$SCRIPT" --restore-mcfg 2>&1)
    printf '%s' "$out" | grep -q "uploaded: Commercial-SRLTE-SS-CT 0x2011360 (55:55)" \
        && ok "the recorded upload is reported" || bad "the recorded upload is reported" "$out"
    printf '%s' "$out" | grep -Eq '^(duplicate|uploaded):.*44:44' \
        && bad "the factory entry is not a deletion candidate" "$out" \
        || ok "the factory entry is not a deletion candidate"
}

# --restore-mcfg --delete removes only what this package uploaded: the
# factory entry survives, the record is dropped and the NV item goes back.
t_mcfg_restore_deletes_only_uploaded() {
    setup_mcfg
    : > "$MCFG_OWNED"
    echo 00 > "$NVDIR/val"
    printf '55:55 0x2011360 24952\n' > "$MCFG_UPLOADED"
    cat > "$LISTFILE" <<'EOF'
	Description: Commercial-SRLTE-SS-CT
	Size:        25008
	Status:      Inactive
	Version:     0x2011389
	ID:          44:44
	Description: Commercial-SRLTE-SS-CT
	Size:        24952
	Status:      Active
	Version:     0x2011360
	ID:          55:55
EOF
    out=$(sh "$SCRIPT" --restore-mcfg --delete 2>&1)
    grep -q "deleted (uploaded): Commercial-SRLTE-SS-CT 0x2011360 (55:55)" <<EOF2 \
        && ok "the recorded upload is deleted" || bad "the recorded upload is deleted" "$out"
$out
EOF2
    grep -q "44:44" "$LISTFILE" \
        && ok "the factory entry survives" || bad "the factory entry survives"
    grep -q "55:55" "$LISTFILE" \
        && bad "the deleted entry is gone from the store" || ok "the deleted entry is gone from the store"
    [ ! -f "$MCFG_UPLOADED" ] \
        && ok "the record is dropped with the entry" || bad "the record is dropped with the entry"
    [ "$(cat "$NVDIR/val")" = 05 ] \
        && ok "auto-selection is restored" || bad "auto-selection is restored" "$(cat "$NVDIR/val")"
}

# No config for the carrier at all: upload the packaged MBN and activate it.
t_mcfg_uploads_when_absent() {
    setup_mcfg
    cat > "$LISTFILE" <<'EOF'
	Description: ROW_Generic_3GPP
	Size:        8984
	Status:      Active
	Version:     0x2010801
	ID:          11:11
EOF
    run_mcfg generic/china/cu/csfb/ss/commerci/mcfg_sw.mbn
    has "$LOG" "LOAD" "the packaged MBN is uploaded"
    has "$LOG" "ACTIVATE software,33:33" "the uploaded config is activated"
    [ "$(cat "$NVDIR/val")" = 00 ] \
        && ok "auto-selection is cleared for the activation" || bad "auto-selection is cleared for the activation" "$(cat "$NVDIR/val")"
    [ -f "$MCFG_OWNED" ] \
        && ok "the cleared NV item is recorded as ours" || bad "the cleared NV item is recorded as ours"
}

# mcfg_profile=off is the r9 behaviour: the store is never touched.
t_mcfg_off_is_noop() {
    setup_mcfg
    printf 'qcom-carrier-autocfg.main.mcfg_profile=off\n' >> "$UCI_FILE"
    cat > "$LISTFILE" <<'EOF'
	Description: ROW_Generic_3GPP
	Size:        8984
	Status:      Active
	Version:     0x2010801
	ID:          11:11
EOF
    run_mcfg generic/china/cu/csfb/ss/commerci/mcfg_sw.mbn
    lacks "$LOG" "LOAD" "mcfg_profile=off never uploads"
    lacks "$LOG" "ACTIVATE" "mcfg_profile=off never activates"
    [ "$(cat "$NVDIR/val")" = 05 ] \
        && ok "mcfg_profile=off leaves auto-selection alone" || bad "mcfg_profile=off leaves auto-selection alone"
}

# With IMS already running there is nothing to do for other profiles.
t_mcfg_ims_present_skips() {
    setup_mcfg
    export IMS=1
    cat > "$LISTFILE" <<'EOF'
	Description: ROW_Generic_3GPP
	Size:        8984
	Status:      Active
	Version:     0x2010801
	ID:          11:11
EOF
    run_mcfg generic/china/cu/csfb/ss/commerci/mcfg_sw.mbn
    lacks "$LOG" "LOAD" "IMS present means no upload"
    has "$LOG" "already runs its IMS stack" "the skip is logged"
    unset IMS
}

# The packaged Airtel hybrid must override the stock data-only Airtel MBN.
t_mcfg_packaged_profile_preferred() {
    setup_mcfg
    mkdir -p "$PKG_MCFG_DIR/generic/apac/airtel/commerci" \
        "$MCFG_DIR/mcfg_sw/generic/apac/airtel/commerci"
    dd if=/dev/zero of="$PKG_MCFG_DIR/generic/apac/airtel/commerci/mcfg_sw.mbn" \
        bs=60692 count=1 2>/dev/null
    dd if=/dev/zero of="$MCFG_DIR/mcfg_sw/generic/apac/airtel/commerci/mcfg_sw.mbn" \
        bs=11092 count=1 2>/dev/null
    got=$(
        (
            load_script
            mbn_file generic/apac/airtel/commerci/mcfg_sw.mbn
        ) 2>/dev/null | tail -n1
    )
    [ "$got" = "$PKG_MCFG_DIR/generic/apac/airtel/commerci/mcfg_sw.mbn" ] \
        && ok "the packaged Airtel hybrid wins over the stock data-only file" \
        || bad "the packaged Airtel hybrid wins over the stock data-only file" "$got"
}

# Commercial-Reliance is mandatory for rows selecting it: a stock Gen_3GPP
# profile that already exposes IMS must not make the script skip it.
t_mcfg_reliance_overrides_gen3gpp_with_ims() {
    setup_mcfg
    mkdir -p "$MCFG_DIR/mcfg_sw/generic/apac/reliance/commerci"
    dd if=/dev/zero of="$MCFG_DIR/mcfg_sw/generic/apac/reliance/commerci/mcfg_sw.mbn" \
        bs=29816 count=1 2>/dev/null
    export LOAD_DESC=Commercial-Reliance LOAD_SIZE=29816 LOAD_VERSION=0x2011B75
    export IMS=1
    cat > "$LISTFILE" <<'EOF'
	Description: ROW_Generic_3GPP
	Size:        8984
	Status:      Inactive
	Version:     0x2010801
	ID:          11:11
	Description: Gen_3GPP
	Size:        24772
	Status:      Active
	Version:     0x2010809
	ID:          44:44
EOF
    run_mcfg generic/apac/reliance/commerci/mcfg_sw.mbn
    has "$LOG" "LOAD" "Reliance is uploaded despite a running IMS stack"
    has "$LOG" "ACTIVATE software,33:33" "Reliance is activated despite a running IMS stack"
    [ "$(cat "$NVDIR/val")" = 00 ] \
        && ok "auto-selection is cleared for the forced Reliance activation" \
        || bad "auto-selection is cleared for the forced Reliance activation" "$(cat "$NVDIR/val")"
    [ -f "$MCFG_OWNED" ] \
        && ok "the forced Reliance activation records the autoselect pin" \
        || bad "the forced Reliance activation records the autoselect pin"
    [ -f "$MCFG_UPLOADED" ] && grep -q '^33:33 ' "$MCFG_UPLOADED" \
        && ok "the forced Reliance upload is recorded" \
        || bad "the forced Reliance upload is recorded" "$(cat "$MCFG_UPLOADED" 2>/dev/null)"
    unset IMS LOAD_DESC LOAD_SIZE LOAD_VERSION
}

# Airtel is mandatory too: a stock old data-only Airtel entry of another size
# must not satisfy the hybrid requirement, even with IMS already running.
t_mcfg_airtel_overrides_with_ims_and_uploads() {
    setup_mcfg
    mkdir -p "$PKG_MCFG_DIR/generic/apac/airtel/commerci"
    dd if=/dev/zero of="$PKG_MCFG_DIR/generic/apac/airtel/commerci/mcfg_sw.mbn" \
        bs=60692 count=1 2>/dev/null
    export LOAD_DESC=Commercial-Airtel LOAD_SIZE=60692 LOAD_VERSION=0x2011D22
    export IMS=1
    cat > "$LISTFILE" <<'EOF'
	Description: ROW_Generic_3GPP
	Size:        8984
	Status:      Inactive
	Version:     0x2010801
	ID:          11:11
	Description: Commercial-Airtel
	Size:        11092
	Status:      Active
	Version:     0x2011A39
	ID:          22:22
EOF
    run_mcfg generic/apac/airtel/commerci/mcfg_sw.mbn
    has "$LOG" "LOAD" "the Airtel hybrid is uploaded over the old factory entry"
    has "$LOG" "ACTIVATE software,33:33" "the uploaded Airtel hybrid is activated"
    lacks "$LOG" "ACTIVATE software,22:22" "the old data-only Airtel entry is not activated"
    lacks "$LOG" "already serves this carrier" "the old Airtel description is not accepted"
    [ "$(cat "$NVDIR/val")" = 00 ] \
        && ok "auto-selection is cleared for the Airtel hybrid activation" \
        || bad "auto-selection is cleared for the Airtel hybrid activation" "$(cat "$NVDIR/val")"
    [ -f "$MCFG_UPLOADED" ] && grep -q '^33:33 ' "$MCFG_UPLOADED" \
        && ok "the uploaded Airtel hybrid is recorded" \
        || bad "the uploaded Airtel hybrid is recorded" "$(cat "$MCFG_UPLOADED" 2>/dev/null)"
    unset IMS LOAD_DESC LOAD_SIZE LOAD_VERSION
}

# An existing hybrid Airtel entry at the exact packaged size is reused instead
# of uploading another copy, and the old factory entry remains ignored.
t_mcfg_airtel_reuses_existing_hybrid() {
    setup_mcfg
    mkdir -p "$PKG_MCFG_DIR/generic/apac/airtel/commerci"
    dd if=/dev/zero of="$PKG_MCFG_DIR/generic/apac/airtel/commerci/mcfg_sw.mbn" \
        bs=60692 count=1 2>/dev/null
    cat > "$LISTFILE" <<'EOF'
	Description: Commercial-Airtel
	Size:        11092
	Status:      Active
	Version:     0x2011A39
	ID:          22:22
	Description: Commercial-Airtel
	Size:        60692
	Status:      Inactive
	Version:     0x2011D22
	ID:          44:44
EOF
    run_mcfg generic/apac/airtel/commerci/mcfg_sw.mbn
    lacks "$LOG" "LOAD" "an existing hybrid Airtel entry is reused, not uploaded"
    has "$LOG" "ACTIVATE software,44:44" "the exact-size Airtel hybrid entry is activated"
    lacks "$LOG" "ACTIVATE software,22:22" "the old factory Airtel entry is not activated"
}

# NTC is mandatory and exact-sized too: an existing IMS profile must not make
# the script skip it, and a stale NTC entry of another size must not satisfy it.
t_mcfg_ntc_overrides_with_ims_and_uploads() {
    setup_mcfg
    mkdir -p "$PKG_MCFG_DIR/generic/apac/ntc/commerci"
    dd if=/dev/zero of="$PKG_MCFG_DIR/generic/apac/ntc/commerci/mcfg_sw.mbn" \
        bs=63764 count=1 2>/dev/null
    export LOAD_DESC=NTC LOAD_SIZE=63764 LOAD_VERSION=0x2010817
    export IMS=1
    cat > "$LISTFILE" <<'EOF'
	Description: Gen_3GPP
	Size:        24772
	Status:      Active
	Version:     0x2010809
	ID:          44:44
	Description: NTC
	Size:        61000
	Status:      Inactive
	Version:     0x2010816
	ID:          22:22
EOF
    run_mcfg generic/apac/ntc/commerci/mcfg_sw.mbn
    has "$LOG" "LOAD" "the NTC hybrid is uploaded over an IMS-capable profile"
    has "$LOG" "ACTIVATE software,33:33" "the uploaded NTC hybrid is activated"
    lacks "$LOG" "ACTIVATE software,22:22" "the stale-size NTC entry is not activated"
    [ "$(cat "$NVDIR/val")" = 00 ] \
        && ok "auto-selection is cleared for the NTC activation" \
        || bad "auto-selection is cleared for the NTC activation" "$(cat "$NVDIR/val")"
    [ -f "$MCFG_UPLOADED" ] && grep -q '^33:33 ' "$MCFG_UPLOADED" \
        && ok "the uploaded NTC hybrid is recorded" \
        || bad "the uploaded NTC hybrid is recorded" "$(cat "$MCFG_UPLOADED" 2>/dev/null)"
    unset IMS LOAD_DESC LOAD_SIZE LOAD_VERSION
}

# An existing NTC entry at the exact packaged size is reused instead of
# uploading another copy, even when another NTC entry has a different size.
t_mcfg_ntc_reuses_existing_exact_size() {
    setup_mcfg
    mkdir -p "$PKG_MCFG_DIR/generic/apac/ntc/commerci"
    dd if=/dev/zero of="$PKG_MCFG_DIR/generic/apac/ntc/commerci/mcfg_sw.mbn" \
        bs=63764 count=1 2>/dev/null
    cat > "$LISTFILE" <<'EOF'
	Description: NTC
	Size:        61000
	Status:      Active
	Version:     0x2010816
	ID:          22:22
	Description: NTC
	Size:        63764
	Status:      Inactive
	Version:     0x2010817
	ID:          44:44
EOF
    run_mcfg generic/apac/ntc/commerci/mcfg_sw.mbn
    lacks "$LOG" "LOAD" "an existing exact-size NTC hybrid is reused, not uploaded"
    has "$LOG" "ACTIVATE software,44:44" "the exact-size NTC hybrid is activated"
    lacks "$LOG" "ACTIVATE software,22:22" "the stale-size NTC entry is not activated"
}

# First-boot cleanup removes the stock Chinese profiles and the old data-only
# Airtel entry, while keeping the new Airtel hybrid, NTC, and uploaded configs.
t_mcfg_prune_obsolete_stock_entries() {
    setup_mcfg
    printf '55:55 0x2011010 19132\n' > "$MCFG_UPLOADED"
    cat > "$LISTFILE" <<'EOF'
	Description: ROW_Generic_3GPP
	Size:        8984
	Status:      Inactive
	Version:     0x2010801
	ID:          11:11
	Description: Commercial-CSFB-SS-CU
	Size:        19024
	Status:      Inactive
	Version:     0x2011550
	ID:          AA:AA
	Description: Commercial-SRLTE-SS-CT
	Size:        25008
	Status:      Inactive
	Version:     0x2011389
	ID:          BB:BB
	Description: Commercial-CSFB-SS-CMCC
	Size:        39812
	Status:      Inactive
	Version:     0x2011866
	ID:          CC:CC
	Description: Commercial-Airtel
	Size:        11092
	Status:      Active
	Version:     0x2011A39
	ID:          DE:AD
	Description: Commercial-Airtel
	Size:        60692
	Status:      Inactive
	Version:     0x2011D22
	ID:          43:83
	Description: NTC
	Size:        63764
	Status:      Inactive
	Version:     0x2010817
	ID:          63:DA
	Description: Commercial-CSFB-SS-CU
	Size:        19132
	Status:      Inactive
	Version:     0x2011010
	ID:          55:55
EOF
    ( load_script; pdc_prune_obsolete ) >/dev/null 2>&1
    has "$LOG" "DEACTIVATE software,DE:AD" "the active old Airtel entry is deactivated"
    for id in DE:AD AA:AA BB:BB CC:CC; do
        has "$LOG" "DELETE software,$id" "stock entry $id is deleted"
    done
    has "$LOG" "Pruned obsolete PDC config" "the prune is logged"
    for id in 43:83 63:DA 55:55; do
        grep -q "ID:          $id" "$LISTFILE" \
            && ok "entry $id is preserved" || bad "entry $id is preserved"
        lacks "$LOG" "DELETE software,$id" "entry $id is not deleted"
    done
}

# If the full store cannot list its configs, the known stock factory IDs are
# still deleted directly so the store becomes usable again.
t_mcfg_prune_known_ids_when_list_fails() {
    setup_mcfg
    export LIST_FAIL=1
    cat > "$LISTFILE" <<'EOF'
	Description: Commercial-Airtel
	Size:        11092
	Status:      Inactive
	Version:     0x2011A39
	ID:          96:90:72:27:41:3B:13:E8:EA:C5:2E:93:31:F2:4F:F3:2B:72:33:EF
	Description: Commercial-CSFB-SS-CU
	Size:        19024
	Status:      Inactive
	Version:     0x2011550
	ID:          BA:D1:41:DA:65:46:19:33:22:B4:08:AB:CE:C9:1A:F2:8A:32:3C:89
	Description: Commercial-SRLTE-SS-CT
	Size:        25008
	Status:      Inactive
	Version:     0x2011389
	ID:          36:92:73:74:AC:CA:A3:44:0C:8C:15:BC:2C:65:DA:38:A9:52:FE:25
	Description: Commercial-CSFB-SS-CMCC
	Size:        39812
	Status:      Inactive
	Version:     0x2011866
	ID:          21:40:2B:72:5A:39:BB:9F:4D:2E:C4:BB:1D:43:88:27:77:EB:B9:D7
	Description: Commercial-Airtel
	Size:        60692
	Status:      Active
	Version:     0x2011D22
	ID:          43:83:82:DC:56:91:1E:E9:06:DE:0E:11:60:08:97:66:7F:6F:63:BE
EOF
    ( load_script; pdc_prune_obsolete ) >/dev/null 2>&1
    for id in \
        96:90:72:27:41:3B:13:E8:EA:C5:2E:93:31:F2:4F:F3:2B:72:33:EF \
        BA:D1:41:DA:65:46:19:33:22:B4:08:AB:CE:C9:1A:F2:8A:32:3C:89 \
        36:92:73:74:AC:CA:A3:44:0C:8C:15:BC:2C:65:DA:38:A9:52:FE:25 \
        21:40:2B:72:5A:39:BB:9F:4D:2E:C4:BB:1D:43:88:27:77:EB:B9:D7; do
        has "$LOG" "DELETE software,$id" "known stock entry is deleted when list fails"
    done
    grep -q 'ID:          43:83' "$LISTFILE" \
        && ok "the new Airtel hybrid survives the fallback prune" \
        || bad "the new Airtel hybrid survives the fallback prune"
    unset LIST_FAIL
}

# If the board already carries a factory Commercial-Reliance entry, activate
# that entry instead of uploading another copy.
t_mcfg_reliance_reuses_factory_with_ims() {
    setup_mcfg
    mkdir -p "$MCFG_DIR/mcfg_sw/generic/apac/reliance/commerci"
    dd if=/dev/zero of="$MCFG_DIR/mcfg_sw/generic/apac/reliance/commerci/mcfg_sw.mbn" \
        bs=29816 count=1 2>/dev/null
    export IMS=1
    cat > "$LISTFILE" <<'EOF'
	Description: ROW_Generic_3GPP
	Size:        8984
	Status:      Inactive
	Version:     0x2010801
	ID:          11:11
	Description: Gen_3GPP
	Size:        24772
	Status:      Active
	Version:     0x2010809
	ID:          44:44
	Description: Commercial-Reliance
	Size:        29816
	Status:      Inactive
	Version:     0x2011B77
	ID:          22:22
EOF
    run_mcfg generic/apac/reliance/commerci/mcfg_sw.mbn
    lacks "$LOG" "LOAD" "a factory Reliance entry is reused, not uploaded"
    has "$LOG" "ACTIVATE software,22:22" "the factory Reliance entry is activated"
    lacks "$LOG" "already runs its IMS stack" "IMS-present skip does not apply to Reliance"
    unset IMS
}

# Unknown carriers (and the other generic ROW rows) default to the official
# Gen_3GPP MCFG.  The factory ROW_Generic_3GPP fallback is stripped (8984 B,
# no IMS), so the packaged 24772-byte Gen_3GPP must be uploaded/activated and
# volte-setup must write the IMS EFS items when ufi-voice is enabled.
t_mcfg_generic_row_activates_official_and_voice() {
    setup_mcfg
    printf 'hmuf02v5,250605v0s\n' > "$BOARD_NAME_FILE"
    mkdir -p "$MCFG_DIR/mcfg_sw/generic/common/row/gen_3gpp"
    dd if=/dev/zero of="$MCFG_DIR/mcfg_sw/generic/common/row/gen_3gpp/mcfg_sw.mbn" \
        bs=24772 count=1 2>/dev/null
    export LOAD_DESC=Gen_3GPP LOAD_SIZE=24772 LOAD_VERSION=0x2010809
    export VOLTE_SETUP_BIN="$TMP/bin/volte-setup" VOLTE_LOG="$TMP/volte"
    : > "$VOLTE_LOG"
    printf 'ufivoice.main.volte=1\n' >> "$UCI_FILE"
    cat > "$LISTFILE" <<'EOF'
	Description: ROW_Generic_3GPP
	Size:        8984
	Status:      Active
	Version:     0x2010801
	ID:          11:11
EOF
    run_mcfg generic/common/row/gen_3gpp/mcfg_sw.mbn
    has "$LOG" "LOAD" "official Gen_3GPP is uploaded over the stripped ROW fallback"
    has "$LOG" "ACTIVATE software,33:33" "official Gen_3GPP is activated"
    has "$VOLTE_LOG" "VOLTE apply --restart" "volte-setup writes the IMS EFS items"
    [ "$(cat "$NVDIR/val")" = 00 ] \
        && ok "auto-selection is cleared for the Gen_3GPP activation" \
        || bad "auto-selection is cleared for the Gen_3GPP activation"
}

t_mcfg_generic_row_official_active_runs_voice() {
    setup_mcfg
    printf 'hmuf02v5,250605v0s\n' > "$BOARD_NAME_FILE"
    mkdir -p "$MCFG_DIR/mcfg_sw/generic/common/row/gen_3gpp"
    dd if=/dev/zero of="$MCFG_DIR/mcfg_sw/generic/common/row/gen_3gpp/mcfg_sw.mbn" \
        bs=24772 count=1 2>/dev/null
    export VOLTE_SETUP_BIN="$TMP/bin/volte-setup" VOLTE_LOG="$TMP/volte"
    : > "$VOLTE_LOG"
    printf 'ufivoice.main.volte=1\n' >> "$UCI_FILE"
    cat > "$LISTFILE" <<'EOF'
	Description: Gen_3GPP
	Size:        24772
	Status:      Active
	Version:     0x2010809
	ID:          33:33
EOF
    run_mcfg generic/common/row/gen_3gpp/mcfg_sw.mbn
    lacks "$LOG" "LOAD" "official Gen_3GPP active needs no upload"
    lacks "$LOG" "ACTIVATE" "official Gen_3GPP active needs no activation"
    has "$VOLTE_LOG" "VOLTE apply --restart" "volte-setup is still ensured when Gen_3GPP is active"
    [ "$(cat "$NVDIR/val")" = 05 ] \
        && ok "auto-selection is left alone when Gen_3GPP is already active" \
        || bad "auto-selection is left alone when Gen_3GPP is already active"
}

t_mcfg_generic_row_voice_disabled_noop() {
    setup_mcfg
    printf 'hmuf02v5,250605v0s\n' > "$BOARD_NAME_FILE"
    mkdir -p "$MCFG_DIR/mcfg_sw/generic/common/row/gen_3gpp"
    dd if=/dev/zero of="$MCFG_DIR/mcfg_sw/generic/common/row/gen_3gpp/mcfg_sw.mbn" \
        bs=24772 count=1 2>/dev/null
    export VOLTE_SETUP_BIN="$TMP/bin/volte-setup" VOLTE_LOG="$TMP/volte"
    : > "$VOLTE_LOG"
    printf 'ufivoice.main.volte=0\n' >> "$UCI_FILE"
    cat > "$LISTFILE" <<'EOF'
	Description: ROW_Generic_3GPP
	Size:        8984
	Status:      Active
	Version:     0x2010801
	ID:          11:11
EOF
    run_mcfg generic/common/row/gen_3gpp/mcfg_sw.mbn
    lacks "$LOG" "LOAD" "voice-disabled boards do not upload Gen_3GPP"
    lacks "$LOG" "ACTIVATE" "voice-disabled boards do not activate Gen_3GPP"
    lacks "$VOLTE_LOG" "VOLTE" "voice-disabled boards do not touch IMS EFS"
    [ "$(cat "$NVDIR/val")" = 05 ] \
        && ok "auto-selection is left alone when IMS voice is disabled" \
        || bad "auto-selection is left alone when IMS voice is disabled"
}

t_mcfg_generic_row_activates_existing_official() {
    setup_mcfg
    printf 'hmuf02v5,250605v0s\n' > "$BOARD_NAME_FILE"
    mkdir -p "$MCFG_DIR/mcfg_sw/generic/common/row/gen_3gpp"
    dd if=/dev/zero of="$MCFG_DIR/mcfg_sw/generic/common/row/gen_3gpp/mcfg_sw.mbn" \
        bs=24772 count=1 2>/dev/null
    export VOLTE_SETUP_BIN="$TMP/bin/volte-setup" VOLTE_LOG="$TMP/volte"
    : > "$VOLTE_LOG"
    printf 'ufivoice.main.volte=1\n' >> "$UCI_FILE"
    cat > "$LISTFILE" <<'EOF'
	Description: ROW_Generic_3GPP
	Size:        8984
	Status:      Active
	Version:     0x2010801
	ID:          11:11
	Description: Gen_3GPP
	Size:        24772
	Status:      Inactive
	Version:     0x2010809
	ID:          44:44
EOF
    run_mcfg generic/common/row/gen_3gpp/mcfg_sw.mbn
    lacks "$LOG" "LOAD" "an existing official Gen_3GPP is reused, not uploaded"
    has "$LOG" "ACTIVATE software,44:44" "the existing official Gen_3GPP is activated"
    lacks "$LOG" "ACTIVATE software,11:11" "the stripped ROW fallback is not activated"
    has "$VOLTE_LOG" "VOLTE apply --restart" "IMS EFS is applied after activating Gen_3GPP"
}

# Native-IMS boards still activate the generic Gen_3GPP data profile for
# generic/unknown rows so data works.  IMS is controlled separately: enabled
# only when generic_ims=1 opts in.
t_mcfg_generic_row_native_ims_activates_data() {
    setup_mcfg
    mkdir -p "$MCFG_DIR/mcfg_sw/generic/common/row/gen_3gpp"
    dd if=/dev/zero of="$MCFG_DIR/mcfg_sw/generic/common/row/gen_3gpp/mcfg_sw.mbn" \
        bs=24772 count=1 2>/dev/null
    export LOAD_DESC=Gen_3GPP LOAD_SIZE=24772 LOAD_VERSION=0x2010809
    export VOLTE_SETUP_BIN="$TMP/bin/volte-setup" VOLTE_LOG="$TMP/volte"
    : > "$VOLTE_LOG"
    printf 'ufivoice.main.volte=0\n' >> "$UCI_FILE"
    cat > "$LISTFILE" <<'EOF'
	Description: ROW_Generic_3GPP
	Size:        8984
	Status:      Active
	Version:     0x2010801
	ID:          11:11
EOF
    run_mcfg generic/common/row/gen_3gpp/mcfg_sw.mbn
    has "$LOG" "LOAD" "native-IMS board uploads the Gen_3GPP data profile"
    has "$LOG" "ACTIVATE software,33:33" "native-IMS board activates the Gen_3GPP data profile"
    lacks "$VOLTE_LOG" "VOLTE" "native-IMS board does not write AP-side hybrid EFS"
    [ "$(cat "$NVDIR/val")" = 00 ] \
        && ok "auto-selection is cleared for the Gen_3GPP data profile" \
        || bad "auto-selection is cleared for the Gen_3GPP data profile" "$(cat "$NVDIR/val")"
    [ -f "$MCFG_OWNED" ] \
        && ok "the Gen_3GPP data profile activation records the autoselect pin" \
        || bad "the Gen_3GPP data profile activation records the autoselect pin"
}

t_native_generic_ims_default_off() {
    setup_mcfg
    echo 01 > "$NVDIR/ims_enable"
    ( load_script; provision_native_generic_ims generic/common/row/gen_3gpp/mcfg_sw.mbn ) >/dev/null 2>&1
    [ "$(cat "$NVDIR/ims_enable")" = 00 ] \
        && ok "generic native IMS is disabled by default" \
        || bad "generic native IMS is disabled by default" "$(cat "$NVDIR/ims_enable")"
    has "$LOG" "Native generic IMS disabled" "the generic IMS disabled state is logged"
    [ "$(cat "$NVDIR/val")" = 05 ] \
        && ok "disabling generic IMS leaves the MCFG autoselect pin alone" \
        || bad "disabling generic IMS leaves the MCFG autoselect pin alone" "$(cat "$NVDIR/val")"
}

t_native_generic_ims_opt_in() {
    setup_mcfg
    echo 00 > "$NVDIR/ims_enable"
    printf 'qcom-carrier-autocfg.main.generic_ims=1\n' >> "$UCI_FILE"
    ( load_script; provision_native_generic_ims generic/common/row/gen_3gpp/mcfg_sw.mbn ) >/dev/null 2>&1
    [ "$(cat "$NVDIR/ims_enable")" = 01 ] \
        && ok "generic_ims=1 enables generic native IMS" \
        || bad "generic_ims=1 enables generic native IMS" "$(cat "$NVDIR/ims_enable")"
    has "$LOG" "Native generic IMS enabled" "the generic IMS enabled state is logged"
}

t_native_generic_ims_ignores_other_carriers() {
    setup_mcfg
    echo 00 > "$NVDIR/ims_enable"
    ( load_script; provision_native_generic_ims generic/apac/reliance/commerci/mcfg_sw.mbn ) >/dev/null 2>&1
    [ "$(cat "$NVDIR/ims_enable")" = 00 ] \
        && ok "the generic IMS toggle leaves carrier-specific profiles alone" \
        || bad "the generic IMS toggle leaves carrier-specific profiles alone" "$(cat "$NVDIR/ims_enable")"
    lacks "$LOG" "Native generic IMS" "no generic IMS action is logged for another carrier"
}

# UF896/UFI001B are batteryless but have native IMS.  An existing r4-era
# volte=1 config must not route them through the AP-side hybrid EFS; legacy
# volte=1 does not opt into generic IMS, while generic_ims=1 does.
t_mcfg_generic_row_uf896_legacy_volte1_no_generic_ims() {
    setup_mcfg
    cat > "$TMP/bin/uf896-modem-online" <<'EOF'
#!/bin/sh
echo "MODEM_ONLINE $*" >> "$CALLS"
exit 0
EOF
    chmod +x "$TMP/bin/uf896-modem-online"
    printf 'uf896,v1.1\n' > "$BOARD_NAME_FILE"
    mkdir -p "$MCFG_DIR/mcfg_sw/generic/common/row/gen_3gpp"
    dd if=/dev/zero of="$MCFG_DIR/mcfg_sw/generic/common/row/gen_3gpp/mcfg_sw.mbn" \
        bs=24772 count=1 2>/dev/null
    export LOAD_DESC=Gen_3GPP LOAD_SIZE=24772 LOAD_VERSION=0x2010809
    export VOLTE_SETUP_BIN="$TMP/bin/volte-setup" VOLTE_LOG="$TMP/volte"
    : > "$VOLTE_LOG"
    printf 'ufivoice.main.volte=1\n' >> "$UCI_FILE"
    cat > "$LISTFILE" <<'EOF'
	Description: ROW_Generic_3GPP
	Size:        8984
	Status:      Active
	Version:     0x2010801
	ID:          11:11
EOF
    run_mcfg generic/common/row/gen_3gpp/mcfg_sw.mbn
    has "$LOG" "LOAD" "UF896 uploads the Gen_3GPP data profile with legacy volte=1"
    has "$LOG" "ACTIVATE software,33:33" "UF896 activates the Gen_3GPP data profile"
    lacks "$VOLTE_LOG" "VOLTE apply" "UF896 legacy volte=1 does not write AP hybrid EFS"
    ( load_script; provision_native_ims_mode ) >/dev/null 2>&1
    has "$VOLTE_LOG" "VOLTE native --restart" "UF896 still runs native IMS cleanup with legacy volte=1"
    has "$CALLS" "MODEM_ONLINE start" "UF896 native cleanup restart re-asserts DMS online"
    ( load_script; provision_native_generic_ims generic/common/row/gen_3gpp/mcfg_sw.mbn ) >/dev/null 2>&1
    [ "$(cat "$NVDIR/ims_enable")" = 00 ] \
        && ok "UF896 legacy volte=1 leaves generic IMS disabled" \
        || bad "UF896 legacy volte=1 leaves generic IMS disabled" "$(cat "$NVDIR/ims_enable")"
}

t_mcfg_generic_row_uf896_generic_ims_opt_in() {
    setup_mcfg
    cat > "$TMP/bin/uf896-modem-online" <<'EOF'
#!/bin/sh
echo "MODEM_ONLINE $*" >> "$CALLS"
exit 0
EOF
    chmod +x "$TMP/bin/uf896-modem-online"
    printf 'uf896,v1.1\n' > "$BOARD_NAME_FILE"
    mkdir -p "$MCFG_DIR/mcfg_sw/generic/common/row/gen_3gpp"
    dd if=/dev/zero of="$MCFG_DIR/mcfg_sw/generic/common/row/gen_3gpp/mcfg_sw.mbn" \
        bs=24772 count=1 2>/dev/null
    export LOAD_DESC=Gen_3GPP LOAD_SIZE=24772 LOAD_VERSION=0x2010809
    export VOLTE_SETUP_BIN="$TMP/bin/volte-setup" VOLTE_LOG="$TMP/volte"
    : > "$VOLTE_LOG"
    printf 'qcom-carrier-autocfg.main.generic_ims=1\nufivoice.main.volte=1\n' >> "$UCI_FILE"
    cat > "$LISTFILE" <<'EOF'
	Description: ROW_Generic_3GPP
	Size:        8984
	Status:      Active
	Version:     0x2010801
	ID:          11:11
EOF
    run_mcfg generic/common/row/gen_3gpp/mcfg_sw.mbn
    has "$LOG" "LOAD" "UF896 generic_ims=1 uploads Gen_3GPP despite legacy volte=1"
    has "$LOG" "ACTIVATE software,33:33" "UF896 generic_ims=1 activates Gen_3GPP"
    lacks "$VOLTE_LOG" "VOLTE apply" "UF896 generic_ims=1 does not write AP hybrid EFS"
    has "$CALLS" "MODEM_ONLINE start" "UF896 MCFG activation re-asserts DMS online"
    ( load_script; provision_native_ims_mode ) >/dev/null 2>&1
    has "$VOLTE_LOG" "VOLTE native --restart" "UF896 runs native IMS cleanup after opt-in activation"
    ( load_script; provision_native_generic_ims generic/common/row/gen_3gpp/mcfg_sw.mbn ) >/dev/null 2>&1
    [ "$(cat "$NVDIR/ims_enable")" = 01 ] \
        && ok "UF896 generic_ims=1 keeps generic IMS enabled" \
        || bad "UF896 generic_ims=1 keeps generic IMS enabled" "$(cat "$NVDIR/ims_enable")"
}

# Native-IMS boards clear a leftover AP hybrid EFS bit; ap_ims boards do not.
t_native_ims_mode_gating() {
    setup_mcfg
    export VOLTE_SETUP_BIN="$TMP/bin/volte-setup" VOLTE_LOG="$TMP/volte"
    : > "$VOLTE_LOG"
    printf 'mf800b,generic\n' > "$BOARD_NAME_FILE"
    ( load_script; provision_native_ims_mode ) >/dev/null 2>&1
    has "$VOLTE_LOG" "VOLTE native --restart" "native battery board runs native IMS mode cleanup"

    setup_mcfg
    export VOLTE_SETUP_BIN="$TMP/bin/volte-setup" VOLTE_LOG="$TMP/volte"
    : > "$VOLTE_LOG"
    printf 'ufivoice.main.volte=1\n' >> "$UCI_FILE"
    printf 'uf896,v1.1\n' > "$BOARD_NAME_FILE"
    printf '#!/bin/sh\necho "MODEM_ONLINE $*" >> "$CALLS"\nexit 0\n' > "$TMP/bin/uf896-modem-online"
    chmod +x "$TMP/bin/uf896-modem-online"
    ( load_script; provision_native_ims_mode ) >/dev/null 2>&1
    has "$VOLTE_LOG" "VOLTE native --restart" "native batteryless board runs native IMS mode cleanup"
    has "$CALLS" "MODEM_ONLINE start" "native batteryless modem restart re-asserts DMS online"

    setup_mcfg
    export VOLTE_SETUP_BIN="$TMP/bin/volte-setup" VOLTE_LOG="$TMP/volte"
    : > "$VOLTE_LOG"
    printf 'hmuf02v5,250605v0s\n' > "$BOARD_NAME_FILE"
    ( load_script; provision_native_ims_mode ) >/dev/null 2>&1
    lacks "$VOLTE_LOG" "VOLTE" "ap_ims board does not run native IMS cleanup"
}

# The NV item is only restored when this package is the one that cleared it.
t_mcfg_restore_only_when_owned() {
    setup_mcfg
    echo 00 > "$NVDIR/val"
    ( load_script; restore_mcfg_autoselect ) >/dev/null 2>&1
    [ "$(cat "$NVDIR/val")" = 00 ] \
        && ok "a factory 00 is not rewritten" || bad "a factory 00 is not rewritten" "$(cat "$NVDIR/val")"

    : > "$MCFG_OWNED"
    ( load_script; restore_mcfg_autoselect ) >/dev/null 2>&1
    [ "$(cat "$NVDIR/val")" = 05 ] \
        && ok "an owned 00 is restored to 05" || bad "an owned 00 is restored to 05" "$(cat "$NVDIR/val")"
    [ ! -f "$MCFG_OWNED" ] \
        && ok "the ownership marker is dropped" || bad "the ownership marker is dropped"

    # stop_service passes "keep": 05 is written but the marker stays, so the
    # next start re-clears 00 and a restart cannot lose the pin.
    : > "$MCFG_OWNED"
    echo 00 > "$NVDIR/val"
    ( load_script; restore_mcfg_autoselect keep ) >/dev/null 2>&1
    [ "$(cat "$NVDIR/val")" = 05 ] && [ -f "$MCFG_OWNED" ] \
        && ok "a stop restores 05 and keeps the marker" \
        || bad "a stop restores 05 and keeps the marker" "nv=$(cat "$NVDIR/val") marker=$([ -f "$MCFG_OWNED" ] && echo yes || echo no)"
}

# The recovery command names the duplicate and puts the factory NV back.
t_mcfg_restore_command() {
    setup_mcfg
    : > "$MCFG_OWNED"
    echo 00 > "$NVDIR/val"
    cat > "$LISTFILE" <<'EOF'
	Description: Commercial-CSFB-SS-CU
	Size:        19024
	Status:      Active
	Version:     0x2011550
	ID:          22:22
	Description: Commercial-CSFB-SS-CU
	Size:        19132
	Status:      Inactive
	Version:     0x2011555
	ID:          33:33
EOF
    out=$(sh "$SCRIPT" --restore-mcfg 2>&1)
    printf '%s' "$out" | grep -q "duplicate: Commercial-CSFB-SS-CU 0x2011555" \
        && ok "the duplicate is reported" || bad "the duplicate is reported" "$out"
    [ "$(cat "$NVDIR/val")" = 05 ] \
        && ok "--restore-mcfg restores 05" || bad "--restore-mcfg restores 05" "$(cat "$NVDIR/val")"
    [ ! -f "$MCFG_OWNED" ] \
        && ok "--restore-mcfg drops the marker" || bad "--restore-mcfg drops the marker"
}

# --- runner ------------------------------------------------------------------

run_suite() {
    echo "== qcom-carrier-autocfg =="
    t_fresh
    t_empty_dns_is_stable
    t_change_reconfigures
    t_legacy_pair_removed
    t_user_dns_kept
    t_peerdns_off_keeps_pair
    t_table_mode_pins_lte
    t_table_mode_allows_3g
    t_uci_overrides_table
    t_uci_auto_uses_table
    t_bad_preferred_dropped
    t_himi_board_drops_init_epsbearer
    t_himi_board_settled_without_init_epsbearer
    t_other_board_keeps_init_epsbearer
    t_lookup_mode_with_pipe
    t_reliance_rows_map_to_reliance
    t_airtel_rows_map_to_airtel_hybrid
    t_ntc_rows_map_to_ntc_hybrid
    t_unknown_carrier_preserves_ip_type
    t_unknown_carrier_first_boot_defaults_ip_type
    t_custom_row_ip_authoritative
    t_immutable_modem_drives_generated_policy
    t_explicit_incompatible_policy_reported
    t_unreadable_capability_keeps_generated_policy
    t_cache_fixed_lte_no_flush
    t_cache_immutable_no_3g_no_flush
    t_cache_multi_mode_no_flush
    t_cache_lte_only_policy_no_flush
    t_cache_real_mismatch_still_flushes
    t_cache_jio_control_still_flushes
    t_cache_roaming_operator_mismatch_no_flush
    t_cache_home_operator_mismatch_flushes
    t_cycle_modem_radio_enables_modem
    t_cycle_cache_marks_deliberate_teardown
    t_uz801_migration_two_passes
    t_generated_multi_rat_is_canonical
    t_explicit_subset_not_accepted
    t_eleven_pair_unsupported_automatic_policy_unset
    t_failed_capability_read_keeps_valid_state_and_recovers
    t_failed_capability_read_keeps_explicit_policy
    t_eleven_pair_supported_automatic_policy_written
    t_eleven_pair_explicit_policy_not_relaxed
    t_mcfg_mode_inventory_change_reprovisioned
    t_jio_entry_honours_resolved_policy '3g|4g'
    t_jio_entry_honours_resolved_policy 4g
    t_main_loop_detects_operator_change
    t_mcfg_factory_carrier_left_alone
    t_mcfg_activates_existing_without_upload
    t_mcfg_prefers_factory_config
    t_mcfg_provenance_beats_version
    t_mcfg_all_ours_activates_ours
    t_mcfg_records_upload
    t_mcfg_uploads_when_absent
    t_mcfg_off_is_noop
    t_mcfg_ims_present_skips
    t_mcfg_packaged_profile_preferred
    t_mcfg_reliance_overrides_gen3gpp_with_ims
    t_mcfg_airtel_overrides_with_ims_and_uploads
    t_mcfg_airtel_reuses_existing_hybrid
    t_mcfg_ntc_overrides_with_ims_and_uploads
    t_mcfg_ntc_reuses_existing_exact_size
    t_mcfg_prune_obsolete_stock_entries
    t_mcfg_prune_known_ids_when_list_fails
    t_mcfg_reliance_reuses_factory_with_ims
    t_mcfg_generic_row_activates_official_and_voice
    t_mcfg_generic_row_official_active_runs_voice
    t_mcfg_generic_row_voice_disabled_noop
    t_mcfg_generic_row_activates_existing_official
    t_mcfg_generic_row_native_ims_activates_data
    t_native_generic_ims_default_off
    t_native_generic_ims_opt_in
    t_native_generic_ims_ignores_other_carriers
    t_mcfg_generic_row_uf896_legacy_volte1_no_generic_ims
    t_mcfg_generic_row_uf896_generic_ims_opt_in
    t_native_ims_mode_gating
    t_mcfg_restore_only_when_owned
    t_mcfg_restore_command
    t_mcfg_restore_names_only_uploaded
    t_mcfg_restore_deletes_only_uploaded
    echo
    printf '%d passed, %d failed\n' "$PASS" "$FAIL"
    [ "$FAIL" -eq 0 ]
}

self_check() {
    local mutant failed=0
    mutant="$(mktemp)"

    cp "$SCRIPT" "$mutant"
    sed -i 's/ || \[ "\$cur_eps" != "\$target_eps" \]; then/ || [ "$cur_eps" != "$target_eps" ] || [ -z "$(uci -q get network.modem.dns || echo "")" ]; then/' "$mutant"
    if CARRIER_AUTOCFG="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'empty dns re-triggers the block' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'empty dns re-triggers the block' caught"
    fi

    cp "$SCRIPT" "$mutant"
    sed -i 's/^\t\tuci set network.modem.peerdns=.1.$/&\n\t\tuci set network.modem.dns="8.8.8.8 1.1.1.1"/' "$mutant"
    if CARRIER_AUTOCFG="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'the pair is written again' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'the pair is written again' caught"
    fi

    cp "$SCRIPT" "$mutant"
    sed -i 's/^\tif \[ "\$(uci -q get network.modem.peerdns)" = "1" \] &&$/\tif [ -n "$(uci -q get network.modem.peerdns)" ] \&\&/' "$mutant"
    if CARRIER_AUTOCFG="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'the pair is removed with peerdns off' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'the pair is removed with peerdns off' caught"
    fi

    cp "$SCRIPT" "$mutant"
    sed -i 's/^\t   \[ "\$(uci -q get network.modem.dns)" = "8.8.8.8 1.1.1.1" \]; then$/\t   [ -n "$(uci -q get network.modem.dns)" ]; then/' "$mutant"
    if CARRIER_AUTOCFG="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'any DNS is removed' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'any DNS is removed' caught"
    fi

    verify_mutant() {
        local label="$1"
        if cmp -s "$SCRIPT" "$mutant"; then
            echo "  FAIL mutant '$label' did not apply"
            failed=$((failed + 1))
        elif CARRIER_AUTOCFG="$mutant" bash "$0" >/dev/null 2>&1; then
            echo "  FAIL mutant '$label' was not caught"
            failed=$((failed + 1))
        else
            echo "  ok   mutant '$label' caught"
        fi
    }

    cp "$SCRIPT" "$mutant"
    sed -i 's/ipv4|ipv6|ipv4v6) CARRIER_IPTYPE="$cur_iptype" ;;/ipv4|ipv6|ipv4v6) CARRIER_IPTYPE="ipv4v6" ;;/' "$mutant"
    verify_mutant 'unknown carrier overwrites the IP family'

    cp "$SCRIPT" "$mutant"
    sed -i 's/\[ "$CARRIER_MODE_IMMUTABLE" != "1" \]/[ 1 = 1 ]/g' "$mutant"
    verify_mutant 'every carrier is forced to need 3G'

    cp "$SCRIPT" "$mutant"
    sed -i 's/|\*uz801\*|\*uf02\*//' "$mutant"
    verify_mutant 'UZ801 writes init_epsbearer=default again'

    cp "$SCRIPT" "$mutant"
    sed -i 's|cur_modes=$(carrier_kv_get "$modem_kv" "modem.generic.current-modes")|cur_modes=$(echo "$modem_kv" \| awk -F\x27: \x27 \x27/modem.generic.current-modes/ {print $2}\x27)|' "$mutant"
    verify_mutant 'mode parsing drops the value after the first colon'

    cp "$SCRIPT" "$mutant"
    sed -i 's|m_state=$(carrier_kv_get "$(mmcli -m "$m_path" -K 2>/dev/null)" "modem.generic.state")|m_state=$(mmcli -m "$m_path" -K 2>/dev/null \| awk -F\x27: \x27 \x27$1 == "modem.generic.state" {print $2}\x27 \| tr -d \x27 \\r\\n\x27)|' "$mutant"
    verify_mutant 'padded state key hides a connected modem'

    cp "$SCRIPT" "$mutant"
    sed -i 's/target_allowed="$CARRIER_MODE_ALLOWED"/target_allowed="$mode"/' "$mutant"
    verify_mutant 'generated policy ignores the supported combination'

    cp "$SCRIPT" "$mutant"
    sed -i 's/\[ "$wanted" = "$CARRIER_MODE_ALLOWED" \]/[ -n "$wanted" ]/' "$mutant"
    verify_mutant 'a proper subset passes as an exact policy'

    cp "$SCRIPT" "$mutant"
    sed -i 's#CARRIER_MODE_ALLOWED=$(carrier_mode_tokens "$CARRIER_MODE_ALLOWED")#CARRIER_MODE_ALLOWED=$(printf %s "$CARRIER_MODE_ALLOWED" | tr , " ")#' "$mutant"
    verify_mutant 'a generated multi-RAT value loses its canonical form'

    cp "$SCRIPT" "$mutant"
    sed -i 's/\[ "$want_3g" = "0" \] &&/[ 1 = 1 ] \&\&/' "$mutant"
    verify_mutant 'a matching Jio policy still flushes'

    cp "$SCRIPT" "$mutant"
    sed -i 's/if ! carrier_mode_pair_supported "$target_allowed" "$target_preferred"; then/if false; then/' "$mutant"
    verify_mutant 'generated pair support goes unchecked'

    cp "$SCRIPT" "$mutant"
    sed -i 's/uci -q delete network.modem.allowedmode/uci set network.modem.allowedmode=""/' "$mutant"
    verify_mutant 'unset mode is written as an empty value'

    cp "$SCRIPT" "$mutant"
    sed -i 's/if \[ "$capability_read_ok" = "0" \]; then/if false; then/' "$mutant"
    verify_mutant 'a failed capability read overwrites known-good mode'

    cp "$SCRIPT" "$mutant"
    sed -i 's/if \[ "\$rel" = "\$GENERIC_ROW_MBN" \]; then/if false; then/g' "$mutant"
    verify_mutant 'the stripped ROW fallback counts as official Gen_3GPP'

    cp "$SCRIPT" "$mutant"
    sed -i 's/if \[ "\$force_profile" != 1 \] && ims_stack_present; then/if ims_stack_present; then/g' "$mutant"
    verify_mutant 'mandatory profiles are skipped when another IMS profile is active'

    cp "$SCRIPT" "$mutant"
    sed -i 's/^\t\t"\$RELIANCE_MBN") force_profile=1 ;;$/\t\t"$RELIANCE_MBN") force_profile=0 ;;/' "$mutant"
    verify_mutant 'the mandatory Reliance policy is disabled'

    cp "$SCRIPT" "$mutant"
    sed -i 's/^\t\t"\$AIRTEL_MBN") force_profile=1; exact_profile=1 ;;$/\t\t"$AIRTEL_MBN") force_profile=0; exact_profile=1 ;;/' "$mutant"
    verify_mutant 'the mandatory Airtel policy is disabled'

    cp "$SCRIPT" "$mutant"
    sed -i 's/^\t\t"\$AIRTEL_MBN") force_profile=1; exact_profile=1 ;;$/\t\t"$AIRTEL_MBN") force_profile=1; exact_profile=0 ;;/' "$mutant"
    verify_mutant 'Airtel accepts a factory profile of another size'

    cp "$SCRIPT" "$mutant"
    sed -i 's/^\t\t"\$NTC_MBN") force_profile=1; exact_profile=1 ;;$/\t\t"$NTC_MBN") force_profile=0; exact_profile=1 ;;/' "$mutant"
    verify_mutant 'the mandatory NTC policy is disabled'

    cp "$SCRIPT" "$mutant"
    sed -i 's/^\t\t"\$NTC_MBN") force_profile=1; exact_profile=1 ;;$/\t\t"$NTC_MBN") force_profile=1; exact_profile=0 ;;/' "$mutant"
    verify_mutant 'NTC accepts an entry of another size'

    cp "$SCRIPT" "$mutant"
    sed -i 's/provision_generic_row_voice "\$qmi"/:/g' "$mutant"
    verify_mutant 'Gen_3GPP IMS EFS setup is skipped'

    cp "$SCRIPT" "$mutant"
    sed -i 's/if \[ "\$(uci -q get qcom-carrier-autocfg.main.generic_ims)" = "1" \]; then/if true; then/' "$mutant"
    verify_mutant 'generic native IMS activates without opt-in'

    cp "$SCRIPT" "$mutant"
    sed -i 's/if \[ "\$(uci -q get qcom-carrier-autocfg.main.generic_ims)" = "1" \]; then/if false; then/' "$mutant"
    verify_mutant 'generic native IMS ignores the opt-in'

    cp "$SCRIPT" "$mutant"
    sed -i 's#mmcli -m "\$m_path" -e >/dev/null 2>&1 || true#:#' "$mutant"
    verify_mutant 'radio cycle leaves the modem disabled'

    cp "$SCRIPT" "$mutant"
    sed -i '/^\t\tcarrier_cycle_begin$/d' "$mutant"
    verify_mutant 'carrier-cache cycle leaves no deliberate-teardown marker'

    cp "$SCRIPT" "$mutant"
    sed -i '/^\t\tcarrier_cycle_end$/d' "$mutant"
    verify_mutant 'carrier-cache cycle leaves the deliberate-teardown marker behind'

    cp "$SCRIPT" "$mutant"
    sed -i 's/if \[ "\$reg_state" = "roaming" \]; then/if false; then/' "$mutant"
    verify_mutant 'roaming operator mismatch flushes the cache'

    cp "$SCRIPT" "$mutant"
    sed -i 's/^\([[:space:]]*\)if \[ "\$INITIAL_BOOT_PROVISION" = "1" \]; then$/\1LAST_OPERATOR_CODE="$OP_CODE"\n\1LAST_IMSI="$IMSI"\n\1if [ "$INITIAL_BOOT_PROVISION" = "1" ]; then/' "$mutant"
    verify_mutant 'main loop overwrites LAST values before comparing'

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
