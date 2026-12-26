#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Build firmware bundle: compiles qhypstub (AArch64 asm) and lk2nd (ARM),
# signs them with qtestsign, and packs a ZIP.

set -euo pipefail

OUT_FILE="${1:-uz801v3-firmware.zip}"

###############################################################################
# Temporary working directory
###############################################################################

# Respect OpenWrt-provided TMPDIR if present; otherwise create a private one.
CLEANUP_DIR=""
if [ -z "${TMPDIR:-}" ]; then
    TMPDIR="$(mktemp -d)"
    CLEANUP_DIR="$TMPDIR"
fi

trap 'if [ -n "$CLEANUP_DIR" ]; then rm -rf "$CLEANUP_DIR"; fi' EXIT

BUILDDIR="$TMPDIR/msm8916-firmware-build"
mkdir -p "$BUILDDIR"

###############################################################################
# Persistent download cache
###############################################################################

: "${TOPDIR:?TOPDIR not set}"

DL_DIR="$TOPDIR/dl/msm8916-firmware"

mkdir -p "$DL_DIR"

###############################################################################
# Toolchain detection
###############################################################################

if [ -n "${STAGING_DIR:-}" ]; then

    TOOLCHAIN_DIR="$(find "$STAGING_DIR/../toolchain-"* \
        -maxdepth 0 -type d 2>/dev/null | head -1 || true)"

    if [ -n "$TOOLCHAIN_DIR" ] && [ -d "$TOOLCHAIN_DIR/bin" ]; then

        export PATH="$TOOLCHAIN_DIR/bin:$PATH"

        AARCH64_PREFIX="$(
            ls \
                "$TOOLCHAIN_DIR/bin/"aarch64-openwrt-linux-musl-gcc \
                "$TOOLCHAIN_DIR/bin/"aarch64-openwrt-linux-gcc \
                2>/dev/null |
            head -1 |
            xargs -r basename |
            sed 's/-gcc$//'
        )"

        if [ -n "$AARCH64_PREFIX" ]; then

            AARCH64_CROSS="${AARCH64_PREFIX}-"
            AARCH64_CC="${AARCH64_PREFIX}-gcc"
            AARCH64_AS="${AARCH64_PREFIX}-as"
            AARCH64_LD="${AARCH64_PREFIX}-ld"
            AARCH64_AR="${AARCH64_PREFIX}-ar"
            AARCH64_OBJCOPY="${AARCH64_PREFIX}-objcopy"

        fi
    fi

    if [ -d "$STAGING_DIR/../host/bin" ]; then
        export PATH="$STAGING_DIR/../host/bin:$PATH"
    fi

fi

###############################################################################
# Default toolchain names
###############################################################################

: "${AARCH64_CROSS:=aarch64-openwrt-linux-}"
: "${AARCH64_CC:=aarch64-openwrt-linux-gcc}"
: "${AARCH64_AS:=aarch64-openwrt-linux-as}"
: "${AARCH64_LD:=aarch64-openwrt-linux-ld}"
: "${AARCH64_AR:=aarch64-openwrt-linux-ar}"
: "${AARCH64_OBJCOPY:=aarch64-openwrt-linux-objcopy}"
: "${ARM_CROSS:=arm-none-eabi-}"

###############################################################################
# Sanity checks
###############################################################################

echo "[+] Checking toolchains..."

command -v "${AARCH64_CC}" >/dev/null ||
{
    echo "[!] Error: ${AARCH64_CC} not found"
    exit 1
}

command -v "${AARCH64_AS}" >/dev/null ||
{
    echo "[!] Error: ${AARCH64_AS} not found"
    exit 1
}

command -v "${ARM_CROSS}gcc" >/dev/null ||
{
    echo "[!] Error: ${ARM_CROSS}gcc not found"
    exit 1
}

echo "[+] Found aarch64 toolchain: $(command -v ${AARCH64_CC})"
echo "[+] Found aarch64 assembler: $(command -v ${AARCH64_AS})"
echo "[+] Found arm toolchain: $(command -v ${ARM_CROSS}gcc)"

###############################################################################
# Repository cache
###############################################################################

for repo in qhypstub:qhypstub lk2nd:lk2nd qtestsign:qtestsign; do

    name="${repo%:*}"
    dir="${repo#*:}"

    CACHE_DIR="$DL_DIR/$dir"
    BUILD_DIR="$BUILDDIR/$dir"

    if [ ! -d "$CACHE_DIR/.git" ] || \
       ! git -C "$CACHE_DIR" rev-parse \
            --is-inside-work-tree >/dev/null 2>&1; then

        rm -rf "$CACHE_DIR"

        echo "[+] Downloading $name..."

        git clone \
            "https://github.com/msm8916-mainline/$name.git" \
            "$CACHE_DIR"

    else

        echo "[+] Using cached $name"

    fi

    rm -rf "$BUILD_DIR"

    cp -a "$CACHE_DIR" "$BUILD_DIR"

done

###############################################################################
# Build qhypstub (pure AArch64 assembly)
###############################################################################

echo "[+] Compiling qhypstub..."

if [ ! -f "$BUILDDIR/qhypstub/qhypstub.elf" ]; then

    env -u MAKEFLAGS MAKEFLAGS= \
    make -C "$BUILDDIR/qhypstub" clean \
        CROSS_COMPILE="$AARCH64_CROSS" \
        CC="$AARCH64_CC" \
        AS="$AARCH64_AS" \
        LD="$AARCH64_LD" \
        AR="$AARCH64_AR" \
        OBJCOPY="$AARCH64_OBJCOPY" || true

    env -u MAKEFLAGS MAKEFLAGS= \
    make -C "$BUILDDIR/qhypstub" \
        CROSS_COMPILE="$AARCH64_CROSS" \
        CC="$AARCH64_CC" \
        AS="$AARCH64_AS" \
        LD="$AARCH64_LD" \
        AR="$AARCH64_AR" \
        OBJCOPY="$AARCH64_OBJCOPY"

else

    echo "[+] qhypstub already compiled"

fi

###############################################################################
# Build lk2nd
###############################################################################

echo "[+] Compiling lk2nd..."

if [ ! -f "$BUILDDIR/lk2nd/build-lk1st-msm8916/emmc_appsboot.mbn" ]; then

(
    cd "$BUILDDIR/lk2nd"

    # Project patches (recovery key GPIO + boot-failover counter).
    LK2ND_PATCHES="$(dirname "$TOPDIR")/msm89xx/image/lk2nd-patches"
    if [ -d "$LK2ND_PATCHES" ]; then
        for p in "$LK2ND_PATCHES"/*.patch; do
            [ -f "$p" ] || continue
            echo "[+] Applying $(basename "$p")"
            patch -p1 --forward < "$p"
        done
    fi

    # --- Per-board boot-key selection ----------------------------------------
    # The boot key is the GPIO lk2nd samples at power-on.  Two actions exist:
    #   * recovery: post KEY_VOLUMEUP -> aboot boots the recovery partition.
    #   * edl:      post KEY_VOLUMEUP + KEY_VOLUMEDOWN -> aboot enters EDL
    #               (Emergency Download / 05c6:9008).
    # It is board-specific:
    #   * mf800b / mifib-v12 are buttonless; their reset button is wired to
    #     TLMM GPIO102 (active-low) and is safe to use as the recovery key.
    #   * mf800b-lcd (H807 Pro) uses reset button GPIO23 (active-low).
    #   * mf601stc-v02: reset button is TLMM GPIO34 (active-low); holding it
    #     while plugging USB enters EDL (same convention as Null-Spectra's
    #     patched lk2nd for this board).
    #   * hmuf02v5 (== hmu05, same board) has its reset button on TLMM GPIO37,
    #     which is ALSO the EDL strap: holding it at power-on drops the SoC
    #     straight into EDL before lk2nd runs, so it can never act as a
    #     recovery key.  Leave it unset there - recovery stays reachable via
    #     `reboot recovery` and the 3-strike auto-failover.
    # Derive the family from the firmware.zip path ($1); explicit
    # RECOVERY_KEY_GPIO / EDL_KEY_GPIO env vars still override auto-detection.
    # The boot-failover target defaults to fastboot for every board; MF601
    # targets its hardware-verified recovery partition instead.
    FW_NAME="$(basename "${OUT_FILE%.zip}")"
    _auto_kind=""; _auto_gpio=""; _auto_low=""; _auto_failover=fastboot
    case "$FW_NAME" in
        *mf601stc-v02*) _auto_kind=edl; _auto_gpio=34; _auto_low=1; _auto_failover=recovery ;;
        *mf800b-lcd*) _auto_kind=recovery; _auto_gpio=23; _auto_low=1 ;;
        *mifib-v12*|*mf800b*) _auto_kind=recovery; _auto_gpio=102; _auto_low=1 ;;
    esac
    if [ -n "${EDL_KEY_GPIO:-}" ]; then
        KEY_KIND=edl
        KEY_GPIO="$EDL_KEY_GPIO"
        KEY_ACTIVE_LOW="${EDL_KEY_ACTIVE_LOW:-1}"
    elif [ -n "${RECOVERY_KEY_GPIO:-}" ]; then
        KEY_KIND=recovery
        KEY_GPIO="$RECOVERY_KEY_GPIO"
        KEY_ACTIVE_LOW="${RECOVERY_KEY_ACTIVE_LOW:-1}"
    else
        KEY_KIND="$_auto_kind"
        KEY_GPIO="$_auto_gpio"
        KEY_ACTIVE_LOW="$_auto_low"
    fi
    if [ -n "${BOOT_FAILOVER_TARGET:-}" ]; then
        FAILOVER_TARGET="$BOOT_FAILOVER_TARGET"
    else
        FAILOVER_TARGET="$_auto_failover"
    fi
    case "$FAILOVER_TARGET" in
        recovery|fastboot) ;;
        *) echo "[!] Error: BOOT_FAILOVER_TARGET must be 'recovery' or 'fastboot'" >&2; exit 1 ;;
    esac
    if [ -n "$KEY_KIND" ]; then
        WANT_KEY_LINE="${KEY_KIND} gpio=${KEY_GPIO} active_low=${KEY_ACTIVE_LOW:-1} failover=${FAILOVER_TARGET}"
    else
        WANT_KEY_LINE="none failover=${FAILOVER_TARGET}"
    fi

    # Force a rebuild when the boot-key setting changes between boards, so a
    # lk2nd binary cached from a previous board is never silently reused.
    LK_BUILDDIR="$BUILDDIR/lk2nd/build-lk1st-msm8916"
    KEY_STAMP="$BUILDDIR/.recovery_key.stamp"
    if [ -f "$LK_BUILDDIR/emmc_appsboot.mbn" ] && \
       [ "$(cat "$KEY_STAMP" 2>/dev/null)" != "$WANT_KEY_LINE" ]; then
        echo "[+] boot key setting changed ($(cat "$KEY_STAMP" 2>/dev/null || echo none) -> $WANT_KEY_LINE); forcing lk2nd rebuild"
        rm -f "$LK_BUILDDIR/emmc_appsboot.mbn"
    fi

    # DEFINES must be set BEFORE the project include is read.
    #
    # Re-derive them on every run: strip any previously injected lines first,
    # otherwise a changed setting would never take effect on a rebuild of an
    # already-configured tree.
    sed -i \
        -e '/^DEFINES += RECOVERY_KEY_GPIO=/d' \
        -e '/^DEFINES += RECOVERY_KEY_ACTIVE_LOW=/d' \
        -e '/^DEFINES += EDL_KEY_GPIO=/d' \
        -e '/^DEFINES += EDL_KEY_ACTIVE_LOW=/d' \
        -e '/^DEFINES += BOOT_FAILOVER_COUNT=/d' \
        -e '/^DEFINES += BOOT_FAILOVER_TARGET_RECOVERY=/d' \
        project/lk1st-msm8916.mk
    {
        # The boot key is OPT-IN.  It is board-specific, and a pin that does
        # not match the board's own DTS (or one that idles low) makes every
        # single boot land in recovery or EDL.  Enable it per board with
        #   RECOVERY_KEY_GPIO=<n> [RECOVERY_KEY_ACTIVE_LOW=0|1]
        #   EDL_KEY_GPIO=<n> [EDL_KEY_ACTIVE_LOW=0|1]
        # only after the pin has been verified from Linux on real hardware.
        case "$KEY_KIND" in
            recovery)
                echo "DEFINES += RECOVERY_KEY_GPIO=${KEY_GPIO}"
                echo "DEFINES += RECOVERY_KEY_ACTIVE_LOW=${KEY_ACTIVE_LOW:-1}"
                ;;
            edl)
                echo "DEFINES += EDL_KEY_GPIO=${KEY_GPIO}"
                echo "DEFINES += EDL_KEY_ACTIVE_LOW=${KEY_ACTIVE_LOW:-1}"
                ;;
        esac
        echo 'DEFINES += BOOT_FAILOVER_COUNT=3'
        if [ "$FAILOVER_TARGET" = "recovery" ]; then
            echo 'DEFINES += BOOT_FAILOVER_TARGET_RECOVERY=1'
        fi
        cat project/lk1st-msm8916.mk
    } > project/lk1st-msm8916.mk.new
    mv project/lk1st-msm8916.mk.new project/lk1st-msm8916.mk
    echo "$WANT_KEY_LINE" > "$KEY_STAMP"

    grep -qxF 'DEFINES += USE_TARGET_HS200_CAPS=1' \
        project/lk1st-msm8916.mk || \
        echo 'DEFINES += USE_TARGET_HS200_CAPS=1' \
        >> project/lk1st-msm8916.mk

    make clean || true

    make \
        LK2ND_BUNDLE_DTB="msm8916-512mb-mtp.dtb" \
        LK2ND_COMPATIBLE="yiming,uz801-v3" \
        TOOLCHAIN_PREFIX="$ARM_CROSS" \
        lk1st-msm8916

)

else

    echo "[+] lk2nd already compiled"

fi

###############################################################################
# Output directory
###############################################################################

OUTDIR="$BUILDDIR/output"

mkdir -p "$OUTDIR"

# MF601 keeps its stock SBL1/RPM on the device, so do not bundle the
# DragonBoard 410c copies for that board (flash.sh skips writing them too).
# Other boards still use the full five-file DragonBoard bootloader set.
KEEP_STOCK_SBL1_RPM=false
case "$(basename "${OUT_FILE%.zip}")" in
    *mf601stc-v02*) KEEP_STOCK_SBL1_RPM=true ;;
esac

###############################################################################
# Qualcomm firmware
###############################################################################

FWZIP="$DL_DIR/dragonboard-410c-bootloader-emmc-linux-176.zip"

if [ ! -f "$FWZIP" ]; then

    echo "[+] Downloading Qualcomm firmware..."

    wget \
        -q \
        --show-progress \
        -O "$FWZIP" \
        "https://github.com/Mio-sha512/openstick-stuff/raw/refs/heads/main/builder-stuff/dragonboard-410c-bootloader-emmc-linux-176.zip"

else

    echo "[+] Using cached Qualcomm firmware"

fi

###############################################################################
# Extract required firmware files
###############################################################################

if [ "$KEEP_STOCK_SBL1_RPM" = true ]; then
    echo "[+] MF601: keeping stock SBL1/RPM (only bundling tz from DragonBoard)"
    rm -f "$OUTDIR/rpm.mbn" "$OUTDIR/sbl1.mbn"
    unzip -o -j \
        -d "$OUTDIR" \
        "$FWZIP" \
        dragonboard-410c-bootloader-emmc-linux-176/tz.mbn
else
    unzip -o -j \
        -d "$OUTDIR" \
        "$FWZIP" \
        dragonboard-410c-bootloader-emmc-linux-176/rpm.mbn \
        dragonboard-410c-bootloader-emmc-linux-176/sbl1.mbn \
        dragonboard-410c-bootloader-emmc-linux-176/tz.mbn
fi

###############################################################################
# Sign binaries
###############################################################################

echo "[+] Signing binaries..."

python3 \
    "$BUILDDIR/qtestsign/qtestsign.py" \
    hyp \
    "$BUILDDIR/qhypstub/qhypstub.elf" \
    -o "$OUTDIR/hyp.mbn"

python3 \
    "$BUILDDIR/qtestsign/qtestsign.py" \
    aboot \
    "$BUILDDIR/lk2nd/build-lk1st-msm8916/emmc_appsboot.mbn" \
    -o "$OUTDIR/aboot.mbn"

###############################################################################
# Create firmware ZIP
###############################################################################

echo "[+] Creating firmware package..."

(
    cd "$OUTDIR"

    zip -9 \
        "$(basename "$OUT_FILE")" \
        *.mbn
)

###############################################################################
# Install final artifact
###############################################################################

DEST_DIR="$(dirname "$OUT_FILE")"

mkdir -p "$DEST_DIR"

mv -f \
    "$OUTDIR/$(basename "$OUT_FILE")" \
    "$OUT_FILE"

###############################################################################
# Done
###############################################################################

echo
echo "[+] Build completed successfully"
echo "[+] Output file: $OUT_FILE"

ls -lh "$OUT_FILE"
