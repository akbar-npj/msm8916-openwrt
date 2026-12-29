#!/usr/bin/env bash
# fetch-device-blobs.sh <board> --live [--serial <id>]
# fetch-device-blobs.sh <board> <user@host>
#
# Pull the per-board WiFi firmware (wcnss.mdt + segments, wlan/prima NV) and a
# SAE-capable hostapd + its shared libraries from a live device into
# msm89xx/recovery/<board>/.
#
# Two ways to reach the device:
#   --live        over ADB.  adbd is put into root mode first (adb root,
#                 then the setprop trick); the firmware partition may need
#                 it.  hostapd/iw are looked up under /usr/sbin, /system/bin
#                 and /vendor/bin.
#   <user@host>   over SSH (a booted OpenWrt box: /lib/firmware, /usr/sbin).
#
# build-recovery.sh installs that directory into the initramfs for the SAME
# board only.  The blobs are not interchangeable - wcnss.mdt and the calibrated
# wlan NV are board-specific - so one directory per board is what stops a
# mifib-v12 build from silently carrying hmuf02v5 firmware.
#
# The blobs are git-ignored; run this once per board before building it.
set -euo pipefail

BOARD="${1:?usage: $0 <board> --live [--serial <id>]  |  $0 <board> <user@host>}"
shift
MODE=""
SERIAL=""
HOST=""
while [ $# -gt 0 ]; do
    case "$1" in
        --live) MODE="live" ;;
        --serial) SERIAL="${2:?--serial needs an argument}"; shift ;;
        --*) echo "unknown option: $1" >&2; exit 2 ;;
        *) HOST="$1" ;;
    esac
    shift
done
if [ -z "$MODE" ] && [ -z "$HOST" ]; then
    echo "usage: $0 <board> --live [--serial <id>]  |  $0 <board> <user@host>" >&2
    exit 2
fi

RECOVERY_DIR="$(cd "$(dirname "$0")" && pwd -P)"
DEST="$RECOVERY_DIR/$BOARD"
FW="$DEST/lib/firmware"

# Fetch one remote file into a local destination directory.
# $1 = remote path, $2 = local directory.  Returns non-zero if missing.
fetch_one() {
    local remote="$1" local_dir="$2"
    if [ "$MODE" = "live" ]; then
        adb ${SERIAL:+ -s "$SERIAL"} pull "$remote" "$local_dir/" >/dev/null 2>&1
    else
        scp -p "$HOST:$remote" "$local_dir/" >/dev/null 2>&1
    fi
}

# Run a command on the device.  $1 = command line.
run_on_device() {
    if [ "$MODE" = "live" ]; then
        adb ${SERIAL:+ -s "$SERIAL"} shell "$@"
    else
        ssh "$HOST" "$@"
    fi
}

if [ "$MODE" = "live" ]; then
    # adbd must run as root to read the firmware partition.  Try `adb root`
    # first, then the setprop trick (persist.sys.adb.auth 0,
    # service.adb.root 1, ctl.restart adbd).
    if ! run_on_device id | grep -q 'uid=0'; then
        adb ${SERIAL:+ -s "$SERIAL"} root >/dev/null 2>&1 || true
        adb ${SERIAL:+ -s "$SERIAL"} wait-for-device >/dev/null 2>&1 || true
        if ! run_on_device id | grep -q 'uid=0'; then
            run_on_device setprop persist.sys.adb.auth 0 || true
            run_on_device setprop service.adb.root 1 || true
            run_on_device setprop ctl.restart adbd || true
            adb ${SERIAL:+ -s "$SERIAL"} wait-for-device >/dev/null 2>&1 || true
        fi
    fi
    if ! run_on_device id | grep -q 'uid=0'; then
        echo "!! adbd is not root; firmware partition may be unreadable" >&2
    fi
fi

echo "[+] $BOARD <- $([ "$MODE" = live ] && echo "adb ${SERIAL:+$SERIAL}" || echo "$HOST")"
rm -rf "$DEST"
mkdir -p "$FW/wlan/prima" "$DEST/usr/sbin" "$DEST/lib"

# Firmware files live under /lib/firmware on OpenWrt and under /firmware
# (or /vendor/firmware) on stock Android builds.
echo "[+] fetching WCNSS processor firmware (wcnss.mdt + segments)"
found=0
for base in /lib/firmware /firmware /vendor/firmware /system/etc/firmware; do
    while read -r f; do
        [ -n "$f" ] || continue
        if fetch_one "$f" "$FW/"; then found=1; fi
    done < <(run_on_device ls "$base/wcnss.mdt" "$base/wcnss.b"* 2>/dev/null || true)
done
[ "$found" = 1 ] || echo "!! no wcnss.mdt found on the device"

echo "[+] fetching wlan/prima NV (WCNSS_qcom_wlan_nv.bin)"
for base in /lib/firmware /firmware /vendor/firmware /system/etc/firmware; do
    fetch_one "$base/wlan/prima/WCNSS_qcom_wlan_nv.bin" "$FW/wlan/prima/" \
        && break || true
done

fetch_bin() {
    # $1 = binary name, $2 = local destination.  Prints the remote path
    # that was fetched, so the lib walk can start from the real location.
    local name="$1" dest="$2"
    for cand in "/usr/sbin/$name" "/system/bin/$name" "/vendor/bin/$name"; do
        if fetch_one "$cand" "$(dirname "$dest")"; then
            chmod +x "$dest"
            echo "$cand"
            return 0
        fi
    done
    echo "!! $name not found on the device" >&2
    return 1
}

echo "[+] fetching hostapd"
BIN_HOSTAPD=$(fetch_bin hostapd "$DEST/usr/sbin/hostapd" || true)
echo "[+] fetching iw"
BIN_IW=$(fetch_bin iw "$DEST/usr/sbin/iw" || true)

# Library closure of the fetched binaries, resolved on the HOST with
# readelf (the device shell has no ldd): DT_NEEDED entries are read from
# each fetched ELF and every SONAME is located on the device and pulled
# in turn, transitively.  A missing indirect library makes the daemon
# exit with no useful message, so the walk must not stop early.
echo "[+] resolving shared libraries (transitive)"
if command -v readelf >/dev/null 2>&1; then
    queue=()
    [ -n "$BIN_HOSTAPD" ] && queue+=("$DEST/usr/sbin/hostapd")
    [ -n "$BIN_IW" ] && queue+=("$DEST/usr/sbin/iw")
    seen=" "
    while [ ${#queue[@]} -gt 0 ]; do
        f="${queue[0]}"; queue=("${queue[@]:1}")
        for soname in $(readelf -d "$f" 2>/dev/null | sed -n 's/.*NEEDED.*\[\(.*\)\]/\1/p'); do
            case "$soname" in
                libc.so|libgcc_s*|ld-musl*) continue ;;
            esac
            case "$seen" in *" $soname "*) continue ;; esac
            seen="$seen$soname "
            found=""
            for d in /system/lib64 /vendor/lib64 /system/lib /vendor/lib \
                     /lib /usr/lib /usr/lib64; do
                # The device shell does not report ls failures in its exit
                # code, so existence is read from the listing itself.
                if run_on_device ls -l "$d/$soname" 2>/dev/null \
                        | grep -q '^-'; then
                    found="$d/$soname"; break
                fi
            done
            if [ -n "$found" ]; then
                fetch_one "$found" "$DEST/lib/" && queue+=("$DEST/lib/$soname")
            else
                echo "!! could not find $soname on the device" >&2
            fi
        done
    done
else
    echo "!! readelf not found on the host; shared libraries not resolved" >&2
fi

echo "[+] stored under $BOARD:"
find "$DEST" -type f | sed "s|^$RECOVERY_DIR/|    |"
echo "[+] now run: ./build-recovery.sh $BOARD"
