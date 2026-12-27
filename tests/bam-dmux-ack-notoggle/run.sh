#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Hardware-free test for the BAM-DMUX no-ACK-toggle PC-down reconcile patch
# (msm89xx/patches/895-bam-dmux-ack-notoggle-pc-reconcile.patch).
#
# The patch adds bam_dmux_reconcile_pc_down(): when a resume vote ACK never
# arrives and the live PC pin is already low while pc_state is cached high,
# process the missed down transition (quiesce channels + acknowledge the
# deassert) so the modem's A2 handshake is not left waiting.  Down-only: it
# must never allocate channels.
#
# This test extracts the helper from the patch, compiles it against small
# mocks and checks the down-only behaviour, plus the timeout-branch wiring.
#
#   bash tests/bam-dmux-ack-notoggle/run.sh [--self-check]

set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
PATCH="${BAM_DMUX_PATCH:-$ROOT/msm89xx/patches/895-bam-dmux-ack-notoggle-pc-reconcile.patch}"
SERIES="$ROOT/msm89xx/patches/series"
SELF_CHECK=0
[ "${1:-}" = "--self-check" ] && SELF_CHECK=1

pass=0
fail=0
ok()  { pass=$((pass + 1)); printf '  ok   %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$*"; }

[ -r "$PATCH" ] || { echo "missing $PATCH"; exit 1; }
if grep -Fxq '895-bam-dmux-ack-notoggle-pc-reconcile.patch' "$SERIES"; then
	ok "patch is queued in series"
else
	bad "patch is not queued in series"
fi

# --- source-invariant checks on the patch --------------------------------
have() {
	if grep -Fq -- "$1" "$PATCH"; then ok "patch has: $1"; else bad "patch missing: $1"; fi
}
have 'static bool bam_dmux_reconcile_pc_down(struct bam_dmux *dmux)'
have 'bam_dmux_reconcile_pc_down(dmux);'
have 'bam_dmux_pc_ack(dmux);'
have 'bam_dmux_pm_quiesce(dmux);'
have 'bam_dmux_power_off(dmux);'
have 'reconciled missed PC down transition without ACK'
if grep -Fq 'bam_dmux_power_on' "$PATCH" || grep -Fq 'bam_dmux_pm_restart' "$PATCH"; then
	bad "helper must be down-only (allocates channels)"
else
	ok "helper is down-only (no channel allocation)"
fi
if grep -Fq '!bam_dmux_pc_line_asserted(dmux)' "$PATCH"; then
	ok "only acts on confirmed PC low"
else
	bad "does not require confirmed PC low"
fi

# --- extract the added helper and mock-test it ---------------------------
T=$(mktemp -d /tmp/bam-dmux-ack-notoggle.XXXXXX)
trap 'rm -rf "$T"' EXIT

awk '
	/^\+\+\+ b\/drivers\/net\/wwan\/qcom_bam_dmux.c/ { next }
	/^@@/ { hunk++; next }
	hunk == 1 && /^\+/ { sub(/^\+/, ""); print }
' "$PATCH" > "$T/helper.inc"

if ! grep -q 'bam_dmux_reconcile_pc_down' "$T/helper.inc"; then
	bad "could not extract helper from patch"
	echo "pass=$pass fail=$fail"
	exit 1
fi

cat > "$T/test.c" <<'CEOF'
#include <stdbool.h>
#include <stdio.h>
#include <string.h>

#define READ_ONCE(x) (x)
#define WRITE_ONCE(x, v) ((x) = (v))

struct completion { int done; };
struct wait_queue_head { int dummy; };

struct bam_dmux {
	bool pc_state;
	bool in_teardown;
	unsigned long long pm_suspend_start_ns;
	struct completion pc_ack_completion;
	struct wait_queue_head pc_wait;
	int lock;
	void *dev;
	int state_lock;
};

static bool mock_line_asserted;
static int quiesce_calls, poweroff_calls, ack_calls, warn_calls, complete_calls, wake_calls;

static void mutex_lock(int *l) { *l = 1; }
static void mutex_unlock(int *l) { *l = 0; }
static bool bam_dmux_pc_line_asserted(struct bam_dmux *d) { (void)d; return mock_line_asserted; }
static void bam_dmux_pm_quiesce(struct bam_dmux *d) { (void)d; quiesce_calls++; }
static void bam_dmux_power_off(struct bam_dmux *d) { (void)d; poweroff_calls++; }
static void bam_dmux_pc_ack(struct bam_dmux *d) { (void)d; ack_calls++; }
static void complete_all(struct completion *c) { c->done = 1; complete_calls++; }
static void wake_up_all(struct wait_queue_head *w) { (void)w; wake_calls++; }
#define dev_warn_ratelimited(dev, fmt, ...) do { (void)(dev); warn_calls++; } while (0)

#include "helper.inc"

static struct bam_dmux reset(void) {
	struct bam_dmux d;
	memset(&d, 0, sizeof d);
	mock_line_asserted = false;
	quiesce_calls = poweroff_calls = ack_calls = warn_calls = complete_calls = wake_calls = 0;
	d.pc_state = true;          /* stale high */
	d.pm_suspend_start_ns = 123;
	return d;
}

int main(void) {
	struct bam_dmux d;

	/* 1. stale pc_state=1, live PC low: full down transition */
	d = reset();
	if (!bam_dmux_reconcile_pc_down(&d) || d.pc_state || d.pm_suspend_start_ns ||
	    quiesce_calls != 1 || poweroff_calls != 0 || ack_calls != 1 ||
	    warn_calls != 1 || complete_calls != 1 || wake_calls != 1) {
		fprintf(stderr, "case1 failed\n"); return 1;
	}

	/* 2. consistent pin (line high): must not touch anything */
	d = reset(); mock_line_asserted = true;
	if (bam_dmux_reconcile_pc_down(&d) || !d.pc_state ||
	    quiesce_calls || poweroff_calls || ack_calls || warn_calls) {
		fprintf(stderr, "case2 failed\n"); return 1;
	}

	/* 3. pc_state already false: no ack, no teardown */
	d = reset(); d.pc_state = false;
	if (bam_dmux_reconcile_pc_down(&d) || quiesce_calls || poweroff_calls || ack_calls) {
		fprintf(stderr, "case3 failed\n"); return 1;
	}

	/* 4. in_teardown: power_off instead of quiesce, still acks */
	d = reset(); d.in_teardown = true;
	if (!bam_dmux_reconcile_pc_down(&d) || d.pc_state ||
	    poweroff_calls != 1 || quiesce_calls != 0 || ack_calls != 1) {
		fprintf(stderr, "case4 failed\n"); return 1;
	}

	puts("4 reconcile cases passed");
	return 0;
}
CEOF

if ! gcc -std=gnu11 -Wall -Wextra -Werror -Wno-unused-parameter -I"$T" \
	-o "$T/test" "$T/test.c" 2>"$T/cc.log"; then
	bad "mock test failed to compile"
	sed 's/^/       /' "$T/cc.log"
else
	ok "mock test compiles"
	if "$T/test" >"$T/run.log" 2>&1; then
		ok "mock test passes: $(cat "$T/run.log")"
	else
		bad "mock test failed"
		sed 's/^/       /' "$T/run.log"
	fi
fi

if [ "$SELF_CHECK" = 1 ]; then
	mutant() { # mutant <name> <sed expression>
		local name=$1 expr=$2 file
		file=$(mktemp /tmp/bam-dmux-mutant.XXXXXX)
		sed "$expr" "$PATCH" > "$file"
		if [ "$(grep -c . "$file")" -lt 15 ]; then
			bad "$name (sed produced an empty patch)"
			rm -f "$file"
			return
		fi
		if BAM_DMUX_PATCH="$file" bash "$0" >/dev/null 2>&1; then
			bad "$name (mutant survived)"
		else
			ok "$name caught"
		fi
		rm -f "$file"
	}

	mutant "ack call removed" \
		's/^+\t\tbam_dmux_pc_ack(dmux);$/+\t\t\/\* ack removed \*\//'
	mutant "quiesce replaced with power_off" \
		's/bam_dmux_pm_quiesce(dmux);/bam_dmux_power_off(dmux);/'
	mutant "completion not completed" \
		's/complete_all(&dmux->pc_ack_completion);//'
	mutant "top-level pc_state guard inverted" \
		's/READ_ONCE(dmux->pc_state) \&\&/READ_ONCE(dmux->pc_state) ||/'
	mutant "timeout wiring removed" \
		's/^+\t\t\tbam_dmux_reconcile_pc_down(dmux);$/+\t\t\t\/\* wiring removed \*\//'
fi

printf 'pass=%d fail=%d\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
