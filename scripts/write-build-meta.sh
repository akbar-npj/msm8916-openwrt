#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# write-build-meta.sh - stamp per-image build identity into the rootfs overlay.
#
# Usage:
#   scripts/write-build-meta.sh <openwrt-dir> <version> <build-seq> [build-label]
#
# The image's DISTRIB_RELEASE stays the final logical version (e.g. 25.12.7-r6)
# for every release candidate.  The candidate label (e.g. r6d) and its monotonic
# build sequence (4) are deliberately kept in a separate file so:
#   * old firmware-upgrade versions still compare DISTRIB_RELEASE normally;
#   * firmware-upgrade can order candidates with equal versions by build_seq;
#   * promoting the final candidate needs no rebuild and no version-file edit.
#
# The file lands in the buildroot rootfs overlay (<openwrt>/files/etc), which
# OpenWrt copies into the image rootfs as /etc/msm8916-build.  It is deliberately
# NOT owned by the base-files package: a base-files hotfix rebuild must not drop
# or replace the image's own candidate identity, and the live target/ tree must
# stay byte-identical to the tracked msm89xx/ BSP for ./build.sh guard.
# It is rewritten on every build.sh configure pass so an incremental build
# cannot inherit a stale candidate identity.

set -euo pipefail

usage() {
    echo "usage: $0 <openwrt-dir> <version> <build-seq> [build-label]" >&2
    exit 2
}

[ $# -ge 3 ] && [ $# -le 4 ] || usage

OPENWRT_DIR=$1
VERSION=$2
BUILD_SEQ=$3
BUILD_LABEL=${4:-}

case "$VERSION" in
    *[!0-9A-Za-z._-]* | '')
        echo "error: invalid build version '$VERSION' (expected e.g. 25.12.7-r6)" >&2
        exit 1
        ;;
esac

# The logical version must be a final numeric revision, never an r6a-style
# candidate string: candidate identity belongs in BUILD_LABEL/BUILD_SEQ.
if ! printf '%s\n' "$VERSION" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+-r[0-9]+$'; then
    echo "error: build version '$VERSION' must look like 25.12.7-r6 (no candidate suffix)" >&2
    exit 1
fi

case "$BUILD_SEQ" in
    '' | *[!0-9]*)
        echo "error: build sequence must be a non-negative integer, got '$BUILD_SEQ'" >&2
        exit 1
        ;;
esac

if [ -n "$BUILD_LABEL" ]; then
    case "$BUILD_LABEL" in
        *[!A-Za-z0-9._-]*)
            echo "error: invalid build label '$BUILD_LABEL'" >&2
            exit 1
            ;;
    esac
fi

[ -d "$OPENWRT_DIR/package" ] || {
    echo "error: $OPENWRT_DIR does not look like a prepared OpenWrt tree" >&2
    exit 1
}

DEST_DIR="$OPENWRT_DIR/files/etc"
DEST="$DEST_DIR/msm8916-build"
mkdir -p "$DEST_DIR"

TMP="$(mktemp "$DEST.tmp.XXXXXX")"
trap 'rm -f "$TMP"' EXIT
cat > "$TMP" <<EOF
# Generated at build time; do not edit.
BUILD_VERSION='$VERSION'
BUILD_LABEL='$BUILD_LABEL'
BUILD_SEQ='$BUILD_SEQ'
EOF
chmod 0644 "$TMP"

if [ -f "$DEST" ] && cmp -s "$TMP" "$DEST"; then
    exit 0
fi
mv -f "$TMP" "$DEST"
