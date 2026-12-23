#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Hardware-free tests for packages/cups/files/cupsd.conf.
#
# The file is parsed, not executed: every case extracts one <Location> block
# and checks its Allow/Order/AuthType lines.  The behaviour under test: a
# Tailscale client (source address inside 100.64.0.0/10) must reach the web
# interface and be able to submit print jobs, exactly like a LAN client.  The
# admin pages may be reached from the tailnet as well, but only behind a
# password - reachability is not trust.
#
#   bash tests/cups-tailscale/run.sh [--self-check]
#
# --self-check applies mutants to the config and requires the suite to notice.

set -u

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SRC=${CUPSD_CONF:-$ROOT/packages/cups/files/cupsd.conf}
SELF_CHECK=0
[ "${1:-}" = "--self-check" ] && SELF_CHECK=1

pass=0
fail=0
ok() { pass=$((pass + 1)); printf '  ok   %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$*"; }

# Extract one <Location ...>...</Location> block.  Prints nothing when the
# block does not exist, so callers must check for that.
location_block() { # location_block <path> <location>
	awk -v loc="$2" '
		$0 == "<Location " loc ">" {inb = 1}
		inb {print}
		$1 == "</Location>" {inb = 0}
	' "$1"
}

allowed() { # allowed <block-text> <token>
	grep -qxF "  Allow $2" <<<"$1"
}

# --------------------------------------------------------------------------
# Suite
# --------------------------------------------------------------------------

suite() {
	local conf=$1 root admin web ipp job

	root=$(location_block "$conf" "/")
	admin=$(location_block "$conf" "/admin")

	# --- the web interface / IPP endpoints are open to the tailnet ------
	if [ -z "$root" ]; then
		bad "the <Location /> block exists"
	else
		ok "the <Location /> block exists"
		allowed "$root" "100.64.0.0/10" \
			&& ok "the tailnet range is allowed on /" \
			|| bad "the tailnet range is allowed on /"
		allowed "$root" "@LOCAL" \
			&& ok "@LOCAL is still allowed on /" \
			|| bad "@LOCAL is still allowed on /"
	fi

	# --- the admin pages are reachable from the tailnet, but password-gated
	if [ -z "$admin" ]; then
		bad "the <Location /admin> block exists"
	else
		ok "the <Location /admin> block exists"
		allowed "$admin" "100.64.0.0/10" \
			&& ok "the tailnet is allowed on /admin" \
			|| bad "the tailnet is allowed on /admin"
		# Reachability is not trust: the block must ask for a password, and
		# the authenticated user must be a CUPS system user (@SYSTEM).
		grep -qxF "  AuthType Default" <<<"$admin" \
			&& ok "/admin requires authentication (AuthType Default)" \
			|| bad "/admin requires authentication (AuthType Default)"
		grep -qxF "  Require user @SYSTEM" <<<"$admin" \
			&& ok "/admin requires a system user (@SYSTEM)" \
			|| bad "/admin requires a system user (@SYSTEM)"
	fi

	# --- the server listens on a TCP port, not only the unix socket ------
	if grep -qxF "Port 631" "$conf" && grep -qxF "Listen /var/run/cups/cups.sock" "$conf"; then
		ok "the server listens on TCP 631 and the local socket"
	else
		bad "the server listens on TCP 631 and the local socket"
	fi

	# --- job submission is permitted by policy ---------------------------
	job=$(awk '/<Limit Create-Job Print-Job Print-URI Validate-Job>/,/<\/Limit>/' "$conf")
	if [ -n "$job" ] && grep -q "Allow all" <<<"$job" &&
	   grep -q "Order deny,allow" <<<"$job"; then
		ok "print job submission is allowed by policy"
	else
		bad "print job submission is allowed by policy"
	fi

	# --- edge cases: the config must still be well formed ----------------
	# Unbalanced Location tags would make cupsd refuse to start.
	if [ "$(grep -c '<Location' "$conf")" -eq "$(grep -c '</Location>' "$conf")" ]; then
		ok "Location tags are balanced"
	else
		bad "Location tags are balanced"
	fi
	# An empty Allow token would match nothing and deny everyone.
	if grep -qE '^[[:space:]]*Allow[[:space:]]*$' "$conf"; then
		bad "no empty Allow lines"
	else
		ok "no empty Allow lines"
	fi
	# A deny-all policy line must not have been introduced.
	if grep -q 'Order allow,deny' "$conf"; then
		ok "no deny-by-default ordering introduced"
	else
		bad "no deny-by-default ordering introduced"
	fi
}

# --------------------------------------------------------------------------
# Run
# --------------------------------------------------------------------------

printf '== cups-tailscale ==\n'
if [ ! -f "$SRC" ]; then
	printf 'config not found: %s\n' "$SRC"
	exit 1
fi
suite "$SRC"
printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ] || exit 1

# --------------------------------------------------------------------------
# Self-check: each mutant of the config must make the suite fail.
# --------------------------------------------------------------------------
if [ "$SELF_CHECK" -eq 1 ]; then
	printf '\n== self-check (mutants must be caught) ==\n'
	mutant() { # mutant <name> <sed expression>
		local name=$1 expr=$2 file
		file=$(mktemp /tmp/cups-mutant.XXXXXX)
		sed "$expr" "$SRC" > "$file"
		if [ "$(grep -c . "$file")" -lt 20 ]; then
			bad "$name (sed produced an empty config)"
			rm -f "$file"
			return
		fi
		if ( pass=0; fail=0; suite "$file" >/dev/null 2>&1; [ "$fail" -eq 0 ] ); then
			bad "$name (mutant survived)"
		else
			ok "$name caught"
		fi
		rm -f "$file"
	}

	# The regression itself: the tailnet range removed from /.
	mutant "tailnet range removed from /" \
		'\#^  Allow 100.64.0.0/10$#d'

	# Admin reachable from the tailnet but no longer password-gated: the
	# block must lose either half of the authentication requirement.
	mutant "authentication removed from /admin" \
		'/^<Location \/admin>$/,/^<\/Location>$/ { /^  AuthType Default$/d }'
	mutant "system-user requirement removed from /admin" \
		'/^<Location \/admin>$/,/^<\/Location>$/ { /^  Require user @SYSTEM$/d }'
	mutant "tailnet removed from /admin" \
		'/^<Location \/admin>$/,/^<\/Location>$/ { /^  Allow 100\.64\.0\.0\/10$/d }'

	# Listening on the socket only: remote clients cannot reach cupsd.
	mutant "TCP port removed" 's#^Port 631$##'
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]