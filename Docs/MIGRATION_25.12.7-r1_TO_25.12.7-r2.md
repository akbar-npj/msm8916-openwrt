# Migration: 25.12.7-r1 → 25.12.7-r2

This guide covers upgrading an existing **25.12.7-r1** installation to
**25.12.7-r2**, and installing r2 on a stock Android unit.

> **The short version**
>
> - Normal `sysupgrade` updates OpenWrt + the new extlinux boot partition and
>   **keeps your settings**. It does **not** update the bootloader (`aboot`,
>   `hyp`, `tz`) or the recovery partition.
> - To get the unified lk2nd, the new reset-button → EDL mapping and the new
>   rescue image, run an EDL bootloader update after (or instead of) the
>   normal upgrade:
>   `./...-flash.sh --mode bootloader --board <board> --yes`.
> - r2 keeps the same GPT layout for normal single-boot use. **No repartition
>   is needed** for a sysupgrade or bootloader update.
> - If your r1 unit was installed with the old flasher and is **not**
>   MF601STC_V02, its `sbl1`/`rpm` may already be DragonBoard images. See
>   [Already migrated r1 units](#already-migrated-r1-units-dragonboard-sbl1rpm)
>   before running `--mode migrate`.

> **EDL stop for `mf800b` and `mf800b-lcd`:** host writes require
> `edl getstorageinfo` to report a matching `board:` line. The current EDL
> loader does not supply that line, so `--mode migrate`, `update`, `bootloader`
> and `repartition` stop before any write. Path B and Path C below do not apply
> to these two boards until that check is available. Read-only `--mode backup`
> and normal `sysupgrade` (Path A) remain available.

---

## What changes in r2

| Area | r1 | r2 |
| :--- | :--- | :--- |
| Boot partition (`p13`) | Android `ANDROID!` boot image | Ext2 filesystem with `/boot/vmlinuz`, `/dtbs/qcom/*.dtb`, `/extlinux/extlinux.conf` and `/extlinux/board-id` |
| Rootfs (`p14`) | per-board build | one shared rootfs package set for all boards (runtime `board-profile` gates board features) |
| Bootloader | per-board lk2nd; reset enters recovery on some boards | unified lk2nd with runtime board ID, reset button → EDL on every board that has a reset button |
| `sbl1`/`rpm` policy | MF601 preserved stock copies; other boards wrote DragonBoard copies | **all boards** preserve the unit's own stock `sbl1`/`rpm`; `firmware.zip` contains only `aboot.mbn`, `hyp.mbn` and `tz.mbn` |
| Boot failover | per-board targets | unified failover: recovery on boards with a recovery partition, fastboot on boards without one (the original r2 build shipped fastboot except MF601; updating the bootloader with `--mode bootloader` applies the current default) |
| Recovery partition (`p17`) | old rescue image | updated rescue image when installed through EDL (`--mode bootloader` or `--mode migrate`) |
| GPT | 17-partition single-boot where enabled | **same partition numbers and sizes** for r2 single boot |

r2 does **not** include the future dual-boot layout. `p13` remains 64 MiB in
the normal single-boot GPT.

The unified bootloader is backward-compatible with the extlinux compatibility
entry in r2's boot partition, so a normal `sysupgrade` from r1 can stay on the
r1 bootloader if you do not need the new bootloader features. The
`board-id`/runtime boot-key properties are visible from fastboot as
`lk2nd:board-id-source=extlinux`, `lk2nd:boot-key=edl` and
`lk2nd:failover=recovery` on boards with a recovery partition (or `fastboot`
on boards without one; original r2 bootloaders before the failover correction
showed `fastboot` unless the board was MF601).

---

## Before you upgrade

1. **Know your board token** (`mifib-v12`, `mf601stc-v02`, `mf800b-lcd`, …).
2. **Back up your configuration** while r1 is healthy:

   ```sh
   ssh root@<device-ip> 'sysupgrade -b /tmp/backup-r1.tar.gz'
   scp root@<device-ip>:/tmp/backup-r1.tar.gz .
   ```

   Keeping settings during `sysupgrade` does not need a manual restore, but a
   backup costs nothing and lets you recover if you later use `sysupgrade -n`
   or a clean EDL install.
3. If you plan any **EDL** operation, make a full device dump first. In the
   release directory:

   ```sh
   ./msm8916-openwrt-msm89xx-msm8916-generic-<board>-flash.sh \
       --mode backup --board <board> --device-name <name> --dump-mode full
   ```

   Keep `<name>-dump.bin` somewhere safe.
4. Use the exact board image and pass `--board <board>` to `flash.sh` when the
   directory contains files for more than one board. Do not cross-flash another
   board's sysupgrade file, `firmware.zip`, GPT or recovery image.
5. Verify every downloaded file against the release `sha256sums` file.
   `flash.sh` requires that record and refuses a missing or empty one. For a
   locally built image set, generate an explicit manifest:

   ```sh
   python3 scripts/gen-local-manifest.py --board <board> \
       --dir <build-dir> --out local-manifest.txt
   ```

   then pass `--local-manifest local-manifest.txt`. A manifest verifies a
   locally built firmware ZIP and the selected images. A loose `.mbn` folder is
   still refused.

---

## Path A — normal upgrade (keep settings)

This is the right choice if you mainly want the new OpenWrt release and want
to stay on the r1 bootloader for now.

### CLI

```sh
scp msm8916-openwrt-msm89xx-msm8916-generic-<board>-squashfs-sysupgrade.bin \
    root@<device-ip>:/tmp/sysupgrade.bin

ssh root@<device-ip> 'sysupgrade -T /tmp/sysupgrade.bin'
ssh root@<device-ip> 'sysupgrade -v /tmp/sysupgrade.bin'
```

### LuCI

1. Open **System → Backup / Flash Firmware** (or the Firmware Upgrade page if
   present).
2. Upload `msm8916-openwrt-msm89xx-msm8916-generic-<board>-squashfs-sysupgrade.bin`.
3. Leave **Keep settings** enabled.
4. Flash and wait for the reboot.

### What happens

- `p13` is replaced with the r2 extlinux boot filesystem.
- `p14` is replaced with the r2 rootfs.
- `p15` (`rootfs_data`) is preserved, including `/etc/config` and installed
  packages.
- The r1 `aboot`, `hyp`, `tz`, `sbl1`, `rpm`, `p16 misc`, `p17 recovery` and
  the GPT are **not touched**.
- Because r2's bootfs also carries the legacy compatibility DTB entry, the r1
  lk2nd can boot it. Your reset-button behaviour remains the r1 behaviour
  until you also do Path B.
- After reboot the device keeps its existing IP/settings (default
  `192.168.8.1` if it was on defaults). Check the result with:

  ```sh
  ssh root@<device-ip> 'cat /etc/openwrt_release; cat /proc/cmdline'
  ```

  `/etc/openwrt_release` must name `25.12.7-r2`. The bootloader is still
  the r1 lk2nd until you do Path B.

For a clean upgrade instead (wipes the overlay, keeps the bootloader):

```sh
ssh root@<device-ip> 'sysupgrade -n -v /tmp/sysupgrade.bin'
```

A clean boot comes up on the default LAN address `192.168.8.1`. Restore your
backup afterwards with `sysupgrade -r /tmp/backup-r1.tar.gz` if needed.

---

## Path B — also update the bootloader / recovery (EDL)

Do this after Path A if you want the unified lk2nd, reset-button → EDL and the
r2 rescue image. This does **not** wipe your configuration. Path B does not
apply to `mf800b` or `mf800b-lcd` while the EDL stop at the top of this guide
is in place.

### 1. Enter EDL

From a running OpenWrt system:

```sh
ssh root@<device-ip> 'reboot-edl'
```

On boards with a hardware EDL button/test point you can use that instead.
Wait until the host sees `05c6:9008`.

### 2. Run the bootloader update

Run this from the r2 release directory. It must contain the board's
`flash.sh` and `firmware.zip`; `recovery-<board>.img` is used when the release
ships one. The shared rootfs image is the same file for every board; `flash.sh`
still selects the board's own boot image, GPT, firmware and recovery assets.

```sh
./msm8916-openwrt-msm89xx-msm8916-generic-<board>-flash.sh \
    --mode bootloader --board <board> --yes
```

The script:

1. Extracts and verifies `aboot.mbn`, `hyp.mbn` and `tz.mbn` from
   `firmware.zip`.
2. Reads the current `sbl1`/`rpm` **read-only** and warns if they are the
   known DragonBoard images from r1.
3. Writes only `aboot`, `hyp` and `tz`, plus `recovery-<board>.img` when the
   release provides it.
4. **Does not touch** `sbl1`, `rpm`, GPT, `boot` (`p13`), `rootfs` (`p14`),
   `rootfs_data` (`p15`), `misc` (`p16`) or the user configuration.
5. Resets the device.

If the release directory is missing the recovery image, the script leaves the
existing recovery partition untouched and prints a warning. Use the complete
release directory when possible so the matching rescue image is installed.

### 3. Verify

After the reboot:

```sh
ssh root@<device-ip> 'cat /proc/cmdline; cat /proc/device-tree/compatible'
```

Optional bootloader check:

```sh
ssh root@<device-ip> 'reboot-bootloader'
fastboot getvar lk2nd:board-id-source
fastboot getvar lk2nd:boot-key
fastboot getvar lk2nd:failover
```

Expected on a board with a reset button: `board-id-source=extlinux`,
`boot-key=edl`, and `failover=recovery` on recovery-partition boards
(`fastboot` only on the five boards without a recovery partition). Then
reboot normally with `fastboot reboot`.

Physically resetting a board with a reset button: unplug USB, hold reset, plug
USB back in, keep holding for a few seconds and release. The device should
enumerate as `05c6:9008` (EDL). `jz02` has no software-visible reset button and
still uses `reboot-edl` or fastboot.

---

## Path C — fresh install from stock Android

This path does not apply to `mf800b` or `mf800b-lcd` while the EDL stop at the
top of this guide is in place.

On a unit still running stock Android, use the r2 EDL migration. It rewrites
the GPT, backs up the radio partitions, saves the unit's own stock `sbl1`/`rpm`,
flashes r2, and restores the radio + stock bootloader partitions.

```sh
# 1) Full dump first
./msm8916-openwrt-msm89xx-msm8916-generic-<board>-flash.sh \
    --mode backup --board <board> --device-name <name> --dump-mode full

# 2) Migrate (destructive: wipes stock Android)
./msm8916-openwrt-msm89xx-msm8916-generic-<board>-flash.sh \
    --mode migrate --board <board> --yes
```

r2's `firmware.zip` contains only `aboot`, `hyp` and `tz`; the migration
script saves this unit's stock `sbl1`/`rpm` before repartitioning and writes
them back afterwards. It refuses to proceed if that backup is missing or is
not an ELF image, or if it detects that the device is already carrying known
DragonBoard `sbl1`/`rpm` images (see below).

If you want a clean configuration on an existing OpenWrt install, use Path A
with `sysupgrade -n` and then Path B where it applies; you do not need to run
`--mode migrate`.

---

## If a migration or radio restore is interrupted

Stop and preserve `./saved/` together with `saved/.migrate-in-progress` or
`saved/.restore-in-progress`. Do not delete the marker, do not run
`--refresh-backup`, and do not retry until the device and backup have been
inspected. The marker records that an operation was interrupted; it does not
identify which device owns the backup. Restore manually only after checking the
saved radio data against the connected unit.

---

## Already migrated r1 units (DragonBoard sbl1/rpm)

**Important for r1 users on boards other than `mf601stc-v02`:**

The r1 release script saved/restored stock `sbl1`/`rpm` only on MF601STC_V02.
On other boards, an r1 install made via `flash.sh --mode migrate` wrote the
DragonBoard 410c `sbl1`/`rpm` copies from the r1 `firmware.zip`. Updating to
r2 does **not** automatically fix that:

- `sysupgrade` leaves `sbl1`/`rpm` untouched.
- `--mode bootloader` leaves `sbl1`/`rpm` untouched.
- `--mode migrate` cannot recover the original stock copies from the device;
  it now detects the DragonBoard images and refuses to label them as stock.
- Restoring true stock copies requires the unit's original full dump/stock
  firmware backup (if you have one).

You can check from a running OpenWrt system (read-only):

```sh
# sbl1 is p10, rpm is p9 on the OpenWrt GPT
head -c 258568 /dev/mmcblk0p10 | sha256sum
head -c 154804 /dev/mmcblk0p9  | sha256sum
```

Known DragonBoard hashes:

```text
sbl1  c4a0d1bae403d8ba976b3c5282d2b14d7718363ab19c0dd8154b16d0727a8677
rpm   9b1c3b84678dece48c7ace304e81a2277aa51b1ca5d7fd753953c2e135b02319
```

If your hashes match, do **not** expect a normal r2 upgrade to restore stock
them. Path A and Path B are still safe and leave them untouched. Restore true
stock only from a backup known to come from this exact unit; never use another
board's firmware or another unit's dump.

---

## Release artifact reference

| Artifact | Use with | Notes |
| :--- | :--- | :--- |
| `...-squashfs-sysupgrade.bin` | `sysupgrade` or LuCI | Updates boot + rootfs, keeps settings if requested |
| `...-flash.sh` | EDL modes | `backup`, `bootloader`, `update`, `repartition`, `migrate` |
| `...-firmware.zip` | EDL modes | Contains only `aboot.mbn`, `hyp.mbn`, `tz.mbn` in r2 |
| `...-squashfs-boot.img` | EDL `migrate`/`update` | Per-board ext2 extlinux boot partition image |
| `...-shared-squashfs-system.img` | EDL `migrate`/`update` | One shared Squashfs rootfs image for every board |
| `...-squashfs-gpt*.bin` | EDL `migrate`/`repartition` | GPT for the board/eMMC size |
| `recovery-<board>.img` | EDL `migrate`/`repartition`/`bootloader` | Recovery partition image (only boards with a frozen verified image; see `--allow-missing-recovery` below for boards without one) |

> **Boards with a GPT recovery partition but no frozen `recovery-<board>.img`**
> (`mf800b`, `jz02`, `jz08c-v50`; `mf800b-lcd`'s verified image is attached): `--mode migrate` and
> `--mode repartition` refuse by default before writing anything because they
> cannot fill the recovery partition. Do not substitute another board's image.
> Pass `--allow-missing-recovery` to proceed anyway: the partition is created
> but left without a working rescue system; flash a verified
> `recovery-<board>.img` later with `--mode bootloader` when it is available.
> Existing OpenWrt installs can still use `sysupgrade` and `--mode update`;
> `--mode bootloader` updates `aboot`/`hyp`/`tz` and leaves recovery untouched
> when no matching recovery image is present.
>
> For `mf800b` and `mf800b-lcd`, host writes stay blocked as described in the
> EDL stop at the top of this guide; only read-only `--mode backup` and
> `sysupgrade` remain available.

**Never** feed `firmware.zip`, `boot.img`, `system.img`/shared rootfs image or
a GPT image to `sysupgrade` or LuCI.

---

## Troubleshooting

| Symptom | Likely cause / fix |
| :--- | :--- |
| r2 boots, but reset still enters recovery (or old behaviour) | `sysupgrade` does not update `aboot`; run Path B `--mode bootloader` |
| `--mode migrate` refuses with “matches the DragonBoard bootloader image” | Unit was migrated with old r1 script; use `--mode bootloader` or restore true stock from the original full dump |
| `--mode bootloader` says `Could not read ... for inspection` | The read-only check failed, but the mode does not write `sbl1`/`rpm`; check EDL connection and verify after reboot |
| Clean install comes up on a different IP than expected | `sysupgrade -n` / migration uses factory defaults (`192.168.8.1`); a restored config keeps its configured address |
| Bootloader check shows no `lk2nd:...` variables | The bootloader was not updated; do Path B (normal sysupgrade leaves the old lk2nd) |
| Recovery did not change after `--mode bootloader` | The release directory had no matching `recovery-<board>.img`; extract the complete release and rerun, or flash recovery via EDL |
| Need to recover a broken boot | Use `reboot-edl` / EDL button, the three-strike recovery failover (fastboot on boards without a recovery partition), or the `p17` recovery image; full dump can restore the whole unit |
