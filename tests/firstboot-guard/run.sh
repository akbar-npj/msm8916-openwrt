#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Hardware-free tests for msm89xx/base-files/etc/uci-defaults/99-msm89xx-firstboot.
#
# default_postinst() re-runs every uci-defaults script named in a package's file
# list, ignoring the overlay whiteouts that normally mark them consumed.  An apk
# upgrade of base-files therefore runs firstboot again on a configured device.
# The suite asserts that:
#   - a fresh config still gets the project defaults (LAN 192.168.8.1, board
#     hostname, modem section, USB gadget, firewall lists);
#   - re-running on a configured device (LAN 192.168.9.1, hostname
#     hbl-mifib-v12, airtelgprs.com APN, custom USB gadget) changes nothing;
#   - list entries are not duplicated on a second run;
#   - missing settings on a partially configured device are still seeded.
#
# All absolute paths in the script are rewritten into a temp root and uci is
# stubbed through PATH.  No root, no device, no OpenWrt.
#
# --self-check applies mutants and requires each one to be caught.
set -uo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
SRC="$ROOT/msm89xx/base-files/etc/uci-defaults/99-msm89xx-firstboot"
SELF_CHECK=0
[ "${1:-}" = "--self-check" ] && SELF_CHECK=1

pass=0
fail=0
ok() { pass=$((pass + 1)); printf '  ok   %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$*"; }
assert_eq() {
	if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', want '$3')"; fi
}
assert_status() {
	if [ "$3" -eq "$2" ]; then ok "$1"; else bad "$1 (exit $3, want $2)"; fi
}

# --------------------------------------------------------------------------
# Fixture
# --------------------------------------------------------------------------

fixture() {
	local src="${1:-$SRC}"
	[ -n "${T:-}" ] && rm -rf "$T"
	T=$(mktemp -d /tmp/firstboot.XXXXXX)
	mkdir -p "$T/bin" "$T/etc" "$T/tmp/sysinfo" "$T/usr/sbin" "$T/etc/init.d"
	: > "$T/uci.db"
	: > "$T/uci.lists"
	: > "$T/log"
	printf 'hmuf02v5,250605v0s\n' > "$T/tmp/sysinfo/board_name"
	printf '{\n\t"device": "eth0"\n}\n' > "$T/etc/board.json"

	cat > "$T/bin/uci" <<-'EOF'
	#!/bin/sh
	[ "${1:-}" = "-q" ] && shift
	cmd="${1:-}"; shift || true
	db="$TEST_T/uci.db"
	lists="$TEST_T/uci.lists"
	unquote() {
		v="${1#\'}"
		v="${v%\'}"
		printf '%s' "$v"
	}
	setkey() {
		k="${1%%=*}"; v=$(unquote "${1#*=}")
		awk -F= -v k="$k" '$1 != k' "$db" > "$db.new" 2>/dev/null || true
		printf '%s=%s\n' "$k" "$v" >> "$db.new"
		mv -f "$db.new" "$db"
	}
	case "$cmd" in
	get)
		awk -F= -v k="$1" '$1 == k { sub(/^[^=]*=/, ""); print; found = 1; exit }
			END { exit !found }' "$db"
		;;
	set)
		setkey "$1"
		;;
	add_list)
		k="${1%%=*}"; v=$(unquote "${1#*=}")
		printf '%s=%s\n' "$k" "$v" >> "$lists"
		;;
	del_list)
		k="${1%%=*}"; v=$(unquote "${1#*=}")
		awk -F= -v k="$k" -v v="$v" '!($1 == k && $2 == v)' "$lists" \
			> "$lists.new" 2>/dev/null || true
		mv -f "$lists.new" "$lists"
		;;
	batch)
		while IFS= read -r line; do
			case "$line" in
			set\ *) setkey "${line#set }" ;;
			esac
		done
		;;
	commit)
		: ;;
	esac
	exit 0
	EOF
	chmod +x "$T/bin/uci"

	printf '%s\n' '#!/bin/sh' \
		"BOARD_PROFILE_DB=\"$ROOT/msm89xx/base-files/usr/share/board-profiles.sh\" \\" \
		"BOARD_NAME_FILE=\"$T/tmp/sysinfo/board_name\" \\" \
		"BOARD_COMPAT_FILE=\"$T/tmp/device-tree-compatible\" \\" \
		"exec sh \"$ROOT/msm89xx/base-files/usr/bin/board-profile\" \"\$@\"" \
		> "$T/bin/board-profile"
	chmod +x "$T/bin/board-profile"

	cat > "$T/usr/sbin/wifi-defaults" <<-'EOF'
	#!/bin/sh
	printf 'wifi-defaults\n' >> "$TEST_T/log"
	exit 0
	EOF
	chmod +x "$T/usr/sbin/wifi-defaults"

	cat > "$T/etc/init.d/umount-overlay" <<-'EOF'
	#!/bin/sh
	printf 'umount-overlay %s\n' "$*" >> "$TEST_T/log"
	exit 0
	EOF
	chmod +x "$T/etc/init.d/umount-overlay"

	cp "$src" "$T/firstboot"
	sed -i \
		-e "s#/etc/#$T/etc/#g" \
		-e "s#/tmp/sysinfo/#$T/tmp/sysinfo/#g" \
		-e "s#/usr/sbin/wifi-defaults#$T/usr/sbin/wifi-defaults#g" \
		"$T/firstboot"
	export TEST_T="$T"
	export PATH="$T/bin:$PATH"
}

run() {
	sh "$T/firstboot" >> "$T/log" 2>&1
}
val() { uci -q get "$1"; }
count_list() { grep -cFx "$1" "$T/uci.lists" 2>/dev/null || true; }

# --------------------------------------------------------------------------
# Suites
# --------------------------------------------------------------------------

suite() {
	local script="$1"

	# --- fresh config (config_generate defaults) -------------------------
	fixture "$script"
	printf 'network.lan.ipaddr=192.168.1.1\n' >> "$T/uci.db"
	printf 'network.lan.netmask=255.255.255.0\n' >> "$T/uci.db"
	printf 'system.@system[0].hostname=OpenWrt\n' >> "$T/uci.db"
	run
	assert_status "fresh run succeeds" 0 $?
	assert_eq "fresh LAN address becomes 192.168.8.1" "$(val network.lan.ipaddr)" "192.168.8.1"
	assert_eq "fresh hostname becomes board name" "$(val system.@system[0].hostname)" "hmuf02v5"
	assert_eq "fresh modem section seeded" "$(val network.modem.proto)" "modemmanager"
	assert_eq "fresh modem APN seeded" "$(val network.modem.apn)" "jionet"
	assert_eq "fresh usbgadget section seeded" "$(val usbgadget.usb)" "device"
	assert_eq "firewall modem network listed once" \
		"$(count_list 'firewall.@zone[1].network=modem')" 1
	assert_eq "firewall phy0-sta0 device listed once" \
		"$(count_list 'firewall.@zone[1].device=phy0-sta0')" 1
	assert_eq "usb0 added to bridge once" \
		"$(count_list 'network.@device[0].ports=usb0')" 1
	grep -qF 'wifi-defaults' "$T/log" && ok "wifi-defaults invoked" || bad "wifi-defaults not invoked"
	grep -qF '"device": "br-lan"' "$T/etc/board.json" && ok "board.json eth0 rewritten" \
		|| bad "board.json eth0 not rewritten"
	test -f "$T/etc/apk/keys/akbar-npj-v25.12.7.pem" && ok "feed key written" \
		|| bad "feed key missing"

	# --- second run on the fresh config is a no-op ------------------------
	run
	assert_status "second run succeeds" 0 $?
	assert_eq "second run keeps LAN address" "$(val network.lan.ipaddr)" "192.168.8.1"
	assert_eq "second run keeps hostname" "$(val system.@system[0].hostname)" "hmuf02v5"
	assert_eq "second run does not duplicate firewall network" \
		"$(count_list 'firewall.@zone[1].network=modem')" 1
	assert_eq "second run does not duplicate firewall device" \
		"$(count_list 'firewall.@zone[1].device=phy0-sta0')" 1
	assert_eq "second run does not duplicate usb0" \
		"$(count_list 'network.@device[0].ports=usb0')" 1

	# --- configured device, as seen when base-files is upgraded ----------
	fixture "$script"
	printf 'network.lan.ipaddr=192.168.9.1\n' >> "$T/uci.db"
	printf 'network.lan.netmask=255.255.255.0\n' >> "$T/uci.db"
	printf 'system.@system[0].hostname=hbl-mifib-v12\n' >> "$T/uci.db"
	printf 'network.modem=interface\n' >> "$T/uci.db"
	printf 'network.modem.proto=modemmanager\n' >> "$T/uci.db"
	printf 'network.modem.apn=airtelgprs.com\n' >> "$T/uci.db"
	printf 'network.modem.allowedmode=4g\n' >> "$T/uci.db"
	printf 'network.modem.iptype=ipv4v6\n' >> "$T/uci.db"
	printf 'network.modem.metric=10\n' >> "$T/uci.db"
	printf 'usbgadget.usb=device\n' >> "$T/uci.db"
	printf 'usbgadget.usb.enabled=1\n' >> "$T/uci.db"
	printf 'usbgadget.usb.product=Custom Gadget\n' >> "$T/uci.db"
	printf 'firewall.@zone[1].network=modem\n' >> "$T/uci.lists"
	printf 'firewall.@zone[1].device=phy0-sta0\n' >> "$T/uci.lists"
	printf 'network.@device[0].ports=usb0\n' >> "$T/uci.lists"
	run
	assert_status "rerun on configured device succeeds" 0 $?
	assert_eq "user LAN address preserved" "$(val network.lan.ipaddr)" "192.168.9.1"
	assert_eq "user hostname preserved" "$(val system.@system[0].hostname)" "hbl-mifib-v12"
	assert_eq "modem APN preserved" "$(val network.modem.apn)" "airtelgprs.com"
	assert_eq "modem metric preserved" "$(val network.modem.metric)" "10"
	assert_eq "modem iptype preserved" "$(val network.modem.iptype)" "ipv4v6"
	assert_eq "modem preferredmode not re-added" "$(val network.modem.preferredmode)" ""
	assert_eq "custom USB gadget preserved" "$(val usbgadget.usb.product)" "Custom Gadget"
	assert_eq "modem list entry not duplicated" \
		"$(count_list 'firewall.@zone[1].network=modem')" 1
	assert_eq "device list entry not duplicated" \
		"$(count_list 'firewall.@zone[1].device=phy0-sta0')" 1
	assert_eq "usb0 list entry not duplicated" \
		"$(count_list 'network.@device[0].ports=usb0')" 1

	# --- partially configured device still gets missing defaults ---------
	fixture "$script"
	printf 'network.lan.ipaddr=192.168.1.1\n' >> "$T/uci.db"
	printf 'system.@system[0].hostname=hbl-mifib-v12\n' >> "$T/uci.db"
	run
	assert_eq "upstream default LAN replaced" "$(val network.lan.ipaddr)" "192.168.8.1"
	assert_eq "configured hostname preserved" "$(val system.@system[0].hostname)" "hbl-mifib-v12"
	assert_eq "missing modem section seeded" "$(val network.modem.proto)" "modemmanager"
	assert_eq "missing usbgadget seeded" "$(val usbgadget.usb)" "device"

	# --- unset hostname and LAN get defaults -----------------------------
	fixture "$script"
	run
	assert_eq "unset LAN address gets default" "$(val network.lan.ipaddr)" "192.168.8.1"
	assert_eq "unset hostname gets board name" "$(val system.@system[0].hostname)" "hmuf02v5"

	# --- hostname keeps the compatible prefix, including non-alias boards --
	fixture "$script"
	printf 'yiming,uz801-v3\n' > "$T/tmp/sysinfo/board_name"
	printf 'system.@system[0].hostname=OpenWrt\n' >> "$T/uci.db"
	run
	assert_eq "uz801 hostname follows compatible prefix" \
		"$(val system.@system[0].hostname)" "yiming"

	# --- real config_generate writes a CIDR suffix (ipaddr/$prefix) -------
	# base-files commit d989d9a8ec made config_generate store the LAN address
	# WITH a netmask (192.168.1.1/24), so a fresh boot never holds the bare
	# "192.168.1.1" the guard compares against.  The guard must strip the
	# prefix before matching or a fresh device keeps the upstream default.
	fixture "$script"
	printf 'network.lan.ipaddr=192.168.1.1/24\n' >> "$T/uci.db"
	printf 'network.lan.netmask=255.255.255.0\n' >> "$T/uci.db"
	run
	assert_eq "CIDR-suffixed upstream default LAN replaced" \
		"$(val network.lan.ipaddr)" "192.168.8.1"

	# a user-chosen address with a CIDR suffix must be preserved
	fixture "$script"
	printf 'network.lan.ipaddr=192.168.9.1/24\n' >> "$T/uci.db"
	run
	assert_eq "CIDR-suffixed user LAN address preserved" \
		"$(val network.lan.ipaddr)" "192.168.9.1/24"
}

printf '== firstboot-guard ==\n'
suite "$SRC"
rm -rf "$T"

if [ "$fail" -ne 0 ]; then
	printf '\n%d passed, %d failed\n' "$pass" "$fail"
	exit 1
fi

# --------------------------------------------------------------------------
# Self-check: each mutant must make the suite fail.
# --------------------------------------------------------------------------
if [ "$SELF_CHECK" -eq 1 ]; then
	printf '\n== self-check (mutants must be caught) ==\n'
	mutant() { # mutant <name> <sed expression>
		local name=$1 expr=$2 file
		file=$(mktemp /tmp/firstboot-mutant.XXXXXX)
		sed "$expr" "$SRC" > "$file"
		if [ "$(grep -c . "$file")" -lt 40 ]; then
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

	mutant "LAN IP overwritten unconditionally" \
		's/if \[ -z "\$LAN_IP_BARE" \] || \[ "\$LAN_IP_BARE" = "192\.168\.1\.1" \]; then/if true; then/'
	mutant "hostname overwritten unconditionally" \
		's/if \[ -z "\$HOSTNAME" \] || \[ "\$HOSTNAME" = "OpenWrt" \]; then/if true; then/'
	mutant "modem section overwritten unconditionally" \
		's/if \[ -z "\$(uci -q get network\.modem\.proto 2>\/dev\/null)" \]; then/if true; then/'
	mutant "usbgadget overwritten unconditionally" \
		's/if \[ -z "\$(uci -q get usbgadget\.usb 2>\/dev\/null)" \]; then/if true; then/'
	mutant "firewall device duplicated" \
		'/uci -q del_list firewall.@zone\[1\].device/d'
	mutant "LAN default not applied" \
		's/set network\.lan\.ipaddr=.192\.168\.8\.1./set network.lan.ipaddr='"'"'192.168.1.1'"'"'/'
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
