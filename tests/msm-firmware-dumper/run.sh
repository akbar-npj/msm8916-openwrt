#!/usr/bin/env bash
# Tests for packages/msm-firmware-dumper/files/msm-firmware-dumper.sh.
#
# The dumper runs at first boot against the stock partitions and is the only
# thing that puts the baseband firmware into /lib/firmware, so its failure
# modes matter: a wrong partition guess or a half-copied set leaves a device
# that boots and then has no modem, with a marker that stops it ever retrying.
#
# It cannot run without root, so the suite runs it inside a private mount
# namespace (unshare -rm, or -m under sudo where CLONE_NEWUSER is restricted)
# with:
#   * /tmp bind-mounted to a fixture, so the staging tree and the mount points
#     land in the temp directory;
#   * FW_DIR and PARTLABEL_DIR pointed at fixtures, so the suite does not
#     depend on the host having /lib/firmware or /dev/disk/by-partlabel --
#     neither of which a CI runner is guaranteed to have;
#   * a stub `mount` that "mounts" a partition by copying a fixture tree.
# No device, no root, no block devices touched.
#
#   bash tests/msm-firmware-dumper/run.sh [--self-check]
#
# --self-check requires the unmutated suite to pass, then weakens the
# completeness check in a copy of the script and requires the suite to notice.

set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
DUMPER="${DUMPER:-$ROOT/packages/msm-firmware-dumper/files/msm-firmware-dumper.sh}"

PASS=0
FAIL=0

ok()  { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; return 0; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$1"; [ $# -gt 1 ] && printf '       %s\n' "$2"; return 0; }

# ---- namespace -----------------------------------------------------------
# The dumper mounts partitions, so it needs root inside a private mount
# namespace.  An unprivileged user+mount namespace (unshare -rm) is the normal
# way to get that without a password.  Ubuntu 24.04 restricts CLONE_NEWUSER
# (kernel.apparmor_restrict_unprivileged_userns=1), which would turn the whole
# suite into a SKIP on a CI runner -- a silent SKIP is worse than no step at
# all, because it reports green while testing nothing.  When -rm is refused,
# re-exec under sudo (passwordless on the runners) and use a plain mount
# namespace instead.
if ! unshare -rm true 2>/dev/null && [ "$(id -u)" -ne 0 ] \
        && command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
    exec sudo -n env ${DUMPER:+DUMPER="$DUMPER"} bash "$0" "$@"
fi

if [ "$(id -u)" -eq 0 ]; then
    NS=(unshare -m)
else
    NS=(unshare -rm)
fi

# ---- self-check ----------------------------------------------------------
if [ "${1:-}" = "--self-check" ]; then
    [ -f "$DUMPER" ] || { echo "self-check: dumper not found" >&2; exit 1; }
    TMPSC="$(mktemp -d /var/tmp/msm-dumper-sc.XXXXXX)"
    trap 'rm -rf "$TMPSC"' EXIT
    # The unmutated suite must pass first.  Without this, a suite that fails
    # for any reason at all -- a missing namespace, a broken fixture -- would
    # "catch" every mutant and report green while asserting nothing.
    if ! bash "$0" --no-self-check >"$TMPSC/base" 2>&1; then
        echo "self-check: the unmutated suite does not pass" >&2
        cat "$TMPSC/base" >&2
        exit 1
    fi
    echo "self-check: baseline passes ($(tail -n 1 "$TMPSC/base"))"
    # Drop wcnss.mdt from the required set: the "incomplete set" case must then
    # stop failing, which is exactly what this suite is here to catch.
    sed 's/for f in mba.mbn modem.mdt wcnss.mdt; do/for f in mba.mbn modem.mdt; do/' \
        "$DUMPER" > "$TMPSC/dumper.sh"
    if cmp -s "$DUMPER" "$TMPSC/dumper.sh"; then
        echo "self-check: mutation did not apply" >&2
        exit 1
    fi
    if DUMPER="$TMPSC/dumper.sh" bash "$0" --no-self-check >"$TMPSC/out" 2>&1; then
        echo "self-check: the mutant was NOT caught" >&2
        cat "$TMPSC/out" >&2
        exit 1
    fi
    echo "self-check: mutant caught"
    exit 0
fi

# ---- preconditions -------------------------------------------------------
[ -f "$DUMPER" ] || { echo "dumper not found: $DUMPER" >&2; exit 1; }
if ! "${NS[@]}" true 2>/dev/null; then
    # A skip in CI would report green while testing nothing, so fail there.
    if [ -n "${CI:-}" ]; then
        echo "FAIL: no mount namespace available in CI" >&2
        exit 1
    fi
    echo "SKIP: no mount namespace available (unshare -rm refused, no sudo)"
    exit 0
fi
MNT="$(command -v mount)" || { echo "SKIP: no mount binary"; exit 0; }

# Outside /tmp: the script runs with /tmp bind-mounted to a fixture, which
# would hide anything we kept there.
TMP="$(mktemp -d /var/tmp/msm-dumper-test.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$TMP/bin" "$TMP/fixtures"

# ---- stub mount ----------------------------------------------------------
# "Mount" a partition by copying its fixture into the mount point.  The
# argument list varies (-t vfat -o ro ...), so only the last argument (the
# mount point) is used.
cat > "$TMP/bin/mount" <<'EOF'
#!/bin/bash
dst="${@: -1}"
case "$dst" in
    */msmfw/modem)   cp -a "$STUB_FIXTURES/modem/." "$dst/" ;;
    */msmfw/persist) cp -a "$STUB_FIXTURES/persist/." "$dst/" ;;
    *) exit 1 ;;
esac
EOF
printf '#!/bin/sh\nexit 0\n' > "$TMP/bin/umount"
chmod +x "$TMP/bin/mount" "$TMP/bin/umount"

# ---- fixtures ------------------------------------------------------------
make_fixture() {   # $1 = name, $2... = files to omit
    local name="$1"; shift
    local f="$TMP/fixtures/$name"
    mkdir -p "$f/modem/image/wlan/prima" "$f/persist"
    for base in mba.mbn modem.mdt modem.b00 modem.b01 wcnss.mdt; do
        printf '%s\n' "$base" > "$f/modem/$base"
    done
    for base in WCNSS_qcom_wlan_nv.bin WCNSS_cfg.dat WCNSS_qcom_cfg.ini; do
        printf '%s\n' "$base" > "$f/modem/image/wlan/prima/$base"
    done
    local skip
    for skip in "$@"; do
        find "$f" -name "$skip" -delete
    done
}

make_fixture complete
make_fixture no_wcnss wcnss.mdt
make_fixture no_wlan WCNSS_qcom_wlan_nv.bin WCNSS_cfg.dat WCNSS_qcom_cfg.ini

# ---- runner --------------------------------------------------------------
run_dumper() {   # $1 = fixture, $2 = 1 if partition labels exist, $3 = pre-seed file
    rm -rf "$TMP/fw" "$TMP/tmp" "$TMP/partlabel"
    mkdir -p "$TMP/fw" "$TMP/tmp" "$TMP/partlabel"
    if [ -n "${3:-}" ]; then
        mkdir -p "$(dirname "$TMP/fw/$3")"
        printf 'stale\n' > "$TMP/fw/$3"
    fi
    if [ "$2" = 1 ]; then
        : > "$TMP/partlabel/modem"
        : > "$TMP/partlabel/persist"
    fi
    "${NS[@]}" --propagation private /bin/sh -c "
        $MNT --bind '$TMP/tmp' /tmp || exit 90
        PATH=\"$TMP/bin:\$PATH\" STUB_FIXTURES='$TMP/fixtures/$1' \
            FW_DIR='$TMP/fw' PARTLABEL_DIR='$TMP/partlabel' sh '$DUMPER'
    "
    return $?
}

# ---- 1. a complete set is installed and marked ---------------------------
echo "complete set"
run_dumper complete 1; rc=$?
[ "$rc" = 0 ] && ok "exit 0" || bad "exit 0" "rc=$rc"
[ -f "$TMP/fw/DUMPED" ] && ok "marker written" || bad "marker written"
[ -f "$TMP/fw/modem.mdt" ] && ok "modem.mdt installed" || bad "modem.mdt installed"
[ -f "$TMP/fw/wcnss.mdt" ] && ok "wcnss.mdt installed" || bad "wcnss.mdt installed"
[ -f "$TMP/fw/wlan/prima/WCNSS_qcom_wlan_nv.bin" ] \
    && ok "WLAN calibration installed" || bad "WLAN calibration installed"
if [ -f "$TMP/fw/DUMPED.manifest" ]; then
    n=$(grep -c '^[0-9a-f]\{32\}  ' "$TMP/fw/DUMPED.manifest")
    [ "$n" = 6 ] && ok "manifest lists 6 hashed files" || bad "manifest lists 6 hashed files" "found $n"
    grep -q "^source_modem=$TMP/partlabel/modem\$" "$TMP/fw/DUMPED.manifest" \
        && ok "manifest records the source partition" || bad "manifest records the source partition"
else
    bad "manifest written"
fi

# ---- 2. an incomplete set is refused, and nothing is installed -----------
echo "incomplete set (no wcnss.mdt)"
run_dumper no_wcnss 1; rc=$?
[ "$rc" != 0 ] && ok "non-zero exit" || bad "non-zero exit" "rc=$rc"
[ ! -f "$TMP/fw/DUMPED" ] && ok "no marker" || bad "no marker"
[ ! -f "$TMP/fw/modem.mdt" ] && ok "nothing installed" || bad "nothing installed"

# ---- 3. no partition labels means no guessing ---------------------------
echo "no partition labels"
run_dumper complete 0; rc=$?
[ "$rc" != 0 ] && ok "non-zero exit" || bad "non-zero exit" "rc=$rc"
[ ! -f "$TMP/fw/DUMPED" ] && ok "no marker" || bad "no marker"
grep -q 'mmcblk0p1' "$DUMPER" && bad "no numeric partition fallback" "mmcblk0p1 still in the script" \
    || ok "no numeric partition fallback"

# ---- 4. missing WLAN calibration warns but still completes --------------
echo "missing WLAN calibration"
run_dumper no_wlan 1; rc=$?
[ "$rc" = 0 ] && ok "exit 0 (modem firmware is what matters)" || bad "exit 0" "rc=$rc"
[ -f "$TMP/fw/DUMPED" ] && ok "marker written" || bad "marker written"
[ ! -f "$TMP/fw/wlan/prima/WCNSS_qcom_wlan_nv.bin" ] && ok "no WLAN file invented" \
    || bad "no WLAN file invented"

# ---- 5. a stale file in /lib/firmware is not merged into the manifest ----
# The install merges rather than purges (other firmware lives in that
# directory), so a blob left by an earlier run survives; the manifest must
# describe only what this run installed, or it would vouch for the stale one.
echo "stale file in the target"
run_dumper no_wlan 1 wlan/prima/WCNSS_qcom_wlan_nv.bin; rc=$?
[ "$rc" = 0 ] && ok "exit 0" || bad "exit 0" "rc=$rc"
[ -f "$TMP/fw/wlan/prima/WCNSS_qcom_wlan_nv.bin" ] \
    && ok "stale file left in place (install merges)" || bad "stale file left in place"
grep -q 'WCNSS_qcom_wlan_nv.bin' "$TMP/fw/DUMPED.manifest" \
    && bad "manifest does not vouch for the stale file" || ok "manifest does not vouch for the stale file"

# ---- summary -------------------------------------------------------------
printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
