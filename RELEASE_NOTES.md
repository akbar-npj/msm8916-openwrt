> 📖 **Full build & flashing guide →** <https://github.com/akbar-npj/msm8916-openwrt/wiki/Build-and-Flashing-Reference>
>
> **Upgrading from 25.12.7-r2?** Normal `sysupgrade` updates the rootfs and
> bootfs and keeps your settings. The corrected boot-failover default and the
> updated frozen recovery images live in the bootloader/recovery partitions,
> which `sysupgrade` does not touch — run
> `flash.sh --mode bootloader --board <board> --yes` in EDL to apply them.
>
> **Upgrading from 25.12.7-r1?** Follow the
> [r1 → r2 migration guide](Docs/MIGRATION_25.12.7-r1_TO_25.12.7-r2.md); the
> extlinux bootfs and 17-partition single-boot layout are unchanged in r3.

## v25.12.7-r3 (2026-12-30) — built from `main`

> 🔧 **r3 is a maintenance release on the r2 shared-rootfs/extlinux base.**
> There are no partition-layout or package-interface changes. It corrects the
> boot failover target, adds **Reset to defaults** to the rescue web UI with
> refreshed frozen recovery images, and bakes in the persistent carrier-IPv4
> outage recovery fix.

- 🔁 **Boot failover defaults to recovery when a recovery partition exists** —
  all nine boards with `gpt.recovery: true` now declare
  `boot.failover: "recovery"` in their board manifest, and the generated lk2nd
  control DTB carries the matching `lk2nd,failover` property, so three failed
  boots enter the recovery partition. The five boards without a recovery
  partition keep `fastboot`. `scripts/board-profiles.py` now validates this
  rule (and rejects a recovery-capable board left on fastboot);
  `tests/lk2nd-fastboot-failover` and the board-profile tests cover all 14
  boards. This corrects the original r2 build, which defaulted to fastboot
  except on MF601. **Update note:** `sysupgrade` does not rewrite the
  bootloader; run `flash.sh --mode bootloader` in EDL on an existing install
  to apply the new failover default.
- 🛠️ **Recovery “Reset to defaults” + updated frozen rescue images** — the
  rescue web UI (`http://192.168.10.1/`) now has a **Reset to defaults**
  button backed by `POST /cgi-bin/reset`. It erases only the `rootfs_data`
  overlay (the same 16 MiB superblock wipe as `sysupgrade -n`) and reboots to
  a clean OpenWrt install; the firmware, bootloader, kernel/rootfs and
  radio/calibration partitions are untouched and no firmware image is flashed.
  All six frozen recovery images (`hmuf02v5`, `jz0145`, `mifib-v12`, `mifid`,
  `mf800b-lcd`, `mf601stc-v02`) were updated in place with the new UI while
  preserving each board's original kernel, DTB, modules and Wi-Fi blobs. The
  reset path was hardware-tested on MF601STC_V02 over USB (p17 boot, reset
  erased the overlay, rebooted to a clean image with firmware unchanged).
  Install the refreshed image into `p17` with `flash.sh --mode bootloader`.
- 📶 **Persistent carrier-IPv4 outage recovery (base-files 1728)** — the
  `modem-bearer-watchdog` now probes IPv4 and IPv6 per family, so it detects a
  carrier IPv4 black-hole even while IPv6 still works. On confirmation it holds
  the ordinary stall ladder (avoiding churn on a healthy IPv6 bearer). If
  `clat_fallback=1` and NAT64/DNS64 is available, CLAT carries IPv4 over IPv6;
  otherwise after `carrier_v4_recover_secs` (default 120 s, `0` disables) it
  performs a bounded asynchronous modem SSR (`msm_subsys/modem`), with at most
  two attempts per outage and a 300 s cooldown. The fix shipped to r2 as the
  `base-files` 1727 target-package hotfix; r3 includes it in the image and
  bumps the base-files release floor to 1728 so the image supersedes that
  hotfix. **Validation:** tested on HM-MIFIB-V12 with a temporary nftables
  ICMPv4 drop; the watchdog logged the carrier-IPv4 recovery, restarted the
  modem subsystem once, and brought IPv4 and IPv6 back.

**⚠️ Known limitations in r3**

- **Frozen recovery images are still partial.** `recovery-<board>.img` is
  attached for `hmuf02v5`, `jz0145`, `mifib-v12`, `mifid`, `mf601stc-v02` and
  `mf800b-lcd`. `mf800b`, `jz02` and `jz08c-v50` use the 17-partition GPT but
  have no frozen recovery image yet. `flash.sh --mode migrate` and
  `--mode repartition` refuse them by default (do not substitute a sibling
  board's image), but both modes accept `--allow-missing-recovery` to complete
  the migration/repartition while leaving the recovery partition without a
  working rescue image. Flash a verified `recovery-<board>.img` later with
  `--mode bootloader` when one is available. Existing OpenWrt installs can
  still use `sysupgrade` and `--mode update`.
- **Only MF601STC_V02's updated frozen recovery image was hardware-tested
  after the web UI patch.** The other five updated frozen images keep their
  previously verified kernel/DTB/modules/Wi-Fi blobs and need only their
  normal board smoke test when next on the bench.
- **JZ02 boot regression on the 25.12.7 kernel** was reported by the JZ02
  maintainer in PR #83 and is not confirmed fixed in r3; JZ02 owners should
  keep a known-booting image or wait for a dedicated JZ02 fix. The JZ02 battery
  calibration PR #83 itself is deferred.
- **Deferred features:** PR #248 (draft mifid VoLTE/imsd) and the dual-boot
  partition layout remain outside this release.
