#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Tests for the board manifest registry and the runtime board-profile query
# helper.  Hardware-free: no board, no root.
#
#   bash tests/board-profiles/run.sh [--self-check]

set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BP="${BOARD_PROFILE:-$ROOT/msm89xx/base-files/usr/bin/board-profile}"
GEN="$ROOT/scripts/board-profiles.py"

PASS=0
FAIL=0

ok()  { PASS=$((PASS + 1)); printf '  ok   %s\n' "$*"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$*"; [ $# -gt 1 ] && printf '       %s\n' "$2"; return 0; }

setup() {
    TMP="$(mktemp -d)"
    trap 'rm -rf "$TMP"' EXIT
    export BOARD_PROFILE_DB="$ROOT/msm89xx/base-files/usr/share/board-profiles.sh"
    export BOARD_NAME_FILE="$TMP/board_name"
    export BOARD_COMPAT_FILE="$TMP/compat"
    : > "$BOARD_NAME_FILE"
    : > "$BOARD_COMPAT_FILE"
}

t_validate() {
    local out
    if out="$(python3 "$GEN" --root "$ROOT" check 2>&1)"; then
        ok "manifests and generated profile database validate"
    else
        bad "manifests and generated profile database validate" "$out"
    fi
}

t_ufi001b_sim_select() {
    local patch="$ROOT/msm89xx/patches/806-arm64-dts-qcom-add-msm8916-generic-ufi001b.patch"
    if python3 - "$patch" <<'PY'
import re, sys

lines = []
with open(sys.argv[1], encoding="utf-8") as fh:
    for line in fh:
        if line.startswith("+") and not line.startswith("+++"):
            lines.append(line[1:])
dts = "".join(lines)

assert 'compatible = "ufi001b,250605v0s", "qcom,msm8916"' in dts, \
    "UFI001B compatible identity is missing"

m = re.search(r"&mpss\s*\{(.*?)\};", dts, re.S)
assert m and "sim_ctrl_default" in m.group(1), \
    "&mpss does not use the SIM control pinctrl state"

def pin_group(name):
    m = re.search(r"(?m)^\s*" + re.escape(name) + r"\s*\{(.*?)\};", dts, re.S)
    assert m, "missing %s pinctrl group" % name
    return m.group(1)

esim = pin_group("esim-sel-pins")
assert 'pins = "gpio0", "gpio3"' in esim and "output-low" in esim, \
    "ESIM_SEL/ESIM2_SEL must be driven low"
en = pin_group("sim-en-pins")
assert 'pins = "gpio1"' in en and "output-low" in en, \
    "SIM_EN must be driven low"
sel = pin_group("sim-sel-pins")
assert 'pins = "gpio2"' in sel and "output-high" in sel and "output-low" not in sel, \
    "SIM_SEL (GPIO2) must be driven high to select the physical SIM slot"
assert not re.search(r"sim_sel\s*\{[^}]*output-low", dts, re.S), \
    "legacy SIM_SEL hog still drives GPIO2 low"
PY
    then
        ok "UFI001B SIM pinctrl selects the physical SIM (GPIO2 high)"
    else
        bad "UFI001B SIM pinctrl selects the physical SIM (GPIO2 high)"
    fi

    local cpatch="$ROOT/msm89xx/patches/899-arm64-dts-qcom-msm8916-thwc-ufi001c-board-extras.patch"
    if grep -q 'msm8916-thwc-ufi001c.dts' "$cpatch" &&
       grep -q 'ramoops@8db00000' "$cpatch" &&
       grep -q 'model = "UFI001C 4G Modem Stick"' "$cpatch" &&
       grep -q '"thwc,ufi001c"' "$ROOT/msm89xx/boards/ufi001c.json" &&
       grep -q 'qcom,a2-pin;' "$cpatch"; then
        ok "UFI001C uses the upstream DTS plus project board extras"
    else
        bad "UFI001C uses the upstream DTS plus project board extras"
    fi

    if python3 - "$ROOT/msm89xx/boards/ufi001b.json" "$ROOT/msm89xx/boards/ufi001c.json" <<'PY'
import json, sys
b = json.load(open(sys.argv[1], encoding="utf-8"))
c = json.load(open(sys.argv[2], encoding="utf-8"))
assert b["compatibles"] == ["ufi001b,250605v0s"], b["compatibles"]
assert c["compatibles"] == ["thwc,ufi001c"], c["compatibles"]
assert c["alias"] == "ufi001c" and c["dts"] == "msm8916-thwc-ufi001c", c
assert c["packages"] == b["packages"] and c["features"] == b["features"], c
assert c["gpt"] == b["gpt"] and c["boot"] == b["boot"], c
PY
    then
        ok "UFI001C has its own profile sharing the UFI001B package/feature baseline"
    else
        bad "UFI001C has its own profile sharing the UFI001B package/feature baseline"
    fi
}

t_cli_identity_and_features() {
    setup
    local boards="$TMP/boards.txt" line alias device model dts compats features
    local sectors recovery key_kind key_gpio key_low failover keep
    python3 - "$ROOT" > "$boards" <<'PY'
import glob, json, os, sys
root = sys.argv[1]
for path in sorted(glob.glob(os.path.join(root, 'msm89xx/boards/*.json'))):
    d = json.load(open(path))
    fields = [
        d['alias'], d['compatibles'][0].split(',', 1)[0],
        d['device'], d['vendor'], d['model'], d['dts'],
        ' '.join(d['compatibles']), ' '.join(d['packages']),
        ' '.join(sorted(d['features'])),
        str(d['gpt']['sectors']), '1' if d['gpt']['recovery'] else '0',
        d['boot']['key_kind'],
        '' if d['boot']['key_gpio'] is None else str(d['boot']['key_gpio']),
        '1' if d['boot']['key_active_low'] else '0',
        d['boot']['failover'],
        '1' if d['boot']['keep_stock_sbl1_rpm'] else '0',
    ]
    print('|'.join(fields))
PY
    while IFS='|' read -r alias hostname device vendor model dts compats packages features sectors recovery key_kind key_gpio key_low failover keep; do
        for compat in $compats; do
            printf '%s\n' "$compat" > "$BOARD_NAME_FILE"
            : > "$BOARD_COMPAT_FILE"
            got="$(sh "$BP" get alias 2>/dev/null)"
            [ "$got" = "$alias" ] \
                && ok "$compat resolves to $alias" \
                || bad "$compat resolves to $alias" "got '$got'"
        done

        printf '%s\n' "${compats%% *}" > "$BOARD_NAME_FILE"
        local all_ok=1 field got
        for field in alias hostname device vendor model dts compatibles packages features gpt_sectors gpt_recovery \
                     boot_key_kind boot_key_gpio boot_key_active_low boot_failover keep_stock_sbl1_rpm; do
            case "$field" in
                alias) want="$alias" ;;
                hostname) want="$hostname" ;;
                device) want="$device" ;;
                vendor) want="$vendor" ;;
                model) want="$model" ;;
                dts) want="$dts" ;;
                compatibles) want="$compats" ;;
                packages) want="$packages" ;;
                features) want="$features" ;;
                gpt_sectors) want="$sectors" ;;
                gpt_recovery) want="$recovery" ;;
                boot_key_kind) want="$key_kind" ;;
                boot_key_gpio) want="$key_gpio" ;;
                boot_key_active_low) want="$key_low" ;;
                boot_failover) want="$failover" ;;
                keep_stock_sbl1_rpm) want="$keep" ;;
            esac
            got="$(sh "$BP" get "$field" 2>/dev/null)"
            if [ "$got" != "$want" ]; then
                all_ok=0
                bad "$alias field $field" "got '$got' want '$want'"
                break
            fi
        done
        [ "$all_ok" -eq 1 ] && ok "$alias field queries match manifest"

        all_ok=1
        for feat in battery lcd voice ap_ims qmi_raw qmi_utils qcom_time sim_hotplug sim_select modem_autoconnect modem_factory_mode_fix modem_keepalive pwrkey_hold_actions usb_host_fallback; do
            case " $features " in *" $feat "*) want_rc=0 ;; *) want_rc=1 ;; esac
            sh "$BP" has "$feat" >/dev/null 2>&1
            rc=$?
            if [ "$rc" -ne "$want_rc" ]; then
                all_ok=0
                bad "$alias feature $feat" "exit $rc want $want_rc"
                break
            fi
        done
        [ "$all_ok" -eq 1 ] && ok "$alias feature queries match manifest"
    done < "$boards"
}

t_package_union() {
    setup
    local out
    out="$(python3 "$GEN" --root "$ROOT" packages 2>/dev/null)"
    for pkg in ufi-voice lcd-dashboard luci-app-battery qcom-time-daemon ip-full; do
        printf '%s\n' "$out" | grep -qx "$pkg" \
            && ok "shared package union includes $pkg" \
            || bad "shared package union includes $pkg"
    done
    if printf '%s\n' "$out" | grep -q '^-'; then
        bad "shared package union has no removal tokens"
    else
        ok "shared package union has no removal tokens"
    fi
    out="$(python3 "$GEN" --root "$ROOT" packages --board mf601stc-v02 2>/dev/null)"
    printf '%s\n' "$out" | grep -qx -- '-ip-tiny' &&
    printf '%s\n' "$out" | grep -qx 'ip-full' \
        && ok "per-board packages preserve removal tokens" \
        || bad "per-board packages preserve removal tokens" "$out"
    python3 "$GEN" --root "$ROOT" packages --board no-such-board >/dev/null 2>&1
    [ "$?" -eq 1 ] && ok "unknown board package query exits 1" \
        || bad "unknown board package query exits 1"
}

t_device_block_render() {
    setup
    local out
    out="$(python3 "$GEN" --root "$ROOT" device-mk 2>/dev/null)"
    printf '%s\n' "$out" | grep -q '^define Device/generic-mf800b-lcd$' &&
    printf '%s\n' "$out" | grep -q 'DEVICE_VENDOR := Generic' &&
    printf '%s\n' "$out" | grep -q 'DEVICE_MODEL := MF800B-LCD 4G MiFi' &&
    printf '%s\n' "$out" | grep -q '^TARGET_DEVICES += generic-mf800b-lcd$' \
        && ok "device-mk renders board blocks from manifests" \
        || bad "device-mk renders board blocks from manifests"

    local mf601
    mf601="$(python3 "$GEN" --root "$ROOT" device-mk 2>/dev/null | \
        sed -n '/^define Device\/generic-mf601stc-v02$/,/^endef/p')"
    printf '%s\n' "$mf601" | grep -q -- '-ip-tiny' &&
    printf '%s\n' "$mf601" | grep -q -- 'ip-full' &&
    ! printf '%s\n' "$mf601" | grep -q 'CMDLINE :=' \
        && ok "device-mk renders package swaps and MF601 uses the shared cmdline" \
        || bad "device-mk renders package swaps and MF601 uses the shared cmdline" "$mf601"

    local uz
    uz="$(python3 "$GEN" --root "$ROOT" device-mk 2>/dev/null | \
        sed -n '/^define Device\/yiming-uz801v3$/,/^endef/p')"
    printf '%s\n' "$uz" | grep -q 'ARTIFACTS += squashfs-gpt-7400000.bin' \
        && ok "device-mk renders extra GPT artifacts" \
        || bad "device-mk renders extra GPT artifacts" "$uz"

    out="$(python3 "$GEN" --root "$ROOT" device-mk 2>/dev/null)"
    local stick_count
    stick_count="$(printf '%s\n' "$out" | grep '^STICK_BOOT_DTS :=' | wc -w)"
    [ "$stick_count" -eq 17 ] &&
    printf '%s\n' "$out" | grep -qF '$(foreach dts,$(STICK_BOOT_DTS),$(eval $(call Device/Build/dtb' \
        && ok "device-mk compiles every board DTB into each device" \
        || bad "device-mk compiles every board DTB into each device" "words=$stick_count"

    printf '%s\n' "$out" | grep -q '^STICK_SUPPORTED_DEVICES := .*hmuf02v5,250605v0s' &&
    printf '%s\n' "$out" | grep -q 'yiming,uz801-v3' \
        && ok "device-mk emits the shared rootfs supported-device metadata list" \
        || bad "device-mk emits the shared rootfs supported-device metadata list"
}

t_lk2nd_dts() {
    setup
    local out count
    out="$(python3 "$GEN" --root "$ROOT" lk2nd-dts 2>/dev/null)"
    count="$(printf '%s\n' "$out" | awk '/^\t[a-z0-9][a-z0-9-]* \{$/ { n++ } END { print n+0 }')"
    [ "$count" -eq 15 ] \
        && ok "lk2nd-dts emits one control node per board" \
        || bad "lk2nd-dts emits one control node per board" "nodes=$count"

    local ufi001c_dts
    ufi001c_dts="$(printf '%s\n' "$out" | \
        sed -n '/^\tufi001c {$/,/^\t};/p')"
    printf '%s\n' "$ufi001c_dts" | grep -q 'compatible = "thwc,ufi001c";' &&
    printf '%s\n' "$ufi001c_dts" | grep -q 'lk2nd,dtb-files = "msm8916-thwc-ufi001c";' &&
    printf '%s\n' "$ufi001c_dts" | grep -q 'lk2nd,boot-key-gpios = <&tlmm 37 (GPIO_ACTIVE_HIGH | GPIO_PULL_DOWN)>;' &&
    printf '%s\n' "$ufi001c_dts" | grep -q 'lk2nd,failover = "fastboot";' \
        && ok "lk2nd-dts maps UFI001C to the upstream DTB" \
        || bad "lk2nd-dts maps UFI001C to the upstream DTB" "$ufi001c_dts"

    local mf601_dts
    mf601_dts="$(printf '%s\n' "$out" | \
        sed -n '/^\tmf601stc-v02 {$/,/^\t};/p')"
    printf '%s\n' "$mf601_dts" | grep -q 'lk2nd,dtb-files = "msm8916-generic-mf601stc-v02";' &&
    printf '%s\n' "$mf601_dts" | grep -q 'lk2nd,boot-key = "edl";' &&
    printf '%s\n' "$mf601_dts" | grep -q 'lk2nd,boot-key-gpios = <&tlmm 34 (GPIO_ACTIVE_LOW | GPIO_PULL_UP)>;' &&
    printf '%s\n' "$mf601_dts" | grep -q 'lk2nd,failover = "recovery";' &&
    printf '%s\n' "$mf601_dts" | grep -q 'lk2nd,cmdline = "earlycon console=tty0 console=ttyMSM0,115200 root=/dev/mmcblk0p14 rootfstype=squashfs rootwait";' &&
    ! printf '%s\n' "$mf601_dts" | grep -qE 'ignore_loglevel|oops=panic|init_on_alloc|init_on_free|panic=5' \
        && ok "lk2nd-dts maps MF601 EDL key, failover and shared default cmdline" \
        || bad "lk2nd-dts maps MF601 EDL key, failover and shared default cmdline" "$mf601_dts"

    printf '%s\n' "$out" | grep -q 'lk2nd,boot-key-gpios = <&tlmm 23 (GPIO_ACTIVE_LOW | GPIO_PULL_UP)>;' &&
    printf '%s\n' "$out" | grep -q 'lk2nd,boot-key-gpios = <&tlmm 102 (GPIO_ACTIVE_LOW | GPIO_PULL_UP)>;' &&
    printf '%s\n' "$out" | grep -q 'lk2nd,boot-key-gpios = <&tlmm 37 (GPIO_ACTIVE_HIGH | GPIO_PULL_DOWN)>;' &&
    printf '%s\n' "$out" | grep -q 'lk2nd,boot-key-gpios = <&tlmm 35 (GPIO_ACTIVE_LOW | GPIO_PULL_UP)>;' \
        && ok "lk2nd-dts maps per-board reset button GPIOs to EDL" \
        || bad "lk2nd-dts maps per-board reset button GPIOs to EDL"

    printf '%s\n' "$out" | grep -q 'lk2nd,match-cmdline = "\* mdss_mdp.panel=1:dsi:0:qcom,mdss_dsi_jdi_1080p_video";' &&
    printf '%s\n' "$out" | grep -q 'lk2nd,match-cmdline = "\* mdss_mdp.panel=1:dsi:0:qcom,mdss_dsi_st7796s_320p_video";' \
        && ok "lk2nd-dts keeps best-effort cmdline autodetection" \
        || bad "lk2nd-dts keeps best-effort cmdline autodetection"
}

t_diffconfig_all() {
    setup
    local out single_count multi_count expected
    out="$(python3 "$GEN" --root "$ROOT" diffconfig-all 2>/dev/null)"
    printf '%s\n' "$out" | grep -qx 'CONFIG_TARGET_MULTI_PROFILE=y' &&
    printf '%s\n' "$out" | grep -qx '# CONFIG_TARGET_PER_DEVICE_ROOTFS is not set' &&
    printf '%s\n' "$out" | grep -qx 'CONFIG_TARGET_DEVICE_msm89xx_msm8916_DEVICE_generic-mf601stc-v02=y' &&
    printf '%s\n' "$out" | grep -qx 'CONFIG_GOLANG_EXTERNAL_BOOTSTRAP_ROOT="/usr/local/go"' &&
    printf '%s\n' "$out" | grep -qx '# CONFIG_GOLANG_BUILD_BOOTSTRAP is not set' &&
    printf '%s\n' "$out" | grep -q '^CONFIG_PACKAGE_qmi-raw=y$' &&
    printf '%s\n' "$out" | grep -q '^# CONFIG_PACKAGE_ip-tiny is not set$' \
        && ok "diffconfig-all emits the multi-profile shared-rootfs config" \
        || bad "diffconfig-all emits the multi-profile shared-rootfs config"

    local all_go_bootstrap=1 f
    for f in "$ROOT"/diffconfigs/*; do
        grep -qx '# CONFIG_GOLANG_BUILD_BOOTSTRAP is not set' "$f" &&
        grep -qx 'CONFIG_GOLANG_EXTERNAL_BOOTSTRAP_ROOT="/usr/local/go"' "$f" ||
            all_go_bootstrap=0
    done
    [ "$all_go_bootstrap" = 1 ] \
        && ok "every diffconfig uses the preinstalled Go bootstrap" \
        || bad "every diffconfig uses the preinstalled Go bootstrap"

    multi_count="$(printf '%s\n' "$out" | grep -c '^CONFIG_TARGET_DEVICE_msm89xx_msm8916_DEVICE_.*=y$')"
    single_count="$(printf '%s\n' "$out" | grep -c '^CONFIG_TARGET_msm89xx_msm8916_DEVICE_.*=y$')"
    expected="$(python3 "$GEN" --root "$ROOT" device-mk | grep -c '^TARGET_DEVICES +=')"
    [ "$multi_count" -eq "$expected" ] && [ "$single_count" -eq 0 ] \
        && ok "diffconfig-all selects all $expected devices in multi-profile mode" \
        || bad "diffconfig-all selects all devices in multi-profile mode" "multi=$multi_count single=$single_count expected=$expected"

    if printf '%s\n' "$out" | awk '
        /^# CONFIG_/ && / is not set$/ { key = $2 }
        /^CONFIG_/ && /=/ { i = index($0, "="); key = substr($0, 1, i - 1) }
        /^CONFIG_/ || /^# CONFIG_/ {
            if (key in seen) { dup = 1 }
            seen[key] = 1
        }
        END { exit dup }
    '; then
        ok "diffconfig-all has no duplicate keys"
    else
        bad "diffconfig-all has no duplicate keys"
    fi
}

t_compat_fallback() {
    setup
    rm -f "$BOARD_NAME_FILE"
    printf 'unknown,board\0mf601stc-v02,generic\0' > "$BOARD_COMPAT_FILE"
    got="$(sh "$BP" get alias 2>/dev/null)"
    [ "$got" = "mf601stc-v02" ] \
        && ok "falls back to /proc/device-tree/compatible when board_name is absent" \
        || bad "falls back to /proc/device-tree/compatible when board_name is absent" "got '$got'"
}

t_runtime_defaults() {
    setup
    printf 'mf800b-lcd,generic\n' > "$BOARD_NAME_FILE"
    local got
    got="$(sh "$BP" show 2>/dev/null)"
    printf '%s\n' "$got" | grep -qx 'lcd_colour_order=rgb' &&
    printf '%s\n' "$got" | grep -qx 'lcd_icon_set=modern' &&
    printf '%s\n' "$got" | grep -qx 'lcd_timeout=86400' &&
    printf '%s\n' "$got" | grep -qx 'lcd_level=1' \
        && ok "mf800b-lcd exposes its LCD runtime defaults" \
        || bad "mf800b-lcd exposes its LCD runtime defaults" "$got"

    printf 'mf601stc-v02,generic\n' > "$BOARD_NAME_FILE"
    got="$(sh "$BP" show 2>/dev/null)"
    printf '%s\n' "$got" | grep -qx 'lcd_colour_order=rgb' &&
    printf '%s\n' "$got" | grep -qx 'lcd_layout=status' &&
    printf '%s\n' "$got" | grep -qx 'lcd_timeout=60' &&
    printf '%s\n' "$got" | grep -qx 'lcd_tile1=traffic' &&
    printf '%s\n' "$got" | grep -qx 'lcd_tile4=cpu_temp' \
        && ok "mf601stc-v02 exposes its RGB/layout/tile runtime defaults" \
        || bad "mf601stc-v02 exposes its RGB/layout/tile runtime defaults" "$got"

    printf 'hmuf02v5,250605v0s\n' > "$BOARD_NAME_FILE"
    got="$(sh "$BP" get lcd_timeout 2>/dev/null)"
    [ -z "$got" ] && ok "boards without runtime defaults return empty values" \
        || bad "boards without runtime defaults return empty values" "got '$got'"
}

t_unknown_board_and_usage() {
    setup
    printf 'no-such-board,rev\n' > "$BOARD_NAME_FILE"
    if sh "$BP" get alias >/dev/null 2>&1; then
        bad "unknown board is rejected"
    else
        ok "unknown board is rejected"
    fi
    sh "$BP" >/dev/null 2>&1
    [ "$?" -eq 2 ] && ok "missing command exits 2" || bad "missing command exits 2"
    printf 'mf800b-lcd,generic\n' > "$BOARD_NAME_FILE"
    sh "$BP" get nope >/dev/null 2>&1
    [ "$?" -eq 2 ] && ok "unknown field exits 2" || bad "unknown field exits 2"
    sh "$BP" --help >/dev/null 2>&1
    [ "$?" -eq 0 ] && ok "--help exits 0" || bad "--help exits 0"
}

t_ap_ims_policy() {
    setup
    local out
    out="$(python3 - "$ROOT" <<'PY'
import glob, json, os, sys
root = sys.argv[1]
bad = []
for path in sorted(glob.glob(os.path.join(root, 'msm89xx/boards/*.json'))):
    d = json.load(open(path))
    alias = d['alias']
    f = set(d['features'])
    if 'battery' in f and 'ap_ims' in f:
        bad.append('%s: battery board has ap_ims' % alias)
    if alias == 'hmuf02v5' and 'ap_ims' not in f:
        bad.append('hmuf02v5: missing ap_ims (no native IMS stack)')
    if alias != 'hmuf02v5' and 'ap_ims' in f:
        bad.append('%s: native-IMS board has ap_ims' % alias)
print('\n'.join(bad))
PY
)"
    if [ -z "$out" ]; then
        ok "ap_ims is limited to boards without native IMS (hmuf02v5)"
    else
        bad "ap_ims is limited to boards without native IMS (hmuf02v5)" "$out"
    fi
}

t_usb_host_fallback_policy() {
    setup
    local out
    out="$(python3 - "$ROOT" <<'PY'
import glob, json, os, sys
root = sys.argv[1]
bad = []
for path in sorted(glob.glob(os.path.join(root, 'msm89xx/boards/*.json'))):
    d = json.load(open(path))
    alias = d['alias']
    f = set(d['features'])
    if alias == 'uf896' and 'usb_host_fallback' not in f:
        bad.append('uf896: missing usb_host_fallback')
    if alias != 'uf896' and 'usb_host_fallback' in f:
        bad.append('%s: usb_host_fallback is only verified on uf896' % alias)
print('\n'.join(bad))
PY
)"
    if [ -z "$out" ]; then
        ok "usb_host_fallback is limited to the verified UF896 board"
    else
        bad "usb_host_fallback is limited to the verified UF896 board" "$out"
    fi
}

t_show() {
    setup
    printf 'mf800b-lcd,generic\n' > "$BOARD_NAME_FILE"
    out="$(sh "$BP" show 2>/dev/null)"
    printf '%s\n' "$out" | grep -qx 'alias=mf800b-lcd' &&
    printf '%s\n' "$out" | grep -qx 'vendor=Generic' &&
    printf '%s\n' "$out" | grep -qx 'hostname=mf800b-lcd' &&
    printf '%s\n' "$out" | grep -qx 'features=battery lcd modem_autoconnect pwrkey_hold_actions' &&
    printf '%s\n' "$out" | grep -q '^packages=.*msm89xx-scripts' &&
    printf '%s\n' "$out" | grep -qx 'boot_key_gpio=23' &&
    printf '%s\n' "$out" | grep -qx 'boot_failover=recovery' \
        && ok "show prints the full profile" \
        || bad "show prints the full profile" "$out"
}

run_suite() {
    setup
    echo "== board-profiles =="
    t_validate
    t_ufi001b_sim_select
    t_cli_identity_and_features
    t_compat_fallback
    t_diffconfig_all
    t_package_union
    t_device_block_render
    t_lk2nd_dts
    t_runtime_defaults
    t_unknown_board_and_usage
    t_ap_ims_policy
    t_usb_host_fallback_policy
    t_show
    echo
    printf '%d passed, %d failed\n' "$PASS" "$FAIL"
    [ "$FAIL" -eq 0 ]
}

self_check() {
    local stage failed=0 out rc first
    TMP="$(mktemp -d)"
    trap 'rm -rf "$TMP"' EXIT

    stage_tree() {
        rm -rf "$TMP/stage"
        mkdir -p "$TMP/stage/msm89xx/image" \
                 "$TMP/stage/msm89xx/base-files/usr/share" \
                 "$TMP/stage/msm89xx/base-files/etc/init.d"
        cp -a "$ROOT/msm89xx/boards" "$TMP/stage/msm89xx/"
        cp -a "$ROOT/msm89xx/patches" "$TMP/stage/msm89xx/"
        cp "$ROOT/msm89xx/image/msm8916.mk" "$TMP/stage/msm89xx/image/"
        cp -a "$ROOT/diffconfigs" "$TMP/stage/"
        cp "$ROOT/msm89xx/base-files/usr/share/board-profiles.sh" \
           "$TMP/stage/msm89xx/base-files/usr/share/"
        cp "$ROOT/msm89xx/base-files/etc/init.d/sim-select" \
           "$TMP/stage/msm89xx/base-files/etc/init.d/"
    }

    try_mutant() {
        local label="$1" expected="$2"
        out="$(python3 "$GEN" --root "$TMP/stage" check 2>&1)"
        rc=$?
        if [ "$rc" -eq 0 ]; then
            echo "  FAIL mutant '$label' was not caught"
            failed=$((failed + 1))
        elif ! printf '%s\n' "$out" | grep -q -- "$expected"; then
            echo "  FAIL mutant '$label' wrong error: ${out:-none}"
            failed=$((failed + 1))
        else
            echo "  ok   mutant '$label' caught"
        fi
    }

    stage_tree
    out="$(python3 "$GEN" --root "$TMP/stage" check 2>&1)"
    if [ $? -eq 0 ]; then
        echo "  ok   unmodified staged tree passes"
    else
        echo "  FAIL unmodified staged tree failed: $out"
        failed=$((failed + 1))
    fi

    stage_tree
    python3 - "$TMP/stage/msm89xx/boards/mf800b-lcd.json" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
d['features'].remove('battery')
json.dump(d, open(p, 'w'), indent=2)
PY
    try_mutant 'feature does not match packages' 'feature battery must match'

    stage_tree
    python3 - "$TMP/stage/msm89xx/boards/mf800b-lcd.json" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
d['features'].append('ap_ims')
json.dump(d, open(p, 'w'), indent=2)
PY
    try_mutant 'battery board with ap_ims' 'ap_ims must not be combined with battery'

    stage_tree
    sed -i 's/"model": "MF601STC_V02"/"model": "MF601STC_V03"/' \
        "$TMP/stage/msm89xx/boards/mf601stc-v02.json"
    try_mutant 'model differs from device profile' 'model'

    stage_tree
    rm "$TMP/stage/msm89xx/boards/ufi001b.json"
    try_mutant 'diffconfig without manifest' 'has no msm89xx/boards/ufi001b.json'

    stage_tree
    sed -i "/BP_NAME='mf800b-lcd'/d" \
        "$TMP/stage/msm89xx/base-files/usr/share/board-profiles.sh"
    try_mutant 'generated profile database out of date' 'out of date'

    stage_tree
    sed -i '/^define Device\/generic-hmuf02v5/i # drift comment' \
        "$TMP/stage/msm89xx/image/msm8916.mk"
    try_mutant 'generated device blocks out of date' 'generated device blocks are out of date'

    stage_tree
    sed -i 's/"failover": "recovery"/"failover": "fastboot"/' \
        "$TMP/stage/msm89xx/boards/mf800b-lcd.json"
    try_mutant 'recovery board failover not recovery' 'boot.failover must be recovery when gpt.recovery is true'

    rm -rf "$TMP/stage"
    [ "$failed" -eq 0 ]
}

case "${1:-}" in
    --self-check)
        run_suite || exit 1
        echo
        echo "== self-check =="
        self_check || exit 1
        echo "self-check passed"
        ;;
    '')
        run_suite
        ;;
    *)
        echo "usage: $0 [--self-check]" >&2
        exit 2
        ;;
esac
