#!/usr/bin/env bash
# Capture the live device framebuffer over SSH without a camera.
#
# Usage:
#   SSH_OPTS="-o BindInterface=enp22s0u3i2 -o UserKnownHostsFile=kb -o HostKeyAlias=h" \
#     device-shot.sh [target] [remote_fb] [out.ppm]
#
# Defaults: target root@192.168.1.1, remote /dev/fb0, output shot.ppm.
# The remote framebuffer is 128x128 BGRA, 65536 bytes (st7735rdrmfb).
set -euo pipefail

TARGET="${1:-root@192.168.1.1}"
SRC="${2:-/dev/fb0}"
OUT="${3:-shot.ppm}"
RAW="${OUT%.ppm}.raw"

# Intentional word splitting for SSH_OPTS (extra -o options).
# shellcheck disable=SC2086
ssh ${SSH_OPTS:-} "$TARGET" "dd if='$SRC' bs=65536 count=1 2>/dev/null" > "$RAW"

python3 - "$RAW" "$OUT" <<'PY'
import pathlib
import sys

raw_path, out_path = sys.argv[1], sys.argv[2]
data = pathlib.Path(raw_path).read_bytes()
if len(data) != 65536:
    sys.exit(f"expected 65536 BGRA bytes, got {len(data)}")
ppm = bytearray(b"P6\n128 128\n255\n")
for i in range(0, len(data), 4):
    b, g, r, _a = data[i:i + 4]
    ppm.extend((r, g, b))
pathlib.Path(out_path).write_bytes(ppm)
print(out_path)
PY
