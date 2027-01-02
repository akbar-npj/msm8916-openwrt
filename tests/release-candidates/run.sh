#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Hardware-free tests for candidate releases:
#   * build metadata stamping (build_seq/build_label separate from version)
#   * manifest generation/schema fields
#   * promotion manifest URL rewriting and validation
#   * firmware-upgrade ordering (version first, build_seq second)
#   * hotfix build_seq gating and publish-package production guard
#
#   bash tests/release-candidates/run.sh [--self-check]

set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SELF_CHECK=0
[ "${1:-}" = "--self-check" ] && SELF_CHECK=1

WRITE_META="${WRITE_META_SCRIPT:-$ROOT/scripts/write-build-meta.sh}"
GEN_MANIFEST="${GEN_MANIFEST_SCRIPT:-$ROOT/scripts/gen-firmware-manifest.py}"
REWRITE="${REWRITE_MANIFEST_SCRIPT:-$ROOT/scripts/rewrite-firmware-manifest.py}"
FWUP="${FIRMWARE_UPGRADE_SCRIPT:-$ROOT/packages/msm89xx-firmware-upgrade/root/usr/sbin/firmware-upgrade}"

pass=0
fail=0
ok()  { pass=$((pass + 1)); printf '  ok   %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$*"; }
assert_eq() {
	if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', want '$3')"; fi
}
assert_status() {
	if [ "$3" -eq "$2" ]; then ok "$1"; else bad "$1 (exit $3, want $2)"; fi
}
assert_contains() {
	if grep -Fq -- "$2" "$3" 2>/dev/null; then ok "$1"; else bad "$1 (missing '$2')"; fi
}

T=$(mktemp -d /tmp/release-candidates.XXXXXX)
trap 'rm -rf "$T"' EXIT

# ---------------------------------------------------------------------------
echo '== write-build-meta =='
mkdir -p "$T/ow/package"
assert_status "stamps candidate metadata" 0 \
	"$(bash "$WRITE_META" "$T/ow" 25.12.7-r6 4 r6d >/dev/null 2>&1; echo $?)"
FILE="$T/ow/files/etc/msm8916-build"
assert_eq "BUILD_VERSION line" "BUILD_VERSION='25.12.7-r6'" "$(sed -n 2p "$FILE")"
assert_eq "BUILD_LABEL line" "BUILD_LABEL='r6d'" "$(sed -n 3p "$FILE")"
assert_eq "BUILD_SEQ line" "BUILD_SEQ='4'" "$(sed -n 4p "$FILE")"
if ( . "$FILE" && [ "$BUILD_VERSION" = 25.12.7-r6 ] && [ "$BUILD_LABEL" = r6d ] && [ "$BUILD_SEQ" = 4 ] ); then
	ok "metadata file is sourceable shell"
else
	bad "metadata file is sourceable shell"
fi
assert_status "normal release stamps seq 0 and empty label" 0 \
	"$(bash "$WRITE_META" "$T/ow" 25.12.7-r5 0 '' >/dev/null 2>&1; echo $?)"
assert_eq "normal BUILD_LABEL empty" "BUILD_LABEL=''" "$(sed -n 3p "$FILE")"
assert_eq "normal BUILD_SEQ zero" "BUILD_SEQ='0'" "$(sed -n 4p "$FILE")"
assert_status "rejects candidate suffix in version" 1 \
	"$(bash "$WRITE_META" "$T/ow" 25.12.7-r6d 4 r6d >/dev/null 2>&1; echo $?)"
assert_status "rejects non-numeric build seq" 1 \
	"$(bash "$WRITE_META" "$T/ow" 25.12.7-r6 four r6d >/dev/null 2>&1; echo $?)"
assert_status "rejects invalid build label" 1 \
	"$(bash "$WRITE_META" "$T/ow" 25.12.7-r6 4 'r6/d' >/dev/null 2>&1; echo $?)"

# ---------------------------------------------------------------------------
echo '== gen-firmware-manifest =='
mkdir -p "$T/bin"
cat > "$T/test.mk" <<'EOF'
define Device/generic-test
	SUPPORTED_DEVICES := test,generic
endef
EOF
printf 'dummy-image' > "$T/bin/msm8916-openwrt-msm89xx-msm8916-generic-test-squashfs-sysupgrade.bin"
cat > "$T/prev.json" <<'EOF'
{
  "manifest_version": 1,
  "release": "25.12.7-r5",
  "build_seq": 0,
  "boards": {
    "old,generic": {
      "version": "25.12.7-r5",
      "sysupgrade": "https://example.invalid/old.bin",
      "sha256": "0000000000000000000000000000000000000000000000000000000000000000"
    }
  }
}
EOF
python3 "$GEN_MANIFEST" --mk "$T/test.mk" --bin-dir "$T/bin" \
	--version 25.12.7-r6 --build-seq 4 --build-label r6d \
	--pages-base https://akipages.invalid \
	--release-base https://github.com/a/b/releases/download/v25.12.7-r6d \
	--out "$T/manifest.json" >/dev/null 2>&1
assert_status "generates candidate manifest" 0 "$?"
python3 - "$T/manifest.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["release"] == "25.12.7-r6", d
assert d["build_seq"] == 4, d
assert d["build_label"] == "r6d", d
assert d["base_url"].endswith("/releases/25.12.7/targets/msm89xx/msm8916"), d
b = d["boards"]["test,generic"]
assert b["version"] == "25.12.7-r6", b
assert b["build_seq"] == 4, b
assert b["build_label"] == "r6d", b
assert "/releases/download/v25.12.7-r6d/" in b["sysupgrade"], b
PY
assert_status "manifest fields and provenance match" 0 "$?"

python3 "$GEN_MANIFEST" --mk "$T/test.mk" --bin-dir "$T/bin" \
	--version 25.12.7-r5 --pages-base https://akipages.invalid \
	--release-base https://github.com/a/b/releases/download/v25.12.7-r5 \
	--out "$T/manifest-normal.json" >/dev/null 2>&1
python3 - "$T/manifest-normal.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["build_seq"] == 0, d
assert "build_label" not in d, d
assert d["boards"]["test,generic"]["build_seq"] == 0, d
PY
assert_status "normal release defaults to build_seq 0" 0 "$?"

python3 "$GEN_MANIFEST" --mk "$T/test.mk" --bin-dir "$T/bin" \
	--version 25.12.7-r6 --build-seq 1 --build-label r6a \
	--pages-base https://akipages.invalid \
	--release-base https://github.com/a/b/releases/download/v25.12.7-r6a \
	--merge "$T/prev.json" --out "$T/manifest-merge.json" >/dev/null 2>&1
python3 - "$T/manifest-merge.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert "old,generic" in d["boards"], d
assert "test,generic" in d["boards"], d
assert d["boards"]["test,generic"]["build_label"] == "r6a", d
PY
assert_status "targeted candidate merge preserves other boards" 0 "$?"

assert_status "rejects candidate suffix in --version" 1 \
	"$(python3 "$GEN_MANIFEST" --mk "$T/test.mk" --bin-dir "$T/bin" --version 25.12.7-r6d --pages-base https://x.invalid --out "$T/bad.json" >/dev/null 2>&1; echo $?)"
assert_status "rejects negative --build-seq" 1 \
	"$(python3 "$GEN_MANIFEST" --mk "$T/test.mk" --bin-dir "$T/bin" --version 25.12.7-r6 --build-seq -1 --pages-base https://x.invalid --out "$T/bad.json" >/dev/null 2>&1; echo $?)"
assert_status "rejects invalid --build-label" 1 \
	"$(python3 "$GEN_MANIFEST" --mk "$T/test.mk" --bin-dir "$T/bin" --version 25.12.7-r6 --build-label 'bad/label' --pages-base https://x.invalid --out "$T/bad.json" >/dev/null 2>&1; echo $?)"

# ---------------------------------------------------------------------------
echo '== rewrite-firmware-manifest =='
cat > "$T/candidate.json" <<'EOF'
{
  "manifest_version": 1,
  "release": "25.12.7-r6",
  "build_seq": 4,
  "build_label": "r6d",
  "base_url": "https://pages.invalid/releases/25.12.7/targets/msm89xx/msm8916",
  "boards": {
    "test,generic": {
      "version": "25.12.7-r6",
      "build_seq": 4,
      "build_label": "r6d",
      "sysupgrade": "https://github.com/a/b/releases/download/v25.12.7-r6d/image-test-sysupgrade.bin",
      "sha256": "1111111111111111111111111111111111111111111111111111111111111111",
      "min_version": "25.12.6-r1",
      "notes": "test"
    }
  }
}
EOF
python3 "$REWRITE" --in "$T/candidate.json" --out "$T/promoted.json" \
	--from-tag v25.12.7-r6d --to-tag v25.12.7-r6 --version 25.12.7-r6 \
	--require-build-seq --build-label r6d >/dev/null 2>&1
assert_status "candidate manifest rewrites cleanly" 0 "$?"
python3 - "$T/promoted.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["release"] == "25.12.7-r6", d
assert d["build_seq"] == 4 and d["build_label"] == "r6d", d
b = d["boards"]["test,generic"]
assert "/releases/download/v25.12.7-r6/" in b["sysupgrade"], b
assert "v25.12.7-r6d" not in b["sysupgrade"], b
assert b["build_seq"] == 4 and b["build_label"] == "r6d", b
PY
assert_status "promoted manifest keeps sequence/label, rewrites URL" 0 "$?"
assert_status "rejects version mismatch" 1 \
	"$(python3 "$REWRITE" --in "$T/candidate.json" --out "$T/x.json" --from-tag v25.12.7-r6d --to-tag v25.12.7-r6 --version 25.12.7-r5 --require-build-seq --build-label r6d >/dev/null 2>&1; echo $?)"
assert_status "rejects candidate without build_seq" 1 \
	"$(python3 "$REWRITE" --in "$T/prev.json" --out "$T/x.json" --from-tag v25.12.7-r5 --to-tag v25.12.7-r6 --version 25.12.7-r5 --require-build-seq --build-label r6d >/dev/null 2>&1; echo $?)"
assert_status "rejects wrong candidate label" 1 \
	"$(python3 "$REWRITE" --in "$T/candidate.json" --out "$T/x.json" --from-tag v25.12.7-r6d --to-tag v25.12.7-r6 --version 25.12.7-r6 --require-build-seq --build-label r6c >/dev/null 2>&1; echo $?)"
python3 - "$T/candidate.json" "$T/foreign.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
d["boards"]["test,generic"]["sysupgrade"] = "https://github.com/a/b/releases/download/v25.12.7-r5/image.bin"
json.dump(d, open(sys.argv[2], "w"))
PY
assert_status "rejects unre-written foreign board URL" 1 \
	"$(python3 "$REWRITE" --in "$T/foreign.json" --out "$T/x.json" --from-tag v25.12.7-r6d --to-tag v25.12.7-r6 --version 25.12.7-r6 --require-build-seq --build-label r6d >/dev/null 2>&1; echo $?)"
python3 - "$T/candidate.json" "$T/mismatch.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
d["boards"]["test,generic"]["build_seq"] = 3
json.dump(d, open(sys.argv[2], "w"))
PY
assert_status "rejects board build_seq disagreeing with manifest" 1 \
	"$(python3 "$REWRITE" --in "$T/mismatch.json" --out "$T/x.json" --from-tag v25.12.7-r6d --to-tag v25.12.7-r6 --version 25.12.7-r6 --require-build-seq --build-label r6d >/dev/null 2>&1; echo $?)"

# ---------------------------------------------------------------------------
echo '== firmware-upgrade ordering and hotfix gating =='
cat > "$T/release-r6" <<'EOF'
DISTRIB_RELEASE='25.12.7-r6'
DISTRIB_REVISION='r6'
EOF
cat > "$T/release-r3" <<'EOF'
DISTRIB_RELEASE='25.12.7-r3'
DISTRIB_REVISION='r3'
EOF
cat > "$T/build-1" <<'EOF'
BUILD_VERSION='25.12.7-r6'
BUILD_LABEL='r6a'
BUILD_SEQ='1'
EOF
cat > "$T/build-4" <<'EOF'
BUILD_VERSION='25.12.7-r6'
BUILD_LABEL='r6d'
BUILD_SEQ='4'
EOF

(
	export FIRMWARE_UPGRADE_SOURCE_ONLY=1
	export FIRMWARE_RELEASE_FILE="$T/release-r6"
	export FIRMWARE_BUILD_FILE="$T/build-1"
	. "$FWUP"
	version_greater 25.12.7-r6 25.12.7-r5 || exit 11
	version_greater 25.12.7-r6 25.12.7-r6 && exit 12
	version_greater 25.12.7-r7 25.12.7-r6 || exit 13
	build_is_newer 25.12.7-r6 4 25.12.7-r6 1 || exit 14
	build_is_newer 25.12.7-r6 4 25.12.7-r6 4 && exit 15
	build_is_newer 25.12.7-r6 4 25.12.7-r6 5 && exit 16
	build_is_newer 25.12.7-r7 0 25.12.7-r6 4 || exit 17
	[ "$(current_build_seq)" = 1 ] || exit 18
	[ "$(current_build_label)" = r6a ] || exit 19
	( BUILD_FILE="$T/missing"; current_build_seq ) | grep -qx 0 || exit 20
	exit 0
) >/dev/null 2>&1
assert_status "version first, build_seq second ordering" 0 "$?"

# Minimal jsonfilter/wget/logger/uci stubs for the actual CLI.
mkdir -p "$T/binpath"
cat > "$T/binpath/logger" <<'EOF'
#!/bin/sh
exit 0
EOF
cat > "$T/binpath/uci" <<'EOF'
#!/bin/sh
case "$*" in
  *"firmware.board"*) echo "test,generic" ;;
  *) exit 1 ;;
esac
EOF
cat > "$T/binpath/apk" <<'EOF'
#!/bin/sh
exit 0
EOF
cat > "$T/binpath/wget" <<'EOF'
#!/bin/sh
# Called as: wget -q -O - URL
case "$*" in
  *"hotfix.json"*) cat "$TEST_HOTFIX" ;;
  *"-O -"*) cat "$TEST_MANIFEST" ;;
  *) exit 1 ;;
esac
EOF
cat > "$T/binpath/jsonfilter" <<'PY'
#!/usr/bin/env python3
import json, re, sys
args = sys.argv[1:]
expr = None
path = None
i = 0
while i < len(args):
    if args[i] == "-e" and i + 1 < len(args):
        expr = args[i+1]; i += 2; continue
    if args[i] == "-i" and i + 1 < len(args):
        path = args[i+1]; i += 2; continue
    i += 1
if expr is None:
    sys.exit(2)
data = json.load(open(path)) if path else json.load(sys.stdin)
try:
    m = re.match(r"@\.boards\['([^']+)'\]\.([A-Za-z0-9_]+)$", expr)
    if m:
        val = data["boards"][m.group(1)][m.group(2)]
    elif expr == "@.build_seq":
        val = data.get("build_seq", "")
    elif expr == "@.hotfixes[*].id":
        for h in data.get("hotfixes", []):
            print(h["id"])
        sys.exit(0)
    elif re.match(r"^@\.hotfixes\[(\d+)\]\.([a-z]+)$", expr):
        m = re.match(r"^@\.hotfixes\[(\d+)\]\.([a-z]+)$", expr)
        val = data["hotfixes"][int(m.group(1))][m.group(2)]
    elif re.match(r"^@\.hotfixes\[(\d+)\]\.restart\[\*\]$", expr):
        m = re.match(r"^@\.hotfixes\[(\d+)\]\.restart\[\*\]$", expr)
        for x in data["hotfixes"][int(m.group(1))].get("restart", []):
            print(x)
        sys.exit(0)
    else:
        sys.exit(3)
    if val is None:
        sys.exit(1)
    print(val)
except Exception:
    sys.exit(1)
PY
chmod +x "$T/binpath/logger" "$T/binpath/uci" "$T/binpath/apk" "$T/binpath/wget" "$T/binpath/jsonfilter"

cat > "$T/manifest.json" <<'EOF'
{
  "manifest_version": 1,
  "release": "25.12.7-r6",
  "build_seq": 4,
  "build_label": "r6d",
  "boards": {
    "test,generic": {
      "version": "25.12.7-r6",
      "build_seq": 4,
      "build_label": "r6d",
      "sysupgrade": "https://example.invalid/image.bin",
      "sha256": "2222222222222222222222222222222222222222222222222222222222222222",
      "size": 123,
      "min_version": "25.12.6-r1",
      "notes": "r6"
    }
  }
}
EOF
cat > "$T/hotfix.json" <<'EOF'
{
  "build": "25.12.7-r6",
  "build_seq": 4,
  "hotfixes": [
    {
      "id": "2099-01-01-foo",
      "package": "foo",
      "version": "1.0-r2",
      "title": "fix foo",
      "restart": []
    }
  ]
}
EOF

run_check() { # run_check <release-file> <build-file> <expect available>
	local rel=$1 build=$2 want=$3 out got
	out="$(
		PATH="$T/binpath:$PATH" \
		FIRMWARE_RELEASE_FILE="$rel" FIRMWARE_BUILD_FILE="$build" \
		FIRMWARE_MANIFEST_URL="https://example.invalid/firmware.json" \
		TEST_MANIFEST="$T/manifest.json" TEST_HOTFIX="$T/hotfix.json" \
		sh "$FWUP" check 2>/dev/null
	)"
	got="$(printf '%s' "$out" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("available"))' 2>/dev/null)"
	assert_eq "check available=$want for $(basename "$rel")/$(basename "$build")" "$want" "$got"
}

run_check "$T/release-r6" "$T/build-1" 1
run_check "$T/release-r6" "$T/build-4" 0
run_check "$T/release-r3" "$T/none" 1

# The earlier candidate must report latest build_seq/label so UI and upgrade
# ordering can see why an equal-version update is offered.
out="$(
	PATH="$T/binpath:$PATH" FIRMWARE_RELEASE_FILE="$T/release-r6" \
	FIRMWARE_BUILD_FILE="$T/build-1" \
	FIRMWARE_MANIFEST_URL="https://example.invalid/firmware.json" \
	TEST_MANIFEST="$T/manifest.json" TEST_HOTFIX="$T/hotfix.json" \
	sh "$FWUP" check 2>/dev/null
)"
python3 - "$out" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["current_build_seq"] == 1 and d["latest_build_seq"] == 4, d
assert d["current_build_label"] == "r6a" and d["latest_build_label"] == "r6d", d
PY
assert_status "check JSON exposes candidate provenance" 0 "$?"

run_hotfix_check() { # run_hotfix_check <build-file> <hotfix-file> <want count>
	local build=$1 hot=$2 want=$3 out got
	out="$(
		PATH="$T/binpath:$PATH" FIRMWARE_RELEASE_FILE="$T/release-r6" \
		FIRMWARE_BUILD_FILE="$build" \
		TEST_MANIFEST="$T/manifest.json" TEST_HOTFIX="$hot" \
		sh "$FWUP" hotfix check 2>/dev/null
	)"
	got="$(printf '%s' "$out" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("count"))' 2>/dev/null)"
	assert_eq "hotfix count=$want for $(basename "$build")/$(basename "$hot")" "$want" "$got"
}

run_hotfix_check "$T/build-1" "$T/hotfix.json" 0
run_hotfix_check "$T/build-4" "$T/hotfix.json" 1
python3 - "$T/hotfix.json" "$T/hotfix-no-seq.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); d.pop("build_seq", None)
json.dump(d, open(sys.argv[2], "w"))
PY
run_hotfix_check "$T/build-1" "$T/hotfix-no-seq.json" 1

# ---------------------------------------------------------------------------
echo '== workflow wiring =='
WF_BUILD="$ROOT/.github/workflows/build-and-release.yml"
WF_PROMOTE="$ROOT/.github/workflows/promote-release.yml"
WF_PUBLISH="$ROOT/.github/workflows/publish-package.yml"
WF_KMOD="$ROOT/.github/workflows/publish-kmod.yml"
SCHEMA="$ROOT/packages/msm89xx-firmware-upgrade/root/usr/share/firmware-upgrade/firmware.schema.json"
assert_contains "build workflow accepts candidate_label" 'candidate_label:' "$WF_BUILD"
assert_contains "build workflow accepts build_seq" 'build_seq:' "$WF_BUILD"
assert_contains "build workflow stamps BUILD_SEQ into images" 'BUILD_SEQ: ${{ needs.setup.outputs.build_seq }}' "$WF_BUILD"
assert_contains "build workflow passes manifest build_seq" '--build-seq "$BUILD_SEQ"' "$WF_BUILD"
assert_contains "build workflow isolates stage feed" 'releases/${DIR}' "$WF_BUILD"
assert_contains "build workflow title uses stage version" 'stage_version' "$WF_BUILD"
assert_contains "candidate builds stay full-board" 'candidate builds must build every board' "$WF_BUILD"
assert_contains "promote workflow rewrites manifest URLs" 'rewrite-firmware-manifest.py' "$WF_PROMOTE"
assert_contains "promote workflow requires candidate build_seq" '--require-build-seq' "$WF_PROMOTE"
assert_contains "promote workflow moves release tag" '--tag "$FINAL_TAG"' "$WF_PROMOTE"
assert_contains "promote workflow preserves exact feed" 'EXACT="releases/${VERSION}"' "$WF_PROMOTE"
assert_contains "publish workflow rejects non-production version" 'published production manifest is' "$WF_PUBLISH"
assert_contains "publish workflow publishes build_seq in hotfix.json" 'build_seq: $seq' "$WF_PUBLISH"
assert_contains "publish workflow defaults ordinary packages to scope=all" $'        default: all' "$WF_PUBLISH"
assert_contains "publish workflow enforces target pkg_release high-water" 'must be above the published high-water mark' "$WF_PUBLISH"
assert_contains "publish workflow passes hotfix title via env" 'HOTFIX_TITLE: ${{ inputs.hotfix_title }}' "$WF_PUBLISH"
assert_contains "publish workflow invalidates feed reuse manifest" 'feed-manifest-invalidate.py' "$WF_PUBLISH"
assert_contains "publish-kmod preserves per-destination target index" 'target-reindex' "$WF_KMOD"
assert_contains "publish-kmod invalidates feed reuse manifest" 'feed-manifest-invalidate.py' "$WF_KMOD"
assert_contains "publish-package shares gh-pages concurrency group" 'group: release-build' "$WF_PUBLISH"
assert_contains "publish-kmod shares gh-pages concurrency group" 'group: release-build' "$WF_KMOD"
assert_contains "schema documents build_seq" '"build_seq"' "$SCHEMA"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ] || exit 1

# ---------------------------------------------------------------------------
if [ "$SELF_CHECK" -eq 1 ]; then
	echo
	echo '== self-check (mutants must be caught) =='
	mutant() { # <name> <base-script> <sed-expr> <env-var>
		local name=$1 script=$2 expr=$3 var=$4 file
		file=$(mktemp /tmp/release-mutant.XXXXXX)
		sed "$expr" "$script" > "$file"
		if [ ! -s "$file" ] || cmp -s "$script" "$file"; then
			bad "$name (mutant did not modify script)"
			rm -f "$file"
			return
		fi
		if env "$var=$file" bash "$0" >/dev/null 2>&1; then
			bad "$name (mutant survived)"
		else
			ok "$name caught"
		fi
		rm -f "$file"
	}
	mutant "build metadata ignores build_seq" "$WRITE_META" \
		"s/^BUILD_SEQ=/BUILD_SEX=/" WRITE_META_SCRIPT
	mutant "promotion rewrite leaves candidate URLs" "$REWRITE" \
		"s/url = url.replace(old_prefix, new_prefix, 1)/url = url/" REWRITE_MANIFEST_SCRIPT
	mutant "candidate ordering inverted" "$FWUP" \
		's/\[ "\$lseq" -gt "\$cseq" \]/[ "$lseq" -lt "$cseq" ]/' FIRMWARE_UPGRADE_SCRIPT
	mutant "hotfix sequence gate disabled" "$FWUP" \
		's/if \[ "\$hseq" -gt 0 \] && \[ "\$lseq" -lt "\$hseq" \]; then/if false; then/' FIRMWARE_UPGRADE_SCRIPT

	printf '\n%d passed, %d failed\n' "$pass" "$fail"
	[ "$fail" -eq 0 ] || exit 1
fi
