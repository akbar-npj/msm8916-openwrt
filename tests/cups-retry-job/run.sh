#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Hardware-free tests for the retry-job default, the friendly CUPS policy
# labels, and the LuCI printing page.
#
# The behaviour under test: a job that arrives while the printer is asleep
# (its Wi-Fi is down and the backend exits CUPS_BACKEND_FAILED) must not
# disable the queue.  CUPS' default stop-printer policy leaves the queue
# stopped until cupsenable is run by hand; retry-job holds the job for
# JobRetryInterval seconds and retries it, up to JobRetryLimit times.
# The queue policy is selectable in the CUPS web UI, whose choices must be
# readable labels for users, and LuCI must link to that UI so no one has to
# type the :631 URL by hand.
#
#   bash tests/cups-retry-job/run.sh [--self-check]
#
# --self-check mutates the config and labels and requires the suite to notice.

set -u

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SRC=${CUPSD_CONF:-$ROOT/packages/cups/files/cupsd.conf}
PATCH=$ROOT/packages/cups/patches/012-error-policy-labels.patch
LUCI=$ROOT/packages/luci-app-cups
TARGETMK=$ROOT/msm89xx/Makefile
SELF_CHECK=0
[ "${1:-}" = "--self-check" ] && SELF_CHECK=1

pass=0
fail=0
ok() { pass=$((pass + 1)); printf '  ok   %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$*"; }

config_suite() { # config_suite <config>
	local conf=$1 policy interval limit

	policy=$(awk '$1 == "ErrorPolicy" {print $2; exit}' "$conf")
	interval=$(awk '$1 == "JobRetryInterval" {print $2; exit}' "$conf")
	limit=$(awk '$1 == "JobRetryLimit" {print $2; exit}' "$conf")

	if [ "$policy" = "retry-job" ]; then
		ok "the default error policy retries the job instead of stopping the queue"
	else
		bad "the default error policy is retry-job (got '${policy:-unset}')"
	fi

	if [ "${interval:-}" -gt 0 ] 2>/dev/null && [ "$interval" -le 60 ]; then
		ok "a failed job is retried within a minute (interval=${interval}s)"
	else
		bad "JobRetryInterval is a short positive delay (got '${interval:-unset}')"
	fi

	if [ "${limit:-}" -gt 0 ] 2>/dev/null && [ "$limit" -ge 10 ]; then
		ok "the job survives a printer wake-up window (limit=${limit} tries)"
	else
		bad "JobRetryLimit allows enough retries (got '${limit:-unset}')"
	fi
}

patch_suite() { # patch_suite <patch-file>
	local patch=$1 label

	for label in \
		"Queued - retry later (recommended)" \
		"Discard failed job" \
		"Stop queue on error" \
		"Retry immediately (not recommended)"; do
		if grep -qF "+	    label = _(\"$label\");" "$patch"; then
			ok "label present: $label"
		else
			bad "label present: $label"
		fi
	done

	if grep -qF '+	  cgiSetArray("CHOICES", k, policy);' "$patch" &&
	   grep -qF '+	  cgiSetArray("TEXT", k, cgiText(label));' "$patch"; then
		ok "form values stay raw policy keywords while labels are translated"
	else
		bad "form values stay raw policy keywords while labels are translated"
	fi
}

luci_suite() {
	local menu=$LUCI/root/usr/share/luci/menu.d/luci-app-cups.json
	local acl=$LUCI/root/usr/share/rpcd/acl.d/luci-app-cups.json
	local js=$LUCI/htdocs/luci-static/resources/view/cups/overview.js

	if grep -q '"admin/services/cups"' "$menu" &&
	   grep -q '"path": "cups/overview"' "$menu" &&
	   grep -q '"/usr/libexec/package-manager-call": "executable"' "$menu" &&
	   grep -q '"luci-app-cups"' "$menu"; then
		ok "the LuCI menu entry points at the printing view and is available before CUPS is installed"
	else
		bad "the LuCI menu entry points at the printing view and hides without cupsd"
	fi

	if [ -f "$js" ] &&
	   grep -q "cupsUrl('/printers/')" "$js" &&
	   grep -q "link('/printers/'" "$js" &&
	   grep -q "link('/jobs/'" "$js" &&
	   grep -q "link('/admin/'" "$js" &&
	   grep -q ":631" "$js"; then
		ok "the LuCI view links to CUPS printers, jobs and administration"
	else
		bad "the LuCI view links to CUPS printers, jobs and administration"
	fi

	if grep -q 'fs.exec' "$js" &&
	   grep -q '"/etc/init.d/cupsd"' "$acl"; then
		ok "the view can report the CUPS service status"
	else
		bad "the view can report the CUPS service status"
	fi

	if grep -q 'luci-app-cups' "$TARGETMK"; then
		ok "luci-app-cups is in the default package set"
	else
		bad "luci-app-cups is in the default package set"
	fi

	if command -v python3 >/dev/null 2>&1; then
		if python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$menu" &&
		   python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$acl"; then
			ok "menu and ACL files are valid JSON"
		else
			bad "menu and ACL files are valid JSON"
		fi
	fi
}

# --------------------------------------------------------------------------
# Run
# --------------------------------------------------------------------------

printf '== cups-retry-job ==\n'
if [ ! -f "$SRC" ]; then
	printf 'config not found: %s\n' "$SRC"
	exit 1
fi
if [ ! -f "$PATCH" ]; then
	printf 'patch not found: %s\n' "$PATCH"
	exit 1
fi
config_suite "$SRC"
patch_suite "$PATCH"
luci_suite
printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ] || exit 1

# --------------------------------------------------------------------------
# Self-check: each mutant of the config or labels must make the suite fail.
# --------------------------------------------------------------------------
if [ "$SELF_CHECK" -eq 1 ]; then
	printf '\n== self-check (mutants must be caught) ==\n'
	mutant() { # mutant <name> <sed expression>
		local name=$1 expr=$2 file
		file=$(mktemp /tmp/cups-retry-mutant.XXXXXX)
		sed "$expr" "$SRC" > "$file"
		if ( pass=0; fail=0; config_suite "$file" >/dev/null 2>&1; [ "$fail" -eq 0 ] ); then
			bad "$name (mutant survived)"
		else
			ok "$name caught"
		fi
		rm -f "$file"
	}
	patch_mutant() { # patch_mutant <name> <sed expression>
		local name=$1 expr=$2 file
		file=$(mktemp /tmp/cups-retry-patch-mutant.XXXXXX)
		sed "$expr" "$PATCH" > "$file"
		if ( pass=0; fail=0; patch_suite "$file" >/dev/null 2>&1; [ "$fail" -eq 0 ] ); then
			bad "$name (mutant survived)"
		else
			ok "$name caught"
		fi
		rm -f "$file"
	}

	# The regression itself: back to the default that pauses the queue.
	mutant "stop-printer policy" 's/^ErrorPolicy retry-job$/ErrorPolicy stop-printer/'
	# A retry that never happens in time for a phone print dialog.
	mutant "retry interval 300s" 's/^JobRetryInterval 30$/JobRetryInterval 300/'
	# The CUPS default limit gives up before a sleeping printer can wake.
	mutant "retry limit 5" 's/^JobRetryLimit 20$/JobRetryLimit 5/'
	# Directives commented out are not parsed.
	mutant "policy removed" '/^ErrorPolicy /d'

	# Raw policy names back in the UI dropdown.
	patch_mutant "raw retry-job label" 's/Queued - retry later (recommended)/retry-job/'
	# The dropdown value must remain the raw keyword, not the friendly text.
	patch_mutant "label used as form value" 's/cgiSetArray("CHOICES", k, policy);/cgiSetArray("CHOICES", k, label);/'
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
