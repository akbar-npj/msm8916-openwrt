#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Hardware-free tests for the ext2/extlinux boot partition and lk2nd board
# selection plumbing.
#
#   bash tests/lk2nd-extlinux/run.sh

set -u

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
BOOTFS="$ROOT/msm89xx/image/generate_bootfs.sh"
BP="$ROOT/scripts/board-profiles.py"
BUILD_RECOVERY="$ROOT/build-recovery.sh"

pass=0
fail=0
ok()  { pass=$((pass + 1)); printf '  ok   %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$*"; }

for tool in mke2fs debugfs e2fsck gzip; do
    command -v "$tool" >/dev/null 2>&1 || {
        echo "lk2nd-extlinux: missing required tool: $tool" >&2
        exit 2
    }
done

TMP=$(mktemp -d /tmp/lk2nd-extlinux.XXXXXX)
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$TMP/dtbs"
python3 - "$ROOT" <<'PY' > "$TMP/dts-list"
import glob, json, os, sys
root = sys.argv[1]
for path in sorted(glob.glob(os.path.join(root, 'msm89xx/boards/*.json'))):
    print(json.load(open(path, encoding='utf-8'))['dts'])
PY

while IFS= read -r dts; do
    printf 'fake-dtb-%s\n' "$dts" > "$TMP/dtbs/image-$dts.dtb"
done < "$TMP/dts-list"

printf 'Linux version 6.12.122-test (builder@test) #1 SMP\n' > "$TMP/Image"
gzip -9n -c "$TMP/Image" > "$TMP/vmlinuz.gz"

DTS_ARGS=()
while IFS= read -r dts; do
    DTS_ARGS+=(--dts "$dts")
done < "$TMP/dts-list"

"$BOOTFS" --out "$TMP/boot.img" --board generic-mf601stc-v02 \
    --kernel "$TMP/vmlinuz.gz" --dtb-dir "$TMP/dtbs" "${DTS_ARGS[@]}" \
    >"$TMP/bootfs.log" 2>&1
rc=$?
[ "$rc" -eq 0 ] && [ -s "$TMP/boot.img" ] \
    && ok "generate_bootfs builds an image for a manifest device" \
    || bad "generate_bootfs builds an image for a manifest device (rc=$rc: $(cat "$TMP/bootfs.log"))"

size=$(wc -c < "$TMP/boot.img")
[ "$size" -eq $((16 * 1024 * 1024)) ] \
    && ok "bootfs is a fixed 16 MiB image" \
    || bad "bootfs is a fixed 16 MiB image (got $size)"

magic=$(dd if="$TMP/boot.img" bs=1 skip=1080 count=2 status=none | od -An -tx1 | tr -d ' \n')
[ "$magic" = "53ef" ] && ok "bootfs has an ext2 superblock" \
    || bad "bootfs has an ext2 superblock (magic=$magic)"

e2fsck -fn "$TMP/boot.img" >/dev/null 2>&1 \
    && ok "bootfs passes e2fsck" \
    || bad "bootfs passes e2fsck"

id=$(debugfs -R 'cat /extlinux/board-id' "$TMP/boot.img" 2>/dev/null | tr -d '\r\n')
[ "$id" = "mf601stc-v02,generic" ] \
    && ok "board-id matches the manifest's first compatible" \
    || bad "board-id matches the manifest's first compatible (got '$id')"

debugfs -R 'cat /extlinux/extlinux.conf' "$TMP/boot.img" 2>/dev/null > "$TMP/extlinux.conf"
grep -q '^label openwrt$' "$TMP/extlinux.conf" &&
grep -q 'kernel /boot/vmlinuz' "$TMP/extlinux.conf" &&
grep -q 'fdtdir /dtbs' "$TMP/extlinux.conf" &&
grep -q 'append earlycon console=tty0 console=ttyMSM0,115200 root=/dev/mmcblk0p14 rootfstype=squashfs rootwait$' "$TMP/extlinux.conf" &&
! grep -qE 'ignore_loglevel|oops=panic|init_on_alloc|init_on_free|panic=5' "$TMP/extlinux.conf" \
    && ok "extlinux.conf selects /boot/vmlinuz, fdtdir /dtbs and shared default cmdline" \
    || bad "extlinux.conf selects /boot/vmlinuz, fdtdir /dtbs and shared default cmdline"

debugfs -R "dump /boot/vmlinuz $TMP/out-vmlinuz" "$TMP/boot.img" >/dev/null 2>&1
cmp -s "$TMP/vmlinuz.gz" "$TMP/out-vmlinuz" \
    && ok "kernel is stored unchanged at /boot/vmlinuz" \
    || bad "kernel is stored unchanged at /boot/vmlinuz"

missing=0
while IFS= read -r dts; do
    debugfs -R "stat /dtbs/qcom/$dts.dtb" "$TMP/boot.img" >/dev/null 2>&1 || missing=$((missing + 1))
done < "$TMP/dts-list"
[ "$missing" -eq 0 ] && ok "all 14 board DTBs are present under /dtbs/qcom" \
    || bad "all 14 board DTBs are present under /dtbs/qcom (missing $missing)"

debugfs -R "dump /dtbs/qcom/msm8916-generic-mf601stc-v02.dtb $TMP/own.dtb" "$TMP/boot.img" >/dev/null 2>&1
debugfs -R "dump /dtbs/qcom/msm8916-yiming-uz801v3.dtb $TMP/legacy.dtb" "$TMP/boot.img" >/dev/null 2>&1
cmp -s "$TMP/own.dtb" "$TMP/legacy.dtb" \
    && ok "legacy lk2nd DTB name aliases the board's own DTB" \
    || bad "legacy lk2nd DTB name aliases the board's own DTB"

if "$BOOTFS" --out "$TMP/no-such.img" --board no-such-board \
    --kernel "$TMP/vmlinuz.gz" --dtb-dir "$TMP/dtbs" "${DTS_ARGS[@]}" \
    >/dev/null 2>&1; then
    bad "generate_bootfs rejects an unknown board"
else
    ok "generate_bootfs rejects an unknown board"
fi

# uz801v3's own DTB is the legacy name; its bootfs must build without a
# same-file cp failure.
"$BOOTFS" --out "$TMP/uz801.img" --board yiming-uz801v3 \
    --kernel "$TMP/vmlinuz.gz" --dtb-dir "$TMP/dtbs" "${DTS_ARGS[@]}" \
    >"$TMP/uz801.log" 2>&1
rc=$?
[ "$rc" -eq 0 ] && [ -s "$TMP/uz801.img" ] \
    && ok "generate_bootfs builds uz801v3 whose DTB already uses the legacy name" \
    || bad "generate_bootfs builds uz801v3 whose DTB already uses the legacy name (rc=$rc: $(cat "$TMP/uz801.log"))"

# build-recovery.sh must be able to read its kernel from an ext2 bootfs.
{
    echo '#!/usr/bin/env bash'
    sed -e '/^set -euo pipefail$/d' -e '/^COMMAND=/,$d' "$BUILD_RECOVERY"
    echo 'REPO_DIR="$1"; RECOVERY_DIR="$(dirname "$1")"'
    echo 'is_extlinux_bootfs "$2" && echo yes || echo no'
    echo 'kid="$(kernel_id "$2")" || exit 1'
    echo 'printf "%s\n" "$kid"'
} > "$TMP/recovery-defs.sh"
rec_out=$(bash "$TMP/recovery-defs.sh" "$ROOT" "$TMP/boot.img" 2>/dev/null)
printf '%s\n' "$rec_out" | grep -qx 'yes' &&
printf '%s\n' "$rec_out" | grep -q 'Linux version 6.12.122-test' \
    && ok "build-recovery recognizes ext2 bootfs and reads its kernel banner" \
    || bad "build-recovery recognizes ext2 bootfs and reads its kernel banner" "$rec_out"

# Sysupgrade must carry the ext2 bootfs image, not the bare kernel.
if grep -q 'IMAGE/sysupgrade.bin := generate-bootfs | sysupgrade-tar kernel=' \
    "$ROOT/msm89xx/image/msm8916.mk"; then
    ok "sysupgrade tar writes the extlinux bootfs to the boot partition"
else
    bad "sysupgrade tar writes the extlinux bootfs to the boot partition"
fi

# Every board keeps stock sbl1/rpm; firmware bundles only aboot/hyp/tz.
if ! grep -Eq 'dragonboard-410c-bootloader-emmc-linux-176/(rpm|sbl1)\.mbn' \
    "$ROOT/msm89xx/image/generate_firmware.sh"; then
    ok "firmware bundle omits DragonBoard sbl1/rpm (stock preserved on every board)"
else
    bad "firmware bundle omits DragonBoard sbl1/rpm (stock preserved on every board)"
fi

# The lk2nd patch stack must apply cleanly to the checked-out source when
# present (developer environment only; CI may not have the download cache).
LK2ND_SRC="$ROOT/openwrt/dl/msm8916-firmware/lk2nd"
if [ -d "$LK2ND_SRC/.git" ]; then
    mkdir -p "$TMP/lk2nd-files"
    grep -h '^diff --git a/' "$ROOT"/msm89xx/image/lk2nd-patches/*.patch 2>/dev/null |
        awk '{print $3}' | sed 's|^a/||' | sort -u |
        while IFS= read -r f; do
            mkdir -p "$TMP/lk2nd-files/$(dirname "$f")"
            cp "$LK2ND_SRC/$f" "$TMP/lk2nd-files/$f"
        done
    apply_ok=1
    for p in "$ROOT"/msm89xx/image/lk2nd-patches/*.patch; do
        if ! patch -d "$TMP/lk2nd-files" -p1 --forward --silent \
                --no-backup-if-mismatch < "$p"; then
            apply_ok=0
            break
        fi
    done
    [ "$apply_ok" -eq 1 ] && ok "lk2nd patch stack applies cleanly to upstream source" \
        || bad "lk2nd patch stack applies cleanly to upstream source"
fi

echo
printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
