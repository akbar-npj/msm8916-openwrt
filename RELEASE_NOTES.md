> 📖 **Full build & flashing guide →** <https://github.com/akbar-npj/msm8916-openwrt/wiki/Build-and-Flashing-Reference>
>
> **Upgrading from 25.12.7-r3?** Normal `sysupgrade` updates the rootfs and
> keeps your settings. No bootloader or partition-layout changes are needed.

## v25.12.7-r5 (2027-01-01) — TEST prerelease built from `main`

> 🧪 **r5 is a TEST prerelease.** It builds on the r3 shared-rootfs/extlinux
> base with the r4 native-IMS work plus follow-up modem, Wi-Fi, recovery and
> CUPS/printer fixes. The r5a candidate passed MF601STC_V02 hardware boot,
> LTE IPv4/IPv6 data, and a 1-hour modem soak with zero bearer outages or SSR
> restarts; the updated carrier profile changes also passed automatic profile
> upload/activation, IPv4/IPv6, and IMS registration on MF601STC_V02.

- 📡 **Carrier automation** — Airtel and NTC now use packaged MSM8916 v3
  IMS-capable MCFG hybrids: Airtel’s hybrid includes its IMS and Wi-Fi/ANDSF
  config, while NTC uses the ROW-dominant hybrid. Both are mandatory
  exact-size profiles. Jio/Ncell keep the tested Commercial-Reliance profile,
  unknown carriers keep the generic 3GPP data profile, and native IMS opt-in
  stays gated by `qcom-carrier-autocfg.main.generic_ims` (`0` writes
  `IMS_enable=00`, `1` writes `IMS_enable=01`). On first start,
  `qcom-carrier-autocfg` prunes the stock Chinese profiles and old 11 KB Airtel
  entry from the PDC store to make room for the larger hybrids.
- 📶 **Native IMS on battery boards; AP-side IMS only for batteryless boards** —
  battery boards use the modem’s own IMS stack and do not run the AP-side
  `imsdcm`/`ims-profile-watch` services. Batteryless boards keep AP-side IMS;
  the shipped `volte` default is board-specific, and early `ims` WDS profile
  setup stays active where native IMS needs it.
- 🛰️ **Watchdog and modem stability** — the bearer watchdog no longer flags an
  ICMP-filtered carrier DNS resolver (Airtel), while real IPv4 black holes are
  still detected; keepalive target handling and AmneziaWG handshake handling
  are also fixed.
- 🌐 **CLAT** — cancels a pending 464xlat retry loop so hotplug churn does not
  leave repeated retries running.
- 📡 **UFI001C support and SIM selection** — adds Generic UFI001C support and
  selects the physical SIM on UFI001B/UFI001C.
- 📶 **2.4 GHz Wi-Fi** — migrates legacy HT40 configuration to HT20 to avoid
  unstable 40 MHz operation.
- 🛠️ **Recovery and flashing safety** — MF800B-LCD recovery/flashing now gates
  host writes and interrupted radio restores, verifies inputs and rejects
  unsafe flash/recovery paths; the recovery dashboard/UI fixes are included in
  the frozen recovery assets.
- 🖨️ **CUPS printer bundles** — adds `cups-print-server` and
  `cups-printer-km1590mf` metapackages, a LuCI component selector that can
  install all components or a selected subset, and optional Tailscale remote
  printing packages.
- 🖥️ **LCD dashboard and reader** — LCD dashboard updates, the resident
  `lcd-reader` tap daemon with faster response/SMS prefetch/double-tap
  handling, and MF601/MF800B-LCD display improvements.
- 🧰 **Also** — WPA3/PMF aggregation fix with RMF management offload, JZ02
  battery calibration, MF601 slow-boot recovery work, and faster CI builds via
  ccache/cache reuse.

**⚠️ Known limitations in r5**

- **Known pre-existing issue #122:** WCN3620 AP intermittent loss/multi-second
  latency still reproduces on r5a. It is tracked separately and is not a
  blocker for this release cycle.
- **NTC and Airtel Wi-Fi calling validation:** the packaged NTC profile passed
  activation, IPv4/IPv6 data and IMS registration on MF601STC_V02 with an
  Airtel test SIM; validation with an actual NTC SIM is still pending. Airtel
  Wi-Fi calling/ePDG was not validated.
- **Frozen recovery images** cover the boards with verified assets:
  `hmuf02v5`, `jz0145`, `mifib-v12`, `mifid`, `mf601stc-v02` and
  `mf800b-lcd`. `mf800b`, `jz02` and `jz08c-v50` have a recovery partition but
  no frozen recovery image yet.
- **JZ02 boot regression on the 25.12.7 kernel** (reported in PR #83) is not
  addressed in r5; JZ02 owners should keep a known-booting image.
- **Deferred features:** PR #248 (draft mifid VoLTE/imsd) and the dual-boot
  partition layout remain outside this release.
