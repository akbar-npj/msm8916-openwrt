#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Keep the catalogues honest: every queued kernel patch, every OpenWrt/overlay
# patch, every package directory, every KernelPackage and every board manifest
# must be named in its documentation page.
#
#   tests/docs-coverage/run.sh [--self-check]

set -u

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=${DOCS_COVERAGE_ROOT:-$(cd "$HERE/../.." && pwd)}
SELF_CHECK=0
[ "${1:-}" = "--self-check" ] && SELF_CHECK=1

PASS=0; FAIL=0
ok()  { PASS=$((PASS + 1)); printf '  ok   %s\n' "$*"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$*"; }

PATCH_DOC="$ROOT/Docs/Patches/README.md"
PKG_DOC="$ROOT/Docs/Custom Packages/README.md"
MOD_DOC="$ROOT/Docs/Custom Packages/Kernel-Modules.md"
BOARD_DOC="$ROOT/Docs/Boards/README.md"
SERIES="$ROOT/msm89xx/patches/series"
MODULES="$ROOT/msm89xx/modules.mk"

run_checks() {
    local missing=0 p name

    echo '== docs coverage =='

    if [ ! -f "$PATCH_DOC" ]; then
        bad "missing $PATCH_DOC"
    else
        while IFS= read -r p; do
            p=${p#"${p%%[![:space:]]*}"}
            p=${p%"${p##*[![:space:]]}"}
            case "$p" in ''|'#'*) continue ;; esac
            if ! grep -Fq "$p" "$PATCH_DOC"; then
                bad "kernel patch not catalogued: $p"
                missing=$((missing + 1))
            fi
        done < "$SERIES"
        if [ "$missing" -eq 0 ]; then
            ok "every kernel patch in msm89xx/patches/series is in Docs/Patches/README.md"
        fi

        missing=0
        while IFS= read -r p; do
            name=$(basename "$p")
            if ! grep -Fq "$name" "$PATCH_DOC"; then
                bad "openwrt-patch not catalogued: $name"
                missing=$((missing + 1))
            fi
        done < <(find "$ROOT/openwrt-patches" -maxdepth 1 -name '*.patch' -type f | sort)
        if [ "$missing" -eq 0 ]; then
            ok "every openwrt-patches/*.patch is in Docs/Patches/README.md"
        fi

        missing=0
        while IFS= read -r p; do
            name=$(basename "$p")
            if ! grep -Fq "$name" "$PATCH_DOC"; then
                bad "overlay patch not catalogued: $name"
                missing=$((missing + 1))
            fi
        done < <(find "$ROOT/openwrt-overlay" -name '*.patch' -type f | sort)
        if [ "$missing" -eq 0 ]; then
            ok "every openwrt-overlay patch is in Docs/Patches/README.md"
        fi
    fi

    if [ ! -f "$PKG_DOC" ]; then
        bad "missing $PKG_DOC"
    else
        missing=0
        for p in "$ROOT"/packages/*/; do
            [ -d "$p" ] || continue
            name=$(basename "$p")
            if ! grep -Fq "packages/$name/" "$PKG_DOC"; then
                bad "package not documented: $name"
                missing=$((missing + 1))
            fi
        done
        if [ "$missing" -eq 0 ]; then
            ok "every packages/* directory is in Docs/Custom Packages/README.md"
        fi

        missing=0
        while IFS= read -r name; do
            [ -n "$name" ] || continue
            if [ ! -d "$ROOT/packages/$name" ]; then
                bad "package catalogue links a missing directory: packages/$name"
                missing=$((missing + 1))
            fi
        done < <(grep -oE 'packages/[A-Za-z0-9][A-Za-z0-9._-]*/' "$PKG_DOC" | sed 's#^packages/##; s#/$##' | sort -u)
        if [ "$missing" -eq 0 ]; then
            ok "every package link in Docs/Custom Packages/README.md points at an existing directory"
        fi
    fi

    if [ ! -f "$MOD_DOC" ] || [ ! -f "$MODULES" ]; then
        bad "missing modules doc or modules.mk"
    else
        missing=0
        while IFS= read -r name; do
            [ -n "$name" ] || continue
            if ! grep -Fq "kmod-$name" "$MOD_DOC"; then
                bad "KernelPackage not documented: kmod-$name"
                missing=$((missing + 1))
            fi
        done < <(sed -n 's/^define KernelPackage\/\([A-Za-z0-9_-]*\)$/\1/p' "$MODULES" | grep -vx description | sort -u)
        if [ "$missing" -eq 0 ]; then
            ok "every KernelPackage in msm89xx/modules.mk is in Kernel-Modules.md"
        fi
    fi

    if [ ! -f "$BOARD_DOC" ]; then
        bad "missing $BOARD_DOC"
    else
        missing=0
        for p in "$ROOT"/msm89xx/boards/*.json; do
            [ -f "$p" ] || continue
            name=$(basename "$p" .json)
            if ! grep -Fq "\`$name\`" "$BOARD_DOC"; then
                bad "board manifest not indexed in Docs/Boards/README.md: $name"
                missing=$((missing + 1))
            fi
        done
        if [ "$missing" -eq 0 ]; then
            ok "every msm89xx/boards/*.json alias is indexed in Docs/Boards/README.md"
        fi
    fi
}

run_checks
printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || exit 1

if [ "$SELF_CHECK" -eq 1 ]; then
    echo
    echo '== self-check =='
    TMP=$(mktemp -d /tmp/docs-coverage.XXXXXX)
    trap 'rm -rf "$TMP"' EXIT
    mkdir -p "$TMP/Docs/Patches" "$TMP/Docs/Custom Packages" "$TMP/Docs/Boards" "$TMP/msm89xx/patches"
    cp "$PATCH_DOC" "$TMP/Docs/Patches/README.md"
    cp "$PKG_DOC" "$TMP/Docs/Custom Packages/README.md"
    cp "$MOD_DOC" "$TMP/Docs/Custom Packages/Kernel-Modules.md"
    cp "$BOARD_DOC" "$TMP/Docs/Boards/README.md"
    cp "$SERIES" "$TMP/msm89xx/patches/series"
    cp "$MODULES" "$TMP/msm89xx/modules.mk"
    ln -s "$ROOT/openwrt-patches" "$TMP/openwrt-patches"
    ln -s "$ROOT/openwrt-overlay" "$TMP/openwrt-overlay"
    ln -s "$ROOT/packages" "$TMP/packages"
    ln -s "$ROOT/msm89xx/boards" "$TMP/msm89xx/boards"
    cp -a "$TMP/Docs" "$TMP/Docs.orig"

    if DOCS_COVERAGE_ROOT="$TMP" bash "$0" >/dev/null 2>&1; then
        ok "valid docs tree passes"
    else
        bad "valid docs tree was rejected"
    fi

    mutate() { # <name> <sed-expression> <file>
        rm -rf "$TMP/Docs"; cp -a "$TMP/Docs.orig" "$TMP/Docs"
        sed -i "$2" "$TMP/$3"
        if DOCS_COVERAGE_ROOT="$TMP" bash "$0" >/dev/null 2>&1; then
            bad "mutant '$1' was not caught"
        else
            ok "mutant '$1' caught"
        fi
    }

    mutate "missing package entry" '/packages\/qmi-raw\//d' 'Docs/Custom Packages/README.md'
    mutate "stale package link" 's#packages/qmi-raw/#packages/qmi-raw-missing/#' 'Docs/Custom Packages/README.md'
    mutate "missing kernel patch entry" '/889-arm64-dts-qcom-add-msm8916-generic-mf601stc-v02.patch/d' 'Docs/Patches/README.md'
    mutate "missing kernel module entry" '/kmod-video-qcom-venus/d' 'Docs/Custom Packages/Kernel-Modules.md'
    mutate "missing board index row" '/`mf601stc-v02`/d' 'Docs/Boards/README.md'

    printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
    [ "$FAIL" -eq 0 ] || exit 1
fi
