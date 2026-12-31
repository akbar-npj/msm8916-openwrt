#!/bin/sh
# Test: unified lk2nd boot-key/failover configuration
#
# Verifies that:
# 1. The lk2nd patch stack implements runtime boot-key and failover selection
#    from the selected control DTB node (no per-board compile-time GPIO)
# 2. The patch stack reads /extlinux/board-id before device matching
# 3. Board manifests generate the per-board boot-key/failover properties:
#    every board with a reset button maps it to EDL at runtime (different
#    GPIOs/polarities per board); jz02 has no software-visible reset button
# 4. Build system sets BOOT_FAILOVER_COUNT=3
# 5. generate_firmware.sh builds one universal lk2nd and injects the
#    generated control DTS instead of per-board compile-time key macros
#
# Usage: ./run.sh [patch-dir] [generate-script]

PATCH_DIR="${1:-msm89xx/image/lk2nd-patches}"
GEN_SCRIPT="${2:-msm89xx/image/generate_firmware.sh}"
GEN_SCRIPT_OF_BOARDS="scripts/board-profiles.py"

if [ ! -d "$PATCH_DIR" ]; then
    echo "FAIL: patch directory not found: $PATCH_DIR"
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

ALL_PATCHES="$(cat "$PATCH_DIR"/*.patch 2>/dev/null)"
DTS_OUT="$(python3 "$GEN_SCRIPT_OF_BOARDS" lk2nd-dts 2>/dev/null || true)"
node_dts() { printf '%s\n' "$DTS_OUT" | sed -n "/^\t$1 {$/,/^\t};$/p"; }
DTS_MF601="$(node_dts mf601stc-v02)"
DTS_MF800B_LCD="$(node_dts mf800b-lcd)"
DTS_MF800B="$(node_dts mf800b)"
DTS_MIFIB="$(node_dts mifib-v12)"
DTS_UFI001B="$(node_dts ufi001b)"
DTS_UFI001C="$(node_dts ufi001c)"
DTS_HMUF02="$(node_dts hmuf02v5)"
DTS_UFI003="$(node_dts ufi003)"
DTS_JZ0145="$(node_dts jz0145)"
DTS_UF02="$(node_dts uf02)"
DTS_UZ801="$(node_dts uz801)"
DTS_UF896="$(node_dts uf896)"
DTS_MIFID="$(node_dts mifid)"
DTS_JZ08C="$(node_dts jz08c-v50)"
DTS_JZ02="$(node_dts jz02)"

# 1. Runtime patch implementation
if printf '%s' "$ALL_PATCHES" | grep -q 'lk2nd,boot-key' &&
   printf '%s' "$ALL_PATCHES" | grep -q 'lk2nd,failover' &&
   printf '%s' "$ALL_PATCHES" | grep -q 'lk2nd_device_failover_to_recovery' &&
   printf '%s' "$ALL_PATCHES" | grep -q 'gpiol_get(lk2nd_dev.dtb, lk2nd_dev.node'; then
    check "Patch selects boot key GPIO and failover at runtime per board" 0
else
    check "Patch selects boot key GPIO and failover at runtime per board" 1
fi

if printf '%s' "$ALL_PATCHES" | grep -q 'extlinux/board-id' &&
   printf '%s' "$ALL_PATCHES" | grep -q 'lk2nd_boot_read_board_id' &&
   printf '%s' "$ALL_PATCHES" | grep -q 'trying runtime detection'; then
    check "Patch reads persistent board-id and falls back to runtime detection" 0
else
    check "Patch reads persistent board-id and falls back to runtime detection" 1
fi

if printf '%s' "$ALL_PATCHES" | grep -q 'partition_get_offset(index) + ptn_size - 512' &&
   printf '%s' "$ALL_PATCHES" | grep -q 'BOOT_FAILOVER_COUNT'; then
    check "Patch keeps the misc-tail failover counter" 0
else
    check "Patch keeps the misc-tail failover counter" 1
fi

# 2. Generated control DTS from manifests
if printf '%s' "$DTS_MF601" | grep -q 'lk2nd,boot-key = "edl";' &&
   printf '%s' "$DTS_MF601" | grep -q 'lk2nd,boot-key-gpios = <&tlmm 34 (GPIO_ACTIVE_LOW | GPIO_PULL_UP)>;' &&
   printf '%s' "$DTS_MF601" | grep -q 'lk2nd,failover = "recovery";'; then
    check "mf601stc-v02 maps reset button GPIO34 to EDL and failover to recovery" 0
else
    check "mf601stc-v02 maps reset button GPIO34 to EDL and failover to recovery" 1
fi

if printf '%s' "$DTS_MF800B_LCD" | grep -q 'lk2nd,boot-key = "edl";' &&
   printf '%s' "$DTS_MF800B_LCD" | grep -q 'lk2nd,boot-key-gpios = <&tlmm 23 (GPIO_ACTIVE_LOW | GPIO_PULL_UP)>;'; then
    check "mf800b-lcd maps reset button GPIO23 to EDL" 0
else
    check "mf800b-lcd maps reset button GPIO23 to EDL" 1
fi

if printf '%s' "$DTS_MF800B" | grep -q 'lk2nd,boot-key = "edl";' &&
   printf '%s' "$DTS_MF800B" | grep -q 'lk2nd,boot-key-gpios = <&tlmm 102 (GPIO_ACTIVE_LOW | GPIO_PULL_UP)>;' &&
   printf '%s' "$DTS_MIFIB" | grep -q 'lk2nd,boot-key-gpios = <&tlmm 102 (GPIO_ACTIVE_LOW | GPIO_PULL_UP)>;' &&
   printf '%s' "$DTS_MIFID" | grep -q 'lk2nd,boot-key-gpios = <&tlmm 102 (GPIO_ACTIVE_LOW | GPIO_PULL_UP)>;' &&
   printf '%s' "$DTS_JZ08C" | grep -q 'lk2nd,boot-key-gpios = <&tlmm 102 (GPIO_ACTIVE_LOW | GPIO_PULL_UP)>;'; then
    check "mf800b/mifib-v12/mifid/jz08c-v50 map GPIO102 to EDL" 0
else
    check "mf800b/mifib-v12/mifid/jz08c-v50 map GPIO102 to EDL" 1
fi

if printf '%s' "$DTS_UFI001B" | grep -q 'lk2nd,boot-key = "edl";' &&
   printf '%s' "$DTS_UFI001B" | grep -q 'lk2nd,boot-key-gpios = <&tlmm 37 (GPIO_ACTIVE_HIGH | GPIO_PULL_DOWN)>;' &&
   printf '%s' "$DTS_UFI001C" | grep -q 'lk2nd,boot-key = "edl";' &&
   printf '%s' "$DTS_UFI001C" | grep -q 'lk2nd,boot-key-gpios = <&tlmm 37 (GPIO_ACTIVE_HIGH | GPIO_PULL_DOWN)>;' &&
   printf '%s' "$DTS_HMUF02" | grep -q 'lk2nd,boot-key-gpios = <&tlmm 37 (GPIO_ACTIVE_HIGH | GPIO_PULL_DOWN)>;' &&
   printf '%s' "$DTS_UFI003" | grep -q 'lk2nd,boot-key-gpios = <&tlmm 37 (GPIO_ACTIVE_HIGH | GPIO_PULL_DOWN)>;' &&
   printf '%s' "$DTS_JZ0145" | grep -q 'lk2nd,boot-key-gpios = <&tlmm 37 (GPIO_ACTIVE_HIGH | GPIO_PULL_DOWN)>;'; then
    check "GPIO37 active-high reset boards map reset to EDL" 0
else
    check "GPIO37 active-high reset boards map reset to EDL" 1
fi

if printf '%s' "$DTS_UF02" | grep -q 'lk2nd,boot-key-gpios = <&tlmm 23 (GPIO_ACTIVE_HIGH | GPIO_PULL_DOWN)>;' &&
   printf '%s' "$DTS_UZ801" | grep -q 'lk2nd,boot-key-gpios = <&tlmm 23 (GPIO_ACTIVE_LOW | GPIO_PULL_UP)>;' &&
   printf '%s' "$DTS_UF896" | grep -q 'lk2nd,boot-key-gpios = <&tlmm 35 (GPIO_ACTIVE_LOW | GPIO_PULL_UP)>;'; then
    check "uf02, uz801 and uf896 map their reset GPIOs to EDL" 0
else
    check "uf02, uz801 and uf896 map their reset GPIOs to EDL" 1
fi

if printf '%s' "$DTS_JZ02" | grep -q 'lk2nd,boot-key'; then
    check "jz02 (no software-visible reset) keeps no boot key" 1
elif printf '%s' "$DTS_JZ02" | grep -q 'lk2nd,failover = "recovery";'; then
    check "jz02 (no software-visible reset) keeps no boot key and recovery failover" 0
else
    check "jz02 (no software-visible reset) keeps no boot key and recovery failover" 1
fi

failover_bad=0
for b in hmuf02v5 jz0145 jz02 jz08c-v50 mf601stc-v02 mf800b mf800b-lcd mifib-v12 mifid; do
    printf '%s\n' "$(node_dts "$b")" | grep -q 'lk2nd,failover = "recovery";' || failover_bad=1
done
for b in uf02 uf896 ufi001b ufi001c ufi003 uz801; do
    printf '%s\n' "$(node_dts "$b")" | grep -q 'lk2nd,failover = "fastboot";' || failover_bad=1
done
if [ "$failover_bad" -eq 0 ]; then
    check "recovery-partition boards fail over to recovery; boards without recovery use fastboot" 0
else
    check "recovery-partition boards fail over to recovery; boards without recovery use fastboot" 1
fi

if printf '%s' "$DTS_OUT" | grep -q "lk2nd,cmdline = \"earlycon console=tty0 console=ttyMSM0,115200" &&
   ! printf '%s' "$DTS_OUT" | grep -qE 'ignore_loglevel|oops=panic|init_on_alloc|init_on_free'; then
    check "Generated control DTS carries the shared default kernel cmdline" 0
else
    check "Generated control DTS carries the shared default kernel cmdline" 1
fi

# 3. Build script uses one universal lk2nd
if grep -q 'BOOT_FAILOVER_COUNT=3' "$GEN_SCRIPT"; then
    check "Build sets BOOT_FAILOVER_COUNT=3" 0
else
    check "Build sets BOOT_FAILOVER_COUNT=3" 1
fi
if grep -q 'BOOT_FAILOVER_COUNT=2' "$GEN_SCRIPT"; then
    check "Build does NOT set BOOT_FAILOVER_COUNT=2" 1
else
    check "Build does NOT set BOOT_FAILOVER_COUNT=2" 0
fi

if grep -q 'board-profiles.py" --root "$REPO_DIR" lk2nd-dts' "$GEN_SCRIPT" &&
   grep -q 'lk2nd/device/dts/msm8916/msm8916-512mb-mtp.dts' "$GEN_SCRIPT"; then
    check "Build injects the manifest-generated lk2nd control DTS" 0
else
    check "Build injects the manifest-generated lk2nd control DTS" 1
fi

if grep -q 'LK2ND_COMPATIBLE=' "$GEN_SCRIPT"; then
    check "Build no longer hardcodes one LK2ND_COMPATIBLE per firmware" 1
else
    check "Build no longer hardcodes one LK2ND_COMPATIBLE per firmware" 0
fi

if grep -q '_auto_kind=\|EDL_KEY_GPIO:-' "$GEN_SCRIPT"; then
    check "Build no longer embeds per-board GPIO compile-time macros" 1
else
    check "Build no longer embeds per-board GPIO compile-time macros" 0
fi

# 4. Bootfs et al. smoke checks live in the separate lk2nd-extlinux test
if grep -q 'generate-bootfs' msm89xx/image/msm8916.mk &&
   grep -q 'STICK_BOOT_DTS' msm89xx/image/msm8916.mk; then
    check "Build pipeline generates extlinux bootfs with every board DTB" 0
else
    check "Build pipeline generates extlinux bootfs with every board DTB" 1
fi

echo
echo "Results: $PASS passed, $FAIL failed"

if [ $FAIL -eq 0 ]; then
    exit 0
else
    exit 1
fi
