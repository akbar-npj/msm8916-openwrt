#!/usr/bin/env bash
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/lcd-timing.XXXXXX")
trap 'rm -rf "$TMP"' EXIT

ROOT="$ROOT" LCD_TEST_TMP="$TMP" python3 "$HERE/cases.py"
