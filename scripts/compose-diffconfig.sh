#!/bin/bash
#
# compose-diffconfig.sh
#
# Board configs are a shared base plus a small per-board delta:
#
#   msm89xx/diffconfig-common   symbols identical on every board
#   diffconfigs/<board>         only what differs for that board
#                               (the device selector, plus board-specific
#                               extras such as a Go bootstrap root or the
#                               AmneziaWG packages)
#
#   compose-diffconfig.sh compose <board>
#       Print the merged config fragment (common, then the board delta,
#       delta wins on a symbol clash) on stdout.  This is what build.sh
#       feeds to `make defconfig` as openwrt/.config.
#
#   compose-diffconfig.sh split <board> <full-diffconfig>
#       Print the delta for <board> extracted from a full diffconfig
#       (scripts/diffconfig.sh output): every config line whose symbol is
#       absent from the common file, or whose value differs from it.
#       CONFIG_VERSION_* lines are never emitted -- they are managed by
#       sync-version.sh in the common file, and build.sh stamps
#       CONFIG_VERSION_NUMBER from the repo `version` file.
#
# Runs on the host and inside the builder container (the repo is mounted
# at /repo there); paths are resolved from this script's location.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
COMMON_FILE="$REPO_DIR/msm89xx/diffconfig-common"

# Print only the last occurrence of each symbol, keeping the comment/blank
# lines that immediately precede a kept line.  Input on stdin, output on
# stdout.  Used to drop a config line overridden later in the same file.
last_wins() {
    awk '
        function is_cfg(l) { return (l ~ /^CONFIG_[A-Za-z0-9_-]+=/) || (l ~ /^# CONFIG_[A-Za-z0-9_-]+ is not set$/) }
        function sym(l,   s) {
            if (l ~ /^# CONFIG_/) { sub(/^# CONFIG_/, "", l); sub(/ is not set$/, "", l) }
            else sub(/=.*$/, "", l)
            return l
        }
        { lines[NR] = $0; if (is_cfg($0)) last[sym($0)] = NR }
        END {
            buf = ""
            for (i = 1; i <= NR; i++) {
                if (!is_cfg(lines[i])) { buf = buf lines[i] "\n"; continue }
                if (last[sym(lines[i])] == i) { printf "%s%s\n", buf, lines[i]; buf = "" }
            }
        }
    '
}

# Print the lines of stdin whose config symbol is not in the common file, or
# whose value differs from the common file.  Comment/blank lines are kept
# only when the next config line is kept.  $1 = common file.
extract_delta() {
    awk -v commonfile="$1" '
        function is_cfg(l) { return (l ~ /^CONFIG_[A-Za-z0-9_-]+=/) || (l ~ /^# CONFIG_[A-Za-z0-9_-]+ is not set$/) }
        function sym(l,   s) {
            if (l ~ /^# CONFIG_/) { sub(/^# CONFIG_/, "", l); sub(/ is not set$/, "", l) }
            else sub(/=.*$/, "", l)
            return l
        }
        BEGIN {
            while ((getline l < commonfile) > 0)
                if (is_cfg(l)) common[sym(l)] = l
            close(commonfile)
        }
        {
            if (!is_cfg($0)) { buf = buf $0 "\n"; next }
            if (sym($0) ~ /^CONFIG_VERSION(_|$)/) { buf = ""; next }
            if (!(sym($0) in common) || common[sym($0)] != $0) {
                printf "%s%s\n", buf, $0
                buf = ""
            } else {
                buf = ""
            }
        }
        END { }
    '
}

usage() {
    echo "Usage:" >&2
    echo "  $0 compose <board>" >&2
    echo "  $0 split <board> <full-diffconfig-file>" >&2
    exit 2
}

[ $# -ge 2 ] || usage
[ -f "$COMMON_FILE" ] || { echo "Missing: $COMMON_FILE" >&2; exit 1; }

case $1 in
compose)
    board=$2
    [ -n "$board" ] || usage
    board_file="$REPO_DIR/diffconfigs/$board"
    [ -f "$board_file" ] || { echo "Unknown board '$board' (no diffconfigs/$board)" >&2; exit 1; }

    # Common lines, minus any symbol the delta overrides.
    awk -v boardfile="$board_file" '
        function is_cfg(l) { return (l ~ /^CONFIG_[A-Za-z0-9_-]+=/) || (l ~ /^# CONFIG_[A-Za-z0-9_-]+ is not set$/) }
        function sym(l,   s) {
            if (l ~ /^# CONFIG_/) { sub(/^# CONFIG_/, "", l); sub(/ is not set$/, "", l) }
            else sub(/=.*$/, "", l)
            return l
        }
        BEGIN {
            while ((getline l < boardfile) > 0)
                if (is_cfg(l)) board[sym(l)] = l
            close(boardfile)
        }
        {
            if (!is_cfg($0)) { buf = buf $0 "\n"; next }
            if (!(sym($0) in board)) printf "%s%s\n", buf, $0
            buf = ""
        }
    ' "$COMMON_FILE"

    # Then the delta itself (last occurrence of a symbol wins).
    last_wins < "$board_file"
    ;;

split)
    board=$2
    full=$3
    [ -n "$board" ] || usage
    [ -f "$full" ] || { echo "No such file: $full" >&2; exit 1; }
    extract_delta "$COMMON_FILE" < "$full"
    ;;

*)
    usage
    ;;
esac
