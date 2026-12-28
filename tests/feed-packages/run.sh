#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Hardware-free checks for the shared release feed: the first board built
# compiles lcd-dashboard, luci-app-lcd-dashboard and luci-app-battery as
# feed packages (=m), so the staged index carries them even when the first
# board is not an LCD board.  The board images themselves do not gain
# them: hmuf02v5 stays free of the three, mf800b-lcd keeps its own.
#
# With FEED_STAGE set to a staged feed tree, the index and .apk files are
# verified against the package Makefiles.  --self-check also runs that
# verifier against a synthetic fixture and requires it to reject a
# missing package and an index entry with no matching .apk.
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
WF="$ROOT/.github/workflows/build-and-release.yml"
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

static_suite() { # static_suite <workflow>
	local wf="$1" step build_line extra_line stage_line idx_line last_compile start_fail=$fail
	step=$(mktemp /tmp/feed-packages-step.XXXXXX)
	extra_step "$wf" > "$step"
	assert_eq "extra-package step found" "$(grep -c 'Compile Extra Packages' "$step")" "1"
	assert_grep "first-board only" '^        if: matrix\.board == needs\.setup\.outputs\.first$' "$step"
	assert_grep "selects as =m" 'CONFIG_PACKAGE_.*=m' "$step"
	for name in cups-daemon cups-client ghostscript km1590mf km1590mf-sane km1590mf-escl \
		lcd-dashboard luci-app-lcd-dashboard luci-app-battery; do
		assert_grep "selects $name" "(^|[^A-Za-z0-9_-])$name([^A-Za-z0-9_-]|$)" "$step"
	done
	for name in cups ghostscript km1590mf lcd-dashboard luci-app-lcd-dashboard luci-app-battery; do
		assert_grep "compiles package/msm8916/$name" "package/msm8916/$name/compile" "$step"
	done
	idx_line=$(grep -n 'package/index' "$step" | head -1 | cut -d: -f1)
	last_compile=$(grep -n '/compile' "$step" | tail -1 | cut -d: -f1)
	if [ -n "$idx_line" ] && [ -n "$last_compile" ] && [ "$idx_line" -gt "$last_compile" ]; then
		ok "reindex after the compiles"
	else
		bad "reindex after the compiles (index $idx_line, last compile $last_compile)"
	fi
	build_line=$(grep -n '^[[:space:]]*- name: Build ' "$wf" | head -1 | cut -d: -f1)
	extra_line=$(grep -n 'Compile Extra Packages' "$wf" | head -1 | cut -d: -f1)
	stage_line=$(grep -n 'Stage Package Feed' "$wf" | head -1 | cut -d: -f1)
	if [ "$build_line" -lt "$extra_line" ] && [ "$extra_line" -lt "$stage_line" ]; then
		ok "extra packages after the image build, before staging"
	else
		bad "extra packages after the image build, before staging ($build_line/$extra_line/$stage_line)"
	fi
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

# verify_feed <stage-dir>: index.json, Packages.manifest and .apk files
# must agree.  The staged feed uses the APK v3 index (index.json plus a
# signed packages.adb); Packages.manifest carries the same stanzas in
# text form, which is what the version check reads.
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
verify_feed() {
	local stage="$1" name want index dir
	[ -n "$(find "$stage" -type f -name index.json -path '*/bin/packages/*' | head -1)" ] \
		|| { printf 'no index.json under %s\n' "$stage"; return 1; }
	for name in lcd-dashboard luci-app-lcd-dashboard luci-app-battery; do
		want=$(pkg_version "$name")
		feed_has_package "$stage" "$name" "$want" \
			|| { printf '%s: missing or mismatched index/manifest/.apk (want %s)\n' "$name" "$want"; return 1; }
	done
	[ -n "$(find "$stage" -type f -path '*/bin/packages/*' -name 'uci-usb-gadget-*.apk' -size +0c | head -1)" ] \
		|| { printf 'uci-usb-gadget: no non-empty .apk\n'; return 1; }
	local found=0
	while IFS= read -r index; do
		if [ -n "$(index_version "$index" uci-usb-gadget)" ]; then
			dir=${index%/index.json}
			if find "$dir" -maxdepth 1 -type f -name 'uci-usb-gadget-*.apk' -size +0c | grep -q .; then
				found=1
				break
			fi
		fi
	done < <(find "$stage" -type f -name index.json -path '*/bin/packages/*' 2>/dev/null)
	[ "$found" -eq 1 ] || { printf 'uci-usb-gadget missing from index.json\n'; return 1; }
	return 0
}

printf '%s\n' "feed-packages"

static_suite "$WF"
profile_suite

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
	# Static mutant: drop luci-app-battery from the workflow.
	mutant_wf=$(mktemp /tmp/feed-packages-wf.XXXXXX)
	sed 's/ lcd-dashboard luci-app-lcd-dashboard luci-app-battery; do/ lcd-dashboard luci-app-lcd-dashboard; do/; /package\/msm8916\/luci-app-battery\/compile/d' "$WF" > "$mutant_wf"
	if ( static_suite "$mutant_wf" ) > /dev/null 2>&1; then
		bad "workflow without luci-app-battery accepted"
	else
		ok "workflow without luci-app-battery rejected"
	fi
	rm -f "$mutant_wf"

	# Synthetic staged feed: index.json, Packages.manifest and .apk files.
	fixture() {
		local dir="$1" feed name
		feed="$dir/bin/packages/aarch64_generic/base"
		mkdir -p "$feed"
		{
			printf '{\n  "version": 2,\n  "architecture": "aarch64_generic",\n  "packages": {\n'
			for name in lcd-dashboard luci-app-lcd-dashboard luci-app-battery; do
				printf '    "%s": "%s",\n' "$name" "$(pkg_version "$name")"
				printf 'Package: %s\nVersion: %s\n\n' "$name" "$(pkg_version "$name")" >> "$feed/Packages.manifest"
				printf 'apk\n' > "$feed/$name-$(pkg_version "$name").apk"
			done
			printf '    "uci-usb-gadget": "1.0.0-r6"\n  }\n}\n'
			printf 'Package: uci-usb-gadget\nVersion: 1.0.0-r6\n\n' >> "$feed/Packages.manifest"
			printf 'apk\n' > "$feed/uci-usb-gadget-1.0.0-r6.apk"
		} > "$feed/index.json"
	}
	dir=$(mktemp -d /tmp/feed-packages-fixture.XXXXXX)
	fixture "$dir"
	if verify_feed "$dir"; then ok "synthetic staged feed verifies"; else bad "synthetic staged feed verifies"; fi

	cp -a "$dir" "$dir-missing"
	sed -i '/"luci-app-battery":/d' "$dir-missing/bin/packages/aarch64_generic/base/index.json"
	sed -i '/^Package: luci-app-battery$/,/^$/d' "$dir-missing/bin/packages/aarch64_generic/base/Packages.manifest"
	if verify_feed "$dir-missing" 2>/dev/null; then
		bad "missing package accepted"
	else
		ok "missing package rejected"
	fi

	cp -a "$dir" "$dir-orphan"
	rm -f "$dir-orphan"/bin/packages/aarch64_generic/base/lcd-dashboard-*.apk
	if verify_feed "$dir-orphan" 2>/dev/null; then
		bad "index entry with no matching .apk accepted"
	else
		ok "index entry with no matching .apk rejected"
	fi
	rm -rf "$dir" "$dir-missing" "$dir-orphan"
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
