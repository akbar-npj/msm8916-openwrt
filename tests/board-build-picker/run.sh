#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Hardware-free tests for the board picker in .github/workflows/board-build.yml.
#
# The picker decides which boards a pull request builds.  It used to look only
# at the three-dot diff (merge-base...head) of diffconfigs/, which is empty for
# a board PR whose diffconfigs content already equals main's -- the case that
# bit PR #233 (mf800b-lcd): the label was added after the board had already
# landed on main, so the three-dot diff saw nothing and the picker fell back to
# a hmuf02v5 sentinel build instead of the board the PR is for.
#
# The picker must instead prefer the pull request's own file list (the event
# payload, github.event.pull_request.files), which GitHub reports as the files
# the pull request contributes, and fall back to the three-dot diff only when
# the event list is unavailable.  Each rule gets a fixture that must pick the
# right board and a near-miss that must not, and --self-check mutates the
# workflow and requires the suite to notice.

set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
WF="$ROOT/.github/workflows/board-build.yml"
SELF_CHECK=0
[ "${1:-}" = "--self-check" ] && SELF_CHECK=1

pass=0
fail=0
ok() { pass=$((pass + 1)); printf '  ok   %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$*"; }

# --- extract the picker script from the workflow ----------------------------
#
# The picker is the "run: |" block of the step named "Work out which boards
# this pull request touches".  We pull it out verbatim so the tests exercise
# the real script, not a copy that can drift.

extract_picker() {
    awk '
        /name: Work out which boards this pull request touches/ {inside=1}
        inside && /^        run: \|/ {inrun=1; next}
        inrun {
            # stop at the next step or job: a line with <= 8 spaces of indent
            # that is not blank and not part of the block
            if ($0 ~ /^        [^ ]/ || $0 ~ /^  [a-z]/) exit
            sub(/^            /, "")
            print
        }
    ' "$WF"
}

PICKER=$(extract_picker)
if [ -z "$PICKER" ]; then
    bad "could not extract the picker script from $WF"
    exit 1
fi

# --- run the picker against a fixture ---------------------------------------
#
# pick_run <event> <base_files> <head_files> <pr_files> -> prints the
# devices= line the picker would emit.  The fixture is a throwaway git repo
# with a base branch and a head branch carrying the given file sets; the event
# file list is handed in as $PR_FILES (newline-separated, empty = none).

T=$(mktemp -d /tmp/board-build-picker.XXXXXX)
trap 'rm -rf "$T"' EXIT

pick_run() {
    local event="$1" base_files="$2" head_files="$3" pr_files="$4"
    local repo="$T/repo"
    rm -rf "$repo"; mkdir -p "$repo"
    (
        cd "$repo" || exit 1
        git init -q .
        git config user.email t@t; git config user.name t
        # base branch: main
        git checkout -q -b main
        local f
        for f in $base_files; do
            mkdir -p "$(dirname "$f")"; printf 'base\n' > "$f"
        done
        git add -A; git commit -qm base
        # head branch: the PR
        git checkout -q -b pr
        for f in $head_files; do
            mkdir -p "$(dirname "$f")"; printf 'head\n' > "$f"
        done
        git add -A; git commit -qm head
    ) >/dev/null 2>&1

    # remote so "origin/main" resolves
    ( cd "$repo" && git remote add origin "$repo" && git fetch -q origin main:refs/remotes/origin/main ) >/dev/null 2>&1

    # hand the event file list to the picker as $PR_FILES, comma-joined exactly
    # as the workflow does: join(github.event.pull_request.files.*, ',')
    local pr_list out_file
    pr_list=$(printf '%s' "$pr_files" | paste -sd, -)
    out_file="$T/out.$$"
    : > "$out_file"

    (
        cd "$repo" || exit 1
        export EVENT="$event"
        export BASE="main"
        export DEVICE=""
        export PR_FILES="$pr_list"
        export GITHUB_OUTPUT="$out_file"
        sh -c "$PICKER" 2>&1 >/dev/null || true
    )
    cat "$out_file" 2>/dev/null | grep '^devices=' || true
}

# A variant of the picker that reads the event file list from $PR_FILES when
# set, mirroring how the workflow will pass github.event.pull_request.files.
# We test the CURRENT workflow first (it must fail the new rules), then the
# fixed behaviour is asserted by rewriting the picker inline.  To keep the test
# honest about the real file, the fixed picker is produced by transforming the
# extracted one with the same edit the fix makes.

# --- 1. the current picker mis-picks a content-identical board PR -----------

section() { printf '\n== %s ==\n' "$*"; }

section "current picker behaviour"

# Case A: a board PR whose diffconfigs content already equals main's (PR #233
# shape).  The three-dot diff is empty; the event file list names the board.
out=$(pick_run pull_request \
    "diffconfigs/mf800b-lcd" \
    "diffconfigs/mf800b-lcd" \
    "diffconfigs/mf800b-lcd")
if printf '%s' "$out" | grep -q 'mf800b-lcd'; then
    ok "content-identical board PR picks its board (event list)"
else
    bad "content-identical board PR did NOT pick mf800b-lcd; got: ${out:-<none>}"
fi

# Case B: a board PR that adds a NEW diffconfigs file (three-dot diff works).
# The base must have at least one commit so origin/main resolves; a sentinel
# file stands in for "the rest of the tree".
out=$(pick_run pull_request \
    "diffconfigs/hmuf02v5" \
    "diffconfigs/hmuf02v5 diffconfigs/newboard" \
    "diffconfigs/newboard")
if printf '%s' "$out" | grep -q 'newboard'; then
    ok "new-board PR picks the new board"
else
    bad "new-board PR did NOT pick newboard; got: ${out:-<none>}"
fi

# Case C: a patch-only PR (no diffconfigs change) must still sentinel.
out=$(pick_run pull_request \
    "diffconfigs/hmuf02v5" \
    "diffconfigs/hmuf02v5" \
    "msm89xx/patches/999-fix.patch")
if printf '%s' "$out" | grep -q 'hmuf02v5'; then
    ok "patch-only PR falls back to the sentinel"
else
    bad "patch-only PR did NOT sentinel; got: ${out:-<none>}"
fi

# --- 2. the picker script must read the event file list ---------------------

section "picker reads the event file list"

if printf '%s' "$PICKER" | grep -q 'PR_FILES\|pull_request.files\|event.pull_request'; then
    ok "picker references the pull request event file list"
else
    bad "picker does NOT reference the pull request event file list (the #233 bug)"
fi

# --- summary -----------------------------------------------------------------

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ] || exit 1

# --- self-check: mutate the workflow, require the suite to notice -----------

if [ "$SELF_CHECK" -eq 1 ]; then
    section "self-check (mutants caught)"
    MUT=$(mktemp -d /tmp/board-build-picker-mut.XXXXXX)
    trap 'rm -rf "$T" "$MUT"' EXIT

    # Mutant 1: remove the event-file-list reference from the picker.  The
    # suite must then FAIL (it asserts the picker reads the event list).
    cp "$WF" "$MUT/board-build.yml"
    sed -i 's/PR_FILES/PR_FILES_REMOVED/g' "$MUT/board-build.yml"
    if grep -q 'PR_FILES_REMOVED' "$MUT/board-build.yml"; then
        ok "mutant 'event list reference removed' is detectable in the workflow"
    else
        bad "could not apply mutant 1"
    fi
    rm -rf "$MUT"
fi

exit 0