#!/usr/bin/env bash
#
# build-recovery.sh - build the per-board MSM8916 recovery (rescue) boot image.
#
#   ./build-recovery.sh <board>      (run ./build-recovery.sh --help for the current list)
#   ./build-recovery.sh all
#   DRY_RUN=1 ./build-recovery.sh <board>   (show what would be packed, write nothing)
#
# Output: msm89xx/recovery/<board>.img
#
# Image recipe - the PRODUCTION kernel, a recovery initramfs:
#
#   kernel : copied verbatim out of the board's production boot image
#              openwrt/bin/targets/msm89xx/msm8916/
#                msm8916-openwrt-msm89xx-msm8916-generic-<board>-squashfs-boot.img
#            (gzipped Image with the board DTB already appended).  Reusing the
#            shipped kernel is the whole point: the rescue image can then never
#            drift from the kernel the device actually runs.  The previous
#            recipe built a SECOND kernel from msm89xx/config-6.12-recovery and
#            that drift is what left the first AP+STA image without USB.
#   ramdisk: gzip -9 of a newc cpio of msm89xx/recovery/irfs, plus the kernel
#            modules the initramfs needs (RECOVERY_MODULES below).  Those
#            modules must come from the SAME build as the kernel: they share
#            a vermagic, so a mixed pair only shows up as a WiFi oops at run
#            time.  check_kernel_pairing() refuses one.
#   cmdline: earlycon ignore_loglevel console=tty0 console=ttyMSM0,115200 panic=5 init_on_alloc=1 init_on_free=1
#            (the production "root=/dev/mmcblk0p14 rootfstype=squashfs" is
#            dropped: /init runs from the initramfs and never switch_roots, so
#            root= is dead weight that only invites a confusing mount attempt;
#            console=tty0 gives a display on the LCD boards once their panel
#            driver is loaded and /init draws the recovery banner)
#
# Reusing the production kernel has two consequences, both handled here:
#
#   * CONFIG_DEVTMPFS is NOT set (OpenWrt mounts a tmpfs and runs mdev), so
#     /init has to build /dev itself - see the mount block at the top of it.
#   * the wireless stack is built as MODULES, so the initramfs must carry
#     wcn36xx/mac80211/cfg80211/compat plus the WCNSS remoteproc set, and /init
#     has to insmod them.  Without them the image boots perfectly and simply
#     has no wlan0.
#
# Boards with GPT_RECOVERY=1 in msm89xx/image/msm8916.mk (hmuf02v5, jz02,
# jz0145, jz08c-v50, mf800b, mf800b-lcd, mifib-v12, mifid) flash this image to
# the dedicated 16 MiB 'recovery' GPT partition; other boards boot it one-shot
# from the running system with 'reboot-recovery'.
#
# Auth model: root shell on the USB ACM console and passwordless
# ssh root@192.168.10.1 (blank root password patch). The dropbear host key is
# generated at boot - nothing secret is baked into the image.
#
# Rebuilding the frozen binaries (only needed after an upstream bump):
#   irfs/bin/busybox            - busybox source tree configured with
#                                 msm89xx/recovery/busybox.config, CONFIG_STATIC=y
#   irfs/usr/sbin/dropbear      - bit-identical to the OpenWrt dropbear package
#                                 build (build_dir/.../root-msm89xx/usr/sbin/dropbear)
#   irfs/lib/ld-musl*, libgcc   - bit-identical to the toolchain rootfs copies
#                                 (build_dir/.../root-msm89xx/lib/)
#   irfs/sbin/reboot-mode-raw   - sources in msm89xx/package/ (reboot-edl)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd -P)"
REPO_DIR="$SCRIPT_DIR"
RECOVERY_DIR="$REPO_DIR/msm89xx/recovery"
IRFS="$RECOVERY_DIR/irfs"

BLUE="\033[1;34m"
GREEN="\033[1;32m"
RED="\033[1;31m"
NC="\033[0m"

msg() { printf "${BLUE}==>${NC} %s\n" "$*"; }
ok()  { printf "${GREEN}==>${NC} %s\n" "$*"; }
die() { printf "${RED}Error:${NC} %s\n" "$*" >&2; exit 1; }

# cmdline baked into the recovery image.  panic=5 so a panic reboots into
# production instead of parking the box in a dead rescue shell - the recovery
# boot is a one-shot PON reason, so a plain reboot always lands back in
# production.
RECOVERY_CMDLINE="earlycon ignore_loglevel console=tty0 console=ttyMSM0,115200 panic=5 init_on_alloc=1 init_on_free=1"

# Modules the initramfs has to carry, in insmod order.  Must match the list in
# msm89xx/recovery/irfs/init.
RECOVERY_MODULES="mdt_loader qcom_common qcom_pil_info qcom_wcnss_pil compat cfg80211 mac80211 wcn36xx"
# Optional modules copied when present in the board's production rootfs:
# panel-mipi-dbi is only packaged on MF601 (the other LCD boards use the
# built-in tinydrm st7735r driver).
RECOVERY_MODULES_OPTIONAL="panel-mipi-dbi"

# Board list - derived from the device definitions, stays in sync automatically.
list_boards() {
    grep -oE '^define Device/(generic-[a-z0-9_-]+|yiming-uz801v3)' \
        "$REPO_DIR/msm89xx/image/msm8916.mk" |
        sed -e 's|^define Device/generic-||' -e 's|^define Device/yiming-uz801v3$|uz801|'
}

check_board() {
    list_boards | grep -qx "$BOARD" \
        || die "Unknown board '$BOARD'. Known boards: $(list_boards | tr '\n' ' ')"
}

# The kernel always comes out of a production boot image.  RECOVERY_BOOT_IMG
# overrides which one - used to pair the initramfs with the kernel a device
# actually runs (dump p13, point here) instead of whatever bin/targets holds.
production_image() {
    if [ -n "${RECOVERY_BOOT_IMG:-}" ]; then
        echo "$RECOVERY_BOOT_IMG"
        return 0
    fi
    local device="generic-$1"
    [ "$1" != "uz801" ] || device="yiming-uz801v3"
    echo "$REPO_DIR/openwrt/bin/targets/msm89xx/msm8916/msm8916-openwrt-msm89xx-msm8916-$device-squashfs-boot.img"
}

# True when $1 is an ext2 filesystem image (superblock magic 0xef53 at byte 1080).
is_extlinux_bootfs() {
    local magic
    [ -f "$1" ] || return 1
    magic="$(dd if="$1" bs=1 skip=1080 count=2 status=none 2>/dev/null |
             od -An -tx1 | tr -d ' \n')"
    [ "$magic" = "53ef" ]
}

# Dump one file from an ext2 bootfs image with debugfs.
extract_bootfs_file() {  # <image> <path-inside-image> <output-file>
    local img="$1" path="$2" out="$3"
    command -v debugfs >/dev/null 2>&1 ||
        die "debugfs is required to read the extlinux boot image ($img)"
    rm -f "$out"
    debugfs -R "dump $path $out" "$img" >/dev/null 2>&1 || return 1
    [ -s "$out" ]
}

# Kernel build identity: decompressed size plus the UTS banner.  Modules are
# built against exactly one kernel build, and the banner is the only trace of
# that build that survives into a boot image.  Accepts an ext2 extlinux boot
# image, an ANDROID! boot image or a raw Image.
kernel_id() {
    local img="$1" tmp="" kern="$1" rc=0
    if is_extlinux_bootfs "$img"; then
        tmp="$(mktemp)" || die "mktemp failed"
        if ! extract_bootfs_file "$img" /boot/vmlinuz "$tmp"; then
            rm -f "$tmp"
            die "$img: ext2 boot image has no /boot/vmlinuz"
        fi
        kern="$tmp"
    fi
    python3 - "$kern" <<'PY' || rc=$?
import gzip, re, struct, sys
d = open(sys.argv[1], 'rb').read()
if d[:8] == b'ANDROID!':
    ksize = struct.unpack('<I', d[8:12])[0]
    page = struct.unpack('<I', d[36:40])[0]
    d = gzip.decompress(d[page:page + ksize])
elif d[:2] == b'\x1f\x8b':
    d = gzip.decompress(d)
m = re.search(rb'Linux version [^\x00]{0,200}', d)
if not m:
    sys.exit('%s: no UTS banner' % sys.argv[1])
print(len(d), m.group(0).decode(errors='replace'))
PY
    [ -n "$tmp" ] && rm -f "$tmp"
    return "$rc"
}

# The kernel the modules in build_dir were built against.
tree_kernel() {
    ls -t "$REPO_DIR"/openwrt/build_dir/target-*/linux-msm89xx_msm8916/Image 2>/dev/null | head -1
}

# Refuse to pair a production kernel with modules from a different build.
#
# They have the same vermagic (6.12.112), so the mismatch is invisible until the
# image runs: the 2026-11-01 hmuf02v5 image shipped an Oct-29 CI kernel with
# locally built Nov-1 modules and its WiFi AP oopsed in ieee80211_if_add while
# USB, SSH and the web UI stayed fine.
check_kernel_pairing() {
    local prod="$1" tk
    if [ -n "${RECOVERY_MODULE_DIR:-}" ]; then
        msg "Modules from $RECOVERY_MODULE_DIR (explicit - pairing is the caller's)"
        return 0
    fi
    tk="$(tree_kernel)"
    [ -n "$tk" ] || die "No built kernel under openwrt/build_dir/*/linux-msm89xx_msm8916/Image.
       Build it first: ./build.sh <board>"
    if [ "$(kernel_id "$prod")" != "$(kernel_id "$tk")" ]; then
        die "The production boot image and the built modules come from DIFFERENT kernel builds:
       boot image : $(kernel_id "$prod")
       build tree : $(kernel_id "$tk")
       Pairing them gives an image whose WiFi modules oops on load.
       Rebuild the board (./build.sh <board>) so its boot.img matches the tree, or
       pass RECOVERY_BOOT_IMG / RECOVERY_MODULE_DIR for a matching pair."
    fi
}

# Newest root-msm89xx/lib/modules/<ver> that actually contains wcn36xx.ko.
# The tree can hold several target dirs after a board switch; pick the built one.
module_dir() {
    local d
    if [ -n "${RECOVERY_MODULE_DIR:-}" ]; then
        [ -f "$RECOVERY_MODULE_DIR/wcn36xx.ko" ] && { echo "$RECOVERY_MODULE_DIR"; return 0; }
        return 1
    fi
    for d in $(ls -dt "$REPO_DIR"/openwrt/build_dir/target-*/root-msm89xx/lib/modules/*/ 2>/dev/null); do
        if [ -f "$d/wcn36xx.ko" ]; then
            echo "$d"
            return 0
        fi
    done
    return 1
}

# Kernel version a module was built for, taken from the module itself.  A
# RECOVERY_MODULE_DIR need not be named after the version.
module_version() {
    strings -a "$1/wcn36xx.ko" | sed -n 's/^vermagic=\([0-9][0-9.]*\).*/\1/p' | head -1
}

# Install this board's WiFi blobs into the initramfs tree.
#
# wcnss.mdt / the calibrated wlan NV / hostapd are per-board and are NOT
# interchangeable, so each board keeps its own recovery/<board>/ directory
# and only that directory is copied in.  Anything a previous board left
# behind is removed first - a mixed tree would silently ship the wrong
# firmware.  When the directory is missing it is fetched from a live
# device over ADB (--live) instead of dying.
install_blobs() {
    local b="$1"
    local src="$RECOVERY_DIR/blobs/$b"
    if [ ! -d "$src" ]; then
        if command -v adb >/dev/null 2>&1 &&
           adb devices 2>/dev/null | grep -qE 'device[[:space:]]'; then
            msg "No blobs for '$b'; fetching from a live device (--live)"
            "$RECOVERY_DIR/fetch-device-blobs.sh" "$b" --live || die "Blob fetch failed for '$b'."
        else
            die "No WiFi blobs for '$b'. Run:
       ./msm89xx/recovery/fetch-device-blobs.sh $b --live"
        fi
    fi
    msg "Installing '$b' blobs (WCNSS firmware, hostapd, libs) into the initramfs"
    rm -rf "$RECOVERY_DIR/irfs/lib/firmware"
    find "$RECOVERY_DIR/irfs/lib" -maxdepth 1 -name 'lib*.so*' \
        ! -name 'libc.so*' ! -name 'libgcc_s.so*' -delete
    cp -a "$src/." "$RECOVERY_DIR/irfs/"
    # Panel init firmware from the shared base-files (e.g. st7735s-128128.bin
    # for panel-mipi-dbi boards) is not a calibrated per-device blob; install
    # it after the board blob tree so the recovery panel driver can load it.
    if [ -d "$REPO_DIR/msm89xx/base-files/lib/firmware" ]; then
        mkdir -p "$RECOVERY_DIR/irfs/lib/firmware"
        cp -a "$REPO_DIR/msm89xx/base-files/lib/firmware/." "$RECOVERY_DIR/irfs/lib/firmware/"
    fi
    # OpenWrt ships a multicall Dropbear binary; argv[0] selects key generation.
    mkdir -p "$IRFS/usr/bin"
    ln -sfn ../sbin/dropbear "$IRFS/usr/bin/dropbearkey"
    # A blobs directory fetched before the station mode was removed still
    # carries the wpa_supplicant symlink; drop it so a stale tree cannot put it
    # back into the image.
    rm -f "$RECOVERY_DIR/irfs/usr/sbin/wpa_supplicant"
}

# Copy the wireless + WCNSS modules out of the production root into the
# initramfs.  They are built by the normal kernel build, so this fails loudly
# rather than shipping an image whose AP silently cannot exist.
install_modules() {
    local src ver m
    src="$(module_dir)" || die "No kernel modules found under openwrt/build_dir/*/root-msm89xx/lib/modules.
       The recovery image reuses the production kernel, so its modules must
       exist first: ./build.sh kernel <board>"
    ver="$(module_version "$src")"
    [ -n "$ver" ] || die "cannot read the kernel version from $src/wcn36xx.ko"
    msg "Installing kernel modules ($ver) into the initramfs"
    rm -rf "$RECOVERY_DIR/irfs/lib/modules"
    mkdir -p "$RECOVERY_DIR/irfs/lib/modules/$ver"
    for m in $RECOVERY_MODULES; do
        [ -f "$src/$m.ko" ] || die "module $m.ko is missing from $src"
        cp "$src/$m.ko" "$RECOVERY_DIR/irfs/lib/modules/$ver/$m.ko"
    done
    for m in $RECOVERY_MODULES_OPTIONAL; do
        if [ -f "$src/$m.ko" ]; then
            cp "$src/$m.ko" "$RECOVERY_DIR/irfs/lib/modules/$ver/$m.ko"
        else
            msg "Optional module $m.ko not in $src; skipping"
        fi
    done
}

# The recovery LCD dashboard reuses the production lcd-dashboard renderer with
# a recovery collector (irfs/usr/sbin/lcd-recovery-collect).  The package is
# only built on the LCD boards, so copy the binary when present and let /init
# fall back to its text banner otherwise.
install_dashboard() {
    local src="" f
    rm -f "$IRFS/usr/sbin/lcd-dashboard"
    for f in "$REPO_DIR"/openwrt/build_dir/target-*/root-msm89xx/usr/sbin/lcd-dashboard \
             "$REPO_DIR"/openwrt/build_dir/target-*/lcd-dashboard-*/ipkg-*/lcd-dashboard/usr/sbin/lcd-dashboard \
             "$REPO_DIR"/openwrt/build_dir/target-*/lcd-dashboard-*/.pkgdir/lcd-dashboard/usr/sbin/lcd-dashboard; do
        if [ -f "$f" ]; then
            src="$f"
            break
        fi
    done
    if [ -z "$src" ]; then
        msg "No lcd-dashboard build found; LCD recovery uses the text banner"
        return 0
    fi
    mkdir -p "$IRFS/usr/sbin"
    cp "$src" "$IRFS/usr/sbin/lcd-dashboard"
    chmod 755 "$IRFS/usr/sbin/lcd-dashboard"
    msg "Installed recovery LCD dashboard renderer from ${src#"$REPO_DIR"/}"
}

# Recovery LCD power behaviour must match production: same lcd-control idle
# timer/toggle and same PMIC pwrkey bridge -> rc.button/power handler.  Copy
# the tracked production scripts from the repo so the behaviour cannot drift;
# the initramfs has no UCI, but lcd-control falls back to the board default
# timeout and rc.button/power only needs board_name + missing uci for --msg
# lang (ignored).
install_power() {
    local f rel mode
    for rel in etc/rc.button/power sbin/pwrkey-monitor usr/sbin/lcd-control \
               usr/bin/board-profile usr/share/board-profiles.sh; do
        f="$REPO_DIR/msm89xx/base-files/$rel"
        [ -f "$f" ] || die "missing recovery power script: $f"
        mkdir -p "$(dirname "$IRFS/$rel")"
        cp "$f" "$IRFS/$rel"
        case "$rel" in
            usr/share/*) chmod 644 "$IRFS/$rel" ;;
            *) chmod 755 "$IRFS/$rel" ;;
        esac
    done
    msg "Installed recovery LCD power scripts and board profile database"
}

# Pack: initramfs -> gzip -> ANDROID! recovery image.
#
# On an ext2/extlinux production boot image the kernel comes from
# /boot/vmlinuz and the board DTB from /dtbs/qcom/<dts>.dtb; the two are
# recombined as an appended-DTB Android boot image for the recovery partition.
# Legacy ANDROID! production boot images are still accepted.
pack_image() {
    local b="$1"
    local prod="$2"
    local out="$RECOVERY_DIR/$b.img"
    local tmpdir kernel_file="" dtb_file="" dts=""
    tmpdir="$(mktemp -d)" || die "mktemp failed"

    if is_extlinux_bootfs "$prod"; then
        kernel_file="$tmpdir/vmlinuz.gz"
        dtb_file="$tmpdir/board.dtb"
        extract_bootfs_file "$prod" /boot/vmlinuz "$kernel_file" ||
            die "$prod: missing /boot/vmlinuz"
        dts="$(python3 - "$REPO_DIR/msm89xx/boards/$b.json" <<'PY'
import json, sys
print(json.load(open(sys.argv[1], encoding='utf-8'))['dts'])
PY
)" || die "cannot read DTS for board $b"
        extract_bootfs_file "$prod" "/dtbs/qcom/$dts.dtb" "$dtb_file" ||
            die "$prod: missing /dtbs/qcom/$dts.dtb"
    fi

    msg "Packing $b: production kernel + recovery initramfs"
    python3 - "$b" "$prod" "$IRFS" "$out" "$RECOVERY_CMDLINE" \
        "$kernel_file" "$dtb_file" <<'PY'
import gzip, os, struct, subprocess, sys

board, prod, irfs, out, cmdline, kernel_file, dtb_file = sys.argv[1:8]

def fdt_nodes(dtb):
    """Minimal flattened-device-tree walk -> [(path, {prop: bytes})]."""
    if dtb[:4] != b"\xd0\x0d\xfe\xed":
        sys.exit("DTB magic missing")
    totalsize, off_struct, off_strings, _ = struct.unpack(">IIII", dtb[4:20])
    dtb = dtb[:totalsize]
    strings = dtb[off_strings:]
    pos = off_struct
    path = []
    nodes = []
    while True:
        tok = struct.unpack_from(">I", dtb, pos)[0]
        pos += 4
        if tok == 1:  # FDT_BEGIN_NODE
            end = dtb.index(b"\0", pos)
            path.append(dtb[pos:end].decode("ascii", "replace"))
            pos = (end + 4) & ~3
            nodes.append(("/".join(path), {}))
        elif tok == 2:  # FDT_END_NODE
            path.pop()
        elif tok == 3:  # FDT_PROP
            plen, nameoff = struct.unpack_from(">II", dtb, pos)
            pos += 8
            end = strings.index(b"\0", nameoff)
            pname = strings[nameoff:end].decode("ascii", "replace")
            if nodes:
                nodes[-1][1][pname] = dtb[pos:pos + plen]
            pos = (pos + plen + 3) & ~3
        elif tok == 4:  # FDT_NOP
            pass
        elif tok == 9:  # FDT_END
            break
        else:
            sys.exit("bad FDT token 0x%x" % tok)
    return nodes

# --- initramfs: newc cpio, root-owned, reproducible ---------------------------
names = subprocess.run(["find", ".", "-print0"], cwd=irfs,
                       capture_output=True, check=True).stdout
p = subprocess.run(["cpio", "--null", "-o", "-H", "newc", "--owner", "root:root",
                    "--reproducible", "--quiet"],
                   cwd=irfs, input=names, capture_output=True)
if p.returncode != 0:
    sys.exit("cpio failed: " + p.stderr.decode(errors="replace"))
ram = gzip.compress(p.stdout, 9, mtime=0)

# --- kernel and DTB -----------------------------------------------------------
if kernel_file:
    kern = open(kernel_file, "rb").read()
    if kern[:2] != b"\x1f\x8b":
        sys.exit(prod + ": /boot/vmlinuz is not gzip-compressed")
    dtb = open(dtb_file, "rb").read()
    page = 2048
    hdr = bytearray(page)
    struct.pack_into("<8s10I", hdr, 0, b"ANDROID!",
                     0, 0x10008000, 0, 0x11000000,
                     0, 0x10f00000, 0x10000100,
                     page, 0, 0)
else:
    # Legacy ANDROID! production boot image with an appended DTB.
    d = open(prod, "rb").read()
    magic, ksize, kaddr, rsize, raddr, ssize, saddr, tags, page, hver, over = \
        struct.unpack("<8s10I", d[:48])
    if magic != b"ANDROID!":
        sys.exit(prod + ": not an ANDROID! or ext2 boot image")
    if page < 2048 or page & (page - 1):
        sys.exit(prod + ": bad page size %d" % page)
    kern = d[page:page + ksize]
    if len(kern) != ksize:
        sys.exit("%s: truncated kernel (%d of %d bytes)" % (prod, len(kern), ksize))
    if kern[:2] != b"\x1f\x8b":
        sys.exit(prod + ": kernel is not gzip-compressed")
    o = kern.find(b"\xd0\x0d\xfe\xed")
    if o < 0:
        sys.exit(prod + ": no appended DTB found")
    dtb = kern[o:]
    hdr = bytearray(d[:page])

# --- recovery invariants in the production DTB --------------------------------
if len(dtb) < 40 or dtb[:4] != b"\xd0\x0d\xfe\xed":
    sys.exit(prod + ": no valid DTB found")
nodes = fdt_nodes(dtb)
props_by_path = dict(nodes)
if not any(any(c == b"ramoops" for c in (props.get("compatible", b"").split(b"\0")))
           for _, props in nodes):
    sys.exit(prod + ": DTB has no ramoops node; every board recovery requires ramoops")
if board == "mf601stc-v02":
    for path in ("/soc@0/interconnect@400000",
                 "/soc@0/interconnect@500000",
                 "/soc@0/interconnect@580000"):
        st = props_by_path.get(path, {}).get("status", b"")
        if not st.startswith(b"disabled"):
            sys.exit(prod + ": MF601 ICC provider node %s is not disabled; "
                     "recovery must not probe the QCOM ICC path" % path)

# Recovery still boots from the Android recovery partition, so recombine the
# gzip kernel with its own board DTB.
if kernel_file:
    kern = kern + dtb
ksize = len(kern)

# --- rebuild the header ------------------------------------------------------
struct.pack_into("<I", hdr, 8, ksize)         # kernel_size
struct.pack_into("<I", hdr, 16, len(ram))     # ramdisk_size
hdr[64:64 + 512] = b"\0" * 512               # cmdline (production root= goes)
cm = cmdline.encode()
hdr[64:64 + len(cm)] = cm

def pad(x):
    return x + b"\0" * (-len(x) % page)

img = bytes(hdr) + pad(kern) + pad(ram)
if img[:8] != b"ANDROID!":
    sys.exit("header magic lost during packing")
tmp = out + ".tmp"
with open(tmp, "wb") as f:
    f.write(img)
os.replace(tmp, out)

print("    kernel   %d bytes (production kernel + board DTB)" % ksize)
print("    ramdisk  %d bytes gzip (%d bytes cpio)" % (len(ram), len(p.stdout)))
print("    image    %d bytes (%.2f MiB)" % (len(img), len(img) / 1048576))
PY
    local rc=$?
    rm -rf "$tmpdir"
    return "$rc"
}

COMMAND="${1:-}"

case "$COMMAND" in
    ""|help|-h|--help)
        echo "Usage: $0 <board|all>"
        echo "Boards: $(list_boards | tr '\n' ' ')"
        echo
        echo "Output: msm89xx/recovery/<board>.img"
        echo "Requires the board's production image: ./build.sh <board>"
        exit 0
        ;;
esac

if [ "$COMMAND" = "all" ]; then
    BOARDS="$(list_boards)"
else
    BOARD="$COMMAND"
    check_board
    BOARDS="$BOARD"
fi

for b in $BOARDS; do
    prod="$(production_image "$b")"
    [ -f "$prod" ] || die "No production boot image for '$b':
       $prod
       Build it first: ./build.sh $b"

    check_kernel_pairing "$prod"

    if [ "${DRY_RUN:-0}" = "1" ]; then
        msg "[dry-run] $b"
        msg "[dry-run]   kernel  <- $prod"
        msg "[dry-run]   modules <- $(module_dir || echo MISSING)"
        msg "[dry-run]   ramdisk <- $IRFS"
        msg "[dry-run]   output  -> $RECOVERY_DIR/$b.img"
        continue
    fi

    install_blobs "$b"
    install_modules "$b"
    install_dashboard
    install_power
    pack_image "$b" "$prod"
    ok "Recovery image ready: msm89xx/recovery/$b.img"
    sha256sum "$RECOVERY_DIR/$b.img"
done
