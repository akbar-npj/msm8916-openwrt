#!/bin/sh
# Test: lk2nd fastboot-after-2-failures
#
# Verifies that the lk2nd patch:
# 1. Does NOT contain EDL_KEY_GPIO handling (removed - was the regression source)
# 2. Does boot to FASTBOOT (not recovery) after BOOT_FAILOVER_COUNT failures
# 3. The build system sets BOOT_FAILOVER_COUNT=2 for mf601 (not 3)
# 4. The build system does NOT set EDL_KEY_GPIO for mf601
#
# Usage: ./run.sh [patch-file] [generate-script]

PATCH_FILE="${1:-msm89xx/image/lk2nd-patches/001-lk2nd-recovery-key-and-boot-failover.patch}"
GEN_SCRIPT="${2:-msm89xx/image/generate_firmware.sh}"

if [ ! -f "$PATCH_FILE" ]; then
    echo "FAIL: patch file not found: $PATCH_FILE"
    exit 1
fi

if [ ! -f "$GEN_SCRIPT" ]; then
    echo "FAIL: generate script not found: $GEN_SCRIPT"
    exit 1
fi

PASS=0
FAIL=0

check() {
    local desc="$1"
    local result="$2"
    if [ "$result" = "0" ]; then
        echo "PASS: $desc"
        PASS=$((PASS + 1))
    else
        echo "FAIL: $desc"
        FAIL=$((FAIL + 1))
    fi
}

# Test 1: Patch does NOT contain EDL_KEY_GPIO handling
# (The EDL key caused the regression - any warm reset with GPIO 34 low entered EDL)
if grep -q "EDL_KEY_GPIO" "$PATCH_FILE"; then
    check "Patch has no EDL_KEY_GPIO block" 1
else
    check "Patch has no EDL_KEY_GPIO block" 0
fi

# Test 2: Patch boots to FASTBOOT after failures (not recovery)
# The failover should set boot_into_fastboot, not boot_into_recovery
if grep -q "boot_into_fastboot = 1" "$PATCH_FILE" && \
   ! grep -q "boot_into_recovery = 1" "$PATCH_FILE"; then
    check "Failover targets fastboot (not recovery)" 0
else
    check "Failover targets fastboot (not recovery)" 1
fi

# Test 3: Patch still has RECOVERY_KEY_GPIO for other boards (mf800b, mifib-v12)
if grep -q "RECOVERY_KEY_GPIO" "$PATCH_FILE"; then
    check "Patch has RECOVERY_KEY_GPIO for other boards" 0
else
    check "Patch has RECOVERY_KEY_GPIO for other boards" 1
fi

# Test 4: Build system sets BOOT_FAILOVER_COUNT=2 (not 3)
if grep -q "BOOT_FAILOVER_COUNT=2" "$GEN_SCRIPT"; then
    check "Build sets BOOT_FAILOVER_COUNT=2" 0
else
    check "Build sets BOOT_FAILOVER_COUNT=2" 1
fi

# Test 5: Build system does NOT set BOOT_FAILOVER_COUNT=3
if grep -q "BOOT_FAILOVER_COUNT=3" "$GEN_SCRIPT"; then
    check "Build does NOT set BOOT_FAILOVER_COUNT=3" 1
else
    check "Build does NOT set BOOT_FAILOVER_COUNT=3" 0
fi

# Test 6: mf601 does NOT get EDL_KEY_GPIO in the case statement
# (The regression was caused by *mf601stc-v02*) _auto_kind=edl)
if grep "\*mf601stc-v02\*" "$GEN_SCRIPT" | grep -q "edl"; then
    check "mf601 case does NOT set edl kind" 1
else
    check "mf601 case does NOT set edl kind" 0
fi

# Test 7: The failover comment says "fastboot" not "recovery"
if grep -A5 "Boot-failover:" "$PATCH_FILE" | grep -qi "fastboot"; then
    check "Failover comment mentions fastboot" 0
else
    check "Failover comment mentions fastboot" 1
fi

echo
echo "Results: $PASS passed, $FAIL failed"

if [ $FAIL -eq 0 ]; then
    exit 0
else
    exit 1
fi