> 📖 **Full build & flashing guide →** <https://github.com/akbar-npj/msm8916-openwrt/wiki/Build-and-Flashing-Reference>
>
> **Upgrading from 25.12.7-r3?** Normal `sysupgrade` updates the rootfs and
> keeps your settings. No bootloader or partition-layout changes are needed.

## v25.12.7-r4 (2026-12-30) — built from `main`

> 🔧 **r4 is a maintenance release on the r3 shared-rootfs/extlinux base.**
> It fixes native IMS handling on battery-equipped boards, gates the AP-side
> IMS stack to batteryless boards, fixes the watchdog’s Airtel ICMP probe,
> and makes the VoLTE default board-specific.

- 📡 **Native IMS on battery boards; AP-side IMS only for batteryless boards**
  — MIFIB-V12, MIFID, MF601STC_V02, MF800B/LCD, JZ02 and JZ08C-V50 use the
  modem’s own IMS stack. The AP-side IMS data service (`imsdcm` and
  `ims-profile-watch`) is now gated on the new `ap_ims` board-profile feature,
  which is set only on the batteryless boards (`hmuf02v5`, `jz0145`, `uf02`,
  `uf896`, `ufi001b`, `ufi003`, `uz801`). Battery boards never run the AP data
  service even if an old config still has `ufivoice.main.volte=1`.
  Early `ims` WDS profile creation (`ims-profile-setup` and its hotplug) stays
  active on battery boards because the modem’s native IMS stack needs that
  carrier profile before it registers. Leftover AP hybrid-mode EFS is cleared
  once by `volte-setup native` through `qcom-carrier-autocfg`.
- 🎚️ **Board-specific `volte` default** — the shipped default is now seeded
  per board: `0` on `ap_ims` (AP-side IMS off; opt in if needed) and `1` on
  battery/native-IMS boards. The LuCI toggle is hidden on native-IMS boards.
  Package bumps: `ufi-voice` r34, `qcom-carrier-autocfg` r22,
  `luci-app-ufi-voice` r6.
- 🛰️ **Watchdog no longer flags an ICMP-filtered carrier DNS resolver** — the
  `modem-bearer-watchdog` probes the bearer resolver plus public anycast
  anchors, all bound to the modem data interface, and falls back to a
  family-specific DNS query only when ICMP is unavailable. Airtel’s
  ICMP-filtered resolver no longer causes false `CARRIER IPv4 DOWN` recovery,
  while a real IPv4 black-hole is still detected and recovered. Base-files
  release floor bumped to **1729**.
- **Validation:** unit suites passed locally (board-profiles 74 + self-check,
  board-profile 107 + self-check, shared-rootfs 42, qcom-carrier-autocfg 164 +
  self-check, ufi-voice-ims 14, new-board 59 + self-check, modem-watchdog 48 +
  self-check, docs-coverage 13). On HM-MIFIB-V12 hardware: native IMS
  registered with Voice/SMS/Video services available, IPv4 and IPv6 data plus
  HTTPS working, AP-side IMS services stopped, `ims_hybrid_enable=00`, and the
  patched watchdog ran without false carrier-IPv4 recovery (a real Airtel IPv4
  black-hole was detected and recovered).

**⚠️ Known limitations in r4**

- **AP-side IMS opt-in on batteryless boards** is covered by the gating unit
  tests and shared-rootfs checks, but the fresh r4 opt-in flow was not
  smoke-tested on a batteryless board in this cycle.
- **Frozen recovery images** are unchanged from r3 and remain attached only for
  `hmuf02v5`, `jz0145`, `mifib-v12`, `mifid`, `mf601stc-v02` and `mf800b-lcd`.
  `mf800b`, `jz02` and `jz08c-v50` have a recovery partition but no frozen
  recovery image yet; see the r3 notes for the `--allow-missing-recovery`
  migration caveat.
- **JZ02 boot regression on the 25.12.7 kernel** (reported in PR #83) is not
  addressed in r4; JZ02 owners should keep a known-booting image.
- **Deferred features:** PR #248 (draft mifid VoLTE/imsd) and the dual-boot
  partition layout remain outside this release.
