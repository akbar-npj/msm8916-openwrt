#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Hardware-free tests for
#   packages/msm89xx-scripts/root/usr/sbin/tailscale-service-sync
#   packages/msm89xx-scripts/root/etc/uci-defaults/94-tailscale-default
#   packages/msm89xx-scripts/root/etc/init.d/tailscale-service-sync
#   packages/msm89xx-scripts/root/lib/upgrade/keep.d/tailscale-service
#
# The bug: after a clean flash, 94-tailscale-default disables the feed
# tailscale service with the default (no `enabled`) config and deletes itself.
# Restoring an r9 config archive then brings back `option enabled '1'` and the
# state file, but not /etc/rc.d/S80tailscale, so tailscaled never starts again
# and a remote sysupgrade cuts the unit off.  The sync service must enable and
# start it at boot, while still leaving a later System -> Startup disable
# alone and preserving enablement across sysupgrade.
#
# All paths are rewritten into a temp root; uci, logger and the tailscale init
# script are stubs.  No root, no device, no OpenWrt.
#
#   bash tests/tailscale-service-sync/run.sh [--self-check]

set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
HELPER="$ROOT/packages/msm89xx-scripts/root/usr/sbin/tailscale-service-sync"
DEFAULT="$ROOT/packages/msm89xx-scripts/root/etc/uci-defaults/94-tailscale-default"
INIT="$ROOT/packages/msm89xx-scripts/root/etc/init.d/tailscale-service-sync"
KEEP="$ROOT/packages/msm89xx-scripts/root/lib/upgrade/keep.d/tailscale-service"
MAKEFILE="$ROOT/packages/msm89xx-scripts/Makefile"
SELF_CHECK=0
[ "${1:-}" = "--self-check" ] && SELF_CHECK=1

pass=0
fail=0
ok() { pass=$((pass + 1)); printf '  ok   %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$*"; }

assert_eq() {
	if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', want '$3')"; fi
}
assert_link_present() {
	if [ -L "$2" ]; then ok "$1"; else bad "$1 ($2 is not a symlink)"; fi
}
assert_link_absent() {
	if [ -L "$2" ]; then bad "$1 ($2 still exists)"; else ok "$1"; fi
}
assert_exists() {
	if [ -e "$2" ]; then ok "$1"; else bad "$1 ($2 missing)"; fi
}
assert_absent() {
	if [ -e "$2" ]; then bad "$1 ($2 exists)"; else ok "$1"; fi
}
assert_log_has() {
	if grep -qxF -- "$3" "$2" 2>/dev/null; then ok "$1"; else bad "$1 (no '$3' in $2)"; fi
}
assert_log_lacks() {
	if grep -q -- "$3" "$2" 2>/dev/null; then bad "$1 (found '$3' in $2)"; else ok "$1"; fi
}
assert_contains() {
	if grep -qF -- "$3" "$2" 2>/dev/null; then ok "$1"; else bad "$1 (no '$3' in $2)"; fi
}

# --------------------------------------------------------------------------
# Fixture
# --------------------------------------------------------------------------

setup() {
	local helper=${1:-$HELPER} default=${2:-$DEFAULT}

	[ -n "${T:-}" ] && rm -rf "$T"
	T=$(mktemp -d /tmp/tssync.XXXXXX)
	mkdir -p "$T/bin" "$T/etc/config" "$T/etc/init.d" "$T/etc/rc.d" "$T/usr/sbin"
	: > "$T/uci.db"
	: > "$T/init.log"
	: > "$T/log"

	cat > "$T/bin/uci" <<-'EOF'
	#!/bin/sh
	[ "${1:-}" = "-q" ] && shift
	[ "${1:-}" = "get" ] || exit 0
	line=$(grep -m1 "^$2=" "$TEST_T/uci.db" 2>/dev/null) || exit 1
	printf '%s\n' "${line#*=}"
	EOF

	cat > "$T/bin/logger" <<-'EOF'
	#!/bin/sh
	shift 2 2>/dev/null || true
	printf '%s\n' "$*" >> "$TEST_T/log"
	EOF

	cat > "$T/etc/init.d/tailscale" <<-'EOF'
	#!/bin/sh
	printf '%s\n' "$*" >> "$TEST_T/init.log"
	case "$1" in
		enable)  ln -sf ../init.d/tailscale "$TEST_T/etc/rc.d/S80tailscale" ;;
		disable) rm -f "$TEST_T/etc/rc.d/S80tailscale" ;;
		start)   : ;;
	esac
	exit 0
	EOF
	chmod +x "$T/bin/uci" "$T/bin/logger" "$T/etc/init.d/tailscale"

	sed -e "s#/etc/#$T/etc/#g" -e "s#/usr/sbin/#$T/usr/sbin/#g" \
		"$helper" > "$T/usr/sbin/tailscale-service-sync"
	chmod +x "$T/usr/sbin/tailscale-service-sync"

	sed -e "s#/etc/#$T/etc/#g" -e "s#/usr/sbin/#$T/usr/sbin/#g" \
		"$default" > "$T/94-tailscale-default"
	chmod +x "$T/94-tailscale-default"

	export TEST_T="$T"
	export PATH="$T/bin:$PATH"
}

cfg_set() {
	printf 'tailscale.settings.enabled=%s\n' "$1" > "$T/uci.db"
}
cfg_unset() {
	: > "$T/uci.db"
}
link_on() {
	ln -sf ../init.d/tailscale "$T/etc/rc.d/S80tailscale"
}
state_set() {
	printf 'cfg=%s\n' "$1" > "$T/etc/tailscale-service.state"
}
state_get() {
	sed -n '1p' "$T/etc/tailscale-service.state" 2>/dev/null
}
logs_clear() {
	: > "$T/init.log"
	: > "$T/log"
}
helper() {
	sh "$T/usr/sbin/tailscale-service-sync" "$@"
}
default_fresh() {
	env -u PKG_UPGRADE sh "$T/94-tailscale-default"
}
default_upgrade() {
	PKG_UPGRADE=1 sh "$T/94-tailscale-default"
}

# --------------------------------------------------------------------------
# Suite
# --------------------------------------------------------------------------

suite() {
	local helper_src=$1 default_src=$2 out rel

	# --- interface ------------------------------------------------------
	setup "$helper_src" "$default_src"
	out=$(helper --help 2>&1)
	assert_contains "--help documents the enabled option" <(printf '%s' "$out") "enabled"
	assert_contains "--help documents the state file" <(printf '%s' "$out") "tailscale-service.state"
	if helper nonsense >/dev/null 2>&1; then
		bad "unknown action is refused"
	else
		ok "unknown action is refused"
	fi
	assert_absent "missing init script exits quietly" "$T/usr/sbin/tailscale-service-sync.nope"
	rm -f "$T/etc/init.d/tailscale"
	if helper boot >/dev/null 2>&1; then ok "missing tailscale init is a no-op"; else bad "missing tailscale init is a no-op"; fi

	# --- fresh install default: disabled, state recorded ----------------
	setup "$helper_src" "$default_src"
	link_on
	cfg_unset
	default_fresh
	assert_link_absent "fresh install disables S80tailscale" "$T/etc/rc.d/S80tailscale"
	assert_log_has "fresh install calls disable" "$T/init.log" "disable"
	assert_eq "fresh install records enabled absent" "$(state_get)" "cfg=absent"
	logs_clear
	helper boot
	assert_link_absent "next boot keeps fresh install disabled" "$T/etc/rc.d/S80tailscale"
	assert_eq "next boot does not touch the service" "$(cat "$T/init.log")" ""

	# --- fresh install with enabled=1 in config honours it --------------
	setup "$helper_src" "$default_src"
	link_on
	cfg_set 1
	default_fresh
	assert_link_present "fresh default keeps enabled=1 enabled" "$T/etc/rc.d/S80tailscale"
	assert_log_lacks "fresh default does not disable enabled=1" "$T/init.log" "disable"
	assert_eq "fresh default records enabled=1" "$(state_get)" "cfg=1"

	# --- the actual regression: clean flash then r9 config restore ------
	# 94 ran before the restore and consumed itself; 10_disable_services has
	# also already disabled the feed service.  Only config enabled=1 remains.
	setup "$helper_src" "$default_src"
	link_on
	cfg_unset
	default_fresh
	assert_link_absent "pre-restore unit is disabled" "$T/etc/rc.d/S80tailscale"
	cfg_set 1
	logs_clear
	helper boot
	assert_link_present "restored enabled=1 enables S80tailscale" "$T/etc/rc.d/S80tailscale"
	assert_log_has "restored enabled=1 runs init enable" "$T/init.log" "enable"
	assert_log_has "restored enabled=1 starts tailscaled" "$T/init.log" "start"
	assert_eq "restore records enabled=1" "$(state_get)" "cfg=1"
	logs_clear
	helper boot
	assert_link_present "second boot keeps the service enabled" "$T/etc/rc.d/S80tailscale"
	assert_eq "second boot does not toggle the service again" "$(cat "$T/init.log")" ""

	# --- old unit with no state file and enabled=1 is repaired too ------
	setup "$helper_src" "$default_src"
	cfg_set 1
	helper boot
	assert_link_present "missing state + enabled=1 enables" "$T/etc/rc.d/S80tailscale"
	assert_log_has "missing state + enabled=1 starts" "$T/init.log" "start"
	assert_eq "missing state + enabled=1 records option" "$(state_get)" "cfg=1"

	# --- System -> Startup disable is not overridden --------------------
	setup "$helper_src" "$default_src"
	cfg_set 1
	state_set 1
	# user disabled the service from System -> Startup: no S80 link
	logs_clear
	helper boot
	assert_link_absent "deliberate disable is respected" "$T/etc/rc.d/S80tailscale"
	assert_eq "deliberate disable is not undone" "$(cat "$T/init.log")" ""

	# --- but changing the config option to 0 does disable it ------------
	cfg_set 0
	link_on
	logs_clear
	helper boot
	assert_link_absent "config enabled=0 disables the service" "$T/etc/rc.d/S80tailscale"
	assert_log_has "config enabled=0 calls disable" "$T/init.log" "disable"
	assert_eq "config enabled=0 records option" "$(state_get)" "cfg=0"
	logs_clear
	helper boot
	assert_eq "steady enabled=0 leaves service alone" "$(cat "$T/init.log")" ""

	# --- changing enabled 0 -> 1 enables and starts ---------------------
	cfg_set 1
	logs_clear
	helper boot
	assert_link_present "enabled 0 -> 1 enables S80tailscale" "$T/etc/rc.d/S80tailscale"
	assert_log_has "enabled 0 -> 1 starts the daemon" "$T/init.log" "start"
	assert_eq "enabled 0 -> 1 records option" "$(state_get)" "cfg=1"

	# --- enabled=1 removed from config disables a running service -------
	cfg_unset
	link_on
	state_set 1
	logs_clear
	helper boot
	assert_link_absent "removed enabled option disables the service" "$T/etc/rc.d/S80tailscale"
	assert_eq "removed enabled option records absent" "$(state_get)" "cfg=absent"

	# --- no enabled option + no state preserves Startup enablement ------
	setup "$helper_src" "$default_src"
	link_on
	cfg_unset
	logs_clear
	helper boot
	assert_link_present "no state + no option preserves enabled service" "$T/etc/rc.d/S80tailscale"
	assert_log_lacks "no state + no option never disables" "$T/init.log" "disable"
	assert_eq "no state + no option records absent" "$(state_get)" "cfg=absent"
	# user then disables from System -> Startup; next boot leaves it off
	rm -f "$T/etc/rc.d/S80tailscale"
	logs_clear
	helper boot
	assert_link_absent "later Startup disable stays disabled" "$T/etc/rc.d/S80tailscale"
	assert_eq "later Startup disable does not re-enable" "$(cat "$T/init.log")" ""

	# --- no state + explicit enabled=0 disables an enabled service ------
	setup "$helper_src" "$default_src"
	link_on
	cfg_set 0
	logs_clear
	helper boot
	assert_link_absent "missing state + enabled=0 disables" "$T/etc/rc.d/S80tailscale"
	assert_eq "missing state + enabled=0 records option" "$(state_get)" "cfg=0"

	# --- apk post-install re-runs 94: must not touch Startup choice -----
	setup "$helper_src" "$default_src"
	link_on
	cfg_unset
	logs_clear
	default_upgrade
	assert_link_present "PKG_UPGRADE leaves an enabled service alone" "$T/etc/rc.d/S80tailscale"
	assert_log_lacks "PKG_UPGRADE does not call disable" "$T/init.log" "disable"
	assert_absent "PKG_UPGRADE leaves state to the boot service" "$T/etc/tailscale-service.state"
	logs_clear
	helper boot
	assert_link_present "boot service keeps Startup-enabled service" "$T/etc/rc.d/S80tailscale"
	assert_eq "boot service records absent option" "$(state_get)" "cfg=absent"

	# --- shipped wiring -------------------------------------------------
	assert_exists "helper is executable" "$HELPER"
	if [ -x "$HELPER" ] && [ -x "$INIT" ] && [ -x "$DEFAULT" ]; then
		ok "helper, init script and uci-default are executable"
	else
		bad "helper, init script and uci-default are executable"
	fi
	assert_exists "the init-enable uci-default is shipped" \
		"$ROOT/packages/msm89xx-scripts/root/etc/uci-defaults/96-tailscale-service-sync"
	assert_contains "the init-enable uci-default enables the service" \
		"$ROOT/packages/msm89xx-scripts/root/etc/uci-defaults/96-tailscale-service-sync" \
		"/etc/init.d/tailscale-service-sync enable"
	assert_contains "init script runs before S80" "$INIT" "START=79"
	assert_contains "init script calls the helper" "$INIT" "tailscale-service-sync boot"
	assert_contains "keep.d preserves S80tailscale" "$KEEP" "/etc/rc.d/S80tailscale"
	assert_contains "keep.d preserves the state file" "$KEEP" "/etc/tailscale-service.state"
	assert_contains "Makefile ships the rc.d link" "$MAKEFILE" "S79tailscale-service-sync"
	rel="$(sed -n 's/^PKG_RELEASE:=\([0-9][0-9]*\)$/\1/p' "$MAKEFILE" | head -n1)"
	if [ -n "$rel" ] && [ "$rel" -ge 32 ]; then
		ok "PKG_RELEASE is bumped for the hotfix ($rel >= 32)"
	else
		bad "PKG_RELEASE is bumped at least to 32" "rel='${rel:-unset}'"
	fi
	assert_contains "CI runs this test with --self-check" \
		"$ROOT/.github/workflows/tests.yml" "tests/tailscale-service-sync/run.sh --self-check"

	rm -rf "$T"
	T=
}

printf '== tailscale-service-sync ==\n'
suite "$HELPER" "$DEFAULT"

if [ "$fail" -ne 0 ]; then
	printf '\n%d passed, %d failed\n' "$pass" "$fail"
	exit 1
fi

# --------------------------------------------------------------------------
# Self-check: each mutant must make the suite fail.
# --------------------------------------------------------------------------
if [ "$SELF_CHECK" -eq 1 ]; then
	printf '\n== self-check (mutants must be caught) ==\n'
	mutant() { # mutant <name> <helper|default> <sed expression>
		local name=$1 target=$2 expr=$3 helper=$HELPER default=$DEFAULT file
		file=$(mktemp /tmp/tssync-mutant.XXXXXX)
		if [ "$target" = helper ]; then
			sed "$expr" "$HELPER" > "$file"
			helper=$file
		else
			sed "$expr" "$DEFAULT" > "$file"
			default=$file
		fi
		if [ "$(grep -c . "$file")" -lt 15 ]; then
			bad "$name (sed produced an empty script)"
			rm -f "$file"
			return
		fi
		if ( pass=0; fail=0; suite "$helper" "$default" >/dev/null 2>&1; [ "$fail" -eq 0 ] ); then
			bad "$name (mutant survived)"
		else
			ok "$name caught"
		fi
		rm -f "$file"
	}

	mutant "steady config no longer preserves Startup toggle" helper \
		's/^\t\[ "\$state" = "cfg=\$cfg" \] && return 0$/\t:/'
	mutant "no-option fresh path disables the service" helper \
		's/if \[ "\$state" = missing \] && \[ "\$cfg" = absent \]; then/if false; then/'
	mutant "enabled=1 no longer starts the daemon" helper \
		's/if "\$INIT" start; then/if :; then/'
	mutant "enabled=1 is parsed as disabled" helper \
		's/^\t\t1|true/\t\ttrue/'
	mutant "enabled=0 no longer disables the service" helper \
		's/if "\$INIT" disable; then/if :; then/'
	mutant "apk upgrade runs the first-boot disable again" default \
		's/^\[ "\${PKG_UPGRADE:-}" = 1 \] && exit 0$/:/'
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
