#!/usr/bin/env bash
# Offline renderer preview/self-check and controller/collector/daemon pipeline
# checks.  Compiles the real dashboard drawing code with framebuffer and time
# shims and runs preview.py and pipeline.py under bwrap.  Writes PPM images
# for the key states to tests/lcd-render/out (or PREVIEW_OUT).
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
if ! bwrap --die-with-parent --ro-bind / / --tmpfs /run -- true 2>/dev/null \
        && [ "$(id -u)" -ne 0 ] && command -v sudo >/dev/null 2>&1 \
        && sudo -n true 2>/dev/null; then
    exec sudo -n env BIN="${BIN:-}" ROOT="${ROOT:-}" \
         PREVIEW_OUT="${PREVIEW_OUT:-}" bash "$0" "$@"
fi
SRC="$ROOT/packages/lcd-dashboard/src/lcd-dashboard.c"
SRC_DIR="$ROOT/packages/lcd-dashboard/src"
BUILD="$HERE/.build"
mkdir -p "$BUILD"

if ! command -v bwrap >/dev/null 2>&1; then
	echo "bwrap is required for the offline render harness" >&2
	exit 1
fi

cc -O2 -Wall -Wextra -Werror -Wno-error=unused-result -I"$SRC_DIR" \
	"$SRC" "$HERE/fb-shim.c" "$HERE/time-shim.c" \
	-Wl,--wrap=ioctl -Wl,--wrap=time \
	-o "$BUILD/lcd-dashboard"

BIN="$BUILD/lcd-dashboard" ROOT="$ROOT" \
	PREVIEW_OUT="${PREVIEW_OUT:-$HERE/out}" \
	python3 "$HERE/preview.py"

# Self-check: removing the live call from the hidden alert condition must make
# the preview fail on the hidden call case.
MUTANT="$BUILD/lcd-dashboard-no-call-alert.c"
sed 's/if (ring \&\& !call_shown)/if (0 \&\& ring \&\& !call_shown)/' "$SRC" > "$MUTANT"
if cmp -s "$SRC" "$MUTANT"; then
	echo "mutation check did not change the renderer source" >&2
	exit 1
fi
cc -O2 -Wall -Wextra -Werror -Wno-error=unused-result -I"$SRC_DIR" \
	"$MUTANT" "$HERE/fb-shim.c" "$HERE/time-shim.c" \
	-Wl,--wrap=ioctl -Wl,--wrap=time \
	-o "$BUILD/lcd-dashboard-no-call-alert"
if BIN="$BUILD/lcd-dashboard-no-call-alert" ROOT="$ROOT" \
   PREVIEW_OUT="$BUILD/no-call-alert-out" \
   python3 "$HERE/preview.py" > "$BUILD/no-call-alert.log" 2>&1; then
	echo "mutation check failed: preview passed without the call alert" >&2
	exit 1
fi
if ! grep -q '24-hidden-call call plate' "$BUILD/no-call-alert.log"; then
	echo "mutation check failed: preview did not fail on the hidden call alert" >&2
	cat "$BUILD/no-call-alert.log" >&2
	exit 1
fi
echo "mutation check: hidden call alert fails without call_active"

BIN="$BUILD/lcd-dashboard" ROOT="$ROOT" \
	python3 "$HERE/pipeline.py"
