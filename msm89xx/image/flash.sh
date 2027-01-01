#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Flash OpenWrt to MSM8916 devices entirely via EDL.
# Five modes:
#   migrate     - stock Android -> OpenWrt (repartition + bootloader + boot + rootfs)
#   update      - existing OpenWrt -> OpenWrt (boot + rootfs only)
#   bootloader  - existing OpenWrt -> update aboot/hyp/tz (+ recovery); keeps
#                 sbl1/rpm, GPT, boot/rootfs, overlay and misc untouched
#   repartition - existing OpenWrt -> OpenWrt with a new partition table
#                 (GPT + misc + recovery + overlay wipe; boot/rootfs untouched)
#   backup      - dump the ENTIRE device (all partitions) to ./dump/ via EDL,
#                 before you flash anything. Make a copy of it.
# Prerequisites: edl
# Usage: run from the build output directory (bin/targets/...)

set -euo pipefail

# Temp files - cleaned up on exit
firmware_tmp=""
gpt_tmp=""
trap 'rm -rf "$firmware_tmp" "$gpt_tmp" "$INPUT_DIGESTS"' EXIT

# rootfs_data occupies the tail of the eMMC (several GiB). For a "factory clean"
# overlay we only destroy the primary ext4 superblock: the boot hook
# lib/preinit/79-check-rootfs-data probes ONLY the primary superblock and
# reformats with `mkfs.ext4 -q -F -L rootfs_data` when it is gone. The old
# filesystem beyond this window is logically overwritten by that mkfs.
# 4096 sectors = 2 MiB (superblock at byte 1024, wide margin).
#
# The wipe is done with a raw zero-write ("edl ws"), NOT "edl e"/"edl ep":
# see wipe_rootfs_data() for why the erase op is unusable on this device.
ROOTFS_DATA_WIPE_SECTORS="${ROOTFS_DATA_WIPE_SECTORS:-4096}"

# The DragonBoard 410c images an older release wrote to every board except
# MF601. A partition is 512 KiB but the .mbn files are shorter, so compare
# only the leading .mbn bytes. Used to warn/refuse when an old r1 install is
# mistaken for a stock one; these hashes are the ones shipped in
# dragonboard-410c-bootloader-emmc-linux-176.zip.
DRAGONBOARD_SBL1_BYTES=258568
DRAGONBOARD_SBL1_SHA256=c4a0d1bae403d8ba976b3c5282d2b14d7718363ab19c0dd8154b16d0727a8677
DRAGONBOARD_RPM_BYTES=154804
DRAGONBOARD_RPM_SHA256=9b1c3b84678dece48c7ace304e81a2277aa51b1ca5d7fd753953c2e135b02319

MODE=""
ERASE_CONFIG=""      # update only: "keep" or "erase"
ASSUME_YES=false
REFRESH_BACKUP=false   # --refresh-backup: re-read saved/ even if complete
ALLOW_MISSING_RECOVERY=false  # migrate/repartition: allow no recovery-<board>.img
LOCAL_MANIFEST=""             # --local-manifest: build-generated checksum record
INPUT_DIGESTS=""             # temp file of verified basename/digest pairs
# Written by restore_radio() before the first radio write and removed by a
# successful do_migrate(). It records an interrupted restore; it does not
# identify the device that owns ./saved/.
RADIO_RESTORE_MARKER="saved/.restore-in-progress"
BOARD_TOKEN=""       # e.g. "mifib-v12"; selects which board's images to use
GPT_DUMP=""
TOT_SECTORS=""
boot_path=""
rootfs_path=""
gpt_path=""
recovery_path=""
firmware_dir=""
DUMP_DIR=""           # --mode backup partition-wise output dir (default ./<device>-dump)
DUMP_MODE=""          # --mode backup method: full | partitions (empty = prompt)
DEVICE_NAME=""        # --device-name: names the dump; resolved/prompted if empty
DEVICE_NAME_FILE=".flash-device-name"   # remembers which unit a dump belongs to

die() {
    echo "[-] Error: $*" >&2
    exit 1
}

require_cmd() {
    command -v "$1" >/dev/null 2>&1 || die "required command not found: $1"
}

usage() {
    cat <<'EOF'
Flash OpenWrt to MSM8916 devices via EDL.

Usage: flash.sh [options]

Options:
  --mode migrate     Stock Android -> OpenWrt (repartition + bootloader).
  --mode update      Existing OpenWrt -> OpenWrt (boot + rootfs only).
  --mode bootloader  Existing OpenWrt -> new bootloader (aboot + hyp + tz,
                     plus recovery if the board has one). Keeps sbl1/rpm, GPT,
                     boot, rootfs, rootfs_data and misc untouched.
  --mode repartition Existing OpenWrt -> new partition table (GPT + misc +
                     recovery), wiping the overlay. boot/rootfs are kept, so
                     follow with --mode update on an older rootfs (see the
                     recovery README: the boot-count hook lives in userspace).
  --mode backup      Dump the whole device before flashing. The dump is named
                     after the device so a dump from another unit is never
                     mistaken for this one. Two methods:
                       1) full raw image   -> ./<device>-dump.bin  (edl rf)
                       2) partition-wise   -> ./<device>-dump/      (edl rl)
                     Interactive prompt unless --dump-mode is given.
  --device-name <n>  Name for this device's dump (also used to match a prior
                     dump before flashing). Asked interactively if omitted.
  --dump-mode {full|partitions}
                     Force the --mode backup method (default: prompt / partitions).
  --dump-dir <path>  Output dir for partition-wise dump (default: ./<device>-dump).
  --erase-config     Update mode: wipe the rootfs_data overlay (factory clean).
  --keep-config      Update mode: keep /etc, packages and dumped firmware.
  --yes              Skip the interactive confirmation. Requires --mode.
  --allow-missing-recovery
                     With --mode migrate or --mode repartition: allow the
                     board's recovery-<board>.img to be absent and leave the
                     recovery partition without a rescue image. Useful for
                     boards whose frozen recovery image is not available yet;
                     flash a verified recovery-<board>.img later with
                     --mode bootloader when it becomes available.
  --local-manifest <file>
                     Verify selected inputs against a manifest generated by
                     scripts/gen-local-manifest.py for a locally built firmware
                     ZIP and image set (board line plus sha256 and size per
                     file) instead of a release sha256sums file. The manifest
                     must be given explicitly; a published-release sha256sums
                     failure never falls back to it. A manifest cannot make a
                     loose .mbn folder acceptable.
  --refresh-backup   Re-read the 7 radio partitions into ./saved/ even when a
                     complete backup is already there (default: keep it).
  --board <name>     Use this board's images, e.g. --board mifib-v12.  The
                     token must match the board filenames exactly (e.g.
                     mf601stc-v02, not mf601stc-v2).  Required when the
                     directory holds more than one board.
  --help             Show this help.

With no options an interactive menu is shown.
EOF
}

# Sector count a GPT image was built for: the primary header at LBA 1 stores
# the backup header LBA at byte offset 32, and the table is laid out to end at
# the last sector of the medium.
gpt_sectors() {
    local alt_lba
    alt_lba=$(od -An -tu8 -j 544 -N 8 "$1" | tr -d '[:space:]')
    if [ -z "$alt_lba" ] || ! [[ "$alt_lba" =~ ^[0-9]+$ ]] || (( alt_lba < 67 )); then
        return 1
    fi
    echo $((alt_lba + 1))
}

# Sector count of the medium, from the dump check_edl captured.
device_sectors() {
    local hex
    hex=$(printf '%s\n' "$GPT_DUMP" | sed -n 's/.*sectors:\(0x[0-9A-Fa-f][0-9A-Fa-f]*\).*/\1/p' | tail -n 1)
    if [ -z "$hex" ]; then
        return 1
    fi
    echo $((hex))
}

# Choose the GPT table to write, and refuse when none of them fits.
#
# Units of the same board carry different eMMC sizes (7,634,944 vs 7,405,568
# sectors on ufi003-mb-v02), and the table is laid out to end at the last
# sector: flash_gpt writes the backup entries at TOT_SECTORS-33 and the backup
# header at TOT_SECTORS-1. Taking TOT_SECTORS from the image itself, as this
# script used to, can only ever agree with the image, so a table built for the
# larger part was written past the end of a smaller one. The firehose rejected
# those writes, the script still exited 0, and the unit stayed in EDL (#71).
#
# Exact match wins. Otherwise take the largest table that fits, which is what
# keeps a third population from bricking. Otherwise refuse before the first
# sector is written.
select_gpt() {
    local dev img f size best="" best_size=0

    dev=$(device_sectors) || die "cannot read the medium's sector count from 'edl printgpt'.
    The dump has no 'sectors:0x...' line, and this script will not guess: a
    table written past the end of the medium leaves the unit in EDL with a
    zero exit status. Report this, do not retry with a different mode."
    img=$(gpt_sectors "$gpt_path") || die "cannot read the sector count from $(basename "$gpt_path")"

    if (( img <= dev )); then
        TOT_SECTORS="$img"
        if (( img < dev )); then
            echo "[!] the table ends $((dev - img)) sectors before the end of the medium" >&2
        fi
        return 0
    fi

    for f in *-squashfs-gpt*.bin; do
        if [ ! -f "$f" ]; then
            continue
        fi
        if [ -n "$BOARD_TOKEN" ] && [[ "$(board_token "$f")" != "$BOARD_TOKEN" ]]; then
            continue
        fi
        if ! size=$(gpt_sectors "$f"); then
            continue
        fi
        if (( size > dev )); then
            continue
        fi
        if (( size > best_size )); then
            best="$f"
            best_size="$size"
        fi
    done

    if [ -z "$best" ]; then
        die "no GPT table here fits this device.
    device: $dev sectors
    table:  $(basename "$gpt_path"), built for $img sectors

    A table whose backup header sits past the last sector cannot be written,
    and writing one is what leaves a unit in EDL. This unit has a different
    eMMC population from the one this release was built for."
    fi

    echo "[!] $(basename "$gpt_path") is built for $img sectors; using $(basename "$best") ($best_size) instead" >&2
    gpt_path="$best"
    TOT_SECTORS="$best_size"
}

parse_args() {
    local saw_keep=false saw_erase=false
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --mode)
                [[ $# -ge 2 ]] || die "--mode requires an argument"
                MODE="$2"
                [[ "$MODE" == "migrate" || "$MODE" == "update" || \
                   "$MODE" == "bootloader" || "$MODE" == "repartition" || \
                   "$MODE" == "backup" ]] \
                    || die "--mode must be 'migrate', 'update', 'bootloader', 'repartition' or 'backup'"
                shift 2
                ;;
            --erase-config)
                saw_erase=true; ERASE_CONFIG="erase"; shift ;;
            --keep-config)
                saw_keep=true; ERASE_CONFIG="keep"; shift ;;
            --yes)
                ASSUME_YES=true; shift ;;
            --allow-missing-recovery)
                ALLOW_MISSING_RECOVERY=true; shift ;;
            --local-manifest)
                [[ $# -ge 2 ]] || die "--local-manifest requires an argument"
                LOCAL_MANIFEST="$2"; shift 2 ;;
            --refresh-backup)
                REFRESH_BACKUP=true; shift ;;
            --board)
                [[ $# -ge 2 ]] || die "--board requires an argument"
                BOARD_TOKEN="$2"; shift 2 ;;
            --dump-dir)
                [[ $# -ge 2 ]] || die "--dump-dir requires an argument"
                DUMP_DIR="$2"; shift 2 ;;
            --dump-mode)
                [[ $# -ge 2 ]] || die "--dump-mode requires an argument"
                DUMP_MODE="$2"
                [[ "$DUMP_MODE" == "full" || "$DUMP_MODE" == "partitions" ]] \
                    || die "--dump-mode must be 'full' or 'partitions'"
                shift 2 ;;
            --device-name)
                [[ $# -ge 2 ]] || die "--device-name requires an argument"
                DEVICE_NAME="$2"; shift 2 ;;
            --help|-h)
                usage; exit 0 ;;
            *)
                die "unknown option: $1 (try --help)" ;;
        esac
    done

    if [[ "$saw_keep" == true && "$saw_erase" == true ]]; then
        die "--keep-config and --erase-config are mutually exclusive"
    fi
    if [[ "$ERASE_CONFIG" == "erase" && "$MODE" != "update" ]]; then
        die "--erase-config is only valid with --mode update"
    fi
    if [[ "$ERASE_CONFIG" == "keep" && "$MODE" != "update" ]]; then
        die "--keep-config is only valid with --mode update"
    fi
    if [[ "$ASSUME_YES" == true && -z "$MODE" ]]; then
        die "--yes requires --mode (refusing to guess in unattended mode)"
    fi
    if [[ "$ALLOW_MISSING_RECOVERY" == true && -n "$MODE" && \
          "$MODE" != "migrate" && "$MODE" != "repartition" ]]; then
        die "--allow-missing-recovery is only valid with --mode migrate or --mode repartition"
    fi
}

show_menu() {
    echo "=== OpenWrt MSM8916 EDL Flash Script ==="
    echo
    echo "  1) Migrate from stock Android to OpenWrt"
    echo "     (DESTRUCTIVE: repartitions the eMMC, flashes the bootloader,"
    echo "      wipes Android)"
    echo "  2) Update an existing OpenWrt install"
    echo "     (flashes boot + rootfs only; partition table left untouched)"
    echo "  3) Update the bootloader of an existing OpenWrt install"
    echo "     (flashes aboot + hyp + tz and recovery; keeps sbl1/rpm, GPT,"
    echo "      boot, rootfs, overlay and misc untouched)"
    echo "  4) Repartition an existing OpenWrt install"
    echo "     (rewrites the GPT, adds misc + recovery, wipes the overlay;"
    echo "      boot + rootfs are kept)"
    echo "  5) Back up the whole device (EDL dump - do this FIRST; named after the device)"
    echo
    local choice
    while true; do
        read -r -p "Choice [1/2/3/4/5]: " choice
        case "$choice" in
            1) MODE="migrate"; return ;;
            2) MODE="update";  return ;;
            3) MODE="bootloader"; return ;;
            4) MODE="repartition"; return ;;
            5) MODE="backup"; return ;;
            *) echo "[!] Please enter 1, 2, 3, 4 or 5." ;;
        esac
    done
}

find_image() {
    local dir="$1" pattern="$2" file
    file=$(find "$dir" -maxdepth 1 -type f -name "$pattern" 2>/dev/null \
           | while read -r f; do
                 if [[ -z "$BOARD_TOKEN" ]] || [[ "$(board_token "$f")" == "$BOARD_TOKEN" ]]; then
                     printf '%s\n' "$f"
                 fi
             done | sort | head -n 1 || true)
    if [[ -z "${file:-}" ]]; then
        echo "[-] Error: Image not found with pattern: $pattern (board: ${BOARD_TOKEN:-any})" >&2
        return 1
    fi
    echo "$file"
}

# The r2 shared-rootfs release ships one rootfs image for every board
# (*-shared-squashfs-system.img); older releases and local per-board builds
# shipped a board-specific *-squashfs-system.img. Prefer the shared image and
# keep the per-board name as a compatibility fallback.
find_rootfs() {
    local dir="$1" file
    file=$(find "$dir" -maxdepth 1 -type f -name '*-shared-squashfs-system.img' \
           2>/dev/null | sort | head -n 1 || true)
    if [[ -n "${file:-}" ]]; then
        echo "$file"
        return 0
    fi
    find_image "$dir" "*-squashfs-system.img"
}

# Work out which board's images to use. Derived from the GPT filenames when
# --board was not given, so a single-board directory keeps working unchanged.
resolve_board_token() {
    [[ -n "$BOARD_TOKEN" ]] && return 0
    local tokens n
    tokens=$(find . -maxdepth 1 -type f \
                  \( -name '*-squashfs-gpt_both0.bin' -o -name '*-squashfs-boot.img' \
                     -o -name '*-firmware.zip' \) \
                  2>/dev/null \
             | while read -r f; do board_token "$f"; done | sort -u)
    n=$(printf '%s\n' "$tokens" | grep -c . || true)
    case "$n" in
        1) BOARD_TOKEN="$tokens" ;;
        0) die "no OpenWrt images found in $(pwd)" ;;
        *) die "images for several boards are present here:
$(printf '    %s\n' $tokens)
    Re-run with --board <name> to pick one." ;;
    esac
}

# Board token from an image filename, e.g.
#   ...-generic-mifib-v12-squashfs-boot.img -> "mifib-v12"
board_token() {
    local base
    base=$(basename "${1:-}")
    base=${base#*-generic-}
    base=${base%%-squashfs-*}
    base=${base%%-firmware.zip}
    printf '%s\n' "$base"
}

# Refuse an unknown --board token before EDL is touched.  In bootloader mode
# a typo used to flash aboot/hyp/tz and silently skip recovery-<typo>.img,
# leaving the old rescue partition (and its old web UI) in place.
validate_board_token() {
    [[ -n "$BOARD_TOKEN" ]] || return 0

    local tokens f token near
    tokens=$(
        find . -maxdepth 1 -type f \
            \( -name '*-squashfs-gpt_both0.bin' -o -name '*-squashfs-boot.img' \
               -o -name '*-squashfs-sysupgrade.bin' -o -name '*-firmware.zip' \
               -o -name 'recovery-*.img' \) 2>/dev/null \
        | while read -r f; do
              case "$f" in
                  ./recovery-*.img)
                      token="${f#./recovery-}"
                      printf '%s\n' "${token%.img}"
                      ;;
                  *)
                      board_token "$f"
                      ;;
              esac
          done | grep -v '^$' | sort -u
    )
    [ -n "$tokens" ] || return 0
    printf '%s\n' "$tokens" | grep -qx "$BOARD_TOKEN" && return 0

    echo "[-] Error: unknown board token '$BOARD_TOKEN'." >&2
    echo "    Boards present in this directory:" >&2
    printf '      %s\n' $tokens >&2
    near=$(printf '%s\n' "$tokens" | grep -i "^${BOARD_TOKEN%%-*}" | head -n 1 || true)
    if [[ -n "$near" ]]; then
        echo "    Did you mean '$near'?" >&2
    fi
    exit 1
}

# Like find_image but silent when absent (the recovery image only exists for
# boards whose GPT has the 'recovery' partition).
find_optional_image() {
    local dir="$1" exact="$2"
    if [[ -n "$exact" && -f "$dir/$exact" ]]; then
        printf '%s\n' "$dir/$exact"
    fi
}

# Verify the device is reachable in EDL and, for update mode, that the OpenWrt
# GPT (boot + rootfs) is already present. edl resolves partitions via the GPT,
# so update mode must never be used on a non-OpenWrt device.
check_edl() {
    require_cmd edl

    if lsusb 2>/dev/null | grep -q '05c6:9008'; then
        echo "[+] EDL device detected (05c6:9008)"
    else
        echo "[!] Warning: no 05c6:9008 device on USB; relying on edl handshake"
    fi

    echo "[*] Talking to device (edl printgpt)..."
    if ! GPT_DUMP="$(edl printgpt 2>&1)"; then
        die "edl printgpt failed - is the device in EDL mode?"
    fi

    if [[ "$MODE" == "update" || "$MODE" == "bootloader" || "$MODE" == "repartition" ]]; then
        if ! grep -qw boot <<<"$GPT_DUMP" || ! grep -qw rootfs <<<"$GPT_DUMP"; then
            die "the device does not have an OpenWrt GPT (boot/rootfs not found).
    This looks like a stock/Android device. Use 'Migrate' (mode 1) instead."
        fi
        echo "[+] OpenWrt GPT found (boot + rootfs present)"
    fi
}

# --- Input preflight ---------------------------------------------------------
# Every mutating mode verifies the selected inputs before the first write.
# A published release is verified against ./sha256sums; a local build only
# against an explicitly selected --local-manifest generated by that build.
# A sha256sums failure never falls back to the manifest, and neither record
# missing means the inputs are not trusted. Verified digests are re-checked
# immediately before each write, so a file replaced after detection is
# refused instead of written.

require_nonempty() {  # $1=file $2=label
    [[ -s "$1" ]] || die "$2 is missing or empty: $1"
}

record_input_digest() {  # $1=file
    [[ -n "$INPUT_DIGESTS" ]] || INPUT_DIGESTS=$(mktemp) || return 1
    printf '%s %s\n' "$(basename "$1")" "$(sha256sum "$1" | awk '{print $1}')" >> "$INPUT_DIGESTS"
}

check_input_digest() {  # $1=file
    # No preflight ran (direct unit call in the test suite): nothing recorded.
    [[ -n "$INPUT_DIGESTS" && -s "$INPUT_DIGESTS" ]] || return 0
    local want
    want=$(awk -v b="$(basename "$1")" '$1 == b { print $2 }' "$INPUT_DIGESTS" | head -1)
    [[ -n "$want" ]] || die "no verified digest recorded for $(basename "$1"); refusing to write it"
    local got
    got=$(sha256sum "$1" | awk '{print $1}')
    [[ "$got" == "$want" ]] || die "$(basename "$1") changed after verification; refusing to write it"
}

verify_against_trusted_record() {  # $1=file; returns 1 when no record exists
    local f="$1" base want got
    base=$(basename "$f")
    if [[ -e ./sha256sums ]]; then
        # A present but empty record is a broken published record, not an
        # absent one: falling back to a local manifest here would let an
        # explicit local build rescue a failed published check.
        [[ -s ./sha256sums ]] || die "the published checksum record ./sha256sums is present but empty; refusing to trust it. Re-download the release (with sha256sums) and re-run; a local manifest is not a fallback for a broken published record."
        want=$(awk -v b="$base" '{ fn=$2; sub(/^\*/, "", fn); sub(/^\.\//, "", fn); if (fn == b) print $1 }' ./sha256sums | head -1)
        [[ -n "$want" ]] || die "no sha256sums entry for $base; refusing to write unverified input"
        got=$(sha256sum "$f" | awk '{print $1}')
        [[ "$got" == "$want" ]] || die "$base does not match ./sha256sums; refusing to write it"
        record_input_digest "$f"
        return 0
    fi
    if [[ -n "$LOCAL_MANIFEST" ]]; then
        [[ -s "$LOCAL_MANIFEST" ]] || die "--local-manifest is missing or empty: $LOCAL_MANIFEST"
        grep -qx "board=$BOARD_TOKEN" "$LOCAL_MANIFEST" \
            || die "--local-manifest is not for board $BOARD_TOKEN; refusing to write it"
        local entry msize fsize
        entry=$(awk -v b="$base" '$1 ~ /^[0-9a-f]{64}$/ && $3 == b { print $1 " " $2 }' "$LOCAL_MANIFEST" | head -1)
        [[ -n "$entry" ]] || die "no --local-manifest entry for $base; refusing to write unverified input"
        msize=${entry#* }; want=${entry% *}
        fsize=$(wc -c < "$f" | tr -d ' ')
        got=$(sha256sum "$f" | awk '{print $1}')
        [[ "$got" == "$want" && "$fsize" == "$msize" ]] \
            || die "$base does not match --local-manifest; refusing to write it"
        record_input_digest "$f"
        return 0
    fi
    return 1
}

# mf800b and mf800b-lcd share GPT geometry and chip identity, so a stock
# target cannot be told apart from the other board by printgpt or
# getstorageinfo alone. Require an explicit board line from the device;
# the current EDL loader does not supply one, so host writes for the pair
# stay blocked.
require_board_evidence() {
    case "$BOARD_TOKEN" in
        mf800b|mf800b-lcd) ;;
        *) return 0 ;;
    esac
    local evidence
    evidence=$(edl getstorageinfo 2>/dev/null || true)
    if printf '%s\n' "$evidence" | grep -Eq "^board:[[:space:]]*${BOARD_TOKEN}[[:space:]]*$"; then
        echo "[+] Board evidence from device matches $BOARD_TOKEN"
        return 0
    fi
    die "ambiguous stock target: the device did not prove it is $BOARD_TOKEN.
    mf800b and mf800b-lcd share GPT geometry and storage-chip identity, so
    --board, --yes and the selected image names do not substitute for board
    evidence. Refusing all writes; read-only backup remains available."
}

preflight_selected_inputs() {  # $1..=files to verify
    require_board_evidence
    verify_selected_inputs "$@"
}

verify_selected_inputs() {  # $1..=files to verify (board gate already run)
    local f
    INPUT_DIGESTS=$(mktemp) || die "cannot create the verified-inputs record"
    for f in "$@"; do
        require_nonempty "$f" "selected input"
        verify_against_trusted_record "$f" \
            || die "no trusted checksum record for $(basename "$f"): place the release sha256sums beside the inputs, or generate a manifest for this local build with scripts/gen-local-manifest.py and pass --local-manifest. Refusing to write unverified input."
    done
}

# A present but empty recovery file is a broken download and is refused
# before any write even with --allow-missing-recovery; only an absent file
# can be waived. Sets NORMALISED_RECOVERY rather than echoing, so die()
# always runs in the caller's shell (a command substitution would swallow
# the exit).
normalise_recovery_path() {  # $1=path from find_optional_image
    NORMALISED_RECOVERY="$1"
    if [[ -n "$1" && ! -s "$1" ]]; then
        die "recovery image $(basename "$1") is present but empty; refusing to flash with a broken rescue image. Re-download recovery-${BOARD_TOKEN}.img and re-run."
    fi
    return 0
}

detect_images_migrate() {
    resolve_board_token
    echo "[*] Detecting OpenWrt images (board: $BOARD_TOKEN)..."
    gpt_path=$(find_image "." "*-squashfs-gpt_both0.bin") || exit 1
    boot_path=$(find_image "." "*-squashfs-boot.img")     || exit 1
    rootfs_path=$(find_rootfs ".")                         || exit 1
    recovery_path=$(find_optional_image "." "recovery-${BOARD_TOKEN}.img")
    normalise_recovery_path "$recovery_path"
    recovery_path="$NORMALISED_RECOVERY"

    select_gpt

    if gpt_has_partition "$gpt_path" recovery && [[ ! -s "${recovery_path:-}" ]]; then
        if [[ "$ALLOW_MISSING_RECOVERY" != true ]]; then
            die "this image's GPT has a 'recovery' partition but no matching recovery
    image was found in the current directory.
    Get recovery-${BOARD_TOKEN}.img from the release and re-run the script.
    To migrate without a recovery image (leaving the recovery partition
    without a working rescue system), pass --allow-missing-recovery."
        fi
        echo "[!] WARNING: recovery-${BOARD_TOKEN}.img was not found; continuing because" >&2
        echo "    --allow-missing-recovery was given. The recovery partition will NOT" >&2
        echo "    contain a working rescue image. Install a verified recovery-${BOARD_TOKEN}.img" >&2
        echo "    later (for example with '--mode bootloader' once it is available)." >&2
    fi

    echo "[+] GPT:      $(basename "$gpt_path") (${TOT_SECTORS} sectors)"
    echo "[+] Boot:     $(basename "$boot_path")"
    echo "[+] Rootfs:   $(basename "$rootfs_path")"
    if [[ -n "$recovery_path" ]]; then
        echo "[+] Recovery: $(basename "$recovery_path")"
    fi
    local -a selected=("$gpt_path" "$boot_path" "$rootfs_path")
    [[ -n "$recovery_path" ]] && selected+=("$recovery_path")
    preflight_selected_inputs "${selected[@]}"
    check_fits_partition "$boot_path" boot "$gpt_path"
    check_fits_partition "$rootfs_path" rootfs "$gpt_path"
    if [[ -n "$recovery_path" ]] && gpt_has_partition "$gpt_path" recovery; then
        check_fits_partition "$recovery_path" recovery "$gpt_path"
    fi
}

detect_images_update() {
    resolve_board_token
    echo "[*] Detecting OpenWrt images (board: $BOARD_TOKEN)..."
    boot_path=$(find_image "." "*-squashfs-boot.img")     || exit 1
    rootfs_path=$(find_rootfs ".")                         || exit 1
    recovery_path=$(find_optional_image "." "recovery-${BOARD_TOKEN}.img")
    normalise_recovery_path "$recovery_path"
    recovery_path="$NORMALISED_RECOVERY"

    echo "[+] Boot:   $(basename "$boot_path")"
    echo "[+] Rootfs: $(basename "$rootfs_path")"
    if [[ -n "$recovery_path" ]]; then
        echo "[+] Recovery: $(basename "$recovery_path")"
    fi
    local -a selected=("$boot_path" "$rootfs_path")
    [[ -n "$recovery_path" ]] && selected+=("$recovery_path")
    preflight_selected_inputs "${selected[@]}"
    check_fits_partition "$boot_path" boot
    check_fits_partition "$rootfs_path" rootfs
    if [[ -n "$recovery_path" ]]; then
        check_fits_partition "$recovery_path" recovery
    fi
}

detect_images_bootloader() {
    resolve_board_token
    echo "[*] Detecting bootloader update images (board: $BOARD_TOKEN)..."
    # The board gate runs for every write mode, including a bootloader-only
    # run with no recovery file present: an optional file must never decide
    # whether the device is identified.
    require_board_evidence
    recovery_path=$(find_optional_image "." "recovery-${BOARD_TOKEN}.img")
    normalise_recovery_path "$recovery_path"
    recovery_path="$NORMALISED_RECOVERY"
    if [[ -n "$recovery_path" ]]; then
        echo "[+] Recovery: $(basename "$recovery_path")"
        verify_selected_inputs "$recovery_path"
        check_fits_partition "$recovery_path" recovery
    else
        echo "[!] No recovery-${BOARD_TOKEN}.img found - recovery partition will be left untouched"
    fi
}

# Partition names live in the GPT entry array as UTF-16LE, so grep cannot see
# them directly: flatten the image to hex and search for the encoded name.
# Used to refuse a 'repartition' run with an ungated GPT *before* anything is
# written to the device.
gpt_has_partition() {  # $1=image  $2=partition-name
    local img="$1" lba nent esz sectors hex blob
    lba=$(od -An -tu8 -j 584 -N 8 "$img" | tr -d '[:space:]')     # header+72
    nent=$(od -An -tu4 -j 592 -N 4 "$img" | tr -d '[:space:]')    # header+80
    esz=$(od -An -tu4 -j 596 -N 4 "$img" | tr -d '[:space:]')     # header+84
    if ! [[ "$lba" =~ ^[0-9]+$ && "$nent" =~ ^[0-9]+$ && "$esz" =~ ^[0-9]+$ ]]; then
        return 1
    fi
    sectors=$(( (nent * esz + 511) / 512 ))
    # Only the PRIMARY entry array: the backup copy at the end of the image
    # carries the same names and would make an ungated GPT look gated.
    hex=$(printf '%s' "$2" | od -An -tx1 -v | tr -d '[:space:]')
    hex=$(printf '%s' "$hex" | sed 's/../&00/g')   # UTF-16LE + NUL terminator
    blob=$(dd if="$img" bs=512 skip="$lba" count="$sectors" status=none \
           | od -An -tx1 -v | tr -d '[:space:]')
    [[ "$blob" == *"$hex"* ]]
}

# Partition Length in bytes from a GPT image's primary entry array.
gpt_image_length() {  # $1=image  $2=partition-name
    local img="$1" want="$2" lba nent esz i base name start end
    lba=$(od -An -tu8 -j 584 -N 8 "$img" | tr -d '[:space:]')
    nent=$(od -An -tu4 -j 592 -N 4 "$img" | tr -d '[:space:]')
    esz=$(od -An -tu4 -j 596 -N 4 "$img" | tr -d '[:space:]')
    if ! [[ "$lba" =~ ^[0-9]+$ && "$nent" =~ ^[0-9]+$ && "$esz" =~ ^[0-9]+$ ]]; then
        return 1
    fi
    for ((i = 0; i < nent; i++)); do
        base=$(( lba * 512 + i * esz ))
        name=$(dd if="$img" bs=1 skip=$(( base + 56 )) count=72 status=none 2>/dev/null \
               | tr -d '\000')
        [[ "$name" == "$want" ]] || continue
        start=$(od -An -tu8 -j $(( base + 32 )) -N 8 "$img" | tr -d '[:space:]')
        end=$(od -An -tu8 -j $(( base + 40 )) -N 8 "$img" | tr -d '[:space:]')
        [[ "$start" =~ ^[0-9]+$ && "$end" =~ ^[0-9]+$ ]] || return 1
        echo $(( (end - start + 1) * 512 ))
        return 0
    done
    return 1
}

detect_images_repartition() {
    resolve_board_token
    echo "[*] Detecting OpenWrt images (board: $BOARD_TOKEN)..."
    gpt_path=$(find_image "." "*-squashfs-gpt_both0.bin") || exit 1
    recovery_path=$(find_optional_image "." "recovery-${BOARD_TOKEN}.img")
    normalise_recovery_path "$recovery_path"
    recovery_path="$NORMALISED_RECOVERY"

    select_gpt

    # Pre-flight, before a single sector is written: this mode exists to ADD
    # the rescue partitions, so an ungated GPT or a missing rescue image must
    # abort while the device is still untouched.
    if ! gpt_has_partition "$gpt_path" misc || \
       ! gpt_has_partition "$gpt_path" recovery; then
        die "this image's GPT has no 'misc' + 'recovery' partitions.
    Repartitioning would not add a rescue system - and would still wipe the
    overlay. Rebuild the image with GPT_RECOVERY := 1 for this board
    (msm89xx/image/msm8916.mk)."
    fi
    if [[ ! -s "${recovery_path:-}" ]]; then
        if [[ "$ALLOW_MISSING_RECOVERY" != true ]]; then
            die "no recovery image found in $(pwd) (expected: recovery-${BOARD_TOKEN}.img).
    Repartitioning would create an empty 'recovery' partition.
    Get recovery-${BOARD_TOKEN}.img from the release and re-run the script.
    To repartition without a recovery image (leaving the recovery partition
    without a working rescue system), pass --allow-missing-recovery."
        fi
        echo "[!] WARNING: recovery-${BOARD_TOKEN}.img was not found; continuing because" >&2
        echo "    --allow-missing-recovery was given. The new recovery partition will" >&2
        echo "    NOT contain a working rescue image. Install a verified" >&2
        echo "    recovery-${BOARD_TOKEN}.img later (for example with '--mode bootloader')." >&2
    fi

    echo "[+] GPT:      $(basename "$gpt_path") (${TOT_SECTORS} sectors)"
    echo "[+] Recovery: $(basename "$recovery_path")"
    echo "[*] boot + rootfs are left untouched"
    local -a selected=("$gpt_path")
    [[ -n "$recovery_path" ]] && selected+=("$recovery_path")
    preflight_selected_inputs "${selected[@]}"
    if [[ -n "$recovery_path" ]]; then
        check_fits_partition "$recovery_path" recovery "$gpt_path"
    fi
}

# Extract the Qualcomm bootloader blobs (migrate and bootloader modes).
extract_firmware() {
    echo
    echo "=== Firmware bundle (.zip) ==="
    local zip_path
    zip_path="$(find_image "." "*-firmware.zip" || true)"

    if [[ -n "${zip_path:-}" ]]; then
        echo "[*] Found firmware ZIP: $(basename "$zip_path")"
        verify_against_trusted_record "$zip_path" \
            || die "firmware ZIP $(basename "$zip_path") has no trusted checksum record; refusing to extract it. Supply the matching release sha256sums, or generate a local manifest for a locally built ZIP with scripts/gen-local-manifest.py."
        firmware_tmp="$(mktemp -d)"
        echo "[*] Extracting .mbn files..."
        unzip -q -j -d "$firmware_tmp" "$zip_path" "*.mbn" || \
            die "failed to extract .mbn files from ZIP"
        firmware_dir="$firmware_tmp"
    else
        die "no firmware ZIP found in the current directory. Refusing to use a loose .mbn folder: a --local-manifest can verify a locally built firmware ZIP, not an unpacked .mbn folder. Supply the matching, verified firmware ZIP for $BOARD_TOKEN (with the release sha256sums or an explicit manifest from scripts/gen-local-manifest.py) and re-run."
    fi

    [[ -n "$firmware_dir" && -d "$firmware_dir" ]] \
        || die "invalid firmware directory: $firmware_dir"

    echo "[*] Using firmware directory: $firmware_dir"
    echo
    # The extracted files are the bytes that will be written. Record their
    # digests now (from the verified ZIP) so the write stages re-check the
    # exact files instead of trusting a path that could be swapped later.
    if [[ -z "$INPUT_DIGESTS" || ! -s "$INPUT_DIGESTS" ]]; then
        INPUT_DIGESTS=$(mktemp) || die "cannot create the verified-inputs record"
    fi
    local part
    for part in aboot hyp tz; do
        require_nonempty "$firmware_dir/$part.mbn" "firmware $part"
        record_input_digest "$firmware_dir/$part.mbn"
    done
}

verify_mbn() {
    echo "[*] Verifying firmware partitions..."
    local parts=(aboot hyp tz) part missing=false
    for part in "${parts[@]}"; do
        if [[ ! -s "$firmware_dir/${part}.mbn" ]]; then
            echo "[-] ${part}.mbn missing or empty"
            missing=true
        else
            echo "[+] ${part}.mbn"
        fi
    done
    [[ "$missing" == false ]] || die "missing or empty required .mbn files"
}

prompt_config() {
    if [[ -n "$ERASE_CONFIG" ]]; then
        return
    fi
    echo
    echo "Config overlay (rootfs_data):"
    echo "  y) KEEP  - preserve /etc, packages and the dumped modem/Wi-Fi firmware"
    echo "  n) ERASE - wipe the overlay for a factory-clean first boot"
    echo "             (fast: 2 MiB superblock wipe, reformatted on boot;"
    echo "              modem firmware is re-dumped automatically)"
    local reply
    read -r -p "Keep configuration? [Y/n]: " reply
    case "$reply" in
        [Nn]*) ERASE_CONFIG="erase" ;;
        *)     ERASE_CONFIG="keep" ;;
    esac
}

confirm_migrate() {
    if [[ "$ASSUME_YES" == true ]]; then
        return
    fi
    echo
    echo "!!! WARNING: MIGRATE is DESTRUCTIVE !!!"
    echo "    This will repartition the eMMC, flash the bootloader and ERASE"
    echo "    stock Android (including its userdata) from this device."
    local confirm
    read -r -p "Type 'yes' to continue: " confirm
    [[ "$confirm" == "yes" ]] || { echo "[!] Cancelled"; exit 0; }
}

confirm_update() {
    if [[ "$ASSUME_YES" == true ]]; then
        return
    fi
    local confirm
    echo
    read -r -p "Continue with the update? (y/N): " confirm
    [[ "$confirm" =~ ^[Yy]$ ]] || { echo "[!] Cancelled"; exit 0; }
}

confirm_bootloader() {
    if [[ "$ASSUME_YES" == true ]]; then
        return
    fi
    local confirm
    echo
    echo "This updates aboot, hyp and tz (and recovery if present)."
    echo "sbl1/rpm, GPT, boot, rootfs, rootfs_data and misc are NOT touched."
    read -r -p "Continue with the bootloader update? (y/N): " confirm
    [[ "$confirm" =~ ^[Yy]$ ]] || { echo "[!] Cancelled"; exit 0; }
}

confirm_repartition() {
    if [[ "$ASSUME_YES" == true ]]; then
        return
    fi
    echo
    echo "!!! WARNING: REPARTITION wipes the configuration overlay !!!"
    echo "    The eMMC partition table is rewritten to add 'misc' and"
    echo "    'recovery', the rescue image is installed, and rootfs_data is"
    echo "    erased - the device will boot with FACTORY DEFAULT settings."
    echo "    boot, rootfs, the bootloader and the radio partitions are kept."
    local confirm
    read -r -p "Type 'yes' to continue: " confirm
    [[ "$confirm" == "yes" ]] || { echo "[!] Cancelled"; exit 0; }
}

# True when ./saved/ holds a complete, non-empty set of the 7 radio partitions.
saved_backup_complete() {
    local n
    for n in fsc fsg modemst1 modemst2 modem persist sec; do
        [[ -s "saved/$n.bin" ]] || return 1
    done
    return 0
}

# True when ./saved/ belongs to the device currently connected: the unit-unique
# partitions match the saved copies. modemst1 holds the per-unit NV and sec the
# device security data, so a stick cloned from a donor's NV alone still fails on
# sec. A failed or empty read counts as "not this unit": the caller then moves
# the old backup aside (never deletes it) and reads fresh.
backup_belongs_to_this_unit() {
    local probe="saved/.probe" n
    for n in modemst1 sec; do
        rm -f "$probe"
        if ! edl r "$n" "$probe" >/dev/null 2>&1 || [[ ! -s "$probe" ]]; then
            rm -f "$probe"
            return 1
        fi
        if ! cmp -s "$probe" "saved/$n.bin"; then
            rm -f "$probe"
            return 1
        fi
    done
    rm -f "$probe"
    return 0
}

# Short id for a radio backup: the CRC of its modemst1. This is a LABEL for
# humans (which directory belongs to which stick), never the reuse decision -
# that stays the byte comparison above. cksum is POSIX, so it is present on
# both Linux and macOS hosts.
radio_backup_id() { # <dir>
    local f="$1/modemst1.bin" id=""
    if [[ -s "$f" ]]; then
        id=$(cksum < "$f" 2>/dev/null | awk '{printf "%08x", $1}') || id=""
    fi
    printf '%s' "${id:-unknown}"
}

# Record which unit ./saved/ belongs to, so three identical-looking sticks can
# still be told apart by hand. Written once per backup; an old backup that
# predates the marker is labelled from its own file mtime.
write_unit_marker() { # <dir>
    local d="$1" when="" epoch
    # GNU date takes a FILE with -r, BSD/macOS takes epoch seconds, so ask stat
    # for the epoch and try both forms. Falling back to "now" only misdates a
    # backup that was taken before the marker existed.
    epoch=$(stat -c %Y "$d/modemst1.bin" 2>/dev/null ||
            stat -f %m "$d/modemst1.bin" 2>/dev/null) || epoch=""
    if [[ -n "$epoch" ]]; then
        when=$(date -u -r "$epoch" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null ||
               date -u -d "@$epoch" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null) || when=""
    fi
    if [[ -z "$when" ]]; then
        when=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    fi
    # .new + mv, like the backup files: a death mid-write must not leave a
    # half-written marker that -s would accept.
    {
        printf 'name=%s\n' "${DEVICE_NAME:--}"
        printf 'modemst1=%s\n' "$(radio_backup_id "$d")"
        printf 'saved_at=%s\n' "$when"
    } > "$d/.unit.new" || die "writing $d/.unit"
    mv -f "$d/.unit.new" "$d/.unit" || die "writing $d/.unit"
}

# One line naming the backup in ./saved/, for the messages below.
describe_saved_unit() { # <dir>
    local d="$1" u_name="" u_at=""
    [[ -s "$d/.unit" ]] || write_unit_marker "$d"
    u_name=$(sed -n 's/^name=//p' "$d/.unit" 2>/dev/null | head -1) || u_name=""
    u_at=$(sed -n 's/^saved_at=//p' "$d/.unit" 2>/dev/null | head -1) || u_at=""
    if [[ "$u_name" == "-" ]]; then
        u_name=""
    fi
    printf 'unit %s%s%s' "$(radio_backup_id "$d")" \
        "${u_name:+ ($u_name)}" "${u_at:+, saved $u_at}"
}

# Back up the device-unique radio/calibration partitions. This runs BEFORE any
# write, so if any single backup fails we abort with the device completely
# untouched. Each read is validated (exit code AND a non-empty file) so a
# "successful" but empty/truncated read can never slip through to the restore
# step after the eMMC has been repartitioned.
# True when <file> starts with the DragonBoard image an older release flashed
# for <kind> (sbl1|rpm). The partition is larger than the .mbn, so hash only
# the leading bytes that edl w wrote.
sha256_stdin() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum | awk '{print $1}'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 | awk '{print $1}'
    elif command -v openssl >/dev/null 2>&1; then
        openssl dgst -sha256 | awk '{print $NF}'
    else
        return 1
    fi
}

is_dragonboard_blob() {  # <file> <sbl1|rpm>
    local f="$1" kind="$2" bytes hash got
    case "$kind" in
        sbl1) bytes="$DRAGONBOARD_SBL1_BYTES"; hash="$DRAGONBOARD_SBL1_SHA256" ;;
        rpm)  bytes="$DRAGONBOARD_RPM_BYTES";  hash="$DRAGONBOARD_RPM_SHA256" ;;
        *) return 1 ;;
    esac
    [[ -s "$f" ]] || return 1
    got=$(head -c "$bytes" "$f" 2>/dev/null | sha256_stdin) || return 1
    [[ "$got" == "$hash" ]]
}

# Read-only check used by --mode bootloader. It never writes these partitions;
# it only tells the user whether the unit is an older r1 migration carrying the
# DragonBoard images instead of its original stock copies.
inspect_current_sbl1_rpm() {
    echo
    echo "=== Checking current sbl1/rpm (read-only) ==="
    local tmpdir n tmp inspected=false matched=false
    tmpdir=$(mktemp -d)
    for n in sbl1 rpm; do
        tmp="$tmpdir/$n.bin"
        if ! edl r "$n" "$tmp" >/dev/null 2>&1 || [[ ! -s "$tmp" ]]; then
            echo "[!] Could not read $n for inspection; this update does not modify it."
            continue
        fi
        inspected=true
        if is_dragonboard_blob "$tmp" "$n"; then
            matched=true
            echo "[!] Current $n matches the DragonBoard image from older releases."
        fi
    done
    rm -rf "$tmpdir"
    if [[ "$matched" == true ]]; then
        echo "[!] This unit was migrated with an older flash script, so its original stock"
        echo "    sbl1/rpm cannot be recovered from the device now."
        echo "    This update does NOT write sbl1 or rpm, so they stay exactly as they are."
        echo "    Restore true stock copies only from this unit's original full dump/stock backup."
    elif [[ "$inspected" == true ]]; then
        echo "[+] Current sbl1/rpm do not match the known DragonBoard images."
    fi
}

# Capture this unit's stock sbl1/rpm BEFORE rewriting the GPT. The OpenWrt
# layout places those partitions at different offsets, so skipping the writes
# after repartitioning would leave stale data there and the bootloader would
# fail to start. The saved copies are written back by flash_bootloader().
BACKUP_LOCK_FILE=".flash-backup.lock"
BACKUP_LOCK_HELD=false

acquire_backup_lock() {
    [[ "$BACKUP_LOCK_HELD" == true ]] && return 0
    command -v flock >/dev/null 2>&1 \
        || die "flock is required to guard ./saved/; refusing to touch the backup or the device."
    exec 9>"$BACKUP_LOCK_FILE" || die "cannot create $BACKUP_LOCK_FILE"
    if ! flock -n 9; then
        die "another flash is already using ./saved/ in this directory. Refusing to touch the backup or the device."
    fi
    BACKUP_LOCK_HELD=true
}

backup_stock_bootloader() {
    acquire_backup_lock
    echo
    echo "=== Stock Bootloader Backup (EDL) ==="
    mkdir -p saved
    local n tmp fsz
    for n in sbl1 rpm; do
        if [[ -s "saved/$n.bin" ]]; then
            echo "[+] Reusing saved/$n.bin (stock $n)"
        else
            tmp="saved/$n.bin.new"
            rm -f "$tmp"
            echo "[*] Backing up stock $n..."
            if ! edl r "$n" "$tmp"; then
                rm -f "$tmp"
                die "BACKUP FAILED for stock '$n' (edl read returned an error).
    No changes have been made to the device - nothing was repartitioned or flashed.
    Fix the EDL connection and run the script again."
            fi
            if [[ ! -s "$tmp" ]]; then
                rm -f "$tmp"
                die "BACKUP FAILED for stock '$n' (the file is empty or was not created).
    Refusing to repartition without the stock sbl1/rpm backup."
            fi
            if [[ "$(od -An -tx1 -N4 "$tmp" 2>/dev/null | tr -d ' \n')" != "7f454c46" ]]; then
                fsz=$(wc -c < "$tmp")
                rm -f "$tmp"
                die "BACKUP FAILED for stock '$n': the $fsz-byte partition does not start with an ELF header.
    The device may not be on the stock Android bootloader layout any more;
    refusing to overwrite the GPT with an unusable bootloader backup."
            fi
            mv -f "$tmp" "saved/$n.bin"
            echo "    -> saved/$n.bin ($(wc -c < "saved/$n.bin") bytes)"
        fi
        if is_dragonboard_blob "saved/$n.bin" "$n"; then
            die "saved/$n.bin matches the DragonBoard bootloader image, not this unit's stock $n.
    This unit was previously migrated with an older release, so the device no
    longer holds its original stock $n; saving it again cannot restore it.
    Refusing to treat a DragonBoard image as stock or repartition the device.
    Use 'flash.sh --mode bootloader' to update aboot/hyp/tz (+ recovery)
    without touching sbl1/rpm, or restore the original stock copy from this
    unit's full dump/stock backup."
        fi
    done
    echo "[+] Stock bootloader backup complete: saved/sbl1.bin and saved/rpm.bin"
}

backup_radio() {
    acquire_backup_lock
    mkdir -p saved
    echo
    echo "=== Partition Backup (EDL) ==="
    echo "[*] Saving radio/calibration partitions to ./saved/"
    echo "    (runs before anything is written; any failure aborts safely)"

    # An interrupted restore leaves $RADIO_RESTORE_MARKER behind. modemst1 and
    # sec are writable partitions, so matching them only corroborates that
    # this backup was read from a unit with the same NV and security data; it
    # does not prove the same physical unit, and a half-restored device may
    # already have diverged. Refuse automatic resume before any mutation and
    # preserve ./saved/ and the marker byte-for-byte.
    if [[ -e "$RADIO_RESTORE_MARKER" ]]; then
        die "an interrupted radio restore left $RADIO_RESTORE_MARKER in ./saved/.
    Automatic resume is refused: the marker records an interrupted restore
    and does not identify the device that owns the backup, and ./saved/ may be
    the only good copy. Stop here and preserve ./saved/ and the marker
    byte-for-byte. Inspect the device before any manual restore (see the
    restore instructions printed by a completed migrate)."
    fi

    # Guard: a COMPLETE backup is never overwritten. Re-running a flash after a
    # mid-flight failure must not replace the only good copy with the device's
    # current (possibly half-restored) state. An INCOMPLETE one is moved aside
    # rather than merged, so a stale file from another layout can never slip in.
    #
    # "Complete" alone does not prove it belongs to THIS device: ./saved/ is per
    # directory, not per unit, so flashing a second stick from the same
    # directory would write the first stick's NV and calibration onto it and its
    # modem would never attach. Reuse is safe only when the device's modemst1
    # and sec match the saved copies. On a mismatch the old backup is MOVED
    # aside, never deleted.
    local reuse=false keep
    if saved_backup_complete && [[ "$REFRESH_BACKUP" != true ]]; then
        if backup_belongs_to_this_unit; then
            echo "[+] A complete radio backup is present and its modemst1 matches"
            echo "    this device - keeping it:"
            reuse=true
        else
            local old_id
            old_id=$(radio_backup_id saved)
            keep="saved.other-unit-${old_id}.$(date +%Y%m%d-%H%M%S)"
            echo "[!] ./saved/ was taken from a DIFFERENT device: its modemst1 does"
            echo "    not match this one.  Restoring it would put another unit's modem"
            echo "    calibration, NV and 'sec' onto this device."
            echo "[!] Moving it to ./$keep (kept, not deleted) and reading THIS device."
            mv saved "$keep" || die "moving ./saved aside"
            mkdir -p saved
        fi
    elif saved_backup_complete; then
        keep="saved.old.$(date +%Y%m%d-%H%M%S)"
        echo "[!] --refresh-backup: moving the current ./saved/ to ./$keep"
        mv saved "$keep" || die "moving ./saved aside"
        mkdir -p saved
    elif [[ -d saved ]] && [[ -n "$(ls -A saved 2>/dev/null)" ]]; then
        keep="saved.partial.$(date +%Y%m%d-%H%M%S)"
        echo "[!] ./saved/ is INCOMPLETE - moving it to ./$keep before re-reading"
        mv saved "$keep" || die "moving the incomplete ./saved aside"
        mkdir -p saved
    fi

    if [[ "$reuse" == true ]]; then
        local k
        echo "    $(describe_saved_unit saved):"
        for k in fsc fsg modemst1 modemst2 modem persist sec; do
            printf '    %-9s %12s bytes\n' "$k" "$(wc -c < "saved/$k.bin")"
        done
        echo "    (pass --refresh-backup to re-read them from the device)"
        return 0
    fi

    local n tmp
    for n in fsc fsg modemst1 modemst2 modem persist sec; do
        echo "[*] Backing up $n..."
        tmp="saved/$n.bin.new"
        rm -f "$tmp"
        if ! edl r "$n" "$tmp"; then
            rm -f "$tmp"
            die "BACKUP FAILED for '$n' (edl read returned an error).
    No changes have been made to the device - nothing was repartitioned or flashed.
    Fix the EDL connection and run the script again."
        fi
        if [[ ! -s "$tmp" ]]; then
            rm -f "$tmp"
            die "BACKUP FAILED for '$n' (the backup file is empty or was not created).
    Refusing to repartition without a valid backup.
    No changes have been made to the device - nothing was repartitioned or flashed.
    Fix the EDL connection and run the script again."
        fi
        mv -f "$tmp" "saved/$n.bin"
        echo "    -> saved/$n.bin ($(wc -c < "saved/$n.bin") bytes)"
    done
    echo "[+] Backup complete: all 7 partitions saved to ./saved/"
    write_unit_marker saved
    echo "    $(describe_saved_unit saved)"
}

# Read the small radio partitions back and compare them with the backup. A
# silently truncated write is exactly what leaves a device with a corrupt
# modemst2 (no IMEI, modem detached), so this is worth the extra EDL sessions.
# Only the small partitions are read back - modem (64 MiB) and persist (32 MiB)
# would double the flash time for little gain.
verify_radio_restore() {
    local n tmp bad=0
    echo "[*] Verifying the restored partitions (read-back)..."
    for n in fsc fsg modemst1 modemst2 sec; do
        tmp=$(mktemp)
        if edl r "$n" "$tmp" >/dev/null 2>&1; then
            if cmp -s "$tmp" "saved/$n.bin"; then
                echo "    [ok] $n"
            else
                echo "    [MISMATCH] $n" >&2
                bad=1
            fi
        else
            echo "    [!] could not read '$n' back (skipped)"
        fi
        rm -f "$tmp"
    done
    if (( bad )); then
        die "read-back verification FAILED - the restored data does not match ./saved/.
    Do not boot this device yet.  Re-enter EDL and rewrite the partition(s)
    reported as MISMATCH with:
        edl w <partition> saved/<partition>.bin"
    fi
    echo "[+] Read-back verification passed"
}

restore_radio() {
    acquire_backup_lock
    echo
    echo "=== Partition Restoration (EDL) ==="
    local n len fsz attempt ok

    # Pre-flight 1: never start restoring unless every backup is present, so we
    # cannot half-restore and leave the radio partitions inconsistent.
    for n in fsc fsg modemst1 modemst2 modem persist sec; do
        [[ -s "saved/$n.bin" ]] || die "missing backup file saved/$n.bin - refusing to restore"
    done

    # Pre-flight 2: every backup must fit the partition in the CURRENT GPT.
    # This catches a ./saved/ that was taken from a different layout before a
    # single byte is written.
    for n in fsc fsg modemst1 modemst2 modem persist sec; do
        len=$(gpt_field "$n" Length)
        [[ -n "$len" ]] || continue
        fsz=$(wc -c < "saved/$n.bin")
        if (( fsz > 0x$len )); then
            die "saved/$n.bin is $fsz bytes but the '$n' partition is only $(( 0x$len )) bytes.
    That backup does not belong to this partition layout - refusing to write it.
    Nothing has been changed on the device."
        fi
    done

    # From here the radio partitions are being overwritten. Mark ./saved/ as in
    # use so a re-run after an interruption keeps it instead of re-reading a
    # half-restored device.
    : > "$RADIO_RESTORE_MARKER"

    # A write can drop the EDL session (the device resets and comes back in
    # Sahara error state). Retry, and if it still fails print an exact recipe
    # instead of leaving the user to guess.
    for n in fsc fsg modemst1 modemst2 modem persist sec; do
        ok=false
        for attempt in 1 2 3; do
            echo "[*] Restoring $n (attempt $attempt/3)..."
            if edl w "$n" "saved/$n.bin"; then ok=true; break; fi
            echo "[!] write of '$n' failed"
            if (( attempt < 3 )); then
                echo "    retrying in 3 s..."
                sleep 3
            fi
        done
        if [[ "$ok" != true ]]; then
            die "restoring '$n' failed after 3 attempts.
    The device most likely dropped out of EDL (Sahara error state). Nothing after
    '$n' was written and ./saved/ is untouched - your backups are safe.

    To finish by hand:
      1) power-cycle the device, then re-enter EDL (test point / EDL button)
      2) edl printgpt                       # the partition must be listed
      3) edl w <partition> saved/<file>.bin  # PARTITION first, FILE second
         e.g.  edl w modemst2 saved/modemst2.bin
         (fsc fsg modemst1 modemst2 modem persist sec)
      4) ./<this>-flash.sh --mode update --erase-config --yes
         # flashes boot + rootfs + recovery and wipes rootfs_data"
        fi
    done
    echo "[+] All 7 radio partitions restored"
    verify_radio_restore
}

# Sanitize a device name into a safe filename component (letters, digits, . _ -).
sanitize_device_name() {
    printf '%s' "$1" | tr -c 'A-Za-z0-9._-' '-' | sed -e 's/--*/-/g' -e 's/^-//' -e 's/-$//'
}

# Best-effort device name straight from edl (eMMC/UFS prod_name). Empty if none.
# NOTE: prod_name is the chip MODEL, not a per-unit serial, so it is only used as
# a default suggestion - the user is still asked to name the device.
edl_device_name() {
    local out prod="" line
    out=$(timeout 15 edl getstorageinfo 2>/dev/null) || return 0
    while IFS= read -r line; do
        case "$line" in
            prod_name:*) prod="${line#prod_name:}"; prod="${prod# }" ; break ;;
        esac
    done <<< "$out"
    if [[ -n "$prod" ]]; then printf '%s' "$prod"; fi
    return 0
}

# Resolve the name that identifies THIS device's dump. Order: --device-name,
# a previously saved name, then an edl-derived/board default, then ask the user.
# The result is stored in DEVICE_NAME and persisted so later runs (migrate/
# update) can tell this unit's dump apart from another device's.
resolve_device_name_for_dump() {
    if [[ -n "$DEVICE_NAME" ]]; then
        DEVICE_NAME=$(sanitize_device_name "$DEVICE_NAME")
    elif [[ -s "$DEVICE_NAME_FILE" ]]; then
        DEVICE_NAME=$(sanitize_device_name "$(cat "$DEVICE_NAME_FILE")")
    fi
    if [[ -z "$DEVICE_NAME" ]]; then
        if [[ ! -t 0 ]]; then
            die "cannot determine a device name non-interactively; pass --device-name <name>"
        fi
        local suggestion
        suggestion=$(edl_device_name)
        [[ -n "$suggestion" ]] || suggestion="$BOARD_TOKEN"
        suggestion=$(sanitize_device_name "$suggestion")
        [[ -n "$suggestion" ]] || suggestion="device"
        local entered
        while true; do
            read -r -p "Enter a unique name for THIS device (used to name the dump) [$suggestion]: " entered
            entered=$(sanitize_device_name "${entered:-$suggestion}")
            if [[ -n "$entered" ]]; then DEVICE_NAME="$entered"; break; fi
            echo "[!] Name cannot be empty - try again."
        done
    fi
    printf '%s\n' "$DEVICE_NAME" > "$DEVICE_NAME_FILE"
}

# Dump the ENTIRE device so the user has a complete image they can restore if a
# flash goes wrong - far more than the 7 radio partitions backup_radio() saves
# during migrate. The dump is NAMED AFTER THE DEVICE so a dump from one unit is
# never mistaken for another's. Two methods:
#   full       -> edl rf  ./<device>-dump.bin  (one raw image of the whole flash)
#   partitions -> edl rl  ./<device>-dump/     (one .bin per partition)
do_backup() {
    require_cmd edl
    resolve_device_name_for_dump

    local mode="$DUMP_MODE"
    if [[ -z "$mode" ]]; then
        if [[ -t 0 ]]; then
            echo
            echo "=== Full device dump (EDL) - device: $DEVICE_NAME ==="
            echo "  Back up the ENTIRE device. Choose a method:"
            echo "    1) Full raw image  (edl rf -> ./$DEVICE_NAME-dump.bin)  - one file; restore with: edl wf $DEVICE_NAME-dump.bin"
            echo "    2) Partition-wise  (edl rl -> ./$DEVICE_NAME-dump/)      - one .bin per partition; restore one with: edl w <part> $DEVICE_NAME-dump/<part>.bin"
            local reply
            read -r -p "Select [1/2] (default 2): " reply
            case "$reply" in
                1) mode="full" ;;
                *) mode="partitions" ;;
            esac
        else
            mode="partitions"
            echo "[*] Non-interactive: defaulting to partition-wise dump (edl rl)."
        fi
    fi

    case "$mode" in
        full)
            local out="$DEVICE_NAME-dump.bin"
            echo
            echo "=== Full device dump: whole flash -> ./$out (edl rf) ==="
            echo "    NOTE: this is the entire eMMC and can be several GB. Be patient."
            edl rf "$out" || die "edl rf (full dump) failed"
            echo "[+] Dump complete: $(du -h "$out" 2>/dev/null | cut -f1) written to ./$out"
            echo "[!] IMPORTANT: copy ./$out somewhere safe before flashing."
            echo "    To restore the whole device later: edl wf $out"
            ;;
        partitions|*)
            DUMP_DIR="${DUMP_DIR:-${DEVICE_NAME}-dump}"
            mkdir -p "$DUMP_DIR"
            echo
            echo "=== Full device dump: all partitions -> ./$DUMP_DIR/ (edl rl) ==="
            edl rl "$DUMP_DIR" || die "edl rl (full dump) failed"
            echo "[+] Dump complete: $(ls -1 "$DUMP_DIR" 2>/dev/null | grep -c .) partitions in ./$DUMP_DIR/"
            echo "[!] IMPORTANT: copy ./$DUMP_DIR/ somewhere safe before flashing."
            echo "    To restore one partition later: edl w <part> $DUMP_DIR/<part>.bin"
            echo "    To restore everything later:        edl wl $DUMP_DIR"
            ;;
    esac
}

# Warn (and, unless --yes, block) before any destructive operation if the user
# has not made a full device dump for THIS device yet. backup_radio() inside
# do_migrate saves the 7 radio partitions, but a full dump (flash.sh --mode
# backup) is what lets a botched flash be fully recovered - and the user must
# keep a COPY of it. The check is keyed on the device name so another unit's
# dump is never accepted as this one's backup.
encourage_backup() {
    local name="$DEVICE_NAME"
    if [[ -z "$name" && -s "$DEVICE_NAME_FILE" ]]; then
        name=$(sanitize_device_name "$(cat "$DEVICE_NAME_FILE")")
    fi

    if [[ -n "$name" ]]; then
        if [[ -s "${name}-dump.bin" ]] || { [[ -d "${name}-dump" ]] && [[ -n "$(ls -A "${name}-dump" 2>/dev/null)" ]]; }; then
            echo "[+] Full dump for '$name' found (./${name}-dump.bin or ./${name}-dump/) - good."
            return 0
        fi
        echo
        echo "!!! BACKUP RECOMMENDED BEFORE FLASHING !!!"
        echo "    No dump found for this device ('$name')."
        echo "    Make one first:   flash.sh --mode backup --device-name $name"
        if [[ "$ASSUME_YES" == true ]]; then
            echo "[!] --yes set: continuing without a dump for '$name' (not recommended)."
            return 0
        fi
        local reply
        read -r -p "Continue WITHOUT a full backup for '$name'? (y/N): " reply
        [[ "$reply" =~ ^[Yy]$ ]] || { echo "[!] Aborted - make a backup first."; exit 0; }
        return 0
    fi

    # No device name known: any dump present may belong to ANOTHER unit.
    local others
    others=$(ls -1d -- *-dump.bin *-dump/ 2>/dev/null || true)
    if [[ -n "$others" ]]; then
        echo
        echo "[!] Found dump(s) but no device name is set to match them against:"
        printf '      %s\n' $others
        echo "    These may belong to ANOTHER device. Pass --device-name <name> to"
        echo "    match this unit, or re-run --mode backup to name a fresh dump."
        if [[ "$ASSUME_YES" == true ]]; then
            echo "[!] --yes set: continuing without a verified backup (not recommended)."
            return 0
        fi
        local reply
        read -r -p "Continue WITHOUT a verified backup for this device? (y/N): " reply
        [[ "$reply" =~ ^[Yy]$ ]] || { echo "[!] Aborted - make a backup first."; exit 0; }
        return 0
    fi

    echo
    echo "!!! BACKUP RECOMMENDED BEFORE FLASHING !!!"
    echo "    Flashing can be destructive. A full device dump lets you restore"
    echo "    the original firmware if anything goes wrong."
    echo "    Make one now:   flash.sh --mode backup   (it will ask you to name this device)"
    if [[ "$ASSUME_YES" == true ]]; then
        echo "[!] --yes set: continuing without a full dump (not recommended)."
        return 0
    fi
    local reply
    read -r -p "Continue WITHOUT a full backup? (y/N): " reply
    [[ "$reply" =~ ^[Yy]$ ]] || { echo "[!] Aborted - make a backup first."; exit 0; }
}

# Flash the new GPT via raw sector writes first, so all subsequent flashes use
# the correct partition offsets from the OpenWrt GPT.
# gpt_both0.bin layout: [34 sectors primary] [32 sectors backup entries] [1 sector backup header]
flash_gpt() {
    echo
    echo "=== Flashing GPT (EDL) ==="
    check_input_digest "$gpt_path"
    # The split below reads 67 sectors; a shorter file would silently leave
    # the backup entries and header unwritten.
    [[ $(wc -c < "$gpt_path" | tr -d ' ') -ge $((67 * 512)) ]] \
        || die "GPT image $(basename "$gpt_path") is shorter than 67 sectors; refusing to flash a truncated table"
    gpt_tmp="$(mktemp -d)"
    dd if="$gpt_path" bs=512 count=34         of="${gpt_tmp}/primary.bin"        2>/dev/null
    dd if="$gpt_path" bs=512 skip=34 count=32 of="${gpt_tmp}/backup_entries.bin" 2>/dev/null
    dd if="$gpt_path" bs=512 skip=66 count=1  of="${gpt_tmp}/backup_header.bin"  2>/dev/null
    edl ws 0                      "${gpt_tmp}/primary.bin"        || die "flashing primary GPT"
    edl ws $((TOT_SECTORS - 33)) "${gpt_tmp}/backup_entries.bin" || die "flashing GPT backup entries"
    edl ws $((TOT_SECTORS - 1))  "${gpt_tmp}/backup_header.bin"  || die "flashing GPT backup header"

    # Those are raw sector writes: they do not say whether the medium accepted
    # them, and a rejected backup write is what left a unit in EDL in #71.
    # Read the table back before anything else depends on it.
    local after dev_after
    after="$(edl printgpt 2>&1)" || die "cannot re-read the GPT after flashing it"
    if ! grep -qw rootfs <<<"$after"; then
        die "the GPT at sector 0 does not list rootfs after the write - the table
    did not land. The device is unchanged at this point; do not continue."
    fi
    dev_after=$(printf '%s\n' "$after" | sed -n 's/.*sectors:\(0x[0-9A-Fa-f][0-9A-Fa-f]*\).*/\1/p' | tail -n 1)
    if [ -n "$dev_after" ] && (( dev_after < TOT_SECTORS )); then
        die "the medium reports $((dev_after)) sectors, fewer than the $TOT_SECTORS
    the table needs - the backup header is past the end of the medium."
    fi
}

flash_bootloader() {
    echo
    echo "=== Flashing Bootloader (EDL) ==="
    # Everything is checked before the first write: digests recorded from
    # the verified ZIP, and the destination Length from the GPT dump.
    local n
    for n in aboot hyp tz; do
        check_input_digest "$firmware_dir/$n.mbn"
        check_fits_partition "$firmware_dir/$n.mbn" "$n"
    done
    for n in rpm sbl1; do
        [[ -s "saved/$n.bin" ]] || die "missing saved stock $n image (saved/$n.bin); refusing to write the bootloader"
        check_fits_partition "saved/$n.bin" "$n"
    done
    edl w aboot "$firmware_dir/aboot.mbn" || die "flashing aboot"
    edl w hyp   "$firmware_dir/hyp.mbn"   || die "flashing hyp"
    echo "[*] restoring stock sbl1 and rpm saved from this device"
    edl w rpm   "saved/rpm.bin"  || die "flashing stock rpm"
    edl w sbl1  "saved/sbl1.bin" || die "flashing stock sbl1"
    edl w tz    "$firmware_dir/tz.mbn"   || die "flashing tz"
}

# Bootloader-only update: deliberately never writes sbl1/rpm. Existing
# OpenWrt installs already have the forum-required partition layout; leaving
# the pair untouched preserves both true stock copies and units previously
# migrated with the old DragonBoard blobs.
flash_bootloader_only() {
    echo
    echo "=== Flashing Bootloader (EDL) ==="
    local n
    for n in aboot hyp tz; do
        check_input_digest "$firmware_dir/$n.mbn"
        check_fits_partition "$firmware_dir/$n.mbn" "$n"
    done
    edl w aboot "$firmware_dir/aboot.mbn" || die "flashing aboot"
    edl w hyp   "$firmware_dir/hyp.mbn"   || die "flashing hyp"
    edl w tz    "$firmware_dir/tz.mbn"    || die "flashing tz"
    echo "[+] Bootloader updated; sbl1 and rpm were not written"
}

flash_boot_rootfs() {
    echo
    echo "=== Flashing OpenWrt images (EDL) ==="
    check_input_digest "$boot_path"
    check_input_digest "$rootfs_path"
    check_fits_partition "$boot_path" boot
    check_fits_partition "$rootfs_path" rootfs
    edl w boot   "$boot_path"   || die "flashing boot"
    edl w rootfs "$rootfs_path" || die "flashing rootfs"
}

# Boards whose GPT carries the gated 'misc' + 'recovery' partitions (mf800b,
# mifib-v12) get their rescue image flashed and their misc scratch partition
# zeroed. Both lookups use $GPT_DUMP, which after migrate's flash_gpt has been
# re-read against the NEW layout (the pre-migrate dump is the Android GPT,
# which also has a 'recovery' partition - at different offsets).
zero_misc() {
    local off_hex zeros
    off_hex="$(gpt_field misc Offset)"
    if [[ -z "$off_hex" ]]; then
        echo "[!] No misc partition - skipping zeroing"
        return 0
    fi
    echo "[*] Zeroing misc partition (Android bootloader-command scratch)..."
    zeros="$(mktemp)"
    dd if=/dev/zero of="$zeros" bs=512 count=2048 status=none \
        || die "creating zero image for misc"
    edl ws $(( 0x$off_hex / 512 )) "$zeros" || die "zeroing misc"
    rm -f "$zeros"
    echo "[+] misc zeroed"
}

flash_recovery() {
    local required="${1:-}"
    echo
    echo "=== Flashing recovery (EDL) ==="
    if ! grep -qw recovery <<<"$GPT_DUMP"; then
        echo "[!] No recovery partition - nothing to flash"
        return 0
    fi
    if [[ ! -s "${recovery_path:-}" ]]; then
        if [[ "$required" == "required" ]]; then
            if [[ "$ALLOW_MISSING_RECOVERY" == true ]]; then
                echo "[!] WARNING: no recovery-${BOARD_TOKEN}.img found; the recovery"
                echo "    partition will be left WITHOUT a working rescue image"
                echo "    (--allow-missing-recovery). Flash a verified recovery-${BOARD_TOKEN}.img"
                echo "    later with '--mode bootloader' when it becomes available."
                return 0
            fi
            die "this image's GPT has a 'recovery' partition but no usable recovery
    image was found in the current directory.
    Get recovery-${BOARD_TOKEN}.img from the release and re-run the script.
    To continue without a recovery image, pass --allow-missing-recovery."
        fi
        echo "[!] WARNING: recovery partition present but no usable *recovery*.img
    found in the current directory - the rescue image was NOT updated."
        return 0
    fi
    echo "[*] Flashing $(basename "$recovery_path")..."
    check_input_digest "$recovery_path"
    check_fits_partition "$recovery_path" recovery
    edl w recovery "$recovery_path" || die "flashing recovery"
    echo "[+] recovery flashed"
}

# The firehose loader this device hands out (fhprg_peek.bin) does NOT implement
# the erase op: "edl e" / "edl ep" make the target reply "No storage drive
# number", perform NO write, and yet edl still prints "Erased ..." and exits 0.
# So the overlay is wiped with a raw zero-write ("edl ws") instead, which this
# loader does support, and the result is verified by reading the superblock back.
gpt_field() {  # $1=partition-name  $2=Offset|Length  -> hex value (no 0x)
    sed -n "s/^$1:[[:space:]]*.*$2 0x\([0-9a-fA-F]*\),.*/\1/p" <<<"$GPT_DUMP" | head -n 1
}

# Refuse to write <file> to <partition> when the GPT reports a Length the file
# does not fit. An unknown Length in the live dump is not a refusal: the dump
# may predate the new layout, and the write stages re-read it where that
# matters. A selected GPT must provide the Length for a required destination.
check_fits_partition() {  # $1=file $2=partition-name [$3=GPT image]
    local len bytes fsz
    if [[ -n "${3:-}" ]]; then
        if ! len=$(gpt_image_length "$3" "$2") || [[ -z "$len" ]]; then
            die "cannot read the '$2' partition Length from $(basename "$3"); refusing to write it"
        fi
        bytes=$len
    else
        len=$(gpt_field "$2" Length)
        [[ -n "$len" ]] || return 0
        bytes=$((0x$len))
    fi
    fsz=$(wc -c < "$1" | tr -d ' ')
    if (( fsz > bytes )); then
        die "$(basename "$1") is $fsz bytes but the '$2' partition is $bytes bytes; refusing to write it"
    fi
}

preflight_mbn_fits() {  # [$1=GPT image]
    local n
    for n in aboot hyp tz; do
        check_fits_partition "$firmware_dir/$n.mbn" "$n" "${1:-}"
    done
}

preflight_saved_bootloader_fits() {  # [$1=GPT image]
    local n
    for n in rpm sbl1; do
        [[ -s "saved/$n.bin" ]] || die "missing saved stock $n image (saved/$n.bin); refusing to write the bootloader"
        check_fits_partition "saved/$n.bin" "$n" "${1:-}"
    done
}

wipe_rootfs_data() {
    local off_hex start count
    # The GPT may have just been rewritten by flash_gpt (migrate mode), so
    # re-read it instead of trusting the pre-flash dump in $GPT_DUMP: on an
    # Android -> OpenWrt migration that dump is the *Android* GPT, which has
    # no rootfs_data at all. If rootfs_data is genuinely absent there is
    # nothing to wipe - a fresh one is created and formatted on first boot.
    local gpt_out
    if ! gpt_out="$(edl printgpt 2>&1)"; then
        die "edl printgpt failed while locating rootfs_data for the overlay wipe: $gpt_out"
    fi
    GPT_DUMP="$gpt_out"
    off_hex="$(gpt_field rootfs_data Offset)"
    if [[ -z "$off_hex" ]]; then
        echo "[!] rootfs_data not present in the device GPT; skipping overlay wipe"
        return 0
    fi
    start=$(( 0x$off_hex / 512 ))
    count="$ROOTFS_DATA_WIPE_SECTORS"
    echo "[*] Wiping rootfs_data superblock (${count} sectors)..."

    local zeros
    zeros="$(mktemp)"
    dd if=/dev/zero of="$zeros" bs=512 count="$count" status=none \
        || die "creating zero image for the wipe"
    edl ws "$start" "$zeros" || die "wiping rootfs_data"
    rm -f "$zeros"

    # Verify: the ext superblock magic lives at byte 1080 (sector 2, byte 56).
    # If it is still there the wipe silently did nothing - refuse to continue.
    local sb
    sb="$(mktemp)"
    if edl rs $(( start + 2 )) 1 "$sb" >/dev/null 2>&1 && [[ -s "$sb" ]]; then
        if od -An -tx1 -j 56 -N 2 "$sb" | grep -q "53 ef"; then
            rm -f "$sb"
            die "rootfs_data superblock is still present after the wipe - refusing to continue"
        fi
    fi
    rm -f "$sb"
    echo "[+] rootfs_data wiped and verified"
}

MIGRATE_MARKER="saved/.migrate-in-progress"

# Refuse to start when a previous migrate left its pending marker. The marker
# is created after the read-only backups and before the first write, so its
# presence means an earlier migration may be incomplete.
check_migrate_marker() {
    if [[ -e "$MIGRATE_MARKER" ]]; then
        die "an earlier migration may be incomplete ($MIGRATE_MARKER present). Refusing to start again: the GPT and radio partitions may be half-migrated. Stop and preserve ./saved/ and the marker; inspect the device before any manual recovery, and do not delete the marker to force a retry."
    fi
}

# Create the pending marker exclusively: two processes in the same directory
# must not both pass the check above and both write.
begin_migrate_transaction() {
    mkdir -p saved
    ( set -o noclobber; : > "$MIGRATE_MARKER" ) 2>/dev/null \
        || die "cannot create $MIGRATE_MARKER: another migrate may already be running in this directory. Refusing to write."
}

do_migrate() {
    detect_images_migrate
    acquire_backup_lock
    check_migrate_marker
    encourage_backup
    extract_firmware
    verify_mbn
    preflight_mbn_fits "$gpt_path"
    confirm_migrate

    backup_radio
    backup_stock_bootloader
    preflight_saved_bootloader_fits "$gpt_path"
    begin_migrate_transaction
    flash_gpt
    # The GPT was just rewritten: re-read it so all partition-name lookups
    # below (misc zeroing, recovery flash, rootfs_data wipe) resolve against
    # the NEW layout, not the pre-flash (Android) dump.
    GPT_DUMP="$(edl printgpt 2>&1)" || die "re-reading the GPT after repartition"
    zero_misc
    flash_bootloader
    # Restore the device-unique radio/calibration partitions BEFORE writing the
    # OpenWrt boot/rootfs images. These blobs (modem firmware, NV/EFS, fsg, ...)
    # are what make the modem work, so they are put back first: if a restore fails
    # we abort while the boot/rootfs partitions still hold their previous (working)
    # content, and the large boot/rootfs writes can never leave the device with a
    # half-restored radio (modem offline / NV missing).
    restore_radio
    flash_boot_rootfs
    flash_recovery required
    wipe_rootfs_data

    # Every step that used ./saved/ is done: it now holds a finished backup of
    # this unit, not an interrupted restore.
    rm -f "$RADIO_RESTORE_MARKER" "$MIGRATE_MARKER"

    echo
    echo "[+] Flash completed successfully"
    echo "[*] Rebooting..."
    edl reset || die "resetting device"
}

do_update() {
    detect_images_update
    encourage_backup
    prompt_config
    if [[ "$ERASE_CONFIG" == "erase" ]]; then
        [[ -n "$(gpt_field rootfs_data Offset)" ]] \
            || die "the device GPT has no rootfs_data partition; cannot erase the overlay"
    fi
    confirm_update

    flash_boot_rootfs
    flash_recovery
    if [[ "$ERASE_CONFIG" == "erase" ]]; then
        wipe_rootfs_data
    fi

    echo
    echo "[+] Update completed successfully"
    echo "[*] Rebooting..."
    edl reset || die "resetting device"
}

do_bootloader() {
    detect_images_bootloader
    encourage_backup
    extract_firmware
    verify_mbn
    preflight_mbn_fits
    inspect_current_sbl1_rpm
    confirm_bootloader

    flash_bootloader_only
    flash_recovery

    echo
    echo "[+] Bootloader update completed successfully"
    echo "[*] sbl1, rpm, GPT, boot, rootfs, rootfs_data and misc were left untouched"
    echo "[*] Rebooting..."
    edl reset || die "resetting device"
}

# Enable the rescue system on a board that is ALREADY running OpenWrt.
# Nothing the boot path needs moves: boot (p13), rootfs (p14) and the START of
# rootfs_data are at identical offsets in the gated and ungated layouts - only
# the tail of rootfs_data is carved into misc + recovery. So this mode rewrites
# the GPT and adds those two partitions, and leaves boot/rootfs/bootloader and
# the radio partitions completely alone.
do_repartition() {
    detect_images_repartition
    encourage_backup
    confirm_repartition

    flash_gpt
    # The GPT was just rewritten: re-read it so misc / recovery / rootfs_data
    # resolve against the NEW layout. The pre-flash dump describes the old one,
    # whose rootfs_data runs ~17 MB past the new end.
    GPT_DUMP="$(edl printgpt 2>&1)" || die "re-reading the GPT after repartition"
    if ! grep -qw misc <<<"$GPT_DUMP" || ! grep -qw recovery <<<"$GPT_DUMP"; then
        die "the device GPT has no misc/recovery after the rewrite - it did not
    take effect. The device still boots normally; re-run the script."
    fi
    zero_misc
    flash_recovery required
    # Mandatory, not optional: the new rootfs_data is ~17 MB smaller than the
    # filesystem currently on it, so ext4 would refuse to mount. Zeroing the
    # superblock makes preinit format a fresh one sized to the new partition.
    wipe_rootfs_data

    # boot/rootfs were deliberately left alone, so the running system may still
    # predate the boot-count hook. Say so here instead of letting the user
    # discover it three boots later, when a healthy board drops into recovery.
    echo
    echo "[!] boot + rootfs were NOT touched.  If the installed image predates"
    echo "    reboot-edl r4 it has no /etc/rc.d/S99recovery-bootcount, and the"
    echo "    3-strike failover will send a healthy board to recovery every 3rd"
    echo "    boot.  Run '--mode update' once to install the matching boot +"
    echo "    rootfs (and make sure aboot carries the failover code)."

    echo
    echo "[+] Repartition completed successfully"
    echo "[*] Rebooting..."
    edl reset || die "resetting device"
}

main() {
    parse_args "$@"

    if [[ -z "$MODE" ]]; then
        show_menu
    fi

    if [[ "$ALLOW_MISSING_RECOVERY" == true && \
          "$MODE" != "migrate" && "$MODE" != "repartition" ]]; then
        die "--allow-missing-recovery is only valid with --mode migrate or --mode repartition"
    fi

    # Resolve before touching the device: a directory holding several boards'
    # images must never reach the flashing stage.
    resolve_board_token
    validate_board_token

    check_edl

    case "$MODE" in
        migrate)     do_migrate ;;
        update)      do_update ;;
        bootloader)  do_bootloader ;;
        repartition) do_repartition ;;
        backup)      do_backup ;;
    esac
}

# tests/flash-gpt sources this file to exercise select_gpt against a stub edl.
if [ "${FLASH_LIB_ONLY:-0}" != "1" ]; then
    main "$@"
fi
