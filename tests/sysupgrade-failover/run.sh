#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Hardware-free tests for the msm89xx sysupgrade platform scripts
# (platform.bash + platform.sh).
#
# Behaviour under test (2026-12-21 decision): sysupgrade must behave
# EXACTLY as on main - the platform scripts do NOT touch the misc
# partition at all.  The earlier clear_failover_cookie experiment (which
# erased the whole misc partition on `sysupgrade -n`) was reverted after
# it was implicated in the mf601stc-v02 post-sysupgrade dark-boot
# regression (see Docs/Boards/MF601STC_V02_SYSUPGRADE_N_INCIDENT.md).
# The boot-failover cookie is cleared by S99recovery-bootcount on every
# healthy boot, which is mainline-equivalent behaviour.
#
# The suite asserts, for BOTH scripts:
#   1. No failover/misc erase logic exists anywhere in the scripts.
#   2. A full do_upgrade run leaves the misc partition byte-identical
#      (clean -n and keep-config alike) - mainline never writes to misc.
#   3. The scripts still perform a normal upgrade end-to-end, writing the
#      kernel and rootfs images to the boot/rootfs stubs.
#
# main's scripts have no test hooks and bash resolves `[` as a builtin
# (a PATH shim cannot fake [ -b ]), so the suite runs the shipped scripts
# through a small, mechanical text translation applied ONLY inside the
# temp fixture:
#   - "[ -b " / "[ -e " tests become "[ -f " (stub partitions are files);
#   - /dev/mmcblk* and /sys/class/block point at the stub layout;
#   - a PATH shim supplies fake dd/tar/mkfs.ext4/sync binaries;
#   - platform.sh's "/bin/bash /lib/upgrade/platform.bash" delegation is
#     redirected to the translated platform.bash copy.
# The shipped scripts are NEVER modified; the translation is asserted to
# be behaviour-preserving (only the listed substitutions may differ).
# Real sysupgrade tars are built per case.  No device, no root, no eMMC.
#
#   bash tests/sysupgrade-failover/run.sh [--self-check]
#
# --self-check mutates a source copy and requires each mutant to be caught.
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BASH_SRC="${BASH_SRC:-$ROOT/msm89xx/base-files/lib/upgrade/platform.bash}"
SH_SRC="${SH_SRC:-$ROOT/msm89xx/base-files/lib/upgrade/platform.sh}"
SELF_CHECK=0
[ "${1:-}" = "--self-check" ] && SELF_CHECK=1

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$1"; [ $# -gt 1 ] && printf '       %s\n' "$2"; }

MISC_SIZE=$((1024 * 1024))          # stub misc is 1 MiB
COOKIE_OFF=$((MISC_SIZE - 512))     # last 512-byte block, as on a real disk

# Real coreutils, captured once before any stub PATH is installed.
REAL_DD="$(command -v dd)"
REAL_TAR="$(command -v tar)"
REAL_MD5SUM="$(command -v md5sum)"

WORK=""
teardown() { [ -n "$WORK" ] && rm -rf "$WORK"; WORK=""; }

# --------------------------------------------------------------------------
# Fixture: stub mmc layout, PATH shim binaries, translated script copies.
# Sets RUN/DEVROOT/SYSROOT/PATH/BASH_TEST/SH_TEST.
# --------------------------------------------------------------------------
fixture() {
	teardown
	WORK="$(mktemp -d)"
	local dev="$WORK/dev" sys="$WORK/sys" bin="$WORK/bin"
	local libdir="$WORK/lib/upgrade" run="$WORK/run"
	mkdir -p "$dev" "$sys/class/block" "$bin" "$run" "$libdir"

	# mf601stc-v02 layout: 13 boot, 14 rootfs, 15 rootfs_data, 16 misc,
	# 17 recovery.  misc is a 1 MiB file so the tail cookie block sits at
	# the same offset as on a real disk.
	local i name part
	for spec in "13:boot" "14:rootfs" "15:rootfs_data" "16:misc" "17:recovery"; do
		i="${spec%%:*}"; name="${spec##*:}"
		part="$dev/mmcblk0p$i"
		: > "$part"
		mkdir -p "$sys/class/block/mmcblk0p$i"
		printf 'PARTNAME=%s\n' "$name" > "$sys/class/block/mmcblk0p$i/uevent"
		if [ "$name" = "misc" ]; then
			"$REAL_DD" if=/dev/zero of="$part" bs=512 count=$((MISC_SIZE / 512)) status=none
		fi
	done

	# --- PATH shim binaries -------------------------------------------------
	# dd : log argv to $RUN/dd.log; perform a real copy only when writing a
	# stub partition, so stray writes (e.g. a misc erase) are visible and
	# partition writes land in the stubs.
	cat > "$bin/dd" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$run/dd.log"
out=""
for a in "\$@"; do case "\$a" in of=*) out="\${a#of=}" ;; esac; done
[ -z "\$out" ] && exit 0
case "\$out" in
	$dev/mmcblk0p*) exec $REAL_DD "\$@" ;;
	*) exit 0 ;;
esac
EOF
	# mkfs.ext4 / sync : no-ops, logged.
	printf '#!/usr/bin/env bash\nprintf '"'"'%%s\\n'"'"' "$*" >> "%s/dd.log"\nexit 0\n' \
		"$run" > "$bin/mkfs.ext4"
	cp "$bin/mkfs.ext4" "$bin/sync"
	# tar : "tf" lists; "tar -O -xf archive member" extracts to stdout.
	cat > "$bin/tar" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$run/dd.log"
if [ "\${1:-}" = "tf" ]; then exec $REAL_TAR tf "\$2"; fi
real=("\$@")
out=()
skip=0
for ((i=0; i<\${#real[@]}; i++)); do
	a="\${real[i]}"
	if [ "\$skip" = 1 ]; then skip=0; continue; fi
	case "\$a" in
		-O) continue ;;
		xf|-xf) out+=(-xOf "\${real[i+1]}"); skip=1 ;;
		*) out+=("\$a") ;;
	esac
done
exec $REAL_TAR "\${out[@]}"
EOF
	chmod +x "$bin/dd" "$bin/mkfs.ext4" "$bin/sync" "$bin/tar"

	# --- translated copies of the scripts -----------------------------------
	# Mechanical, asserted substitutions (see header): stub paths, and the
	# device-existence gates relaxed to [ -f (stub partitions are files).
	# The relaxation targets ONLY device-gate lines (containing mmcblk,
	# $dev, $data_part, boot_part or rootfs_part); file tests that are not
	# device gates (uevent check, archive/backup checks) keep [ -f.
	# platform.sh's "/bin/bash /lib/upgrade/platform.bash" delegation is
	# redirected to the translated platform.bash.
	translate() {
		sed -e "s|/dev/mmcblk|$dev/mmcblk|g" \
		    -e "s|/sys/class/block|$sys/class/block|g" \
		    -e "/mmcblk\|\$dev\|\$data_part\|boot_part\|rootfs_part/ {" \
		    -e "s|\[ -b |\[ -f |g" \
		    -e "s|\[ -e |\[ -f |g" \
		    -e "}" \
		    "$1"
	}
	translate "$BASH_SRC" > "$libdir/platform.bash"
	translate "$SH_SRC" | \
		sed -e "s|/bin/bash /lib/upgrade/platform.bash|bash $libdir/platform.bash|g" \
		> "$WORK/platform.sh.test"
	chmod +x "$libdir/platform.bash" "$WORK/platform.sh.test"
	BASH_TEST="$libdir/platform.bash"
	SH_TEST="$WORK/platform.sh.test"

	export RUN="$run" DEVROOT="$dev" SYSROOT="$sys" PATH="$bin:$PATH"
}

# Seed a live failover cookie (magic 'LKFC' + count) at the tail of misc.
seed_cookie() {
	local count="$1"
	printf 'LKFC' | "$REAL_DD" of="$DEVROOT/mmcblk0p16" bs=1 seek="$COOKIE_OFF" conv=notrunc status=none
	printf '%s' "$count" | "$REAL_DD" of="$DEVROOT/mmcblk0p16" bs=1 seek=$((COOKIE_OFF + 4)) conv=notrunc status=none
}

# Build a minimal but real sysupgrade tar.
make_tar() {
	local out="$1" board="msm8916-openwrt-msm89xx-msm8916-generic-mf601stc-v02"
	local stage="$WORK/stage"
	mkdir -p "$stage/sysupgrade-$board"
	printf 'CONTROL\ndata=msm8916\n' > "$stage/sysupgrade-$board/CONTROL"
	printf 'kernel-bytes' > "$stage/sysupgrade-$board/kernel"
	printf 'root-bytes'   > "$stage/sysupgrade-$board/root"
	(cd "$stage" && "$REAL_TAR" -cf "$out" "sysupgrade-$board")
}

# md5 of the stub misc partition via the real dd.
misc_md5() {
	"$REAL_DD" if="$DEVROOT/mmcblk0p16" bs=1M status=none | "$REAL_MD5SUM" | cut -d' ' -f1
}

# --------------------------------------------------------------------------
# Suites
# --------------------------------------------------------------------------

suite() {
	local label="$1" src="$2"

	printf '== %s ==\n' "$label"

	# --- 0. Translation is behaviour-preserving ------------------------------
	# Reverse the documented substitutions (stub paths back to /dev//sys,
	# relaxed [ -f device gates back to [ -b) and require the fixture copy
	# to be byte-identical to the shipped script.  Any other difference
	# means the fixture drifted from main.
	fixture "$BASH_SRC" "$SH_SRC"
	reverse() {
		sed -e "s|$DEVROOT/mmcblk|/dev/mmcblk|g" \
		    -e "s|$SYSROOT/class/block|/sys/class/block|g" \
		    "$1" | \
		sed -e "/mmcblk\|\$dev\|\$data_part\|boot_part\|rootfs_part/ {" \
		    -e "s|\[ -f |\[ -b |g" \
		    -e "}"
	}
	local n_diff n_diff_sh
	n_diff="$(diff <(reverse "$BASH_TEST") "$BASH_SRC" | wc -l)"
	n_diff_sh="$(diff <(reverse "$SH_TEST" | \
	                     sed -e "s|bash $WORK/lib/upgrade/platform.bash|/bin/bash /lib/upgrade/platform.bash|g") \
	                   "$SH_SRC" | wc -l)"
	if [ "$n_diff" = "0" ] && [ "$n_diff_sh" = "0" ]; then
		ok "[$label] fixture translation is a pure path/test rewrite"
	else
		bad "[$label] fixture translation is a pure path/test rewrite (bash:$n_diff sh:$n_diff_sh unexpected diff lines)"
	fi

	# --- 1. No failover/misc erase logic in the script source --------------
	if grep -q "clear_failover_cookie\|BOOT_FAILOVER\|boot_failover\|LKFC" "$src"; then
		bad "[$label] script free of failover-erase logic" \
			"found clear_failover_cookie/failover references"
	else
		ok "[$label] script free of failover-erase logic"
	fi

	if grep -qE 'dd .*if=/dev/zero.*of="\$?(misc_part|dev/mmcblk0p16)' "$src"; then
		bad "[$label] no misc-erasing dd in source"
	else
		ok "[$label] no misc-erasing dd in source"
	fi

	# --- 2. do_upgrade leaves misc byte-identical (clean AND keep) ---------
	for keep in "" "1"; do
		fixture "$BASH_SRC" "$SH_SRC"
		seed_cookie 3
		printf 'STALE-HEAD-RECORD' | \
			"$REAL_DD" of="$DEVROOT/mmcblk0p16" bs=1 seek=64 conv=notrunc status=none
		local before; before="$(misc_md5)"

		make_tar "$WORK/fw.tar"
		UPGRADE_BACKUP="${keep:+/nonexistent/backup.tar.gz}" \
			bash "$BASH_TEST" do_upgrade "$WORK/fw.tar" >/dev/null 2>&1 || true
		UPGRADE_BACKUP="${keep:+/nonexistent/backup.tar.gz}" \
			bash "$SH_TEST" >/dev/null 2>&1 || true
		# platform.sh is a library (defines platform_do_upgrade); drive it:
		UPGRADE_BACKUP="${keep:+/nonexistent/backup.tar.gz}" \
			bash -c ". '$SH_TEST'; platform_do_upgrade '$WORK/fw.tar'" \
			>/dev/null 2>&1 || true

		local after; after="$(misc_md5)"
		if [ "$before" = "$after" ]; then
			ok "[keep=$keep] misc untouched by do_upgrade"
		else
			bad "[keep=$keep] misc untouched by do_upgrade (contents changed)"
		fi
		if "$REAL_DD" if="$DEVROOT/mmcblk0p16" bs=1 skip="$COOKIE_OFF" count=4 status=none | \
			grep -q "LKFC"; then
			ok "[keep=$keep] failover cookie bytes survive"
		else
			bad "[keep=$keep] failover cookie bytes survive (erased)"
		fi
	done

	# --- 3. Normal upgrade still works end-to-end --------------------------
	fixture "$BASH_SRC" "$SH_SRC"
	make_tar "$WORK/fw.tar"
	if UPGRADE_BACKUP="" bash "$BASH_TEST" do_upgrade "$WORK/fw.tar" >/dev/null 2>&1; then
		ok "[$label] do_upgrade succeeds (normal path intact)"
	else
		bad "[$label] do_upgrade succeeds (normal path intact)"
	fi
	if UPGRADE_BACKUP="" bash -c ". '$SH_TEST'; platform_do_upgrade '$WORK/fw.tar'" >/dev/null 2>&1; then
		ok "[$label] platform_do_upgrade succeeds (normal path intact)"
	else
		bad "[$label] platform_do_upgrade succeeds (normal path intact)"
	fi
	if [ -s "$DEVROOT/mmcblk0p13" ] && [ -s "$DEVROOT/mmcblk0p14" ]; then
		ok "[$label] boot and rootfs partitions written"
	else
		bad "[$label] boot and rootfs partitions written"
	fi
}

suite "platform.bash" "$BASH_SRC"
suite "platform.sh"  "$SH_SRC"

# --------------------------------------------------------------------------
# Self-check: mutants of the source must be caught by the suite above.
# --------------------------------------------------------------------------
if [ "$SELF_CHECK" = "1" ]; then
	printf '== self-check (mutants must be caught) ==\n'

	mutants_caught=0
	try_mutant() {
		local name="$1" src="$2" sedexpr="$3"
		local tmp; tmp="$(mktemp).sh"
		sed "$sedexpr" "$src" > "$tmp"
		local out
		out="$(BASH_SRC="$tmp" SH_SRC="$tmp" bash "$0" 2>&1)"
		rm -f "$tmp"
		if echo "$out" | grep -q "FAIL"; then
			ok "mutant caught: $name"
			mutants_caught=$((mutants_caught + 1))
		else
			bad "mutant NOT caught: $name"
		fi
	}

	# Mutant: re-introduce a misc erase inside do_upgrade (the reverted
	# clear_failover_cookie behaviour).  The misc-untouched assertions must
	# catch it.
	try_mutant "misc erase re-introduced in do_upgrade" "$BASH_SRC" \
		's|log_upgrade "Rootfs written successfully"|log_upgrade "Rootfs written successfully"\n    dd if=/dev/zero of=/dev/mmcblk0p16 bs=512 count=2048|'

	if [ "$mutants_caught" -ge 1 ]; then
		ok "self-check: all mutants caught"
	else
		bad "self-check: no mutants caught"
	fi
fi

teardown
printf '\nResults: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" = "0" ]