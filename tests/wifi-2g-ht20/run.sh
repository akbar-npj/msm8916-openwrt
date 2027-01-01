#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Hardware-free tests for the 2.4 GHz HT20 boot migration.
#
#   bash tests/wifi-2g-ht20/run.sh [--self-check]

set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SCRIPT="$ROOT/msm89xx/base-files/etc/uci-defaults/93-wifi-2g-ht20"
SELF_CHECK=0
[ "${1:-}" = "--self-check" ] && SELF_CHECK=1

pass=0
fail=0
ok()  { pass=$((pass + 1)); printf '  ok   %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$*"; }

T=""
trap '[ -n "$T" ] && rm -rf "$T"' EXIT

setup() {
	[ -n "$T" ] && rm -rf "$T"
	T=$(mktemp -d /tmp/wifi-2g-ht20.XXXXXX)
	mkdir -p "$T/bin" "$T/uci"
	: > "$T/uci.db"
	: > "$T/uci.log"

	cat > "$T/bin/uci" <<-'EOF'
	#!/bin/sh
	printf '%s\n' "$*" >> "$TEST_T/uci.log"
	[ "${1:-}" = "-q" ] && shift
	case "${1:-}" in
	get)
		awk -F= -v k="$2" '$1 == k { sub(/^[^=]*=/, ""); print; found = 1; exit }
			END { exit !found }' "$TEST_T/uci.db"
		;;
	set)
		k="${2%%=*}"; v="${2#*=}"
		grep -v "^${k}=" "$TEST_T/uci.db" > "$TEST_T/uci.db.new" 2>/dev/null
		printf '%s=%s\n' "$k" "$v" >> "$TEST_T/uci.db.new"
		mv "$TEST_T/uci.db.new" "$TEST_T/uci.db"
		;;
	show)
		# wifi-device entries only for wireless config.
		[ "${2:-}" = "wireless" ] || exit 0
		awk -F= '$1 ~ /^wireless\.[^.]+$/ && $2 == "wifi-device" { print $1 "=" $2 }' "$TEST_T/uci.db"
		;;
	*) exit 0 ;;
	esac
	EOF
	chmod +x "$T/bin/uci"
}

run_script() {
	TEST_T="$T" PATH="$T/bin:$PATH" sh "$SCRIPT"
}

val() {
	awk -F= -v k="$1" '$1 == k { sub(/^[^=]*=/, ""); print; found = 1; exit }
		END { exit !found }' "$T/uci.db"
}

check() { # <desc> <got> <want>
	if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', want '$3')"; fi
}

setup
printf '%s\n' \
	'wireless.radio0=wifi-device' \
	'wireless.radio0.band=2g' \
	'wireless.radio0.channel=auto' \
	'wireless.radio0.htmode=HT40' \
	'wireless.radio1=wifi-device' \
	'wireless.radio1.band=5g' \
	'wireless.radio1.htmode=HT40' \
	'wireless.default_radio0=wifi-iface' \
	'wireless.default_radio0.device=radio0' > "$T/uci.db"
run_script
check "2g HT40 rewritten to HT20" "$(val wireless.radio0.htmode)" "HT20"
check "5g HT40 left untouched" "$(val wireless.radio1.htmode)" "HT40"
if grep -qx 'commit wireless' "$T/uci.log"; then
	ok "changed config is committed"
else
	bad "changed config is not committed"
fi

setup
printf '%s\n' \
	'wireless.radio0=wifi-device' \
	'wireless.radio0.band=2g' \
	'wireless.radio0.htmode=HT20' \
	'wireless.radio1=wifi-device' \
	'wireless.radio1.band=2g' \
	'wireless.radio1.htmode=NOHT' > "$T/uci.db"
run_script
check "2g HT20 left untouched" "$(val wireless.radio0.htmode)" "HT20"
check "2g NOHT left untouched" "$(val wireless.radio1.htmode)" "NOHT"
if grep -q '^commit ' "$T/uci.log"; then
	bad "unchanged config must not commit"
else
	ok "unchanged config does not commit"
fi

for mode in HT40 HT40+ HT40- VHT40 HE40 EHT40; do
	setup
	printf '%s\n' \
		'wireless.radio0=wifi-device' \
		'wireless.radio0.band=2g' \
		"wireless.radio0.htmode=$mode" > "$T/uci.db"
	run_script
	check "2g $mode rewritten to HT20" "$(val wireless.radio0.htmode)" "HT20"
done

setup
printf '%s\n' \
	'wireless.radio0=wifi-device' \
	'wireless.radio0.band=2g' \
	'wireless.radio0.channel=6' > "$T/uci.db"
run_script
check "missing htmode left unset" "$(val wireless.radio0.htmode 2>/dev/null || true)" ""

echo
printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
