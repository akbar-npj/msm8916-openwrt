#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
#
# Hash tracked inputs used by CI cache keys.
#
#   scripts/ci-cache-hash.sh compiler
#       Compiler/build-flag inputs used for the ccache key.  Kernel
#       patches/config and board package selections do not wipe it.
#
#   scripts/ci-cache-hash.sh toolchain
#       Inputs that determine host tools and the cross-toolchain: compiler
#       inputs plus OpenWrt tree patches, overlay and all diffconfigs.
#
#   scripts/ci-cache-hash.sh buildstate
#       Inputs that determine hostpkg (host packages built from feeds and
#       repository packages): compiler inputs plus openwrt-patches, overlay
#       and packages/.  Kernel/board selections do not invalidate it.

set -eu

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
MODE="${1:-}"

case "$MODE" in
    compiler|toolchain|buildstate) ;;
    *)
        echo "usage: $0 compiler|toolchain|buildstate" >&2
        exit 2
        ;;
esac

cd "$ROOT"

compiler_paths="
scripts/ci-cache-hash.sh
scripts/normalize-openwrt-mtimes.py
scripts/openwrt-prepare.sh
scripts/openwrt-version.sh
devenv/.env
devenv/Dockerfile
devenv/dependencies.sh
devenv/docker-compose.yml
build.sh
msm89xx/msm8916/target.mk
openwrt-overlay/tools
"

toolchain_paths="$compiler_paths
openwrt-patches
openwrt-overlay
diffconfigs
"

buildstate_paths="$compiler_paths
openwrt-patches
openwrt-overlay
packages
"

case "$MODE" in
    compiler) paths="$compiler_paths" ;;
    toolchain) paths="$toolchain_paths" ;;
    buildstate) paths="$buildstate_paths" ;;
esac

# shellcheck disable=SC2086
files="$(
    git ls-files -- $paths | LC_ALL=C sort
)"

[ -n "$files" ] || {
    echo "ci-cache-hash: no tracked build inputs found" >&2
    exit 1
}

# Compiler/toolchain-relevant configuration lines.  Board/device package
# selections are deliberately excluded so adding a board or changing its
# package list does not invalidate ccache.
compiler_config="$(
    {
        printf 'msm89xx/Makefile\n'
        grep -E '^(BOARD|BOARDNAME|FEATURES|SUBTARGETS|KERNEL_FOR_|KERNEL_DEFAULT|KERNEL_PATCHVER)' \
            msm89xx/Makefile || true
        git ls-files -- diffconfigs | LC_ALL=C sort | while IFS= read -r file; do
            printf '%s\n' "$file"
            grep -E '^#? ?CONFIG_(TARGET_(OPTIMIZATION|CPU|ARCH|BOARD|SUBTARGET|EXTERNAL|USE)|CPU_|GCC_|TOOLCHAIN|USE_|LIBC|MUSL|GOLANG|OPTIM)' \
                "$file" || true
        done
    } | sha256sum | cut -d' ' -f1
)"

{
    printf '%s\n' "$files" | while IFS= read -r file; do
        if [ -f "$file" ]; then
            sha="$(sha256sum "$file" | cut -d' ' -f1)"
        else
            # Gitlink/submodule or other non-file entry: use its recorded
            # index object id rather than reading a directory.
            sha="$(git ls-files -s -- "$file" | cut -d' ' -f2)"
        fi
        printf '%s %s\n' "$file" "$sha"
    done
    printf 'compiler-config %s\n' "$compiler_config"
} | sha256sum | cut -d' ' -f1
