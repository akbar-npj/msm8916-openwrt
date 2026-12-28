> 📖 **Full build & flashing guide →** <https://github.com/akbar-npj/msm8916-openwrt/wiki/Build-and-Flashing-Reference>

## v25.12.7-r1 (2026-12-28, rebuilt) — built from `main`

> 🔄 **This `r1` release was rebuilt on 2026-12-28** with every fix merged
> since the first `r1` build (#256, #258, #259, #260) and promoted as the
> production release. Devices that installed the earlier `r1` build report
> the same version, so they will not be offered an automatic upgrade —
> reflash them manually. Devices on `25.12.6-r10` receive this rebuild
> normally.
>
> **MF601STC_V02 (`mf601stc-v02`) bootloader requirement:** keep the unit's own
> stock `sbl1` and `rpm`. MF601 `flash.sh --mode migrate` saves them before
> repartitioning, writes them back, replaces only `tz`/`hyp`/`aboot`, and
> backs up/restores the radio partitions. A hardware-verified
> `recovery-mf601stc-v02.img` is included; after three failed boots MF601 falls
> back to recovery, which can reboot to EDL or fastboot.

- 🆕 **OpenWrt 25.12.7 / Linux 6.12.122** — rebases the firmware on OpenWrt
  25.12.7 with Linux 6.12.122. The newer kernel carries the MGLRU fixes
  natively, ships mac80211/wcn36xx 6.18.67-r2, updates Qualcomm Venus firmware
  paths for the current linux-firmware layout, and drops the superseded IPv4/RCU
  backport. Use the normal firmware-upgrade path and do not mix 25.12.6 kmods
  with the new kernel ABI.

- 🆕 **New board: MF601STC_V02 (`mf601stc-v02`)** — a THWC MF601 with a 128×128
  ST7735S SPI LCD and dashboard, WCN3620 Wi-Fi, LTE modem, 3000 mAh battery,
  USB NCM/ACM, 200/400/800 MHz CPU and a recovery partition. Board-specific
  work includes disabling the QCOM ICC provider nodes, fixing PM8916 S3 at
  1.35 V for the LPDDR rails, the panel firmware, `kmod-sound-msm8916-voice`,
  onboard `qmi-raw`, and reset-button EDL entry. The stock MF601 Android
  bootloader also supports legacy fastboot unlock (`fastboot oem device-info` /
  `fastboot oem unlock`; see `Docs/Boards/MF601STC_V02.md` §15.3) — the OpenWrt
  EDL install path does not require it. Use `flash.sh --mode migrate` so the
  unit's own stock `sbl1`/`rpm` and radio partitions are preserved.

- 🔁 **Clean normal reboots** — the PM8916 PON driver now programs **HARD
  reset** for a normal Linux restart (matching lk2nd; WARM stays on the
  EDL/fastboot/recovery paths) and SHUTDOWN for poweroff. This stops live
  modem/WCNSS state from surviving a warm reset and corrupting the next boot.

- 🔋 **Adaptive charge-current limiting** — battery boards now start at
  450 mA on PC USB and 900 mA on a charger, stepping down by 90 mA (to a
  360 mA floor) on VBUS sag, die overheating or VBAT over-voltage, while
  keeping the 85 %/80 % charge hold. Includes a new `adaptive` UCI switch and
  `battery-ctl` status/control; default on.

- 🖥️ **LCD boot, dashboard and recovery** — `panel-mipi-dbi` loads as a
  boot-stage module (~2.4 s), the boot logo is painted in preinit before the
  failsafe wait, and the dashboard daemon starts before procd (~5.4–5.9 s
  first frame) with a clean handover. `lcd-control` self-heals,
  `pwrkey-monitor` prevents duplicate instances and redundant press events,
  and shutdown/reboot shows the dashboard message. Recovery gains the LCD
  dashboard (AP/battery/temperature/pstore/client pages, 45 s idle blank and
  power-button behavior on MF601), mounts pstore, clears the lk2nd failover
  cookie and gets universal ramoops on `uf02`/`uz801`.

- 🔁 **Recovery failover and fastboot** — after three failed boots MF601 now
  boots its verified recovery partition (`BOOT_FAILOVER_TARGET_RECOVERY=1`);
  other boards keep the fastboot default and can override with
  `BOOT_FAILOVER_TARGET=recovery|fastboot`. Recovery images expose a
  **Reboot to Fastboot** web action and `/sbin/reboot-bootloader`, while
  `/sbin/reboot-edl` enters EDL.

- 📡 **UFI001B A2 modem hold** — UFI001B now sets `qcom,a2-pin` on `&bam_dmux`
  (patch 806), matching every board except MF800B.

- 🔧 **Fixes** — fresh installs reliably come up on `192.168.8.1` (CIDR-aware
  firstboot LAN match); sysupgrade keeps `misc` untouched; boot failover
  count is 3; MF601's reset button enters EDL (`9008`); and the PR #247
  non-board fixes are included (OPP probe-defer log silence, `-j$(nproc)`
  build OOM fix, CI board picker from the PR file list, sysupgrade no-misc
  guard). This rebuilt `r1` adds:
  - **Tailscale restore/sysupgrade fix** — a restored `enabled=1` now enables
    and starts Tailscale at boot, config backups preserve the service link and
    state, and deliberate System → Startup choices are respected (#259).
  - **Flash recovery preflight** — migration and repartition require the exact
    `recovery-<board>.img`, reject empty recovery files before any EDL write,
    and exact board-token matching keeps sibling boards' GPT/boot/rootfs/
    firmware assets out of the flash directory selection (#258).
  - **BAM-DMUX no-ACK recovery** — reconcile a missed PC down transition when
    the modem vote ACK never toggles, quiescing the stale channels and acking
    the deassert (#260, patch 895).
  - **km1590mf `.convs` ownership** — `km1590mf` owns `km1590mf.convs` and
    `ghostscript` no longer installs a duplicate (#256).
  - **MF601 PR #247 hardware feedback** — battery settings now match the
    spare unit's stock Android profile (its generic 1400 mAh reference vs the
    physical 3000 mAh pack; design capacity/OCV stay at 3000 mAh): 4.20 V
    charge target with a 4.35 V design/health ceiling (patch 896 lets
    `pm8916_lbc` use the explicit constant-charge limit), documented the
    confirmed PBL `FORCE_USB_BOOT` EDL test pad, and enabled
    `kmod-nf-conntrack-netlink` built-in plus `ip-full` (replacing the default
    `ip-tiny` variant) for the MF601 kmod/tooling set. A new compact 128×104
    `lcd-dashboard` layout (default on MF601) keeps both bottom lines above
    the stock M9S-LCD bezel.
  - **Generic-carrier IMS voice** — unknown carriers and generic ROW rows
    now activate the official IMS-capable `Gen_3GPP` MCFG instead of the
    stripped `ROW_Generic_3GPP` fallback, and run `volte-setup` when
    `ufi-voice` VoLTE is enabled.
  - **Carrier auto-provisioning fixes (#261)** — `cycle_modem_radio()` now
    re-enables the modem after the low-power cycle, roaming serving-PLMN
    operator mismatches no longer force a cache flush, and the main loop
    compares `LAST_OPERATOR_CODE`/`LAST_IMSI` before updating them so SIM
    swaps take the hot-swap path. The LTE-only radio-mode check and
    unknown-carrier IPv4 preservation from #246 are also in this rebuild.

- 🧪 **Validation** — `mifib-v12` on 25.12.7-r1 with its restored r9 config
  passed 10/10 normal `sync; reboot` cycles (46–52 s per boot, zero
  Oops/panic/WARNING, working LTE/Wi-Fi after the final boot). MF601STC_V02
  on its `migrate` install preserving stock `sbl1`/`rpm` passed a 17 h 34 m
  stability check: `bootstatus=0`, zero panic/Oops/WARNING signatures in the
  current boot, live `sbl1`/`rpm` hashes matching the saved stock copies, and
  a hardware-reverified frozen recovery image (`4318bb32…`). The release CI
  builds every board in `diffconfigs/`.
