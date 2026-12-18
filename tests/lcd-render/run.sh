#!/usr/bin/env bash
# Offline renderer preview/self-check and controller/collector/daemon pipeline
# checks.  Compiles the real dashboard drawing code with framebuffer and time
# shims and runs preview.py and pipeline.py under bwrap.  Writes PPM images
# for the key states to tests/lcd-render/out (or PREVIEW_OUT).
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
SRC="$ROOT/packages/lcd-dashboard/src/lcd-dashboard.c"
BUILD="$HERE/.build"
mkdir -p "$BUILD"

if ! command -v bwrap >/dev/null 2>&1; then
	echo "bwrap is required for the offline render harness" >&2
	exit 1
fi

cc -O2 -Wall -Wextra -Werror \
	"$SRC" "$HERE/fb-shim.c" "$HERE/time-shim.c" \
	-Wl,--wrap=ioctl -Wl,--wrap=time \
	-o "$BUILD/lcd-dashboard"

BIN="$BUILD/lcd-dashboard" ROOT="$ROOT" \
	PREVIEW_OUT="${PREVIEW_OUT:-$HERE/out}" \
	python3 "$HERE/preview.py"

BIN="$BUILD/lcd-dashboard" ROOT="$ROOT" \
	python3 "$HERE/pipeline.py"
