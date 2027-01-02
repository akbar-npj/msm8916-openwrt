#!/bin/bash
#
# build.sh
#
# OpenWrt Build Manager
#
# Repository:
#   msm8916-openwrt
#
# This script orchestrates the complete build environment.
#

set -euo pipefail

###############################################################################
# Variables
###############################################################################

TMP_DIFFCONFIG=""

###############################################################################
# Directories
###############################################################################
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

REPO_DIR="$SCRIPT_DIR"

OPENWRT_DIR="$REPO_DIR/openwrt"

SCRIPTS_DIR="$REPO_DIR/scripts"

DIFFCONFIG_DIR="$REPO_DIR/diffconfigs"

OPENWRT_VERSION_SCRIPT="$SCRIPTS_DIR/openwrt-version.sh"
OPENWRT_PREPARE_SCRIPT="$SCRIPTS_DIR/openwrt-prepare.sh"

COMPOSE_FILE="$REPO_DIR/devenv/docker-compose.yml"

###############################################################################
# Container paths
###############################################################################

CONTAINER_REPO_DIR="/repo"
CONTAINER_OPENWRT_DIR="/repo/openwrt"

###############################################################################
# Colours
###############################################################################

BLUE="\033[1;34m"
GREEN="\033[1;32m"
YELLOW="\033[1;33m"
RED="\033[1;31m"
NC="\033[0m"

###############################################################################
# Console helpers
###############################################################################

msg() {

    printf "${BLUE}==>${NC} %s\n" "$*"
}

# Parallel make jobs.  BUILD_JOBS overrides the default.  Local builds keep
# one job per CPU (the 7 GB local builder OOM'd with nproc+1); CI runners have
# more RAM, so they use nproc+1 unless the repository variable overrides it.
build_jobs() {

    local jobs="${BUILD_JOBS:-}"

    if [ -n "$jobs" ]; then
        case "$jobs" in
            *[!0-9]*|0)
                die "BUILD_JOBS must be a positive integer, got '$jobs'"
                ;;
        esac
        echo "$jobs"
        return
    fi

    jobs="$(nproc)"

    if [ "${CI:-}" = "true" ]; then
        jobs=$((jobs + 1))
    fi

    echo "$jobs"
}

ok() {

    printf "${GREEN}==>${NC} %s\n" "$*"
}

warn() {

    printf "${YELLOW}==>${NC} %s\n" "$*"
}

die() {

    printf "${RED}Error:${NC} %s\n" "$*" >&2
    exit 1
}

###############################################################################
# Validation
###############################################################################

check_requirements() {

    command -v docker >/dev/null ||
        die "Docker is not installed."

    command -v git >/dev/null ||
        die "Git is not installed."

    docker info >/dev/null 2>&1 ||
        die "Docker daemon is not running."

    [ -f "$COMPOSE_FILE" ] ||
        die "Missing: $COMPOSE_FILE"

    [ -x "$OPENWRT_VERSION_SCRIPT" ] ||
        die "Missing executable: $OPENWRT_VERSION_SCRIPT"

    [ -x "$OPENWRT_PREPARE_SCRIPT" ] ||
        die "Missing executable: $OPENWRT_PREPARE_SCRIPT"
}

###############################################################################
# Docker helpers
###############################################################################

docker_compose() {

    HOST_UID="${HOST_UID:-$(id -u)}" \
    HOST_GID="${HOST_GID:-$(id -g)}" \
    docker compose \
        -f "$COMPOSE_FILE" \
        "$@"
}

docker_exec() {
    ensure_builder
    docker_compose exec builder sh -c 'umask 022 && exec "$@"' sh "$@"
}

run_openwrt_make() {

    local target="$*"

    msg "Running: $target"

    if [ "${DRY_RUN:-0}" = "1" ]; then
        warn "DRY_RUN=1 -- not executing. Would run in the builder container:"
        echo "    cd $CONTAINER_OPENWRT_DIR && $target"
        return 0
    fi

    if ! docker_exec bash -lc "
        cd $CONTAINER_OPENWRT_DIR
        $target
    "; then

        echo
        echo "======================================================"
        echo "                OpenWrt build failed"
        echo "======================================================"
        echo
        echo "Failed command:"
        echo
        echo "    $target"
        echo
        echo "Working directory:"
        echo
        echo "    $CONTAINER_OPENWRT_DIR"
        echo

        case "$target" in
            *defconfig*)
                echo "Possible causes:"
                echo
                echo "  • New kernel Kconfig options were introduced."
                echo "  • target/linux/msm89xx/config-6.12 needs updating."
                echo "  • A package Kconfig file now requires additional options."
                echo
                echo "If you were prompted with (NEW) configuration options:"
                echo
                echo "  1. Review and answer the new options."
                echo "  2. Save the updated kernel configuration."
                echo "  3. Copy the generated .config back to:"
                echo
                echo "       target/linux/msm89xx/config-6.12"
                echo
                ;;
        esac

        echo "The first compiler error shown above is usually the"
        echo "actual cause of the failure."
        echo
        echo "Tip:"
        echo "  Search upward for the FIRST occurrence of:"
        echo
        echo "      error:"
        echo
        echo "Subsequent errors are often consequences of the first."
        echo

        exit 1
    fi
}

builder_image_exists() {

    docker image inspect devenv-builder >/dev/null 2>&1
}

builder_image_stamp() {

    sha256sum \
        "$REPO_DIR/devenv/Dockerfile" \
        "$REPO_DIR/devenv/dependencies.sh" \
        "$REPO_DIR/devenv/docker-compose.yml" 2>/dev/null |
        sha256sum | cut -d' ' -f1
}

build_image() {

    msg "Building Docker image..."

    docker_compose build

    rm -f "$OPENWRT_DIR/.builder-state"
    builder_image_stamp > "$REPO_DIR/.builder-image.sha256"

    ok "Docker image is ready."
}

ensure_builder() {
    # Rebuild only when the builder inputs changed.  Checking a local stamp
    # avoids re-running `docker compose build` (and resending the context on
    # every docker_exec call, of which a build makes several); .dockerignore
    # keeps the context small.
    local current recorded
    current="$(builder_image_stamp)"
    recorded="$(cat "$REPO_DIR/.builder-image.sha256" 2>/dev/null || true)"
    if ! builder_image_exists || [ "$recorded" != "$current" ]; then
        build_image
    fi

    docker_compose up -d builder >/dev/null

    if ! docker_compose ps --status running --services | grep -qx builder; then
        die "Docker builder service failed to start. Check: docker compose logs builder"
    fi
}

###############################################################################
# Common helpers
###############################################################################

timed() {

    local start end

    start=$(date +%s)

    "$@"

    end=$(date +%s)

    ok "Finished in $((end-start)) seconds."
}

###############################################################################
# OpenWrt tree helpers
###############################################################################

clone_openwrt() {

    [ -d "$OPENWRT_DIR/.git" ] && return

    msg "Cloning OpenWrt..."

    if [ -d "$OPENWRT_DIR" ] && [ -n "$(ls -A "$OPENWRT_DIR" 2>/dev/null)" ]; then
        # The destination exists but is not a git checkout.  This is the CI
        # case: actions/cache restores the OpenWrt build state, which
        # pre-creates $OPENWRT_DIR without a .git.  git clone refuses a
        # non-empty destination, so clone into a temp dir, move the cached
        # subtrees into it, and swap the result into place (same filesystem,
        # so the moves are renames).  Source mtimes are normalised in
        # normalize_source_mtimes() after prepare so OpenWrt's mtime-based
        # stamps match the cached build state.
        local tmp
        tmp="$(mktemp -d "${OPENWRT_DIR}.tmp.XXXXXX")"
        git clone \
            https://git.openwrt.org/openwrt/openwrt.git \
            "$tmp/openwrt"
        if [ -e "$OPENWRT_DIR/dl" ]; then
            mv "$OPENWRT_DIR/dl" "$tmp/openwrt/"
        fi
        if [ -e "$OPENWRT_DIR/staging_dir" ]; then
            mv "$OPENWRT_DIR/staging_dir" "$tmp/openwrt/"
        fi
        if [ -e "$OPENWRT_DIR/build_dir" ]; then
            mv "$OPENWRT_DIR/build_dir" "$tmp/openwrt/"
        fi
        rm -rf "$OPENWRT_DIR"
        mv "$tmp/openwrt" "$OPENWRT_DIR"
        rmdir "$tmp"
    else
        git clone \
            https://git.openwrt.org/openwrt/openwrt.git \
            "$OPENWRT_DIR"
    fi
}

check_openwrt_clean() {

    [ -d "$OPENWRT_DIR/.git" ] || return

    if ! git -C "$OPENWRT_DIR" diff --quiet ||
       ! git -C "$OPENWRT_DIR" diff --cached --quiet; then

        die "OpenWrt tree contains local modifications.
Commit, stash, or discard them before switching versions."
    fi
}

checkout_openwrt() {

    local version="$1"

    local current

    current="$(
    git -C "$OPENWRT_DIR" describe \
        --tags \
        --exact-match \
        2>/dev/null ||
    echo main
)"

    if [ "$current" = "$version" ]; then
        return
    fi

    check_openwrt_clean

    msg "Checking out $version..."

    git -C "$OPENWRT_DIR" fetch --tags origin

    git -C "$OPENWRT_DIR" checkout "$version"
}
###############################################################################
# OpenWrt helpers
###############################################################################

ensure_openwrt() {

    local version

    version="$("$OPENWRT_VERSION_SCRIPT" --current)"

    clone_openwrt

    checkout_openwrt "$version"
}


# Project packages live in packages/ and are COPIED into the OpenWrt tree by
# openwrt-prepare.sh.  The copy is not covered by the prepared-state
# fingerprint, which only watches openwrt-patches/ and openwrt-overlay/, so a
# tree prepared on an older branch keeps building the older code.  Measured
# 2026-12-09: openwrt/package/msm8916/cups still held cups 2.2.12, and
# "make package/cups/compile" rebuilt 2019 code while the repository said
# 2.4.20 -- the only clue was the .apk filename.
sync_project_packages() {

    [ -d "$REPO_DIR/packages" ] || return 0

    rm -rf "$OPENWRT_DIR/package/msm8916"

    mkdir -p "$OPENWRT_DIR/package"

    cp -a "$REPO_DIR/packages" "$OPENWRT_DIR/package/msm8916"
}


prepared_version() {

    [ -f "$OPENWRT_DIR/.builder-state" ] || return

    awk -F= '
        /^OPENWRT_VERSION=/ {
            print $2
        }
    ' "$OPENWRT_DIR/.builder-state"
}

# Content hash of the trees that openwrt-prepare.sh copies into the OpenWrt
# tree: openwrt-patches/ (`patch -p1`) and openwrt-overlay/ (`cp -a`).
#
# The fast path in ensure_prepared() below skips openwrt-prepare.sh entirely, so
# without this a newly added or edited patch in either tree would be silently
# ignored by every later build. Paths are relative so the hash is identical on
# the host and inside the builder container (see openwrt-prepare.sh).
tree_fingerprint() {

    local dir

    for dir in "$@"; do

        [ -d "$dir" ] || continue

        (
            cd "$dir" || exit 1
            find . -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum
        )
    done | sha256sum | cut -d' ' -f1
}

# True when the live tree was prepared from exactly these two trees. A state
# file written before the fingerprint existed cannot prove that, so it fails.
prepared_tree_in_sync() {

    local recorded current

    [ -f "$OPENWRT_DIR/.builder-state" ] || return 1

    recorded="$(awk -F= '/^TREE_SHA=/ { print $2 }' "$OPENWRT_DIR/.builder-state")"

    [ -n "$recorded" ] || return 1

    current="$(tree_fingerprint "$REPO_DIR/openwrt-patches" "$REPO_DIR/openwrt-overlay")"

    [ "$recorded" = "$current" ]
}

prepare_tree() {

    local version="$1"

    ensure_builder

    msg "Preparing OpenWrt tree..."

    docker_exec sh -c "
        cd $CONTAINER_REPO_DIR && \
        ./scripts/openwrt-prepare.sh \
            --version '$version' \
            openwrt
    "

    ok "OpenWrt tree prepared."
}

###############################################################################
# BSP drift detection
###############################################################################

# Trees that sync_bsp() rewrites from a tracked repository source into the
# prepared OpenWrt tree, as "tracked-source:live-destination".
#
# This matters because the kernel build reads the LIVE tree, not the tracked
# one: PATCH_DIR resolves to openwrt/target/linux/msm89xx/patches
# (include/kernel.mk:43), and that directory is part of the prepare stamp's md5
# (include/kernel-build.mk:12-13). A live tree that is missing patches therefore
# produces a kernel missing those patches -- silently. See Doc 160.
BSP_MIRRORS=(
    "msm89xx:target/linux/msm89xx"
    "packages:package/msm8916"
)

# Compare every mirror. Returns 0 when all match, 1 on drift.
# On drift, prints the differing paths.
bsp_drift() {

    local entry src rel out
    local rc=0

    for entry in "${BSP_MIRRORS[@]}"; do

        src="${entry%%:*}"
        rel="${entry##*:}"

        if [ ! -d "$OPENWRT_DIR/$rel" ]; then

            warn "Live tree is missing: openwrt/$rel"
            rc=1
            continue
        fi

        # Fails only when the two trees differ.
        if out="$(diff -rq "$REPO_DIR/$src" "$OPENWRT_DIR/$rel" 2>&1)"; then
            continue
        fi

        rc=1

        echo "  drift: $src/  ->  openwrt/$rel"

        # awk rather than head: head closes the pipe early, and `set -o pipefail`
        # would turn the resulting SIGPIPE into a script failure.
        printf '%s\n' "$out" | awk 'NR<=20 { print "    " $0 }'
    done

    return "$rc"
}

# The invariant every install path must leave behind: the live tree is exactly
# what the tracked sources describe. Checked on both paths -- sync_bsp() (fast)
# and scripts/openwrt-prepare.sh (fresh prepare).
assert_bsp_synced() {

    if ! bsp_drift; then
        die "BSP verification FAILED: the live tree differs from the tracked sources."
    fi
}

###############################################################################
# BSP sync helpers
###############################################################################

sync_bsp() {

    # Report drift BEFORE healing it, so a live tree that diverged is never
    # repaired silently. This is the state that produces a wrong kernel.
    if ! bsp_drift; then
        warn "The live OpenWrt tree differed from the tracked sources (listed above)."
        warn "This normally means a build ran outside ./build.sh. Syncing now."
    fi

    ok "Syncing BSP into prepared OpenWrt tree..."

    # Reinstall the msm89xx target.
    docker_exec sh -c "
        rm -rf $CONTAINER_OPENWRT_DIR/target/linux/msm89xx && \
        cp -a $CONTAINER_REPO_DIR/msm89xx $CONTAINER_OPENWRT_DIR/target/linux/
    "

    # Reinstall project packages.
    docker_exec sh -c "
        rm -rf $CONTAINER_OPENWRT_DIR/package/msm8916 && \
        cp -a $CONTAINER_REPO_DIR/packages $CONTAINER_OPENWRT_DIR/package/msm8916
    "

    # Install package patches into the upstream OpenWrt package tree.
    docker_exec sh -c "
        for pkg in $CONTAINER_REPO_DIR/packages/*; do \
            [ -d \"\$pkg/patches\" ] || continue; \
            pname=\$(basename \"\$pkg\"); \
            if [ -d \"$CONTAINER_OPENWRT_DIR/package/system/\$pname\" ]; then \
                mkdir -p \"$CONTAINER_OPENWRT_DIR/package/system/\$pname/patches\" && \
                cp -a \"\$pkg/patches/.\" \
                      \"$CONTAINER_OPENWRT_DIR/package/system/\$pname/patches/\"; \
            fi; \
        done
    "

    # Sync openwrt-overlay into the OpenWrt tree if present.
    docker_exec sh -c "
        if [ -d \"$CONTAINER_REPO_DIR/openwrt-overlay\" ]; then
            cp -a \"$CONTAINER_REPO_DIR/openwrt-overlay/.\" \"$CONTAINER_OPENWRT_DIR/\"
        fi
    "

    # Apply OpenWrt source-tree patches if present.
    docker_exec sh -c "
        if [ -d \"$CONTAINER_REPO_DIR/openwrt-patches\" ]; then
            for p in \"$CONTAINER_REPO_DIR/openwrt-patches\"/*.patch; do
                [ -f \"\$p\" ] || continue
                if patch -p1 -d \"$CONTAINER_OPENWRT_DIR\" --dry-run < \"\$p\" >/dev/null 2>&1; then
                    patch -p1 -d \"$CONTAINER_OPENWRT_DIR\" < \"\$p\"
                fi
            done
        fi
    "

    # Apply ModemManager compatibility fix if the file is present.
    docker_exec sh -c "
        mm_proto=$CONTAINER_OPENWRT_DIR/feeds/packages/net/modemmanager/files/lib/netifd/proto/modemmanager.sh
        if [ -f \"\$mm_proto\" ]; then
            sed -i \
                's/proto_notify_error \"\${interface}\" MM_INIT_EPS_BEARER_SET_FAILED/return 0/' \
                \"\$mm_proto\" 2>/dev/null || true
        fi
    "

    # Assert the sync actually landed. A partial or failed copy would otherwise
    # build a kernel from the wrong patch set without any error.
    assert_bsp_synced

    ok "BSP sync verified: live tree matches tracked sources."
}

normalize_source_mtimes() {

    # CI-only: give OpenWrt sources deterministic content-derived mtimes so
    # unchanged files keep the same find_md5 stamp names across checkouts and
    # restored host/toolchain/hostpkg/target state stays valid.  Changed files
    # get a new content-derived mtime and therefore a new stamp name; broader
    # compiler/kernel/target input changes miss their exact cache keys.
    # Local builds keep normal mtime change detection.
    [ "${CI:-}" = "true" ] || return 0
    [ -d "$OPENWRT_DIR" ] || return 0

    python3 "$REPO_DIR/scripts/normalize-openwrt-mtimes.py" "$OPENWRT_DIR"
}

ensure_prepared() {

    local version
    local prepared

    version="$("$OPENWRT_VERSION_SCRIPT" --current)"

    ensure_openwrt

    # The project packages are copied into the tree, and that copy is not
    # covered by the prepared-state fingerprint (which only watches
    # openwrt-patches/ and openwrt-overlay/).  Re-sync it on every build: a
    # leftover copy silently builds the old version.  Measured 2026-12-09:
    # openwrt/package/msm8916/cups still held cups 2.2.12 from an earlier
    # branch, so "make package/cups/compile" rebuilt 2019 code while the
    # repository said 2.4.20, and the only clue was the .apk filename.
    sync_project_packages

    prepared="$(prepared_version || true)"

    if [ "$prepared" = "$version" ] && prepared_tree_in_sync; then

        ok "OpenWrt tree already prepared for $version."

        sync_bsp
        normalize_source_mtimes

        return
    fi

    if [ "$prepared" = "$version" ]; then

        warn "openwrt-patches/ or openwrt-overlay/ changed since the tree was prepared."
        warn "Re-running the full preparation so the live tree picks the change up."
    fi

    prepare_tree "$version"

    # openwrt-prepare.sh installs the BSP from the same tracked sources; verify
    # it, so both install paths are held to the same invariant.
    assert_bsp_synced
    normalize_source_mtimes

    ok "BSP install verified: live tree matches tracked sources."
}

###############################################################################
# Guard
###############################################################################

# Ask make for its own STAMP_PREPARED: the stamp file that will exist once
# build_dir is consistent with the current patch set. If it does not exist yet,
# the next kernel build will wipe build_dir and re-prepare.
#
# Deliberately NOT a re-implementation of OpenWrt's find_md5. That hash covers
# absolute paths, which differ between the host and the container, so a host
# copy would compute a different value. make already knows the answer.
#
# TOPDIR is set by the top-level make and exported to sub-makes, so invoking the
# target Makefile directly requires passing it. TARGET_BUILD must be exactly 1:
# include/target.mk gates kernel-build.mk on `ifeq ($(TARGET_BUILD),1)`.
#
# Prints the stamp path (container-absolute), or nothing if undeterminable.
deep_prepare_stamp() {

    docker_exec bash -lc "
        cd $CONTAINER_OPENWRT_DIR/target/linux/msm89xx || exit 1
        make TOPDIR=$CONTAINER_OPENWRT_DIR TARGET_BUILD=1 -r -s --no-print-directory --eval='print-stamp: ; @printf \"%s\\n\" \"\$(STAMP_PREPARED)\"' print-stamp
    " 2>/dev/null || true
}

# The diffconfigs are seven hand-maintained copies of what is left after the
# dedup: everything identical across all boards now lives in DEFAULT_PACKAGES
# (msm89xx/Makefile).  What remains per board is the =m kernel-module block,
# the busybox/kernel/package option symbols, the failsafe tuning, the device
# selector, and genuinely per-board packages.  Two invariants keep that
# arrangement honest:
#
#   1. the =m block is byte-identical in every diffconfig.  Those modules must
#      stay EXTERNAL (=m), never built in, so they cannot move to
#      DEFAULT_PACKAGES -- that would force the tristates to =y;
#   2. no package selected in a diffconfig is also a DEFAULT_PACKAGES entry,
#      otherwise the dedup has silently regressed.
diffconfig_guard() {

    local f base ref="" bad=0
    local mfile dfile blk

    mfile="$(mktemp)"
    dfile="$(mktemp)"
    blk="$(mktemp)"

    # DEFAULT_PACKAGES names, one per line (handles the backslash
    # continuations and ignores the surrounding comments).
    awk '
        /^DEFAULT_PACKAGES/ { collecting = 1 }
        collecting {
            line = $0
            sub(/^DEFAULT_PACKAGES[[:space:]]*\+?=[[:space:]]*/, "", line)
            print line
            if (line !~ /\\[[:space:]]*$/) collecting = 0
        }
    ' "$REPO_DIR/msm89xx/Makefile" \
        | tr -d '\\' | tr -s '[:space:]' '\n' | sed '/^$/d' | sort -u > "$mfile"

    for f in "$DIFFCONFIG_DIR"/*; do

        base="$(basename "$f")"

        # Invariant 1: identical =m block on every board.
        grep '=m$' "$f" | sort > "$blk"
        if [ -z "$ref" ]; then
            ref="$base"
            cp "$blk" "$dfile.ref"
        elif ! cmp -s "$dfile.ref" "$blk"; then
            warn "DRIFT: the =m kernel-module block differs between $ref and $base."
            warn "Those modules must stay external (=m); fix the outlier, or update"
            warn "every diffconfig together."
            bad=1
        fi

        # Invariant 2: no overlap with DEFAULT_PACKAGES.
        grep '^CONFIG_PACKAGE_' "$f" \
            | sed -e 's/^CONFIG_PACKAGE_//' -e 's/=.*//' | sort -u > "$dfile"
        if [ -s "$dfile" ] && comm -12 "$dfile" "$mfile" | grep -q .; then
            warn "DRIFT: $base still selects package(s) that are DEFAULT_PACKAGES:"
            comm -12 "$dfile" "$mfile" | sed 's/^/    /'
            warn "Remove them from the diffconfig -- DEFAULT_PACKAGES covers them."
            bad=1
        fi
    done

    rm -f "$mfile" "$dfile" "$dfile.ref" "$blk"

    if [ "$bad" -eq 0 ]; then
        ok "diffconfigs: =m block identical on every board, no DEFAULT_PACKAGES overlap."
    fi

    return "$bad"
}

guard_check() {

    local deep=0
    local stamp

    if [ "${1:-}" = "--deep" ]; then
        deep=1
    fi

    msg "Checking the live OpenWrt tree against the tracked sources..."

    diffconfig_guard || return 1

    if ! bsp_drift; then
        warn "DRIFT: the live OpenWrt tree does not match the tracked sources."
        warn "Any ./build.sh build command re-syncs it; run './build.sh guard' again after."
        return 1
    fi

    ok "In sync: msm89xx/ and packages/ match the live OpenWrt tree."

    # The hooks are per-clone (core.hooksPath), so a fresh clone silently runs
    # without them -- and a hook that is not installed looks exactly like a
    # hook with nothing to do.
    if git -C "$REPO_DIR" rev-parse --git-dir >/dev/null 2>&1; then
        if [ "$(git -C "$REPO_DIR" config core.hooksPath 2>/dev/null)" != ".githooks" ]; then
            warn "The repository hooks are not installed: core.hooksPath is not .githooks."
            warn "  .githooks/pre-push keeps a private branch off the public remote, and"
            warn "  refuses to publish it while it is behind main."
            warn "  Install them with: scripts/install-hooks.sh"
            return 1
        fi
        ok "Repository hooks installed (.githooks)."
    fi

    [ "$deep" -eq 1 ] || return 0

    msg "Asking make whether a kernel re-prepare is pending..."

    stamp="$(deep_prepare_stamp)"

    if [ -z "$stamp" ]; then
        warn "Could not determine STAMP_PREPARED. Verdict: UNKNOWN."
        return 0
    fi

    echo "  expected stamp: ${stamp#"$CONTAINER_REPO_DIR"/}"

    if [ -e "$REPO_DIR/${stamp#"$CONTAINER_REPO_DIR"/}" ]; then

        ok "Kernel build_dir is consistent with the current patch set."
        ok "No re-prepare pending -- the next kernel build is incremental."
    else

        warn "A re-prepare is PENDING."
        warn "The next kernel build will wipe build_dir, re-extract linux-6.12.94 and"
        warn "re-apply every patch. Expect a full kernel rebuild, not an incremental one."
    fi

    return 0
}

###############################################################################
# Feed helpers
###############################################################################

update_feeds() {

    msg "Updating OpenWrt feeds..."

    docker_exec sh -c "
        cd $CONTAINER_OPENWRT_DIR &&
        ./scripts/feeds update -a &&
        ./scripts/feeds install -a
    "

    ok "OpenWrt feeds updated and installed."
}

###############################################################################
# Board helpers
###############################################################################

list_boards() {

    local cfg

    for cfg in "$DIFFCONFIG_DIR"/*; do
        [ -f "$cfg" ] || continue
        echo "  ${cfg##*/}"
    done
}

check_board() {

    BOARD="${BOARD:-}"

    [ -n "$BOARD" ] ||
        die "No board specified."

    if [ ! -f "$DIFFCONFIG_DIR/$BOARD" ]; then

        echo
        echo "Available boards:"
        echo

        list_boards

        echo

        die "Unknown board '$BOARD'"
    fi
}

###############################################################################
# Build helpers
###############################################################################

# Enable ccache in the generated .config.  The cache lives at /repo/.ccache
# (the repository root, outside openwrt/) so a fresh OpenWrt clone cannot
# delete it and CI can cache it across runs.  CONFIG_DEVEL is required because
# the CCACHE options are menuconfig-gated in OpenWrt's Config-devel.in.
enable_ccache_config() {

    docker_exec sh -c "
        cd $CONTAINER_OPENWRT_DIR &&
        sed -i -e '/^CONFIG_DEVEL=/d' -e '/^# CONFIG_DEVEL is not set/d' \
               -e '/^CONFIG_CCACHE=/d' -e '/^# CONFIG_CCACHE is not set/d' \
               -e '/^CONFIG_CCACHE_DIR=/d' .config &&
        printf '%s\n' \
            'CONFIG_DEVEL=y' \
            'CONFIG_CCACHE=y' \
            'CONFIG_CCACHE_DIR=\"$CONTAINER_REPO_DIR/.ccache\"' >> .config
    "
}

write_build_meta() {

    local release seq label

    release="$(tr -d '[:space:]' < "$REPO_DIR/version" 2>/dev/null || true)"
    seq="${BUILD_SEQ:-0}"
    label="${BUILD_LABEL:-}"

    [ -n "$release" ] || return 0

    if [ "${DRY_RUN:-0}" = "1" ]; then
        warn "DRY_RUN=1 -- not writing build metadata (seq=$seq label=${label:-none})"
        return 0
    fi

    "$SCRIPTS_DIR/write-build-meta.sh" "$OPENWRT_DIR" "$release" "$seq" "$label"
}

prepare_config() {

    local board="$1" release

    msg "Preparing configuration for $board..."

    # The diffconfigs carry CONFIG_VERSION_NUMBER, which is what ends up in
    # /etc/openwrt_release as DISTRIB_RELEASE.  It is a hand-maintained copy of
    # the `version` file, so it silently goes stale on every release -- r3's
    # images shipped reporting r2, which makes a device believe it is always one
    # release behind and re-offer the same update forever.  Stamp it from the
    # single source of truth here.
    release="$(tr -d '[:space:]' < "$REPO_DIR/version" 2>/dev/null || true)"

    # Candidate identity is separate from DISTRIB_RELEASE so the same r6 build
    # can advance through r6a/r6b/... and be promoted unchanged as r6.
    write_build_meta

    # Guarded so DRY_RUN leaves the tree untouched: without it, a dry run would
    # still replace .config with the bare diffconfig and, because the following
    # `make defconfig` is skipped, leave the tree with an unexpanded config.
    if [ "${DRY_RUN:-0}" = "1" ]; then
        warn "DRY_RUN=1 -- not copying diffconfigs/$board to openwrt/.config"
    else
        docker_exec sh -c "
            cd $CONTAINER_OPENWRT_DIR &&
            cp $CONTAINER_REPO_DIR/diffconfigs/$board .config &&
            if [ -n '$release' ]; then
                sed -i 's|^CONFIG_VERSION_NUMBER=.*|CONFIG_VERSION_NUMBER=\"$release\"|' .config
            fi
        "
        enable_ccache_config
    fi

    run_openwrt_make "make defconfig V=sc"
}

# Configure the release build: one OpenWrt multi-profile build for every
# board with one shared rootfs.  TARGET_MULTI_PROFILE selects every board's
# device profile, while TARGET_PER_DEVICE_ROOTFS is disabled so the single
# rootfs carries the union of the device packages.  Per-board boot and
# sysupgrade images still carry their own extlinux bootfs/board-id; the
# target image Makefile emits one shared -shared-squashfs-system.img.
prepare_all_config() {

    local release

    msg "Preparing multi-device shared-rootfs configuration for all boards..."

    release="$(tr -d '[:space:]' < "$REPO_DIR/version" 2>/dev/null || true)"

    write_build_meta

    if [ "${DRY_RUN:-0}" = "1" ]; then
        warn "DRY_RUN=1 -- not writing openwrt/.config"
    else
        python3 "$REPO_DIR/scripts/board-profiles.py" --root "$REPO_DIR" \
            diffconfig-all --out "$OPENWRT_DIR/.config"
        docker_exec sh -c "
            cd $CONTAINER_OPENWRT_DIR &&
            if [ -n '$release' ]; then
                sed -i 's|^CONFIG_VERSION_NUMBER=.*|CONFIG_VERSION_NUMBER=\"$release\"|' .config
            fi
        "
        enable_ccache_config
    fi

    run_openwrt_make "make defconfig V=sc"
}

# Ensure a usable .config before a selective build.
#
# With a board, rewrite .config from that board's diffconfig -- the same thing
# `build` does. Without one, reuse the .config already in the tree, which is what
# makes single-target iteration fast (no diffconfig copy, no `make defconfig`).
ensure_config() {

    local board="${1:-}"

    if [ -n "$board" ]; then
        prepare_config "$board"
        return
    fi

    if [ -f "$OPENWRT_DIR/.config" ]; then
        ok "Using the existing .config (no board given)."
        return
    fi

    die "No board given and openwrt/.config does not exist.
Usage: ./build.sh <command> [board]   -- run './build.sh list' for boards."
}




save_diffconfig() {

    ensure_prepared

    [ -n "$TMP_DIFFCONFIG" ] || {
        TMP_DIFFCONFIG="$(mktemp)"
    }

    if ! docker_exec bash -lc "
        cd $CONTAINER_OPENWRT_DIR &&
        ./scripts/diffconfig.sh
    " > "$TMP_DIFFCONFIG"; then

        rm -f "$TMP_DIFFCONFIG"
        TMP_DIFFCONFIG=""

        die "Failed to generate diffconfig."
    fi

    if cmp -s "$TMP_DIFFCONFIG" "$DIFFCONFIG_DIR/$BOARD"; then

        ok "$BOARD is already up to date."

        rm -f "$TMP_DIFFCONFIG"
        TMP_DIFFCONFIG=""

        return
    fi

    echo
    warn "Configuration changes detected."
    echo

    read -rp "Overwrite diffconfigs/$BOARD? [y/N] " reply

    case "${reply,,}" in

        y|yes)

            mv "$TMP_DIFFCONFIG" \
               "$DIFFCONFIG_DIR/$BOARD"

            TMP_DIFFCONFIG=""

            ok "Updated diffconfigs/$BOARD."
            ;;

        *)

            warn "Configuration was not saved."
            ;;

    esac

    [ -n "$TMP_DIFFCONFIG" ] && rm -f "$TMP_DIFFCONFIG"

    TMP_DIFFCONFIG=""
}



build_target() {

    local board="$1"
    local clean="${2:-0}"

###############################################################################
# Always synchronize repository sources before building.
#
# ensure_prepared handles the fast path: if the tree is already prepared for
# the current version, it runs a quick BSP sync (msm89xx/, packages/,
# package patches, compatibility fixes) without a full re-prepare.
#
###############################################################################

    ensure_prepared

    prepare_config "$board"

    if [ "$clean" -eq 1 ]; then

        run_openwrt_make "make clean V=sc"

    fi

    local jobs
    jobs="$(build_jobs)"

    run_openwrt_make "make -j$jobs V=sc"
}

# Release build: all boards in one make invocation, sharing one rootfs and
# package union.  It emits one shared system image plus each board's boot,
# sysupgrade, GPT, flasher and firmware artifacts.  Per-board recovery images
# are frozen release assets, not built from this path.
build_all_target() {

    local clean="${1:-0}"

    ensure_prepared
    prepare_all_config

    if [ "$clean" -eq 1 ]; then
        run_openwrt_make "make clean V=sc"
    fi

    # Remove per-board rootfs duplicates left by older per-board builds so the
    # output directory contains only the shared rootfs image this path emits.
    if [ "${DRY_RUN:-0}" != "1" ]; then
        rm -f "$OPENWRT_DIR/bin/targets/msm89xx/msm8916"/*-squashfs-system.img \
              "$OPENWRT_DIR/bin/targets/msm89xx/msm8916"/*-squashfs-system.img.sha256sum
    fi

    local jobs
    jobs="$(build_jobs)"

    run_openwrt_make "make -j$jobs V=sc"
}

###############################################################################
# Selective builds (kernel / single package / single kernel module)
###############################################################################

# Resolve a package name -- or an explicit package/... or feeds/... path -- to a
# make goal prefix, e.g. "package/msm8916/qrtr".
resolve_package() {

    local name="$1"
    local hit

    case "$name" in

        package/*|feeds/*)
            [ -d "$OPENWRT_DIR/$name" ] || return 1
            echo "$name"
            return 0
            ;;

    esac

    # Project packages are installed under package/msm8916/<name>.
    for hit in "package/$name" "package/msm8916/$name"; do
        if [ -d "$OPENWRT_DIR/$hit" ]; then
            echo "$hit"
            return 0
        fi
    done

    # Feed-installed symlinks, then the feed trees themselves.
    # `|| true` because an unmatched glob makes ls exit non-zero, and
    # `set -o pipefail` would otherwise abort the script. sed -n '1p' rather
    # than head -1 for the same reason (head closes the pipe early).
    hit="$( cd "$OPENWRT_DIR" && ls -d package/feeds/*/"$name" 2>/dev/null | sed -n '1p' || true )"
    if [ -n "$hit" ]; then
        echo "$hit"
        return 0
    fi

    hit="$( cd "$OPENWRT_DIR" && find feeds -maxdepth 4 -type d -name "$name" 2>/dev/null | sed -n '1p' || true )"
    if [ -n "$hit" ]; then
        echo "$hit"
        return 0
    fi

    # Base-tree packages nested below package/<name>, e.g.
    # package/network/services/dnsmasq or package/kernel/mac80211.
    hit="$( cd "$OPENWRT_DIR" && find package -maxdepth 4 -type d -name "$name" 2>/dev/null | sed -n '1p' || true )"
    if [ -n "$hit" ]; then
        echo "$hit"
        return 0
    fi

    return 1
}

# Read file paths on stdin, print "  <md5>  <path>" for each, keeping only the
# first path per distinct md5. A single build leaves identical copies in several
# places (build_dir, .pkgdir, ipkg-*, root-*); one line each is enough.
print_hashed_paths() {

    while IFS= read -r f; do

        [ -n "$f" ] || continue

        printf '%s  %s\n' \
            "$(md5sum "$f" | awk '{ print $1 }')" \
            "${f#"$OPENWRT_DIR"/}"

    done | awk '!seen[$1]++ { print "  " $0 }'
}

# Report what a selective build just produced, with md5 so the result can be
# compared against the device immediately.
report_new_artifacts() {

    local since="$1"
    local what="$2"
    local pattern="$3"
    local found

    found="$(find "$OPENWRT_DIR/build_dir" "$OPENWRT_DIR/bin" \
                  -name "$pattern" -newermt "@$since" 2>/dev/null || true)"

    [ -n "$found" ] || return 0

    echo
    msg "Built $what:"

    printf '%s\n' "$found" | print_hashed_paths
}

# Rebuild the kernel and its in-tree modules (target/linux/compile).
# This is the workhorse for driver iteration: qcom_bam_dmux is in-tree, so
# there is no narrower goal that rebuilds just it.
build_kernel() {

    local board="${1:-}"
    local start

    ensure_prepared
    ensure_config "$board"

    local jobs
    jobs="$(build_jobs)"

    start="$(date +%s)"

    run_openwrt_make "make -j$jobs target/linux/compile V=s"

    report_new_artifacts "$start" "kernel modules" "*.ko"
}

# A package is only packaged when its CONFIG_PACKAGE_<name> symbol is set:
# package-pack.mk guards the ipkg/apk target on it, so "make package/x/compile"
# compiles the code and produces nothing else.  The board diffconfig selects
# what ships in the image, and a hotfix target usually does not ship there
# (cups, km1590mf are feed-only), so a single-package publish built nothing
# and the workflow refused with "The build produced no cups-daemon .apk"
# (measured 2026-12-09).
#
# Select every package the Makefile defines -- a directory such as cups or
# km1590mf builds several -- and let `make defconfig` resolve the rest.
select_package_symbols() {

    local path="$1"
    local mk="$OPENWRT_DIR/$path/Makefile"
    local names name added=0

    [ -f "$mk" ] || return 0

    # Only the real definitions: "define Package/foo", not
    # "define Package/foo/install" or "define Package/foo/Default".
    # An external kernel module "define KernelPackage/foo" becomes the
    # package name "kmod-foo".
    names="$(
        sed -n 's/^define Package\/\([A-Za-z0-9._-]*\)$/\1/p' "$mk"
        sed -n 's/^define KernelPackage\/\([A-Za-z0-9._-]*\)$/kmod-\1/p' "$mk"
    )"
    # LuCI packages get their Package/ definition from luci.mk; the directory
    # name is the package name (nothing literal in the Makefile to grep).
    if grep -q '/luci.mk' "$mk"; then
        names="$names
$(basename "$(dirname "$mk")")"
    fi

    [ -n "$names" ] || return 0

    for name in $names; do

        grep -qx "CONFIG_PACKAGE_$name=m" "$OPENWRT_DIR/.config" 2>/dev/null && continue

        echo "CONFIG_PACKAGE_$name=m" >> "$OPENWRT_DIR/.config"
        added=1
    done

    [ "$added" = "1" ] || return 0

    run_openwrt_make "make defconfig V=sc"
}

# Build an already-resolved package path. Assumes ensure_prepared has run.
build_package_path() {

    local path="$1"
    local board="$2"
    local start

    ensure_config "$board"

    select_package_symbols "$path"

    local jobs
    jobs="$(build_jobs)"

    start="$(date +%s)"

    run_openwrt_make "make -j$jobs $path/compile V=s"

    report_new_artifacts "$start" "packages" "*.apk"
}

# Rebuild one package: ./build.sh package <name|path> [board]
build_package() {

    local name="${1:-}"
    local board="${2:-}"
    local path
    local cands

    [ -n "$name" ] ||
        die "No package given. Usage: ./build.sh package <name|path> [board]"

    ensure_prepared

    if ! path="$(resolve_package "$name")"; then

        warn "Cannot resolve package '$name'."

        cands="$( cd "$OPENWRT_DIR" &&
                  find package -maxdepth 3 -type d -name "*${name}*" 2>/dev/null |
                      sed -n '1,20p' || true )"

        if [ -n "$cands" ]; then
            echo
            echo "Candidates under openwrt/package:"
            printf '%s\n' "$cands" | sed 's/^/  /'
        fi

        die "Unknown package '$name'."
    fi

    ok "Resolved '$name' -> openwrt/$path"

    build_package_path "$path" "$board"
}

# Rebuild one kernel module: ./build.sh kmod <name> [board]
#
# Two cases, and the difference matters:
#   * an out-of-tree kmod package (package/kernel/<name> or a feed) -> build it
#   * an in-tree module, generated from the kernel config (there is no package
#     directory for it) -> only `target/linux/compile` can rebuild it, which
#     rebuilds the kernel and every in-tree module.
build_kmod() {

    local name="${1:-}"
    local board="${2:-}"
    local path
    local norm hit

    [ -n "$name" ] ||
        die "No module given. Usage: ./build.sh kmod <name> [board]"

    ensure_prepared

    if path="$(resolve_package "kmod-$name" 2>/dev/null)" ||
       path="$(resolve_package "$name" 2>/dev/null)"; then

        ok "Resolved kmod '$name' -> openwrt/$path"

        build_package_path "$path" "$board"
        return
    fi

    warn "'$name' has no package directory -- treating it as an in-tree kernel module."
    warn "The narrowest goal OpenWrt offers for one in-tree module is the kernel"
    warn "target, so this rebuilds the kernel and all in-tree modules."

    build_kernel "$board"

    # The file name rarely matches the module name (bam-dmux -> qcom_bam_dmux.ko).
    norm="${name//-/_}"

    hit="$(find "$OPENWRT_DIR/build_dir" -name "*${norm}*.ko" 2>/dev/null | sed -n '1,10p' || true)"

    if [ -n "$hit" ]; then
        echo
        msg "Module(s) matching '$name':"
        printf '%s\n' "$hit" | print_hashed_paths
    fi
}

run_menuconfig() {

    ensure_prepared

    prepare_config "$BOARD"

    docker_exec sh -c "
        cd $CONTAINER_OPENWRT_DIR && \
        make menuconfig
    "

    echo
    warn "To save this configuration permanently, run:"
    echo
    echo "    ./build.sh saveconfig $BOARD"
    echo
}


force_prepare() {

    rm -f "$OPENWRT_DIR/.builder-state"

    local version

    version="$("$OPENWRT_VERSION_SCRIPT" --current)"

    ensure_openwrt

    prepare_tree "$version"

    assert_bsp_synced
    normalize_source_mtimes

    ok "BSP install verified: live tree matches tracked sources."
}

###############################################################################
# Build helpers (shared by build / rebuild)
###############################################################################

run_builds() {

    # $1 = clean flag (0 = incremental, 1 = clean rebuild)
    # $2... = board names (or "all")
    local clean="$1"
    local verb
    shift

    verb="$([ "$clean" -eq 1 ] && echo "Rebuilding" || echo "Building")"

    [ "$#" -gt 0 ] ||
        die "No boards specified."

    # Expand "all" to every board in diffconfigs/.
    if [ "$1" = "all" ]; then

        [ "$#" -eq 1 ] ||
            die "'all' cannot be combined with individual boards."

        local boards=()

        for cfg in "$DIFFCONFIG_DIR"/*; do
            [ -f "$cfg" ] || continue
            boards+=("${cfg##*/}")
        done

        [ "${#boards[@]}" -gt 0 ] ||
            die "No board configurations found in $DIFFCONFIG_DIR"

        set -- "${boards[@]}"
    fi

    # Validate ALL boards before starting any build.
    # BOARD is a global used by check_board and build_target.
    for BOARD in "$@"; do
        check_board
    done

    # All boards are valid — start building.
    for BOARD in "$@"; do

        echo
        echo "======================================================"
        echo " $verb: $BOARD"
        echo "======================================================"
        echo

        timed build_target "$BOARD" "$clean"

        if "$REPO_DIR/build-recovery.sh" --help 2>/dev/null | grep -qw "$BOARD" &&
           awk -v b="$BOARD" '$1=="define" && $2 ~ ("Device/.*-" b "$") {f=1} f && /GPT_RECOVERY := 1/ {ok=1} $1=="endef" && f {exit} END {exit !ok}' "$REPO_DIR/msm89xx/image/msm8916.mk"; then
            rm -f "$OPENWRT_DIR/bin/targets/msm89xx/msm8916/recovery-$BOARD.img"
            if [ ! -d "$REPO_DIR/msm89xx/recovery/blobs/$BOARD" ]; then
                echo "    recovery: skipped (run msm89xx/recovery/fetch-device-blobs.sh $BOARD root@<device> first)"
            else
                rec_log=$(mktemp)
                rec_ok=0
                if "$REPO_DIR/build-recovery.sh" "$BOARD" >"$rec_log" 2>&1 &&
                   [ -f "$REPO_DIR/msm89xx/recovery/$BOARD.img" ]; then
                    cp -f "$REPO_DIR/msm89xx/recovery/$BOARD.img" \
                          "$OPENWRT_DIR/bin/targets/msm89xx/msm8916/recovery-$BOARD.img"
                    ok "Recovery image: recovery-$BOARD.img"
                    rec_ok=1
                fi
                if [ "$rec_ok" -eq 0 ]; then
                    echo "    recovery: build failed:"
                    tail -5 "$rec_log" | sed 's/^/      /'
                fi
                rm -f "$rec_log"
                if [ "$rec_ok" -eq 0 ]; then
                    echo "ERROR: recovery image failed for $BOARD" >&2
                    exit 1
                fi
            fi
        fi

    done
}

###############################################################################
# Usage
###############################################################################

usage() {

cat <<EOF

OpenWrt Build Manager

Usage:

    ./build.sh <command> [arguments]

Commands

    help
        Show this help.

    list
        List supported boards.

    version
        Show or change the configured OpenWrt version.

    image
        Build or update the Docker image.

    prepare [--force]
        Clone and prepare the OpenWrt tree.

    shell
        Open a shell inside the builder container.

    build <board> [board ...]
        Build firmware for one or more boards.
        Use "all" to build firmware for all supported boards.

    build-all
        Build all boards in one OpenWrt invocation with TARGET_MULTI_PROFILE
        and one shared rootfs (package union).  Emits one shared system image
        and per-board boot/sysupgrade/GPT/flasher/firmware artifacts.

    rebuild-all
        Clean and rebuild with the shared-rootfs build-all path.

    saveconfig <board>
        Save the current OpenWrt .config back to the board diffconfig.

    rebuild <board> [board ...]
        Clean and rebuild firmware for one or more boards.
        Use "all" to rebuild firmware for all supported boards.

    menuconfig <board>
        Run menuconfig.

    guard [--deep]
        Verify the live OpenWrt tree matches the tracked sources
        (msm89xx/, packages/). The kernel build reads the live tree,
        so a mismatch means a build from the wrong patch set.
        --deep also asks make whether the next kernel build will
        re-prepare (wiping build_dir) or be incremental.

    kernel [board]
        Rebuild only the kernel and its in-tree modules.
        Without a board, the existing .config is reused.

    package <name|path> [board]
        Rebuild only one package, e.g. "qrtr" or "package/msm8916/qrtr".

    kmod <name> [board]
        Rebuild only one kernel module. An out-of-tree kmod package is
        built directly; an in-tree module (e.g. bam-dmux) has no
        narrower goal than the kernel target.

    clean
    dirclean
    distclean
        Run the corresponding OpenWrt make target.

Environment

    DRY_RUN=1
        Print the OpenWrt make command instead of executing it.
        Works with every build command.

    BUILD_JOBS=N
        Number of parallel make jobs.  Defaults to nproc locally and
        nproc+1 in CI (CI=true).

EOF
}

###############################################################################
# Main
###############################################################################

COMMAND="${1:-help}"

# `guard` is a host-side tree check, and is most useful precisely when the build
# environment is not running, so it does not require Docker. `--deep` asks make
# inside the container, so that form does.
if [ "$COMMAND" != "guard" ] || [ "${2:-}" = "--deep" ]; then
    check_requirements
fi

case "$COMMAND" in

###############################################################################
# Help
###############################################################################

help|-h|--help)

    usage
    ;;

###############################################################################
# Boards
###############################################################################

list)

    echo
    echo "Supported boards:"
    echo

    list_boards
    ;;

###############################################################################
# OpenWrt version
###############################################################################

version)

    shift

    exec "$OPENWRT_VERSION_SCRIPT" "$@"
    ;;

###############################################################################
# Docker image
###############################################################################

image)

    timed build_image
    ;;

###############################################################################
# Prepare OpenWrt
###############################################################################

prepare)

    if [ "${2:-}" = "--force" ]; then

        timed force_prepare

    else

        timed ensure_prepared

    fi
    ;;

###############################################################################
# Guard
###############################################################################

guard)

    shift
    guard_check "$@"
    ;;

###############################################################################
# Shell
###############################################################################

shell)

    ensure_builder

    docker_exec bash
    ;;

###############################################################################
# Build
###############################################################################

build)

    shift
    run_builds 0 "$@"
    ;;

###############################################################################
# Rebuild
###############################################################################

rebuild)

    shift
    run_builds 1 "$@"
    ;;

build-all)

    timed build_all_target 0
    ;;

rebuild-all)

    timed build_all_target 1
    ;;

###############################################################################
# Selective builds
###############################################################################

kernel)

    timed build_kernel "${2:-}"
    ;;

package)

    timed build_package "${2:-}" "${3:-}"
    ;;

kmod)

    timed build_kmod "${2:-}" "${3:-}"
    ;;

###############################################################################
# Menuconfig
###############################################################################

menuconfig)

    BOARD="${2:-}"

    check_board

    timed run_menuconfig
    ;;


###############################################################################
# Save diffconfig
###############################################################################

saveconfig)

    BOARD="${2:-}"

    check_board

    timed save_diffconfig
    ;;


###############################################################################
# Cleaning
###############################################################################

clean|dirclean|distclean)

    ensure_prepared

    timed run_openwrt_make "make $COMMAND V=sc"
    ;;

###############################################################################
# Unknown command
###############################################################################

*)

    die "Unknown command '$COMMAND'. Try './build.sh help'."
    ;;

esac
