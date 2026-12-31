#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Tests for the power-button LCD SMS / missed-call reader.
#
#   bash tests/lcd-reader/run.sh

set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
exec python3 "$HERE/check.py" "$ROOT"
