#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Hardware-free test for /etc/rc.button/power double-press timing.
#
# Two failure modes guarded here:
#   1. A second evdev reader (or respawn race) fires the handler twice for
#      one physical release.  The second run must be ignored via PRESS_ID
#      dedupe, not mistaken for a double press -> reboot.
#   2. Two genuine presses 1-2 s apart must both toggle the LCD, not
#      reboot: DBL_WINDOW is 400 ms, well under a human second-press gap.
#
# The handler is driven with stubbed /proc/uptime, lcd-control, reboot,
# poweroff, sync, logger and uci, extracted from the real file up to the
# dispatch.  The reboot/poweroff stubs record calls instead of rebooting.
#
#   bash tests/power-button-timing/run.sh

set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SRC="$ROOT/msm89xx/base-files/etc/rc.button/power"

pass=0
fail=0
ok() { pass=$((pass + 1)); printf '  ok   %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$*"; }
assert_eq() {
	if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', want '$3')"; fi
}

# run_handler <uptime_ms> <action> <seen> [press_id] [shared_dir]
# Prints the stub calls, one per line, e.g. "lcd-control toggle", "reboot".
# With shared_dir, state files persist between calls (dedupe tests).
run_handler() {
	local uptime_ms=$1 action=$2 seen=$3 pid=${4:-} shared=${5:-}
	T=${shared:-$(mktemp -d /tmp/powerbtn-test.XXXXXX)}
	mkdir -p "$T/bin" "$T/var/run" "$T/proc" "$T/tmp/sysinfo"
	if [ -z "$shared" ]; then
		rm -f "$T/var/run/powerbtn.dbl" "$T/var/run/powerbtn.seen_id"
	fi
	awk 'BEGIN{printf "%.3f 0.00\n", ARGV[1]/1000}' "$uptime_ms" > "$T/proc/uptime"
	echo "mf601stc-v02" > "$T/tmp/sysinfo/board_name"
	cat > "$T/bin/lcd-control" <<'EOF'
#!/bin/sh
echo "lcd-control $*"
EOF
	cat > "$T/bin/reboot" <<'EOF'
#!/bin/sh
echo "reboot"
EOF
	cat > "$T/bin/poweroff" <<'EOF'
#!/bin/sh
echo "poweroff"
EOF
	cat > "$T/bin/logger" <<'EOF'
#!/bin/sh
echo "logger $*"
EOF
	cat > "$T/bin/sync" <<'EOF'
#!/bin/sh
echo "sync"
EOF
	cat > "$T/bin/uci" <<'EOF'
#!/bin/sh
exit 1
EOF
	chmod +x "$T/bin/"*
	# Rewrite paths into the temp root; drop the LED blink loop body by
	# stubbing blink_led via a marker: simplest is to keep it but give
	# LED a nonexistent dir (already handled by the handler itself).
	sed -e "s|/var/run/powerbtn|${T}/var/run/powerbtn|g" \
	    -e "s|/proc/uptime|${T}/proc/uptime|g" \
	    -e "s|/tmp/sysinfo/board_name|${T}/tmp/sysinfo/board_name|g" \
	    -e "s|/usr/sbin/lcd-control|${T}/bin/lcd-control|g" \
	    -e "s|/usr/sbin/lcd-dashboard|${T}/bin/lcd-dashboard|g" \
	    "$SRC" > "$T/power"
	chmod +x "$T/power"
	# lcd-dashboard stub (shutdown screen paint): never present here.
	cat > "$T/bin/lcd-dashboard" <<'EOF'
#!/bin/sh
echo "lcd-dashboard $*"
EOF
	chmod +x "$T/bin/lcd-dashboard"
	if [ -n "$pid" ]; then
		ACTION="$action" SEEN="$seen" BUTTON=power PRESS_ID="$pid" \
			PATH="$T/bin:$PATH" sh "$T/power" 2>/dev/null | grep -v '^logger'
	else
		ACTION="$action" SEEN="$seen" BUTTON=power \
			PATH="$T/bin:$PATH" sh "$T/power" 2>/dev/null | grep -v '^logger'
	fi
	[ -z "$shared" ] && rm -rf "$T"
}

printf '%s\n' "power-button double-press timing"

# --- duplicate run for the same PRESS_ID: second run does nothing ---
SHARED=$(mktemp -d /tmp/powerbtn-shared.XXXXXX)
first=$(run_handler 10000 released 0 7 "$SHARED")
second=$(run_handler 10001 released 0 7 "$SHARED")
assert_eq "first press toggles" "$(echo "$first" | grep -c 'lcd-control toggle')" "1"
assert_eq "duplicate press id ignored (no toggle)" "$(echo "$second" | grep -c 'lcd-control toggle')" "0"
assert_eq "duplicate press id no reboot" "$(echo "$second" | grep -c '^reboot$')" "0"
rm -rf "$SHARED"

# --- genuine double press within 400 ms: reboots ---
# First press at 10000 ms (recorded via STATE file is lost between
# run_handler calls, so simulate the second run against a seeded STATE).
T2=$(mktemp -d /tmp/powerbtn-test.XXXXXX)
mkdir -p "$T2/var/run" "$T2/proc" "$T2/tmp/sysinfo" "$T2/bin"
awk 'BEGIN{printf "%.3f 0.00\n", 10200/1000}' > "$T2/proc/uptime"
echo "mf601stc-v02" > "$T2/tmp/sysinfo/board_name"
echo 10000 > "$T2/var/run/powerbtn.dbl"
for s in reboot poweroff logger sync uci; do
	printf '#!/bin/sh\necho "%s"\n' "$s" > "$T2/bin/$s"; chmod +x "$T2/bin/$s"
done
printf '#!/bin/sh\necho "lcd-control $*"\n' > "$T2/bin/lcd-control"; chmod +x "$T2/bin/lcd-control"
sed -e "s|/var/run/powerbtn|${T2}/var/run/powerbtn|g" \
    -e "s|/proc/uptime|${T2}/proc/uptime|g" \
    -e "s|/tmp/sysinfo/board_name|${T2}/tmp/sysinfo/board_name|g" \
    -e "s|/usr/sbin/lcd-control|${T2}/bin/lcd-control|g" \
    -e "s|/usr/sbin/lcd-dashboard|${T2}/bin/lcd-dashboard|g" \
    "$SRC" > "$T2/power"
out=$(ACTION=released SEEN=0 BUTTON=power PRESS_ID=8 PATH="$T2/bin:$PATH" sh "$T2/power" 2>/dev/null)
assert_eq "double press within 400 ms reboots" "$(echo "$out" | grep -c '^reboot$')" "1"
rm -rf "$T2"

# --- second press 1.5 s later: toggles, no reboot ---
T3=$(mktemp -d /tmp/powerbtn-test.XXXXXX)
mkdir -p "$T3/var/run" "$T3/proc" "$T3/tmp/sysinfo" "$T3/bin"
awk 'BEGIN{printf "%.3f 0.00\n", 11500/1000}' > "$T3/proc/uptime"
echo "mf601stc-v02" > "$T3/tmp/sysinfo/board_name"
echo 10000 > "$T3/var/run/powerbtn.dbl"
for s in reboot poweroff logger sync uci; do
	printf '#!/bin/sh\necho "%s"\n' "$s" > "$T3/bin/$s"; chmod +x "$T3/bin/$s"
done
printf '#!/bin/sh\necho "lcd-control $*"\n' > "$T3/bin/lcd-control"; chmod +x "$T3/bin/lcd-control"
sed -e "s|/var/run/powerbtn|${T3}/var/run/powerbtn|g" \
    -e "s|/proc/uptime|${T3}/proc/uptime|g" \
    -e "s|/tmp/sysinfo/board_name|${T3}/tmp/sysinfo/board_name|g" \
    -e "s|/usr/sbin/lcd-control|${T3}/bin/lcd-control|g" \
    -e "s|/usr/sbin/lcd-dashboard|${T3}/bin/lcd-dashboard|g" \
    "$SRC" > "$T3/power"
out=$(ACTION=released SEEN=0 BUTTON=power PRESS_ID=9 PATH="$T3/bin:$PATH" sh "$T3/power" 2>/dev/null)
assert_eq "press 1.5 s later toggles" "$(echo "$out" | grep -c 'lcd-control toggle')" "1"
assert_eq "press 1.5 s later does not reboot" "$(echo "$out" | grep -c '^reboot$')" "0"
rm -rf "$T3"

# --- LCD board: double press is disabled by default, opt-in re-enables it ---
for optin in 0 1; do
	T4=$(mktemp -d /tmp/powerbtn-lcd.XXXXXX)
	mkdir -p "$T4/var/run" "$T4/proc" "$T4/tmp/sysinfo" "$T4/bin"
	awk 'BEGIN{printf "%.3f 0.00\n", 10200/1000}' > "$T4/proc/uptime"
	echo "mf601stc-v02" > "$T4/tmp/sysinfo/board_name"
	echo 10000 > "$T4/var/run/powerbtn.dbl"
	[ "$optin" = 1 ] && echo 1 > "$T4/optin"
	cat > "$T4/bin/board-profile" <<'EOF'
#!/bin/sh
[ "$1" = has ] && [ "$2" = lcd ] && exit 0
exit 1
EOF
	cat > "$T4/bin/uci" <<EOF
#!/bin/sh
case "\$*" in
	"-q get lcd-control.general.double_press_reboot")
		[ -f "$T4/optin" ] && echo 1 && exit 0
		exit 1 ;;
esac
exit 1
EOF
	cat > "$T4/bin/lcd-control" <<'EOF'
#!/bin/sh
echo "lcd-control $*"
EOF
	cat > "$T4/bin/lcd-dashboard" <<'EOF'
#!/bin/sh
exit 0
EOF
	chmod +x "$T4/bin/"*
	for c in reboot poweroff sync logger; do
		printf '#!/bin/sh\necho "%s"\n' "$c" > "$T4/bin/$c"
		chmod +x "$T4/bin/$c"
	done
	sed -e "s|/var/run/powerbtn|${T4}/var/run/powerbtn|g" \
	    -e "s|/proc/uptime|${T4}/proc/uptime|g" \
	    -e "s|/tmp/sysinfo/board_name|${T4}/tmp/sysinfo/board_name|g" \
	    -e "s|/usr/sbin/lcd-control|${T4}/bin/lcd-control|g" \
	    -e "s|/usr/sbin/lcd-dashboard|${T4}/bin/lcd-dashboard|g" \
	    "$SRC" > "$T4/power"
	out=$(ACTION=released SEEN=0 BUTTON=power PRESS_ID=10 PATH="$T4/bin:$PATH" sh "$T4/power" 2>/dev/null)
	if [ "$optin" = 0 ]; then
		assert_eq "LCD double press does not reboot by default" "$(echo "$out" | grep -c '^reboot$')" "0"
		assert_eq "LCD double press still toggles display" "$(echo "$out" | grep -c 'lcd-control toggle')" "1"
	else
		assert_eq "LCD double press opt-in reboots" "$(echo "$out" | grep -c '^reboot$')" "1"
	fi
	rm -rf "$T4"
done

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
