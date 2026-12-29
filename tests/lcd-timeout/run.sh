#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Hardware-free test: mf601stc-v02 LCD idle timeout.
#
# The dashboard unit must blank its LCD after 45 s idle (the feat value),
# not stay lit forever (86400).  The setting is a uci-defaults script that
# only runs on a fresh flash, so it is tested by running a copy against a
# stubbed `uci` and a fake board_name, then checking the value it writes.
#
#   bash tests/lcd-timeout/run.sh [--self-check]

set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SRC="$ROOT/msm89xx/base-files/etc/uci-defaults/95-lcd-control-mf601stc-v02"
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

# Run the uci-defaults script in a temp root with a stubbed uci.
#   run_case <board_name> <lcd-control-present:0|1> <out-file>
run_case() {
	T=$(mktemp -d /tmp/lcd-timeout-test.XXXXXX)
	mkdir -p "$T/tmp/sysinfo" "$T/etc/init.d" "$T/bin"
	printf '%s' "$1" > "$T/tmp/sysinfo/board_name"
	if [ "$2" = "1" ]; then
		touch "$T/etc/init.d/lcd-control" "$T/etc/init.d/lcd-dashboard"
		chmod +x "$T/etc/init.d/lcd-control" "$T/etc/init.d/lcd-dashboard"
	fi
	cat > "$T/bin/uci" <<'EOF'
#!/bin/sh
# Stub uci: record `set` commands; commit is a no-op.
echo "$*" >> "$UCI_LOG"
exit 0
EOF
	chmod +x "$T/bin/uci"
	cat > "$T/bin/board-profile" <<-EOF
	#!/bin/sh
	BOARD_PROFILE_DB="$ROOT/msm89xx/base-files/usr/share/board-profiles.sh" \\
	BOARD_NAME_FILE="$T/tmp/sysinfo/board_name" \\
	BOARD_COMPAT_FILE="$T/device-tree-compatible" \\
	exec sh "$ROOT/msm89xx/base-files/usr/bin/board-profile" "\$@"
	EOF
	chmod +x "$T/bin/board-profile"
	export UCI_LOG="$T/uci.log" PATH="$T/bin:$PATH"
	# Point the script's absolute paths at the temp root.
	sed -e "s|/tmp/sysinfo|${T}/tmp/sysinfo|g" \
	    -e "s|/etc/init.d|${T}/etc/init.d|g" \
	    "$SRC" > "$T/95-lcd-control-mf601stc-v02"
	sh "$T/95-lcd-control-mf601stc-v02"
	RC=$?
	if [ -f "$T/uci.log" ]; then cp "$T/uci.log" "$3"; else : > "$3"; fi
	rm -rf "$T"
	return $RC
}

printf '%s\n' "mf601stc-v02 LCD timeout"

# --- right board, lcd-control present: must set timeout='45' and commit ---
OUT=$(mktemp /tmp/lcd-timeout-out.XXXXXX)
run_case "mf601stc-v02,generic" 1 "$OUT"; RC=$?
assert_status "right board exits 0" 0 "$RC"
# The shell strips quotes before uci sees them, so the stub logs timeout=45.
assert_eq "timeout is 45 s" "$(grep -c '^set lcd-control.general.timeout=45$' "$OUT" || true)" "1"
assert_eq "uci commit runs" "$(grep -c '^commit lcd-control$' "$OUT" || true)" "1"
assert_eq "MF601 dashboard defaults to four-row status layout" "$(grep -c '^set lcd-dashboard.main.layout=status$' "$OUT" || true)" "1"
assert_eq "MF601 row 2 starts with DATA" "$(grep -c '^set lcd-dashboard.main.tile1=traffic$' "$OUT" || true)" "1"
assert_eq "MF601 row 2 second is WIFI" "$(grep -c '^set lcd-dashboard.main.tile2=wifi$' "$OUT" || true)" "1"
assert_eq "MF601 row 2 third is BATTERY" "$(grep -c '^set lcd-dashboard.main.tile3=battery$' "$OUT" || true)" "1"
assert_eq "MF601 row 2 fourth is hottest TEMP" "$(grep -c '^set lcd-dashboard.main.tile4=cpu_temp$' "$OUT" || true)" "1"
assert_eq "MF601 no longer puts SIM in row 2" "$(grep -c '^set lcd-dashboard.main.tile[1-4]=sim$' "$OUT" || true)" "0"
assert_eq "dashboard uci commit runs" "$(grep -c '^commit lcd-dashboard$' "$OUT" || true)" "1"
assert_eq "no 86400 (stay-lit) value" "$(grep -c "86400" "$OUT" || true)" "0"
rm -f "$OUT"

# --- wrong board: must not touch uci at all ---
OUT=$(mktemp /tmp/lcd-timeout-out.XXXXXX)
run_case "hmuf02v5,250605v0s" 1 "$OUT"; RC=$?
assert_status "wrong board exits 0" 0 "$RC"
assert_eq "wrong board writes nothing" "$(wc -l < "$OUT" | tr -d ' ')" "0"
rm -f "$OUT"

# --- right board but no lcd-control: must exit 0, write nothing ---
OUT=$(mktemp /tmp/lcd-timeout-out.XXXXXX)
run_case "mf601stc-v02,generic" 0 "$OUT"; RC=$?
assert_status "no lcd-control exits 0" 0 "$RC"
assert_eq "no lcd-control writes nothing" "$(wc -l < "$OUT" | tr -d ' ')" "0"
rm -f "$OUT"

# --- boundary: timeout value is a positive integer (not 0, not negative) ---
BP="$ROOT/msm89xx/base-files/usr/bin/board-profile"
BDB="$ROOT/msm89xx/base-files/usr/share/board-profiles.sh"
TMPB=$(mktemp /tmp/lcd-timeout-board.XXXXXX)
printf 'mf601stc-v02,generic\n' > "$TMPB"
timeout_val=$(BOARD_PROFILE_DB="$BDB" BOARD_NAME_FILE="$TMPB" \
	BOARD_COMPAT_FILE=/nonexistent sh "$BP" get lcd_timeout 2>/dev/null)
rm -f "$TMPB"
case "$timeout_val" in
	''|*[!0-9]*|0) bad "timeout is a positive integer (got '$timeout_val')" ;;
	*) ok "timeout is a positive integer ($timeout_val)" ;;
esac

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
