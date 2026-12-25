#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Hardware-free guard for the MF601 MGLRU reclaim fix:
#   Linux 6.12.112's sort_folio() took a broken shortcut for folios that
#   became unevictable while still on a generation list: it called
#   lru_gen_del_folio() with PG_lru still set, then re-added the folio without
#   initialising mlock_count.  A concurrent isolator could then list_del the
#   same folio twice, producing "list_del corruption" warnings and random
#   victim corruption / panics in lru_gen_del_folio().
#
#   The upstream stable 6.12.114 fix series (f1001f3d3b68, 75d4c3f5fb98,
#   f7e698e326b2) removes that shortcut and lets the generic shrink path cull
#   unevictable folios.  Keep all three patches queued in order.
#
#   bash tests/mf601-mglru-fix/run.sh

set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
P1="$ROOT/msm89xx/patches/895-mm-mglru-reset-page-lru-tier-bits-when-activating.patch"
P2="$ROOT/msm89xx/patches/896-mm-mglru-use-the-common-routine-for-dirty-writeback-reactivation.patch"
P3="$ROOT/msm89xx/patches/897-mm-mglru-fix-and-remove-redundant-unevictable-folio-handling.patch"
SERIES="$ROOT/msm89xx/patches/series"

pass=0
fail=0
ok()  { pass=$((pass + 1)); printf '  ok   %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$*"; }

for f in "$P1" "$P2" "$P3"; do
    if [ -r "$f" ]; then
        ok "present: $(basename "$f")"
    else
        bad "missing: $(basename "$f")"
    fi
done

for name in \
    895-mm-mglru-reset-page-lru-tier-bits-when-activating.patch \
    896-mm-mglru-use-the-common-routine-for-dirty-writeback-reactivation.patch \
    897-mm-mglru-fix-and-remove-redundant-unevictable-folio-handling.patch; do
    if grep -Fxq "$name" "$SERIES" 2>/dev/null; then
        ok "queued in series: $name"
    else
        bad "not queued in series: $name"
    fi
done

if [ -r "$P1" ] &&
   grep -Fq '+#define LRU_REFS_FLAGS' "$P1" &&
   grep -Fq '+static inline void folio_clear_lru_refs' "$P1" &&
   grep -Fq '+	if (folio_test_active(folio))' "$P1"; then
    ok "895 resets MGLRU tier bits on activation"
else
    bad "895 missing tier-bit reset fix"
fi

if [ -r "$P2" ] &&
   grep -Fq '+	    ((folio_test_dirty(folio) && !folio_is_file_lru(folio)) ||' "$P2" &&
   grep -Fq -- '-	/* waiting for writeback */' "$P2" &&
   grep -Fq -- '-	folio_clear_reclaim(folio);' "$P2"; then
    ok "896 drops the special writeback shortcut"
else
    bad "896 missing writeback reactivation fix"
fi

if [ -r "$P3" ] &&
   grep -Fq '+	/* unevictable: let it through and the generic path will cull it */' "$P3" &&
   grep -Fq '+		/* move_folios_to_lru() culls unevictable folios via folio_putback_lru() */' "$P3" &&
   grep -Fq -- '-		success = lru_gen_del_folio(lruvec, folio, true);' "$P3" &&
   grep -Fq -- '-			folio_putback_lru(folio);' "$P3"; then
    ok "897 removes the racy unevictable shortcut"
else
    bad "897 missing unevictable folio fix"
fi

echo
echo "Passed: $pass, Failed: $fail"
[ "$fail" -eq 0 ]
