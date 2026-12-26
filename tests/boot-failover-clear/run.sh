#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Regression test: the lk2nd boot-failover counter is cleared exactly once,
# at S99, by recovery-bootcount.init -- and only there.
#
# Why this matters (mf601stc-v02, 2026-12-24/25): after `sysupgrade -n` the
# unit reset ~5-6 minutes into the first boot. The reset is a kernel fault
# converted by `oops=panic panic=5` (see
# Docs/Boards/MF601STC_V02_FIRST_BOOT_RESET_FINDING.md). The failover counter
# only accumulates on boots that do NOT reach S99, so moving the clear
# earlier (preinit / early rc) would mask the counter -- and the fastboot
# trap -- without fixing the reset itself. This suite pins the clear to
# S99 and to the exact block lk2nd writes, so an "early clear" change is
# rejected here instead of silently shipping.
#
# Asserts:
#   - recovery-bootcount.init runs at START=99 (last rc.d script)
#   - it clears ONLY the last 512-byte block of misc (seek=2047, count=1)
#     -- the same block lk2nd writes (partition_get_offset + size - 512)
#   - it is a no-op when /dev/mmcblk0p16 does not exist (boards without misc)
#   - no preinit script clears the failover cookie
#   - no other init script writes to mmcblk0p16
#   - the lk2nd patch writes the cookie at the tail of the misc partition
#   - mf601stc-v02 keeps GPT_RECOVERY=1 (so misc/recovery exist at all)
#
#   bash tests/boot-failover-clear/run.sh

set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
INIT="$ROOT/packages/reboot-edl/files/recovery-bootcount.init"
LK2ND="$ROOT/msm89xx/image/lk2nd-patches/001-lk2nd-recovery-key-and-boot-failover.patch"
MK="$ROOT/msm89xx/image/msm8916.mk"

pass=0
fail=0
ok()  { pass=$((pass + 1)); printf '  ok   %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$*"; }

# --------------------------------------------------------------------------
# 1. Clear runs at S99, on the last 512-byte block only
# --------------------------------------------------------------------------

if grep -qx "START=99" "$INIT"; then
	ok "recovery-bootcount runs at START=99 (last rc.d script)"
else
	bad "recovery-bootcount does NOT run at START=99"
fi

if grep -q 'dd if=/dev/zero of=/dev/mmcblk0p16 bs=512 count=1 seek=2047' "$INIT"; then
	ok "clears only the last 512-byte block of misc (seek=2047 count=1)"
else
	bad "does not clear the last 512-byte block of misc (seek=2047 count=1)"
fi

if grep -q '\[ -b /dev/mmcblk0p16 \] || return 0' "$INIT"; then
	ok "no-op when /dev/mmcblk0p16 is absent (boards without misc)"
else
	bad "does not guard on /dev/mmcblk0p16 presence"
fi

# --------------------------------------------------------------------------
# 2. No early clear anywhere else (preinit or other init scripts)
# --------------------------------------------------------------------------

# Preinit runs before rc.d: a clear there would mask the counter, not fix
# the reset that caused it.
if grep -rqs 'mmcblk0p16' "$ROOT/msm89xx/base-files/lib/preinit/" 2>/dev/null; then
	bad "a preinit script writes to mmcblk0p16 (early clear masks the counter)"
else
	ok "no preinit script writes to mmcblk0p16"
fi

# Any other init script writing to the cookie block is a second clear path.
others=$(grep -rl 'mmcblk0p16' "$ROOT/msm89xx/base-files/etc/init.d/" \
	"$ROOT/packages" --include="*.init" --include="*.sh" 2>/dev/null \
	| grep -v "recovery-bootcount" || true)
if [ -z "$others" ]; then
	ok "no other init script writes to mmcblk0p16"
else
	bad "other scripts write to mmcblk0p16: $others"
fi

# --------------------------------------------------------------------------
# 3. lk2nd writes the cookie at the tail of the misc partition
# --------------------------------------------------------------------------

if grep -q 'partition_get_offset(index) + ptn_size - 512' "$LK2ND"; then
	ok "lk2nd writes the cookie at the tail of misc (offset + size - 512)"
else
	bad "lk2nd cookie offset is not the tail of the misc partition"
fi

if grep -q 'BOOT_FAILOVER_COUNT' "$LK2ND"; then
	ok "lk2nd failover is gated on BOOT_FAILOVER_COUNT"
else
	bad "lk2nd patch does not mention BOOT_FAILOVER_COUNT"
fi

# --------------------------------------------------------------------------
# 4. mf601stc-v02 actually has a misc partition to clear
# --------------------------------------------------------------------------

if sed -n '/define Device\/generic-mf601stc-v02/,/^endef/p' "$MK" \
		| grep -q 'GPT_RECOVERY := 1'; then
	ok "mf601stc-v02 sets GPT_RECOVERY=1 (misc = p16, recovery = p17)"
else
	bad "mf601stc-v02 does NOT set GPT_RECOVERY=1"
fi

echo
echo "Passed: $pass, Failed: $fail"
[ "$fail" -eq 0 ]
