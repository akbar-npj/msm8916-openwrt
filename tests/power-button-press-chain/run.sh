#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# End-to-end (hardware-free) reproduction of a single power-button press:
# synthetic evdev bytes -> pwrkey-monitor -> /etc/rc.button/power ->
# lcd-control -> fake backlight sysfs.
#
# Bug under test: a press when the panel is ON must turn it OFF, and a press
# when it is OFF must turn it ON.  The chain can fail when the monitor
# mis-decodes duration/SEEN, or when lcd-control's state file is desynced
# from actual brightness.
#
# Time is virtualised: an `awk` stub counts reads of /proc/uptime and
# answers the first with the press time and every later one with the
# release time, so duration is exact without sleeps.
#
#   bash tests/power-button-press-chain/run.sh

set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
MON_SRC="$ROOT/msm89xx/base-files/sbin/pwrkey-monitor"
HND_SRC="$ROOT/msm89xx/base-files/etc/rc.button/power"
CTL_SRC="$ROOT/msm89xx/base-files/usr/sbin/lcd-control"

pass=0; fail=0
ok() { pass=$((pass + 1)); printf '  ok   %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$*"; }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', want '$3')"; fi; }

# run_presses <dur_ms,...> <initial_brightness> <initial_state>
# Feeds N press/release pairs through the monitor and prints
# "<brightness> <state>" after each press, one line per press.
run_presses() {
	local durs=$1 init_br=$2 init_state=$3
	local T; T=$(mktemp -d /tmp/press-chain.XXXXXX)
	mkdir -p "$T/sys/class/backlight/backlight-lcd" "$T/sys/class/input/input0" \
		"$T/var/run/lcdctl" "$T/proc" "$T/tmp/sysinfo" "$T/bin" "$T/dev/input"
	echo "$init_br" > "$T/sys/class/backlight/backlight-lcd/brightness"
	echo 8 > "$T/sys/class/backlight/backlight-lcd/max_brightness"
	echo "$init_state" > "$T/var/run/lcdctl/state"
	echo 8 > "$T/var/run/lcdctl/level"
	echo "mf601stc-v02" > "$T/tmp/sysinfo/board_name"
	echo "pm8941_pwrkey" > "$T/sys/class/input/input0/name"
	# Virtual clock: press k starts at 10000 + (k-1)*2000 ms, release at
	# press + duration.  The monitor consumes the first two formula calls
	# per press from $T/times; every later call (handler now_ms,
	# lcd-control activity/toggle) gets a monotonic fallback 1 s past the
	# last served time so DBL_WINDOW never fires spuriously.
	python3 - "$T/times" "$durs" <<'PY'
import sys
times = sys.argv[1]; durs = [int(x) for x in sys.argv[2].split(',')]
press = 10000000
with open(times, 'w') as f:
    for d in durs:
        f.write(f"{press}\n{press + d}\n")
        press += 2000
PY
	cat > "$T/bin/awk" <<EOF
#!/usr/bin/env python3
import os, sys
if any('printf' in a for a in sys.argv):
    count_f = '$T/awk_count'
    n = int(open(count_f).read().strip()) if os.path.exists(count_f) else 0
    n += 1
    open(count_f, 'w').write(str(n))
    lines = open('$T/times').read().splitlines()
    if n <= len(lines):
        print(lines[n - 1])
    else:
        print(int(lines[-1]) + 1000)
else:
    os.execv('/usr/bin/awk', ['/usr/bin/awk'] + sys.argv[1:])
EOF
	cat > "$T/bin/logger" <<'EOF'
#!/bin/sh
exit 0
EOF
	# SAFETY: never let a fixture reach a real reboot/poweroff on the host.
	# The handler uses PATH `reboot` and absolute `exec /sbin/poweroff`; both
	# are stubbed, and the handler copy rewrites the absolute path.
	for cmd in reboot poweroff sync; do
		printf '#!/bin/sh\necho "CALL %s" >> "%s/calls.log"\nexit 0\n' \
			"$cmd" "$T" > "$T/bin/$cmd"
		chmod +x "$T/bin/$cmd"
	done
	cat > "$T/bin/uci" <<'EOF'
#!/bin/sh
case "$*" in
	"-q get lcd-control.general.enabled") echo 1 ;;
	"-q get lcd-control.general.timeout") echo 45 ;;
	"-q get lcd-control.general.level") echo 8 ;;
	*) exit 1 ;;
esac
exit 0
EOF
	chmod +x "$T/bin/awk" "$T/bin/logger" "$T/bin/uci"
	sed -e "s|/sys/class|${T}/sys/class|g" \
	    -e "s|/dev/input|${T}/dev/input|g" \
	    -e "s|/var/run|${T}/var/run|g" \
	    -e "s|/proc/uptime|${T}/proc/uptime|g" \
	    -e "s|/tmp/sysinfo/board_name|${T}/tmp/sysinfo/board_name|g" \
	    -e "s|/etc/rc.button/power|${T}/power|g" \
	    -e "s|/usr/sbin/lcd-control|${T}/bin/lcd-control|g" \
	    -e "s|/usr/sbin/lcd-dashboard|${T}/bin/lcd-dashboard|g" \
	    "$MON_SRC" > "$T/pwrkey-monitor"
	chmod +x "$T/pwrkey-monitor"
	sed -e "s|/var/run/powerbtn|${T}/var/run/powerbtn|g" \
	    -e "s|/proc/uptime|${T}/proc/uptime|g" \
	    -e "s|/tmp/sysinfo/board_name|${T}/tmp/sysinfo/board_name|g" \
	    -e "s|/usr/sbin/lcd-control|${T}/bin/lcd-control|g" \
	    -e "s|/usr/sbin/lcd-dashboard|${T}/bin/lcd-dashboard|g" \
	    -e "s|/sbin/poweroff|${T}/bin/poweroff|g" \
	    "$HND_SRC" > "$T/power"
	chmod +x "$T/power"
	printf '#!/bin/sh\nexit 0\n' > "$T/bin/lcd-dashboard"; chmod +x "$T/bin/lcd-dashboard"
	sed -e "s|/sys/class/backlight|${T}/sys/class/backlight|g" \
	    -e "s|/var/run/lcdctl|${T}/var/run/lcdctl|g" \
	    -e "s|/proc/uptime|${T}/proc/uptime|g" \
	    "$CTL_SRC" > "$T/bin/lcd-control"
	chmod +x "$T/bin/lcd-control"
	n=$(echo "$durs" | tr ',' ' ' | wc -w)
	python3 -c "
import struct, sys
def rec(v): return struct.pack('<QQHHi', 10000, 0, 1, 0x74, v)
data = b''.join(rec(1) + rec(0) for _ in range($n))
open(sys.argv[1], 'wb').write(data)
" "$T/dev/input/event0"
	PATH="$T/bin:$PATH" timeout -s KILL 3 "$T/pwrkey-monitor" >/dev/null 2>&1
	echo "$(cat "$T/sys/class/backlight/backlight-lcd/brightness") $(cat "$T/var/run/lcdctl/state")"
	rm -rf "$T"
}

# run_press <duration_ms> <initial_brightness> <initial_state>
# Prints "<brightness> <state>" after the press.
run_press() {
	local dur_ms=$1 init_br=$2 init_state=$3
	local T; T=$(mktemp -d /tmp/press-chain.XXXXXX)
	mkdir -p "$T/sys/class/backlight/backlight-lcd" "$T/sys/class/input/input0" \
		"$T/var/run/lcdctl" "$T/proc" "$T/tmp/sysinfo" "$T/bin" "$T/dev/input"
	echo "$init_br" > "$T/sys/class/backlight/backlight-lcd/brightness"
	echo 8 > "$T/sys/class/backlight/backlight-lcd/max_brightness"
	echo "$init_state" > "$T/var/run/lcdctl/state"
	echo 8 > "$T/var/run/lcdctl/level"
	echo "mf601stc-v02" > "$T/tmp/sysinfo/board_name"
	echo "pm8941_pwrkey" > "$T/sys/class/input/input0/name"
	# awk stub: evaluate the monitor's uptime formula virtually.  First
	# formula call = press time, later calls = release time.  Pass every
	# other awk invocation through to the real awk.
	cat > "$T/bin/awk" <<EOF
#!/bin/sh
n=\$(cat "$T/awk_count" 2>/dev/null || echo 0)
n=\$((n + 1)); echo "\$n" > "$T/awk_count"
case "\$*" in
	*printf*) if [ "\$n" -eq 1 ]; then echo 10000000; else echo $((10000000 + dur_ms)); fi ;;
	*) exec /usr/bin/awk "\$@" ;;
esac
EOF
	cat > "$T/bin/logger" <<'EOF'
#!/bin/sh
exit 0
EOF
	# SAFETY: stub every host-dangerous command the handler can reach
	# (PATH `reboot` and absolute `exec /sbin/poweroff`); log calls only.
	for cmd in reboot poweroff sync; do
		printf '#!/bin/sh\necho "CALL %s" >> "%s/calls.log"\nexit 0\n' \
			"$cmd" "$T" > "$T/bin/$cmd"
		chmod +x "$T/bin/$cmd"
	done
	cat > "$T/bin/uci" <<'EOF'
#!/bin/sh
case "$*" in
	"-q get lcd-control.general.enabled") echo 1 ;;
	"-q get lcd-control.general.timeout") echo 45 ;;
	"-q get lcd-control.general.level") echo 8 ;;
	*) exit 1 ;;
esac
exit 0
EOF
	chmod +x "$T/bin/awk" "$T/bin/logger" "$T/bin/uci"

	# Rewrite absolute paths into the temp root.
	sed -e "s|/sys/class|${T}/sys/class|g" \
	    -e "s|/dev/input|${T}/dev/input|g" \
	    -e "s|/var/run|${T}/var/run|g" \
	    -e "s|/proc/uptime|${T}/proc/uptime|g" \
	    -e "s|/tmp/sysinfo/board_name|${T}/tmp/sysinfo/board_name|g" \
	    -e "s|/etc/rc.button/power|${T}/power|g" \
	    -e "s|/usr/sbin/lcd-control|${T}/bin/lcd-control|g" \
	    -e "s|/usr/sbin/lcd-dashboard|${T}/bin/lcd-dashboard|g" \
	    "$MON_SRC" > "$T/pwrkey-monitor"
	chmod +x "$T/pwrkey-monitor"
	sed -e "s|/var/run/powerbtn|${T}/var/run/powerbtn|g" \
	    -e "s|/proc/uptime|${T}/proc/uptime|g" \
	    -e "s|/tmp/sysinfo/board_name|${T}/tmp/sysinfo/board_name|g" \
	    -e "s|/usr/sbin/lcd-control|${T}/bin/lcd-control|g" \
	    -e "s|/usr/sbin/lcd-dashboard|${T}/bin/lcd-dashboard|g" \
	    -e "s|/sbin/poweroff|${T}/bin/poweroff|g" \
	    "$HND_SRC" > "$T/power"
	chmod +x "$T/power"
	printf '#!/bin/sh\nexit 0\n' > "$T/bin/lcd-dashboard"; chmod +x "$T/bin/lcd-dashboard"
	sed -e "s|/sys/class/backlight|${T}/sys/class/backlight|g" \
	    -e "s|/var/run/lcdctl|${T}/var/run/lcdctl|g" \
	    -e "s|/proc/uptime|${T}/proc/uptime|g" \
	    "$CTL_SRC" > "$T/bin/lcd-control"
	chmod +x "$T/bin/lcd-control"

	# Synthetic evdev: one press (value 1) + one release (value 0), 32-byte
	# records: 16-byte timeval + type(2) code(2) value(4).
	python3 -c "
import struct, sys
def rec(v): return struct.pack('<QQHHi', 10000, 0, 1, 0x74, v)
open(sys.argv[1], 'wb').write(rec(1) + rec(0))
" "$T/dev/input/event0"

	# SIGKILL: the monitor's TERM trap only removes the lock, it does not
	# exit, so a plain timeout would spin on the EOF loop.
	PATH="$T/bin:$PATH" timeout -s KILL 3 "$T/pwrkey-monitor" >/dev/null 2>&1
	echo "$(cat "$T/sys/class/backlight/backlight-lcd/brightness") $(cat "$T/var/run/lcdctl/state")"
	rm -rf "$T"
}

printf '%s\n' "power-button press chain (monitor -> handler -> lcd-control)"

out=$(run_press 200 8 on)
assert_eq "tap with panel ON blanks it" "$out" "0 off"

out=$(run_press 200 0 off)
assert_eq "tap with panel OFF lights it" "$out" "8 on"

out=$(run_press 1000 8 on)
assert_eq "1s hold with panel ON blanks it" "$out" "0 off"

# --- two sequential presses (2 s apart) from ON: ON -> OFF -> ON ---
out=$(run_presses "200,200" 8 on)
assert_eq "second press 2s later lights again" "$out" "8 on"

# --- two sequential presses from OFF: OFF -> ON -> OFF ---
out=$(run_presses "200,200" 0 off)
assert_eq "second press 2s later blanks again" "$out" "0 off"

# --- desynced state: panel physically lit (br=8) but state file says off ---
# A swallowed brightness write (or a killed blank mid-write) leaves this
# behind; the next press must blank, not light again.
out=$(run_press 200 8 off)
assert_eq "tap with desynced state=off but lit panel blanks it" "$out" "0 off"

# --- desynced state: panel dark (br=0) but state file says on ---
out=$(run_press 200 0 on)
assert_eq "tap with desynced state=on but dark panel lights it" "$out" "8 on"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
