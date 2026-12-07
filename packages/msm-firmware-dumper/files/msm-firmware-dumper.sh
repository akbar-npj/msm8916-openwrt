#!/bin/sh
# One-shot Qualcomm firmware dumper: mount partitions read-only,
# copy relevant blobs into /lib/firmware, set a marker to avoid
# re-running, and trigger a reboot. Accepts optional 'MCFG_PATH'
# env var to override the MCFG relative path within modem/persist.

# --- --help ---------------------------------------------------------------
case "${1:-}" in
	-h|--help)
		cat <<'USAGE'
Usage: msm-firmware-dumper [--help]

One-shot extraction of the Qualcomm modem/Wi-Fi firmware from the stock
partitions into /lib/firmware.  Runs at first boot, writes a marker, and
reboots once; on later boots it exits immediately.  Started by procd
(/etc/init.d/msm-firmware-dumper); takes no arguments.

Environment overrides:
  FW_DIR      install directory     (default /lib/firmware)
  FLAG        marker file           (default $FW_DIR/DUMPED)
  MCFG_PATH   MCFG path inside the modem/persist image
                                    (default image/modem_pr/mcfg/configs/mcfg_sw/
                                     generic/common/row/gen_3gpp)
  PARTLABEL_DIR  GPT/MBR label directory (default /dev/disk/by-partlabel)

Options:
  -h, --help   Show this help and exit

Log:  logread -e msm-fw-dumper
USAGE
		exit 0
		;;
esac

set -e
FW="${FW_DIR:-/lib/firmware}"
DEFAULT_FLAG="$FW/DUMPED"
DEFAULT_MCFG_PATH="image/modem_pr/mcfg/configs/mcfg_sw/generic/common/row/gen_3gpp"
DEFAULT_PARTLABEL_DIR="/dev/disk/by-partlabel"

MARKER="${FLAG:-$DEFAULT_FLAG}"
[ -f "$MARKER" ] && exit 0

log() { logger -t msm-fw-dumper "$*"; }

MNT="/tmp/mnt/msmfw"
STAGE="/tmp/msmfw-stage"
MCFG_REL="${MCFG_PATH:-$DEFAULT_MCFG_PATH}"
PARTLABEL_DIR="${PARTLABEL_DIR:-$DEFAULT_PARTLABEL_DIR}"

log "start (marker not present)"

# Prepare mount points, the staging tree and the target
mkdir -p "$MNT/modem" "$MNT/persist" "$FW/wlan/prima"
rm -rf "$STAGE"
mkdir -p "$STAGE/wlan/prima"

# Resolve a partition by GPT/MBR label only.
#
# There is deliberately no numeric fallback.  On a ported layout the numbers
# mean something else entirely -- on this project's GPT, p1 is fsc and p3 is
# the OpenWrt firmware partition, not the stock modem image -- so a guess would
# copy the wrong image into /lib/firmware and then mark the dump as complete.
# Refusing is recoverable (the marker is not written, the next boot retries);
# guessing is not.
find_part() {
  local name="$1" dev pname
  if [ -e "$PARTLABEL_DIR/$name" ]; then
    echo "$PARTLABEL_DIR/$name"
    return 0
  fi
  for dev in /dev/mmcblk[0-9]p[0-9]*; do
    [ -b "$dev" ] || continue
    pname="$(sed -n 's/^PARTNAME=//p' "/sys/class/block/$(basename "$dev")/uevent" 2>/dev/null)"
    if [ "$pname" = "$name" ]; then
      echo "$dev"
      return 0
    fi
  done
  return 1
}

MODEM_DEV="$(find_part modem || true)"
PERSIST_DEV="$(find_part persist || true)"

# Mount partitions read-only
MODEM_MOUNTED=0
if [ -n "$MODEM_DEV" ]; then
  if mount -t vfat -o ro,nosuid,nodev,noexec,iocharset=iso8859-1,codepage=437 "$MODEM_DEV" "$MNT/modem" 2>/dev/null || \
     mount -t vfat -o ro "$MODEM_DEV" "$MNT/modem" 2>/dev/null; then
    MODEM_MOUNTED=1
  else
    log "WARN: modem mount failed on $MODEM_DEV"
  fi
else
  log "WARN: modem partition not found"
fi

# The modem firmware is the entire purpose of this script.  If the modem
# partition cannot be read we must NOT write the marker: the init script
# short-circuits on the marker, so a false "success" here would permanently
# skip the dump and leave the modem without mba.mbn/modem.mdt (offline).
if [ "$MODEM_MOUNTED" -ne 1 ]; then
  umount "$MNT/persist" 2>/dev/null || true
  log "FAIL: modem partition unusable - NOT setting marker; will retry next boot"
  exit 1
fi

if [ -n "$PERSIST_DEV" ]; then
  # noload: do not replay the ext4 journal.  The mount is read-only, but a
  # dirty filesystem would otherwise be recovered on mount, and this script
  # must not be the reason a stock partition changes on disk.
  mount -t ext4 -o ro,noload,nosuid,nodev,noexec "$PERSIST_DEV" "$MNT/persist" 2>/dev/null || \
  mount -t vfat -o ro,nosuid,nodev,noexec "$PERSIST_DEV" "$MNT/persist" 2>/dev/null || \
  mount -o ro "$PERSIST_DEV" "$MNT/persist" 2>/dev/null || log "WARN: persist mount failed on $PERSIST_DEV"
else
  log "WARN: persist partition not found"
fi

# Copy if exists!
copy_if() {
  src="$1"; dst="$2"
  if [ -f "$src" ]; then
    cp -af "$src" "$dst" && log "copied $(basename "$src")" || return $?
  fi
  return 0
}

# Modem/Wi-Fi core blobs (search case-insensitively across common paths)
for img_dir in "$MNT/modem/image" "$MNT/modem/IMAGE" "$MNT/modem"; do
  [ -d "$img_dir" ] || continue
  for f in "$img_dir"/*; do
    [ -f "$f" ] || continue
    fname="$(basename "$f" | tr '[:upper:]' '[:lower:]')"
    case "$fname" in
      wcnss.*|modem.*|mba.mbn|cmnlib.*|keymaste.*)
        cp -af "$f" "$STAGE/$fname" && log "copied $fname"
        ;;
    esac
  done
done

# Wi‑Fi NV/configs required by wcn36xx (place under wlan/prima)
mkdir -p "$STAGE/wlan/prima"

for p in "$MNT/persist/WCNSS_qcom_wlan_nv.bin" "$MNT/persist/wlan/prima/WCNSS_qcom_wlan_nv.bin" \
         "$MNT/modem/image/wlan/prima/WCNSS_qcom_wlan_nv.bin" "$MNT/modem/IMAGE/WLAN/PRIMA/WCNSS_QCOM_WLAN_NV.BIN" \
         "$MNT/modem/wlan/prima/WCNSS_qcom_wlan_nv.bin"; do
  if [ -f "$p" ]; then
    cp -af "$p" "$STAGE/wlan/prima/WCNSS_qcom_wlan_nv.bin" && log "copied WCNSS_qcom_wlan_nv.bin"
    break
  fi
done

for p in "$MNT/modem/image/wlan/prima/WCNSS_cfg.dat" "$MNT/modem/IMAGE/WLAN/PRIMA/WCNSS_CFG.DAT" \
         "$MNT/modem/wlan/prima/WCNSS_cfg.dat"; do
  if [ -f "$p" ]; then
    cp -af "$p" "$STAGE/wlan/prima/WCNSS_cfg.dat" && log "copied WCNSS_cfg.dat"
    break
  fi
done

for p in "$MNT/modem/image/wlan/prima/WCNSS_qcom_cfg.ini" "$MNT/modem/IMAGE/WLAN/PRIMA/WCNSS_QCOM_CFG.INI" \
         "$MNT/modem/wlan/prima/WCNSS_qcom_cfg.ini"; do
  if [ -f "$p" ]; then
    cp -af "$p" "$STAGE/wlan/prima/WCNSS_qcom_cfg.ini" && log "copied WCNSS_qcom_cfg.ini"
    break
  fi
done

# Copy carrier configuration tree if present
for pr_dir in "$MNT/modem/image/modem_pr" "$MNT/modem/IMAGE/MODEM_PR" "$MNT/modem/modem_pr"; do
  if [ -d "$pr_dir" ]; then
    cp -af "$pr_dir" "$STAGE/" && log "copied modem_pr carrier configuration tree"
    break
  fi
done

# MCFG handling:
for mcfg_try in "$MNT/modem/$MCFG_REL/mcfg_sw.mbn" "$MNT/modem/image/modem_pr/mcfg/configs/mcfg_sw/generic/common/row/gen_3gpp/mcfg_sw.mbn"; do
  if [ -f "$mcfg_try" ]; then
    cp -af "$mcfg_try" "$STAGE/MCFG_SW.MBN" && log "MCFG from modem"
    break
  fi
done

# Honoring any user copied MCFG to /lib/firmware
[ -f "$FW/mcfg_sw.mbn" ] && ln -sf "$FW/mcfg_sw.mbn" "$FW/MCFG_SW.MBN" 2>/dev/null || true
[ -f "$FW/MCFG_SW.MBN" ] && ln -sf "$FW/MCFG_SW.MBN" "$FW/mcfg_sw.mbn" 2>/dev/null || true

sync

# Unmount and cleanup
umount "$MNT/modem" 2>/dev/null || true
umount "$MNT/persist" 2>/dev/null || true
rmdir "$MNT/persist" "$MNT/modem" 2>/dev/null || true

# ---- validate the staged set before it touches /lib/firmware --------------
# The modem needs a complete, single-source set.  A mixed one -- say the WLAN
# firmware from a different image -- is worse than none: it boots and then
# fails at runtime with a coexistence fatal, which is much harder to diagnose
# than a dumper that refused to mark itself done.
#
# Everything in $STAGE was copied in this run from one mount, so a complete
# staged tree is by construction one source.  That is the property the old
# in-place copy could not offer: a partial run left files behind and the next
# run merged a different set into them.
missing=""
for f in mba.mbn modem.mdt wcnss.mdt; do
  [ -f "$STAGE/$f" ] || missing="$missing $f"
done
# At least one modem segment; the glob must not match literally.
set -- "$STAGE"/modem.b[0-9][0-9]
[ -e "$1" ] || missing="$missing modem.bNN"

if [ -n "$missing" ]; then
  log "FAIL: staged firmware set incomplete:$missing - NOT installing, NOT setting marker"
  exit 1
fi

# WLAN calibration is needed for a usable radio, but its absence must not block
# the modem firmware -- that is what gets the device online.
warn=""
for f in WCNSS_qcom_wlan_nv.bin WCNSS_cfg.dat WCNSS_qcom_cfg.ini; do
  [ -f "$STAGE/wlan/prima/$f" ] || warn="$warn $f"
done
[ -z "$warn" ] || log "WARN: WLAN config missing:$warn - Wi-Fi may need manual repair"

# ---- install -------------------------------------------------------------
cp -af "$STAGE/." "$FW/" || { log "FAIL: install into $FW failed - NOT setting marker"; exit 1; }

# Honoring any user copied MCFG to /lib/firmware
[ -f "$FW/mcfg_sw.mbn" ] && ln -sf "$FW/mcfg_sw.mbn" "$FW/MCFG_SW.MBN" 2>/dev/null || true
[ -f "$FW/MCFG_SW.MBN" ] && ln -sf "$FW/MCFG_SW.MBN" "$FW/mcfg_sw.mbn" 2>/dev/null || true

# Record what this run installed and where it came from.  Without this a
# firmware mismatch is invisible after the fact: the marker only says "done".
# Hash the staged set, not /lib/firmware -- that directory is a merge, so a
# blob left behind by an earlier run must not appear here as if we installed
# it.
{
  echo "source_modem=${MODEM_DEV:-none}"
  echo "source_persist=${PERSIST_DEV:-none}"
  echo "date=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  for f in "$STAGE"/mba.mbn "$STAGE"/modem.mdt "$STAGE"/wcnss.mdt \
           "$STAGE"/wlan/prima/WCNSS_qcom_wlan_nv.bin \
           "$STAGE"/wlan/prima/WCNSS_cfg.dat "$STAGE"/wlan/prima/WCNSS_qcom_cfg.ini; do
    [ -f "$f" ] && echo "$(md5sum "$f" | cut -d' ' -f1)  ${f#"$STAGE"/}"
  done
  :
} > "$FW/DUMPED.manifest" 2>/dev/null || log "WARN: could not write $FW/DUMPED.manifest"

rm -rf "$STAGE"

# Set marker and reboot once
touch "$MARKER"
log "Dumped!"

exit 0
