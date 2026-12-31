#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Hardware-free tests for usb-host-fallback: the one-shot boot policy that
# switches the USB OTG role to host when no host attaches during boot.
#
# The service is driven against a fake sysfs/configfs tree, a fake
# usb-gadget-probe, and stubbed uci/logger/sleep, so no root or USB hardware is
# needed.
#
#   bash tests/usb-host-fallback/run.sh [--self-check]

set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SRC="${USB_HOST_FALLBACK_SRC:-$ROOT/packages/uci-usb-gadget/files/usb-host-fallback}"
INIT="$ROOT/packages/uci-usb-gadget/files/usb-host-fallback.init"
SELF_CHECK=0
[ "${1:-}" = "--self-check" ] && SELF_CHECK=1

pass=0
fail=0
ok() { pass=$((pass + 1)); printf '  ok   %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$*"; }
assert_eq() {
	if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', want '$3')"; fi
}
assert_contains() {
	if grep -qF -- "$3" "$2" 2>/dev/null; then ok "$1"; else bad "$1 (no '$3' in $(basename "$2"))"; fi
}
assert_lacks() {
	if grep -qF -- "$3" "$2" 2>/dev/null; then bad "$1 (found '$3')"; else ok "$1"; fi
}
assert_file() {
	if [ -e "$2" ]; then ok "$1"; else bad "$1 (missing $(basename "$2"))"; fi
}

fixture() {
	local src="$1"

	[ -n "${T:-}" ] && rm -rf "$T"
	T=$(mktemp -d /tmp/usbhost.XXXXXX)
	mkdir -p "$T/bin" "$T/sys/class/udc/ci_hdrc.0" \
		"$T/sys/class/usb_role/ci_hdrc.0-role-switch" \
		"$T/cfg/usb_gadget/g1" "$T/run"

	: > "$T/uci.db"
	: > "$T/probe.log"
	: > "$T/log"

	printf 'usbgadget.usb.gadget_name=g1\n' >> "$T/uci.db"
	printf 'usbgadget.usb.host_fallback_timeout=1\n' >> "$T/uci.db"
	printf 'ci_hdrc.0\n' > "$T/cfg/usb_gadget/g1/UDC"
	printf 'not attached\n' > "$T/sys/class/udc/ci_hdrc.0/state"
	printf 'device\n' > "$T/sys/class/usb_role/ci_hdrc.0-role-switch/role"
	: > "$T/probe_running"

	cat > "$T/bin/uci" <<'UCI'
#!/bin/sh
[ "${1:-}" = "-q" ] && shift
[ "${1:-}" = "get" ] || exit 1
awk -F= -v k="$2" '$1 == k { sub(/^[^=]*=/, ""); print; found = 1; exit }
	END { exit !found }' "$TEST_T/uci.db"
UCI
	chmod +x "$T/bin/uci"

	cat > "$T/bin/logger" <<'LOG'
#!/bin/sh
printf '%s\n' "$*" >> "$TEST_T/log"
exit 0
LOG
	chmod +x "$T/bin/logger"

	cat > "$T/bin/probe" <<'PROBE'
#!/bin/sh
case "${1:-}" in
	running) [ -f "$TEST_T/probe_running" ] || exit 1 ;;
	stop)
		echo "stop" >> "$TEST_T/probe.log"
		[ "${PROBE_STOP_FAIL:-0}" = 0 ] || exit 1
		rm -f "$TEST_T/probe_running"
		;;
	start)
		echo "start" >> "$TEST_T/probe.log"
		: > "$TEST_T/probe_running"
		;;
	*) exit 1 ;;
esac
exit 0
PROBE
	chmod +x "$T/bin/probe"

	printf '#!/bin/sh\nexit 0\n' > "$T/bin/sleep"
	chmod +x "$T/bin/sleep"

	cp "$src" "$T/usb-host-fallback"
	chmod +x "$T/usb-host-fallback"
}

run_case() {
	PATH="$T/bin:$PATH" TEST_T="$T" \
	USB_HOST_FALLBACK_SYSFS="$T/sys" \
	USB_HOST_FALLBACK_CONFIGFS="$T/cfg" \
	USB_HOST_FALLBACK_PROBE="$T/bin/probe" \
	USB_HOST_FALLBACK_MARKER="$T/run/done" \
	USB_HOST_FALLBACK_SWITCH_WAIT=2 \
	sh "$T/usb-host-fallback" > "$T/out" 2> "$T/err"
	rc=$?
}

udc_val() { cat "$T/cfg/usb_gadget/g1/UDC" 2>/dev/null | tr -d '\n'; }
role_val() { cat "$T/sys/class/usb_role/ci_hdrc.0-role-switch/role" 2>/dev/null | tr -d '\n'; }
set_state() { printf '%s\n' "$1" > "$T/sys/class/udc/ci_hdrc.0/state"; }
set_uci() {
	awk -F= -v k="$1" -v v="$2" '$1 != k' "$T/uci.db" > "$T/uci.db.new"
	printf '%s=%s\n' "$1" "$2" >> "$T/uci.db.new"
	mv "$T/uci.db.new" "$T/uci.db"
}

suite() {
	local script=$1
	fixture "$script"

	# --- init/package gating requirements ------------------------------
	assert_contains "init script gates on usb_host_fallback board feature" "$INIT" "board-profile has usb_host_fallback"
	assert_contains "init script gates on the opt-in UCI option" "$INIT" "usbgadget.usb.host_fallback"
	assert_contains "shipped config defaults the fallback off" "$ROOT/packages/uci-usb-gadget/files/usbgadget.config" "option host_fallback '0'"
	assert_contains "shipped config ships the 30 s timeout" "$ROOT/packages/uci-usb-gadget/files/usbgadget.config" "option host_fallback_timeout '30'"

	# --- a host in any enumerated state keeps gadget mode --------------
	for state in configured powered attached; do
		fixture "$script"
		set_state "$state"
		run_case
		assert_eq "$state host keeps gadget: exit 0" "$rc" 0
		assert_eq "$state host leaves UDC bound" "$(udc_val)" "ci_hdrc.0"
		assert_eq "$state host leaves role device" "$(role_val)" "device"
		assert_lacks "$state host never stops the probe" "$T/probe.log" "stop"
		assert_contains "$state host is logged" "$T/log" "keeping gadget mode"
	done

	# --- serial-only / slow host (no Ethernet carrier, state not not-attached)
	fixture "$script"
	printf 'configured\n' > "$T/sys/class/udc/ci_hdrc.0/state"
	printf '0\n' > "$T/carrier"
	run_case
	assert_eq "serial-only configured host keeps gadget" "$(udc_val)" "ci_hdrc.0"
	assert_eq "serial-only configured host keeps device role" "$(role_val)" "device"
	assert_lacks "serial-only host does not stop the probe" "$T/probe.log" "stop"

	# --- no host: switch after timeout, leaving probe stopped ----------
	fixture "$script"
	set_uci usbgadget.usb.host_fallback_timeout 2
	run_case
	assert_eq "no-host timeout exits 0" "$rc" 0
	assert_eq "no-host unbinds the gadget" "$(udc_val)" ""
	assert_eq "no-host writes host role" "$(role_val)" "host"
	assert_contains "no-host stops the probe" "$T/probe.log" "stop"
	assert_lacks "no-host leaves probe stopped" "$T/probe.log" "start"
	assert_contains "no-host uses the configured timeout" "$T/log" "in 2s"

	# --- probe not running: still safe to switch -----------------------
	fixture "$script"
	rm -f "$T/probe_running"
	run_case
	assert_eq "no probe still switches to host" "$(role_val)" "host"
	assert_lacks "no probe is not stopped" "$T/probe.log" "stop"

	# --- host appears during the timeout window ------------------------
	fixture "$script"
	set_uci usbgadget.usb.host_fallback_timeout 10
	cat > "$T/bin/sleep" <<'SLP'
#!/bin/sh
if [ ! -f "$TEST_T/slept" ]; then
	printf 'powered\n' > "$TEST_T/sys/class/udc/ci_hdrc.0/state"
	: > "$TEST_T/slept"
fi
exit 0
SLP
	chmod +x "$T/bin/sleep"
	run_case
	assert_eq "host arriving during wait keeps gadget bound" "$(udc_val)" "ci_hdrc.0"
	assert_eq "host arriving during wait keeps device role" "$(role_val)" "device"
	assert_lacks "host arriving during wait does not stop probe" "$T/probe.log" "stop"

	# --- probe stop failure aborts the switch --------------------------
	fixture "$script"
	PROBE_STOP_FAIL=1 run_case
	assert_eq "probe stop failure returns failure" "$rc" 1
	assert_eq "probe stop failure leaves gadget bound" "$(udc_val)" "ci_hdrc.0"
	assert_eq "probe stop failure leaves device role" "$(role_val)" "device"
	assert_lacks "probe stop failure does not unbind" "$T/log" "switched to host"

	# --- unbind failure aborts and restores probe ----------------------
	fixture "$script"
	chmod 444 "$T/cfg/usb_gadget/g1/UDC"
	run_case
	assert_eq "unbind failure returns failure" "$rc" 1
	assert_eq "unbind failure leaves role device" "$(role_val)" "device"
	assert_contains "unbind failure restarts probe" "$T/probe.log" "start"
	assert_contains "unbind failure is logged" "$T/log" "could not unbind"

	# --- role-switch failure rolls back and restarts probe -------------
	fixture "$script"
	chmod 444 "$T/sys/class/usb_role/ci_hdrc.0-role-switch/role"
	run_case
	assert_eq "role failure returns failure" "$rc" 1
	assert_eq "role failure rebinds gadget" "$(udc_val)" "ci_hdrc.0"
	assert_contains "role failure restarts probe" "$T/probe.log" "start"
	assert_contains "role failure is logged" "$T/log" "rebound the gadget"

	# --- already host / missing role / unbound gadget leave things alone
	fixture "$script"
	printf 'host\n' > "$T/sys/class/usb_role/ci_hdrc.0-role-switch/role"
	run_case
	assert_eq "already-host leaves role host" "$(role_val)" "host"
	assert_eq "already-host leaves gadget bound" "$(udc_val)" "ci_hdrc.0"

	fixture "$script"
	rm -rf "$T/sys/class/usb_role/ci_hdrc.0-role-switch"
	run_case
	assert_eq "missing role switch leaves gadget bound" "$(udc_val)" "ci_hdrc.0"
	assert_contains "missing role switch is logged" "$T/log" "no USB role switch"

	fixture "$script"
	: > "$T/cfg/usb_gadget/g1/UDC"
	run_case
	assert_eq "unbound gadget stays unbound" "$(udc_val)" ""
	assert_contains "unbound gadget is logged" "$T/log" "not bound"

	# --- one-shot per boot: the marker stops a second decision ---------
	fixture "$script"
	run_case
	assert_eq "first run switches to host" "$(role_val)" "host"
	printf 'device\n' > "$T/sys/class/usb_role/ci_hdrc.0-role-switch/role"
	: > "$T/log"
	: > "$T/probe.log"
	run_case
	assert_eq "second run leaves role untouched" "$(role_val)" "device"
	assert_file "second run leaves the one-shot marker" "$T/run/done"
	assert_eq "second run logs nothing" "$(wc -l < "$T/log" | tr -d ' ')" 0

	# --- custom gadget name is discovered from uci ---------------------
	fixture "$script"
	set_uci usbgadget.usb.gadget_name g2
	mkdir -p "$T/cfg/usb_gadget/g2"
	printf 'ci_hdrc.0\n' > "$T/cfg/usb_gadget/g2/UDC"
	run_case
	assert_eq "custom gadget name is unbound" "$(cat "$T/cfg/usb_gadget/g2/UDC" 2>/dev/null | tr -d '\n')" ""
	assert_eq "custom gadget name switches role" "$(role_val)" "host"
}

printf '== usb-host-fallback ==\n'
suite "$SRC"
rm -rf "$T"

if [ "$fail" -ne 0 ]; then
	printf '\n%d passed, %d failed\n' "$pass" "$fail"
	exit 1
fi

if [ "$SELF_CHECK" -eq 1 ]; then
	printf '\n== self-check (mutants must be caught) ==\n'
	mutant() {
		local name=$1 expr=$2 file
		file=$(mktemp /tmp/usbhost-mutant.XXXXXX)
		sed "$expr" "$SRC" > "$file"
		if [ "$(grep -c . "$file")" -lt 50 ]; then
			bad "$name (sed produced an empty script)"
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
	chmod +x /tmp/usbhost-mutant.* 2>/dev/null

	mutant "UDC state ignored, always switch" 's/\[ "\$state" != "not attached" \]/false/'
	mutant "probe never stopped" 's/if ! "\$PROBE" stop >\/dev\/null 2>&1; then/if false; then/'
	mutant "role failure does not rebind gadget" 's/if printf .%s\\n. "\$udc" > "\$gadget\/UDC" 2>\/dev\/null; then/if false; then/'
	mutant "one-shot marker ignored" 's/if ! mkdir "\$MARKER" 2>\/dev\/null; then/if false; then/'
	mutant "host arrival during wait ignored" 's/if host_present "\$udc"; then/if false; then/'
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
