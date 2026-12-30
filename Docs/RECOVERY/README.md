# Recovery: the rescue image and the recovery partition

There are **two** separate rescue mechanisms on these sticks, and they are easy
to confuse:

| | Rescue image | Recovery partition |
| :-- | :-- | :-- |
| What it is | the production kernel + a rescue initramfs, booted from eMMC | a 16 MiB partition holding that image |
| Lives in | `recovery-<board>.img` in the release (frozen — see [`msm89xx/recovery`](../../msm89xx/recovery/README.md#shipped-frozen-images)) | partition **p17** (`recovery`) |
| How you start it | write it to `boot` with EDL/fastboot | power-on key, `reboot recovery`, `fastboot reboot recovery`, or 3 failed boots |
| Needs | nothing but the image | `GPT_RECOVERY=1` **and** a patched `aboot` |

Both are built from [`msm89xx/recovery/`](../../msm89xx/recovery/) — see that
README for what is inside the image (USB NCM + ACM gadget, SSH on
`192.168.10.1`, the browser uploader with **Reset to defaults**, and the WiFi
AP `OpenWrt-Recovery`). The **Reset to defaults** button erases only
`rootfs_data` (settings and installed packages) and reboots to a clean OpenWrt
install — no firmware is flashed, and the bootloader, kernel/rootfs and
radio/calibration partitions stay untouched. This page is about the
**partition** and how to get into it.

---

## 1. The partition layout

With `GPT_RECOVERY=1` the image writes 17 partitions instead of 15:

| # | Name | Size | Notes |
| - | :--- | :--- | :---- |
| 13 | `boot` | 64 MiB | kernel + DTB (lk2nd/appended) |
| 14 | `rootfs` | 128 MiB | squashfs — the cmdline pins `root=/dev/mmcblk0p14` |
| 15 | `rootfs_data` | remainder − 17 MiB | the writable overlay |
| 16 | `misc` | 1 MiB | FFBM cookie + recovery BCB + our failover counter |
| 17 | `recovery` | 16 MiB | the rescue image |

`misc` and `recovery` are appended **after** `rootfs_data` on purpose: every
partition number up to `p14` keeps its offset, so a stick that already runs
OpenWrt does not need its boot/rootfs moved.

Boards built with this layout today: **hmuf02v5**, **jz02**, **jz0145**,
**jz08c-v50**, **mf800b**, **mf800b-lcd**, **mifib-v12**, **mifid** and
**mf601stc-v02**. The other five keep the 15-partition layout (no
`misc`, no `recovery`) — the LuCI entry hides itself there and the failover
stays inert.

---

## 2. Entering recovery

### a) Hold the reset button at power-on → EDL

The reset button now enters **Qualcomm EDL (`05c6:9008`)**, not recovery, on
every board that exposes it. The board manifest sets
`boot.key_kind = "edl"`, `boot.key_gpio` and `boot.key_active_low`;
`board-profiles.py lk2nd-dts` emits them into the control DTB, and lk2nd samples
that GPIO at power-on and reports Volume Up + Volume Down so aboot enters EDL.
So: unplug USB, hold the reset button, plug in USB, keep holding ~2 seconds.

| Board(s) | Reset GPIO | Polarity | How EDL is entered |
| :-------- | :--------- | :------- | :----------------- |
| `hmuf02v5`, `ufi001b`, `ufi003`, `jz0145` | 37 | active-high, pull-down | hardware `FORCE_USB_BOOT` strap enters PBL EDL; the control node also carries the same software fallback |
| `mf601stc-v02` | 34 | active-low, pull-up | lk2nd runtime boot key |
| `mf800b`, `mifib-v12`, `mifid`, `jz08c-v50` | 102 | active-low, pull-up | lk2nd runtime boot key |
| `mf800b-lcd`, `uz801` | 23 | active-low, pull-up | lk2nd runtime boot key; on `mf800b-lcd` a press during the OpenWrt pre-init window enters failsafe instead (see the [MF800B-LCD owner guide](../Boards/MF800B_LCD.md)) |
| `uf02` | 23 | active-high, pull-down | lk2nd runtime boot key |
| `uf896` | 35 | active-low, pull-up | lk2nd runtime boot key |
| `jz02` | — | — | no software-visible reset button; use `reboot-edl` or fastboot fallback |

The hardware strap was tested by the maintainer on `hmuf02v5` and `ufi001b`;
`mf601stc-v02` (GPIO34) and `mifib-v12` (GPIO102) were tested on spare units
via the lk2nd runtime key. External hardware references (OpenStick pinouts,
postmarketOS wiki, OpenWrt forum) confirm the reset/EDL button on `ufi003`,
`jz0145`, `uz801` and `uf896`; those still need maintainer/testers' hardware
confirmation.

Recovery is no longer booted by the reset button on boards that previously used
it (`mf800b`, `mf800b-lcd`, `mifib-v12`). Recovery remains available through
the 3-strike failover target, `reboot-recovery` / `reboot recovery`, and
`fastboot reboot recovery`. On `mf601stc-v02`, holding **WPS** (GPIO 107) at
power-on still reports Volume Up and boots recovery.

### b) From a running system

```sh
reboot-recovery          # /sbin/reboot-recovery (reboot-edl package)
reboot recovery          # same thing, via the generic wrapper
```

In LuCI: **System → Reboot to Recovery**.  The entry only appears when
`/sys/class/block/*/uevent` reports `PARTNAME=recovery`, i.e. when the
partition actually exists.  The System menu also offers **Reboot to Fastboot**
(`reboot-bootloader`).

### c) Automatically, after three failed boots

`aboot` keeps a counter in the **last 512 bytes of `misc`**:

```
magic 0x4C4B4643 ("LKFC") | count | padding to 512 bytes
```

Every normal boot increments it; `S99recovery-bootcount` (from `reboot-edl`)
clears it once userspace is up.  At `count >= 3` the bootloader clears the
cookie and boots the configured failover target: **recovery** on every board
with a recovery partition (its control-DTB node carries
`lk2nd,failover = "recovery"`), or **fastboot** on boards without a recovery
partition (the other five boards keep the 15-partition layout). A healthy
system resets the counter on every boot and never trips it — this is the
automatic rescue path for a board whose boot partition is broken **and** which
has no recovery key.

### d) From the bootloader (`fastboot`)

A stick that is already sitting in fastboot can be steered without any key or
button.  `msm89xx/image/lk2nd-patches/002-fastboot-reboot-reasons.patch`
teaches `aboot` the standard reboot reasons:

```sh
fastboot reboot recovery     # boot the recovery partition (RECOVERY_MODE)
fastboot oem edl             # Emergency Download, 05c6:9008
fastboot reboot bootloader   # back to fastboot (stock behaviour)
```

From recovery itself, the same bootloader target is available through the web
UI **Reboot to Fastboot** button, `/sbin/reboot-bootloader`, or
`/sbin/reboot-mode-raw bootloader`; `/sbin/reboot-edl` enters EDL.  (The web
UI’s **Reboot** goes back to normal OpenWrt.)

`fastboot reboot edl` does **not** work with android-tools: the *client*
rejects `edl` as an unknown reboot target before it ever talks to the device,
which is why the EDL path is also exposed as `fastboot oem edl`.  An `aboot`
built before that patch answers both with
`FAILED (remote: 'unknown command')`.

---

## 3. Enabling recovery on an install that already runs OpenWrt

Adding the partitions is **not** a `sysupgrade` operation — the GPT has to be
rewritten.  You need:

1. A `flash.sh` run with `GPT_RECOVERY=1` in the device profile (all nine
   boards above ship it that way).
2. `aboot.mbn` built with `BOOT_FAILOVER_COUNT=3`; the failover target comes
   from the selected board node's `lk2nd,failover` property: **recovery** when
   the manifest has `gpt.recovery: true` (all nine boards above), **fastboot**
   when it has no recovery partition. `generate_firmware.sh` injects the
   failover count and generates the control DTB from the board manifests.
3. `recovery-<board>.img` flashed into `recovery`, and `reboot-edl` **r4 or
   newer** in the running rootfs (that is what provides
   `/etc/rc.d/S99recovery-bootcount`).

Check a live device with:

```sh
for d in /sys/class/block/*; do grep -l PARTNAME=recovery $d/uevent 2>/dev/null; done
ls -l /etc/rc.d/S99recovery-bootcount
strings /dev/mmcblk0p12 2>/dev/null | grep -c "boot failover"   # aboot patched?
```

The preferred way to update `recovery` from a running OpenWrt system is the
safe `flash-recovery` helper shipped by the `reboot-edl` package (no EDL or
fastboot needed):

```sh
scp recovery-<board>.img root@<device-ip>:/tmp/
ssh root@<device-ip> 'flash-recovery --sha256 <release-sha256> /tmp/recovery-<board>.img'
```

It verifies the `ANDROID!` boot-image header, the board token in the filename,
the size against the 16 MiB `recovery` partition, optional SHA-256, writes
with `conv=fsync`, and reads the front of the partition back with `cmp`.
Only `recovery` (`p17`) is written; `boot`, `rootfs`, overlay, `misc`, GPT,
`aboot`, `hyp`, `tz` and radio/calibration partitions are untouched.  A failed
or interrupted write loses only the rescue image, not the normal boot.  After
writing, test it with `reboot-recovery`.

Do not rewrite `aboot`/`hyp`/`tz` from the running system: a power loss during
a bootloader write bricks the unit and needs EDL to recover; use
`flash.sh --mode bootloader` for those.  If EDL is not available, recovery's
own **Flash one partition** UI can write `aboot`/`hyp`/`tz`, or fastboot can
flash them; either path still needs EDL as the last-resort unbrick if power is
lost mid-write.

The older manual procedure is equivalent:

```sh
cat msm89xx/recovery/<board>.img | ssh root@192.168.10.1 'cat > /tmp/r.img'
ssh root@192.168.10.1 'dd if=/tmp/r.img of=/dev/mmcblk0p17 bs=1M conv=fsync; sync'
```

`conv=fsync` is load-bearing: without it the write is still in the page cache
when you reboot, the readback confirms data that never reached the flash, and
the box comes back on the *previous* image.  The full procedure — prerequisites,
build, flash, verification, and what to check when USB does not come up — is
*Step by step: build, flash and run it* in
[`msm89xx/recovery/README.md`](../../msm89xx/recovery/README.md).

---

## 4. Traps

* **`lk2nd` must delay before sampling the key.** The first read after the TLMM
  config returns 0, which an active-low test reports as "pressed" — without the
  10 ms `udelay()` every boot would land in recovery.
* **The failover counter must be cleared on hand-over.** If it is not, every
  later boot is forced into recovery even after the system is repaired, because
  the only thing that could clear it is the userspace hook a broken system never
  reaches.
* **A recovery partition without the patched `aboot` is just dead space.** The
  key and the counter both live in `aboot`; `lk2nd` alone cannot boot `p17`.
* **`sysupgrade -n` keeps `misc`/`recovery`** (they are not touched by an
  upgrade) but wipes the overlay — the boot counter starts from zero again,
  which is harmless.

---

## 5. Reaching the rescue image without a cable

The image always raises the AP `OpenWrt-Recovery` (WPA2/WPA3, passphrase
`recovery`) and serves `192.168.10.1` on it, so a phone or laptop can drive the
web UI with no USB connection.  A client that joins it gets a `192.168.10.x`
lease from the same dnsmasq that serves USB — but **no default route and no DNS
server**, so joining the AP never takes the client's internet away.

That is the only wireless path: there is no station mode, so the box does not
join your LAN and does not appear on your normal address space.  Use the AP, or
plug in USB.  *Why there is no WiFi station mode* in
[`msm89xx/recovery/README.md`](../../msm89xx/recovery/README.md) has the
reasoning, and git history (`a43efba`) has the code if it is ever wanted back.

---

## 6. See also

* [`msm89xx/recovery/README.md`](../../msm89xx/recovery/README.md) — the image
  itself: the step-by-step build/flash/run procedure, what `/init` starts, how
  to rebuild the frozen binaries, the web UI.
* [`RECOVERY_FIELD_NOTES.md`](RECOVERY_FIELD_NOTES.md) — why it is built this
  way: every failure hit on hardware (the missing devtmpfs that silently killed
  DHCP, the missing eMMC nodes, the modular wireless stack, the DHCP lease that
  killed the host's internet, the `dd` that did not land) with cause and fix.
* [`Docs/EDL/`](../EDL/) — getting into EDL, and the firehose quirks of these
  sticks.
* [`Docs/POWER_BUTTON.md`](../POWER_BUTTON.md) — power-key behaviour and the
  board reset buttons (including the recovery/EDL mapping per board).
* [`Docs/MIGRATION_25.12.7-r1_TO_25.12.7-r2.md`](../MIGRATION_25.12.7-r1_TO_25.12.7-r2.md) — upgrading from r1, including the EDL bootloader-update path and stock `sbl1`/`rpm` caveats.
