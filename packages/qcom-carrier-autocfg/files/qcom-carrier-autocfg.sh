#!/bin/sh
#
# Qualcomm MSM8916 SIM Carrier Auto-Provisioning Engine
# Automatically detects SIM card insertion/change, configures optimal APN,
# IP stack (IPv4/IPv6), and establishes high-stability connection.
#

# --- --help ---------------------------------------------------------------
case "${1:-}" in
	-h|--help)
		cat <<'USAGE'
Usage: qcom-carrier-autocfg [--help] [--restore-mcfg [--delete]]

Carrier auto-provisioning daemon.  Polls ModemManager for the SIM's operator
and IMSI, looks the carrier up in /usr/share/qcom-carrier-autocfg/apns.tsv
(overridable per operator in /etc/qcom-carrier-autocfg/custom-apns.tsv), then
sets the APN / IP type / allowed mode / bands in /etc/config/network and brings
the modem interface up.  Re-runs on a SIM swap.  Started by procd
(/etc/init.d/qcom-carrier-autocfg); takes no arguments in normal operation.

Files:
  /usr/share/qcom-carrier-autocfg/apns.tsv        shipped carrier table
  /etc/qcom-carrier-autocfg/custom-apns.tsv       local overrides
  /etc/qcom-carrier-autocfg/stored-imsi           last provisioned IMSI
  /etc/qcom-carrier-autocfg/mcfg-uploaded         PDC entries this package
                                                  uploaded (id version size)

Options:
  -h, --help          Show this help and exit
  --restore-mcfg      List the PDC entries this package uploaded (or, on a
                      unit with no record, duplicate configs from an older
                      build) and restore the factory mcfg_autoselect_by_uim
                      value; add --delete to remove them

Log:  logread -e carrier-autocfg
USAGE
		exit 0
		;;
esac

TAG="carrier-autocfg"
LAST_OPERATOR_CODE=""
LAST_IMSI=""

log() {
	logger -t "$TAG" "$*"
	echo "[$TAG] $*"
}

# Database paths for Hybrid APN Architecture
CUSTOM_APN_DB="/etc/qcom-carrier-autocfg/custom-apns.tsv"
SYSTEM_APN_DB="/usr/share/qcom-carrier-autocfg/apns.tsv"
BOARD_NAME_FILE="${BOARD_NAME_FILE:-/tmp/sysinfo/board_name}"
VOLTE_SETUP_BIN="${VOLTE_SETUP_BIN:-/usr/sbin/volte-setup}"
MODEM_ONLINE_BIN="${MODEM_ONLINE_BIN:-/etc/init.d/uf896-modem-online}"
GENERIC_ROW_MBN="generic/common/row/gen_3gpp/mcfg_sw.mbn"
RELIANCE_MBN="generic/apac/reliance/commerci/mcfg_sw.mbn"
AIRTEL_MBN="generic/apac/airtel/commerci/mcfg_sw.mbn"
NTC_MBN="generic/apac/ntc/commerci/mcfg_sw.mbn"

# Boards without a modem-native IMS stack (explicit ap_ims feature, currently
# hmuf02v5) may use the AP-side IMS data service.  All other boards, battery or
# batteryless (e.g. UF896, UFI001B), use their modem's native IMS stack.
board_has_ap_ims() {
	board-profile has ap_ims 2>/dev/null
}

# mmcli mode values contain ": "; split on the first colon.
carrier_kv_get() {
	local kv="$1" key="$2"
	printf '%s\n' "$kv" | awk -v want="$key" '
		{
			i = index($0, ":")
			if (!i) next
			k = substr($0, 1, i - 1)
			gsub(/^[[:space:]]+|[[:space:]]+$/, "", k)
			if (k != want) next
			v = substr($0, i + 1)
			sub(/^[[:space:]]+/, "", v)
			print v
			exit
		}'
}

CARRIER_MODE_IMMUTABLE=0
CARRIER_MODE_ALLOWED=""
CARRIER_MODE_PREFERRED=""
CARRIER_HAS_CAPABILITY=0
CARRIER_SUPPORTED_PAIRS=""

carrier_mode_tokens() {
	printf '%s\n' "$1" | tr '|,' '  ' | awk '
		{ for (i = 1; i <= NF; i++) seen[$i] = 1 }
		END {
			split("2g 3g 4g 5g", order, " ")
			out = ""
			for (i = 1; i <= 4; i++)
				if (seen[order[i]]) out = out (out ? "|" : "") order[i]
			print out
		}'
}

carrier_mode_pair_key() {
	printf '%s/%s\n' "$(carrier_mode_tokens "$1")" "${2:-none}"
}

carrier_parse_mode_combo() {
	local combo="$1"
	CARRIER_MODE_ALLOWED=$(printf '%s\n' "$combo" |
		sed -n 's/^allowed:[[:space:]]*\([^;]*\).*/\1/p')
	CARRIER_MODE_ALLOWED=$(carrier_mode_tokens "$CARRIER_MODE_ALLOWED")
	CARRIER_MODE_PREFERRED=$(printf '%s\n' "$combo" |
		sed -n 's/.*preferred:[[:space:]]*\([^;]*\).*/\1/p')
	CARRIER_MODE_PREFERRED=${CARRIER_MODE_PREFERRED%% *}
	[ -n "$CARRIER_MODE_ALLOWED" ] && [ -n "$CARRIER_MODE_PREFERRED" ]
}

carrier_read_mode_capability() {
	local kv="$1" count idx combo
	CARRIER_MODE_IMMUTABLE=0
	CARRIER_MODE_ALLOWED=""
	CARRIER_MODE_PREFERRED=""
	CARRIER_HAS_CAPABILITY=0
	CARRIER_SUPPORTED_PAIRS=""
	count=$(carrier_kv_get "$kv" "modem.generic.supported-modes.length")
	case "$count" in
		''|*[!0-9]*) return 0 ;;
	esac
	[ "$count" -ge 1 ] || return 0
	idx=1
	while [ "$idx" -le "$count" ]; do
		combo=$(carrier_kv_get "$kv" "modem.generic.supported-modes.value[$idx]")
		carrier_parse_mode_combo "$combo" || { CARRIER_SUPPORTED_PAIRS=""; return 0; }
		CARRIER_SUPPORTED_PAIRS="${CARRIER_SUPPORTED_PAIRS:+$CARRIER_SUPPORTED_PAIRS }$(carrier_mode_pair_key "$CARRIER_MODE_ALLOWED" "$CARRIER_MODE_PREFERRED")"
		idx=$((idx + 1))
	done
	CARRIER_HAS_CAPABILITY=1
	[ "$count" -eq 1 ] && CARRIER_MODE_IMMUTABLE=1
	return 0
}

carrier_mode_pair_supported() {
	local key
	[ "$CARRIER_HAS_CAPABILITY" = "1" ] || return 1
	key=$(carrier_mode_pair_key "$1" "$2")
	case " $CARRIER_SUPPORTED_PAIRS " in
		*" $key "*) return 0 ;;
		*) return 1 ;;
	esac
}

carrier_mode_policy_satisfied() {
	local allowedmode="$1" preferredmode="$2" wanted
	[ "$CARRIER_MODE_IMMUTABLE" = "1" ] || return 1
	case "$allowedmode" in
		""|any) ;;
		*)
			wanted=$(carrier_mode_tokens "$allowedmode")
			[ -n "$wanted" ] && [ "$wanted" = "$CARRIER_MODE_ALLOWED" ] || return 1
			;;
	esac
	[ -z "$preferredmode" ] && return 0
	[ "$preferredmode" = "$CARRIER_MODE_PREFERRED" ] || return 1
	return 0
}

carrier_modem_kv() {
	mmcli -m "${1:-qcom-soc}" -K 2>/dev/null
}

# Lookup optimal APN and settings based on MCC-MNC and Operator Name
lookup_carrier_profile() {
	local op_code="$1"
	local op_name="$2"
	local imsi="$3"

	# Defaults
	CARRIER_NAME="Generic"
	CARRIER_APN="internet"
	CARRIER_IPTYPE="ipv4v6"
	CARRIER_AUTH="none"
	CARRIER_MODE="4g"
	CARRIER_MBN="generic/common/row/gen_3gpp/mcfg_sw.mbn"

	local match=""

	# Priority 1: User Custom Database in /etc (persists across upgrades)
	if [ -f "$CUSTOM_APN_DB" ] && [ -n "$op_code" ]; then
		match=$(awk -F'\t' -v code="$op_code" '$1 ~ "^"code"$" { print $2"\t"$3"\t"$4"\t"$5"\t"$6; exit }' "$CUSTOM_APN_DB" 2>/dev/null)
		if [ -n "$match" ]; then
			log "Matched user custom APN override in $CUSTOM_APN_DB for MCC-MNC $op_code"
		fi
	fi

	# Priority 2: Built-in Global APN Database in /usr/share (TSV lookup)
	if [ -z "$match" ] && [ -f "$SYSTEM_APN_DB" ] && [ -n "$op_code" ]; then
		match=$(awk -F'\t' -v code="$op_code" '$1 ~ "^"code"$" { print $2"\t"$3"\t"$4"\t"$5"\t"$6; exit }' "$SYSTEM_APN_DB" 2>/dev/null)
		if [ -n "$match" ]; then
			log "Matched carrier in global APN database for MCC-MNC $op_code"
		fi
	fi

	# Extract fields if matched from database
	if [ -n "$match" ]; then
		local f_name f_apn f_ip f_mode f_mbn
		# Tab-separated: the Mode field itself contains '|' (3g|4g).
		f_name=$(printf '%s\n' "$match" | cut -f1)
		f_apn=$(printf '%s\n' "$match" | cut -f2)
		f_ip=$(printf '%s\n' "$match" | cut -f3)
		f_mode=$(printf '%s\n' "$match" | cut -f4)
		f_mbn=$(printf '%s\n' "$match" | cut -f5)

		[ -n "$f_name" ] && CARRIER_NAME="$f_name"
		[ -n "$f_apn" ] && CARRIER_APN="$f_apn"
		[ -n "$f_ip" ] && CARRIER_IPTYPE="$f_ip"
		[ -n "$f_mode" ] && CARRIER_MODE="$f_mode"
		[ -n "$f_mbn" ] && CARRIER_MBN="$f_mbn"
		return 0
	fi

	# Priority 3: Operator Name Pattern Match fallback
	if echo "$op_name" | grep -qi -E "ntc|namaste|nepal telecom"; then
		CARRIER_NAME="Nepal Telecom (NTC)"
		CARRIER_APN="ntnet"
		CARRIER_IPTYPE="ipv4v6"
		CARRIER_MODE="4g"
		CARRIER_MBN="$NTC_MBN"
	elif echo "$op_name" | grep -qi -E "ncell"; then
		CARRIER_NAME="Ncell"
		CARRIER_APN="web"
		# IPv4 only: the PDN this operator grants for APN 'web' on this
		# subscription is IPv4.  A dual-stack request gets IPv4 and then fails
		# its IPv6 half with "ip-version-mismatch", which only adds noise.
		CARRIER_IPTYPE="ipv4"
		CARRIER_MODE="4g"
		# The ROW generic profile has no IMS feature, so VoLTE is impossible
		# with it; the Reliance profile is the only IMS-capable one here.
		CARRIER_MBN="generic/apac/reliance/commerci/mcfg_sw.mbn"
	elif echo "$op_name" | grep -qi -E "smart.*cell|smart.*telecom"; then
		CARRIER_NAME="Smart Telecom"
		CARRIER_APN="smart"
		CARRIER_IPTYPE="ipv4v6"
		CARRIER_MODE="4g"
		CARRIER_MBN="generic/common/row/gen_3gpp/mcfg_sw.mbn"
	elif echo "$op_name" | grep -qi "jio"; then
		CARRIER_NAME="Reliance Jio"
		CARRIER_APN="jionet"
		CARRIER_IPTYPE="ipv4v6"
		CARRIER_MODE="4g"
		CARRIER_MBN="generic/apac/reliance/commerci/mcfg_sw.mbn"
	elif echo "$op_name" | grep -qi "airtel"; then
		CARRIER_NAME="Airtel"
		CARRIER_APN="airtelgprs.com"
		CARRIER_IPTYPE="ipv4v6"
		CARRIER_MODE="4g"
		# The stock Airtel APAC profile is data-only (no IMS NV items or
		# IMS PDN APN); the packaged Airtel hybrid carries Airtel's IMS
		# and Wi-Fi/ANDSF EFS files while keeping the proven MSM8916 v3
		# data path.
		CARRIER_MBN="$AIRTEL_MBN"
	elif echo "$op_name" | grep -qi -E "vi|vodafone|idea"; then
		CARRIER_NAME="Vodafone Idea"
		CARRIER_APN="portalnmms"
		CARRIER_IPTYPE="ipv4v6"
		CARRIER_MODE="4g"
		CARRIER_MBN="generic/common/row/gen_3gpp/mcfg_sw.mbn"
	elif echo "$op_name" | grep -qi -E "bsnl|cellone"; then
		CARRIER_NAME="BSNL"
		CARRIER_APN="bsnlnet"
		CARRIER_IPTYPE="ipv4"
		CARRIER_MODE="4g"
		CARRIER_MBN="generic/common/row/gen_3gpp/mcfg_sw.mbn"
	else
		# Unknown / unrecognised carrier: keep what the user set.
		# Previously we always fell through to CARRIER_APN="internet", which
		# silently overwrote a manually-configured APN at every boot for any
		# MCC-MNC / operator name we cannot match -- even when the user had
		# explicitly entered a working one.  That made the engine actively
		# harmful on travel SIMs / MVNOs / private networks whose data only
		# exists in the user-override DB (or not at all).
		#
		# New behaviour: preserve the current uci setting if one exists;
		# only fall back to "internet" for the very first boot (empty config).
		local cur_apn
		cur_apn=$(uci -q get network.modem.apn 2>/dev/null || echo "")
		if [ -n "$cur_apn" ]; then
			log "Carrier not recognised (MCC-MNC=$op_code, name='$op_name'); keeping existing APN '$cur_apn' — add a $CUSTOM_APN_DB entry for automatic provisioning"
			CARRIER_APN="$cur_apn"
		else
			log "Carrier not recognised and no stored APN; defaulting to 'internet' — add a $CUSTOM_APN_DB entry for automatic provisioning"
			CARRIER_APN="internet"
		fi
		CARRIER_NAME="Generic"
		local cur_iptype
		cur_iptype=$(uci -q get network.modem.iptype 2>/dev/null || echo "")
		case "$cur_iptype" in
			ipv4|ipv6|ipv4v6) CARRIER_IPTYPE="$cur_iptype" ;;
			*) CARRIER_IPTYPE="ipv4v6" ;;
		esac
		CARRIER_MODE="4g"
		CARRIER_MBN="generic/common/row/gen_3gpp/mcfg_sw.mbn"
	fi
}

# ---------------------------------------------------------------------------
# Carrier MCFG (the profile that decides whether the modem runs its IMS stack)
#
# The modem loads one carrier profile at boot.  It sets the network/band policy
# AND which firmware features are enabled -- including IMS.  The generic ROW
# profile has no IMS feature, so with it active the modem publishes no IMS QMI
# service at all: `qrtr-lookup` has no 33 (IMSA), and every --imsa-* call fails
# with "QMI protocol error (31) InvalidServiceType".  That reads like "not
# registered" but means the IMS task is not running, and VoLTE is impossible
# until a profile that carries IMS is active.
#
# Two traps made the naive implementation unsafe, and both are handled here:
#
#  * `mcfg_autoselect_by_uim` (= 05 on a stock unit) makes the modem re-pick
#    the profile from the SIM's IMSI at every boot.  For a SIM whose IMSI
#    matches no shipped MBN -- i.e. any carrier outside the built-in set --
#    the activation silently reverts: --pdc-activate-config returns SUCCESS,
#    the modem restarts, and the old profile is Active again.  Clearing the
#    item (00) is what makes the choice stick, and it survives reboots.
#
#  * The activation costs one modem restart (mcfg_utils.c:186, "MCFG:Modem
#    Initiated Reset. This crash is expected!!!"), and retrying it on every
#    boot turns that into an SSR per boot, which can desync the A2 handshake
#    (a2_power.c:1189).  So act only when the active profile is not the wanted
#    one, wait the restart out, and give up after a few consecutive failures.
#
# Size alone cannot decide whether to upload.  A board may already carry a
# factory config for the same carrier at a different size -- issue #206: a
# China Telecom baseband had a 19024-byte CU config against a 19132-byte
# packaged one, so the size test uploaded a second, higher-version entry and
# the modem then ran a profile that board could not drive.  The carrier is
# therefore identified first: if the Active config already belongs to this
# carrier it is left alone, and if the store has one that is not Active, that
# one is activated instead of uploading.  The PDC description
# ("Commercial-CSFB-SS-CU") is not the MBN name ("CU"), but it does contain
# the carrier segment of the MBN path, which is what the match uses.
#
# Version is not a safe tie-break either.  The #206 follow-up found a board
# where the upload carries the *lower* version (factory v0x2011389, uploaded
# v0x2011360), so "lowest version is the factory one" picked the upload and
# would have made --restore-mcfg delete the factory entry.  Provenance is the
# only rule that holds on both: every upload is recorded in $MCFG_UPLOADED
# with its version and size, and an entry on that list is never preferred
# over one that is not, nor deleted while a non-recorded entry exists.
#
# The whole path can be turned off with uci mcfg_profile=off, which restores
# the r9 behaviour exactly.
# ---------------------------------------------------------------------------

MCFG_DIR="${MCFG_DIR:-/lib/firmware/modem_pr/mcfg/configs}"
PKG_MCFG_DIR="${PKG_MCFG_DIR:-/usr/share/qcom-carrier-autocfg/mcfg}"
MCFG_ATTEMPTS="${MCFG_ATTEMPTS:-/etc/qcom-carrier-autocfg/mbn-attempts}"
MCFG_OWNED="${MCFG_OWNED:-/etc/qcom-carrier-autocfg/mcfg-owned}"
MCFG_UPLOADED="${MCFG_UPLOADED:-/etc/qcom-carrier-autocfg/mcfg-uploaded}"
MCFG_MAX_ATTEMPTS=3

# Config IDs this package uploaded, one "id version size" record per line.
# The version and size are stored with the ID so a recycled ID (a PDC store
# that was reset, or an entry deleted and re-created) cannot be mistaken for
# one of ours.  Empty when no upload has happened on this unit -- a unit that
# ran r10 has no record, which is why restore_mcfg keeps its old heuristic as
# the fallback.
mcfg_uploaded_ids() {
	[ -f "$MCFG_UPLOADED" ] || return 0
	awk '{ print $1 }' "$MCFG_UPLOADED"
}

mcfg_record_upload() {
	local id="$1" ver="$2" size="$3"

	[ -n "$id" ] || return 0
	mkdir -p "${MCFG_UPLOADED%/*}" 2>/dev/null
	# Rewrite the record rather than append, so a re-upload of the same ID
	# (after a delete) cannot leave a stale version behind.
	if [ -f "$MCFG_UPLOADED" ]; then
		awk -v id="$id" '$1 != id' "$MCFG_UPLOADED" > "$MCFG_UPLOADED.tmp" &&
			printf '%s %s %s\n' "$id" "${ver:--}" "${size:--}" >> "$MCFG_UPLOADED.tmp" &&
			mv "$MCFG_UPLOADED.tmp" "$MCFG_UPLOADED"
	else
		printf '%s %s %s\n' "$id" "${ver:--}" "${size:--}" > "$MCFG_UPLOADED"
	fi
}

mcfg_forget_upload() {
	local id="$1"

	[ -f "$MCFG_UPLOADED" ] && [ -n "$id" ] || return 0
	awk -v id="$id" '$1 != id' "$MCFG_UPLOADED" > "$MCFG_UPLOADED.tmp" &&
		mv "$MCFG_UPLOADED.tmp" "$MCFG_UPLOADED"
	[ -s "$MCFG_UPLOADED" ] || rm -f "$MCFG_UPLOADED"
}

mbn_file() {
	local rel="$1"

	[ -n "$rel" ] || return 1
	# Prefer the packaged profile: for Airtel it is the IMS-capable hybrid
	# that replaces the stock data-only MBN extracted from the modem partition.
	if [ -f "$PKG_MCFG_DIR/$rel" ]; then
		printf '%s\n' "$PKG_MCFG_DIR/$rel"
	elif [ -f "$MCFG_DIR/mcfg_sw/$rel" ]; then
		printf '%s\n' "$MCFG_DIR/mcfg_sw/$rel"
	elif [ -f "/lib/firmware/$rel" ]; then
		printf '%s\n' "/lib/firmware/$rel"
	else
		return 1
	fi
}

# Size of the currently Active software config ("" if none).
pdc_active_size() {
	qmi_retry qmicli -p -d "$1" --pdc-list-configs=software 2>/dev/null | awk '
		/^[[:space:]]*Size:/   { s = $2 }
		/^[[:space:]]*Status:/ { if ($2 == "Active") { print s; exit } }'
}

# Config ID of an already-uploaded config with the given size ("" if absent).
# Size precedes ID inside each block, so pairing them is enough; do not key on
# Status here -- ID comes after it, and a Status-driven rule reads the
# previous block's ID.
pdc_id_for_size() {
	qmi_retry qmicli -p -d "$1" --pdc-list-configs=software 2>/dev/null | awk '
		/^[[:space:]]*Size:/ { s = $2 }
		/^[[:space:]]*ID:/   { print s " " $2 }' |
		awk -v want="$2" '$1 == want { print $2; exit }'
}

# Known stock profiles that are not needed for Airtel/NTC and consume PDC
# space: the three Chinese factory configs and the old data-only Airtel MBN.
# The IDs are only a fallback for a full store whose list query fails.
PDC_STOCK_OBSOLETE_IDS="
96:90:72:27:41:3B:13:E8:EA:C5:2E:93:31:F2:4F:F3:2B:72:33:EF
BA:D1:41:DA:65:46:19:33:22:B4:08:AB:CE:C9:1A:F2:8A:32:3C:89
36:92:73:74:AC:CA:A3:44:0C:8C:15:BC:2C:65:DA:38:A9:52:FE:25
21:40:2B:72:5A:39:BB:9F:4D:2E:C4:BB:1D:43:88:27:77:EB:B9:D7
"

pdc_is_uploaded_id() {
	local id="$1"

	[ -n "$id" ] && mcfg_uploaded_ids | grep -qxF -- "$id"
}

# Delete one PDC config and report whether the modem accepted it.
pdc_delete_id() {
	local qmi="$1" id="$2" desc="${3:-}" out

	out=$(qmi_retry qmicli -p -d "$qmi" --pdc-delete-config="software,$id" 2>&1)
	case "$out" in
		*"Successfully deleted config"*)
			log "Pruned obsolete PDC config${desc:+ '$desc'} ($id)."
			return 0
			;;
	esac
	return 1
}

# Free PDC storage on first service start by removing the stock Chinese
# profiles and the old 11 KB data-only Commercial-Airtel entry.  Uploaded
# entries recorded in MCFG_UPLOADED are never touched, and the newer 60 KB
# Airtel hybrid is preserved.
pdc_prune_obsolete() {
	local qmi="${1:-$(ls /dev/wwan*qmi* 2>/dev/null | head -n 1)}"
	local own raw rows id desc st

	[ -n "$qmi" ] || return 1
	own=$(mcfg_uploaded_ids | tr '\n' ' ')
	raw=$(qmi_retry qmicli -p -d "$qmi" --pdc-list-configs=software 2>/dev/null)

	if [ -z "$raw" ] || ! printf '%s\n' "$raw" | grep -q '^[[:space:]]*Description:'; then
		# Store may be too full to list.  Try the known factory IDs directly.
		for id in $PDC_STOCK_OBSOLETE_IDS; do
			pdc_is_uploaded_id "$id" && continue
			pdc_delete_id "$qmi" "$id" "" || true
		done
		return 0
	fi

	rows=$(printf '%s\n' "$raw" | awk -v own="$own" '
		function is_ours(id,   n, a, i) {
			if (own == "")
				return 0
			n = split(own, a, " ")
			for (i = 1; i <= n; i++)
				if (a[i] == id)
					return 1
			return 0
		}
		/^[[:space:]]*Description:/ {
			d = $0
			sub(/^[[:space:]]*Description:[[:space:]]*/, "", d)
			sub(/[[:space:]]+$/, "", d)
			dl = tolower(d)
			s = ""
			st = ""
		}
		/^[[:space:]]*Size:/    { s = $2 }
		/^[[:space:]]*Status:/  { st = $2 }
		/^[[:space:]]*ID:/ {
			id = $2
			if (is_ours(id))
				next
			if ((dl == "commercial-airtel" && s == 11092) ||
			    dl ~ /-(cu|ct|cmcc)$/)
				print id "|" d "|" st
		}')

	[ -n "$rows" ] || return 0
	printf '%s\n' "$rows" | while IFS='|' read -r id desc st; do
		if [ "$st" = "Active" ]; then
			qmi_retry qmicli -p -d "$qmi" --pdc-deactivate-config="software,$id" >/dev/null 2>&1
			wait_modem_back "$qmi" >/dev/null 2>&1 || true
		fi
		pdc_delete_id "$qmi" "$id" "$desc" ||
			log "WARNING: could not delete obsolete PDC config '$desc' ($id)."
	done
	return 0
}

# "version size" of a config ID ("" if absent).
pdc_info_for_id() {
	qmi_retry qmicli -p -d "$1" --pdc-list-configs=software 2>/dev/null | awk -v want="$2" '
		/^[[:space:]]*Size:/    { s = $2 }
		/^[[:space:]]*Version:/ { v = $2 }
		/^[[:space:]]*ID:/      { if ($2 == want) { print v " " s; exit } }'
}

# Description of the Active software config ("" if none).
pdc_active_desc() {
	qmi_retry qmicli -p -d "$1" --pdc-list-configs=software 2>/dev/null | awk '
		/^[[:space:]]*Description:/ {
			d = $0
			sub(/^[[:space:]]*Description:[[:space:]]*/, "", d)
			sub(/[[:space:]]+$/, "", d)
		}
		/^[[:space:]]*Status:/ { if ($2 == "Active") { print d; exit } }'
}

# The carrier segment of an MBN path: generic/<region>/<carrier>/.../mcfg_sw.mbn
pdc_carrier_token() {
	printf '%s\n' "$1" | awk -F/ '{ print $3 }'
}

# 0 = the PDC description names the carrier of this MBN path.  The
# description is "Commercial-CSFB-SS-CU" while the path says "cu", so the
# comparison is on hyphen-delimited words, case-insensitively.
pdc_desc_matches() {
	local desc="$1" rel="$2" token

	[ -n "$desc" ] && [ -n "$rel" ] || return 1
	# generic/common/row holds both the stripped factory fallback
	# "ROW_Generic_3GPP" (no IMS) and the official IMS-capable "Gen_3GPP".
	# The plain "row" token matches either, so require the official name.
	if [ "$rel" = "$GENERIC_ROW_MBN" ]; then
		printf '%s\n' "$desc" | grep -qi 'gen_3gpp'
		return $?
	fi
	token=$(pdc_carrier_token "$rel")
	[ -n "$token" ] || return 1
	printf '%s\n' "$desc" | tr 'A-Z' 'a-z' |
		grep -qw -- "$(printf '%s' "$token" | tr 'A-Z' 'a-z')"
}

# Config ID of the config to activate for this carrier ("" if none).
#
# Prefer one this package did not upload, then the lowest version among
# those: a config the board already had is the calibrated one, and a
# duplicate left by an older build is normally the higher version.  That
# ordering does not hold on every board, though -- issue #206 follow-up: a
# China Telecom baseband has the factory config at v0x2011389 and the entry
# r10 uploaded at v0x2011360, so "lowest version" picked the upload.  The
# provenance file is the only rule that survives both: anything we uploaded
# is skipped while a non-uploaded entry exists.  When every match is ours
# (we uploaded because nothing existed), fall back to the lowest of ours --
# re-uploading would only add another duplicate.
pdc_id_for_carrier() {
	local qmi="$1" rel="$2" want_size="${3:-}" token own

	token=$(pdc_carrier_token "$rel")
	[ -n "$token" ] || return 1
	own=$(mcfg_uploaded_ids | tr '\n' ' ')

	if [ "$rel" = "$GENERIC_ROW_MBN" ]; then
		# Ignore the stripped ROW_Generic_3GPP factory fallback: only the
		# official Gen_3GPP profile carries the IMS configuration.
		qmi_retry qmicli -p -d "$qmi" --pdc-list-configs=software 2>/dev/null |
		awk -v own="$own" -v want_size="$want_size" '
			function is_ours(id,   n, a, i) {
				if (own == "")
					return 0
				n = split(own, a, " ")
				for (i = 1; i <= n; i++)
					if (a[i] == id)
						return 1
				return 0
			}
			function lower(v, bv) {
				return bv == "" || length(v) < length(bv) ||
				       (length(v) == length(bv) && v < bv)
			}
			/^[[:space:]]*Description:/ {
				d = $0
				sub(/^[[:space:]]*Description:[[:space:]]*/, "", d)
				sub(/[[:space:]]+$/, "", d)
				official = (tolower(d) ~ /gen_3gpp/)
			}
			/^[[:space:]]*Size:/ { s = $2 }
			/^[[:space:]]*Version:/ { v = $2 }
			/^[[:space:]]*ID:/ {
				if (official && (want_size == "" || s == want_size)) {
					if (is_ours($2)) {
						if (lower(v, own_v)) { own_id = $2; own_v = v }
					} else if (lower(v, best_v)) {
						best = $2; best_v = v
					}
				}
			}
			END {
				if (best != "")      print best
				else if (own_id != "") print own_id
			}'
		return 0
	fi

	qmi_retry qmicli -p -d "$qmi" --pdc-list-configs=software 2>/dev/null |
	awk -v tok="$(printf '%s' "$token" | tr 'A-Z' 'a-z')" -v own="$own" -v want_size="$want_size" '
		function has_token(desc, t,   n, a, i) {
			n = split(tolower(desc), a, /[^a-z0-9]+/)
			for (i = 1; i <= n; i++)
				if (a[i] == t)
					return 1
			return 0
		}
		function is_ours(id,   n, a, i) {
			if (own == "")
				return 0
			n = split(own, a, " ")
			for (i = 1; i <= n; i++)
				if (a[i] == id)
					return 1
			return 0
		}
		function lower(v, bv) {
			return bv == "" || length(v) < length(bv) ||
			       (length(v) == length(bv) && v < bv)
		}
		/^[[:space:]]*Description:/ {
			d = $0
			sub(/^[[:space:]]*Description:[[:space:]]*/, "", d)
			sub(/[[:space:]]+$/, "", d)
		}
		/^[[:space:]]*Size:/ { s = $2 }
		/^[[:space:]]*Version:/ { v = $2 }
		/^[[:space:]]*ID:/ {
			if (has_token(d, tok) && (want_size == "" || s == want_size)) {
				if (is_ours($2)) {
					if (lower(v, own_v)) { own_id = $2; own_v = v }
				} else if (lower(v, best_v)) {
					best = $2; best_v = v
				}
			}
		}
		END {
			if (best != "")      print best
			else if (own_id != "") print own_id
		}'
}

# 0 = the modem is publishing the IMS application service.
ims_stack_present() {
	qrtr-lookup 2>/dev/null | awk '$1 == 33 { found = 1 } END { exit found ? 0 : 1 }'
}

set_mcfg_autoselect_off() {
	local p=/nv/item_files/mcfg/mcfg_autoselect_by_uim cur

	cur=$(diag_efs get "$p" 2>/dev/null | tail -n 1 | sed 's/.*== //' | tr -d ' \r')
	[ "$cur" = "00" ] && return 0

	log "MCFG auto-selection by SIM is on ($cur); disabling it so the activation can stick."
	printf '\000' > /tmp/mcfg-autoselect.bin
	diag_efs put /tmp/mcfg-autoselect.bin "$p" --force >/dev/null 2>&1
	rm -f /tmp/mcfg-autoselect.bin
	diag_logtool req 4b13300001002f00 0x4b >/dev/null 2>&1
	sleep 3

	cur=$(diag_efs get "$p" 2>/dev/null | tail -n 1 | sed 's/.*== //' | tr -d ' \r')
	[ "$cur" = "00" ] || return 1

	# Remember that this package cleared it, so stop/--restore-mcfg can put
	# the factory value back.  A unit that already had 00 is not ours to
	# restore and is deliberately not marked.
	: > "$MCFG_OWNED"
	return 0
}

# Put SIM-based auto-selection back (05) if this package is the one that
# cleared it.  Only the marker decides: a factory 00 is left untouched.
# "keep" leaves the marker in place, so a following start re-clears 00 and a
# service restart does not silently lose the pin.
restore_mcfg_autoselect() {
	local keep_marker="${1:-}" p=/nv/item_files/mcfg/mcfg_autoselect_by_uim cur

	[ -f "$MCFG_OWNED" ] || return 0

	cur=$(diag_efs get "$p" 2>/dev/null | tail -n 1 | sed 's/.*== //' | tr -d ' \r')
	if [ "$cur" != "05" ]; then
		printf '\005' > /tmp/mcfg-autoselect.bin
		diag_efs put /tmp/mcfg-autoselect.bin "$p" --force >/dev/null 2>&1
		rm -f /tmp/mcfg-autoselect.bin
		diag_logtool req 4b13300001002f00 0x4b >/dev/null 2>&1
		sleep 3
	fi
	[ "$keep_marker" = "keep" ] || rm -f "$MCFG_OWNED"
	log "MCFG auto-selection by SIM restored to the factory value (05)."
}

# The activation resets the modem; the caller touches the bearer right after.
# Boards with a factory-mode-fix modem (UF896) boot DMS into factory-test.
# Any MCFG/EFS restart above returns the modem to that mode, and the boot-time
# uf896-modem-online has already run, so re-assert online after each restart.
ensure_modem_online() {
	command -v board-profile >/dev/null 2>&1 || return 0
	board-profile has modem_factory_mode_fix 2>/dev/null || return 0
	[ -x "$MODEM_ONLINE_BIN" ] || return 0
	"$MODEM_ONLINE_BIN" start >/dev/null 2>&1 || true
}

wait_modem_back() {
	local qmi="$1" i=0

	while [ "$i" -lt 40 ]; do
		sleep 2
		if qmicli -p -d "$qmi" --pdc-list-configs=software >/dev/null 2>&1; then
			ensure_modem_online
			return 0
		fi
		i=$((i + 1))
	done
	return 1
}

# The official Gen_3GPP MCFG supplies the IMS NV items, but the modem still
# needs the EFS voice/IMS settings written by volte-setup (ufi-voice).  It is
# idempotent: nothing is restarted once the items already match.
provision_generic_row_voice() {
	local qmi="$1" out

	[ -x "$VOLTE_SETUP_BIN" ] || return 0
	board_has_ap_ims || return 0
	[ "$(uci -q get ufivoice.main.volte)" = "1" ] || return 0
	ims_stack_present && return 0

	out=$("$VOLTE_SETUP_BIN" apply --restart 2>&1)
	case "$out" in
		*"nothing to change"*)
			return 0
			;;
	esac
	log "Generic Gen_3GPP IMS EFS settings applied; restarted the modem."
	[ -n "$qmi" ] && wait_modem_back "$qmi"
	return 0
}

# Native-IMS boards (battery or batteryless) run the modem's own IMS stack.
# Clear a hybrid-mode EFS bit left by earlier AP-side releases so the modem
# does not wait for an AP-provided PDN.
provision_native_ims_mode() {
	local qmi out

	board_has_ap_ims && return 0
	[ -x "$VOLTE_SETUP_BIN" ] || return 0
	out=$("$VOLTE_SETUP_BIN" native --restart 2>&1)
	case "$out" in
		*"nothing to change"*)
			return 0
			;;
	esac
	log "Native IMS mode restored: $out"
	qmi=$(ls /dev/wwan*qmi* 2>/dev/null | head -n 1)
	[ -n "$qmi" ] && wait_modem_back "$qmi"
	return 0
}

# Native-IMS boards need the generic Gen_3GPP data profile for unknown
# carriers, but Gen_3GPP with IMS enabled was unstable on MF601.  Keep the
# data profile active and switch only the IMS EFS item off unless the user
# explicitly opts in with qcom-carrier-autocfg.main.generic_ims=1.
provision_native_generic_ims() {
	local rel="$1" want cur qmi tmp r

	[ "$rel" = "$GENERIC_ROW_MBN" ] || return 0
	board_has_ap_ims && return 0

	command -v diag_efs >/dev/null 2>&1 || {
		log "WARNING: diag_efs is missing; cannot set the generic native IMS state."
		return 0
	}

	if [ "$(uci -q get qcom-carrier-autocfg.main.generic_ims)" = "1" ]; then
		want=01
	else
		want=00
	fi

	cur=$(diag_efs get /nv/item_files/ims/IMS_enable 2>/dev/null |
		tail -n 1 | sed 's/.*== //' | tr -d ' \r')
	[ "$cur" = "$want" ] && return 0

	tmp=/tmp/qcom-carrier-ims.$$
	if [ "$want" = "01" ]; then
		printf '\001' > "$tmp"
	else
		printf '\000' > "$tmp"
	fi
	diag_efs put "$tmp" /nv/item_files/ims/IMS_enable --force >/dev/null 2>&1
	rm -f "$tmp"
	diag_logtool req 4b13300001002f00 0x4b >/dev/null 2>&1
	sleep 3

	cur=$(diag_efs get /nv/item_files/ims/IMS_enable 2>/dev/null |
		tail -n 1 | sed 's/.*== //' | tr -d ' \r')
	if [ "$cur" != "$want" ]; then
		log "WARNING: could not set IMS_enable=$want for the generic carrier (read back '${cur:-unknown}')."
		return 1
	fi

	if [ "$want" = "01" ]; then
		log "Native generic IMS enabled (generic_ims=1); Gen_3GPP data profile stays active."
	else
		log "Native generic IMS disabled (generic_ims=0); Gen_3GPP data profile stays active."
	fi

	r=$(grep -l 4080000.remoteproc /sys/class/remoteproc/*/name 2>/dev/null | head -n 1)
	if [ -n "$r" ]; then
		r=${r%/name}
		echo stop > "$r/state"
		sleep 3
		echo start > "$r/state"
		qmi=$(ls /dev/wwan*qmi* 2>/dev/null | head -n 1)
		[ -n "$qmi" ] && wait_modem_back "$qmi"
	fi
	return 0
}

# 0 = the wanted MBN is active, 1 = left alone or failed.
provision_carrier_mbn() {
	local rel="$1" qmi file want active id attempts profile active_desc
	local is_generic_row=0 force_profile=0 exact_profile=0

	[ -n "$rel" ] || return 1

	profile=$(uci -q get qcom-carrier-autocfg.main.mcfg_profile 2>/dev/null)
	[ -n "$profile" ] || profile=auto
	if [ "$profile" = "off" ]; then
		log "Carrier MCFG dynamic loading is disabled; the modem uses the MCFG config that is already Active (requested: $rel)."
		return 1
	fi

	file=$(mbn_file "$rel") || {
		log "Carrier MCFG $rel is not in the firmware; leaving the active profile alone."
		return 1
	}

	# Carrier rows that select the tested Commercial-Reliance or Airtel hybrid
	# profiles rely on their IMS/data behaviour.  Keep them mandatory even when
	# the modem already exposes IMS through the stock Gen_3GPP profile, so an
	# existing IMS service cannot leave the board on that generic profile.
	# Airtel also requires an exact size match so the stock 11 KB data-only
	# Commercial-Airtel factory entry is not mistaken for the 60 KB hybrid.
	# NTC uses the same mandatory exact-size selection for its ROW hybrid.
	case "$rel" in
		"$RELIANCE_MBN") force_profile=1 ;;
		"$AIRTEL_MBN") force_profile=1; exact_profile=1 ;;
		"$NTC_MBN") force_profile=1; exact_profile=1 ;;
	esac

	# The factory ROW_Generic_3GPP fallback carries no IMS.  The official
	# Gen_3GPP profile does, so when the voice stack is present/enabled we
	# activate it and apply the IMS EFS items; otherwise leave the stock
	# fallback alone.  Other generic ROW paths are still data-only.
	case "$rel" in
		"$GENERIC_ROW_MBN")
			if board_has_ap_ims; then
				if [ ! -x "$VOLTE_SETUP_BIN" ] ||
				   [ "$(uci -q get ufivoice.main.volte)" != "1" ]; then
					log "Carrier MCFG $rel is the generic ROW profile and AP IMS is disabled; nothing to activate."
					rm -f "$MCFG_ATTEMPTS"
					return 0
				fi
				is_generic_row=1
			else
				# Native-IMS boards use the modem's own IMS stack.  The official
				# Gen_3GPP profile still supplies the generic data path; IMS is
				# controlled separately by provision_native_generic_ims().
				log "Carrier MCFG $rel is the generic ROW profile; activating it for the modem's native IMS stack."
			fi
			;;
		*common/row/*)
			log "Carrier MCFG $rel is the generic ROW profile; nothing to activate."
			rm -f "$MCFG_ATTEMPTS"
			return 0
			;;
	esac

	qmi=$(ls /dev/wwan*qmi* 2>/dev/null | head -n 1)
	[ -n "$qmi" ] || return 1

	want=$(wc -c < "$file" | tr -d ' ')
	active=$(pdc_active_size "$qmi")

	if [ "$active" = "$want" ]; then
		# A service restart restores 05 in stop_service, so re-assert the
		# pin when this package is the one that cleared it.
		[ -f "$MCFG_OWNED" ] && set_mcfg_autoselect_off
		log "Carrier MCFG $rel is already active ($want bytes)."
		rm -f "$MCFG_ATTEMPTS"
		[ "$is_generic_row" = "1" ] && provision_generic_row_voice "$qmi"
		return 0
	fi

	# Some profile that carries IMS is already serving.  Other carriers do not
	# restart the modem to swap one IMS profile for another; the tested
	# Commercial-Reliance and Airtel hybrid profiles are the exceptions and
	# are applied above their size/description check instead.
	if [ "$force_profile" != 1 ] && ims_stack_present; then
		log "The modem already runs its IMS stack; leaving the active MCFG profile alone."
		rm -f "$MCFG_ATTEMPTS"
		return 0
	fi

	# Issue #206: the board may already carry a factory config for this
	# carrier at a different size.  That one is calibrated for the board;
	# uploading a second, higher-version entry makes the modem run a profile
	# it may not be able to drive at all.  Leave the working one alone.
	# Forced profiles are not left on a stale factory entry of another size.
	active_desc=$(pdc_active_desc "$qmi")
	if [ "$force_profile" != 1 ] && pdc_desc_matches "$active_desc" "$rel"; then
		log "PDC config '$active_desc' already serves this carrier; leaving it active."
		rm -f "$MCFG_ATTEMPTS"
		[ "$is_generic_row" = "1" ] && provision_generic_row_voice "$qmi"
		return 0
	fi

	# Each attempt costs a modem restart, so do not loop over boots forever.
	attempts=$(cat "$MCFG_ATTEMPTS" 2>/dev/null || echo 0)
	case "$attempts" in ''|*[!0-9]*) attempts=0 ;; esac
	if [ "$attempts" -ge "$MCFG_MAX_ATTEMPTS" ]; then
		log "Carrier MCFG still not active after $attempts attempts; leaving it alone (remove $MCFG_ATTEMPTS to retry)."
		return 1
	fi

	log "Carrier MCFG: active profile is ${active:-unknown} bytes, want $rel ($want bytes)."

	set_mcfg_autoselect_off ||
		log "WARNING: could not disable MCFG auto-selection by SIM; the activation may revert."

	# Prefer a config the board already has for this carrier over uploading
	# another one.  pdc_id_for_carrier skips anything this package uploaded
	# (see the provenance file), so a factory entry wins even when its
	# version is the lower of the two -- issue #206 follow-up.
	if [ "$exact_profile" = "1" ]; then
		id=$(pdc_id_for_carrier "$qmi" "$rel" "$want")
	else
		id=$(pdc_id_for_carrier "$qmi" "$rel")
	fi
	if [ -n "$id" ]; then
		log "Using the existing PDC config $id for this carrier (no upload)."
	else
		log "Uploading $rel to the PDC store..."
		qmi_retry qmicli -p -d "$qmi" --pdc-load-config="$file" >/dev/null 2>&1
		id=$(pdc_id_for_size "$qmi" "$want")
		# Record it before activating: if the activation fails the entry is
		# still in the store, and the next boot must not treat it as factory.
		[ -n "$id" ] && mcfg_record_upload "$id" "$(pdc_info_for_id "$qmi" "$id" | cut -d' ' -f1)" "$want"
	fi
	if [ -z "$id" ]; then
		log "WARNING: the PDC store did not accept $rel."
		echo $((attempts + 1)) > "$MCFG_ATTEMPTS"
		return 1
	fi

	log "Activating MCFG $id (the modem restarts itself)..."
	qmi_retry qmicli -p -d "$qmi" --pdc-activate-config="software,$id" >/dev/null 2>&1
	wait_modem_back "$qmi" ||
		log "WARNING: the modem did not answer after the MCFG activation."

	active=$(pdc_active_size "$qmi")
	active_desc=$(pdc_active_desc "$qmi")
	if [ "$active" = "$want" ] ||
	   { [ "$exact_profile" != "1" ] && pdc_desc_matches "$active_desc" "$rel"; }; then
		rm -f "$MCFG_ATTEMPTS"
		if [ "$is_generic_row" = "1" ]; then
			log "Carrier MCFG $rel is active."
			provision_generic_row_voice "$qmi"
		elif ims_stack_present; then
			log "Carrier MCFG for $rel is active; the IMS stack is running."
		else
			log "Carrier MCFG for $rel is active but no IMS service appeared."
		fi
		return 0
	fi

	# The PDC size is not always the file size, so an unchanged size after the
	# restart does not by itself mean the activation failed.  This fallback
	# must not accept an older IMS-capable profile when a mandatory profile
	# was explicitly required.
	if [ "$force_profile" != 1 ] && ims_stack_present; then
		rm -f "$MCFG_ATTEMPTS"
		log "The IMS stack is running after activating $rel; treating the activation as done."
		return 0
	fi

	echo $((attempts + 1)) > "$MCFG_ATTEMPTS"
	log "WARNING: the MCFG activation did not stick (active profile is ${active:-unknown} bytes, wanted $want)."
	return 1
}

provision_network() {
	local apn="$1"
	local iptype="$2"
	local mode="$3"

	local cur_apn cur_iptype cur_proto cur_allowed cur_preferred
	cur_apn=$(uci -q get network.modem.apn || echo "")
	cur_iptype=$(uci -q get network.modem.iptype || echo "")
	cur_proto=$(uci -q get network.modem.proto || echo "")
	cur_allowed=$(uci -q get network.modem.allowedmode || echo "")
	cur_preferred=$(uci -q get network.modem.preferredmode || echo "")

	# RAT policy, in order of precedence:
	#   1. /etc/config/qcom-carrier-autocfg  allowed_mode
	#   2. the carrier table's Mode column -- custom-apns.tsv wins over the
	#      built-in table in lookup_carrier_profile()
	#   3. "3g|4g"
	# "4g" pins the modem to LTE: a call is then VoLTE or it fails, never a CS
	# call on UMTS.  That matters because the voice path picks its DSP session
	# from the IMS registration (ufi-voiced, voice_session()), so a CS call is
	# routed into the VoLTE session and is silent in both directions.
	local target_allowed target_preferred cfg_allowed cfg_preferred
	cfg_allowed=$(uci -q get qcom-carrier-autocfg.main.allowed_mode || echo "")
	cfg_preferred=$(uci -q get qcom-carrier-autocfg.main.preferred_mode || echo "")
	case "$cfg_allowed" in
		""|auto) target_allowed="$mode" ;;
		*)       target_allowed="$cfg_allowed" ;;
	esac
	[ -n "$target_allowed" ] || target_allowed="3g|4g"

	# A preferred mode only applies while more than one RAT is allowed, and it
	# has to be one of them: the proto hands it to --set-preferred-mode.
	target_preferred=""
	case "$target_allowed" in
		*4g*)
			if [ "${target_allowed#*|}" != "$target_allowed" ]; then
				[ -n "$cfg_preferred" ] || cfg_preferred="4g"
				case "|$target_allowed|" in
					*"|$cfg_preferred|"*) target_preferred="$cfg_preferred" ;;
				esac
			fi
			;;
	esac

	local mode_kv="" capability_read_ok=1
	mode_kv=$(carrier_modem_kv) || capability_read_ok=0
	carrier_read_mode_capability "$mode_kv"
	if [ "$CARRIER_MODE_IMMUTABLE" = "1" ]; then
		case "$cfg_allowed" in
			""|auto)
				target_allowed="$CARRIER_MODE_ALLOWED"
				target_preferred=""
				[ "$CARRIER_MODE_PREFERRED" = "none" ] ||
					target_preferred="$CARRIER_MODE_PREFERRED"
				;;
			*)
				if ! carrier_mode_policy_satisfied "$cfg_allowed" "$cfg_preferred"; then
					log "Explicit RAT policy '$cfg_allowed' (preferred '${cfg_preferred:-none}') cannot be applied: the modem supports only '$CARRIER_MODE_ALLOWED' (preferred '$CARRIER_MODE_PREFERRED')."
						fi
						;;
					esac
					fi

					if [ "$CARRIER_HAS_CAPABILITY" = "1" ]; then
					case "$cfg_allowed" in
						""|auto)
							if ! carrier_mode_pair_supported "$target_allowed" "$target_preferred"; then
								log "Generated RAT policy '$target_allowed' (preferred '${target_preferred:-none}') is not among the modem's supported combinations; leaving autogenerated mode settings unset."
								target_allowed=""
								target_preferred=""
							fi
							;;
					esac
					fi

	if [ "$capability_read_ok" = "0" ]; then
		case "$cfg_allowed" in
			""|auto)
				target_allowed=$(uci -q get network.modem.allowedmode || echo "")
				target_preferred=$(uci -q get network.modem.preferredmode || echo "")
				;;
		esac
	fi

					local cur_apn cur_iptype cur_proto cur_allowed cur_preferred cur_eps
	# `init_epsbearer=default` makes the modemmanager proto call
	# `mmcli --3gpp-set-initial-eps-bearer-settings` on every connect.  On the
	# HiMI/HMU05-family modem firmware (HIMI_U01_MODEM_V1.0 / HM02_MODEM_V1.2)
	# that call fails with QMI error 81 ("DS profile error:
	# invalid-parameter-length") and, because the command powers the modem down
	# before modifying the profile, leaves the modem re-probing (netifd:
	# "couldn't find modem", interface NO_DEVICE).  The profile is written
	# with qmicli by provision_modem_profile() instead.  UZ801 and UF02 share
	# the same HiMI baseband family as HMUF02-V5 (see /lib/himi-ok.sh).
	local target_eps="default"
	case "$(cat "$BOARD_NAME_FILE" 2>/dev/null)" in
		*hmu05*|*hmuf02v5*|*mifib-v12*|*uz801*|*uf02*) target_eps="none" ;;
	esac

	cur_apn=$(uci -q get network.modem.apn || echo "")
	cur_iptype=$(uci -q get network.modem.iptype || echo "")
	cur_proto=$(uci -q get network.modem.proto || echo "")
	cur_allowed=$(uci -q get network.modem.allowedmode || echo "")
	cur_preferred=$(uci -q get network.modem.preferredmode || echo "")
	cur_eps=$(uci -q get network.modem.init_epsbearer || echo "none")

	# An empty network.modem.dns is a valid state, not a reason to reconfigure:
	# with peerdns=1 the bearer supplies the resolvers.  It used to be a trigger,
	# so deleting the fixed pair below brought it straight back on the next boot.
	if [ "$cur_apn" != "$apn" ] || [ "$cur_iptype" != "$iptype" ] || [ "$cur_proto" != "modemmanager" ] || [ "$cur_allowed" != "$target_allowed" ] || [ "$cur_preferred" != "$target_preferred" ] || [ "$cur_eps" != "$target_eps" ]; then
		log "Configuring /etc/config/network: APN='$apn', IP-Type='$iptype', Allowed='$target_allowed', Preferred='${target_preferred:-none}'..."
		uci set network.modem=interface
		uci set network.modem.proto='modemmanager'
		uci set network.modem.device='qcom-soc'
		uci set network.modem.apn="$apn"
		uci set network.modem.iptype="$iptype"
		if [ "$target_eps" = "none" ]; then
			uci -q delete network.modem.init_epsbearer
		else
			uci set network.modem.init_epsbearer="$target_eps"
		fi
		uci set network.modem.peerdns='1'
		if [ -n "$target_allowed" ]; then
			uci set network.modem.allowedmode="$target_allowed"
		else
			uci -q delete network.modem.allowedmode
		fi
		if [ -n "$target_preferred" ]; then
			uci set network.modem.preferredmode="$target_preferred"
		else
			uci -q delete network.modem.preferredmode
		fi
		uci set network.modem.defaultroute='1'
		uci set network.modem.metric='10'
		uci commit network
		log "Network configuration updated. Reloading netifd..."
		"${NETWORK_INIT:-/etc/init.d/network}" reload
		sleep 3
	fi

	# Units provisioned before this change still carry the pair this script used
	# to write.  With peerdns=1 the bearer supplies DNS, so the pair only added a
	# second, distant resolver that is often unreachable or answers AAAA first.
	# Remove exactly the value that was shipped, and only while peerdns is on:
	# any other value is the operator's own and is left alone.  No reload here --
	# this runs once per unit and the next boot or bearer reconfigure picks it up,
	# which is cheaper than dropping the link to change a resolver list.
	if [ "$(uci -q get network.modem.peerdns)" = "1" ] &&
	   [ "$(uci -q get network.modem.dns)" = "8.8.8.8 1.1.1.1" ]; then
		uci -q delete network.modem.dns
		uci commit network
		log "Removed the fixed DNS pair 8.8.8.8 1.1.1.1; peerdns=1 supplies DNS."
	fi
}

provision_carrier_bands() {
	local m_path="$1"
	local mode="$2"
	local carrier="$3"
	local op_code="$4"
	local op_name="$5"
	local is_jio="${6:-0}"

	# HMUF02-V5-only guard: prevent affecting other board targets
	case "$(cat "$BOARD_NAME_FILE" 2>/dev/null)" in
		*hmu05*|*hmuf02v5*) ;;
		*) return 0 ;;
	esac

	if [ "$is_jio" = "1" ] && [ -n "$m_path" ]; then
		local cur_bands
		cur_bands=$(mmcli -m "$m_path" --output-keyvalue 2>/dev/null | awk -F': ' '/modem.generic.current-bands.value/ {print $2}')

		if echo "$cur_bands" | grep -qi -E '\<utran|\<geran'; then
			log "HMUF02-V5 (Jio): Restricting modem bands to LTE-only (B1/B3/B5/B8) to eliminate 2G/3G IRAT measurement gap crashes..."
			mmcli -m "$m_path" --set-current-bands="eutran-1|eutran-3|eutran-5|eutran-8" 2>/dev/null || true
		fi
	elif [ "$is_jio" = "0" ] && [ -n "$m_path" ]; then
		# Non-Jio carrier (Airtel, BSNL, Vi, Ncell, NTC, etc.): Restore all supported bands if previously restricted
		local sup_bands cur_bands all_bands=""
		sup_bands=$(mmcli -m "$m_path" --output-keyvalue 2>/dev/null | awk -F': ' '/modem.generic.supported-bands.value/ {print $2}')
		cur_bands=$(mmcli -m "$m_path" --output-keyvalue 2>/dev/null | awk -F': ' '/modem.generic.current-bands.value/ {print $2}')

		for b in $(echo "$sup_bands" | tr -s ', ' '\n'); do
			[ -n "$b" ] || continue
			all_bands="${all_bands:+${all_bands}|}$b"
		done

		if [ -n "$all_bands" ] && ! echo "$cur_bands" | grep -qi -E '\<utran|\<geran'; then
			log "HMUF02-V5 (Non-Jio Carrier '$carrier'): Restoring full multi-mode bands ($all_bands) for 2G/3G/4G support..."
			mmcli -m "$m_path" --set-current-bands="$all_bands" 2>/dev/null || true
		fi
	fi
}

reset_baseband_cache() {
	local m_path="$1"
	log "Flushing baseband radio cache requested for modem '$m_path'..."

	# Under pure-software modem operation with pristine stock firmware,
	# raw AT+CFUN=0/1 triggers a fatal baseband assertion (lte_ml1_common_dump.c:213).
	# For pure-software stability, raw AT+CFUN is strictly prohibited.
	log "Pure-software modem profile: raw AT+CFUN=0/1 is disabled to prevent baseband crash."

	# Cycle ModemManager power state via QMI DMS to ensure registration states are refreshed cleanly
	if [ -n "$m_path" ]; then
		mmcli -m "$m_path" --set-power-state-low 2>/dev/null || true
		sleep 1
		mmcli -m "$m_path" --set-power-state-on 2>/dev/null || true
		sleep 1
		mmcli -m "$m_path" -e 2>/dev/null || true
	fi
}

# The modem starts every bearer from its default 3GPP profile.  When that
# profile has an EMPTY APN the modem attaches with the subscription's default
# APN, and the network then refuses IPv4 on the APN we actually asked for:
#
#   couldn't start IPv4 network: QMI protocol error (14): 'CallFailed'
#   verbose call end reason (2,208): pdn-ipv4-call-disallowed
#   connection attempt #1 failed: pdn-ipv4-call-disallowed: IPv6 only allowed
#
# Writing the carrier APN into that profile fixes it, even though the APN in
# uci was already correct.  ModemManager's --3gpp-set-initial-eps-bearer-settings
# is meant to do this, but this modem firmware (HM02_MODEM_V1.2) rejects it
# with QMI error 81 ("DS profile error: invalid-parameter-length"), so write
# the profile with qmicli instead.
# Two spellings are in play: uci uses ipv4/ipv6/ipv4v6, --wds-modify-profile
# wants IP/IPV6/IPV4V6, and --wds-get-profile-list answers ipv4/ipv6/
# ipv4-or-ipv6.  Normalise both sides before comparing, or every run rewrites
# the profile.
qmi_pdp_type() {
	case "$1" in
		ipv4|IP) echo IP ;;
		ipv6|IPV6) echo IPV6 ;;
		*) echo IPV4V6 ;;
	esac
}

qmi_pdp_norm() {
	case "$1" in
		ipv4|IP|IPV4) echo ipv4 ;;
		ipv6|IPV6) echo ipv6 ;;
		*) echo ipv4v6 ;;
	esac
}

# qmicli and ModemManager both want the modem's QMI port.  A direct open steals
# the port from ModemManager and leaks client IDs until the pool is exhausted
# and ModemManager gives up with "ClientIdsExhausted", so always go through the
# QMI proxy (-p) the way the watchdog and sim-hotplug do.  Even then a client
# allocation can fail with "endpoint hangup" while ModemManager reprobes, so
# retry instead of failing the whole provision.
qmi_retry() {
	local i=0 out
	while [ "$i" -lt 8 ]; do
		out=$("$@" 2>&1)
		case "$out" in
			*"endpoint hangup"*|*"Transaction timed out"*|*"Resource temporarily unavailable"*)
				i=$((i + 1))
				sleep 3
				;;
			*)
				printf '%s\n' "$out"
				return 0
				;;
		esac
	done
	return 1
}

# The LTE attach context is a separate QMI object from the 3GPP profile.  The
# modem derives it from the default profile when the radio is turned off and
# back on, and it is what decides whether the network accepts an IPv4 PDN.  A
# stale IPv6 context refuses every IPv4 bearer with
# "pdn-ipv4-call-disallowed: IPv6 only allowed" no matter what the profile or
# uci say, which is exactly what happens after a reboot: the profile resets to
# empty, the modem attaches IPv6, and writing the profile afterwards is too
# late.  mmcli's --3gpp-set-initial-eps-bearer-settings is the intended lever
# but this firmware rejects it with QMI error 81.
qmi_attach_context() {
	local qmi="$1" out apn ipt

	out=$(qmi_retry qmicli -p -d "$qmi" --wds-get-lte-attach-parameters) || return 1
	apn=$(printf '%s\n' "$out" | awk -F': ' '/^[[:space:]]*APN:/ {print $2; exit}' | tr -d "'\r" | sed 's/[[:space:]]*$//')
	ipt=$(printf '%s\n' "$out" | awk -F': ' '/IP support type:/ {print $2; exit}' | tr -d "'\r" | sed 's/[[:space:]]*$//')
	printf '%s|%s\n' "$apn" "$ipt"
}

# --wds-get-lte-attach-parameters answers ipv4 / ipv6 / ipv4-or-ipv6.
attach_pdp_norm() {
	case "$1" in
		ipv4|IP|IPV4) echo ipv4 ;;
		ipv6|IPV6) echo ipv6 ;;
		*) echo ipv4v6 ;;
	esac
}

# ModemManager drops the modem object while it reprobes the QMI port, so a
# single "mmcli -L" can legitimately come back empty.
mm_modem_path() {
	local i=0 p
	while [ "$i" -lt 10 ]; do
		p=$(mmcli -L 2>/dev/null | grep -o '/org/freedesktop/ModemManager1/Modem/[0-9]*' | head -n 1)
		[ -n "$p" ] && {
			printf '%s\n' "$p"
			return 0
		}
		i=$((i + 1))
		sleep 2
	done
	return 1
}

cycle_modem_radio() {
	local m_path="$1"
	local qmi="$2"
	local i=0

	log "Cycling the modem radio so the LTE attach context picks up the new profile..."
	mmcli -m "$m_path" --set-power-state-low >/dev/null 2>&1 || {
		log "WARNING: could not power the modem down."
		return 1
	}

	# ModemManager usually brings the radio back on by itself; nudge it if not.
	while [ "$i" -lt 30 ]; do
		sleep 1
		mmcli -m "$m_path" --set-power-state-on >/dev/null 2>&1 && break
		i=$((i + 1))
	done

	# --set-power-state-on restores power but leaves ModemManager's modem
	# state 'disabled' after the low-power cycle; enable it again before
	# waiting for QMI (the low-power path otherwise times out and stays off).
	sleep 1
	mmcli -m "$m_path" -e >/dev/null 2>&1 || true

	# Wait until the modem answers QMI again.
	i=0
	while [ "$i" -lt 20 ]; do
		sleep 3
		qmicli -p -d "$qmi" --wds-get-lte-attach-parameters >/dev/null 2>&1 && return 0
		i=$((i + 1))
	done
	log "WARNING: the modem did not answer QMI after the radio cycle."
	return 1
}

provision_modem_profile() {
	local apn="$1"
	local iptype="$2"
	local qmi prof defnum cur_apn cur_pdp pdp want_ipt
	local m_path ctx ctx_apn ctx_ipt

	[ -n "$apn" ] || return 1

	qmi=$(ls /dev/wwan*qmi* 2>/dev/null | head -n 1)
	[ -n "$qmi" ] || {
		log "No QMI device found; skipping modem profile provisioning."
		return 1
	}

	defnum=$(qmi_retry qmicli -p -d "$qmi" --wds-get-default-profile-number=3gpp 2>/dev/null |
		awk -F"'" '/Default profile number/ {print $2; exit}')
	[ -n "$defnum" ] || defnum=1

	prof=$(qmi_retry qmicli -p -d "$qmi" --wds-get-profile-list=3gpp 2>/dev/null)
	cur_apn=$(printf '%s\n' "$prof" |
		awk -F"'" -v n="$defnum" '$0 ~ "\\[" n "\\] 3gpp" {f=1; next} f && /\[[0-9]+\] 3gpp/ {f=0} f && /APN:/ {print $2; exit}')
	cur_pdp=$(printf '%s\n' "$prof" |
		awk -F"'" -v n="$defnum" '$0 ~ "\\[" n "\\] 3gpp" {f=1; next} f && /\[[0-9]+\] 3gpp/ {f=0} f && /PDP type:/ {print $2; exit}')
	pdp=$(qmi_pdp_type "$iptype")

	if [ "$cur_apn" = "$apn" ] && [ "$(qmi_pdp_norm "$cur_pdp")" = "$(qmi_pdp_norm "$iptype")" ]; then
		log "Modem profile $defnum matches APN '$apn' / PDP type '$(qmi_pdp_norm "$iptype")'."
	else
		log "Modem profile $defnum has APN '${cur_apn:-<empty>}' / PDP type '${cur_pdp:-?}'; provisioning APN '$apn' / PDP type '$pdp'..."
		if qmi_retry qmicli -p -d "$qmi" --wds-modify-profile="3gpp,${defnum},apn=${apn},pdp-type=${pdp}" 2>&1 |
			grep -q "successfully modified"; then
			log "Modem profile $defnum updated."
		else
			log "WARNING: could not update modem profile $defnum; the bearer may fall back to the subscription's default APN."
			return 1
		fi
	fi

	# The profile alone does not change what the modem already attached with.
	want_ipt=$(qmi_pdp_norm "$iptype")
	ctx=$(qmi_attach_context "$qmi" 2>/dev/null) || ctx=""
	ctx_apn=${ctx%%|*}
	ctx_ipt=${ctx#*|}
	[ "$ctx" = "" ] && ctx_ipt=""

	if [ "$ctx_apn" = "$apn" ] && [ "$(attach_pdp_norm "$ctx_ipt")" = "$want_ipt" ]; then
		log "LTE attach context matches APN '$apn' / PDP type '$want_ipt'."
		return 0
	fi

	m_path=$(mm_modem_path)
	[ -n "$m_path" ] || {
		log "WARNING: no ModemManager modem; cannot refresh the LTE attach context."
		return 1
	}

	log "LTE attach context is APN '${ctx_apn:-<empty>}' / PDP type '${ctx_ipt:-?}'; refreshing it."
	cycle_modem_radio "$m_path" "$qmi" || return 1

	ctx=$(qmi_attach_context "$qmi" 2>/dev/null) || ctx=""
	ctx_apn=${ctx%%|*}
	ctx_ipt=${ctx#*|}
	if [ "$ctx_apn" = "$apn" ] && [ "$(attach_pdp_norm "$ctx_ipt")" = "$want_ipt" ]; then
		log "LTE attach context refreshed: APN '$apn' / PDP type '$want_ipt'."
		return 0
	fi
	log "WARNING: LTE attach context is still '${ctx_apn:-?}' / '${ctx_ipt:-?}'; the bearer may be refused."
	return 1
}

flush_bearer_cache() {
	local m_path="$1"
	local target_apn="$2"
	local target_iptype="$3"

	log "Flushing network interface and bearer caches..."

	# 1. Bring down netifd interface
	ifdown modem 2>/dev/null || true

	# 2. Disconnect and delete all existing ModemManager bearers
	if [ -n "$m_path" ]; then
		mmcli -m "$m_path" --simple-disconnect 2>/dev/null || true

		local bearer_list
		bearer_list=$(mmcli -m "$m_path" --output-keyvalue 2>/dev/null | grep -o '/org/freedesktop/ModemManager1/Bearer/[0-9]*' | sort -u)
		for b in $bearer_list; do
			log "Deleting obsolete bearer: $b"
			mmcli -m "$m_path" --delete-bearer="$b" 2>/dev/null || true
		done

		# 3. Write the carrier APN into the modem's default 3GPP profile: that
		#    profile is what the next bearer is started from.
		provision_modem_profile "$target_apn" "$target_iptype"
	fi
}

STORED_IMSI_FILE="/etc/qcom-carrier-autocfg/last_provisioned_imsi"

# Marker read by the modemmanager netifd proto handler so the deliberate
# teardown/reprobe during a carrier-cache/radio cycle is not reported as a
# DISCONNECT_FAILED error.  The PID makes a marker left by a crashed daemon
# harmless.
CARRIER_CYCLE_MARKER="${QCOM_CARRIER_CYCLE_MARKER:-/var/run/qcom-carrier-autocfg.cycle}"

carrier_cycle_begin() {
	mkdir -p "${CARRIER_CYCLE_MARKER%/*}" 2>/dev/null || true
	printf '%s\n' "$$" > "$CARRIER_CYCLE_MARKER" 2>/dev/null || true
}

carrier_cycle_end() {
	[ -f "$CARRIER_CYCLE_MARKER" ] || return 0
	[ "$(sed -n '1p' "$CARRIER_CYCLE_MARKER" 2>/dev/null)" = "$$" ] || return 0
	rm -f "$CARRIER_CYCLE_MARKER" 2>/dev/null || true
}

check_and_flush_radio_cache() {
	local m_path="$1"
	local target_apn="$2"
	local target_iptype="$3"
	local current_imsi="$4"
	local target_op_code="$5"
	local carrier_name="$6"
	local is_jio="${7:-0}"
	local target_mode="${8:-}"

	local stored_imsi
	stored_imsi=$(cat "$STORED_IMSI_FILE" 2>/dev/null || echo "")

	local cached_uci_apn
	cached_uci_apn=$(uci -q get network.modem.apn || echo "")

	local need_flush=0
	local preserve_ims=0
	# On an unchanged SIM, netifd can apply data settings without flushing IMS.
	if [ "$(cat "$BOARD_NAME_FILE" 2>/dev/null)" = "jz0145,v33" ] &&
		[ "$(uci -q get ufivoice.main.volte)" = "1" ] &&
		[ -n "$current_imsi" ] && [ "$stored_imsi" = "$current_imsi" ] &&
		[ "$cached_uci_apn" = "$target_apn" ]; then
		preserve_ims=1
	fi

	# 1. SIM identity check: Stored IMSI differs from current SIM
	if [ -n "$current_imsi" ] && [ "$stored_imsi" != "$current_imsi" ]; then
		log "SIM swap detected (stored IMSI='${stored_imsi:-none}', current IMSI='$current_imsi'). Radio cache flush required."
		need_flush=1
	fi

	# 2. Network config APN check
	if [ -n "$cached_uci_apn" ] && [ "$cached_uci_apn" != "$target_apn" ]; then
		log "APN mismatch detected in network cache: cached='$cached_uci_apn', SIM requires='$target_apn'"
		need_flush=1
	fi

	if [ -n "$m_path" ]; then
		local modem_kv
		modem_kv=$(mmcli -m "$m_path" -K 2>/dev/null)

		# 3. Baseband Operator ID check: If modem stack still holds another operator's session
		local cached_modem_op reg_state
		cached_modem_op=$(echo "$modem_kv" | awk -F': ' '/modem.3gpp.operator-code/ {print $2}' | tr -d ' \r\n')
		reg_state=$(carrier_kv_get "$modem_kv" "modem.3gpp.registration-state")
		if [ -n "$cached_modem_op" ] && [ "$cached_modem_op" != "--" ] && [ -n "$target_op_code" ] && [ "$cached_modem_op" != "$target_op_code" ]; then
			if [ "$reg_state" = "roaming" ]; then
				# The serving PLMN legitimately differs from the SIM's home PLMN.
				log "Modem is roaming on '$cached_modem_op' (SIM home '$target_op_code'); leaving the radio cache alone."
			else
				log "Operator mismatch in modem radio cache: modem is on '$cached_modem_op', SIM wants '$target_op_code'"
				need_flush=1
			fi
		fi

		# 4. Initial EPS Bearer APN check.  An EMPTY APN is a mismatch, not an
		#    unknown: it is exactly the state in which the network refuses IPv4
		#    (see provision_modem_profile).
		local cached_eps_apn
		cached_eps_apn=$(echo "$modem_kv" | awk -F': ' '/modem.3gpp.eps.initial-bearer.settings.apn/ {print $2}' | tr -d " '\r\n")
		if [ "$preserve_ims" = "0" ] && [ "$cached_eps_apn" != "--" ] && [ -n "$target_apn" ] && [ "$cached_eps_apn" != "$target_apn" ]; then
			log "Initial EPS bearer APN mismatch: radio cache has '${cached_eps_apn:-<empty>}', SIM requires '$target_apn'"
			need_flush=1
		fi

		# 5. Radio Band configuration check (HMUF02-V5-only: older modem OS 1.0 IRAT workaround)
		case "$(cat "$BOARD_NAME_FILE" 2>/dev/null)" in
			*hmu05*|*hmuf02v5*)
				local cur_bands
				cur_bands=$(echo "$modem_kv" | awk -F': ' '/modem.generic.current-bands.value/ {print $2}')
				if [ "$is_jio" = "1" ]; then
					if echo "$cur_bands" | grep -qi -E '\<utran|\<geran'; then
						log "HMUF02-V5: Radio band mismatch: Jio requires LTE-only, but radio cache contains 2G/3G bands"
						need_flush=1
					fi
				else
					if [ -n "$cur_bands" ] && ! echo "$cur_bands" | grep -qi -E '\<utran'; then
						log "HMUF02-V5: Radio band mismatch: '$carrier_name' requires 3G/4G multi-mode, but radio cache is locked to LTE-only"
						need_flush=1
					fi
				fi
				;;
		esac

		# 6. Radio Mode check
		local cur_modes resolved_mode cfg_mode want_3g=0
		cur_modes=$(carrier_kv_get "$modem_kv" "modem.generic.current-modes")
		resolved_mode="$target_mode"
		[ -n "$resolved_mode" ] || resolved_mode="3g|4g"
		cfg_mode=$(uci -q get qcom-carrier-autocfg.main.allowed_mode || echo "")
		case "$cfg_mode" in
			""|auto) ;;
			*) resolved_mode="$cfg_mode" ;;
		esac
		case "$resolved_mode" in
			*3g*) want_3g=1 ;;
		esac
		carrier_read_mode_capability "$modem_kv"
		if [ "$preserve_ims" = "0" ] && [ -n "$cur_modes" ]; then
			if [ "$is_jio" = "1" ]; then
				if [ "$want_3g" = "0" ] &&
				   [ "$CARRIER_MODE_IMMUTABLE" != "1" ] &&
				   echo "$cur_modes" | grep -qi -E '\<(3g|2g|utran|geran)'; then
					log "Radio mode mismatch: Jio LTE-only policy, but radio cache allows 2G/3G"
					need_flush=1
				fi
			elif [ "$want_3g" = "1" ] &&
			     ! echo "$cur_modes" | grep -qi '3g' &&
			     [ "$CARRIER_MODE_IMMUTABLE" != "1" ]; then
				log "Radio mode mismatch: '$carrier_name' policy needs 3G, but radio cache lacks 3G"
				need_flush=1
			fi
		fi

		# 7. Existing Bearer APN check: Check if any active bearer has a conflicting APN
		local bearer_count b_idx b_path b_apn
		bearer_count=$(echo "$modem_kv" | awk -F': ' '/modem.generic.bearers.length/ {print $2}' | tr -d ' \r\n')
		if [ -n "$bearer_count" ] && [ "$bearer_count" -gt 0 ] 2>/dev/null; then
			b_idx=1
			while [ "$b_idx" -le "$bearer_count" ]; do
				b_path=$(echo "$modem_kv" | awk -F': ' "/modem.generic.bearers.value\\[$b_idx\\]/ {print \$2}" | tr -d ' \r\n')
				if [ -n "$b_path" ]; then
					b_apn=$(mmcli -b "$b_path" -K 2>/dev/null | awk -F': ' '$1 ~ /^bearer\.properties\.apn[[:space:]]*$/ {print $2}' | tr -d " '\r\n")
					# IMS is managed separately from the Internet APN.
					case "$b_apn" in
						[iI][mM][sS]|[iI][mM][sS].*) b_apn="" ;;
					esac
					if [ -n "$b_apn" ] && [ "$b_apn" != "--" ] && [ "$b_apn" != "$target_apn" ]; then
						log "Bearer APN mismatch in bearer $b_path: cached='$b_apn', SIM requires='$target_apn'"
						need_flush=1
						break
					fi
				fi
				b_idx=$((b_idx + 1))
			done
		fi
	fi

	if [ "$need_flush" = "1" ]; then
		log "Radio cache mismatch confirmed. Flushing bearer cache for '$carrier_name' (APN: $target_apn)..."
		carrier_cycle_begin
		flush_bearer_cache "$m_path" "$target_apn" "$target_iptype"
		local m_state
		m_state=$(carrier_kv_get "$(mmcli -m "$m_path" -K 2>/dev/null)" "modem.generic.state")
		if [ "$m_state" != "connected" ]; then
			reset_baseband_cache "$m_path"
		fi
		carrier_cycle_end
		return 0
	else
		log "Radio cache fully matches SIM requirements for '$carrier_name'. No cache flush needed."
		return 1
	fi
}

connect_bearer() {
	local apn="$1"
	local iptype="$2"
	local imsi="$3"

	# NOTE: there is deliberately NO QMI-time / ATS_USER gate here.
	#
	# This function used to carry an HMUF02-V5-only block that waited up to 15 s for
	# qcom-time-daemon's /var/run/qcom-time-synced marker and then `return 1` --
	# refusing to bring up the LTE bearer unless the modem had confirmed an
	# ATS_USER SET.  That gate rested on the SCLK / ~900 s calibration-watchdog
	# premise, which is RETRACTED (see qcom-time-daemon.init); the real ~900 s
	# fix is the HiMI_OK guard (ledger §112.170), which is orthogonal to time.
	# Android sends the ATS_USER SET once at boot and never gates LTE attach on
	# it.  Attaching must therefore NOT depend on qcom-time-daemon, so that
	# qcom-carrier-autocfg stays device-agnostic and qcom-time-daemon stays an
	# optional, HMUF02-V5-only extra.

	(
		# fd 9, not 200: dash (and therefore the test harness's `sh`) only
		# parses single-digit fds in a redirection.  flock contends on the
		# open file, not the fd number, so this still excludes the watchdog
		# and sim-hotplug, which lock the same path.
		flock -x 9
		# The profile must be right before the bearer starts; it is what the
		# modem starts the PDN from.  It can cycle the radio if the attach
		# context is stale, so mark that teardown as deliberate too.
		carrier_cycle_begin
		provision_modem_profile "$apn" "$iptype"
		carrier_cycle_end
		log "Triggering netifd interface bring-up for modem (APN: '$apn', IP-Type: '$iptype')..."
		ifup modem 2>/dev/null || true
	) 9>/var/lock/modem-bearer.lock

	if [ -n "$imsi" ]; then
		mkdir -p /etc/qcom-carrier-autocfg 2>/dev/null || true
		echo "$imsi" > "$STORED_IMSI_FILE" 2>/dev/null || true
	fi
}

# tests/qcom-carrier-autocfg sources this file to exercise provision_network
# against a stub uci; stop before the daemon loop in that case.
if [ "${QCOM_CARRIER_AUTOCFG_LIB_ONLY:-0}" = "1" ]; then
	return 0 2>/dev/null || exit 0
fi

# Undo what an older build did to a carrier that already had a config: delete
# the entries this package uploaded and put the factory SIM-based
# auto-selection back.  Deletion needs --delete because a PDC entry cannot be
# restored once it is gone.
#
# Provenance decides what to delete when the upload file exists.  A unit that
# ran r10 has no such file, so the old heuristic -- within one description,
# every entry above the lowest version is a duplicate -- stays as the
# fallback.  The heuristic is wrong on a board whose upload carries the lower
# version (issue #206 follow-up, China Telecom), which is exactly why the
# provenance file exists; never let it delete a config it cannot prove it
# wrote when it has the record.
restore_mcfg() {
	local qmi="$1" do_delete="$2" rows dup own

	qmi=$(ls /dev/wwan*qmi* 2>/dev/null | head -n 1)
	[ -n "$qmi" ] || {
		echo "no QMI device" >&2
		return 1
	}

	rows=$(qmi_retry qmicli -p -d "$qmi" --pdc-list-configs=software 2>/dev/null | awk '
		/^[[:space:]]*Description:/ { d = $0; sub(/^[[:space:]]*Description:[[:space:]]*/, "", d); sub(/[[:space:]]+$/, "", d) }
		/^[[:space:]]*Status:/      { st = $2 }
		/^[[:space:]]*Version:/     { v = $2 }
		/^[[:space:]]*ID:/          { print d "|" v "|" st "|" $2 }')

	own=$(mcfg_uploaded_ids | tr '\n' ' ')
	dup=$(printf '%s\n' "$rows" | awk -F'|' -v own="$own" '
		function is_ours(id,   n, a, i) {
			if (own == "")
				return 0
			n = split(own, a, " ")
			for (i = 1; i <= n; i++)
				if (a[i] == id)
					return 1
			return 0
		}
		function lower(v, bv) {
			return bv == "" || length(v) < length(bv) ||
			       (length(v) == length(bv) && v < bv)
		}
		$1 == "" { next }
		{ n[$1]++; row[NR] = $0 }
		END {
			for (i = 1; i <= NR; i++) {
				split(row[i], f, "|")
				if (f[1] == "")
					continue
				min = ""
				group_has_ours = 0
				for (j = 1; j <= NR; j++) {
					split(row[j], g, "|")
					if (g[1] != f[1])
						continue
					if (is_ours(g[4]))
						group_has_ours = 1
					if (lower(g[2], min))
						min = g[2]
				}
				if (group_has_ours) {
					if (is_ours(f[4]))
						print "uploaded|" f[1] "|" f[2] "|" f[3] "|" f[4]
				} else if (n[f[1]] > 1 && f[2] != min) {
					print "duplicate|" f[1] "|" f[2] "|" f[3] "|" f[4]
				}
			}
		}')

	if [ -z "$dup" ]; then
		echo "No duplicate or uploaded PDC configs."
	else
		printf '%s\n' "$dup" | while IFS='|' read -r kind desc ver st id; do
			if [ "$do_delete" = "delete" ]; then
				[ "$st" = "Active" ] &&
					qmi_retry qmicli -p -d "$qmi" --pdc-deactivate-config="software,$id" >/dev/null 2>&1
				if qmi_retry qmicli -p -d "$qmi" --pdc-delete-config="software,$id" >/dev/null 2>&1; then
					echo "deleted ($kind): $desc $ver ($id)"
					mcfg_forget_upload "$id"
				else
					echo "FAILED to delete ($kind): $desc $ver ($id)" >&2
				fi
			else
				echo "$kind: $desc $ver ($id)"
				[ "$st" = "Active" ] &&
					echo "  qmicli -p -d $qmi --pdc-deactivate-config=software,$id"
				echo "  qmicli -p -d $qmi --pdc-delete-config=software,$id"
			fi
		done
		[ "$do_delete" = "delete" ] && wait_modem_back "$qmi"
	fi

	restore_mcfg_autoselect

	echo "PDC store now:"
	qmi_retry qmicli -p -d "$qmi" --pdc-list-configs=software 2>/dev/null |
		sed -n '/Description:/,/ID:/p'
}

case "${1:-}" in
	--restore-mcfg)
		shift
		delete=""
		[ "${1:-}" = "--delete" ] && delete=delete
		restore_mcfg "" "$delete"
		exit $?
		;;
	--stop)
		# Only restores the NV item if this package cleared it.  The marker
		# stays, so a following start re-clears 00.
		restore_mcfg_autoselect keep
		exit 0
		;;
esac

log "Started MSM8916 SIM Carrier Auto-Provisioning Engine"

INITIAL_BOOT_PROVISION=1
LAST_OPERATOR_CODE=""
LAST_IMSI=""
PDC_PRUNED=0

# Main event loop: monitor SIM state
while true; do
	# Check if ModemManager is running and detected a modem
	MODEM_PATH=$(mmcli -L 2>/dev/null | grep -o '/org/freedesktop/ModemManager1/Modem/[0-9]*' | head -n 1)

	if [ -n "$MODEM_PATH" ]; then
		if [ "$PDC_PRUNED" = "0" ] && pdc_prune_obsolete; then
			PDC_PRUNED=1
		fi
		MODEM_KV=$(mmcli -m "$MODEM_PATH" -K 2>/dev/null)
		SIM_PATH=$(echo "$MODEM_KV" | awk -F': ' '/modem.generic.sim/ {print $2}')
		SIM_IDX=$(echo "$SIM_PATH" | grep -o '[0-9]*$' | head -n 1)

		if [ -n "$SIM_IDX" ]; then
			SIM_KV=$(mmcli -i "$SIM_IDX" -K 2>/dev/null)
			OP_CODE=$(echo "$SIM_KV" | awk -F': ' '/sim.properties.operator-code/ {print $2}' | tr -d ' \r\n')
			OP_NAME=$(echo "$SIM_KV" | awk -F': ' '/sim.properties.operator-name/ {print $2}' | tr -d '\r\n')
			IMSI=$(echo "$SIM_KV" | awk -F': ' '/sim.properties.imsi/ {print $2}' | tr -d ' \r\n')

			if [ -n "$OP_CODE" ] && [ "$OP_CODE" != "--" ]; then
				stored_imsi=$(cat "$STORED_IMSI_FILE" 2>/dev/null || echo "")
				cached_uci_apn=$(uci -q get network.modem.apn || echo "")

				if [ "$OP_CODE" != "$LAST_OPERATOR_CODE" ] || [ "$IMSI" != "$LAST_IMSI" ] || [ "$stored_imsi" != "$IMSI" ] || [ "$INITIAL_BOOT_PROVISION" = "1" ]; then
					lookup_carrier_profile "$OP_CODE" "$OP_NAME" "$IMSI"

					is_jio=0
					case "$CARRIER_NAME" in
						*[Jj]io*) is_jio=1 ;;
					esac
					case "$OP_CODE" in
						4058[4-7][0-9]) is_jio=1 ;;
					esac
					case "$OP_NAME" in
						*[Jj]io*|*[Rr]eliance*|*"IN Loop"*) is_jio=1 ;;
					esac

					# Make sure a profile that carries IMS is active; it
					# is what lets the modem start its IMS stack.
					provision_carrier_mbn "$CARRIER_MBN"
					provision_native_ims_mode
					provision_native_generic_ims "$CARRIER_MBN"

					check_and_flush_radio_cache "$MODEM_PATH" "$CARRIER_APN" "$CARRIER_IPTYPE" "$IMSI" "$OP_CODE" "$CARRIER_NAME" "$is_jio" "$CARRIER_MODE"
					provision_network "$CARRIER_APN" "$CARRIER_IPTYPE" "$CARRIER_MODE"
					provision_carrier_bands "$MODEM_PATH" "$CARRIER_MODE" "$CARRIER_NAME" "$OP_CODE" "$OP_NAME" "$is_jio"

					if [ "$INITIAL_BOOT_PROVISION" = "1" ]; then
						# Device booted up with this SIM (e.g. swapped when powered off)
						INITIAL_BOOT_PROVISION=0
						connect_bearer "$CARRIER_APN" "$CARRIER_IPTYPE" "$IMSI"
						log "Boot-time carrier provisioning completed successfully. No reboot required."
						log "========================================================"
					elif [ "$OP_CODE" != "$LAST_OPERATOR_CODE" ] || [ "$IMSI" != "$LAST_IMSI" ] || [ "$stored_imsi" != "$IMSI" ]; then
						# Physical SIM was swapped while system was running (HOT-SWAP)
						log "HOT-SWAP: Live APN and baseband caches flushed."
						connect_bearer "$CARRIER_APN" "$CARRIER_IPTYPE" "$IMSI"
						log "Hot-swap handled live without reboot. Connection restored."
						log "========================================================"
					else
						# SIM is unchanged, but APN cache mismatch was detected and needs flush
						log "========================================================"
						log "RADIO CACHE MISMATCH DETECTED FOR CURRENT SIM ($CARRIER_NAME)"
						check_and_flush_radio_cache "$MODEM_PATH" "$CARRIER_APN" "$CARRIER_IPTYPE" "$IMSI" "$OP_CODE" "$CARRIER_NAME" "$is_jio" "$CARRIER_MODE"
						provision_network "$CARRIER_APN" "$CARRIER_IPTYPE" "$CARRIER_MODE"
						provision_carrier_bands "$MODEM_PATH" "$CARRIER_MODE" "$CARRIER_NAME" "$OP_CODE" "$OP_NAME" "$is_jio"
						connect_bearer "$CARRIER_APN" "$CARRIER_IPTYPE" "$IMSI"
						log "Radio cache refreshed and connection restored."
						log "========================================================"
					fi

					LAST_OPERATOR_CODE="$OP_CODE"
					LAST_IMSI="$IMSI"
				fi
			fi
		fi
	fi

	sleep 10
done
