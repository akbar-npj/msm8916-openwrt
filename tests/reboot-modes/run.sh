#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Guards for the LuCI reboot-mode menu (EDL / Recovery / Fastboot) and the
# flash-recovery helper that updates the recovery partition from a running
# OpenWrt system.
#
#   bash tests/reboot-modes/run.sh

set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
CTRL="$ROOT/msm89xx/base-files/usr/lib/lua/luci/controller/reboot-modes.lua"
FLASH="$ROOT/packages/reboot-edl/files/flash-recovery"
MODESH="$ROOT/packages/reboot-edl/files/reboot-mode.sh"
MODEC="$ROOT/packages/reboot-edl/src/reboot-mode-raw.c"
MAKE="$ROOT/packages/reboot-edl/Makefile"
POT="$ROOT/packages/luci-theme-feelgood/po/templates/feelgood.pot"
PO="$ROOT/packages/luci-theme-feelgood/po/ru/feelgood.po"

pass=0
fail=0
ok()  { pass=$((pass + 1)); printf '  ok   %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$*"; }

contains() {
    local pat="$1" file="$2"
    grep -Fq -- "$pat" "$file"
}
not_contains() {
    local pat="$1" file="$2"
    ! grep -Fq -- "$pat" "$file"
}
check() {
    local label="$1"
    shift
    if "$@"; then ok "$label"; else bad "$label"; fi
}

echo '== static guards =='

check "LuCI controller uses the reboot-to-fastboot mode" \
    contains 'fastboot = {' "$CTRL"
check "Fastboot menu title is translated" \
    contains 'title = _("Reboot to Fastboot")' "$CTRL"
check "Fastboot menu action points at reboot-bootloader" \
    contains 'tool  = "/sbin/reboot-bootloader"' "$CTRL"
check "LuCI System menu registers reboot_fastboot" \
    contains 'entry({"admin", "system", "reboot_fastboot"}' "$CTRL"
check "reboot_fastboot dispatches the fastboot action" \
    contains 'call("action_reboot_mode", "fastboot")' "$CTRL"
check "Fastboot strings are in the Feelgood catalog template" \
    contains 'msgid "Reboot to Fastboot"' "$POT"
check "Fastboot description string is in the catalog template" \
    contains 'msgid "Fastboot (bootloader) mode"' "$POT"
check "Russian catalog translates Reboot to Fastboot" \
    contains 'msgid "Reboot to Fastboot"' "$PO"
check "Russian catalog translates the Fastboot description" \
    contains 'msgid "Fastboot (bootloader) mode"' "$PO"

check "reboot-mode.sh maps the bootloader symlink to bootloader mode" \
    contains '*bootloader*)  MODE="bootloader" ;;' "$MODESH"
check "reboot-mode-raw.c passes bootloader to RESTART2" \
    contains '"bootloader" -> fastboot' "$MODEC"

check "reboot-edl installs flash-recovery" \
    contains '$(INSTALL_BIN) ./files/flash-recovery $(1)/sbin/flash-recovery' "$MAKE"
check "reboot-edl still installs reboot-bootloader" \
    contains 'ln -sf reboot-mode $(1)/sbin/reboot-bootloader' "$MAKE"
check "flash-recovery exists and is executable" test -x "$FLASH"
check "flash-recovery passes sh -n" sh -n "$FLASH"
check "flash-recovery locates the partition by PARTNAME=recovery" \
    contains "grep -qx 'PARTNAME=recovery'" "$FLASH"
check "flash-recovery validates the Android boot magic" \
    contains '"ANDROID!"' "$FLASH"
check "flash-recovery validates the board token in the filename" \
    contains 'image is for' "$FLASH"
check "flash-recovery accepts a required SHA-256" \
    contains 'sha256 mismatch' "$FLASH"
check "flash-recovery refuses a mounted target" \
    contains 'refusing to write a mounted partition' "$FLASH"
check "flash-recovery checks image size against the partition" \
    contains 'does not fit recovery partition' "$FLASH"
check "flash-recovery writes with conv=fsync" \
    contains 'conv=fsync' "$FLASH"
check "flash-recovery verifies the readback with cmp" \
    contains 'cmp -s -n "$size" "$IMG" "$DEV"' "$FLASH"
check "flash-recovery writes only the resolved recovery device" \
    contains 'dd if="$IMG" of="$DEV" bs=4096 conv=fsync' "$FLASH"
check "flash-recovery has no hard-coded recovery partition number" \
    not_contains 'mmcblk0p17' "$FLASH"

check "recovery docs document flash-recovery" \
    contains 'flash-recovery --sha256' "$ROOT/Docs/RECOVERY/README.md"
check "recovery docs document Reboot to Fastboot" \
    contains 'Reboot to Fastboot' "$ROOT/README.md"

echo '== flash-recovery argument handling =='

TMP=$(mktemp -d /tmp/reboot-modes.XXXXXX)
trap 'rm -rf "$TMP"' EXIT

if "$FLASH" --help >"$TMP/help" 2>&1 && grep -q 'Usage: flash-recovery' "$TMP/help"; then
    ok "--help prints usage"
else
    bad "--help prints usage"
fi

if "$FLASH" >"$TMP/noargs" 2>&1; then
    bad "missing operand is rejected"
else
    ok "missing operand is rejected"
fi

if "$FLASH" --bogus foo.img >"$TMP/bogus" 2>&1; then
    bad "unknown option is rejected"
else
    ok "unknown option is rejected"
fi

if "$FLASH" "$TMP/missing.img" >"$TMP/missing" 2>&1; then
    bad "missing image is rejected"
else
    ok "missing image is rejected"
fi

# A fake board-profile lets the pre-device checks run on a host.
cat >"$TMP/board-profile" <<'EOF'
#!/bin/sh
[ "${1:-}" = "alias" ] && printf 'mf601stc-v02\n'
EOF
chmod +x "$TMP/board-profile"

printf 'ANDROID!' >"$TMP/recovery-other.img"
if PATH="$TMP:$PATH" "$FLASH" "$TMP/recovery-other.img" >"$TMP/board" 2>&1; then
    bad "wrong-board filename is rejected"
elif grep -q "image is for 'other' but this device is 'mf601stc-v02'" "$TMP/board"; then
    ok "wrong-board filename is rejected"
else
    bad "wrong-board filename rejection message"
fi

printf 'not-an-android-image' >"$TMP/random.bin"
if PATH="$TMP:$PATH" "$FLASH" --force "$TMP/random.bin" >"$TMP/magic" 2>&1; then
    bad "non-Android image is rejected"
elif grep -q 'missing ANDROID! magic' "$TMP/magic"; then
    ok "non-Android image is rejected"
else
    bad "non-Android image rejection message"
fi

printf 'ANDROID!fake-boot-image' >"$TMP/recovery-mf601stc-v02.img"
if PATH="$TMP:$PATH" "$FLASH" --sha256 \
        0000000000000000000000000000000000000000000000000000000000000000 \
        "$TMP/recovery-mf601stc-v02.img" >"$TMP/sha" 2>&1; then
    bad "wrong SHA-256 is rejected"
elif grep -q 'sha256 mismatch' "$TMP/sha"; then
    ok "wrong SHA-256 is rejected"
else
    bad "wrong SHA-256 rejection message"
fi

echo
echo "Passed: $pass, Failed: $fail"
[ "$fail" -eq 0 ]
