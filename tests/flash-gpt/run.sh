#!/usr/bin/env bash
# Tests for the GPT selection in msm89xx/image/flash.sh.
#
# flash.sh is a 1000-line flashing script with no way to run it without a
# device, so the suite sources it with FLASH_LIB_ONLY=1 (everything defined,
# main not called) and drives select_gpt / flash_gpt against a stub edl and
# hand-built GPT images. No device, no root, no EDL.
#
#   bash tests/flash-gpt/run.sh [--self-check]
#
# --self-check mutates flash.sh and requires the suite to notice.

set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
FLASH="${FLASH:-$ROOT/msm89xx/image/flash.sh}"
MK="${MK:-$ROOT/msm89xx/image/msm8916.mk}"
RELEASE="${RELEASE:-$ROOT/.github/workflows/build-and-release.yml}"

PASS=0
FAIL=0

ok()  { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; return 0; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$1"; [ $# -gt 1 ] && printf '       %s\n' "$2"; return 0; }

setup() {
    TMP="$(mktemp -d)"
    trap 'rm -rf "$TMP"' EXIT
    mkdir -p "$TMP/bin" "$TMP/img"

    export PATH="$TMP/bin:$PATH"
    export EDL_CALLS="$TMP/edl-calls"
    export EDL_DUMP="$TMP/edl-dump"
    : > "$EDL_CALLS"

    printf 'sectors:0x748000\np13 boot\np14 rootfs\np15 rootfs_data\np16 misc\np17 recovery\n' > "$TMP/dump-gated"
    printf 'sectors:0x748000\np13 boot\np14 rootfs\np15 rootfs_data\n' > "$TMP/dump-ungated"
    printf 'sectors:0x710000\np13 boot\np14 rootfs\np15 rootfs_data\np16 misc\np17 recovery\n' > "$TMP/dump-small"

    cat > "$TMP/bin/edl" <<'EOF'
#!/bin/sh
echo "$*" >> "$EDL_CALLS"
case "$1" in
    ws)       exit 0 ;;
    getstorageinfo)
              if [ -n "${EDL_BOARD:-}" ]; then echo "board: $EDL_BOARD"; fi
              exit 0 ;;
    r)        if [ -n "${FAKE_DEVICE:-}" ]; then
                  cp "$FAKE_DEVICE/$2.bin" "$3" 2>/dev/null || exit 1
              fi
              exit 0 ;;
    printgpt) cat "$EDL_DUMP" ;;
    *)        exit 0 ;;
esac
EOF
    chmod +x "$TMP/bin/edl"

    make_radio "$TMP/dev-a" dev-a
    make_radio "$TMP/dev-b" dev-b
}

# A GPT image is only ever read for the backup-header LBA at byte 544, so the
# fixture is a sparse file with that one field set.
make_gpt() {
    python3 - "$1" "$2" <<'PY'
import struct, sys
path, sectors = sys.argv[1], int(sys.argv[2])
blob = bytearray(70 * 512)
struct.pack_into("<Q", blob, 544, sectors - 1)
open(path, "wb").write(blob)
PY
}

# Run select_gpt in a subshell: it calls die(), which exits, and flash.sh sets
# -euo pipefail, which must not leak into the suite.
run_select() {
    local dir="$1" dump="$2" token="$3" gpt="$4"
    (
        cd "$dir" || exit 99
        FLASH_LIB_ONLY=1 . "$FLASH"
        BOARD_TOKEN="$token"
        GPT_DUMP="$dump"
        gpt_path="$gpt"
        select_gpt
        printf 'PICKED %s %s\n' "$TOT_SECTORS" "$(basename "$gpt_path")"
    ) 2>&1
}

# --- select_gpt --------------------------------------------------------------

t_exact() {
    local d="$TMP/img" out
    make_gpt "$d/ufi003-squashfs-gpt_both0.bin" 7634944
    out=$(run_select "$d" "sectors:0x748000" "ufi003" "$d/ufi003-squashfs-gpt_both0.bin")
    case "$out" in
    *"PICKED 7634944 ufi003-squashfs-gpt_both0.bin"*)
        ok "an exact match is used as is" ;;
    *)  bad "an exact match is used as is" "$out" ;;
    esac
    case "$out" in
    *"before the end of the medium"*)
        bad "an exact match does not warn about unused space" "$out" ;;
    *)  ok "an exact match does not warn about unused space" ;;
    esac
}

t_device_larger() {
    local d="$TMP/img" out
    out=$(run_select "$d" "sectors:0x7A1200" "ufi003" "$d/ufi003-squashfs-gpt_both0.bin")
    case "$out" in
    *"PICKED 7634944"*) ok "a larger device keeps the table and says so" ;;
    *) bad "a larger device keeps the table and says so" "$out" ;;
    esac
    case "$out" in
    *"before the end of the medium"*) ok "the unused tail is reported" ;;
    *) bad "the unused tail is reported" "$out" ;;
    esac
}

t_refuse() {
    local d="$TMP/img" out rc
    out=$(run_select "$d" "sectors:0x710000" "ufi003" "$d/ufi003-squashfs-gpt_both0.bin"); rc=$?
    [ "$rc" -ne 0 ] && ok "a table that does not fit is refused" \
        || bad "a table that does not fit is refused" "rc=$rc $out"
    case "$out" in
    *"7405568"*"7634944"*) ok "the refusal names both sector counts" ;;
    *) bad "the refusal names both sector counts" "$out" ;;
    esac
}

t_fallback() {
    local d="$TMP/img" out
    make_gpt "$d/ufi003-squashfs-gpt-7405568.bin" 7405568
    out=$(run_select "$d" "sectors:0x710000" "ufi003" "$d/ufi003-squashfs-gpt_both0.bin")
    case "$out" in
    *"PICKED 7405568 ufi003-squashfs-gpt-7405568.bin"*)
        ok "the smaller table in the same directory is used" ;;
    *)  bad "the smaller table in the same directory is used" "$out" ;;
    esac
}

t_largest_fits() {
    local d="$TMP/img2" out
    mkdir -p "$d"
    make_gpt "$d/ufi003-squashfs-gpt_both0.bin" 7634944
    make_gpt "$d/ufi003-squashfs-gpt-7000000.bin" 7000000
    out=$(run_select "$d" "sectors:0x7270E0" "ufi003" "$d/ufi003-squashfs-gpt_both0.bin")
    case "$out" in
    *"PICKED 7000000"*) ok "the largest table that fits wins" ;;
    *)                  bad "the largest table that fits wins" "$out" ;;
    esac
}

t_board_filter() {
    local d="$TMP/img3" out rc
    mkdir -p "$d"
    make_gpt "$d/ufi003-squashfs-gpt_both0.bin" 7634944
    make_gpt "$d/otherboard-squashfs-gpt_both0.bin" 7000000
    out=$(run_select "$d" "sectors:0x710000" "ufi003" "$d/ufi003-squashfs-gpt_both0.bin"); rc=$?
    [ "$rc" -ne 0 ] && ok "another board's table is never used" \
        || bad "another board's table is never used" "rc=$rc $out"
}

t_no_sectors() {
    local d="$TMP/img" out rc
    out=$(run_select "$d" "no sector count here" "ufi003" "$d/ufi003-squashfs-gpt_both0.bin"); rc=$?
    [ "$rc" -ne 0 ] && ok "a dump without a sector count is refused" \
        || bad "a dump without a sector count is refused" "rc=$rc $out"
    case "$out" in
    *"will not guess"*) ok "the refusal says it will not guess" ;;
    *) bad "the refusal says it will not guess" "$out" ;;
    esac
}

# --- flash_gpt ---------------------------------------------------------------

run_flash_gpt() {
    local dump="$1"
    (
        cd "$TMP/img" || exit 99
        FLASH_LIB_ONLY=1 . "$FLASH"
        gpt_path="$TMP/img/ufi003-squashfs-gpt_both0.bin"
        TOT_SECTORS=7634944
        EDL_DUMP="$dump"
        : > "$EDL_CALLS"
        flash_gpt
        echo "FLASHED"
    ) 2>&1
}

t_flash_gpt_ok() {
    local out
    printf 'sectors:0x748000\np13 boot\np14 rootfs\n' > "$TMP/dump-ok"
    out=$(run_flash_gpt "$TMP/dump-ok")
    case "$out" in
    *FLASHED*) ok "a table that lands verifies clean" ;;
    *) bad "a table that lands verifies clean" "$out" ;;
    esac
    [ "$(grep -c '^ws ' "$EDL_CALLS")" = "3" ] && ok "three raw writes are issued" \
        || bad "three raw writes are issued" "$(cat "$EDL_CALLS")"
}

t_flash_gpt_no_rootfs() {
    local out rc
    printf 'sectors:0x748000\np13 boot\n' > "$TMP/dump-norootfs"
    out=$(run_flash_gpt "$TMP/dump-norootfs"); rc=$?
    [ "$rc" -ne 0 ] && ok "a table that did not land is caught" \
        || bad "a table that did not land is caught" "rc=$rc $out"
}

t_flash_gpt_short() {
    local out rc
    printf 'sectors:0x710000\np13 boot\np14 rootfs\n' > "$TMP/dump-short"
    out=$(run_flash_gpt "$TMP/dump-short"); rc=$?
    [ "$rc" -ne 0 ] && ok "a medium shorter than the table is caught" \
        || bad "a medium shorter than the table is caught" "rc=$rc $out"
}

# --- MF601 bootloader gate ---------------------------------------------------

run_verify_mbn() { # <token> <firmware-dir>
    local token="$1" dir="$2"
    (
        cd "$TMP" || exit 99
        FLASH_LIB_ONLY=1 . "$FLASH"
        BOARD_TOKEN="$token"
        firmware_dir="$dir"
        verify_mbn
        echo "VERIFIED"
    ) 2>&1
}

run_flash_bootloader() { # <token> <firmware-dir> [workdir]
    local token="$1" dir="$2" wd="${3:-$TMP}"
    (
        cd "$wd" || exit 99
        FLASH_LIB_ONLY=1 . "$FLASH"
        BOARD_TOKEN="$token"
        firmware_dir="$dir"
        : > "$EDL_CALLS"
        flash_bootloader
        echo "FLASHED"
    ) 2>&1
}

run_backup_stock() { # <workdir> <fake-device-dir>
    local dir="$1" dev="$2"
    (
        cd "$dir" || exit 99
        FLASH_LIB_ONLY=1 . "$FLASH"
        BOARD_TOKEN=mifib-v12
        export FAKE_DEVICE="$dev"
        backup_stock_bootloader
    ) 2>&1
}

run_flash_bootloader_only() { # <firmware-dir>
    local dir="$1"
    (
        cd "$TMP" || exit 99
        FLASH_LIB_ONLY=1 . "$FLASH"
        firmware_dir="$dir"
        : > "$EDL_CALLS"
        flash_bootloader_only
        echo "FLASHED"
    ) 2>&1
}

run_backup_stock_db() { # <workdir> <fake-device-dir>
    local dir="$1" dev="$2"
    (
        cd "$dir" || exit 99
        FLASH_LIB_ONLY=1 . "$FLASH"
        BOARD_TOKEN=mifib-v12
        export FAKE_DEVICE="$dev"
        DRAGONBOARD_SBL1_BYTES=8
        DRAGONBOARD_SBL1_SHA256=$(printf '\177ELFDBs1' | sha256sum | awk '{print $1}')
        DRAGONBOARD_RPM_BYTES=8
        DRAGONBOARD_RPM_SHA256=$(printf '\177ELFDBrp' | sha256sum | awk '{print $1}')
        backup_stock_bootloader
    ) 2>&1
}

run_inspect_current() { # <fake-device-dir>
    local dev="$1"
    (
        cd "$TMP" || exit 99
        FLASH_LIB_ONLY=1 . "$FLASH"
        export FAKE_DEVICE="$dev"
        DRAGONBOARD_SBL1_BYTES=8
        DRAGONBOARD_SBL1_SHA256=$(printf '\177ELFDBs1' | sha256sum | awk '{print $1}')
        DRAGONBOARD_RPM_BYTES=8
        DRAGONBOARD_RPM_SHA256=$(printf '\177ELFDBrp' | sha256sum | awk '{print $1}')
        : > "$EDL_CALLS"
        inspect_current_sbl1_rpm
    ) 2>&1
}

t_bootloader_stock_gate() {
    local d="$TMP/fw-stock" w="$TMP/w-fw-stock" out rc token
    mkdir -p "$d" "$w/saved"
    for p in aboot hyp tz; do printf 'mbn-%s\n' "$p" > "$d/$p.mbn"; done
    printf 'stock-sbl1\n' > "$w/saved/sbl1.bin"
    printf 'stock-rpm\n'  > "$w/saved/rpm.bin"

    for token in mf601stc-v02 mifib-v12 hmuf02v5 ufi001b; do
        out=$(run_verify_mbn "$token" "$d"); rc=$?
        [ "$rc" -eq 0 ] && grep -q VERIFIED <<<"$out" \
            && ok "$token verifies with only aboot/hyp/tz" \
            || bad "$token verifies with only aboot/hyp/tz" "rc=$rc $out"
    done

    out=$(run_flash_bootloader mifib-v12 "$d" "$w"); rc=$?
    [ "$rc" -eq 0 ] && grep -q FLASHED <<<"$out" \
        && ok "bootloader flash succeeds without DragonBoard sbl1/rpm files" \
        || bad "bootloader flash succeeds without DragonBoard sbl1/rpm files" "rc=$rc $out"
    grep -q '^w aboot ' "$EDL_CALLS" && grep -q '^w hyp ' "$EDL_CALLS" \
        && grep -q '^w tz ' "$EDL_CALLS" \
        && ok "bootloader flash writes aboot, hyp and tz" \
        || bad "bootloader flash writes aboot, hyp and tz" "$(cat "$EDL_CALLS")"
    grep -qx 'w rpm saved/rpm.bin' "$EDL_CALLS" \
        && grep -qx 'w sbl1 saved/sbl1.bin' "$EDL_CALLS" \
        && ok "bootloader flash writes back the saved stock sbl1 and rpm" \
        || bad "bootloader flash writes back the saved stock sbl1 and rpm" "$(cat "$EDL_CALLS")"
    if grep -qE '^w (rpm|sbl1) .*(rpm|sbl1)\.mbn' "$EDL_CALLS"; then
        bad "bootloader flash never writes DragonBoard sbl1/rpm blobs" "$(cat "$EDL_CALLS")"
    else
        ok "bootloader flash never writes DragonBoard sbl1/rpm blobs"
    fi
    grep -q 'restoring stock sbl1 and rpm saved from this device' <<<"$out" \
        && ok "bootloader flash says the saved stock sbl1/rpm are restored" \
        || bad "bootloader flash says the saved stock sbl1/rpm are restored" "$out"

    rm -f "$w/saved/rpm.bin"
    out=$(run_flash_bootloader mifib-v12 "$d" "$w"); rc=$?
    [ "$rc" -ne 0 ] \
        && ok "bootloader flash refuses without a saved stock rpm" \
        || bad "bootloader flash refuses without a saved stock rpm" "rc=$rc $out"

    # Even if a DragonBoard rpm/sbl1 is present, only the saved stock copy is
    # written; the firmware directory must not override it.
    printf 'stock-rpm\n' > "$w/saved/rpm.bin"
    printf 'dragonboard-rpm\n' > "$d/rpm.mbn"
    printf 'dragonboard-sbl1\n' > "$d/sbl1.mbn"
    : > "$EDL_CALLS"
    out=$(run_flash_bootloader hmuf02v5 "$d" "$w"); rc=$?
    [ "$rc" -eq 0 ] && grep -qx 'w rpm saved/rpm.bin' "$EDL_CALLS" \
        && grep -qx 'w sbl1 saved/sbl1.bin' "$EDL_CALLS" \
        && ok "any board restores saved sbl1/rpm even when DragonBoard files exist" \
        || bad "any board restores saved sbl1/rpm even when DragonBoard files exist" "rc=$rc $(cat "$EDL_CALLS")"

    rm -f "$d/tz.mbn"
    out=$(run_verify_mbn mifib-v12 "$d"); rc=$?
    [ "$rc" -ne 0 ] \
        && ok "bootloader verify still requires the tz replacement" \
        || bad "bootloader verify still requires the tz replacement" "rc=$rc $out"
}

t_stock_bootloader_backup() {
    local dev="$TMP/dev-stock" baddev="$TMP/dev-stock-bad" w="$TMP/w-stock" w2="$TMP/w-stock-bad" out rc
    mkdir -p "$dev" "$baddev" "$w" "$w2"
    printf '\177ELFstock-sbl1\n' > "$dev/sbl1.bin"
    printf '\177ELFstock-rpm\n'  > "$dev/rpm.bin"
    printf 'not-an-elf\n'        > "$baddev/sbl1.bin"
    printf '\177ELFstock-rpm\n'  > "$baddev/rpm.bin"

    out=$(run_backup_stock "$w" "$dev"); rc=$?
    [ "$rc" -eq 0 ] && [[ -s "$w/saved/sbl1.bin" ]] && [[ -s "$w/saved/rpm.bin" ]] \
        && cmp -s "$dev/sbl1.bin" "$w/saved/sbl1.bin" \
        && cmp -s "$dev/rpm.bin" "$w/saved/rpm.bin" \
        && ok "a board backs up stock sbl1/rpm before repartitioning" \
        || bad "a board backs up stock sbl1/rpm before repartitioning" "rc=$rc $out"
    : > "$EDL_CALLS"
    out=$(run_backup_stock "$w" "$dev"); rc=$?
    [ "$rc" -eq 0 ] && grep -q 'Reusing saved/sbl1.bin' <<<"$out" \
        && grep -q 'Reusing saved/rpm.bin' <<<"$out" \
        && [ ! -s "$EDL_CALLS" ] \
        && ok "a board reuses the saved stock sbl1/rpm on a rerun" \
        || bad "a board reuses the saved stock sbl1/rpm on a rerun" "rc=$rc $out"

    out=$(run_backup_stock "$w2" "$baddev"); rc=$?
    [ "$rc" -ne 0 ] && [[ ! -e "$w2/saved/sbl1.bin" ]] \
        && ok "a board rejects a non-ELF sbl1 backup before repartitioning" \
        || bad "a board rejects a non-ELF sbl1 backup before repartitioning" "rc=$rc $out"
}

t_bootloader_update_mode() {
    local d="$TMP/bootloader-mode" out rc
    mkdir -p "$d"
    printf 'placeholder\n' > "$d/msm8916-openwrt-msm89xx-msm8916-generic-mifib-v12-firmware.zip"
    printf 'placeholder\n' > "$d/recovery-mifib-v12.img"
    out=$(run_flash_mode "$d" bootloader "$TMP/dump-gated"); rc=$?
    [ "$rc" = 0 ] && grep -q '^milestone:flash_bootloader_only' <<<"$out" \
        && ok "bootloader mode updates only the bootloader" \
        || bad "bootloader mode updates only the bootloader" "rc=$rc $out"
    if grep -qE '^milestone:(backup_stock_bootloader|flash_gpt|zero_misc|flash_boot_rootfs|wipe_rootfs_data)' <<<"$out"; then
        bad "bootloader mode skips GPT, radio, boot/rootfs and overlay steps" "$out"
    else
        ok "bootloader mode skips GPT, radio, boot/rootfs and overlay steps"
    fi
    grep -qx 'w recovery ./recovery-mifib-v12.img' "$EDL_CALLS" \
        && ok "bootloader mode refreshes recovery when present" \
        || bad "bootloader mode refreshes recovery when present" "$(cat "$EDL_CALLS")"
    if grep -qE '^w (boot|rootfs|sbl1|rpm|aboot|hyp|tz) ' "$EDL_CALLS"; then
        bad "bootloader mode never writes boot, rootfs or sbl1/rpm itself" "$(cat "$EDL_CALLS")"
    else
        ok "bootloader mode never writes boot, rootfs or sbl1/rpm itself"
    fi
    if grep -qE '^ws ' "$EDL_CALLS"; then
        bad "bootloader mode makes no raw sector writes" "$(cat "$EDL_CALLS")"
    else
        ok "bootloader mode makes no raw sector writes"
    fi
}

t_bootloader_only_writes() {
    local d="$TMP/fw-only" out rc
    mkdir -p "$d"
    for p in aboot hyp tz; do printf 'payload-%s\n' "$p" > "$d/$p.mbn"; done
    out=$(run_flash_bootloader_only "$d"); rc=$?
    [ "$rc" = 0 ] && grep -q FLASHED <<<"$out" \
        && ok "bootloader-only helper succeeds" \
        || bad "bootloader-only helper succeeds" "rc=$rc $out"
    [ "$(grep -c '^w ' "$EDL_CALLS")" = "3" ] \
        && grep -q '^w aboot ' "$EDL_CALLS" \
        && grep -q '^w hyp ' "$EDL_CALLS" \
        && grep -q '^w tz ' "$EDL_CALLS" \
        && ok "bootloader-only helper writes exactly aboot, hyp and tz" \
        || bad "bootloader-only helper writes exactly aboot, hyp and tz" "$(cat "$EDL_CALLS")"
    if grep -qE '^w (sbl1|rpm) ' "$EDL_CALLS"; then
        bad "bootloader-only helper never writes sbl1 or rpm" "$(cat "$EDL_CALLS")"
    else
        ok "bootloader-only helper never writes sbl1 or rpm"
    fi
}

t_dragonboard_detection() {
    local dev="$TMP/dev-db" vendor="$TMP/dev-stock-simple" w="$TMP/w-db" w2="$TMP/w-simple" out rc
    mkdir -p "$dev" "$vendor" "$w" "$w2"
    printf '\177ELFDBs1padding\n' > "$dev/sbl1.bin"
    printf '\177ELFDBrppadding\n' > "$dev/rpm.bin"
    printf '\177ELFstock-sbl1\n' > "$vendor/sbl1.bin"
    printf '\177ELFstock-rpm\n'  > "$vendor/rpm.bin"

    out=$(run_backup_stock_db "$w" "$dev"); rc=$?
    [ "$rc" -ne 0 ] && grep -qi 'matches the DragonBoard' <<<"$out" \
        && ok "migrate refuses to treat a DragonBoard sbl1/rpm as stock" \
        || bad "migrate refuses to treat a DragonBoard sbl1/rpm as stock" "rc=$rc $out"
    grep -q 'mode bootloader' <<<"$out" \
        && ok "the DragonBoard refusal points at bootloader mode" \
        || bad "the DragonBoard refusal points at bootloader mode" "$out"

    : > "$EDL_CALLS"
    out=$(run_inspect_current "$dev"); rc=$?
    [ "$rc" = 0 ] && grep -q 'Current sbl1 matches the DragonBoard' <<<"$out" \
        && grep -q 'Current rpm matches the DragonBoard' <<<"$out" \
        && ok "bootloader mode detects an old DragonBoard sbl1/rpm" \
        || bad "bootloader mode detects an old DragonBoard sbl1/rpm" "rc=$rc $out"
    grep -q 'does NOT write sbl1 or rpm' <<<"$out" \
        && ok "the warning says bootloader mode leaves sbl1/rpm untouched" \
        || bad "the warning says bootloader mode leaves sbl1/rpm untouched" "$out"
    if grep -qE '^w ' "$EDL_CALLS"; then
        bad "inspection is read-only" "$(cat "$EDL_CALLS")"
    else
        ok "inspection is read-only"
    fi

    out=$(run_inspect_current "$vendor"); rc=$?
    [ "$rc" = 0 ] && grep -q 'do not match the known DragonBoard' <<<"$out" \
        && ok "bootloader mode recognizes non-DragonBoard sbl1/rpm" \
        || bad "bootloader mode recognizes non-DragonBoard sbl1/rpm" "rc=$rc $out"

    out=$(run_backup_stock "$w2" "$vendor"); rc=$?
    [ "$rc" = 0 ] && grep -q 'Stock bootloader backup complete' <<<"$out" \
        && ok "migration still saves non-DragonBoard stock sbl1/rpm" \
        || bad "migration still saves non-DragonBoard stock sbl1/rpm" "rc=$rc $out"
}

# --- radio backup ownership --------------------------------------------------

# A fake device: the 7 radio partitions, each tagged so a mismatch is visible.
make_radio() { # <dir> <tag>
    local d="$1" t="$2" n
    mkdir -p "$d"
    for n in fsc fsg modemst1 modemst2 modem persist sec; do
        printf '%s-%s\n' "$t" "$n" > "$d/$n.bin"
    done
}

# Run backup_radio in a subshell, with "edl r" serving <fake-device>/<part>.
run_backup() { # <workdir> <fake-device-dir|""> [refresh] [device-name]
    local dir="$1" dev="$2" refresh="${3:-false}" name="${4:-}"
    (
        cd "$dir" || exit 99
        FLASH_LIB_ONLY=1 . "$FLASH"
        export FAKE_DEVICE="$dev"
        REFRESH_BACKUP="$refresh"
        DEVICE_NAME="$name"
        backup_radio
    ) 2>&1
}

# A complete ./saved/ from unit A, and the work directory that holds it.
seed_saved() { # <workdir>
    mkdir -p "$1/saved"
    cp "$TMP/dev-a/"*.bin "$1/saved/"
}

t_radio_same_unit() {
    local w="$TMP/w-same" out want
    seed_saved "$w"
    out=$(run_backup "$w" "$TMP/dev-a")
    want=$(cksum < "$w/saved/modemst1.bin" | awk '{printf "%08x", $1}')
    grep -q 'matches' <<<"$out" \
        && ok "a backup whose modemst1 matches is reused" \
        || bad "a backup whose modemst1 matches is reused" "$out"
    if ls -d "$w"/saved.other-unit-* >/dev/null 2>&1; then
        bad "a matching backup is not moved aside" "$(ls -d "$w"/saved.other-unit-*)"
    else
        ok "a matching backup is not moved aside"
    fi
    grep -q "unit $want" <<<"$out" \
        && ok "reuse names the unit it kept" \
        || bad "reuse names the unit it kept" "$out"
    grep -qx "modemst1=$want" "$w/saved/.unit" 2>/dev/null \
        && ok "a backup without a marker is labelled on reuse" \
        || bad "a backup without a marker is labelled on reuse" "$(cat "$w/saved/.unit" 2>/dev/null)"
}

t_radio_other_unit() {
    local w="$TMP/w-other" out keep
    seed_saved "$w"
    out=$(run_backup "$w" "$TMP/dev-b")
    grep -q 'DIFFERENT device' <<<"$out" \
        && ok "another unit's backup is detected" \
        || bad "another unit's backup is detected" "$out"
    keep=$(ls -d "$w"/saved.other-unit-* 2>/dev/null | head -1)
    [ -n "$keep" ] && grep -q 'dev-a-modemst1' "$keep/modemst1.bin" \
        && ok "the other unit's backup is moved aside, not deleted" \
        || bad "the other unit's backup is moved aside, not deleted" "$keep"
    [[ "$(basename "$keep")" =~ ^saved\.other-unit-[0-9a-f]{8}\. ]] \
        && ok "the moved directory is named after that unit" \
        || bad "the moved directory is named after that unit" "$(basename "$keep")"
    grep -q 'dev-b-modemst1' "$w/saved/modemst1.bin" 2>/dev/null \
        && ok "the new backup is read from THIS device" \
        || bad "the new backup is read from THIS device" "$(cat "$w/saved/modemst1.bin" 2>/dev/null)"
    grep -q '^modemst1=[0-9a-f]\{8\}$' "$w/saved/.unit" 2>/dev/null \
        && ok "the new backup is labelled with its unit id" \
        || bad "the new backup is labelled with its unit id" "$(cat "$w/saved/.unit" 2>/dev/null)"
}

t_radio_interrupted() {
    local w="$TMP/w-int" out rc
    seed_saved "$w"
    : > "$w/saved/.restore-in-progress"
    # The device is half-restored, so its modemst1 no longer matches - the
    # marker must stop the run before anything is re-read or overwritten.
    out=$(run_backup "$w" "$TMP/dev-b"); rc=$?
    [ "$rc" -ne 0 ] && ok "an interrupted restore refuses automatic resume" \
        || bad "an interrupted restore refuses automatic resume" "rc=$rc $out"
    case "$out" in
    *"Automatic resume is refused"*) ok "the refusal explains the fail-closed stop" ;;
    *) bad "the refusal explains the fail-closed stop" "$out" ;;
    esac
    case "$out" in
    *"does not identify the device that owns the backup"*) ok "the refusal names the marker's limit" ;;
    *) bad "the refusal names the marker's limit" "$out" ;;
    esac
    grep -q 'dev-a-modemst1' "$w/saved/modemst1.bin" \
        && ok "the interrupted backup is preserved" \
        || bad "the interrupted backup is preserved" "$(cat "$w/saved/modemst1.bin")"
    [ -e "$w/saved/.restore-in-progress" ] \
        && ok "the interruption marker is preserved" \
        || bad "the interruption marker is preserved" "marker missing"
    if ls -d "$w"/saved.other-unit-* "$w"/saved.old.* "$w"/saved.partial.* >/dev/null 2>&1; then
        bad "the interrupted backup is not moved aside" "$(ls -d "$w"/saved.* 2>/dev/null)"
    else
        ok "the interrupted backup is not moved aside"
    fi
}

t_radio_interrupted_same() {
    local w="$TMP/w-int-same" out rc
    seed_saved "$w"
    : > "$w/saved/.restore-in-progress"
    # Even a matching modemst1 and sec do not prove the same physical unit:
    # both regions are writable, so a marker alone still stops the run.
    out=$(run_backup "$w" "$TMP/dev-a"); rc=$?
    [ "$rc" -ne 0 ] && ok "a matching marker backup still refuses resume" \
        || bad "a matching marker backup still refuses resume" "rc=$rc $out"
    grep -q 'dev-a-modemst1' "$w/saved/modemst1.bin" \
        && ok "the matching backup is preserved" \
        || bad "the matching backup is preserved" "$(cat "$w/saved/modemst1.bin")"
}

t_radio_interrupted_refresh() {
    local w="$TMP/w-int-refresh" out rc
    seed_saved "$w"
    : > "$w/saved/.restore-in-progress"
    out=$(run_backup "$w" "$TMP/dev-a" true); rc=$?
    [ "$rc" -ne 0 ] && ok "--refresh-backup does not override an interrupted restore" \
        || bad "--refresh-backup does not override an interrupted restore" "rc=$rc $out"
    grep -q 'dev-a-modemst1' "$w/saved/modemst1.bin" \
        && ok "the backup is preserved under --refresh-backup" \
        || bad "the backup is preserved under --refresh-backup" "$(cat "$w/saved/modemst1.bin")"
}

t_radio_refresh() {
    local w="$TMP/w-ref" out
    seed_saved "$w"
    out=$(run_backup "$w" "$TMP/dev-a" true)
    ls -d "$w"/saved.old.* >/dev/null 2>&1 \
        && ok "--refresh-backup still moves the old backup aside" \
        || bad "--refresh-backup still moves the old backup aside" "$out"
    grep -q 'dev-a-modemst1' "$w/saved/modemst1.bin" \
        && ok "--refresh-backup re-reads the device" \
        || bad "--refresh-backup re-reads the device" "$(cat "$w/saved/modemst1.bin")"
}

t_radio_unreadable() {
    local w="$TMP/w-unread" out
    seed_saved "$w"
    # The probe cannot be read (no FAKE_DEVICE -> edl creates no file): treat
    # as a different unit, keep the old copy aside, and never write it.
    out=$(run_backup "$w" "")
    ls -d "$w"/saved.other-unit-* >/dev/null 2>&1 \
        && ok "an unverifiable backup is preserved, not reused" \
        || bad "an unverifiable backup is preserved, not reused" "$out"
}

t_radio_sec_mismatch() {
    local w="$TMP/w-sec" clone="$TMP/dev-a-clone" out
    seed_saved "$w"
    # Same modemst1 as unit A (a cloned NV) but its own security partition.
    mkdir -p "$clone"
    cp "$TMP/dev-a/"*.bin "$clone/"
    printf 'cloned-sec\n' > "$clone/sec.bin"
    out=$(run_backup "$w" "$clone")
    grep -q 'DIFFERENT device' <<<"$out" \
        && ok "a cloned modemst1 with a different sec is not this unit" \
        || bad "a cloned modemst1 with a different sec is not this unit" "$out"
}

t_radio_marker_name() {
    local w="$TMP/w-name" w2="$TMP/w-noname" out
    mkdir -p "$w" "$w2"
    out=$(run_backup "$w" "$TMP/dev-a" false bench-x)
    grep -qx 'name=bench-x' "$w/saved/.unit" 2>/dev/null \
        && ok "the marker records the device name" \
        || bad "the marker records the device name" "$(cat "$w/saved/.unit" 2>/dev/null)"
    out=$(run_backup "$w" "$TMP/dev-a" false bench-x)
    grep -q 'unit [0-9a-f]\{8\} (bench-x)' <<<"$out" \
        && ok "reuse prints the device name" \
        || bad "reuse prints the device name" "$out"
    run_backup "$w2" "$TMP/dev-a" >/dev/null
    grep -qx 'name=-' "$w2/saved/.unit" 2>/dev/null \
        && ok "an unnamed run records name=-" \
        || bad "an unnamed run records name=-" "$(cat "$w2/saved/.unit" 2>/dev/null)"
}

make_gpt_parts() {
    python3 - "$1" "$2" "${@:3}" <<'PY'
import struct, sys
path, sectors, names = sys.argv[1], int(sys.argv[2]), sys.argv[3:]
blob = bytearray(70 * 512)
struct.pack_into("<Q", blob, 544, sectors - 1)
struct.pack_into("<Q", blob, 584, 2)
struct.pack_into("<II", blob, 592, 128, 128)
lengths = {
    "aboot": 1 << 20, "hyp": 1 << 20, "tz": 1 << 20,
    "sbl1": 1 << 20, "rpm": 1 << 20, "boot": 64 << 20,
    "rootfs": 64 << 20, "rootfs_data": 1 << 20, "misc": 1 << 20,
    "recovery": 16 << 20,
}
pos = 2048
for i, name in enumerate(names):
    e = 2 * 512 + i * 128
    length = lengths.get(name, 1 << 20) // 512
    struct.pack_into("<QQ", blob, e + 32, pos, pos + length - 1)
    enc = (name + "\0").encode("utf-16le")
    blob[e + 56:e + 56 + len(enc)] = enc
    pos += length
open(path, "wb").write(blob)
PY
}

install_flash_stubs() {
    encourage_backup() { :; }
    extract_firmware() {
        firmware_dir="$PWD/.stub-fw"
        mkdir -p "$firmware_dir"
        for p in aboot hyp tz; do printf 'mbn\n' > "$firmware_dir/$p.mbn"; done
    }
    verify_mbn() { :; }
    confirm_migrate() { :; }
    confirm_repartition() { :; }
    confirm_update() { :; }
    prompt_config() { :; }
    backup_radio() { echo "milestone:backup_radio"; }
    backup_stock_bootloader() {
        echo "milestone:backup_stock_bootloader"
        mkdir -p saved
        printf 'stock\n' > saved/sbl1.bin
        printf 'stock\n' > saved/rpm.bin
    }
    flash_gpt() { echo "milestone:flash_gpt"; }
    zero_misc() { echo "milestone:zero_misc"; }
    flash_bootloader() { echo "milestone:flash_bootloader"; }
    confirm_bootloader() { :; }
    inspect_current_sbl1_rpm() { :; }
    flash_bootloader_only() { echo "milestone:flash_bootloader_only"; }
    restore_radio() { echo "milestone:restore_radio"; }
    flash_boot_rootfs() { echo "milestone:flash_boot_rootfs"; }
    wipe_rootfs_data() { echo "milestone:wipe_rootfs_data"; }
}

new_recovery_dir() {
    local d="$1" board="$2"
    local -a parts=(aboot hyp tz sbl1 rpm boot rootfs rootfs_data)
    mkdir -p "$d"
    if [ "${3:-}" = gated ]; then parts+=(misc recovery); fi
    make_gpt_parts "$d/msm8916-openwrt-msm89xx-msm8916-generic-$board-squashfs-gpt_both0.bin" \
        7634944 "${parts[@]}"
    printf 'placeholder\n' > "$d/msm8916-openwrt-msm89xx-msm8916-generic-$board-squashfs-boot.img"
    printf 'placeholder\n' > "$d/msm8916-openwrt-msm89xx-msm8916-generic-$board-squashfs-system.img"
}

make_small_gpt() {
    local d="$1" board="$2"
    local -a parts=(aboot hyp tz sbl1 rpm boot rootfs rootfs_data)
    if [ "${3:-}" = gated ]; then parts+=(misc recovery); fi
    make_gpt_parts "$d/msm8916-openwrt-msm89xx-msm8916-generic-$board-squashfs-gpt-7405568.bin" \
        7405568 "${parts[@]}"
}

run_flash_mode() {
    (
        cd "$1" || exit 99
        if [ -z "${PREFLIGHT_NO_SUMS:-}" ]; then
            sha256sum ./* > sha256sums 2>/dev/null || true
        fi
        if [ -z "${EDL_BOARD_OFF:-}" ] && [ -z "${EDL_BOARD:-}" ]; then
            prev=""
            for a in "${@:4}"; do
                if [ "$prev" = "--board" ]; then export EDL_BOARD="$a"; break; fi
                prev="$a"
            done
        fi
        if [ -z "${EDL_BOARD_OFF:-}" ] && [ -z "${EDL_BOARD:-}" ]; then
            if ls "$1"/*mf800b-lcd* >/dev/null 2>&1; then export EDL_BOARD=mf800b-lcd; fi
            if [ -z "${EDL_BOARD:-}" ] && ls "$1"/*mf800b* >/dev/null 2>&1; then export EDL_BOARD=mf800b; fi
        fi
        if [ -n "${PREFLIGHT_CORRUPT:-}" ]; then
            printf 'corrupt\n' >> "$1"/${PREFLIGHT_CORRUPT} 2>/dev/null || true
        fi
        FLASH_LIB_ONLY=1 . "$FLASH"
        install_flash_stubs
        EDL_DUMP="$3"
        : > "$EDL_CALLS"
        main --mode "$2" --yes "${@:4}"
    ) 2>&1
}

mutating_edl_calls() {
    grep -vE '^(printgpt|getstorageinfo|r|rs)( |$)' "$EDL_CALLS" || true
}

t_recovery_missing() {
    local d="$TMP/rec-missing" out rc
    new_recovery_dir "$d" mf800b-lcd gated
    out=$(run_flash_mode "$d" migrate "$TMP/dump-gated"); rc=$?
    [ "$rc" -ne 0 ] && ok "migration refuses a gated GPT without recovery" \
        || bad "migration refuses a gated GPT without recovery" "rc=$rc $out"
    case "$out" in
    *"recovery-mf800b-lcd.img"*) ok "the refusal names the board's recovery file" ;;
    *) bad "the refusal names the board's recovery file" "$out" ;;
    esac
    [ -z "$(mutating_edl_calls)" ] && ok "no mutating EDL call before the refusal" \
        || bad "no mutating EDL call before the refusal" "$(mutating_edl_calls)"
    ! grep -q '^milestone:' <<<"$out" && ok "no write stage runs before the refusal" \
        || bad "no write stage runs before the refusal" "$out"
}

t_recovery_missing_allowed() {
    local d="$TMP/rec-missing-allowed" out rc
    new_recovery_dir "$d" mf800b-lcd gated

    out=$(run_flash_mode "$d" migrate "$TMP/dump-gated" --allow-missing-recovery); rc=$?
    [ "$rc" = 0 ] && ok "migrate allows a missing recovery with --allow-missing-recovery" \
        || bad "migrate allows a missing recovery with --allow-missing-recovery" "rc=$rc $out"
    grep -Fq 'allow-missing-recovery' <<<"$out" \
        && ok "migrate warns that recovery is missing" \
        || bad "migrate warns that recovery is missing" "$out"
    grep -Fq 'will NOT' <<<"$out" \
        && ok "migrate warns the rescue system will not work" \
        || bad "migrate warns the rescue system will not work" "$out"
    ! grep -q '^w recovery ' "$EDL_CALLS" \
        && ok "migrate with --allow-missing-recovery does not flash recovery" \
        || bad "migrate with --allow-missing-recovery does not flash recovery" "$(cat "$EDL_CALLS")"
    grep -qx 'milestone:flash_bootloader' <<<"$out" \
        && grep -qx 'milestone:flash_boot_rootfs' <<<"$out" \
        && ok "migrate with --allow-missing-recovery completes other stages" \
        || bad "migrate with --allow-missing-recovery completes other stages" "$out"

    out=$(run_flash_mode "$d" repartition "$TMP/dump-gated" --allow-missing-recovery); rc=$?
    [ "$rc" = 0 ] && ok "repartition allows a missing recovery with --allow-missing-recovery" \
        || bad "repartition allows a missing recovery with --allow-missing-recovery" "rc=$rc $out"
    ! grep -q '^w recovery ' "$EDL_CALLS" \
        && ok "repartition with --allow-missing-recovery does not flash recovery" \
        || bad "repartition with --allow-missing-recovery does not flash recovery" "$(cat "$EDL_CALLS")"
    grep -qx 'milestone:flash_gpt' <<<"$out" \
        && ok "repartition with --allow-missing-recovery rewrites the GPT" \
        || bad "repartition with --allow-missing-recovery rewrites the GPT" "$out"

    : > "$d/recovery-mf800b-lcd.img"
    out=$(run_flash_mode "$d" migrate "$TMP/dump-gated" --allow-missing-recovery); rc=$?
    [ "$rc" -ne 0 ] && ok "empty recovery is refused even with --allow-missing-recovery" \
        || bad "empty recovery is refused even with --allow-missing-recovery" "rc=$rc $out"
    case "$out" in
    *"present but empty"*) ok "the empty recovery refusal says the file is present but empty" ;;
    *) bad "the empty recovery refusal says the file is present but empty" "$out" ;;
    esac
    [ -z "$(mutating_edl_calls)" ] && ! grep -qx 'reset' "$EDL_CALLS" \
        && ok "empty recovery with --allow-missing-recovery yields zero writes and no reset" \
        || bad "empty recovery with --allow-missing-recovery yields zero writes and no reset" "$(cat "$EDL_CALLS")"

    out=$(run_flash_mode "$d" update "$TMP/dump-gated" --allow-missing-recovery); rc=$?
    [ "$rc" -ne 0 ] && ok "--allow-missing-recovery is rejected outside migrate/repartition" \
        || bad "--allow-missing-recovery is rejected outside migrate/repartition" "rc=$rc $out"
}

t_recovery_sibling_only() {
    local d="$TMP/rec-sibling" out rc
    new_recovery_dir "$d" mf800b-lcd gated
    printf 'placeholder\n' > "$d/recovery-mifid.img"
    out=$(run_flash_mode "$d" migrate "$TMP/dump-gated"); rc=$?
    [ "$rc" -ne 0 ] && ok "another board's recovery alone is refused" \
        || bad "another board's recovery alone is refused" "rc=$rc $out"
    case "$out" in
    *"recovery-mf800b-lcd.img"*) ok "the refusal asks for the matching board's recovery" ;;
    *) bad "the refusal asks for the matching board's recovery" "$out" ;;
    esac
    [ -z "$(mutating_edl_calls)" ] && ok "sibling recovery causes no mutating EDL call" \
        || bad "sibling recovery causes no mutating EDL call" "$(mutating_edl_calls)"
}

t_recovery_mixed() {
    local d="$TMP/rec-mixed" out rc
    new_recovery_dir "$d" mf800b-lcd gated
    printf 'placeholder\n' > "$d/recovery-mifid.img"
    printf 'placeholder\n' > "$d/recovery-mf800b-lcd.img"
    out=$(run_flash_mode "$d" migrate "$TMP/dump-gated"); rc=$?
    [ "$rc" = 0 ] && ok "a mixed directory migrates cleanly" \
        || bad "a mixed directory migrates cleanly" "rc=$rc $out"
    grep -qx 'w recovery ./recovery-mf800b-lcd.img' "$EDL_CALLS" \
        && ok "the matching image reaches the EDL stub" \
        || bad "the matching image reaches the EDL stub" "$(cat "$EDL_CALLS")"
    ! grep -q 'recovery-mifid.img' "$EDL_CALLS" \
        && ok "the sibling image is never flashed" \
        || bad "the sibling image is never flashed" "$(cat "$EDL_CALLS")"
}

t_recovery_ungated_gpt() {
    local d="$TMP/rec-ungated" out rc
    new_recovery_dir "$d" mf800b ungated
    out=$(run_flash_mode "$d" migrate "$TMP/dump-ungated"); rc=$?
    [ "$rc" = 0 ] && ok "a GPT without recovery still migrates" \
        || bad "a GPT without recovery still migrates" "rc=$rc $out"
    ! grep -q '^w recovery ' "$EDL_CALLS" \
        && ok "no recovery write on a GPT without recovery" \
        || bad "no recovery write on a GPT without recovery" "$(cat "$EDL_CALLS")"
    grep -qx 'milestone:flash_boot_rootfs' <<<"$out" \
        && ok "boot and rootfs still flash without recovery" \
        || bad "boot and rootfs still flash without recovery" "$out"
}

t_recovery_prefix_sibling() {
    local d="$TMP/rec-prefix" out rc
    new_recovery_dir "$d" mf800b gated
    printf 'placeholder\n' > "$d/recovery-mf800b-lcd.img"
    out=$(run_flash_mode "$d" migrate "$TMP/dump-gated"); rc=$?
    [ "$rc" -ne 0 ] && ok "mf800b refuses mf800b-lcd recovery" \
        || bad "mf800b refuses mf800b-lcd recovery" "rc=$rc $out"
    case "$out" in
    *"recovery-mf800b.img"*) ok "the refusal names recovery-mf800b.img" ;;
    *) bad "the refusal names recovery-mf800b.img" "$out" ;;
    esac
    [ -z "$(mutating_edl_calls)" ] && ok "no mutating EDL call on prefix sibling" \
        || bad "no mutating EDL call on prefix sibling" "$(mutating_edl_calls)"
    ! grep -q '^milestone:' <<<"$out" && ok "no write stage runs on prefix sibling" \
        || bad "no write stage runs on prefix sibling" "$out"

    out=$(run_flash_mode "$d" repartition "$TMP/dump-gated"); rc=$?
    [ "$rc" -ne 0 ] && ok "repartition refuses mf800b-lcd recovery for mf800b" \
        || bad "repartition refuses mf800b-lcd recovery for mf800b" "rc=$rc $out"
    [ -z "$(mutating_edl_calls)" ] && ok "repartition writes nothing on prefix sibling" \
        || bad "repartition writes nothing on prefix sibling" "$(mutating_edl_calls)"
}

t_board_mixed_assets() {
    local d="$TMP/board-mixed" out rc
    new_recovery_dir "$d" mf800b gated
    new_recovery_dir "$d" mf800b-lcd gated
    make_small_gpt "$d" mf800b gated
    make_small_gpt "$d" mf800b-lcd gated
    printf 'payload\n' > "$d/recovery-mf800b.img"
    printf 'payload\n' > "$d/recovery-mf800b-lcd.img"
    out=$(run_flash_mode "$d" migrate "$TMP/dump-small" --board mf800b); rc=$?
    [ "$rc" = 0 ] && ok "--board migrates from a mixed directory" \
        || bad "--board migrates from a mixed directory" "rc=$rc $out"
    grep -Fq '[+] GPT:      msm8916-openwrt-msm89xx-msm8916-generic-mf800b-squashfs-gpt-7405568.bin' <<<"$out" \
        && ok "--board selects its own small-eMMC GPT" \
        || bad "--board selects its own small-eMMC GPT" "$out"
    grep -Fq '[+] Boot:     msm8916-openwrt-msm89xx-msm8916-generic-mf800b-squashfs-boot.img' <<<"$out" \
        && ok "--board selects its own boot image" \
        || bad "--board selects its own boot image" "$out"
    grep -Fq '[+] Rootfs:   msm8916-openwrt-msm89xx-msm8916-generic-mf800b-squashfs-system.img' <<<"$out" \
        && ok "--board selects its own rootfs image" \
        || bad "--board selects its own rootfs image" "$out"
    grep -qx 'w recovery ./recovery-mf800b.img' "$EDL_CALLS" \
        && ok "--board passes its own recovery to EDL" \
        || bad "--board passes its own recovery to EDL" "$(cat "$EDL_CALLS")"
    ! grep -q 'mf800b-lcd' <<<"$out" && ! grep -q 'mf800b-lcd' "$EDL_CALLS" \
        && ok "no sibling board asset is selected" \
        || bad "no sibling board asset is selected" "$out $(cat "$EDL_CALLS")"
}

t_board_token_typo() {
    local d="$TMP/board-typo" out rc
    new_recovery_dir "$d" mf601stc-v02 gated
    printf 'payload\n' > "$d/recovery-mf601stc-v02.img"
    out=$(run_flash_mode "$d" bootloader "$TMP/dump-gated" --board mf601stc-v2); rc=$?
    [ "$rc" -ne 0 ] && ok "bootloader mode rejects an unknown board token" \
        || bad "bootloader mode rejects an unknown board token" "rc=$rc $out"
    grep -Fq "unknown board token 'mf601stc-v2'" <<<"$out" \
        && ok "the typo is named in the error" \
        || bad "the typo is named in the error" "$out"
    grep -Fq "Did you mean 'mf601stc-v02'?" <<<"$out" \
        && ok "the error suggests the matching board token" \
        || bad "the error suggests the matching board token" "$out"
    [ -z "$(mutating_edl_calls)" ] && ok "unknown board token makes zero EDL writes" \
        || bad "unknown board token makes zero EDL writes" "$(mutating_edl_calls)"
}

t_board_sibling_fallback() {
    local d="$TMP/board-fallback" out rc
    new_recovery_dir "$d" mf800b gated
    printf 'payload\n' > "$d/recovery-mf800b.img"
    make_small_gpt "$d" mf800b-lcd gated
    out=$(run_flash_mode "$d" migrate "$TMP/dump-small" --board mf800b); rc=$?
    [ "$rc" -ne 0 ] && ok "sibling-only GPT fallback is refused" \
        || bad "sibling-only GPT fallback is refused" "rc=$rc $out"
    grep -Fq 'no GPT table here fits this device' <<<"$out" \
        && ok "the refusal reports no fitting table" \
        || bad "the refusal reports no fitting table" "$out"
    [ -z "$(mutating_edl_calls)" ] && ok "sibling-only GPT fallback causes zero writes" \
        || bad "sibling-only GPT fallback causes zero writes" "$(mutating_edl_calls)"
    ! grep -q 'mf800b-lcd' <<<"$out" \
        && ok "the sibling table is never chosen" \
        || bad "the sibling table is never chosen" "$out"
}

t_empty_recovery() {
    local d="$TMP/rec-empty" out rc
    new_recovery_dir "$d" mf800b-lcd gated
    : > "$d/recovery-mf800b-lcd.img"
    out=$(run_flash_mode "$d" migrate "$TMP/dump-gated"); rc=$?
    [ "$rc" -ne 0 ] && ok "empty required recovery is refused in migrate" \
        || bad "empty required recovery is refused in migrate" "rc=$rc $out"
    case "$out" in
    *"recovery-mf800b-lcd.img"*) ok "the refusal names the expected recovery" ;;
    *) bad "the refusal names the expected recovery" "$out" ;;
    esac
    [ -z "$(mutating_edl_calls)" ] && ok "empty required recovery yields zero writes" \
        || bad "empty required recovery yields zero writes" "$(mutating_edl_calls)"
    ! grep -q '^milestone:' <<<"$out" && ok "no write stage runs before the refusal" \
        || bad "no write stage runs before the refusal" "$out"

    out=$(run_flash_mode "$d" repartition "$TMP/dump-gated"); rc=$?
    [ "$rc" -ne 0 ] && ok "empty required recovery is refused in repartition" \
        || bad "empty required recovery is refused in repartition" "rc=$rc $out"
    [ -z "$(mutating_edl_calls)" ] && ok "repartition yields zero writes on empty recovery" \
        || bad "repartition yields zero writes on empty recovery" "$(mutating_edl_calls)"
}

t_shared_rootfs() {
    local d="$TMP/shared-rootfs" out rc
    mkdir -p "$d"
    make_gpt_parts \
        "$d/msm8916-openwrt-msm89xx-msm8916-generic-mf800b-squashfs-gpt_both0.bin" \
        7634944 aboot hyp tz sbl1 rpm boot rootfs rootfs_data misc recovery
    printf 'placeholder\n' > "$d/msm8916-openwrt-msm89xx-msm8916-generic-mf800b-squashfs-boot.img"
    printf 'shared-rootfs\n' > "$d/msm8916-openwrt-msm89xx-msm8916-shared-squashfs-system.img"
    printf 'recovery\n' > "$d/recovery-mf800b.img"

    out=$(run_flash_mode "$d" update "$TMP/dump-gated"); rc=$?
    [ "$rc" = 0 ] && ok "update uses the shared rootfs image" \
        || bad "update uses the shared rootfs image" "rc=$rc $out"
    grep -Fq '[+] Rootfs: msm8916-openwrt-msm89xx-msm8916-shared-squashfs-system.img' <<<"$out" \
        && ok "update reports the shared rootfs" \
        || bad "update reports the shared rootfs" "$out"
    grep -Fq '[+] Boot:   msm8916-openwrt-msm89xx-msm8916-generic-mf800b-squashfs-boot.img' <<<"$out" \
        && ok "update still selects the board's own boot image" \
        || bad "update still selects the board's own boot image" "$out"

    out=$(run_flash_mode "$d" migrate "$TMP/dump-gated"); rc=$?
    [ "$rc" = 0 ] && ok "migrate uses the shared rootfs image" \
        || bad "migrate uses the shared rootfs image" "rc=$rc $out"
    grep -Fq '[+] Rootfs:   msm8916-openwrt-msm89xx-msm8916-shared-squashfs-system.img' <<<"$out" \
        && ok "migrate reports the shared rootfs" \
        || bad "migrate reports the shared rootfs" "$out"
    grep -Fq '[+] Boot:     msm8916-openwrt-msm89xx-msm8916-generic-mf800b-squashfs-boot.img' <<<"$out" \
        && ok "migrate still selects the board's own boot image" \
        || bad "migrate still selects the board's own boot image" "$out"
}

t_recovery_shared_helper() {
    local d="$TMP/rec-shared" out rc
    new_recovery_dir "$d" mf800b-lcd gated
    printf 'placeholder\n' > "$d/recovery-mifid.img"
    out=$(run_flash_mode "$d" repartition "$TMP/dump-gated"); rc=$?
    [ "$rc" -ne 0 ] && ok "repartition still requires the matching recovery" \
        || bad "repartition still requires the matching recovery" "rc=$rc $out"
    [ -z "$(mutating_edl_calls)" ] && ok "repartition refuses before any write" \
        || bad "repartition refuses before any write" "$(mutating_edl_calls)"

    out=$(run_flash_mode "$d" update "$TMP/dump-gated"); rc=$?
    [ "$rc" = 0 ] && ok "update permits recovery to be absent" \
        || bad "update permits recovery to be absent" "rc=$rc $out"
    ! grep -q 'recovery-mifid.img' "$EDL_CALLS" \
        && ok "update never selects another board's recovery" \
        || bad "update never selects another board's recovery" "$(cat "$EDL_CALLS")"
}

# --- input preflight ---------------------------------------------------------

t_preflight_no_record() {
    local d="$TMP/pf-norecord" out rc
    new_recovery_dir "$d" mf800b-lcd gated
    out=$(PREFLIGHT_NO_SUMS=1 run_flash_mode "$d" update "$TMP/dump-gated"); rc=$?
    [ "$rc" -ne 0 ] && ok "update without a checksum record is refused" \
        || bad "update without a checksum record is refused" "rc=$rc $out"
    case "$out" in
    *"no trusted checksum record"*) ok "the refusal names the missing record" ;;
    *) bad "the refusal names the missing record" "$out" ;;
    esac
    [ -z "$(mutating_edl_calls)" ] && ok "no mutating EDL call before the refusal" \
        || bad "no mutating EDL call before the refusal" "$(mutating_edl_calls)"
}

t_preflight_bad_checksum() {
    local d="$TMP/pf-badsum" out rc
    new_recovery_dir "$d" mf800b-lcd gated
    out=$(PREFLIGHT_CORRUPT='msm8916-openwrt-msm89xx-msm8916-generic-mf800b-lcd-squashfs-boot.img' run_flash_mode "$d" update "$TMP/dump-gated"); rc=$?
    [ "$rc" -ne 0 ] && ok "a file changed after sha256sums was made is refused" \
        || bad "a file changed after sha256sums was made is refused" "rc=$rc $out"
    case "$out" in
    *"does not match ./sha256sums"*) ok "the refusal names the checksum mismatch" ;;
    *) bad "the refusal names the checksum mismatch" "$out" ;;
    esac
    [ -z "$(mutating_edl_calls)" ] && ok "no mutating EDL call before the refusal" \
        || bad "no mutating EDL call before the refusal" "$(mutating_edl_calls)"
}

t_preflight_manifest() {
    local d="$TMP/pf-manifest" man="$TMP/pf-manifest.txt" out rc
    mkdir -p "$d"
    printf 'placeholder\n' > "$d/msm8916-openwrt-msm89xx-msm8916-generic-mifib-v12-firmware.zip"
    printf 'placeholder\n' > "$d/recovery-mifib-v12.img"
    {
        printf 'board=mifib-v12\n'
        (cd "$d" && sha256sum ./* | while read -r h fn; do printf '%s %s %s\n' "$h" "$(wc -c < "${fn#./}" | tr -d ' ')" "${fn#./}"; done)
    } > "$man"
    out=$(PREFLIGHT_NO_SUMS=1 run_flash_mode "$d" bootloader "$TMP/dump-gated" --local-manifest "$man"); rc=$?
    [ "$rc" = 0 ] && grep -q '^milestone:flash_bootloader_only' <<<"$out" \
        && ok "bootloader mode proceeds on a matching local manifest" \
        || bad "bootloader mode proceeds on a matching local manifest" "rc=$rc $out"
}

t_preflight_no_fallback() {
    local d="$TMP/pf-nofallback" man="$TMP/pf-nofallback.txt" out rc
    mkdir -p "$d"
    printf 'placeholder\n' > "$d/msm8916-openwrt-msm89xx-msm8916-generic-mifib-v12-firmware.zip"
    printf 'placeholder\n' > "$d/recovery-mifib-v12.img"
    {
        printf 'board=mifib-v12\n'
        (cd "$d" && sha256sum ./* | while read -r h fn; do printf '%s %s %s\n' "$h" "$(wc -c < "${fn#./}" | tr -d ' ')" "${fn#./}"; done)
    } > "$man"
    out=$(PREFLIGHT_CORRUPT='recovery-mifib-v12.img' run_flash_mode "$d" bootloader "$TMP/dump-gated" --local-manifest "$man"); rc=$?
    [ "$rc" -ne 0 ] && ok "a bad sha256sums entry is not rescued by a manifest" \
        || bad "a bad sha256sums entry is not rescued by a manifest" "rc=$rc $out"
    [ -z "$(mutating_edl_calls)" ] && ok "no mutating EDL call before the refusal" \
        || bad "no mutating EDL call before the refusal" "$(mutating_edl_calls)"
}

t_preflight_board_evidence() {
    local d="$TMP/pf-evidence" out rc
    new_recovery_dir "$d" mf800b-lcd gated
    out=$(EDL_BOARD_OFF=1 run_flash_mode "$d" update "$TMP/dump-gated"); rc=$?
    [ "$rc" -ne 0 ] && ok "mf800b-lcd update without board evidence is refused" \
        || bad "mf800b-lcd update without board evidence is refused" "rc=$rc $out"
    case "$out" in
    *"ambiguous stock target"*) ok "the refusal names the ambiguous target" ;;
    *) bad "the refusal names the ambiguous target" "$out" ;;
    esac
    [ -z "$(mutating_edl_calls)" ] && ok "no mutating EDL call before the refusal" \
        || bad "no mutating EDL call before the refusal" "$(mutating_edl_calls)"
    out=$(EDL_BOARD=mf800b run_flash_mode "$d" update "$TMP/dump-gated"); rc=$?
    [ "$rc" -ne 0 ] && ok "mf800b evidence does not authorise an mf800b-lcd image" \
        || bad "mf800b evidence does not authorise an mf800b-lcd image" "rc=$rc $out"
}

# --- the tree ----------------------------------------------------------------

t_tree() {
    grep -q "flash.sh reads the real size at" "$MK" \
        && bad "the uf896 comment no longer claims the size is read at flash time" \
        || ok "the uf896 comment no longer claims the size is read at flash time"
    grep -q "read_tot_sectors" "$FLASH" \
        && bad "the circular sector read is gone" \
        || ok "the circular sector read is gone"
    [ "$(grep -c '^    select_gpt$' "$FLASH")" = "2" ] \
        && ok "both image-detection paths call select_gpt" \
        || bad "both image-detection paths call select_gpt" "$(grep -n 'select_gpt' "$FLASH" | tr '\n' '|')"

    grep -q 'ARTIFACT/squashfs-gpt-7405568.bin := generate-squashfs-gpt-size 7405568' "$MK" \
        && ok "the small-eMMC table is generated" \
        || bad "the small-eMMC table is generated" "$(grep -n 'squashfs-gpt' "$MK" | tr '\n' '|')"
    grep -q 'ARTIFACTS := .*squashfs-gpt-7405568.bin' "$MK" \
        && ok "the small-eMMC table is in ARTIFACTS" \
        || bad "the small-eMMC table is in ARTIFACTS" "$(grep -n 'ARTIFACTS' "$MK" | tr '\n' '|')"

    local missing="" name
    for name in $(sed -n 's/^[[:space:]]*ARTIFACT\/\([^ ]*\)[[:space:]]*:=.*/\1/p' "$MK"); do
        grep -q -- "$name" "$RELEASE" || missing="$missing $name"
    done
    [ -z "$missing" ] \
        && ok "every declared artifact is uploaded by the release" \
        || bad "every declared artifact is uploaded by the release" "missing from $(basename "$RELEASE"):$missing"

    grep -q '\*-shared-squashfs-system\.img' "$RELEASE" \
        && ok "release uploads the single shared rootfs image" \
        || bad "release uploads the single shared rootfs image"
    if grep -q '\*-msm89xx-msm8916-\*-squashfs-system\.img' "$RELEASE"; then
        bad "release no longer uploads per-board rootfs duplicates"
    else
        ok "release no longer uploads per-board rootfs duplicates"
    fi
    grep -q '^[[:space:]]*run: \./build\.sh build-all$' "$RELEASE" \
        && ok "release uses the single shared-rootfs build" \
        || bad "release uses the single shared-rootfs build"
}


make_fw_zip() {  # $1=dir; create a ZIP with three non-empty .mbn files
    python3 - "$1" <<'PY'
import os, sys, zipfile
d = sys.argv[1]
with zipfile.ZipFile(os.path.join(d, "firmware.zip"), "w") as z:
    for part in ("aboot.mbn", "hyp.mbn", "tz.mbn"):
        z.writestr(part, ("mbn:" + part + "\n").encode() * 16)
PY
}

run_extract_firmware() {  # $1=dir
    (
        cd "$1" || exit 99
        FLASH_LIB_ONLY=1 . "$FLASH"
        BOARD_TOKEN="mf800b-lcd"
        INPUT_DIGESTS=$(mktemp)
        extract_firmware
    ) 2>&1
}

run_boot_rootfs_fit() {  # $1=GPT_DUMP $2=boot-file $3=rootfs-file
    (
        FLASH_LIB_ONLY=1 . "$FLASH"
        export GPT_DUMP="$1"
        boot_path="$2"
        rootfs_path="$3"
        INPUT_DIGESTS=$(mktemp)
        record_input_digest "$boot_path"
        record_input_digest "$rootfs_path"
        flash_boot_rootfs
    ) 2>&1
}

# Build a GPT image with real partition lengths for the real-CLI preflight
# tests. $3 is the recovery partition length in bytes.
make_cli_gpt() {  # $1=path $2=sectors $3=recovery-bytes
    python3 - "$1" "$2" "$3" <<'PY'
import struct, sys
path, sectors, rec = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
parts = [
    ("aboot", 1 << 20), ("hyp", 1 << 20), ("tz", 1 << 20),
    ("sbl1", 1 << 20), ("rpm", 1 << 20), ("boot", 64 << 20),
    ("rootfs", 64 << 20), ("rootfs_data", 1 << 20), ("misc", 1 << 20),
    ("recovery", rec),
]
blob = bytearray(70 * 512)
struct.pack_into("<Q", blob, 544, sectors - 1)
struct.pack_into("<Q", blob, 584, 2)
struct.pack_into("<II", blob, 592, len(parts), 128)
pos = 2048
for i, (name, length) in enumerate(parts):
    e = 2 * 512 + i * 128
    struct.pack_into("<QQ", blob, e + 32, pos, pos + length // 512 - 1)
    enc = (name + "\0").encode("utf-16le")
    blob[e + 56:e + 56 + len(enc)] = enc
    pos += length // 512
open(path, "wb").write(blob)
PY
}

make_cli_fixture() {  # $1=dir $2=recovery-gpt-bytes
    local d="$1" rec_bytes="$2" gpt
    mkdir -p "$d/stub"
    gpt="msm8916-openwrt-msm89xx-msm8916-generic-mf800b-lcd-squashfs-gpt_both0.bin"
    make_cli_gpt "$d/$gpt" 7634944 "$rec_bytes"
    printf 'boot\n' > "$d/msm8916-openwrt-msm89xx-msm8916-generic-mf800b-lcd-squashfs-boot.img"
    printf 'rootfs\n' > "$d/msm8916-openwrt-msm89xx-msm8916-shared-squashfs-system.img"
    truncate -s 12163072 "$d/recovery-mf800b-lcd.img"
    python3 - "$d/msm8916-openwrt-msm89xx-msm8916-generic-mf800b-lcd-firmware.zip" <<'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as z:
    for part in ("aboot.mbn", "hyp.mbn", "tz.mbn"):
        z.writestr(part, ("mbn:" + part + "\n").encode() * 16)
PY
    cat > "$d/stub/lsusb" <<'EOF'
#!/bin/sh
echo 05c6:9008 fixture
EOF
    cat > "$d/stub/edl" <<'PY'
#!/usr/bin/env python3
import os, pathlib, struct, sys
args = sys.argv[1:]
mode = args[0]
if mode == "printgpt":
    p = pathlib.Path(".active-gpt")
    if p.exists():
        d = p.read_bytes()
    elif os.environ.get("STUB_GPT"):
        d = pathlib.Path(os.environ["STUB_GPT"]).read_bytes()
    else:
        d = next(pathlib.Path(".").glob("*-squashfs-gpt_both0.bin")).read_bytes()
    print("sectors:0x748000")
    lba, nent, esz = struct.unpack_from("<QII", d, 584)
    for i in range(nent):
        e = d[lba * 512 + i * esz:lba * 512 + (i + 1) * esz]
        name = e[56:128].decode("utf-16le").rstrip("\0")
        if name:
            a, b = struct.unpack_from("<QQ", e, 32)
            print(f"{name}: Offset {a * 512:#x}, Length {(b - a + 1) * 512:#x}, Flags 0")
    sys.exit(0)
if mode == "getstorageinfo":
    print("prod_name: fixture")
    print("board: mf800b-lcd")
    sys.exit(0)
if mode == "r":
    pathlib.Path(args[2]).write_bytes(b"\x7fELF" + args[1].encode())
    sys.exit(0)
if mode == "rs":
    pathlib.Path(args[3]).write_bytes(bytes(int(args[2]) * 512))
    sys.exit(0)
if mode in ("w", "ws", "reset"):
    with open("writes", "a") as log:
        if mode == "reset":
            print("reset", file=log)
            sys.exit(0)
        p = pathlib.Path(args[2])
        print(mode, args[1], p.name, p.stat().st_size, file=log)
        if mode == "ws" and args[1] == "0":
            pathlib.Path(".active-gpt").write_bytes(p.read_bytes())
    sys.exit(0)
print("unhandled", args, file=sys.stderr)
sys.exit(99)
PY
    chmod +x "$d/stub/lsusb" "$d/stub/edl"
}

run_cli_case() {  # $1=dir $2=manifest $3=mode
    local d="$1" manifest="$2" mode="$3"
    (
        cd "$d" || exit 99
        PATH="$d/stub:$PATH" bash "$FLASH" --mode "$mode" --board mf800b-lcd --yes \
            --local-manifest "$manifest"
    ) 2>&1
}

run_cli_case_update() {  # $1=dir $2=manifest
    local d="$1" manifest="$2"
    (
        cd "$d" || exit 99
        PATH="$d/stub:$PATH" bash "$FLASH" --mode update --board mf800b-lcd --yes \
            --keep-config --local-manifest "$manifest"
    ) 2>&1
}

t_qa_selected_gpt_migrate() {
    local d="$TMP/cli-migrate-small" fit="$TMP/cli-migrate-fit" man out rc
    make_cli_fixture "$d" 10485760
    man="$TMP/cli-migrate-small.manifest"
    python3 "$ROOT/scripts/gen-local-manifest.py" --board mf800b-lcd --dir "$d" --out "$man" 2>/dev/null
    out=$(run_cli_case "$d" "$man" migrate); rc=$?
    [ "$rc" -ne 0 ] && grep -q '12163072 bytes' <<<"$out" \
        && grep -q '10485760 bytes' <<<"$out" \
        && [ ! -e "$d/writes" ] && ok "migrate refuses undersized selected-GPT recovery with zero writes" \
        || bad "migrate refuses undersized selected-GPT recovery with zero writes" "rc=$rc writes=$(cat "$d/writes" 2>/dev/null) $out"
    ! grep -q '^reset' "$d/writes" 2>/dev/null \
        && ok "migrate undersized selected-GPT recovery does not reset" \
        || bad "migrate undersized selected-GPT recovery does not reset" "$(cat "$d/writes" 2>/dev/null)"

    make_cli_fixture "$fit" 16777216
    man="$TMP/cli-migrate-fit.manifest"
    python3 "$ROOT/scripts/gen-local-manifest.py" --board mf800b-lcd --dir "$fit" --out "$man" 2>/dev/null
    out=$(run_cli_case "$fit" "$man" migrate); rc=$?
    [ "$rc" -eq 0 ] && grep -qx 'reset' "$fit/writes" 2>/dev/null \
        && ok "migrate fitting selected-GPT recovery completes" \
        || bad "migrate fitting selected-GPT recovery completes" "rc=$rc writes=$(cat "$fit/writes" 2>/dev/null) $out"
}

t_qa_selected_gpt_repartition() {
    local d="$TMP/cli-repart-small" fit="$TMP/cli-repart-fit" man out rc
    make_cli_fixture "$d" 10485760
    man="$TMP/cli-repart-small.manifest"
    python3 "$ROOT/scripts/gen-local-manifest.py" --board mf800b-lcd --dir "$d" --out "$man" 2>/dev/null
    out=$(run_cli_case "$d" "$man" repartition); rc=$?
    [ "$rc" -ne 0 ] && grep -q '12163072 bytes' <<<"$out" \
        && grep -q '10485760 bytes' <<<"$out" \
        && [ ! -e "$d/writes" ] && ok "repartition refuses undersized selected-GPT recovery with zero writes" \
        || bad "repartition refuses undersized selected-GPT recovery with zero writes" "rc=$rc writes=$(cat "$d/writes" 2>/dev/null) $out"
    ! grep -q '^reset' "$d/writes" 2>/dev/null \
        && ok "repartition undersized selected-GPT recovery does not reset" \
        || bad "repartition undersized selected-GPT recovery does not reset" "$(cat "$d/writes" 2>/dev/null)"

    make_cli_fixture "$fit" 16777216
    man="$TMP/cli-repart-fit.manifest"
    python3 "$ROOT/scripts/gen-local-manifest.py" --board mf800b-lcd --dir "$fit" --out "$man" 2>/dev/null
    out=$(run_cli_case "$fit" "$man" repartition); rc=$?
    [ "$rc" -eq 0 ] && grep -qx 'reset' "$fit/writes" 2>/dev/null \
        && ok "repartition fitting selected-GPT recovery completes" \
        || bad "repartition fitting selected-GPT recovery completes" "rc=$rc writes=$(cat "$fit/writes" 2>/dev/null) $out"
}

t_qa_current_gpt_update_refusal() {
    local d="$TMP/cli-update-small" man out rc
    make_cli_fixture "$d" 8192
    man="$TMP/cli-update-small.manifest"
    python3 "$ROOT/scripts/gen-local-manifest.py" --board mf800b-lcd --dir "$d" --out "$man" 2>/dev/null
    out=$(run_cli_case_update "$d" "$man"); rc=$?
    [ "$rc" -ne 0 ] && grep -q '12163072 bytes' <<<"$out" \
        && grep -q '8192 bytes' <<<"$out" && [ ! -e "$d/writes" ] \
        && ok "update refuses undersized live-GPT recovery with zero writes" \
        || bad "update refuses undersized live-GPT recovery with zero writes" "rc=$rc writes=$(cat "$d/writes" 2>/dev/null) $out"
}

t_qa_bootloader_board_gate() {
    local board with_rec d out rc
    for board in mf800b-lcd mf800b; do
        for with_rec in 0 1; do
            d="$TMP/qa-bl-$board-$with_rec"
            new_recovery_dir "$d" "$board"
            make_fw_zip "$d"
            if [ "$with_rec" = 1 ]; then
                printf 'rescue\n' > "$d/recovery-$board.img"
            fi
            out=$(EDL_BOARD_OFF=1 run_flash_mode "$d" bootloader "$TMP/dump-gated" --board "$board"); rc=$?
            [ "$rc" -ne 0 ] \
                && ok "bootloader ($board, recovery=$with_rec) refuses without board evidence" \
                || bad "bootloader ($board, recovery=$with_rec) refuses without board evidence" "rc=$rc $out"
            [ -z "$(mutating_edl_calls)" ] && ! grep -qx 'reset' "$EDL_CALLS" \
                && ok "bootloader ($board, recovery=$with_rec) has zero writes and no reset" \
                || bad "bootloader ($board, recovery=$with_rec) has zero writes and no reset" "$(cat "$EDL_CALLS")"
            ! grep -q '^milestone:' <<<"$out" \
                && ok "bootloader ($board, recovery=$with_rec) runs no write stage" \
                || bad "bootloader ($board, recovery=$with_rec) runs no write stage" "$out"

            out=$(EDL_BOARD="$board" run_flash_mode "$d" bootloader "$TMP/dump-gated" --board "$board"); rc=$?
            [ "$rc" = 0 ] && grep -qx 'milestone:flash_bootloader_only' <<<"$out" \
                && ok "bootloader ($board, recovery=$with_rec) proceeds with verified identity" \
                || bad "bootloader ($board, recovery=$with_rec) proceeds with verified identity" "rc=$rc $out"
        done
    done
}

t_qa_full_write_set() {
    local d out rc
    d="$TMP/qa-loose"; new_recovery_dir "$d" mf800b-lcd
    for part in aboot hyp tz; do : > "$d/$part.mbn"; done
    out=$(run_extract_firmware "$d"); rc=$?
    [ "$rc" -ne 0 ] && grep -q 'no firmware ZIP' <<<"$out" \
        && grep -q 'a --local-manifest can verify a locally built firmware ZIP, not an unpacked .mbn folder' <<<"$out" \
        && ok "unverified loose .mbn files are refused before any mutation" \
        || bad "unverified loose .mbn files are refused before any mutation" "rc=$rc $out"

    d="$TMP/qa-empty-rec"; new_recovery_dir "$d" mf800b-lcd
    : > "$d/recovery-mf800b-lcd.img"
    out=$(EDL_BOARD=mf800b-lcd run_flash_mode "$d" update "$TMP/dump-gated" --board mf800b-lcd); rc=$?
    [ "$rc" -ne 0 ] && [ -z "$(mutating_edl_calls)" ] && ! grep -qx 'reset' "$EDL_CALLS" \
        && ok "a zero-byte optional recovery is refused before any mutation" \
        || bad "a zero-byte optional recovery is refused before any mutation" "rc=$rc $out $(cat "$EDL_CALLS")"

    d="$TMP/qa-empty-sums"; new_recovery_dir "$d" mf800b-lcd
    printf 'rescue\n' > "$d/recovery-mf800b-lcd.img"
    out=$(EDL_BOARD=mf800b-lcd run_flash_mode "$d" migrate "$TMP/dump-gated" --board mf800b-lcd); rc=$?
    [ "$rc" = 0 ] || bad "fixture for empty published checksum record did not build" "rc=$rc $out"
    python3 "$ROOT/scripts/gen-local-manifest.py" --board mf800b-lcd --dir "$d" --out "$TMP/qa-manifest" 2>/dev/null
    : > "$d/sha256sums"
    out=$(PREFLIGHT_NO_SUMS=1 EDL_BOARD=mf800b-lcd run_flash_mode "$d" migrate "$TMP/dump-gated" \
        --board mf800b-lcd --local-manifest "$TMP/qa-manifest"); rc=$?
    [ "$rc" -ne 0 ] && [ -z "$(mutating_edl_calls)" ] && ! grep -qx 'reset' "$EDL_CALLS" \
        && ok "an empty published checksum record refuses without local fallback" \
        || bad "an empty published checksum record refuses without local fallback" "rc=$rc $out $(cat "$EDL_CALLS")"

    d="$TMP/qa-fit"; mkdir -p "$d"
    dd if=/dev/zero of="$d/boot.img" bs=1024 count=200 2>/dev/null
    dd if=/dev/zero of="$d/root.img" bs=1024 count=200 2>/dev/null
    : > "$EDL_CALLS"
    out=$(run_boot_rootfs_fit $'boot: Start 0x1000, Length 0x2000, flags 0x0\nrootfs: Start 0x3000, Length 0x1000000, flags 0x0' \
        "$d/boot.img" "$d/root.img"); rc=$?
    [ "$rc" -ne 0 ] && [ -z "$(mutating_edl_calls)" ] \
        && ok "an image larger than its GPT partition is refused before any write" \
        || bad "an image larger than its GPT partition is refused before any write" "rc=$rc $out $(cat "$EDL_CALLS")"
    : > "$EDL_CALLS"
    out=$(run_boot_rootfs_fit $'boot: Start 0x1000, Length 0x100000, flags 0x0\nrootfs: Start 0x3000, Length 0x1000000, flags 0x0' \
        "$d/boot.img" "$d/root.img"); rc=$?
    [ "$rc" = 0 ] && grep -qx 'w boot '"$d"'/boot.img' "$EDL_CALLS" \
        && grep -qx 'w rootfs '"$d"'/root.img' "$EDL_CALLS" \
        && ok "the official matching write set proceeds when it fits" \
        || bad "the official matching write set proceeds when it fits" "rc=$rc $out $(cat "$EDL_CALLS")"
}

t_qa_update_preflight_and_wipe() {
    local d out rc
    d="$TMP/qa-small-recovery"; new_recovery_dir "$d" mf800b-lcd gated
    dd if=/dev/zero of="$d/recovery-mf800b-lcd.img" bs=1024 count=9 2>/dev/null
    printf 'sectors:0x748000\nboot: Offset 0x1000, Length 0x100000, Flags 0\nrootfs: Offset 0x2000, Length 0x100000, Flags 0\nrootfs_data: Offset 0x3000, Length 0x100000, Flags 0\nrecovery: Offset 0x4000, Length 0x2000, Flags 0\n' > "$TMP/dump-sizes"
    out=$(EDL_BOARD=mf800b-lcd run_flash_mode "$d" update "$TMP/dump-sizes" --board mf800b-lcd); rc=$?
    [ "$rc" -ne 0 ] && grep -q "'recovery' partition is 8192 bytes" <<<"$out" \
        && [ -z "$(mutating_edl_calls)" ] && ! grep -q '^milestone:' <<<"$out" \
        && ok "an undersized recovery partition refuses update before any write" \
        || bad "an undersized recovery partition refuses update before any write" "rc=$rc $out $(cat "$EDL_CALLS")"

    d="$TMP/qa-no-overlay"; new_recovery_dir "$d" mf800b-lcd gated
    printf 'sectors:0x748000\nboot: Offset 0x1000, Length 0x100000, Flags 0\nrootfs: Offset 0x2000, Length 0x100000, Flags 0\nrecovery: Offset 0x4000, Length 0x100000, Flags 0\n' > "$TMP/dump-no-overlay"
    out=$(EDL_BOARD=mf800b-lcd run_flash_mode "$d" update "$TMP/dump-no-overlay" --board mf800b-lcd --erase-config); rc=$?
    [ "$rc" -ne 0 ] && grep -q 'no rootfs_data partition' <<<"$out" \
        && [ -z "$(mutating_edl_calls)" ] && ! grep -q '^milestone:' <<<"$out" \
        && ok "erase-config refuses a missing rootfs_data before any write" \
        || bad "erase-config refuses a missing rootfs_data before any write" "rc=$rc $out $(cat "$EDL_CALLS")"

    out=$( (
        FLASH_LIB_ONLY=1 . "$FLASH"
        ROOTFS_DATA_WIPE_SECTORS=4
        edl() { echo "fixture: GPT reread failed" >&2; return 5; }
        wipe_rootfs_data
    ) 2>&1 ); rc=$?
    [ "$rc" -ne 0 ] && grep -q 'edl printgpt failed while locating rootfs_data' <<<"$out" \
        && ! grep -q 'skipping overlay wipe' <<<"$out" \
        && ok "a failed GPT reread fails the wipe instead of skipping it" \
        || bad "a failed GPT reread fails the wipe instead of skipping it" "rc=$rc $out"

    d="$TMP/qa-lock"; mkdir -p "$d"
    ( exec 9>"$d/.flash-backup.lock"; flock -n 9 || exit 9; sleep 3 ) &
    local holder=$!
    for i in $(seq 1 100); do
        flock -n "$d/.flash-backup.lock" true 2>/dev/null || break
        sleep 0.02
    done
    out=$( ( cd "$d" && FLASH_LIB_ONLY=1 . "$FLASH" && acquire_backup_lock ) 2>&1 ); rc=$?
    wait "$holder" 2>/dev/null || true
    [ "$rc" -ne 0 ] && grep -q 'another flash is already using ./saved/' <<<"$out" \
        && ok "backup lock refuses a concurrent run" \
        || bad "backup lock refuses a concurrent run" "rc=$rc $out"
}

t_qa_transaction_guard() {
    local d out rc
    d="$TMP/qa-marker"; new_recovery_dir "$d" mf800b-lcd; make_fw_zip "$d"
    mkdir -p "$d/saved"
    printf 'saved-radio\n' > "$d/saved/modemst1.bin"
    printf 'saved-radio\n' > "$d/saved/sec.bin"
    printf 'pending\n' > "$d/saved/.migrate-in-progress"
    out=$(EDL_BOARD=mf800b-lcd run_flash_mode "$d" migrate "$TMP/dump-gated" --board mf800b-lcd); rc=$?
    [ "$rc" -ne 0 ] && [ -z "$(mutating_edl_calls)" ] && ! grep -q '^milestone:' <<<"$out" \
        && grep -q 'an earlier migration may be incomplete' <<<"$out" \
        && ok "a pre-existing migrate marker refuses before any mutation" \
        || bad "a pre-existing migrate marker refuses before any mutation" "rc=$rc $out"
    cmp -s "$d/saved/modemst1.bin" <(printf 'saved-radio\n') \
        && cmp -s "$d/saved/sec.bin" <(printf 'saved-radio\n') \
        && [ "$(cat "$d/saved/.migrate-in-progress")" = "pending" ] \
        && ok "the pre-existing backup and marker are preserved byte-for-byte" \
        || bad "the pre-existing backup and marker are preserved byte-for-byte"

    d="$TMP/qa-fail"; new_recovery_dir "$d" mf800b-lcd; make_fw_zip "$d"
    mkdir -p "$d/saved"
    printf 'saved-radio\n' > "$d/saved/modemst1.bin"
    printf 'saved-radio\n' > "$d/saved/sec.bin"
    out=$(
        cd "$d" || exit 99
        sha256sum ./* > sha256sums 2>/dev/null || true
        FLASH_LIB_ONLY=1 . "$FLASH"
        install_flash_stubs
        flash_gpt() { echo "milestone:flash_gpt"; return 1; }
        : > "$EDL_CALLS"
        export EDL_DUMP="$TMP/dump-gated"
        export EDL_BOARD=mf800b-lcd
        check_edl
        do_migrate
    ) 2>&1
    rc=$?
    [ "$rc" -ne 0 ] && grep -qx 'milestone:backup_stock_bootloader' <<<"$out" \
        && grep -qx 'milestone:flash_gpt' <<<"$out" \
        && [ -f "$d/saved/.migrate-in-progress" ] \
        && ok "pending state starts before the first mutation and survives injected failure" \
        || bad "pending state starts before the first mutation and survives injected failure" "rc=$rc $out"
    cmp -s "$d/saved/modemst1.bin" <(printf 'saved-radio\n') \
        && cmp -s "$d/saved/sec.bin" <(printf 'saved-radio\n') \
        && ok "the saved backup survives injected failure byte-for-byte" \
        || bad "the saved backup survives injected failure byte-for-byte"
    out=$(PREFLIGHT_NO_SUMS=1 EDL_BOARD=mf800b-lcd run_flash_mode "$d" migrate "$TMP/dump-gated" --board mf800b-lcd); rc=$?
    [ "$rc" -ne 0 ] && [ -z "$(mutating_edl_calls)" ] && ! grep -q '^milestone:' <<<"$out" \
        && ok "a second process in the same directory is refused" \
        || bad "a second process in the same directory is refused" "rc=$rc $out $(cat "$EDL_CALLS")"

    d="$TMP/qa-excl"; mkdir -p "$d"
    out=$(
        (
            cd "$d" || exit 99
            FLASH_LIB_ONLY=1 . "$FLASH"
            begin_migrate_transaction
            begin_migrate_transaction
        ) 2>&1
    )
    rc=$?
    [ "$rc" -ne 0 ] && grep -q 'cannot create saved/.migrate-in-progress' <<<"$out" \
        && ok "exclusive marker creation blocks a concurrent start" \
        || bad "exclusive marker creation blocks a concurrent start" "rc=$rc $out"
}

run_suite() {
    setup
    echo "== flash-gpt =="
    t_exact
    t_device_larger
    t_refuse
    t_fallback
    t_largest_fits
    t_board_filter
    t_no_sectors
    t_flash_gpt_ok
    t_flash_gpt_no_rootfs
    t_flash_gpt_short
    t_bootloader_stock_gate
    t_stock_bootloader_backup
    t_bootloader_update_mode
    t_bootloader_only_writes
    t_dragonboard_detection
    t_radio_same_unit
    t_radio_other_unit
    t_radio_interrupted
    t_radio_interrupted_same
    t_radio_interrupted_refresh
    t_radio_refresh
    t_radio_unreadable
    t_radio_sec_mismatch
    t_radio_marker_name
    t_recovery_missing
    t_recovery_missing_allowed
    t_recovery_sibling_only
    t_recovery_mixed
    t_recovery_ungated_gpt
    t_recovery_prefix_sibling
    t_board_mixed_assets
    t_board_token_typo
    t_board_sibling_fallback
    t_empty_recovery
    t_shared_rootfs
    t_recovery_shared_helper
    t_preflight_no_record
    t_preflight_bad_checksum
    t_preflight_manifest
    t_preflight_no_fallback
    t_preflight_board_evidence
    t_qa_selected_gpt_migrate
    t_qa_selected_gpt_repartition
    t_qa_current_gpt_update_refusal
    t_qa_bootloader_board_gate
    t_qa_full_write_set
    t_qa_update_preflight_and_wipe
    t_qa_transaction_guard
    t_tree
    echo
    printf '%d passed, %d failed\n' "$PASS" "$FAIL"
    [ "$FAIL" -eq 0 ]
}

# --- self-check --------------------------------------------------------------

self_check() {
    local mutant failed=0
    mutant="$(mktemp)"

    cp "$FLASH" "$mutant"
    sed -i 's/^    if (( img <= dev )); then$/    if true; then/' "$mutant"
    if FLASH="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'a table that does not fit is accepted' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'a table that does not fit is accepted' caught"
    fi

    cp "$FLASH" "$mutant"
    sed -i 's/^        if \[ -n "\$BOARD_TOKEN" \] && \[\[ "\$(board_token "\$f")" != "\$BOARD_TOKEN" \]\]; then$/        if false; then/' "$mutant"
    if FLASH="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'another board table is used' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'another board table is used' caught"
    fi

    cp "$FLASH" "$mutant"
    sed -i 's/^    if ! grep -qw rootfs <<<"\$after"; then$/    if false; then/' "$mutant"
    if FLASH="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'a table that did not land is trusted' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'a table that did not land is trusted' caught"
    fi

    cp "$FLASH" "$mutant"
    sed -i 's/^    if \[ -n "\$dev_after" \] && (( dev_after < TOT_SECTORS )); then$/    if false; then/' "$mutant"
    if FLASH="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'a short medium is accepted' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'a short medium is accepted' caught"
    fi

    cp "$FLASH" "$mutant"
    sed -i 's/^    if \[\[ -e "\$RADIO_RESTORE_MARKER" \]\]; then$/    if false; then/' "$mutant"
    if FLASH="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'an interrupted restore is overwritten' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'an interrupted restore is overwritten' caught"
    fi

    cp "$FLASH" "$mutant"
    sed -i 's/^    require_board_evidence$/    :/' "$mutant"
    if FLASH="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'ambiguous stock targets are written' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'ambiguous stock targets are written' caught"
    fi

    cp "$FLASH" "$mutant"
    sed -i 's/^        verify_against_trusted_record "\$f" \\$/        :/' "$mutant"
    if FLASH="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'unverified inputs are written' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'unverified inputs are written' caught"
    fi

    cp "$FLASH" "$mutant"
    sed -i 's/^        if backup_belongs_to_this_unit; then$/        if true; then/' "$mutant"
    if FLASH="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'another unit backup is reused' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'another unit backup is reused' caught"
    fi

    cp "$FLASH" "$mutant"
    sed -i 's/^    for n in modemst1 sec; do$/    for n in modemst1; do/' "$mutant"
    if FLASH="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'a cloned NV is accepted as this unit' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'a cloned NV is accepted as this unit' caught"
    fi

    cp "$FLASH" "$mutant"
    sed -i 's/^    local parts=(aboot hyp tz) part missing=false$/    local parts=(aboot hyp rpm sbl1 tz) part missing=false/' "$mutant"
    if FLASH="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'firmware verification still requires DragonBoard sbl1/rpm' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'firmware verification still requires DragonBoard sbl1/rpm' caught"
    fi

    cp "$FLASH" "$mutant"
    sed -i '/^backup_stock_bootloader() {$/a\    return 0' "$mutant"
    if FLASH="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'the stock sbl1/rpm backup is skipped' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'the stock sbl1/rpm backup is skipped' caught"
    fi

    cp "$FLASH" "$mutant"
    sed -i 's|edl w rpm   "saved/rpm.bin"|edl w rpm "$firmware_dir/rpm.mbn"|' "$mutant"
    if FLASH="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'a DragonBoard rpm is written instead of stock' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'a DragonBoard rpm is written instead of stock' caught"
    fi

    cp "$FLASH" "$mutant"
    sed -i 's/^    if gpt_has_partition "\$gpt_path" recovery && \[\[ ! -s "\${recovery_path:-}" \]\]; then$/    if false; then/' "$mutant"
    if FLASH="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'a late recovery refusal' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'a late recovery refusal' caught"
    fi

    cp "$FLASH" "$mutant"
    sed -i 's#^    local dir="\$1" exact="\$2"$#    local dir="$1" exact="$2"; exact=$(find "$dir" -maxdepth 1 -type f -name "recovery-*.img" | sort | head -n 1); exact=${exact\#./}#' "$mutant"
    if FLASH="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'another board recovery is selected' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'another board recovery is selected' caught"
    fi

    cp "$FLASH" "$mutant"
    sed -i 's/^        if \[ -n "\$BOARD_TOKEN" \] && \[\[ "\$(board_token "\$f")" != "\$BOARD_TOKEN" \]\]; then$/        if false; then/' "$mutant"
    if FLASH="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'the GPT fallback ignores --board' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'the GPT fallback ignores --board' caught"
    fi

    cp "$FLASH" "$mutant"
    sed -i 's/^                 if \[\[ -z "\$BOARD_TOKEN" \]\] || \[\[ "\$(board_token "\$f")" == "\$BOARD_TOKEN" \]\]; then$/                 if true; then/' "$mutant"
    if FLASH="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'find_image ignores --board' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'find_image ignores --board' caught"
    fi

    cp "$FLASH" "$mutant"
    sed -i '/^flash_bootloader_only() {$/a\    edl w sbl1 saved/sbl1.bin' "$mutant"
    if FLASH="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'bootloader-only mode writes sbl1' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'bootloader-only mode writes sbl1' caught"
    fi

    cp "$FLASH" "$mutant"
    sed -i '/^is_dragonboard_blob() {/a\    return 1' "$mutant"
    if FLASH="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'DragonBoard sbl1/rpm is accepted as stock' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'DragonBoard sbl1/rpm is accepted as stock' caught"
    fi

    cp "$MK" "$mutant"
    sed -i '/ARTIFACT\/squashfs-gpt-7405568.bin/d' "$mutant"
    if MK="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'the small-eMMC table is not shipped' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'the small-eMMC table is not shipped' caught"
    fi

    cp "$RELEASE" "$mutant"
    sed -i '/squashfs-gpt-7405568.bin/d' "$mutant"
    if RELEASE="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'a built artifact is never uploaded' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'a built artifact is never uploaded' caught"
    fi

    rm -f "$mutant"
    return "$failed"
}

if [ "${1:-}" = "--self-check" ]; then
    echo "== self-check =="
    run_suite || exit 1
    echo
    self_check || exit 1
    echo "self-check passed"
    exit 0
fi

run_suite
