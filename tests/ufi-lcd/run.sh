#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Hardware-free test of ufi-lcd's init scripts and preinit splash
# (packages/ufi-lcd/files).
#
# ufi-lcd is in the shared rootfs on every board and must stay inert unless
# the board profile has ufi_lcd.  There it runs unless ufi-lcd.main.enabled=0,
# takes the panel from the stock screen services and notes which ones it
# disabled; switching it off gives back exactly those.
# The init scripts run against a temp root: stock services are stubs that log
# enable/disable/start/stop, and board-profile, ubus, pidof, killall, uci and
# sleep are stubs on PATH.
#
#   bash tests/ufi-lcd/run.sh [--self-check]

set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
PKG="$ROOT/packages/ufi-lcd/files"
SELF_CHECK=0
[ "${1:-}" = "--self-check" ] && SELF_CHECK=1

STOCK="lcd-logo lcd-dashboard lcd-control pwrkey-monitor lcd-reader"
QUIET=0
pass=0
fail=0
ok() { pass=$((pass + 1)); [ "$QUIET" = 1 ] || printf '  ok   %s\n' "$*"; }
bad() { fail=$((fail + 1)); [ "$QUIET" = 1 ] || printf '  FAIL %s\n' "$*"; }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', want '$3')"; fi; }
assert_has() { if grep -qxF -- "$3" "$2" 2>/dev/null; then ok "$1"; else bad "$1 (no line '$3')"; fi; }
assert_not() { if grep -qxF -- "$3" "$2" 2>/dev/null; then bad "$1 (unexpected line '$3')"; else ok "$1"; fi; }

T=$(mktemp -d /tmp/ufi-lcd-test.XXXXXX)
trap 'rm -rf "$T"' EXIT

# A fresh temp root: all stock services installed and enabled, an LCD board,
# a 32 bpp 128x128 framebuffer, no early dashboard.
setup() {
	rm -rf "$T/r"
	mkdir -p "$T/r/etc/init.d" "$T/r/state" "$T/r/bin" "$T/r/run" "$T/r/dev" "$T/r/fb0"
	R="$T/r"
	: > "$R/log"
	local s
	for s in $STOCK; do
		cat > "$R/etc/init.d/$s" <<EOF
#!/bin/sh
case "\$1" in
	enable) touch "$R/state/$s"; echo "enable $s" >> "$R/log" ;;
	disable) rm -f "$R/state/$s"; echo "disable $s" >> "$R/log" ;;
	enabled) [ -f "$R/state/$s" ] ;;
	start|stop) echo "\$1 $s" >> "$R/log" ;;
esac
EOF
		chmod +x "$R/etc/init.d/$s"
		touch "$R/state/$s"
	done
	cat > "$R/bin/board-profile" <<EOF
#!/bin/sh
[ "\$1 \$2" = "has ufi_lcd" ] && [ -f "$R/is-ufi" ]
EOF
	touch "$R/is-ufi"
	printf '#!/bin/sh\necho "ubus $*" >> "%s/log"\n' "$R" > "$R/bin/ubus"
	printf '#!/bin/sh\n[ -f "%s/early" ]\n' "$R" > "$R/bin/pidof"
	printf '#!/bin/sh\necho "killall $*" >> "%s/log"; rm -f "%s/early"\n' "$R" "$R" > "$R/bin/killall"
	printf '#!/bin/sh\n:\n' > "$R/bin/sleep"
	printf '#!/bin/sh\necho "${ENABLED:-}"\n' > "$R/bin/uci"
	chmod +x "$R/bin/"*
	: > "$R/dev/fb0"
	printf '#!/bin/sh\necho "ufi-lcd $*" >> "%s/log"\n' "$R" > "$R/ufi-lcd"
	chmod +x "$R/ufi-lcd"
	echo 32 > "$R/fb0/bits_per_pixel"
	echo 128,128 > "$R/fb0/virtual_size"
}

# rewrite an init script's paths into the temp root
rooted() {
	sed -e "s|/etc/init.d/|$R/etc/init.d/|g" \
	    -e "s|/etc/ufi-lcd.held|$R/held|g" \
	    -e "s|/sys/class/graphics/fb0|$R/fb0|g" \
	    -e "s|-c /dev/fb0|-e $R/dev/fb0|g" \
	    -e "s|/usr/sbin/ufi-lcd|$R/ufi-lcd|g" \
	    -e "s|/var/run/|$R/run/|g" \
	    -e "s|/tmp/ufi-lcd.up|$R/run/ufi-lcd.up|g" "$1"
}

# run start_service of the init script (with procd and config stubs)
ufi_start() { # ufi_start <init> [enabled]
	rooted "$1" > "$R/init.sh"
	(
		export PATH="$R/bin:$PATH"
		[ -n "${2:-}" ] && export ENABLED="$2"
		config_load() { :; }
		config_get_bool() { eval "$1=\${ENABLED:-$4}"; }
		procd_open_instance() { echo "instance" >> "$R/log"; }
		procd_set_param() { :; }
		procd_close_instance() { :; }
		. "$R/init.sh"
		start_service
	) >/dev/null 2>&1
}

logo_start() { # logo_start <logo> [enabled]
	rooted "$1" > "$R/logo.sh"
	(
		export PATH="$R/bin:$PATH"
		[ -n "${2:-}" ] && export ENABLED="$2"
		. "$R/logo.sh"
		start
		wait
	) >/dev/null 2>&1
}

splash_run() { # splash_run <preinit file> [enabled]
	rooted "$1" > "$R/splash.sh"
	(
		export PATH="$R/bin:$PATH"
		[ -n "${2:-}" ] && export ENABLED="$2"
		boot_hook_add() { "$2"; }
		. "$R/splash.sh"
	) >/dev/null 2>&1
}

enabled_list() {
	local s out=""
	for s in $STOCK; do [ -f "$R/state/$s" ] && out="$out $s"; done
	echo "${out# }"
}

run_suite() { # run_suite <init> <logo> <config> <splash>
	local init=$1 logo=$2 conf=$3 splash=$4

	[ "$QUIET" = 1 ] || echo "== shipped default =="
	assert_eq "config ships enabled '1'" "$(sed -n "s/^[[:space:]]*option enabled '\(.*\)'/\1/p" "$conf")" "1"

	setup
	ufi_start "$init"
	assert_eq "ufi_lcd board, no option: stock services disabled" "$(enabled_list)" ""
	assert_has "ufi_lcd board, no option: ufi-lcd instance" "$R/log" "instance"

	setup
	rm -f "$R/is-ufi"
	ufi_start "$init"
	assert_eq "board without ufi_lcd, no option: nothing logged" "$(cat "$R/log")" ""
	setup
	rm -f "$R/is-ufi"
	ufi_start "$init" 1
	assert_eq "board without ufi_lcd, enabled=1: stock untouched" "$(enabled_list)" "$STOCK"
	assert_not "board without ufi_lcd, enabled=1: no instance" "$R/log" "instance"

	setup
	ufi_start "$init" 0
	assert_eq "enabled=0, never held: nothing logged" "$(cat "$R/log")" ""

	[ "$QUIET" = 1 ] || echo "== switched on =="
	setup
	ufi_start "$init" 1
	assert_eq "enabled=1: every stock service disabled" "$(enabled_list)" ""
	assert_eq "enabled=1: held lists them in order" "$(cat "$R/held" 2>/dev/null)" "$STOCK"
	assert_has "enabled=1: ufi-lcd instance" "$R/log" "instance"
	assert_has "lcd-dashboard dropped through procd" "$R/log" "ubus call service delete {\"name\":\"lcd-dashboard\"}"
	assert_not "lcd-dashboard stop (paints 'rebooting') not run" "$R/log" "stop lcd-dashboard"
	assert_has "pwrkey-monitor stopped" "$R/log" "stop pwrkey-monitor"

	[ "$QUIET" = 1 ] || echo "== switched off =="
	: > "$R/log"
	ufi_start "$init" 0
	assert_eq "enabled=0 after 1: stock services back" "$(enabled_list)" "$STOCK"
	assert_has "lcd-dashboard started again" "$R/log" "start lcd-dashboard"
	assert_eq "held removed" "$(test -e "$R/held" && echo yes || echo no)" "no"
	assert_not "no ufi-lcd instance" "$R/log" "instance"
	: > "$R/log"
	ufi_start "$init" 0
	assert_eq "second switch-off: nothing logged" "$(cat "$R/log")" ""

	[ "$QUIET" = 1 ] || echo "== a service the owner switched off stays off =="
	setup
	rm -f "$R/state/pwrkey-monitor"
	ufi_start "$init" 1
	assert_eq "held without pwrkey-monitor" "$(cat "$R/held" 2>/dev/null)" "lcd-logo lcd-dashboard lcd-control lcd-reader"
	ufi_start "$init" 0
	assert_eq "pwrkey-monitor still disabled" "$(enabled_list)" "lcd-logo lcd-dashboard lcd-control lcd-reader"

	[ "$QUIET" = 1 ] || echo "== a sysupgrade enabled one again =="
	setup
	ufi_start "$init" 1
	touch "$R/state/lcd-dashboard"
	ufi_start "$init" 1
	assert_eq "lcd-dashboard disabled again" "$(enabled_list)" ""
	assert_eq "held keeps every service" "$(cat "$R/held" 2>/dev/null)" "$STOCK"
	ufi_start "$init" 0
	assert_eq "all five come back" "$(enabled_list)" "$STOCK"

	[ "$QUIET" = 1 ] || echo "== wrong panel: no effect =="
	setup
	echo 16 > "$R/fb0/bits_per_pixel"
	ufi_start "$init" 1
	assert_eq "16 bpp: stock untouched" "$(enabled_list)" "$STOCK"
	assert_not "16 bpp: no instance" "$R/log" "instance"
	setup
	echo 240,320 > "$R/fb0/virtual_size"
	ufi_start "$init" 1
	assert_eq "240 wide: stock untouched" "$(enabled_list)" "$STOCK"
	setup
	rm -f "$R/dev/fb0"
	ufi_start "$init" 1
	assert_eq "no fb0: stock untouched" "$(enabled_list)" "$STOCK"

	[ "$QUIET" = 1 ] || echo "== early dashboard from preinit =="
	setup
	touch "$R/early"
	ufi_start "$init" 1
	assert_has "takeover kills the early lcd-dashboardd" "$R/log" "killall lcd-dashboardd"
	setup
	touch "$R/early"
	ufi_start "$init" 0
	assert_not "enabled=0 leaves it alone" "$R/log" "killall lcd-dashboardd"

	[ "$QUIET" = 1 ] || echo "== boot animation =="
	setup
	touch "$R/early"
	logo_start "$logo"
	assert_has "ufi_lcd board: animation runs" "$R/log" "ufi-lcd --boot"
	assert_has "ufi_lcd board: a running stock dashboard is stopped first" "$R/log" "killall lcd-dashboardd"
	setup
	touch "$R/early"
	logo_start "$logo" 0
	assert_eq "enabled=0: no animation, dashboard kept" "$(cat "$R/log")" ""
	setup
	rm -f "$R/is-ufi"
	touch "$R/early"
	logo_start "$logo" 1
	assert_eq "board without ufi_lcd: no animation" "$(cat "$R/log")" ""

	[ "$QUIET" = 1 ] || echo "== preinit splash =="
	setup
	splash_run "$splash"
	assert_has "ufi_lcd board: splash painted" "$R/log" "ufi-lcd --splash"
	setup
	splash_run "$splash" 0
	assert_eq "enabled=0 in the image config: no splash" "$(cat "$R/log")" ""
	setup
	rm -f "$R/is-ufi"
	splash_run "$splash"
	assert_eq "board without ufi_lcd: no splash" "$(cat "$R/log")" ""
}

INIT="$PKG/etc/init.d/ufi-lcd"
LOGO="$PKG/etc/init.d/ufi-lcd-logo"
CONF="$PKG/etc/config/ufi-lcd"
SPLASH="$PKG/lib/preinit/02_ufi_lcd_splash"

printf '%s\n' "ufi-lcd init scripts"
run_suite "$INIT" "$LOGO" "$CONF" "$SPLASH"
printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ] || exit 1

[ "$SELF_CHECK" = 1 ] || exit 0

# Each mutant breaks one promise; the suite must notice every one.
echo
echo "== self-check (mutants caught) =="
M="$T/mutants"
mkdir -p "$M"
mutant() { # mutant <name> <file: init|logo|conf|splash> <sed expression>
	local name=$1 which=$2 expr=$3 i=$INIT l=$LOGO c=$CONF sp=$SPLASH f orig
	case "$which" in
		init) orig=$INIT; f="$M/init"; i=$f ;;
		logo) orig=$LOGO; f="$M/logo"; l=$f ;;
		conf) orig=$CONF; f="$M/conf"; c=$f ;;
		splash) orig=$SPLASH; f="$M/splash"; sp=$f ;;
	esac
	sed -e "$expr" "$orig" > "$f"
	if cmp -s "$f" "$orig"; then
		echo "  FAIL mutant '$name' did not change the file"; exit 1
	fi
	pass=0 fail=0 QUIET=1
	run_suite "$i" "$l" "$c" "$sp"
	QUIET=0
	if [ "$fail" -gt 0 ]; then
		echo "  ok   mutant '$name' caught"
	else
		echo "  FAIL mutant '$name' survived"; exit 1
	fi
}
mutant "shipped disabled" conf "s/option enabled '1'/option enabled '0'/"
mutant "default off" init "s/config_get_bool enabled main enabled 1/config_get_bool enabled main enabled 0/"
mutant "init ignores the feature" init "s/board-profile has ufi_lcd 2>\/dev\/null || return 1/:/"
mutant "restore all, not held" init 's/for s in $(cat "$HELD"); do/for s in $STOCK; do/'
mutant "forget held after sysupgrade" init 's/case "$old" in \*" $s "\*) held="$held $s" ;; esac/:/'
mutant "stop paints rebooting" init "s/lcd-dashboard) ubus call service delete '{\"name\":\"lcd-dashboard\"}' ;;/lcd-dashboard) \/etc\/init.d\/\$s stop ;;/"
mutant "no panel check" init 's/if \[ "$enabled" -eq 0 \] || ! panel_ok; then/if [ "$enabled" -eq 0 ]; then/'
mutant "logo ignores the feature" logo "s/board-profile has ufi_lcd 2>\/dev\/null || return 0/:/"
mutant "logo ignores enabled=0" logo 's/\[ "$(uci -q get ufi-lcd.main.enabled)" = 0 \] \&\& return 0/:/'
mutant "splash ignores the feature" splash "s/board-profile has ufi_lcd 2>\/dev\/null || return 0/:/"
echo "self-check passed"
