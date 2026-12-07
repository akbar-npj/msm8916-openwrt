#!/usr/bin/env bash
# Tests for packages/ghostscript/files/pdftoraster.
#
# The filter's only job is to turn the CUPS option string into Ghostscript
# arguments, so the suite replaces gs with a stub that records argv.  No
# Ghostscript, no PDF and no printer are involved.
#
#   bash tests/km1590mf/run.sh [--self-check]
#
# --self-check mutates the filter and requires the suite to notice.

set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
SHIM="${PDFTORASTER:-$ROOT/packages/ghostscript/files/pdftoraster}"

PASS=0
FAIL=0

ok()  { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; return 0; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$1"; [ $# -gt 1 ] && printf '       %s\n' "$2"; return 0; }

setup() {
    TMP="$(mktemp -d)"
    trap 'rm -rf "$TMP"' EXIT
    mkdir -p "$TMP/bin"
    ARGS="$TMP/args"
    cat > "$TMP/bin/gs" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" > "$ARGS"
exit 0
EOF
    chmod +x "$TMP/bin/gs"
    : > "$TMP/in.ps"
}

# run <copies> <options> [shim]
run() {
    : > "$ARGS"
    GS="$TMP/bin/gs" ARGS="$ARGS" sh "${3:-$SHIM}" 1 user test "$1" "$2" "$TMP/in.ps" \
        >/dev/null 2>&1
}

has() { grep -qxF -- "$1" "$ARGS"; }

t_defaults() {
    run 1 ""
    has "-r600"                 && ok "default resolution is 600"      || bad "default resolution is 600" "$(cat "$ARGS")"
    has "-dDEVICEWIDTHPOINTS=595"  && ok "default width is A4"         || bad "default width is A4"
    has "-dDEVICEHEIGHTPOINTS=842" && ok "default height is A4"        || bad "default height is A4"
    has "-scupsPageSizeName=A4" && ok "default page name is A4"        || bad "default page name is A4"
    has "-dNumCopies=1"         && ok "default copies is 1"            || bad "default copies is 1"
    has "-dFIXEDMEDIA"          && ok "the page size is enforced"      || bad "the page size is enforced"
    has "-dcupsBitsPerColor=1"  && ok "1 bit per colour"               || bad "1 bit per colour"
    has "-dcupsColorSpace=3"    && ok "black colour space"             || bad "black colour space"
}

t_letter_300() {
    run 1 "PageSize=Letter Resolution=300dpi"
    has "-r300"                  && ok "resolution is taken from the option" || bad "resolution is taken from the option"
    has "-dDEVICEWIDTHPOINTS=612"  && ok "Letter width"                || bad "Letter width"
    has "-dDEVICEHEIGHTPOINTS=792" && ok "Letter height"               || bad "Letter height"
    has "-scupsPageSizeName=Letter" && ok "Letter page name"           || bad "Letter page name"
}

t_duplex() {
    run 1 "Duplex=DuplexNoTumble"
    has "-dDuplex=true" && ok "duplex option becomes Duplex=true" || bad "duplex option becomes Duplex=true"
    run 1 "Duplex=None"
    has "-dDuplex=false" && ok "None becomes Duplex=false" || bad "None becomes Duplex=false"
}

t_tray_media() {
    run 1 "InputSlot=MPTray MediaType=THICK"
    has "-dMediaPosition=4" && ok "MP tray maps to position 4" || bad "MP tray maps to position 4"
    has "-sMediaType=THICK" && ok "media type is passed through" || bad "media type is passed through"
    run 1 "InputSlot=Tray1"
    has "-dMediaPosition=1" && ok "tray 1 maps to position 1" || bad "tray 1 maps to position 1"
}

t_economode() {
    run 1 "brlaserEconomode=True"
    has "-dcupsInteger10=1" && ok "economode on sets cupsInteger10" || bad "economode on sets cupsInteger10"
    run 1 "brlaserEconomode=False"
    has "-dcupsInteger10=0" && ok "economode off clears cupsInteger10" || bad "economode off clears cupsInteger10"
}

t_copies() {
    run 3 ""
    has "-dNumCopies=3" && ok "copies argument reaches the device" || bad "copies argument reaches the device"
}

t_unknown_page() {
    run 1 "PageSize=NoSuchSize"
    has "-scupsPageSizeName=A4" && ok "an unknown page size falls back to A4" || bad "an unknown page size falls back to A4"
    has "-dDEVICEWIDTHPOINTS=595" && ok "unknown page size uses A4 geometry" || bad "unknown page size uses A4 geometry"
}

t_missing_gs() {
    if GS="$TMP/bin/does-not-exist" sh "$SHIM" 1 user test 1 "" "$TMP/in.ps" \
        >/dev/null 2>"$TMP/err"; then
        bad "a missing gs is an error"
    else
        grep -q "not found" "$TMP/err" && ok "a missing gs is an error" \
            || bad "a missing gs is an error" "$(cat "$TMP/err")"
    fi
}

self_check() {
    local mutant="$TMP/pdftoraster.mutant" failed=0

    # 1. Drop -dFIXEDMEDIA: the page would follow the PDF instead of the PPD.
    sed 's/ -dFIXEDMEDIA//' "$SHIM" > "$mutant"
    if run 1 "" "$mutant"; has "-dFIXEDMEDIA"; then
        echo "  FAIL mutant 'no FIXEDMEDIA' was not caught"; failed=1
    else
        echo "  ok   mutant 'no FIXEDMEDIA' caught"
    fi

    # 2. Break the A4 lookup: every page becomes Letter-sized.
    sed 's/A4)         w=595; h=842/A4)         w=612; h=792/' "$SHIM" > "$mutant"
    if run 1 "" "$mutant"; has "-dDEVICEWIDTHPOINTS=595"; then
        echo "  FAIL mutant 'wrong A4 geometry' was not caught"; failed=1
    else
        echo "  ok   mutant 'wrong A4 geometry' caught"
    fi

    # 3. Ignore the copies argument.
    sed 's/^copies=.*/copies=1/' "$SHIM" > "$mutant"
    if run 3 "" "$mutant"; has "-dNumCopies=3"; then
        echo "  FAIL mutant 'copies ignored' was not caught"; failed=1
    else
        echo "  ok   mutant 'copies ignored' caught"
    fi

    rm -f "$mutant"
    [ "$failed" -eq 0 ] && echo "self-check: every mutant was caught" ||
        echo "self-check: at least one mutant survived"
    return "$failed"
}

if [ "${1:-}" = "--self-check" ]; then
    setup
    self_check
    exit $?
fi

printf 'km1590mf\n'
setup
for t in t_defaults t_letter_300 t_duplex t_tray_media t_economode t_copies \
         t_unknown_page t_missing_gs; do
    printf '%s\n' "${t#t_}"
    "$t"
done
printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
