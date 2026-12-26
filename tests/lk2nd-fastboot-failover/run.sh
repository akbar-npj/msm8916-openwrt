#!/bin/sh
# Test: lk2nd failover + MF601 reset-button EDL
#
# Verifies that:
# 1. Patch has the EDL_KEY_GPIO block (MF601 reset button at power-on posts
#    KEY_VOLUMEUP + KEY_VOLUMEDOWN so aboot enters Qualcomm 9008 EDL)
# 2. Failover target is per-board: default fastboot, recovery when
#    BOOT_FAILOVER_TARGET_RECOVERY is defined (MF601)
# 3. Patch still has RECOVERY_KEY_GPIO for the other boards
# 4. Build system sets BOOT_FAILOVER_COUNT=3 (not 2)
# 5. Build system maps mf601stc-v02 to EDL GPIO34 active-low + recovery failover
# 6. Build system keeps other boards on fastboot failover
# 7. Build system supports explicit EDL_KEY_GPIO override
# 8. Patch failover comment mentions recovery and fastboot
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

# Test 1: Patch has the EDL_KEY_GPIO block and posts both keys
if grep -q "EDL_KEY_GPIO" "$PATCH_FILE" &&
   grep -q "EDL key pressed" "$PATCH_FILE" &&
   grep -q "keys_post_event(KEY_VOLUMEUP, 1)" "$PATCH_FILE" &&
   grep -q "keys_post_event(KEY_VOLUMEDOWN, 1)" "$PATCH_FILE"; then
    check "Patch enters EDL from the MF601 reset button" 0
else
    check "Patch enters EDL from the MF601 reset button" 1
fi

# Test 2: Patch supports per-board failover target (recovery or fastboot)
if grep -q "BOOT_FAILOVER_TARGET_RECOVERY" "$PATCH_FILE" &&
   grep -q "boot_into_recovery = 1" "$PATCH_FILE" &&
   grep -q "boot_into_fastboot = 1" "$PATCH_FILE"; then
    check "Failover target is selectable: recovery when defined, fastboot default" 0
else
    check "Failover target is selectable: recovery when defined, fastboot default" 1
fi

# Test 3: Patch still has RECOVERY_KEY_GPIO for other boards (mf800b, mifib-v12)
if grep -q "RECOVERY_KEY_GPIO" "$PATCH_FILE"; then
    check "Patch has RECOVERY_KEY_GPIO for other boards" 0
else
    check "Patch has RECOVERY_KEY_GPIO for other boards" 1
fi

# Test 4: Build system sets BOOT_FAILOVER_COUNT=3 (not 2)
if grep -q "BOOT_FAILOVER_COUNT=3" "$GEN_SCRIPT"; then
    check "Build sets BOOT_FAILOVER_COUNT=3" 0
else
    check "Build sets BOOT_FAILOVER_COUNT=3" 1
fi
if grep -q "BOOT_FAILOVER_COUNT=2" "$GEN_SCRIPT"; then
    check "Build does NOT set BOOT_FAILOVER_COUNT=2" 1
else
    check "Build does NOT set BOOT_FAILOVER_COUNT=2" 0
fi

# Test 5: Build system maps mf601stc-v02 reset button GPIO34 to EDL
if grep -q '\*mf601stc-v02\*) _auto_kind=edl; _auto_gpio=34; _auto_low=1' "$GEN_SCRIPT"; then
    check "mf601stc-v02 maps reset button GPIO34 to EDL" 0
else
    check "mf601stc-v02 maps reset button GPIO34 to EDL" 1
fi

# Test 6: Build system keeps other boards on recovery-key paths
if grep -q '\*mf800b-lcd\*) _auto_kind=recovery; _auto_gpio=23' "$GEN_SCRIPT" &&
   grep -q '\*mifib-v12\*|\*mf800b\*) _auto_kind=recovery; _auto_gpio=102' "$GEN_SCRIPT"; then
    check "Other boards keep their recovery-key GPIOs" 0
else
    check "Other boards keep their recovery-key GPIOs" 1
fi

# Test 7: Explicit EDL_KEY_GPIO override is supported
if grep -q 'EDL_KEY_GPIO:-' "$GEN_SCRIPT" &&
   grep -q 'DEFINES += EDL_KEY_GPIO=' "$GEN_SCRIPT"; then
    check "Build system supports EDL_KEY_GPIO override" 0
else
    check "Build system supports EDL_KEY_GPIO override" 1
fi

# Test 8: The failover comment documents both targets
if grep -A8 "Boot-failover:" "$PATCH_FILE" | grep -qi "recovery" &&
   grep -A8 "Boot-failover:" "$PATCH_FILE" | grep -qi "fastboot"; then
    check "Failover comment mentions both recovery and fastboot" 0
else
    check "Failover comment mentions recovery and fastboot" 1
fi

# Test 9: mf601stc-v02 selects recovery as the failover target
if grep -q '\*mf601stc-v02\*) _auto_kind=edl; _auto_gpio=34; _auto_low=1; _auto_failover=recovery' "$GEN_SCRIPT" &&
   grep -q 'DEFINES += BOOT_FAILOVER_TARGET_RECOVERY=1' "$GEN_SCRIPT"; then
    check "mf601stc-v02 sets recovery as the failover target" 0
else
    check "mf601stc-v02 sets recovery as the failover target" 1
fi

# Test 10: Other boards stay on the default fastboot failover target
if grep -q '_auto_failover=fastboot' "$GEN_SCRIPT" &&
   grep -q 'if \[ "\$FAILOVER_TARGET" = "recovery" \]; then' "$GEN_SCRIPT"; then
    check "Other boards default to fastboot failover" 0
else
    check "Other boards default to fastboot failover" 1
fi

echo
echo "Results: $PASS passed, $FAIL failed"

if [ $FAIL -eq 0 ]; then
    exit 0
else
    exit 1
fi
