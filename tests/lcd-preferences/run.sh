#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Hardware-free test: LCD display preferences survive a base-files upgrade.
#
# 94-lcd-colour-order, 95-lcd-control-mf800b-lcd and
# 95-lcd-control-mf601stc-v02 run again when default_postinst replays a
# package file list, so a plain apk upgrade used to reset colour, icon set,
# layout, backlight level and timeout to the board defaults.  On the upgrade
# path PKG_UPGRADE=1, and all scripts must write nothing then.  A fresh run
# (PKG_UPGRADE unset) still applies the board defaults.
#
# Each script runs against a stubbed uci backed by a key=value file, with
# the packaged config values seeded first.  No root, no device, no OpenWrt.
#
# --self-check applies mutants and requires each one to be caught.
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SRC94="$ROOT/msm89xx/base-files/etc/uci-defaults/94-lcd-colour-order"
SRC95="$ROOT/msm89xx/base-files/etc/uci-defaults/95-lcd-control-mf800b-lcd"
SRC_MF601="$ROOT/msm89xx/base-files/etc/uci-defaults/95-lcd-control-mf601stc-v02"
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

# Run one script against the stub uci backed by $UCI_DB.
#   run_script <script> <board_name> <upgrade:0|1>
run_script() {
	local T
	T=$(mktemp -d /tmp/lcd-preferences.XXXXXX)
	mkdir -p "$T/tmp/sysinfo" "$T/bin" "$T/etc/init.d"
	touch "$T/etc/init.d/lcd-control" "$T/etc/init.d/lcd-dashboard"
	chmod +x "$T/etc/init.d/lcd-control" "$T/etc/init.d/lcd-dashboard"
	printf '%s' "$2" > "$T/tmp/sysinfo/board_name"
	cat > "$T/bin/uci" <<'EOF'
#!/bin/sh
db="$UCI_DB"
case "${1:-}" in
set)
	k="${2%%=*}"; v="${2#*=}"
	awk -F= -v k="$k" '$1 != k' "$db" > "$db.new" 2>/dev/null || true
	printf '%s=%s\n' "$k" "$v" >> "$db.new"
	mv -f "$db.new" "$db"
	;;
get)
	awk -F= -v k="$1" '$1 == k { sub(/^[^=]*=/, ""); print; found = 1; exit } END { exit !found }' "$db"
	;;
commit) : ;;
esac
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
	export PATH="$T/bin:$PATH"
	sed -e "s|/tmp/sysinfo|${T}/tmp/sysinfo|g" \
	    -e "s|/etc/init.d|${T}/etc/init.d|g" "$1" > "$T/script"
	if [ "$3" = "1" ]; then
		PKG_UPGRADE=1 sh "$T/script"
	else
		env -u PKG_UPGRADE sh "$T/script"
	fi
	local rc=$?
	rm -rf "$T"
	return $rc
}

# Seed the packaged defaults into $UCI_DB on a fresh run, then run 94
# and 95 in order.  An upgrade run keeps the existing store, as on a
# device where the config was already written.
#   run_defaults <board> <upgrade:0|1>
run_defaults() {
	local pair key cfg opt val
	if [ "$2" = "0" ]; then
		: > "$UCI_DB"
		for pair in \
			"lcd-dashboard.main.colour_order:$ROOT/packages/lcd-dashboard/files/lcd-dashboard.config" \
			"lcd-dashboard.main.icon_set:$ROOT/packages/lcd-dashboard/files/lcd-dashboard.config" \
			"lcd-dashboard.main.layout:$ROOT/packages/lcd-dashboard/files/lcd-dashboard.config" \
			"lcd-control.general.level:$ROOT/msm89xx/base-files/etc/config/lcd-control" \
			"lcd-control.general.timeout:$ROOT/msm89xx/base-files/etc/config/lcd-control"; do
			key="${pair%%:*}"; cfg="${pair#*:}"; opt="${key##*.}"
			val=$(awk -v opt="$opt" '$1 == "option" && $2 == opt { gsub(/'\''/, "", $3); print $3; exit }' "$cfg")
			printf '%s=%s\n' "$key" "$val" >> "$UCI_DB"
		done
	fi
	run_script "$SRC94" "$1" "$2" || return $?
	run_script "$SRC95" "$1" "$2" || return $?
	run_script "$SRC_MF601" "$1" "$2"
}

val() { awk -F= -v k="$1" '$1 == k { sub(/^[^=]*=/, ""); print; exit }' "$UCI_DB"; }
quint() { printf '%s/%s/%s/%s/%s' "$(val lcd-dashboard.main.colour_order)" "$(val lcd-dashboard.main.icon_set)" "$(val lcd-dashboard.main.layout)" "$(val lcd-control.general.level)" "$(val lcd-control.general.timeout)"; }

# Set the five values as the owner would, through the same store.
set_owner() {
	local pair k v
	for pair in "lcd-dashboard.main.colour_order=$1" "lcd-dashboard.main.icon_set=$2" \
		"lcd-dashboard.main.layout=$3" "lcd-control.general.level=$4" \
		"lcd-control.general.timeout=$5"; do
		k="${pair%%=*}"; v="${pair#*=}"
		awk -F= -v k="$k" '$1 != k' "$UCI_DB" > "$UCI_DB.new" 2>/dev/null || true
		printf '%s=%s\n' "$k" "$v" >> "$UCI_DB.new"
		mv -f "$UCI_DB.new" "$UCI_DB"
	done
}

suite() {
	local board="$1" want_fresh="$2" owner="$3" desc="$4"
	UCI_DB=$(mktemp /tmp/lcd-preferences-case.XXXXXX)
	export UCI_DB

	run_defaults "$board" 0
	assert_status "$desc fresh run succeeds" 0 $?
	assert_eq "$desc fresh values" "$(quint)" "$want_fresh"

	set_owner ${owner//\// }
	assert_eq "$desc owner values set" "$(quint)" "$owner"

	run_defaults "$board" 1
	assert_status "$desc first upgrade succeeds" 0 $?
	assert_eq "$desc first upgrade preserves owner values" "$(quint)" "$owner"

	run_defaults "$board" 1
	assert_status "$desc second upgrade succeeds" 0 $?
	assert_eq "$desc second upgrade preserves owner values" "$(quint)" "$owner"
	rm -f "$UCI_DB"
}

printf '%s\n' "lcd-preferences"

suite "mf800b-lcd,generic" "rgb/modern/standard/1/86400" "bgr/classic/status/0/60" "mf800b-lcd"
suite "jz08c-v50,generic" "rgb/classic/standard/8/60" "bgr/modern/status/0/90" "jz08c-v50"
suite "mf800b,generic" "bgr/classic/standard/8/60" "rgb/modern/status/0/90" "mf800b"
suite "mf601stc-v02,generic" "bgr/classic/status/8/45" "bgr/modern/compact/0/90" "mf601stc-v02"

if [ "$fail" -ne 0 ]; then
	printf '\n%d passed, %d failed\n' "$pass" "$fail"
	exit 1
fi

if [ "$SELF_CHECK" -eq 1 ]; then
	printf '\n== self-check (mutants must be caught) ==\n'
	# Each mutant drops the PKG_UPGRADE guard from one script, so the
	# upgrade overwrites that script's values again.
	mutant() { # mutant <name> <which:94|95|mf601> <sed expression>
		local name="$1" which="$2" expr="$3" src file
		case "$which" in
			94) src="$SRC94" ;;
			95) src="$SRC95" ;;
			mf601) src="$SRC_MF601" ;;
		esac
		file=$(mktemp /tmp/lcd-preferences-mutant.XXXXXX)
		sed "$expr" "$src" > "$file"
		if grep -q 'PKG_UPGRADE' "$file"; then
			bad "$name (guard still present)"
			rm -f "$file"
			return
		fi
		case "$which" in
			94)
				( SRC94="$file"; pass=0; fail=0; suite "mf800b-lcd,generic" \
					"rgb/modern/standard/1/86400" "bgr/classic/status/0/60" \
					"mf800b-lcd" >/dev/null 2>&1; [ "$fail" -eq 0 ] )
				;;
			95)
				( SRC95="$file"; pass=0; fail=0; suite "mf800b-lcd,generic" \
					"rgb/modern/standard/1/86400" "bgr/classic/status/0/60" \
					"mf800b-lcd" >/dev/null 2>&1; [ "$fail" -eq 0 ] )
				;;
			mf601)
				( SRC_MF601="$file"; pass=0; fail=0; suite "mf601stc-v02,generic" \
					"bgr/classic/status/8/45" "bgr/modern/compact/0/90" \
					"mf601stc-v02" >/dev/null 2>&1; [ "$fail" -eq 0 ] )
				;;
		esac
		if [ $? -eq 0 ]; then
			bad "$name (mutant survived)"
		else
			ok "$name caught"
		fi
		rm -f "$file"
	}
	mutant "94-lcd-colour-order guard removed" 94 \
		's/\[ "\${PKG_UPGRADE:-}" = 1 \] && exit 0//'
	mutant "95-lcd-control-mf800b-lcd guard removed" 95 \
		's/\[ "\${PKG_UPGRADE:-}" = 1 \] && exit 0//'
	mutant "95-lcd-control-mf601stc-v02 guard removed" mf601 \
		's/^\[ "\${PKG_UPGRADE:-}" = 1 \] && exit 0$//'
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
