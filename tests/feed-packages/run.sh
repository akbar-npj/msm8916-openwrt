#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Hardware-free checks for the shared release feed: the first board built
# compiles lcd-dashboard, luci-app-lcd-dashboard and luci-app-battery as
# feed packages (=m), so the staged index carries them even when the first
# board is not an LCD board.  The board images themselves do not gain
# them: hmuf02v5 stays free of the three, mf800b-lcd keeps its own.
#
# With FEED_STAGE set to a staged feed tree, the signed packages.adb and
# the .apk files in the published directories are verified against the
# package Makefiles.  --self-check also runs that verifier against a
# synthetic fixture and requires it to reject a missing package, an
# index entry with no matching .apk, a missing signed index, a text
# file named .apk, and a .apk kept outside the published feed.
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
WF="$ROOT/.github/workflows/build-and-release.yml"
EXTRA_SCRIPT="${EXTRA_SCRIPT:-$ROOT/scripts/ci-extra-packages.py}"
MK="$ROOT/msm89xx/image/msm8916.mk"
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
assert_grep() { # assert_grep <label> <pattern> <file>
	if grep -qE -- "$2" "$3"; then ok "$1"; else bad "$1 (no match: $2)"; fi
}
assert_nogrep() { # assert_nogrep <label> <pattern> <file>
	if grep -qE -- "$2" "$3"; then bad "$1 (unexpected match: $2)"; else ok "$1"; fi
}

# Expected version for a package, from its Makefile.
pkg_version() {
	local dir="$1" v r
	v=$(sed -n 's/^PKG_VERSION:=//p' "$ROOT/packages/$dir/Makefile" | head -1)
	r=$(sed -n 's/^PKG_RELEASE:=//p' "$ROOT/packages/$dir/Makefile" | head -1)
	printf '%s-r%s' "$v" "$r"
}

# The extra-package step, from its name to the next step.
extra_step() {
	awk '/^      - name: Compile Extra Packages/{f=1} f{print} f && /^      - name: / && !/Compile Extra Packages/{exit}' "$1"
}

static_suite() { # static_suite <workflow> [extra-script]
	local wf="$1" extra="${2:-$EXTRA_SCRIPT}" step build_line extra_line stage_line idx_line last_compile start_fail=$fail
	step=$(mktemp /tmp/feed-packages-step.XXXXXX)
	extra_step "$wf" > "$step"
	assert_eq "extra-package step found" "$(grep -c 'Compile Extra Packages' "$step")" "1"
	assert_nogrep "shared build job has no per-board matrix gate" 'matrix\.board|needs\.setup\.outputs\.first' "$step"
	assert_grep "extra-package step invokes ci-extra-packages.py" 'ci-extra-packages\.py' "$step"
	assert_grep "selects as =m" 'CONFIG_PACKAGE_.*=m' "$extra"
	for name in cups-daemon cups-client cups-print-server ghostscript \
		km1590mf km1590mf-sane km1590mf-escl cups-printer-km1590mf sane-frontends \
		lcd-dashboard luci-app-lcd-dashboard luci-app-battery \
		kmod-amneziawg amneziawg-tools luci-proto-amneziawg \
		kmod-nft-queue kmod-nft-socket kmod-nft-tproxy kmod-nft-fib \
		kmod-nfnetlink-queue kmod-nf-conntrack-netlink \
		kmod-sched-cake; do
		assert_grep "selects $name" "\"$name\"" "$extra"
	done
	for path in package/msm8916/cups package/msm8916/ghostscript \
		package/msm8916/cups-print-server package/msm8916/km1590mf \
		package/feeds/packages/sane-backends \
		package/msm8916/kmod-amneziawg package/msm8916/amneziawg-tools \
		package/msm8916/luci-proto-amneziawg; do
		assert_grep "compiles $path" "$path" "$extra"
	done
	# Packages already built by the shared rootfs must not be compiled again.
	for path in package/msm8916/lcd-dashboard \
		package/msm8916/luci-app-lcd-dashboard \
		package/msm8916/luci-app-battery package/kernel/linux; do
		assert_nogrep "does not recompile $path" "$path" "$extra"
	done
	assert_grep "feed reuse is source-hash gated" 'restore_unit' "$extra"
	assert_grep "supports parallel make" 'f"-j{jobs}"' "$extra"
	idx_line=$(grep -nF 'run_make(root, ["package/index", "V=s"], jobs=None)' "$extra" | tail -1 | cut -d: -f1)
	last_compile=$(grep -nF '/compile", "V=s' "$extra" | tail -1 | cut -d: -f1)
	if [ -n "$idx_line" ] && [ -n "$last_compile" ] && [ "$idx_line" -gt "$last_compile" ]; then
		ok "reindex after the compiles"
	else
		bad "reindex after the compiles (index $idx_line, last compile $last_compile)"
	fi
	build_line=$(grep -n '^[[:space:]]*- name: Build shared rootfs' "$wf" | head -1 | cut -d: -f1)
	extra_line=$(grep -n 'Compile Extra Packages' "$wf" | head -1 | cut -d: -f1)
	stage_line=$(grep -n 'Stage Package Feed' "$wf" | head -1 | cut -d: -f1)
	if [ -n "$build_line" ] && [ "$build_line" -lt "$extra_line" ] && [ "$extra_line" -lt "$stage_line" ]; then
		ok "extra packages after the shared-rootfs build, before staging"
	else
		bad "extra packages after the shared-rootfs build, before staging ($build_line/$extra_line/$stage_line)"
	fi
	assert_grep "release builds the shared-rootfs path" '^        run: \./build\.sh build-all$' "$wf"
	assert_grep "release uploads the single shared rootfs image" '\*-shared-squashfs-system\.img' "$wf"
	assert_grep "release restores prepared tree cache" 'openwrt-tree-v3-' "$wf"
	assert_grep "release restores kernel cache" 'openwrt-kernel-v3-' "$wf"
	assert_grep "release restores target cache" 'openwrt-target-v3-' "$wf"
	assert_grep "release saves exact cache misses" 'steps\.tree\.outputs\.cache-hit' "$wf"
	assert_grep "release enables ccache compression" 'CCACHE_COMPRESS: true' "$wf"
	assert_grep "release uses ccache v3 key" 'ccache-v3-' "$wf"
	assert_grep "release configures BUILD_JOBS" 'BUILD_JOBS:' "$wf"
	assert_grep "release publishes source manifest pointer" 'latest-package-sources\.json' "$wf"
	rm -f "$step"
	[ "$fail" -eq "$start_fail" ]
}

# One Device block, from its define to the matching endef.
device_block() {
	awk -v dev="$1" '$1 == "define" && $2 == "Device/" dev { f = 1 } f { print } f && /^endef/ { exit }' "$MK"
}

profile_suite() {
	local block
	block=$(device_block generic-hmuf02v5)
	assert_eq "hmuf02v5 keeps uci-usb-gadget" "$(printf '%s\n' "$block" | grep -c 'uci-usb-gadget')" "1"
	for name in lcd-dashboard luci-app-lcd-dashboard luci-app-battery; do
		if printf '%s\n' "$block" | grep -qw -- "$name"; then
			bad "hmuf02v5 image does not gain $name"
		else
			ok "hmuf02v5 image does not gain $name"
		fi
	done
	block=$(device_block generic-mf800b-lcd)
	for name in lcd-dashboard luci-app-lcd-dashboard luci-app-battery; do
		if printf '%s\n' "$block" | grep -qw -- "$name"; then
			ok "mf800b-lcd image selects $name"
		else
			bad "mf800b-lcd image selects $name"
		fi
	done
}

# verify_feed <stage-dir>: the sidecars (index.json, Packages.manifest)
# must agree with the package Makefiles, and the signed packages.adb that
# APK reads must list each package at its Makefile version with the
# matching .apk in the same published directory.  A .apk found only
# elsewhere in the tree, a text file named .apk, or a missing or
# incomplete signed index all fail.
apk_tool() { # HOST_APK, else apk on PATH, else empty
	if [ -n "${HOST_APK:-}" ] && [ -x "$HOST_APK" ]; then printf '%s' "$HOST_APK"; return; fi
	if command -v apk >/dev/null 2>&1; then printf '%s' apk; fi
}

# adb_parse_ok <packages.adb>: the file decompresses and parses.
adb_parse_ok() {
	local file="$1" tool
	tool=$(apk_tool)
	if [ -n "$tool" ]; then
		"$tool" adbdump --format json "$file" >/dev/null 2>&1
		return $?
	fi
	python3 - "$file" <<'PY'
import sys, zlib
try:
    d = open(sys.argv[1], 'rb').read()
    if d[:4] != b'ADBd':
        sys.exit(1)
    raw = zlib.decompress(d[4:], -15)
    sys.exit(0 if raw.startswith(b'ADB.indx') else 1)
except Exception:
    sys.exit(1)
PY
}

# adb_has <packages.adb> <name> <version>: the index lists the package at
# the version.  With an apk tool this reads the parsed entries; without
# one it falls back to checking both strings in the decompressed payload,
# which cannot prove the version belongs to the name.
adb_has() {
	local file="$1" name="$2" version="$3" tool
	tool=$(apk_tool)
	if [ -n "$tool" ]; then
		"$tool" adbdump --format json "$file" 2>/dev/null | python3 -c '
import sys, json
try:
    data = json.load(sys.stdin)
except Exception:
    sys.exit(1)
sys.exit(0 if any(p.get("name") == sys.argv[1] and p.get("version") == sys.argv[2] for p in data.get("packages", [])) else 1)
' "$name" "$version"
		return $?
	fi
	python3 - "$file" "$name" "$version" <<'PY'
import sys, zlib
try:
    d = open(sys.argv[1], 'rb').read()
    if d[:4] != b'ADBd':
        sys.exit(1)
    raw = zlib.decompress(d[4:], -15)
    sys.exit(0 if raw.startswith(b'ADB.indx') and sys.argv[2].encode() in raw and sys.argv[3].encode() in raw else 1)
except Exception:
    sys.exit(1)
PY
}

# apk_magic <file>: an APK v3 package file (deflate or zstd ADB stream).
apk_magic() {
	[ "$(head -c 4 -- "$1" 2>/dev/null)" = "ADBd" ] || [ "$(head -c 4 -- "$1" 2>/dev/null)" = "ADBc" ]
}

verify_feed() {
	local stage="$1" name want adb dir found
	[ -n "$(find "$stage" -type f -name index.json -path '*/bin/packages/*' | head -1)" ] \
		|| { printf 'no index.json under %s\n' "$stage"; return 1; }
	# Sidecars: every per-feed index.json/Packages.manifest pair must
	# agree with the package Makefiles.
	for name in lcd-dashboard luci-app-lcd-dashboard luci-app-battery uci-usb-gadget \
		amneziawg-tools luci-proto-amneziawg; do
		want=$(pkg_version "$name")
		feed_has_package "$stage" "$name" "$want" \
			|| { printf '%s: missing or mismatched index/manifest/.apk (want %s)\n' "$name" "$want"; return 1; }
	done
	# Every signed index in the published feed must parse.
	for adb in $(find "$stage/bin/packages" -type f -name packages.adb 2>/dev/null | sort); do
		adb_parse_ok "$adb" || { printf '%s does not parse\n' "$adb"; return 1; }
	done
	# Each package must be listed at its Makefile version in a signed
	# index whose directory also holds the matching, real .apk.
	for name in lcd-dashboard luci-app-lcd-dashboard luci-app-battery uci-usb-gadget \
		amneziawg-tools luci-proto-amneziawg; do
		want=$(pkg_version "$name")
		found=""
		for adb in $(find "$stage/bin/packages" -type f -name packages.adb 2>/dev/null | sort); do
			dir=$(dirname "$adb")
			if adb_has "$adb" "$name" "$want" && [ -s "$dir/$name-$want.apk" ] && apk_magic "$dir/$name-$want.apk"; then
				found=1
				break
			fi
		done
		[ -n "$found" ] || { printf '%s: no signed packages.adb lists %s %s with a matching .apk in the same directory\n' "$name" "$name" "$want"; return 1; }
	done
	return 0
}
index_version() { # index_version <index.json> <name>
	if command -v jq >/dev/null 2>&1; then
		jq -r --arg n "$2" '.packages[$n] // empty' "$1" 2>/dev/null
	else
		sed -n "s/^[[:space:]]*\"$2\": \"\\([^\"]*\\)\",*$/\\1/p" "$1" | head -1
	fi
}
manifest_version() { # manifest_version <Packages.manifest> <name>
	awk -v n="$2" '/^Package: / { name = substr($0, 10) } /^Version: / { if (name == n) { print substr($0, 10); exit } }' "$1"
}
# Check one package in every per-feed index/manifest pair; the shared feed
# has several category directories (base, luci, packages, ...), and find
# order is not guaranteed to put base first.
feed_has_package() { # feed_has_package <stage> <name> <want-version>
	local stage="$1" name="$2" want="$3" index dir manifest got
	while IFS= read -r index; do
		got=$(index_version "$index" "$name")
		[ "$got" = "$want" ] || continue
		dir=${index%/index.json}
		manifest="$dir/Packages.manifest"
		[ -f "$manifest" ] || continue
		got=$(manifest_version "$manifest" "$name")
		[ "$got" = "$want" ] || continue
		if [ -n "$(find "$dir" -maxdepth 1 -type f -name "$name-$want.apk" -size +0c -print -quit)" ]; then
			return 0
		fi
	done < <(find "$stage" -type f -name index.json -path '*/bin/packages/*' 2>/dev/null)
	return 1
}

package_suite() {
	local name
	for name in kmod-amneziawg amneziawg-tools luci-proto-amneziawg; do
		[ -f "$ROOT/packages/$name/Makefile" ] \
			&& ok "package source present: $name" \
			|| bad "package source present: $name"
	done
}

printf '%s\n' "feed-packages"

static_suite "$WF"
profile_suite
package_suite

if [ -n "${FEED_STAGE:-}" ]; then
	if verify_feed "$FEED_STAGE"; then
		ok "staged feed verifies"
	else
		bad "staged feed verifies"
	fi
fi

if [ "$fail" -ne 0 ]; then
	printf '\n%d passed, %d failed\n' "$pass" "$fail"
	exit 1
fi

if [ "$SELF_CHECK" -eq 1 ]; then
	printf '\n== self-check (mutants must be caught) ==\n'
	# Static mutant: the workflow no longer calls the extra-package helper.
	mutant_wf=$(mktemp /tmp/feed-packages-wf.XXXXXX)
	sed 's#scripts/ci-extra-packages.py#scripts/removed-extra.py#' "$WF" > "$mutant_wf"
	if ( static_suite "$mutant_wf" ) > /dev/null 2>&1; then
		bad "workflow without ci-extra-packages.py accepted"
	else
		ok "workflow without ci-extra-packages.py rejected"
	fi
	rm -f "$mutant_wf"

	# Static mutant: a required selection falls out of the helper.
	mutant_extra=$(mktemp /tmp/feed-packages-extra.XXXXXX)
	sed 's/"luci-app-battery",//' "$EXTRA_SCRIPT" > "$mutant_extra"
	if ( static_suite "$WF" "$mutant_extra" ) > /dev/null 2>&1; then
		bad "extra script without luci-app-battery accepted"
	else
		ok "extra script without luci-app-battery rejected"
	fi
	rm -f "$mutant_extra"

	# Reuse/self-check: hashes and file-copy verification inside the helper.
	if python3 "$EXTRA_SCRIPT" --self-check >/dev/null 2>&1; then
		ok "ci-extra-packages self-check passed"
	else
		bad "ci-extra-packages self-check failed"
	fi

	if python3 "$ROOT/scripts/feed-manifest-invalidate.py" --self-check >/dev/null 2>&1; then
		ok "feed-manifest-invalidate self-check passed"
	else
		bad "feed-manifest-invalidate self-check failed"
	fi

	# Synthetic staged feed: index.json, Packages.manifest, a signed
	# packages.adb and .apk files.  The .adb is a deflate stream whose
	# payload carries the package names and versions, which is what the
	# no-apk fallback of adb_has reads; with an apk tool the fixture
	# section is skipped, since a real signed index is needed there.
	if [ -n "$(apk_tool)" ]; then
		printf '  (synthetic feed skipped: apk tool present)\n'
	else
		# write_adb <file> <name:version>...: synthetic signed index.
		write_adb() {
			python3 - "$1" "${@:2}" <<'PY'
import sys, zlib
payload = b'ADB.indx'
for spec in sys.argv[2:]:
    name, version = spec.rsplit(':', 1)
    payload += name.encode() + b' ' + version.encode() + b'\n'
co = zlib.compressobj(wbits=-15)
open(sys.argv[1], 'wb').write(b'ADBd' + co.compress(payload) + co.flush())
PY
		}
		fixture() {
			local dir="$1" feed name first=1
			feed="$dir/bin/packages/aarch64_generic/base"
			mkdir -p "$feed"
			{
				printf '{\n  "version": 2,\n  "architecture": "aarch64_generic",\n  "packages": {\n'
				for name in lcd-dashboard luci-app-lcd-dashboard luci-app-battery uci-usb-gadget \
					amneziawg-tools luci-proto-amneziawg; do
					if [ "$first" -eq 1 ]; then first=0; else printf ',\n'; fi
					printf '    "%s": "%s"' "$name" "$(pkg_version "$name")"
					printf 'Package: %s\nVersion: %s\n\n' "$name" "$(pkg_version "$name")" >> "$feed/Packages.manifest"
					printf 'ADBd' > "$feed/$name-$(pkg_version "$name").apk"
				done
				printf '\n  }\n}\n'
			} > "$feed/index.json"
			write_adb "$feed/packages.adb" \
				"lcd-dashboard:$(pkg_version lcd-dashboard)" \
				"luci-app-lcd-dashboard:$(pkg_version luci-app-lcd-dashboard)" \
				"luci-app-battery:$(pkg_version luci-app-battery)" \
				"uci-usb-gadget:$(pkg_version uci-usb-gadget)" \
				"amneziawg-tools:$(pkg_version amneziawg-tools)" \
				"luci-proto-amneziawg:$(pkg_version luci-proto-amneziawg)"
		}
		dir=$(mktemp -d /tmp/feed-packages-fixture.XXXXXX)
		fixture "$dir"
		if verify_feed "$dir"; then ok "synthetic staged feed verifies"; else bad "synthetic staged feed verifies"; fi

		cp -a "$dir" "$dir-missing"
		sed -i '/"luci-app-battery":/d' "$dir-missing/bin/packages/aarch64_generic/base/index.json"
		sed -i '/^Package: luci-app-battery$/,/^$/d' "$dir-missing/bin/packages/aarch64_generic/base/Packages.manifest"
		if verify_feed "$dir-missing" >/dev/null 2>&1; then
			bad "missing package accepted"
		else
			ok "missing package rejected"
		fi

		cp -a "$dir" "$dir-orphan"
		rm -f "$dir-orphan"/bin/packages/aarch64_generic/base/lcd-dashboard-*.apk
		if verify_feed "$dir-orphan" >/dev/null 2>&1; then
			bad "index entry with no matching .apk accepted"
		else
			ok "index entry with no matching .apk rejected"
		fi

		cp -a "$dir" "$dir-noadb"
		rm -f "$dir-noadb"/bin/packages/aarch64_generic/base/packages.adb
		if verify_feed "$dir-noadb" >/dev/null 2>&1; then
			bad "feed without signed packages.adb accepted"
		else
			ok "feed without signed packages.adb rejected"
		fi

		cp -a "$dir" "$dir-textapk"
		printf 'not an apk\n' > "$dir-textapk"/bin/packages/aarch64_generic/base/lcd-dashboard-*.apk
		if verify_feed "$dir-textapk" >/dev/null 2>&1; then
			bad "text file named .apk accepted"
		else
			ok "text file named .apk rejected"
		fi

		cp -a "$dir" "$dir-outside"
		mkdir -p "$dir-outside/bin/targets/msm89xx/msm8916/packages"
		mv "$dir-outside"/bin/packages/aarch64_generic/base/lcd-dashboard-*.apk \
			"$dir-outside/bin/targets/msm89xx/msm8916/packages/"
		if verify_feed "$dir-outside" >/dev/null 2>&1; then
			bad ".apk outside the published feed accepted"
		else
			ok ".apk outside the published feed rejected"
		fi

		rm -rf "$dir" "$dir-missing" "$dir-orphan" "$dir-noadb" "$dir-textapk" "$dir-outside"
	fi
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
