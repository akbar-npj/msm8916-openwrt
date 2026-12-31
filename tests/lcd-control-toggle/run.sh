#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Hardware-free test for lcd-control toggle/start idle handling.
#
# The bug: toggle from "off" wrote state=on but left $ACT_FILE stale, so
# the start daemon re-blanked within a second.  rc.button/power masked it
# by calling `activity` first.  Toggle itself must refresh activity.
#
# The script reads /proc/uptime, /sys/class/backlight, /var/run/lcdctl and
# uci, so each case runs a copy with those rewritten into a temp root and
# `uci` stubbed.  No root, no device, no OpenWrt.
#
#   bash tests/lcd-control-toggle/run.sh [--self-check]

set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SRC="$ROOT/msm89xx/base-files/usr/sbin/lcd-control"
SELF_CHECK=0
[ "${1:-}" = "--self-check" ] && SELF_CHECK=1

pass=0
fail=0
ok() { pass=$((pass + 1)); printf '  ok   %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$*"; }
assert_eq() {
	if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', want '$3')"; fi
}

# Fixture: temp root with a fake backlight, /var/run/lcdctl and uptime.
#   setup_case <uptime> <brightness> <state> <level> <activity>
setup_case() {
	T=$(mktemp -d /tmp/lcd-control-test.XXXXXX)
	mkdir -p "$T/sys/class/backlight/backlight-lcd" "$T/var/run/lcdctl" "$T/proc" "$T/bin"
	echo "$2" > "$T/sys/class/backlight/backlight-lcd/brightness"
	echo 8 > "$T/sys/class/backlight/backlight-lcd/max_brightness"
	echo "$1 0.00" > "$T/proc/uptime"
	echo "$3" > "$T/var/run/lcdctl/state"
	echo "$4" > "$T/var/run/lcdctl/level"
	[ -n "$5" ] && echo "$5" > "$T/var/run/lcdctl/activity"
	cat > "$T/bin/uci" <<'EOF'
#!/bin/sh
# Stub uci: only the two lookups lcd-control makes.
case "$*" in
	"-q get lcd-control.general.enabled") echo 1 ;;
	"-q get lcd-control.general.timeout") echo 45 ;;
	"-q get lcd-control.general.level") echo 8 ;;
	*) exit 1 ;;
esac
exit 0
EOF
	chmod +x "$T/bin/uci"
	# Rewrite absolute paths into the temp root; drop the dashboard
	# repaint (no fb0 here, and the brightness gate in --redraw makes
	# the old hook untestable anyway).
	sed -e "s|/sys/class/backlight|${T}/sys/class/backlight|g" \
	    -e "s|/var/run/lcdctl|${T}/var/run/lcdctl|g" \
	    -e "s|/var/run/lcd-dashboard|${T}/var/run/lcd-dashboard|g" \
	    -e "s|/proc/uptime|${T}/proc/uptime|g" \
	    -e '/lcd-dashboard-ctl/d' \
	    -e '/lcd-dashboard \/>/d' \
	    -e '/\[ -x \/usr\/sbin\/lcd-dashboard \] && \\\\/d' \
	    "$SRC" > "$T/lcd-control"
	chmod +x "$T/lcd-control"
	export PATH="$T/bin:$PATH"
}

printf '%s\n' "lcd-control toggle / idle"

# --- bare toggle from off: lights, sets state=on AND refreshes activity ---
setup_case 400 0 off 8 1000
"$T/lcd-control" toggle
assert_eq "toggle lights brightness" "$(cat "$T/sys/class/backlight/backlight-lcd/brightness")" "8"
assert_eq "toggle sets state on" "$(cat "$T/var/run/lcdctl/state")" "on"
assert_eq "toggle refreshes activity to now" "$(cat "$T/var/run/lcdctl/activity")" "400000"
rm -rf "$T"

# --- toggle from on: blanks, keeps state off ---
setup_case 400 8 on 8 399000
"$T/lcd-control" toggle
assert_eq "toggle blanks brightness" "$(cat "$T/sys/class/backlight/backlight-lcd/brightness")" "0"
assert_eq "toggle sets state off" "$(cat "$T/var/run/lcdctl/state")" "off"
rm -rf "$T"

# --- start daemon one iteration: state=on but activity stale -> blank ---
# (start loops forever, so drive its check via timeout: it must blank
#  within 2 s when idle 100 s > 45 s timeout.)
setup_case 400 8 on 8 100000
timeout 2 "$T/lcd-control" start
assert_eq "start blanks after 45s idle" "$(cat "$T/sys/class/backlight/backlight-lcd/brightness")" "0"
rm -rf "$T"

# --- start daemon one iteration: state=on and fresh activity -> no blank ---
setup_case 400 8 on 8 399000
timeout 1 "$T/lcd-control" start
assert_eq "start keeps panel on when active" "$(cat "$T/sys/class/backlight/backlight-lcd/brightness")" "8"
rm -rf "$T"

# --- start daemon one iteration: timeout also closes the reader and blanks ---
setup_case 400 8 on 8 100000
mkdir -p "$T/var/run/lcd-dashboard"
: > "$T/var/run/lcd-dashboard/reader"
: > "$T/var/run/lcd-dashboard/reader.state"
timeout 2 "$T/lcd-control" start
assert_eq "start blanks after timeout while reader is open" "$(cat "$T/sys/class/backlight/backlight-lcd/brightness")" "0"
assert_eq "reader timeout turns state off" "$(cat "$T/var/run/lcdctl/state")" "off"
if [ ! -e "$T/var/run/lcd-dashboard/reader" ] && [ ! -e "$T/var/run/lcd-dashboard/reader.state" ]; then
	ok "reader state removed on idle timeout"
else
	bad "reader state was not removed on idle timeout"
fi
rm -rf "$T"

# --- repaint-before-light ordering (source-level): the on paths must
# paint fb0 before writing brightness, else fbcon text flashes first ---
render_line=$(grep -n '/usr/sbin/lcd-dashboard >/dev/null' "$SRC" | head -1 | cut -d: -f1)
bright_line=$(grep -n 'write_brightness "$level"' "$SRC" | head -1 | cut -d: -f1)
if [ -n "$render_line" ] && [ -n "$bright_line" ] && [ "$render_line" -lt "$bright_line" ]; then
	ok "toggle/on paints before lighting the backlight"
else
	bad "toggle/on paints before lighting the backlight (render=$render_line bright=$bright_line)"
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
