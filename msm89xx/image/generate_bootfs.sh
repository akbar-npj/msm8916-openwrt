#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Build the ext2 boot filesystem read by lk2nd's extlinux loader.
#
# Layout:
#   /boot/vmlinuz                 gzip-compressed kernel (no appended DTB)
#   /dtbs/qcom/<board>.dtb        every board DTB for the universal image
#   /extlinux/extlinux.conf       lk2nd selects the DTB via fdtdir
#   /extlinux/board-id            persistent compatible for initial selection
#
# The board-id file lets lk2nd choose the right control device-tree node even
# for boards that share the same stock cmdline/panel.  If it is missing or
# invalid, lk2nd falls back to automatic device detection.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd -P)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd -P)"
BOOTFS_SIZE_MIB="${BOOTFS_SIZE_MIB:-16}"

OUT=""
BOARD=""
KERNEL=""
DTB_DIR=""
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd -P)"
DTS=()

die() {
    echo "generate_bootfs: $*" >&2
    exit 1
}

while [ $# -gt 0 ]; do
    case "$1" in
        --out) OUT="$2"; shift 2 ;;
        --root) ROOT="$2"; shift 2 ;;
        --board) BOARD="$2"; shift 2 ;;
        --kernel) KERNEL="$2"; shift 2 ;;
        --dtb-dir) DTB_DIR="$2"; shift 2 ;;
        --dts) DTS+=("$2"); shift 2 ;;
        *) die "unknown argument: $1" ;;
    esac
done

[ -n "$OUT" ] || die "--out is required"
[ -n "$BOARD" ] || die "--board is required"
[ -n "$KERNEL" ] && [ -f "$KERNEL" ] || die "--kernel must point to a file"
[ -n "$DTB_DIR" ] && [ -d "$DTB_DIR" ] || die "--dtb-dir must point to a directory"
[ ${#DTS[@]} -gt 0 ] || die "at least one --dts is required"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"; rm -f "$OUT.tmp"' EXIT

ROOT="$ROOT" BOARD="$BOARD" python3 - <<'PY' > "$TMP/board-info"
import glob, json, os, re, sys
root = os.environ["ROOT"]
board = os.environ["BOARD"]
for path in sorted(glob.glob(os.path.join(root, "msm89xx/boards/*.json"))):
    doc = json.load(open(path, encoding="utf-8"))
    if board in (doc.get("alias"), doc.get("device")):
        cmdline = doc.get("cmdline")
        if not cmdline:
            mk = open(os.path.join(root, "msm89xx/image/msm8916.mk"), encoding="utf-8").read()
            m = re.search(r"^define Device/msm8916\n(.*?)^endef", mk, re.S | re.M)
            cm = re.search(r"^\s*CMDLINE\s*:=\s*\"([^\"]*)\"", m.group(1), re.M) if m else None
            cmdline = cm.group(1) if cm else ""
        print(doc["compatibles"][0])
        print(doc["dts"])
        print(cmdline)
        break
else:
    sys.exit("unknown board: %s" % board)
PY
BOARD_ID="$(sed -n '1p' "$TMP/board-info")"
BOARD_DTS="$(sed -n '2p' "$TMP/board-info")"
BOARD_CMDLINE="$(sed -n '3p' "$TMP/board-info")"

STAGE="$TMP/stage"
mkdir -p "$STAGE/extlinux" "$STAGE/boot" "$STAGE/dtbs/qcom"

cp "$KERNEL" "$STAGE/boot/vmlinuz"
printf '%s\n' "$BOARD_ID" > "$STAGE/extlinux/board-id"

cat > "$STAGE/extlinux/extlinux.conf" <<EOF
default openwrt

label openwrt
	kernel /boot/vmlinuz
	fdtdir /dtbs
	append $BOARD_CMDLINE
EOF

for dts in "${DTS[@]}"; do
    src="$DTB_DIR/image-$dts.dtb"
    [ -f "$src" ] || die "missing DTB: $src"
    cp "$src" "$STAGE/dtbs/qcom/$dts.dtb"
done

# Compatibility with the previous per-board lk2nd build, which hardcoded
# LK2ND_COMPATIBLE=yiming,uz801-v3 and therefore looks for this DTB name when
# booting via extlinux.  The new unified lk2nd selects BOARD_DTS via board-id.
[ -f "$STAGE/dtbs/qcom/$BOARD_DTS.dtb" ] ||
    die "board DTS $BOARD_DTS is not in --dts list"
# uz801v3's own DTB is already named msm8916-yiming-uz801v3.dtb; copying it
# onto itself fails ("are the same file").
if [ "$BOARD_DTS" != "msm8916-yiming-uz801v3" ]; then
    cp "$STAGE/dtbs/qcom/$BOARD_DTS.dtb" \
       "$STAGE/dtbs/qcom/msm8916-yiming-uz801v3.dtb"
fi

USED_KB="$(du -sk "$STAGE" | awk '{print $1}')"
LIMIT_KB=$((BOOTFS_SIZE_MIB * 1024))
if [ "$USED_KB" -ge "$LIMIT_KB" ]; then
    die "boot files ($USED_KB KiB) do not fit in ${BOOTFS_SIZE_MIB} MiB bootfs"
fi

truncate -s "${BOOTFS_SIZE_MIB}M" "$OUT.tmp"
mke2fs -q -F -t ext2 -b 1024 -I 128 \
    -O ^dir_index,^resize_inode \
    -L boot -d "$STAGE" "$OUT.tmp"
mv "$OUT.tmp" "$OUT"

echo "Generated bootfs: $OUT (${BOOTFS_SIZE_MIB} MiB, board-id=$BOARD_ID)"
