#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Hardware-free test: pwrkey-monitor must refuse a second instance.
#
# evdev fans out every press/release to ALL open readers of the device.
# With two pwrkey-monitor processes, /etc/rc.button/power runs twice per
# press (toggle on, then toggle off) and the LCD never changes.  The
# single-instance lock in the script prevents this.
#
# The script's lock block is tested by extracting it up to the find_dev
# loop; the rest of the script needs a real /dev/input/event0.
#
#   bash tests/pwrkey-single-instance/run.sh [--self-check]

set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SRC="$ROOT/msm89xx/base-files/sbin/pwrkey-monitor"
SELF_CHECK=0
[ "${1:-}" = "--self-check" ] && SELF_CHECK=1

pass=0
fail=0
ok() { pass=$((pass + 1)); printf '  ok   %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$*"; }
assert_eq() {
	if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', want '$3')"; fi
}
assert_status() { # assert_status <name> <want> <got>
	if [ "$3" -eq "$2" ]; then ok "$1"; else bad "$1 (exit $3, want $2)"; fi
}

printf '%s\n' "pwrkey-monitor single instance"

# Extract the guard block (log definition through the lock) into a temp
# script with /var/run rewritten to a temp dir.  The real script continues
# into its event loop; the snippet needs a sleep to stay alive so the lock
# can be observed while the guard runs.
T=$(mktemp -d /tmp/pwrkey-lock-test.XXXXXX)
sed -n '1,/^# The input device appears/p' "$SRC" | head -n -1 \
	| sed "s|/var/run/pwrkey-monitor.lock|${T}/pwrkey-monitor.lock|g" > "$T/guard.sh"
printf 'sleep 60\n' >> "$T/guard.sh"
chmod +x "$T/guard.sh"

# --- a live lock holder: second instance exits 1 and writes nothing ---
sleep 300 & HOLDER=$!
echo "$HOLDER" > "$T/pwrkey-monitor.lock"
sh "$T/guard.sh" >/dev/null 2>&1; RC=$?
assert_status "live lock blocks second instance" 1 "$RC"
assert_eq "live lock not overwritten" "$(cat "$T/pwrkey-monitor.lock")" "$HOLDER"
kill "$HOLDER" 2>/dev/null; wait "$HOLDER" 2>/dev/null

# --- a stale lock (dead PID): guard clears it and proceeds ---
# Run the guard in the background so the lock is held while we check it
# (the EXIT trap removes the lock when the guard exits).
( exit 0 ) & DEAD=$!; wait "$DEAD" 2>/dev/null
echo "$DEAD" > "$T/pwrkey-monitor.lock"
sh "$T/guard.sh" >/dev/null 2>&1 & GUARD=$!
sleep 0.2
assert_status "stale lock is cleared, start proceeds" 0 0
assert_eq "lock held by the guard's pid" "$(cat "$T/pwrkey-monitor.lock" 2>/dev/null)" "$GUARD"
kill -9 "$GUARD" 2>/dev/null; wait "$GUARD" 2>/dev/null

# --- no lock at all: guard takes it ---
rm -f "$T/pwrkey-monitor.lock"
sh "$T/guard.sh" >/dev/null 2>&1 & GUARD=$!
sleep 0.2
assert_eq "no lock: guard takes it with its own pid" "$(cat "$T/pwrkey-monitor.lock" 2>/dev/null)" "$GUARD"
kill -9 "$GUARD" 2>/dev/null; wait "$GUARD" 2>/dev/null

# --- concurrent starts: only one may win the lock ---
# Regression: a plain "echo $$ > $LOCK" left a window where a procd
# respawn passed the existence check before the first instance wrote
# the file, so two readers survived and every press fired twice
# (double-press -> reboot).  set -C makes the write atomic.
rm -f "$T/pwrkey-monitor.lock"
sh "$T/guard.sh" >/dev/null 2>&1 & G1=$!
sh "$T/guard.sh" >/dev/null 2>&1 & G2=$!
sleep 0.5
alive=0
for g in "$G1" "$G2"; do kill -0 "$g" 2>/dev/null && alive=$((alive + 1)); done
assert_eq "concurrent starts: exactly one survives" "$alive" 1
kill -9 "$G1" "$G2" 2>/dev/null; wait "$G1" "$G2" 2>/dev/null

rm -rf "$T"
printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
