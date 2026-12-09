#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Hardware-free tests for the IPv4-only mDNS enforcement shipped by the cups
# package.
#
# The behaviour under test: /usr/lib/cups/avahi-no-ipv6 must force
# "use-ipv6=no" in avahi-daemon.conf, keep every other key intact, add the
# directive when it is missing, stay idempotent, and be wired to run before
# avahi-daemon starts.  A regression here is silent: avahi starts happily
# with IPv6 on and clients cache an address that dies with the next bearer
# reconnect.
#
#   bash tests/cups-avahi-ipv6/run.sh [--self-check]
#
# --self-check mutates the helper and requires the suite to notice.

set -u

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
HELPER=${AVAHI_HELPER:-$ROOT/packages/cups/files/avahi-no-ipv6}
INIT=$ROOT/packages/cups/files/avahi-no-ipv6.init
MK=$ROOT/packages/cups/Makefile
SELF_CHECK=0
[ "${1:-}" = "--self-check" ] && SELF_CHECK=1

pass=0
fail=0
ok() { pass=$((pass + 1)); printf '  ok   %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$*"; }

apply() { sh "$1" "$2" >/dev/null 2>&1; }

# --------------------------------------------------------------------------
# Suite
# --------------------------------------------------------------------------

suite() { # suite <helper>
	local helper=$1 tmp start

	# --- an enabled IPv6 section is switched off, IPv4 is left alone ----
	tmp=$(mktemp /tmp/avahi-conf.XXXXXX)
	printf '[server]\nuse-ipv4=yes\nuse-ipv6=yes\n' > "$tmp"
	apply "$helper" "$tmp"
	if grep -qx 'use-ipv6=no' "$tmp"; then
		ok "use-ipv6=yes is rewritten to no"
	else
		bad "use-ipv6=yes is rewritten to no"
	fi
	if grep -qx 'use-ipv4=yes' "$tmp"; then
		ok "use-ipv4 is left untouched"
	else
		bad "use-ipv4 is left untouched"
	fi

	# --- running it again must not duplicate the directive --------------
	apply "$helper" "$tmp"
	if [ "$(grep -c '^use-ipv6=' "$tmp")" -eq 1 ] && grep -qx 'use-ipv6=no' "$tmp"; then
		ok "a second run is idempotent"
	else
		bad "a second run is idempotent"
	fi
	rm -f "$tmp"

	# --- a config without the directive gets one appended ---------------
	tmp=$(mktemp /tmp/avahi-conf.XXXXXX)
	printf '[server]\nuse-ipv4=yes\n' > "$tmp"
	apply "$helper" "$tmp"
	if grep -qx 'use-ipv6=no' "$tmp" && grep -qx 'use-ipv4=yes' "$tmp"; then
		ok "a missing directive is appended"
	else
		bad "a missing directive is appended"
	fi
	rm -f "$tmp"

	# --- no avahi installed: must be a silent no-op ---------------------
	if apply "$helper" /nonexistent/avahi-daemon.conf; then
		ok "a missing config is a no-op"
	else
		bad "a missing config is a no-op"
	fi

	# --- wiring: shipped, enabled, and ordered before avahi (S61) -------
	if grep -q 'files/avahi-no-ipv6' "$MK" &&
	   grep -q 'files/avahi-no-ipv6.init' "$MK" &&
	   grep -q 'S19avahi-no-ipv6' "$MK"; then
		ok "the package ships the helper, the init script and the rc.d link"
	else
		bad "the package ships the helper, the init script and the rc.d link"
	fi
	if grep -q '/usr/lib/cups/avahi-no-ipv6' "$INIT"; then
		ok "the init script calls the helper"
	else
		bad "the init script calls the helper"
	fi
	start=$(sed -n 's/^START=//p' "$INIT" | head -1)
	if [ -n "$start" ] && [ "$start" -lt 61 ]; then
		ok "the init script runs before avahi-daemon (START=$start < 61)"
	else
		bad "the init script runs before avahi-daemon (START=${start:-unset})"
	fi
}

# --------------------------------------------------------------------------
# Run
# --------------------------------------------------------------------------

printf '== cups-avahi-ipv6 ==\n'
if [ ! -f "$HELPER" ]; then
	printf 'helper not found: %s\n' "$HELPER"
	exit 1
fi
suite "$HELPER"
printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ] || exit 1

# --------------------------------------------------------------------------
# Self-check: each mutant of the helper must make the suite fail.
# --------------------------------------------------------------------------
if [ "$SELF_CHECK" -eq 1 ]; then
	printf '\n== self-check (mutants must be caught) ==\n'
	mutant() { # mutant <name> <sed expression>
		local name=$1 expr=$2 file
		file=$(mktemp /tmp/avahi-mutant.XXXXXX)
		sed "$expr" "$HELPER" > "$file"
		if ( pass=0; fail=0; suite "$file" >/dev/null 2>&1; [ "$fail" -eq 0 ] ); then
			bad "$name (mutant survived)"
		else
			ok "$name caught"
		fi
		rm -f "$file"
	}

	# The regression itself: the value is forced back to yes.
	mutant "value forced to yes" 's/use-ipv6=no/use-ipv6=yes/'

	# A helper that never touches the file leaves IPv6 enabled.
	mutant "helper does nothing" 's/^grep -qx .use-ipv6=no. "\$conf" && exit 0$/exit 0/'
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
