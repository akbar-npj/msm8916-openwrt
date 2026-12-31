# msm89xx recovery images

Rescue boot images for the msm8916 boards: a minimal kernel + initramfs that
gives a root shell over USB (ACM console + NCM network with SSH) and a one-line
The escape helper is `/sbin/reboot-edl` (Qualcomm EDL) or
`/sbin/reboot-bootloader` (fastboot); the web UI exposes both. Built with `./build-recovery.sh <board>`
from the repo root; output lands here as `<board>.img`.

## What the image is

```
kernel   the board's PRODUCTION kernel, lifted verbatim out of
         openwrt/bin/targets/msm89xx/msm8916/
           msm8916-openwrt-msm89xx-msm8916-generic-<board>-squashfs-boot.img
         (gzipped Image with the board DTB already appended)
ramdisk  gzip -9 of a newc cpio of irfs/ — busybox (static) + dropbear +
         reboot-mode-raw + /init + the kernel modules /init insmods
cmdline  earlycon ignore_loglevel console=tty0 console=ttyMSM0,115200 panic=5 init_on_alloc=1 init_on_free=1
         (the production "root=/dev/mmcblk0p14 rootfstype=squashfs" is dropped:
          /init runs from the initramfs and never switch_roots; console=tty0
          drives the LCD on boards that have one)
```

There is **no second kernel**. The rescue image runs the exact kernel the
device boots normally, so it can never drift from the thing it is rescuing.
The earlier recipe built its own kernel from `msm89xx/config-6.12-recovery`
(devtmpfs on, wcn36xx built in) and that drift is precisely what left the first
AP+STA image with a dead USB port: the production kernel has
**`CONFIG_DEVTMPFS` off** (OpenWrt mounts a tmpfs and runs `mdev`) and builds the
wireless stack as **modules**.

Both consequences are handled, and both are easy to reintroduce by accident:

* **No devtmpfs.** `/init` mounts a tmpfs on `/dev` and runs `mdev -s` instead. Skip
  that and `/dev` stays empty: dnsmasq dies with *"failed to seed the random
  number generator"* (no `/dev/urandom`) so there is no DHCP on USB or WiFi,
  `>/dev/ttyGS0` silently creates a **regular file** so the console never
  appears, and every `2>/dev/null` creates a file called `null`.
* **Wireless is modular.** `wcn36xx`, `mac80211`, `cfg80211`, `compat` and the
  WCNSS remoteproc set are `.ko` files. `build-recovery.sh` copies them into
  the initramfs and `/init` insmods them in dependency order. Without them the
  image boots perfectly, has no `wlan0`, and no AP. `wcn36xx` uses the shared
  patch-464 default `ra_start_rate=135` on every board.
* **Fast LCD boot text.** `kmod-drm-panel-mipi-dbi` is a **boot-stage module**
  (`/etc/modules-boot.d`, loaded by preinit's kmodloader right after the rootfs
  mount at ~2.4 s) rather than a late `/etc/modules.d` module (~14 s). The
  rootfs is already mounted there, so the driver loads `/lib/firmware/
  st7735s-128128.bin` and registers `fb0`/fbcon early. The tracked preinit
  hook `msm89xx/base-files/lib/preinit/06_lcd_early_logo` runs before the 7 s
  failsafe wait, creates `/dev/fb0` in preinit's tmpfs from sysfs, paints the
  `OpenWrt booting` logo, then sets the backlight to max. The same hook also
  starts a temporary `lcd-dashboardd` instance (first dashboard frame at
  ~5.4 s); procd starts the permanent instance at `S18lcd-dashboard` and the
  init script stops the preinit one via `/var/run/lcd-dashboardd.pid`.
  `lcd-control` runs at S16 and `pwrkey-monitor` at S15 so the power button
  works as soon as the dashboard is up, and `S20lcd-logo` skips the splash
  whenever the dashboard is enabled. Recovery loads `panel-mipi-dbi` first in
  its module loop, starts its LCD renderer before the USB gadget/network
  setup, and paints the first dashboard frame before lighting the backlight.
* **The LCD is a module on MF601.** `panel-mipi-dbi.ko` is copied when present
  and the shared base-files panel firmware (`st7735s-128128.bin`) is added to
  `/lib/firmware`; `/init` loads the panel module, `mdev -s` creates `/dev/fb0`
  and lights the backlight. Other LCD boards use the built-in tinydrm `st7735r`
  driver. Without the module/blob the kernel still boots but has no `fb0` and
  the screen stays dark.
* **Recovery LCD dashboard.** `build-recovery.sh` copies the production
  `lcd-dashboard` renderer when the build tree has it. `/init` runs it with
  `irfs/usr/sbin/lcd-recovery-collect`, which writes the renderer's
  `view`/`state` files from rescue data (no ModemManager/UCI, and no SIM or
  cellular data because recovery does not enable the SIM). The top band shows
  `AP ON`/`AP OFF` + `RECOVERY`; tiles show Wi-Fi clients, battery, CPU
  temperature and the number of previous-boot pstore records; the bottom band
  cycles every 8 s through `SSID/KEY`, `IP/SSH+WEB` and `PSTORE/EDL`. Board
  colour order and icon set follow the production defaults (`rgb` on
  jz08c-v50 and mf800b-lcd, `modern` icons on mf800b-lcd). If the renderer was
  not built, `/init` falls back to the text recovery banner.
* **LCD behaviour matches production.** `build-recovery.sh` copies the tracked
  production `msm89xx/base-files/usr/sbin/lcd-control`,
  `sbin/pwrkey-monitor` and `etc/rc.button/power` into the initramfs and
  `/init` writes `/tmp/sysinfo/board_name` from the DT compatible string.
  `lcd-control` falls back to the same idle timeout as production's
  uci-defaults when UCI is absent (45 s on mf601stc-v02, 86400 s on
  mf800b-lcd, 60 s otherwise), so the panel blanks after 45 s on MF601.
  A single short power press toggles the LCD off/on; two short presses within
  400 ms reboot to normal OpenWrt; long press follows production. Recovery
  clears the lk2nd boot-failover cookie in the last misc block at startup and
  before rebooting, so a recovery boot + reboot does not trip failover into
  fastboot. The recovery dashboard loop is named `lcd-dashboardd` so
  `rc.button/power`'s shutdown/reboot screen can stop it like production.
* **Pstore/ramoops is universal.** `/init` mounts `pstore` at `/sys/fs/pstore`,
  so `console-ramoops-0` and `dmesg-ramoops-*` from the previous boot are
  readable on every board. Every board DTB must carry the `ramoops@8db00000`
  node; `build-recovery.sh` refuses to pack a production DTB without it (patch
  893 added the two missing boards, `uf02` and `uz801`).
* **MF601 ICC guard.** The MF601 recovery boot uses the production DTB with
  `bimc`/`pcnoc`/`snoc` disabled (enabled ICC caused an early random-memory
  oops and fastboot loop; other random-victim corruption still needs the
  separate `init_on_alloc=1 init_on_free=1` cmdline hardening).
  `build-recovery.sh` refuses to pack an MF601 image whose DTB does not
  disable those three provider nodes.

## Step by step: build, flash and run it

The whole procedure, in the order it has to happen. `<board>` is one of the
names `./build-recovery.sh --help` prints; the list is derived from the device
definitions in `msm89xx/image/msm8916.mk`, so it follows the tree instead of
being repeated here.

### 0. Prerequisites

* **The board's production image must already be built.** The recovery image
  steals its kernel and its modules from there, so there is nothing to compile
  but there is something to find:

  ```sh
  ./build.sh <board>          # produces openwrt/bin/targets/msm89xx/msm8916/
                              #   ...-generic-<board>-squashfs-boot.img
                              # and build_dir/.../root-msm89xx/lib/modules/<ver>/
  ./build-recovery.sh <board> # fails loudly if either is missing
  ```

* Host tools: `python3`, `cpio` (GNU, for `--reproducible`), `gzip`. No docker
  and no kernel build are involved any more.

### 1. Fetch the board's WiFi blobs (once per board)

The WCNSS firmware, the calibrated wlan NV and `hostapd` are device-specific
and are **not** committed. Pull them from a board that already runs OpenWrt
with a working AP:

```sh
./msm89xx/recovery/fetch-device-blobs.sh <board> root@<running-box>
```

They land in `msm89xx/recovery/blobs/<board>/` (git-ignored). Skip this and
step 2 stops with *"No WiFi blobs for ..."*.

### 2. Build

```sh
./build-recovery.sh <board>              # or: ./build-recovery.sh all
DRY_RUN=1 ./build-recovery.sh <board>    # show paths + module source, write nothing
```

Expected output ends with the sizes and a sha256:

```
==> Installing '<board>' blobs (WCNSS firmware, hostapd, libs) into the initramfs
==> Installing kernel modules (6.12.112) into the initramfs
==> Packing <board>: production kernel + recovery initramfs
    kernel   6585767 bytes (from the production boot image)
    ramdisk  5401367 bytes gzip (12069376 bytes cpio)
    image    11991040 bytes (11.44 MiB)
```

11.44 MiB has to fit the 16 MiB `recovery` partition (`p17`). A future kernel
or module set that pushes it past 16 MiB would be silently truncated by the
flash below, so compare `stat -c %s <board>.img` with the partition size.

### 3. Flash it to the recovery partition

From the **running system** (production or an older recovery), over SSH:

```sh
cat msm89xx/recovery/<board>.img | ssh root@192.168.10.1 'cat > /tmp/r.img'
ssh root@192.168.10.1 'sha256sum /tmp/r.img'      # must match the build output
ssh root@192.168.10.1 'dd if=/tmp/r.img of=/dev/mmcblk0p17 bs=1M conv=fsync; sync'
```

**`conv=fsync` is not optional.** Without it `dd` returns as soon as the data is
in the page cache; `sync` only *starts* writeback, and a `reboot` issued right
after resets the controller with pages still dirty. Measured on hmuf02v5:
`dd` reported `11991040 bytes copied, 0.085 s, 134 MB/s`, the immediate readback
matched the new hash — and the next boot ran the **previous** image, because
the whole write was lost. A real write takes ~1.25 s at ~9 MB/s.

Verify against the flash, not against the cache:

```sh
ssh root@192.168.10.1 'echo 3 > /proc/sys/vm/drop_caches; \
    dd if=/dev/mmcblk0p17 bs=11991040 count=1 2>/dev/null | sha256sum'
```

That must equal `sha256sum msm89xx/recovery/<board>.img`. Reading it back
*without* dropping the cache proves nothing — it reads the page cache you just
filled.

If the running system has no `/dev/mmcblk0p17` (an older recovery image built
before the block-node fix), run `mdev -s` once first.

### 4. Boot into it

```sh
ssh root@<box> reboot-recovery -f
```

`-f` matters: the graceful path (`ifdown -a`, `killall5`, `umount -a`) hangs
when a modem bearer is up and the box just sits there. From inside recovery the
equivalent is `reboot-mode-raw recovery`.

On a gated board the power button also works: hold it ~20 s for a PMIC hard
reset, which lands in recovery (see *Entering recovery* below).

### 5. Check it came up — over USB first

1. Host `dmesg`: `1d6b:0104` *OpenWrt / OpenWrt Recovery*, a new
   `/dev/ttyACM*` and a new network interface.
2. The host should get a `192.168.10.x` lease within ~10 s. **If it does not,
   the box still answers**: put a static `192.168.10.2/24` on that interface and
   `ssh root@192.168.10.1`. DHCP is a convenience, not a dependency.
3. On the box:

   ```sh
   ls /sys/class/net                 # br0  lo  usb0  wlan0
   iw dev                            # wlan0, type AP, ssid OpenWrt-Recovery
   ls /dev | grep mmcblk             # the eMMC nodes must be there
   ps w | grep -E 'hostapd|dnsmasq|dropbear|httpd'
   ```

4. Console: the ACM port gives a root shell with no login. It is re-spawned if
   it dies, and the banner is re-emitted every 5 s because boot-time output is
   lost when nobody is reading the port yet.

### 6. If USB does not come up at all

Work down this list — every row is a real failure seen on hardware:

| Symptom | Cause | Check |
|---|---|---|
| no ACM, no NIC | gadget never bound | `ls /sys/class/udc`, `cat /sys/kernel/config/usb_gadget/g1/UDC` |
| gadget present, console dead | `/dev/ttyGS0` missing, so the shell's redirection made a *file* | `ls -l /dev/ttyGS0` |
| no DHCP, box still pings | `/dev/urandom` missing, so dnsmasq exited | `cat /tmp/dnsmasq.err` |
| `/dev` almost empty | devtmpfs mount attempted on a kernel without it | `ls /dev` — `console`/`null`/`urandom` must exist |
| no `wlan0` | modules missing from the initramfs, or WCNSS firmware absent | `cat /proc/modules`, `cat /tmp/modules.err`, `dmesg | grep -i wcn` |
| `phy0` but no `wlan0` | backports mac80211 creates no default netdev | `iw phy phy0 interface add wlan0 type __ap` |

The first four are the same root cause (no devtmpfs). The `mdev` block at the
top of `/init` is the fix and must not be "simplified" back to a bare
`mount -t devtmpfs`.

### 7. Getting back to production

Recovery is **opt-in and one-shot**: the bootloader reads the PON reason once.
So:

* **Unplug and replug the board** (or just `reboot`) — it boots production. A
  recovery that is wedged, half-configured or stuck in a bad WiFi join is
  always escaped this way. Nothing in the recovery image writes the boot
  partition.
* `reboot-mode-raw bootloader` → fastboot; `/sbin/reboot-bootloader` wrapper
  (same); `/sbin/reboot-edl` → EDL
  `05c6:9008` for a full reflash.

### 8. WiFi

The **AP** is on by default: `OpenWrt-Recovery`, WPA2-PSK or WPA3-SAE,
passphrase `recovery`, bridged into `br0`, so a WiFi client gets a
`192.168.10.x` lease from the same dnsmasq as USB. That is the whole wireless
story — there is no station mode (see *Why there is no WiFi station mode*).

## What /init provides

* USB ConfigFS gadget `1d6b:0104` with `ncm.usb0` + `acm.GS0`
* Network: `br0` bridges the USB NCM link and the WiFi AP, carrying
  `192.168.10.1/24`; one `dnsmasq` serves `192.168.10.2`-`.20` on the bridge
  so USB *and* WiFi clients get an address automatically — the same shape as
  OpenWrt's `br-lan` + dnsmasq, except that it hands out **no default router
  and no DNS server**: the box is not a gateway, and advertising one would
  point a client's default route (or its resolver) at a link with no internet,
  so merely connecting to the recovery link would kill the user's network
* WiFi AP `OpenWrt-Recovery`, WPA2-PSK **and** WPA3-SAE, passphrase
  `recovery`, 802.11n (HT20, short GI) with WMM, bridged into `br0`
  (best-effort: a missing driver/firmware never blocks the USB/SSH path)
* Root shell on `/dev/ttyGS0` (ACM console, no auth) and
  `ssh root@192.168.10.1` with **no password** (OpenWrt
  `600-allow-blank-root-password.patch`; `/etc/passwd` field 2 is empty)
* Web UI on <http://192.168.10.1/> (busybox `httpd` + CGI in `/www`):
  upload a `*-sysupgrade.bin` for a fresh install (`sysupgrade -n` semantics),
  write a raw image to a single partition, reboot, reboot into fastboot, or
  reboot into EDL
* Status banner re-emitted every 5 s (boot-time output is lost when the host
  is not reading the ACM port yet), including the mounted pstore files
* Previous-boot crash log at `/sys/fs/pstore/console-ramoops-0` and
  `dmesg-ramoops-*` (pstore is mounted by `/init` on every board)
* LCD dashboard on boards with a display: `console=tty0`, panel driver +
  firmware, backlight managed by the production `lcd-control` script. The
  three-band renderer shows AP status + `RECOVERY`, Wi-Fi clients, battery,
  CPU temperature, pstore log count, and bottom pages cycling AP credentials /
  IP + SSH+WEB / pstore + EDL. 45 s idle blanks MF601, short power press
  toggles off/on, double press reboots to normal OpenWrt. Text banner fallback
  if the renderer is absent from the build tree.
* Green LED blink = alive; `/sbin/reboot-edl` → EDL `05c6:9008`;
  `/sbin/reboot-bootloader` → fastboot; web UI Power also offers Fastboot

Nothing secret is baked in: the dropbear host key is generated at first boot.

## Flashing

* Boards with `GPT_RECOVERY=1` in `msm89xx/image/msm8916.mk` (`hmuf02v5`,
  `jz02`, `jz0145`, `jz08c-v50`, `mf800b`, `mf800b-lcd`, `mifib-v12`, `mifid`,
  `mf601stc-v02`) have a dedicated 16 MiB `recovery`
  GPT partition (plus 1 MiB `misc`, matching the stock Android layout) — flash
  `<board>.img` there.
* Other boards: one-shot boot over fastboot (`fastboot boot <board>.img`).
* From the bootloader, `fastboot reboot recovery` boots the partition and
  `fastboot oem edl` drops straight into EDL `05c6:9008` — see
  [`Docs/RECOVERY`](../../Docs/RECOVERY/README.md#2-entering-recovery).

## Shipped (frozen) images

The rescue image is **not** rebuilt for every release.  It carries its own
kernel, DTB, initramfs and modules, so it does not care what is installed on
the eMMC — its only job is to bring a stick back.  A binary that has already
booted on hardware beats one built from today's tree, so a good image is
frozen and re-attached unchanged to every release by the release workflow
(see `Docs/RELEASING_FIRMWARE.md` §7.1).

| Board | File | Size | sha256 | kernel from | Hardware-verified |
| :---- | :--- | ---: | :----- | :---------- | :---------------- |
| `mifib-v12` | `mifib-v12.img` | 11 884 544 | `9fbde1fe6106497fb28b87795c165ed3b73d0c41b0f86f9c6619cad011d2cdd6` | its own `boot.img` (2026-11-01 build) | 2026-11-01 — p17 boot + `fastboot boot`; SSH, web UI, **WiFi AP `OpenWrt-Recovery` on wlan0**; 2026-12-30 Reset-to-defaults web UI added (kernel/DTB/initramfs otherwise unchanged); 2026-12-31 — rebuilt at PR #295 head `d339586` with the recovery CGI and page fixes (kernel, modules and blobs unchanged), board smoke test pending |
| `hmuf02v5` | `hmuf02v5.img` | 12 007 424 | `e6095fcb6eb7f0c70780ed6b21c89929fcbc711596170da334533745ca71451c` | the device's own p13 (25.12.6-r2 kernel) | 2026-11-01 — `fastboot boot` + p17 boot; SSH, web UI, `reboot-edl`, **WiFi AP `OpenWrt-Recovery` on wlan0 (hostapd, ch 6)**; 2026-12-30 Reset-to-defaults web UI added (otherwise unchanged); 2026-12-31 — rebuilt at PR #295 head `d339586` with the recovery CGI and page fixes (kernel, modules and blobs unchanged), board smoke test pending |
| `jz0145` | `jz0145.img` | 11 925 504 | `4460af391f907d85f67fa1ee87fe0486fbc4066533328f7c11444d16547c57c9` | its own production `boot.img` (2026-11-09 build) | 2026-11-09 — attached by the board contributor in #79; **not re-verified by the maintainer** (see below); 2026-12-30 Reset-to-defaults web UI added (otherwise unchanged); 2026-12-31 — rebuilt at PR #295 head `d339586` with the recovery CGI and page fixes (kernel, modules and blobs unchanged), board smoke test pending |
| `mifid` | `mifid.img` | 12 697 600 | `3adb73179dee7e6d5c430fb267750d62fd4f6c5254960c6385d61d2430b587f0` | its own production `boot.img` (2026-11-28 build) | built on the bench unit; frozen on `v25.12.6-r4` (added 2026-12-12); 2026-12-30 Reset-to-defaults web UI added (otherwise unchanged); 2026-12-31 — rebuilt at PR #295 head `d339586` with the recovery CGI and page fixes (kernel, modules and blobs unchanged), board smoke test pending |
| `mf800b-lcd` | `mf800b-lcd.img` | 12 183 552 | `2898268ad2aabe9300ced8e2153de12f17341da64831cd43e650469ce6e102b9` | its own production `boot.img` (2026-12-15 build) | 2026-12-31 — one-shot RAM boot via `fastboot boot`; SSH over USB reported `mf800b-lcd,generic`; web UI served and hid the raw partition card; returned to normal OpenWrt with boot/rootfs/recovery hashes unchanged. Installed p17 boot and real recovery sysupgrade for this image are not tested |
| `mf601stc-v02` | `mf601stc-v02.img` | 12 775 424 | `5f3b4765f8550aeb94ef93c8d9473d192971ca54128da989d0e64589a5bfc181` | its own production `boot.img` (25.12.7-r1 build, 2026-12-26) | 2026-12-27 — p17 boot/cold reset; **2026-12-30 — Reset-to-defaults web UI added and hardware-tested on MF601STC_V02 via USB: p17 boot, web UI served, POST `/cgi-bin/reset` erased `rootfs_data` and rebooted to clean r2 firmware with firmware unchanged and the test marker/settings gone**; frozen on `v25.12.6-r4` (updated 2026-12-30); 2026-12-31 — rebuilt at PR #295 head `d339586` with the recovery CGI and page fixes (kernel, modules and blobs unchanged), board smoke test pending |

All six frozen images now carry the **Reset to defaults** web UI (added by
replacing `/www/index.html` and adding `/www/cgi-bin/reset`; the board-specific
kernel, DTB, modules and WiFi blobs are unchanged). The reset path was
hardware-verified on MF601STC_V02 over USB; the other images need only their
normal board smoke test when next on the bench. All six now carry the PR #295
recovery CGI and page changes (board metadata matching, full-upload CRC,
corrected post-upload RAM accounting, and the LCD raw-partition refusal and
hidden raw card). The five rebuilt at `d339586` keep the kernel, DTB, modules
and WiFi blobs from `v25.12.6-r4` and need their board smoke test before any
hardware sign-off.

`mf800b`, `jz02` and `jz08c-v50` set `GPT_RECOVERY=1` but have **no frozen
image yet**. `flash.sh --mode migrate` and `--mode repartition` refuse them by
default when no matching
`recovery-<board>.img` is present. They accept `--allow-missing-recovery` to
create the recovery partition without flashing a rescue image; flash a verified
`recovery-<board>.img` later with `--mode bootloader` when it becomes available.
Never substitute another board's recovery image. `mf601stc-v02` and
`mf800b-lcd` use the frozen recovery images listed above. All boards keep
their unit's stock `sbl1`/`rpm`: `flash.sh --mode migrate` backs them up before
repartitioning and writes them back; the firmware ZIP supplies only
`aboot`, `hyp` and `tz`.

**`jz0145` — read this before trusting its row.** The 2026-11-11 build that was
verified on hardware (11 921 408 bytes, `22c7ce0d…`) was never published: the
only copy that reached the project is the 2026-11-09 attachment from #79, and
that is what `v25.12.6-r4` carries. It is a well-formed `ANDROID!` image with
the same `earlycon console=ttyMSM0,115200 panic=5` command line, and a recovery
lives in its own partition, so a bad one cannot brick a unit — but nobody has
watched this particular build boot. Replace the asset with a hardware-verified
build the next time a jz0145 unit is on the bench, and restore the verified
row above it.

### The kernel and the modules must come from one build

The image carries the production kernel plus `cfg80211`/`mac80211`/`wcn36xx`
copied out of the build tree.  Both report `vermagic=6.12.112`, so a mismatched
pair stays invisible until the image runs: the 2026-11-01 `hmuf02v5` image
paired an Oct-29 CI kernel with Nov-1 local modules, and `iw ... type __ap`
oopsed in `ieee80211_if_add` (level-1 translation fault) about 2.8 s in — no
`wlan0`, no AP, while USB/SSH, the web UI and `reboot-edl` were unaffected.
Rebuilding with the kernel and the modules taken from the *same* build fixed it.

`build-recovery.sh` now fingerprints both (decompressed size + the UTS banner,
which records the builder host and the toolchain) and **refuses to build a
mixed pair**.  Two ways to satisfy it:

* rebuild the board (`./build.sh <board>`) so its `boot.img` matches the tree, or
* pair the image with what a device actually runs:

  ```sh
  D=root@<device>
  ssh $D 'dd if=/dev/mmcblk0p13 of=/tmp/boot.img bs=4096; mkdir -p /tmp/km'
  ssh $D 'cp /rom/lib/modules/*/mdt_loader.ko /rom/lib/modules/*/qcom_common.ko \
      /rom/lib/modules/*/qcom_pil_info.ko /rom/lib/modules/*/qcom_wcnss_pil.ko \
      /rom/lib/modules/*/compat.ko /rom/lib/modules/*/cfg80211.ko \
      /rom/lib/modules/*/mac80211.ko /rom/lib/modules/*/wcn36xx.ko /tmp/km/'
  scp $D:/tmp/boot.img /tmp/hmu/boot.img
  scp "$D:/tmp/km/*.ko" /tmp/hmu/km/
  RECOVERY_BOOT_IMG=/tmp/hmu/boot.img RECOVERY_MODULE_DIR=/tmp/hmu/km \
      ./build-recovery.sh hmuf02v5
  ```

  Read the modules from `/rom`, never `/lib/modules` — an overlay copy would
  shadow the installed one.

`*.img` is git-ignored (24 MB of build output), so the hashes above are the
record. The images themselves live as assets of the `recovery-freeze-pr295`
release and the workflow copies them onto every new release
(`RECOVERY_SOURCE_TAG`), so a normal release needs no manual upload. Replacing
one means uploading it to that tag with `--clobber` and updating this table.
The workflow verifies the size and sha256 of every frozen image before any
checksum or asset upload.

Rebuild **only** on purpose, never "because there is a new release":

* a fix in the recovery userspace (`irfs/`: busybox, dropbear, dnsmasq,
  `/init`, the web UI),
* a security fix in the kernel the image carries,
* a DTB change for that board (panel, eMMC, regulator).

After rebuilding, boot it on hardware, confirm SSH, `reboot-edl` **and the WiFi
AP** (`iw dev` → `wlan0`, type AP, SSID `OpenWrt-Recovery`), and update the
table.  The frozen table is the record for the expected hash: update it and
the matching pin in `.github/workflows/build-and-release.yml` in the same
commit, so the two cannot drift apart.  `build-recovery.sh` refuses to build without
`blobs/<board>/` (WCNSS firmware + calibrated wlan NV), which is why this is a
local step and not a CI one.

## Enabling recovery on an install that already runs OpenWrt

`flash.sh --mode repartition` rewrites the GPT, adds `misc` + `recovery`,
installs the rescue image and wipes the overlay. It deliberately leaves
`boot`, `rootfs`, the bootloader and the radio partitions untouched. With
`--allow-missing-recovery` it creates the partitions without installing a
rescue image; flash the verified `recovery-<board>.img` later with `--mode
bootloader`.

That is enough for `reboot recovery` (aboot's stock BCB handling), but **not
enough for the 3-strike failover**, which also needs:

1. **`aboot.mbn` built with the failover code** (`BOOT_FAILOVER_COUNT`, see
   `msm89xx/image/lk2nd-patches/001-…`). A board flashed before that patch has
   an aboot that never touches the counter, so the failover silently does
   nothing. Symptom: the last 512-byte block of `misc` stays all-zero across
   reboots.
2. **`S99recovery-bootcount` from `reboot-edl` r4 in the *running* rootfs.**
   aboot increments the counter on every boot; only userspace clears it. With
   the hook missing the counter never resets and a perfectly healthy board
   drops into recovery every 3rd boot.

So after repartitioning, run `flash.sh --mode update` once (boot + rootfs from
the same build), and flash `aboot.mbn` if the board predates the failover
patch. Verify from the running system:

```sh
ls -l /etc/rc.d/S99recovery-bootcount           # must exist
dd if=/dev/mmcblk0p16 bs=512 skip=2047 count=1 2>/dev/null | od -An -tx1 | head -1
#  43 46 4b 4c NN  -> counter NN, cleared to 00 by the hook after a healthy boot
```

`misc` is p16 and `recovery` p17 on every gated board, so these offsets are
the same on `mf800b`, `mifib-v12` and `hmuf02v5`.

## Frozen binaries and how to rebuild them

| File | Provenance |
|---|---|
| `irfs/bin/busybox` | busybox built with `busybox.config` (`CONFIG_STATIC=y`) |
| `irfs/usr/sbin/dropbear` | bit-identical to the OpenWrt dropbear package build (`build_dir/.../root-msm89xx/usr/sbin/dropbear`) |
| `irfs/lib/ld-musl-aarch64.so.1`, `libc.so`, `libgcc_s.so.1` | bit-identical to the toolchain rootfs copies (`build_dir/.../root-msm89xx/lib/`) |
| `irfs/sbin/reboot-mode-raw` | built from `msm89xx/package/reboot-edl` sources |
| `irfs/usr/sbin/dnsmasq` | bit-identical to the OpenWrt dnsmasq package build (`build_dir/.../root-msm89xx/usr/sbin/dnsmasq`); needs `libubox`/`libubus` from `irfs/lib` |
| `irfs/usr/sbin/hostapd`, `irfs/usr/sbin/iw` + their `.so` libs (`irfs/lib/libnl*`, `libwolfssl*`/`libmbed*`) | **NOT frozen / not committed** - pulled per board from a live device by `fetch-device-blobs.sh` (a SAE-capable build; the board already serves WPA3 with it). `iw` is needed to create the AP interface. See the note below. |
| `irfs/etc/hostapd.conf` | WPA2 + WPA3 (SAE) AP `OpenWrt-Recovery`, passphrase `recovery` |
| `irfs/lib/modules/<ver>/*.ko` | **NOT frozen / not committed** - copied out of `build_dir/.../root-msm89xx/lib/modules/<ver>/` on every build, so they always match the packed kernel: `mdt_loader`, `qcom_common`, `qcom_pil_info`, `qcom_wcnss_pil`, `compat`, `cfg80211`, `mac80211`, `wcn36xx` (the list is `RECOVERY_MODULES` in `build-recovery.sh` and must stay in sync with the `insmod` loop in `/init`). Optional `panel-mipi-dbi.ko` is copied when present (`RECOVERY_MODULES_OPTIONAL`) |
| `irfs/usr/sbin/lcd-recovery-collect` | tracked shell script; writes the production renderer's `view`/`state` files from rescue-only data (no UCI/ModemManager and no SIM/cellular fields) |
| `irfs/usr/sbin/lcd-dashboardd` | tracked recovery loop; paints via the dashboard renderer, skips while backlight is 0, named so `rc.button/power` can kill it on shutdown/reboot |
| `irfs/usr/sbin/lcd-dashboard` | **NOT frozen / not committed** - copied out of `build_dir/.../root-msm89xx/usr/sbin/lcd-dashboard` (or the `lcd-dashboard` package build) on every build when present, so the recovery renderer stays in step with `packages/lcd-dashboard`; `/init` falls back to its text banner if absent |
| `irfs/etc/rc.button/power`, `irfs/sbin/pwrkey-monitor`, `irfs/usr/sbin/lcd-control` | **NOT frozen / not committed** - copied from the tracked `msm89xx/base-files/` scripts by `build-recovery.sh` on every build so recovery runs the exact production idle-timeout / toggle / double-press logic (UCI absent; `lcd-control` uses the board-default timeout fallback) |

### WiFi firmware and hostapd are fetched per board, not committed

The recovery image brings up a **WiFi AP** (`wcn36xx`) so the box is reachable
without a USB cable. Because the WCNSS processor firmware (`wcnss.mdt` +
segments), the board-specific WiFi NV (`wlan/prima/WCNSS_qcom_wlan_nv.bin`),
and the `hostapd` binary + its shared libs are **device-specific and must not
be committed**, they are copied from a live device before building:

```sh
./msm89xx/recovery/fetch-device-blobs.sh <board> <user@device>
./build-recovery.sh <board>
```

The blobs are stored per board under `blobs/<board>/` (git-ignored) and
`build-recovery.sh` copies **only that board's** directory into `irfs/`
before the build, deleting the previous board's firmware and libs first.
`wcnss.mdt` and the calibrated wlan NV are not interchangeable
(hmuf02v5 `62bb56b2…` vs mifib-v12 `41d715d8…`), so a mixed tree would ship
the wrong firmware silently.

The AP is **best-effort**: `init` runs it in a detached subshell, so a missing
driver/firmware never blocks the USB/SSH rescue path. Clients join
`OpenWrt-Recovery` with passphrase `recovery` over WPA2 or WPA3 and get a
DHCP lease on `192.168.10.x`.

After an upstream version bump, rebuild the binary from the matching source,
copy it into `irfs/`, and re-run `./build-recovery.sh <board>`.

## Why there is no WiFi station mode

The image used to run AP **and** station at once (`wlan1` + `wpa_supplicant`,
join your LAN from the web UI). It was removed: it is the fragile half of the
wireless path, for a benefit the AP already provides.

The station only helps when your client has a single radio that is already on
another network, or when you want the box reachable from *wired* machines on
your LAN rather than only from a client attached to `OpenWrt-Recovery`. Both
assume the box is healthy enough to run `wpa_supplicant` — and a healthy box on
your LAN is fixed in production over SSH, not from the rescue image. Meanwhile
the cost was real: two vifs on one radio, a second daemon, a DHCP hook, a CGI,
a UI card, and the whole `-EBUSY` scan-wedge family of traps.

If it is ever wanted back it is in git history (`a43efba`).

## Web UI (flash from a browser)

`busybox httpd` serves `/www` on port 80 and runs the CGIs in
`/www/cgi-bin`:

| Endpoint | Purpose |
|---|---|
| `GET /` | page: status, sysupgrade, single-partition flash, power buttons |
| `GET /cgi-bin/info` | JSON: kernel, uptime, free RAM, partition list |
| `POST /cgi-bin/flash?mode=sysupgrade` | body = `*-sysupgrade.bin` (tar) |
| `POST /cgi-bin/flash?mode=partition&target=<name>` | body = raw image |
| `POST /cgi-bin/reset` | erase `rootfs_data` (settings/packages) and reboot to a clean OpenWrt install; no firmware flash |
| `POST /cgi-bin/power?action=reboot\|fastboot\|edl` | reset to production, fastboot, or EDL 9008 |

The upload body is the **raw request body** (`fetch`/`XHR` send the File
directly), not multipart, so the CGI is a plain `cat > /tmp/upload.img` -
busybox httpd pipes the POST body to the CGI's stdin and sets
`CONTENT_LENGTH`.

Safety rules in `flash`:

* the body is buffered in a per-request staging directory under `/tmp` and the
  size is checked against `Content-Length` before anything is written - a
  short upload never touches the flash;
* `mode=sysupgrade` parses the fwtool trailer, requires `supported_devices` to
  name the runtime board exactly, and checks the trailer CRC over the whole
  upload before extraction; the CRC detects corruption across the upload and
  publisher authentication is separate;
* the archive's `CONTROL` board and `sysupgrade-<board>/` directory must agree
  with the metadata and the runtime board identity;
* the image must fit the target partition (size from
  `/sys/class/block/*/size`);
* `mode=sysupgrade` requires `sysupgrade-<board>/{kernel,root}` in the tar and
  writes them raw to the `boot`/`rootfs` partitions, then zeroes the head of
  `rootfs_data` so fstools formats a fresh overlay (that is what `-n` means).
  In the r2+ format `kernel` is the full **16 MiB ext2 bootfs image** (kernel +
  `/dtbs/qcom/*.dtb` + `/extlinux/extlinux.conf` + `/extlinux/board-id`), not a
  bare kernel: writing it replaces the old boot filesystem and restores DTB
  detection for the uploaded image. Writing an r1 `ANDROID!` boot image there
  would not create the ext2 layout lk2nd needs;
* raw single-partition writes are disabled on `mf800b-lcd`;
* partitions are resolved by `PARTNAME=` in `/sys/class/block/*/uevent`, so
  the code needs no udev and no hard-coded partition numbers.

The recovery partition can also be updated directly from a running OpenWrt
system with `flash-recovery <recovery-board>.img` (from the `reboot-edl`
package); it writes only `p17` with `conv=fsync`, checks the `ANDROID!` header,
board token, size and optional `--sha256`, and verifies the readback.  Bootloader
partitions (`aboot`/`hyp`/`tz`) still need EDL/fastboot because an interrupted
bootloader write can brick the unit.

The **Reset to defaults** button on the web UI erases only the configuration
overlay (`rootfs_data`) and reboots: settings and packages in the overlay are
gone, while the OpenWrt firmware, bootloader and radio/calibration partitions
are untouched — no firmware image is flashed. It is the same overlay wipe that
`sysupgrade -n` performs, and recovery formats a fresh overlay on next boot.

There is **no authentication** - same trust model as the passwordless SSH
root shell. Keep the recovery box on a network you control.

## Traps learned on hardware

* `/init` must never use `exec` redirection — a failed redirection kills PID 1.
* The console shell needs `setsid -c` to get a controlling tty.
* `/etc/shells` must exist and contain `/bin/ash`, or dropbear denies **every**
  auth method pre-authentication (`checkusername()` validates `pw_shell`).
* dropbear reads the password hash from `/etc/passwd` field 2 (musl has no
  `getspnam()`); `/etc/shadow` is dead weight but kept for the uid/gid lookup.
* LED class names come from the `function`/`color` bindings, not the DT node
  names — the init matches `/sys/class/leds/*` by substring (`red`, `green`).
* **wcn36xx AP mode drops group-addressed (broadcast/multicast) frames when
  the BSS is encrypted.** Measured on hmuf02v5 with WPA2-PSK: 20 unicast
  frames sent to the station arrived 20/20, while ~10 broadcast DHCP OFFERs
  arrived 0 times. Consequence: busybox `udhcpd` (which always *broadcasts*
  its reply) can never hand a lease to a WiFi client, and a client that sets
  the DHCP broadcast flag still cannot get one. That is why the image runs
  `dnsmasq`, which unicasts the reply to the client's MAC — DHCP then works
  over WPA2/WPA3. Anything else that needs broadcast over WiFi (IPv6 RA,
  mDNS) will not work; SSH/TCP/ARP-replies are unicast and do.
* **DHCP hands out no default router and no DNS server.** A rescue box is not a
  gateway, and `dhcp-option=3` pointing at it makes every client replace its
  default route the moment it connects — the box then has no internet, and the
  user reads that as "plugging the dongle in kills my network". The lease is
  address + prefix only; the client keeps its own route and resolver.
* `hostapd` must be started **in the foreground under a restart loop**, not
  with `-B`: `-B` calls `daemon()`, which closes stderr, so a startup failure
  leaves a zero-byte log. Also wait ~3 s after `wlan0` appears — starting
  hostapd in wcn36xx's firmware-bringup window enables the AP and tears it
  down again ~200 ms later.
* **`hostapd.conf` pins `channel=6` on purpose.** With `channel=auto` hostapd
  runs an ACS scan at every start, and a lost scan completion on this driver
  leaves the AP with no channel at all — a dead AP rather than a degraded one.
* **`ieee80211n=1` and `wmm_enabled=1` are both required for HT.** With only
  `hw_mode=g` the AP runs 802.11g (long preamble, no aggregation, ~2 Mbit/s tx
  measured); an HT AP that carries no WMM information element makes stations
  fall back to legacy rates anyway. Both are set, with `ht_capab=[HT20]` so
  the AP stays inside the one pinned channel. Verified on hmuf02v5: the phone
  associates at MCS 4 / 39 Mbit/s with `WMM/WME: yes`.

* **The production kernel has no devtmpfs.** `mount -t devtmpfs /dev` fails and
  leaves `/dev` empty; everything that needs a node then fails *silently*
  (dnsmasq: no `/dev/urandom`; the console: `>/dev/ttyGS0` creates a regular
  file; every `2>/dev/null` creates a file named `null`). `/init` falls back to
  `mount -t tmpfs` + `mdev -s`.
* **The eMMC is probed ~1 s after `/init` starts**, so the first `mdev -s` runs
  before `/sys/block/mmcblk0` exists and no `/dev/mmcblk0*` node is ever created.
  Consequence: the web UI's "write a partition" fails and a hand-run `dd` says
  *"can't open '/dev/mmcblk0p17': No such file or directory"*. `/init` waits for
  `/sys/block/mmcblk0` and rescans.
* **The backports mac80211 creates no default netdev.** Loading the modules
  gives you `phy0` and `iw phy` works, but `iw dev` is empty and hostapd has no
  interface. The AP interface must be made explicitly with
  `iw phy phy0 interface add wlan0 type __ap` (`__ap`, not `AP`).
* **`dd` to the recovery partition without `conv=fsync` loses the write.** It
  returns from the page cache, a readback confirms the new data, and the next
  boot still runs the old image. Always `conv=fsync`, then verify after
  `echo 3 > /proc/sys/vm/drop_caches`.

## Entering recovery

### mifib-v12: the power button is enough (verified on hardware)

Holding the **power button** (the PMIC `pm8941_pwrkey`) for ~20 s drives the
PMIC into a KPDPWR hard reset. The board then comes up in the recovery image -
verified on mifib-v12: 20 s hold from the running system, then recovery at
`192.168.10.1` with USB **and** WiFi working and `reboot-edl` available.

The entry therefore comes from the bootloader's hard-reboot-reason handling
(the PON reason of a power-key reset), not from the reset GPIO: on mifib-v12
the reset button now maps to EDL at power-on, while the long power-button hold
remains a separate path into recovery.

Note the side effect on a tethered board: the same hard reset fires on a long
hold while USB is plugged in, and VBUS re-powers the SoC, so a "power off"
hold reads as a reboot into recovery rather than an off state.

### Reset button entry: EDL on every board with a reset button

Holding the reset button while powering on now enters Qualcomm **EDL (9008)**
on every board that has a software-visible reset button. The board manifest
sets `boot.key_kind = "edl"` with the board's `key_gpio` and
`key_active_low`; `scripts/board-profiles.py lk2nd-dts` emits those into the
lk2nd control DTB and lk2nd posts `KEY_VOLUMEUP` + `KEY_VOLUMEDOWN` when the
button is held, which aboot handles as Emergency Download mode. Boards whose
reset is wired to the GPIO37 `FORCE_USB_BOOT` strap (`hmuf02v5`, `ufi001b`,
`ufi003`, `jz0145`) enter EDL in the PCL/PBL before lk2nd runs; the control
node carries the same software fallback.

`mf601stc-v02` (GPIO34), `mf800b`/`mifib-v12`/`mifid`/`jz08c-v50` (GPIO102),
`mf800b-lcd`/`uz801` (GPIO23 active-low), `uf02` (GPIO23 active-high) and
`uf896` (GPIO35) use the lk2nd runtime key. `jz02` has no software-visible
reset button (power button only); use `reboot-edl` or the fastboot path.
Recovery is still reachable through `reboot-recovery` / `reboot recovery`,
`fastboot reboot recovery`, and the 3-strike failover (recovery on every board
with a recovery partition; fastboot on the five boards without one). On
`mf601stc-v02`, holding WPS (GPIO107) at power-on still reports Volume Up and
boots recovery.

### Three software triggers

All three are handled by lk2nd (the aboot replacement built by
`generate_firmware.sh`):

1. **Hold the reset button at power-on** — enters EDL as described above.
2. **`reboot-recovery` from a running system.** Same infrastructure as
   `reboot-edl`: it sets the PON reboot reason to recovery, which lk2nd's
   `check_reboot_mode()` honours on the next boot. Works whenever OpenWrt is
   alive enough to run a command (SSH, serial, failsafe shell).
3. **Automatic boot failover.** lk2nd counts consecutive boots that never
   reach userspace in the last 512-byte block of the `misc` partition and
   boots the target from the selected board node's `lk2nd,failover` once the
   count reaches `BOOT_FAILOVER_COUNT` (3): **recovery** on every board with a
   recovery partition, **fastboot** on boards without one. OpenWrt clears the cookie in
   `S99recovery-bootcount` (reboot-edl package) as soon as userspace is up, so
   routine reboots of a healthy system never trip it. The recovery initramfs
   clears the same cookie at startup and before rebooting, so a rescue boot
   does not count toward failover. From recovery, the web UI “Reboot to
   Fastboot” button or `/sbin/reboot-bootloader` returns to fastboot;
   `/sbin/reboot-edl` enters EDL.

Bootloader patches live in `msm89xx/image/lk2nd-patches/` and are applied by
`generate_firmware.sh`, which also prepends the `DEFINES` to
`project/lk1st-msm8916.mk` - they must precede the project include or they are
silently ignored.

### Boot-failover cookie layout

Last 512-byte block of `misc` (1 MiB): `magic` (0x4C4B4643) + `count`.
Page 0 of `misc` holds the FFBM cookie and page 1 the recovery BCB, so the
tail is free. Writing from Linux is a single 512-byte `dd` at `seek=2047` of
`/dev/mmcblk0p16`.
