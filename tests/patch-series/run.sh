#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Hardware-free test: msm89xx/patches/series is the patch-queue authority.
# A patch file present on disk but NOT listed in `series` is never applied
# by OpenWrt (this is exactly how patches 852/872/873 — the q6voice ASoC
# stack — were silently skipped for weeks).  This test asserts:
#
#   - every entry in series exists as a file in the patches directory
#   - every *.patch file in the patches directory is queued in series
#     (on branches without a series file quilt auto-queues the folder, so a
#     curated series that omits a board's DTB patch silently breaks that
#     board's build at DTB-install time)
#   - no entry is duplicated, and the file is not empty
#   - 852/872 are queued BEFORE 873 (they create the DTS files 873 edits)
#   - 873 is queued BEFORE 888 (same qdsp6 files; 873 must apply first)
#   - 852/872/873/888 are all queued at all
#
#   bash tests/patch-series/run.sh [--self-check]

set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
PATCHES_DIR="${PATCHES_DIR:-$ROOT/msm89xx/patches}"
SERIES="${SERIES:-$PATCHES_DIR/series}"
SELF_CHECK=0
[ "${1:-}" = "--self-check" ] && SELF_CHECK=1

pass=0
fail=0
ok()  { pass=$((pass + 1)); printf '  ok   %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$*"; }

# line_of <file> <entry> -> first 1-based line number, or 0 if absent
line_of() {
	awk -v want="$2" '
		{ gsub(/[ \t\r]+$/, ""); if ($0 == want && !seen) { print NR; seen=1 } }
		END { if (!seen) print 0 }
	' "$1"
}

# check_series <series-file> <patches-dir> -> 0 good, 1 problem
check_series() {
	local file="$1" dir="$2" entry n dup
	[ -r "$file" ] || return 1
	# at least one non-empty entry
	grep -qE '[^[:space:]]' "$file" || return 1
	# duplicates are rejected
	dup=$(awk '{ gsub(/[ \t\r]+$/, ""); if ($0 != "") print }' "$file" | sort | uniq -d)
	[ -z "$dup" ] || return 1
	# every entry must exist as a file
	while IFS= read -r entry; do
		entry=$(printf '%s' "$entry" | sed 's/[[:space:]]*$//')
		[ -n "$entry" ] || continue
		[ -f "$dir/$entry" ] || return 1
	done < "$file"
	# every *.patch file on disk must be queued (a file missing from the
	# queue is silently never applied, e.g. a board's DTB patch)
	local f
	for f in "$dir"/*.patch; do
		[ -e "$f" ] || continue
		[ "$(line_of "$file" "$(basename "$f")")" != "0" ] || return 1
	done
	# q6voice chain must be queued, in dependency order
	local l852 l872 l873 l888
	l852=$(line_of "$file" 852-arm64-dts-qcom-add-msm8916-generic-ufi003.patch)
	l872=$(line_of "$file" 872-arm64-dts-qcom-add-msm8916-generic-jz0145.patch)
	l873=$(line_of "$file" 873-asoc-qcom-msm8916-voice.patch)
	l888=$(line_of "$file" 888-asoc-qcom-q6asm-dai-fix-stream-teardown-race.patch)
	[ "$l852" -gt 0 ] && [ "$l872" -gt 0 ] && [ "$l873" -gt 0 ] && [ "$l888" -gt 0 ] || return 1
	[ "$l852" -lt "$l873" ] && [ "$l872" -lt "$l873" ] && [ "$l873" -lt "$l888" ] || return 1
	return 0
}

# --- real series -----------------------------------------------------------
if [ -r "$SERIES" ]; then ok "series file readable: $SERIES"; else bad "series file missing: $SERIES"; fi
if check_series "$SERIES" "$PATCHES_DIR"; then
	ok "series entries exist, unique, all patch files queued, q6voice chain ordered (852/872 < 873 < 888)"
else
	bad "series failed checks (missing file, unqueued patch file, duplicate, or wrong q6voice order)"
fi

# --- self-check: the checker must catch broken inputs ----------------------
if [ "$SELF_CHECK" = 1 ]; then
	T=$(mktemp -d /tmp/patch-series-self.XXXXXX)
	trap 'rm -rf "$T"' EXIT
	mkdir -p "$T/patches"
	touch "$T/patches/852-arm64-dts-qcom-add-msm8916-generic-ufi003.patch" \
	      "$T/patches/872-arm64-dts-qcom-add-msm8916-generic-jz0145.patch" \
	      "$T/patches/873-asoc-qcom-msm8916-voice.patch" \
	      "$T/patches/888-asoc-qcom-q6asm-dai-fix-stream-teardown-race.patch" \
	      "$T/patches/100-other.patch"

	# good minimal queue (incl. blank line and trailing space) passes
	printf '100-other.patch\n\n852-arm64-dts-qcom-add-msm8916-generic-ufi003.patch \n872-arm64-dts-qcom-add-msm8916-generic-jz0145.patch\n873-asoc-qcom-msm8916-voice.patch\n888-asoc-qcom-q6asm-dai-fix-stream-teardown-race.patch\n' \
		> "$T/good"
	check_series "$T/good" "$T/patches" && ok "self-check: good queue passes" || bad "self-check: good queue rejected"

	# empty file rejected
	: > "$T/empty"
	check_series "$T/empty" "$T/patches" && bad "self-check: empty queue accepted" || ok "self-check: empty queue rejected"

	# entry whose file does not exist rejected (the original 852/872/873 bug)
	printf '100-other.patch\n999-ghost.patch\n852-arm64-dts-qcom-add-msm8916-generic-ufi003.patch\n872-arm64-dts-qcom-add-msm8916-generic-jz0145.patch\n873-asoc-qcom-msm8916-voice.patch\n888-asoc-qcom-q6asm-dai-fix-stream-teardown-race.patch\n' \
		> "$T/ghost"
	check_series "$T/ghost" "$T/patches" && bad "self-check: missing-file entry accepted" || ok "self-check: missing-file entry rejected"

	# duplicate entry rejected
	printf '100-other.patch\n100-other.patch\n852-arm64-dts-qcom-add-msm8916-generic-ufi003.patch\n872-arm64-dts-qcom-add-msm8916-generic-jz0145.patch\n873-asoc-qcom-msm8916-voice.patch\n888-asoc-qcom-q6asm-dai-fix-stream-teardown-race.patch\n' \
		> "$T/dup"
	check_series "$T/dup" "$T/patches" && bad "self-check: duplicate entry accepted" || ok "self-check: duplicate entry rejected"

	# 873 before its DTS creators rejected
	printf '873-asoc-qcom-msm8916-voice.patch\n852-arm64-dts-qcom-add-msm8916-generic-ufi003.patch\n872-arm64-dts-qcom-add-msm8916-generic-jz0145.patch\n888-asoc-qcom-q6asm-dai-fix-stream-teardown-race.patch\n' \
		> "$T/order"
	check_series "$T/order" "$T/patches" && bad "self-check: 873-before-852/872 accepted" || ok "self-check: 873-before-852/872 rejected"

	# 888 before 873 rejected
	printf '852-arm64-dts-qcom-add-msm8916-generic-ufi003.patch\n872-arm64-dts-qcom-add-msm8916-generic-jz0145.patch\n888-asoc-qcom-q6asm-dai-fix-stream-teardown-race.patch\n873-asoc-qcom-msm8916-voice.patch\n' \
		> "$T/order2"
	check_series "$T/order2" "$T/patches" && bad "self-check: 888-before-873 accepted" || ok "self-check: 888-before-873 rejected"

	# q6voice chain missing entirely rejected
	printf '100-other.patch\n' > "$T/nochain"
	check_series "$T/nochain" "$T/patches" && bad "self-check: queue without q6voice chain accepted" || ok "self-check: queue without q6voice chain rejected"

	# a patch file on disk but not queued is rejected (the unqueued-DTB
	# bug: series present, folder files silently skipped)
	printf '852-arm64-dts-qcom-add-msm8916-generic-ufi003.patch\n872-arm64-dts-qcom-add-msm8916-generic-jz0145.patch\n873-asoc-qcom-msm8916-voice.patch\n888-asoc-qcom-q6asm-dai-fix-stream-teardown-race.patch\n' \
		> "$T/unqueued"
	check_series "$T/unqueued" "$T/patches" && bad "self-check: unqueued patch file accepted" || ok "self-check: unqueued patch file rejected"
fi

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
