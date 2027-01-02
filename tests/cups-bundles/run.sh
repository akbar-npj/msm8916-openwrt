#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Static checks for the printer-bundle metapackages:
#   cups-print-server        shared CUPS print-server base
#   cups-printer-km1590mf    full print/scan bundle for the 1590MF family
#
#   bash tests/cups-bundles/run.sh [--self-check]

set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
CUPS_MK="${CUPS_MK:-$ROOT/packages/cups/Makefile}"
SERVER_MK="${SERVER_MK:-$ROOT/packages/cups-print-server/Makefile}"
KM_MK="${KM_MK:-$ROOT/packages/km1590mf/Makefile}"
WF="${WF:-$ROOT/.github/workflows/build-and-release.yml}"
EXTRA="${EXTRA:-$ROOT/scripts/ci-extra-packages.py}"
DOC="${DOC:-$ROOT/Docs/Printing.md}"
LUCI_JS="${LUCI_JS:-$ROOT/packages/luci-app-cups/htdocs/luci-static/resources/view/cups/overview.js}"
LUCI_ACL="${LUCI_ACL:-$ROOT/packages/luci-app-cups/root/usr/share/rpcd/acl.d/luci-app-cups.json}"

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$1"; }

pkg_block() {
    awk -v p="$2" '$0 == "define Package/" p { f = 1 } f { print } f && /^endef/ { exit }' "$1"
}

check_block() {
    local label="$1" file="$2" pkg="$3" block flat
    block="$(pkg_block "$file" "$pkg")"
    if [ -n "$block" ]; then
        ok "$label defines $pkg"
    else
        bad "$label defines $pkg"
        return
    fi
    flat="$(printf '%s\n' "$block" | awk '
        { if (sub(/\\$/, "")) { printf "%s ", $0; next } print }')"
    shift 3
    local dep
    for dep in "$@"; do
        if printf '%s\n' "$flat" | grep -qE "^[[:space:]]*DEPENDS:=.*\\+$dep([[:space:]]|$)"; then
            ok "$pkg depends on $dep"
        else
            bad "$pkg depends on $dep"
        fi
    done
    if grep -qE "BuildPackage,$pkg\\)" "$file"; then
        ok "$pkg is built"
    else
        bad "$pkg is built"
    fi
    # OpenWrt silently skips a package whose install section is empty, so a
    # metapackage with no install commands never produces an .apk.
    if awk -v p="$pkg" '
        $0 == "define Package/" p "/install" { f = 1; next }
        f && /^endef/ { exit }
        f && $0 !~ /^[[:space:]]*$/ { found = 1 }
        END { exit !found }
    ' "$file"; then
        ok "$pkg install section is non-empty"
    else
        bad "$pkg install section is non-empty"
    fi
}

run_suite() {
    echo "== cups bundles =="
    check_block "cups-print-server Makefile" "$SERVER_MK" cups-print-server \
        cups-daemon cups-client ghostscript luci-app-cups \
        tailscale luci-app-tailscale-community
    if grep -qE '^[[:space:]]*define Package/cups-print-server$' "$CUPS_MK"; then
        bad "cups Makefile does not define cups-print-server (avoids cups <-> ghostscript build cycle)"
    else
        ok "cups Makefile does not define cups-print-server (avoids cups <-> ghostscript build cycle)"
    fi
    check_block "km1590mf Makefile" "$KM_MK" cups-printer-km1590mf \
        cups-print-server km1590mf km1590mf-sane km1590mf-escl sane-frontends

    local step
    step="$(awk '/Compile Extra Packages/{f=1} f{print} f && /^      - name: / && !/Compile Extra Packages/{exit}' "$WF")"
    local name
    for name in cups-print-server cups-printer-km1590mf sane-frontends; do
        if printf '%s\n' "$step" | grep -q 'ci-extra-packages.py' &&
           grep -qE "(^|[[:space:]\"])$name([[:space:]\"\\\\]|$)" "$EXTRA"; then
            ok "CI selects $name"
        else
            bad "CI selects $name"
        fi
    done
    if grep -qF 'package/feeds/packages/sane-backends' "$EXTRA"; then
        ok "CI compiles the SANE frontends package"
    else
        bad "CI compiles the SANE frontends package"
    fi
    if grep -qF 'apk add cups-printer-km1590mf' "$DOC"; then
        ok "Docs/Printing.md gives the one-package install"
    else
        bad "Docs/Printing.md gives the one-package install"
    fi
    if grep -qF 'cups-printer-<family>' "$DOC"; then
        ok "Docs/Printing.md documents the bundle naming convention"
    else
        bad "Docs/Printing.md documents the bundle naming convention"
    fi
    if grep -qF 'cups-printer-' "$LUCI_JS" &&
       grep -qF 'list-available' "$LUCI_JS" &&
       grep -qF "'checked': true" "$LUCI_JS"; then
        ok "LuCI discovers printer bundles and checks all components by default"
    else
        bad "LuCI discovers printer bundles and checks all components by default"
    fi
    if grep -qF 'package-manager-call list-available' "$LUCI_ACL" &&
       grep -qF 'package-manager-call install' "$LUCI_ACL"; then
        ok "LuCI ACL allows bundle discovery and installation"
    else
        bad "LuCI ACL allows bundle discovery and installation"
    fi
    echo
    printf '%d passed, %d failed\n' "$PASS" "$FAIL"
    [ "$FAIL" -eq 0 ]
}

if [ "${1:-}" = "--self-check" ]; then
    echo "== self-check =="
    run_suite || exit 1
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT
    cp "$CUPS_MK" "$tmp/cups.mk"
    cp "$SERVER_MK" "$tmp/server.mk"
    cp "$KM_MK" "$tmp/km.mk"
    cp "$WF" "$tmp/tests.yml"
    cp "$EXTRA" "$tmp/extra.py"
    cp "$DOC" "$tmp/printing.md"
    cp "$LUCI_JS" "$tmp/overview.js"
    cp "$LUCI_ACL" "$tmp/acl.json"
    failed=0

    sed 's/+cups-print-server//' "$KM_MK" > "$tmp/km-no-base.mk"
    if CUPS_MK="$tmp/cups.mk" SERVER_MK="$tmp/server.mk" KM_MK="$tmp/km-no-base.mk" WF="$tmp/tests.yml" EXTRA="$tmp/extra.py" DOC="$tmp/printing.md" \
        LUCI_JS="$tmp/overview.js" LUCI_ACL="$tmp/acl.json" \
        bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'bundle drops the CUPS base' was not caught"
        failed=1
    else
        echo "  ok   mutant 'bundle drops the CUPS base' caught"
    fi

    sed 's/ +km1590mf-escl//' "$KM_MK" > "$tmp/km-no-escl.mk"
    if CUPS_MK="$tmp/cups.mk" SERVER_MK="$tmp/server.mk" KM_MK="$tmp/km-no-escl.mk" WF="$tmp/tests.yml" EXTRA="$tmp/extra.py" DOC="$tmp/printing.md" \
        LUCI_JS="$tmp/overview.js" LUCI_ACL="$tmp/acl.json" \
        bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'bundle drops the eSCL scanner' was not caught"
        failed=1
    else
        echo "  ok   mutant 'bundle drops the eSCL scanner' caught"
    fi

    sed 's/"cups-printer-km1590mf", //' "$EXTRA" > "$tmp/extra-no-bundle.py"
    if CUPS_MK="$tmp/cups.mk" SERVER_MK="$tmp/server.mk" KM_MK="$tmp/km.mk" WF="$tmp/tests.yml" EXTRA="$tmp/extra-no-bundle.py" DOC="$tmp/printing.md" \
        LUCI_JS="$tmp/overview.js" LUCI_ACL="$tmp/acl.json" \
        bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'CI skips the printer bundle' was not caught"
        failed=1
    else
        echo "  ok   mutant 'CI skips the printer bundle' caught"
    fi

    [ "$failed" -eq 0 ] && echo "self-check passed" || echo "self-check failed"
    exit "$failed"
fi

run_suite
