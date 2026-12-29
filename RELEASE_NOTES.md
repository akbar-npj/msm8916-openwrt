> 📖 **Full build & flashing guide →** <https://github.com/akbar-npj/msm8916-openwrt/wiki/Build-and-Flashing-Reference>
>
> **Upgrading from 25.12.7-r1?** Follow the
> [r1 → r2 migration guide](Docs/MIGRATION_25.12.7-r1_TO_25.12.7-r2.md).

## v25.12.7-r2 (2026-12-29) — built from `main`

> 🔄 **r2 is the shared-rootfs release.** All boards share one SquashFS
> package set and one `msm8916-openwrt-msm89xx-msm8916-shared-squashfs-system.img`;
> per-board bootfs/sysupgrade/GPT/flasher/firmware artifacts remain board
> specific. Board-specific LCD, battery, voice and Wi-Fi options are applied at
> runtime from the board profile. Normal `sysupgrade` keeps your settings; the
> unified lk2nd/extlinux bootloader update is a separate EDL step described in
> the migration guide.

- 📦 **One shared rootfs for every board** — the release build now runs one
  multi-profile OpenWrt build with the shared package union instead of a
  separate full rootfs per board. The release attaches one
  `*-shared-squashfs-system.img` (metadata lists every board compatible) and no
  longer ships duplicate per-board `*-squashfs-system.img` files. `flash.sh`
  selects the shared image automatically and still supports per-board system
  images from older local builds. `./build.sh build-all` is now the release
  build path.
- 🧩 **Runtime board gating in the shared image** — shared packages stay inert
  on boards without the matching feature: LCD services/defaults check
  `board-profile has lcd`, battery services and the LuCI page check `battery`,
  the voice/IMS/Asterisk services and hotplug check `voice`. Wi-Fi uses the
  same patch-464 `ra_start_rate=135` default on every board (the old MF601-only
  `-1` workaround is gone). Stock `qcom-time-daemon` keeps its board-name init
  gate.
- 🧱 **Extlinux boot partition + unified lk2nd** — `p13` is now a 16 MiB ext2
  boot filesystem with the kernel, all board DTBs, `extlinux.conf`,
  `/extlinux/board-id` and a legacy DTB alias for migration from the previous
  per-board lk2nd. The unified lk2nd reads `board-id` at boot (with automatic
  match fallback), selects the board's DTB and gets its kernel cmdline,
  recovery/EDL key GPIO and failover target from the generated control DTB.
  The r1 per-board lk2nd can still boot an r2 sysupgrade image through the
  compatibility entry.
- 🔐 **Stock `sbl1`/`rpm` preserved on every board** — `flash.sh --mode migrate`
  now backs up and restores each unit's own stock `sbl1`/`rpm`; `firmware.zip`
  carries only `aboot.mbn`, `hyp.mbn` and `tz.mbn`. Existing OpenWrt installs
  can use the new `flash.sh --mode bootloader`, which updates
  `aboot`/`hyp`/`tz` and recovery only and never writes `sbl1`/`rpm`, GPT,
  boot, rootfs, overlay or misc. It warns read-only if the unit still carries
  the DragonBoard images from older r1 migrations. See the
  [migration guide](Docs/MIGRATION_25.12.7-r1_TO_25.12.7-r2.md).
- 🔁 **Reset button enters EDL on every board with a software-visible reset** —
  the runtime boot-key mapping covers GPIO23/34/35/37/102 groups per board
  manifest; `jz02` has no software-visible reset button and continues to use
  `reboot-edl` or fastboot. Unified failover defaults to fastboot with recovery
  target on MF601.
- 🖥️ **LCD dashboard fixes (MF601 and shared icon renderer)** — MF601 now
  uses the RGB panel colour order (`rgb`) with a one-shot migration for
  existing configs, so red/blue states are no longer swapped. The DATA arrows
  are crisper and full-brightness, the battery tile shows a charging bolt in
  classic and modern icon sets when USB power is online, the Wi-Fi AP icon is
  green with a red `W0`/client count at zero clients, and VPN has three
  colours: blue off, green connected, red enabled-but-disconnected. Also
  includes PR #283: decimal save/restore of live intervals, robust redraw
  rescheduling, and traffic/IP tracking of the active modem `l3_device`;
  PR #287: truncated view writes fail publication instead of showing a
  partial/stale dashboard.
- 📞 **MF601 voice stack and optional AmneziaWG feed** — r2 includes the MF601
  `ufi-voice`/Asterisk voice stack (PR #285) and the optional AmneziaWG feed
  packages `kmod-amneziawg`, `amneziawg-tools` and `luci-proto-amneziawg`
  (issue #286; install with `apk add` from the feed).
- 🧰 **Validation** — shared-rootfs `build-all` verified all 14 boards emit one
  shared system image plus per-board boot/sysupgrade/GPT/firmware artifacts.
  Extlinux/unified-lk2nd/stock-bootloader paths were hardware-validated on
  MF601STC_V02 and HM-MIFIB-V12 (see `Docs/BOARD_PROFILES.md`). On MF601,
  patch-464 `ra_start_rate=135` was verified on a cold boot and with Wi-Fi
  traffic, so the former MF601-only `-1` workaround was removed. MF601 now
  also uses the same default kernel command line as every other board; the
  old crash-debug parameters (`ignore_loglevel`, `panic=5`, `oops=panic`,
  `init_on_alloc=1`, `init_on_free=1`) were removed once the unit was running
  with its stock `sbl1`/`rpm`. The bootloader-only EDL path
  (`flash.sh --mode bootloader`) was also hardware-validated on MF601,
  updating `aboot`/`hyp`/`tz` while leaving stock `sbl1`/`rpm`, GPT, boot,
  rootfs, overlay and misc untouched.

**⚠️ Known limitations in r2**

- **Frozen recovery images are still partial.** `recovery-<board>.img` is
  attached for `hmuf02v5`, `jz0145`, `mifib-v12`, `mifid`, `mf601stc-v02` and
  `mf800b-lcd` (the boot-tested LCD image is on the frozen source release and
  verified by the workflow). `mf800b`, `jz02` and `jz08c-v50` use the
  17-partition GPT but have no frozen recovery image yet. `flash.sh --mode
  migrate` and `--mode repartition` refuse them by default (do not substitute a
  sibling board's image), but both modes accept `--allow-missing-recovery` to
  complete the migration/repartition while leaving the recovery partition
  without a working rescue image. Flash a verified `recovery-<board>.img` later
  with `--mode bootloader` when one is available. Existing OpenWrt installs can
  still use `sysupgrade` and `--mode update`.
- **JZ02 boot regression on the 25.12.7 kernel** was reported by the JZ02
  maintainer in PR #83 and is not confirmed fixed in r2; JZ02 owners should
  keep a known-booting image or wait for a dedicated JZ02 fix. The JZ02 battery
  calibration PR #83 itself is deferred from r2.
- **Deferred features not in r2:** PR #248 (draft mifid VoLTE/imsd) and the
  dual-boot partition layout remain outside this release.
