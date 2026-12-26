#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Hardware-free guard for the MF601 LPDDR regulator fix:
#   PM8916 S3 is the input rail for the L2 LDO, which supplies the LPDDR RAM
#   (1.2 V).  The generic mainline range (1.25-1.35 V) lets the kernel pick
#   1.25 V, leaving only 50 mV of LDO headroom.  The Null-Spectra reference
#   DTB fixes S3 at 1.35 V; keep that board override in patch 889.  (The
#   6.12.112 MGLRU reclaim crash is fixed upstream from 6.12.114, which is
#   included in the 25.12.7 kernel 6.12.122.)
#
#   bash tests/mf601-s3-regulator/run.sh

set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
PATCH="$ROOT/msm89xx/patches/889-arm64-dts-qcom-add-msm8916-generic-mf601stc-v02.patch"

pass=0
fail=0
ok()  { pass=$((pass + 1)); printf '  ok   %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$*"; }

[ -r "$PATCH" ] || { echo "missing $PATCH"; exit 1; }

if grep -Fq 'pm8916_s3: s3 {' "$PATCH"; then
    ok "patch 889 overrides the PM8916 S3 regulator"
else
    bad "patch 889 has no S3 override"
fi
if grep -Fq 'regulator-min-microvolt = <1350000>;' "$PATCH" &&
   grep -Fq 'regulator-max-microvolt = <1350000>;' "$PATCH"; then
    ok "S3 is fixed at 1.35 V"
else
    bad "S3 is not fixed at 1.35 V"
fi
if grep -Fq 'LPDDR' "$PATCH"; then
    ok "S3 override documents the LPDDR L2 supply reason"
else
    bad "S3 override has no LPDDR explanation"
fi

echo
echo "Passed: $pass, Failed: $fail"
[ "$fail" -eq 0 ]
