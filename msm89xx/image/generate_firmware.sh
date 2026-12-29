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
CLEANUP_DIRS=()
cleanup() {
    local d
    for d in "${CLEANUP_DIRS[@]+"${CLEANUP_DIRS[@]}"}"; do
        [ -n "$d" ] && rm -rf "$d"
    done
}
trap cleanup EXIT

if [ -z "${TMPDIR:-}" ]; then
    TMPDIR="$(mktemp -d)"
    CLEANUP_DIRS+=("$TMPDIR")
fi

BUILDDIR="$TMPDIR/msm8916-firmware-build"
mkdir -p "$BUILDDIR"

# The shared-rootfs build invokes this script once per device in parallel.
# Serialize the shared lk2nd/qhypstub/qtestsign build and reuse the result
# within one make invocation; each invocation still signs into and zips from
# its own output directory so the final artifacts cannot collide.
exec 9>"$BUILDDIR/.lock"
if command -v flock >/dev/null 2>&1; then
    flock 9
else
    LOCKDIR="$BUILDDIR/.lockdir"
    while ! mkdir "$LOCKDIR" 2>/dev/null; do
        sleep 1
    done
    CLEANUP_DIRS+=("$LOCKDIR")
fi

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

LK2ND_PATCHES="$(dirname "$TOPDIR")/msm89xx/image/lk2nd-patches"
REPO_DIR="$(cd "$(dirname "$TOPDIR")" && pwd)"

for repo in qhypstub:qhypstub lk2nd:lk2nd qtestsign:qtestsign; do

    name="${repo%:*}"
    dir="${repo#*:}"

    CACHE_DIR="$DL_DIR/$dir"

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

done

# Rebuild the shared lk2nd/qhypstub/qtestsign tree only when its inputs change.
# Concurrent device recipes wait on the lock above while the first one builds.
STAMP="$(
    {
        git -C "$DL_DIR/qhypstub" rev-parse HEAD
        git -C "$DL_DIR/lk2nd" rev-parse HEAD
        git -C "$DL_DIR/qtestsign" rev-parse HEAD
        if [ -d "$LK2ND_PATCHES" ]; then
            cat "$LK2ND_PATCHES"/*.patch 2>/dev/null
        fi
        python3 "$REPO_DIR/scripts/board-profiles.py" --root "$REPO_DIR" lk2nd-dts
    } | sha256sum | awk '{print $1}'
)"
STAMP_FILE="$BUILDDIR/.build-stamp"
NEED_BUILD=0
if [ ! -f "$STAMP_FILE" ] || \
   [ "$(cat "$STAMP_FILE" 2>/dev/null)" != "$STAMP" ] || \
   [ ! -f "$BUILDDIR/qhypstub/qhypstub.elf" ] || \
   [ ! -f "$BUILDDIR/lk2nd/build-lk1st-msm8916/emmc_appsboot.mbn" ] || \
   [ ! -f "$BUILDDIR/qtestsign/qtestsign.py" ]; then
    NEED_BUILD=1
    rm -f "$STAMP_FILE"
    for dir in qhypstub lk2nd qtestsign; do
        rm -rf "$BUILDDIR/$dir"
        cp -a "$DL_DIR/$dir" "$BUILDDIR/$dir"
    done
else
    echo "[+] Using cached qhypstub/lk2nd build ($STAMP)"
fi

###############################################################################
# Build qhypstub (pure AArch64 assembly)
###############################################################################

if [ "$NEED_BUILD" = 1 ]; then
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

    # Project patches (runtime boot options and board-id selection).
    if [ -d "$LK2ND_PATCHES" ]; then
        for p in "$LK2ND_PATCHES"/*.patch; do
            [ -f "$p" ] || continue
            echo "[+] Applying $(basename "$p")"
            patch -p1 --forward < "$p"
        done
    fi

    # The lk2nd control DTB is generated from msm89xx/boards/*.json so the
    # manifest stays the single source of truth for board identity, kernel
    # cmdline and per-board recovery/EDL key and failover settings.
    python3 "$REPO_DIR/scripts/board-profiles.py" --root "$REPO_DIR" lk2nd-dts \
        > lk2nd/device/dts/msm8916/msm8916-512mb-mtp.dts

    # All boards share one lk2nd/lk1st binary.  The selected board node (from
    # /extlinux/board-id or automatic detection) supplies the boot key GPIO,
    # failover target and kernel cmdline at runtime.
    sed -i \
        -e '/^DEFINES += RECOVERY_KEY_GPIO=/d' \
        -e '/^DEFINES += RECOVERY_KEY_ACTIVE_LOW=/d' \
        -e '/^DEFINES += EDL_KEY_GPIO=/d' \
        -e '/^DEFINES += EDL_KEY_ACTIVE_LOW=/d' \
        -e '/^DEFINES += BOOT_FAILOVER_COUNT=/d' \
        -e '/^DEFINES += BOOT_FAILOVER_TARGET_RECOVERY=/d' \
        project/lk1st-msm8916.mk
    {
        echo 'DEFINES += BOOT_FAILOVER_COUNT=3'
        cat project/lk1st-msm8916.mk
    } > project/lk1st-msm8916.mk.new
    mv project/lk1st-msm8916.mk.new project/lk1st-msm8916.mk

    grep -qxF 'DEFINES += USE_TARGET_HS200_CAPS=1' \
        project/lk1st-msm8916.mk || \
        echo 'DEFINES += USE_TARGET_HS200_CAPS=1' \
        >> project/lk1st-msm8916.mk

    make clean || true

    make \
        LK2ND_BUNDLE_DTB="msm8916-512mb-mtp.dtb" \
        TOOLCHAIN_PREFIX="$ARM_CROSS" \
        lk1st-msm8916

)

else

    echo "[+] lk2nd already compiled"

fi

printf '%s\n' "$STAMP" > "$STAMP_FILE"

fi

###############################################################################
# Output directory (private per invocation)
###############################################################################

OUTDIR="$(mktemp -d "$TMPDIR/msm8916-fw-out.XXXXXX")"
CLEANUP_DIRS+=("$OUTDIR")

# Every board keeps its own stock SBL1/RPM.  firmware.zip carries only the
# aboot/hyp/tz overrides; flash.sh saves the unit's stock sbl1/rpm before
# repartitioning and restores them afterwards.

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

echo "[+] Keeping device stock SBL1/RPM (only bundling tz from DragonBoard)"
rm -f "$OUTDIR/rpm.mbn" "$OUTDIR/sbl1.mbn"
unzip -o -j \
    -d "$OUTDIR" \
    "$FWZIP" \
    dragonboard-410c-bootloader-emmc-linux-176/tz.mbn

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
