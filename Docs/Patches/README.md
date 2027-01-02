# MSM8916 OpenWrt Kernel and Source Patches Reference Guide

This document is the complete catalog of every patch this project maintains, with
a plain-language explanation of what each one does and why it exists.

This project maintains changes in **five** categories. The first three are source patches; the last two are shipped artifacts built from `openwrt-overlay/`, `packages/` and `msm89xx/`.

| Set | Location | Count | Applied to |
| :-- | :------- | :---- | :--------- |
| **Kernel patches** | [`msm89xx/patches/`](../../msm89xx/patches/) | 89 | The Linux kernel source, via OpenWrt's `target/linux/msm89xx/patches/` |
| **OpenWrt source patches** | [`openwrt-patches/`](../../openwrt-patches/) | 6 | The OpenWrt build tree itself (package recipes and build scripts) |
| **OpenWrt package patches** | [`openwrt-overlay/`](../../openwrt-overlay/) | 32 | Individual OpenWrt packages and host tools (mac80211/wcn36xx, hostapd, libqmi, ModemManager, fstools, elfutils) |
| **Custom packages** | [`packages/`](../../packages/) | 39 | Userspace apps and LuCI modules copied to `package/msm8916/`; canonical descriptions in [`Docs/Custom Packages/README.md`](../Custom%20Packages/README.md) |
| **BSP / board support** | [`msm89xx/`](../../msm89xx/) | -- | Base-files, image, kernel config, modules, recovery shipped to the rootfs |

> **Board support scope.** The board device trees and manifests cover 15
> MSM8916 devices: **HMUF02-V5** (formerly HMU05), **UF02**, **UFI001B**,
> **UFI001C**, **UFI003_MB_V02**, **MF800B**, **MF800B-LCD**,
> **HM-MIFIB-V12**, **HM-MIFIB-V18 / MIFID**, **MF601STC_V02**, **JZ02**,
> **JZ0145**, **JZ08C-V50**, **UF896** and the upstream **YiMing UZ801V3**.

---

## 1. Patches Overview

### 1.1 Device Tree — board enablement (801–807, 852, 853, 867, 868, 872, 877, 882, 883, 889, 893, 899)

| Patch | Targets | Description |
| :---- | :------ | :---------- |
| [`801-arm64-dts-qcom-add-devices-makefile.patch`](../../msm89xx/patches/801-arm64-dts-qcom-add-devices-makefile.patch) | `arch/arm64/boot/dts/qcom/Makefile` | Registers the 13 project-added DTBs in the kernel build (UFI001C and UZ801 use upstream DTBs already listed there). |
| [`802-arm64-dts-qcom-msm8916-label-reserved-memory.patch`](../../msm89xx/patches/802-arm64-dts-qcom-msm8916-label-reserved-memory.patch) | `msm8916.dtsi` | Adds the `reserved_memory:` label so board DTS files can append `ramoops` regions. |
| [`803-arm64-dts-qcom-uz801-leds-and-button.patch`](../../msm89xx/patches/803-arm64-dts-qcom-uz801-leds-and-button.patch) | `msm8916-yiming-uz801v3.dts` | Gives the UZ801V3 LEDs standard `LED_FUNCTION_WLAN` / `LED_FUNCTION_WAN` roles; preserves the reset button's active-low/pull-up mapping (GPIO23 idles high). |
| [`804-arm64-dts-qcom-add-msm8916-generic-uf02.patch`](../../msm89xx/patches/804-arm64-dts-qcom-add-msm8916-generic-uf02.patch) | `msm8916-generic-uf02.dts` | Full board DTS for the UF02 stick (buttons, LEDs). |
| [`805-arm64-dts-qcom-add-msm8916-generic-hmuf02v5.patch`](../../msm89xx/patches/805-arm64-dts-qcom-add-msm8916-generic-hmuf02v5.patch) | `msm8916-generic-hmuf02v5.dts` | Full board DTS for the HMUF02-V5 stick (SIM/eSIM GPIO hogs, ramoops, LEDs, reset button). |
| [`806-arm64-dts-qcom-add-msm8916-generic-ufi001b.patch`](../../msm89xx/patches/806-arm64-dts-qcom-add-msm8916-generic-ufi001b.patch) | `msm8916-generic-ufi001b.dts` | Full board DTS for the UFI001B stick (SIM pinctrl selecting the physical slot, ramoops, LEDs, reset button). |
| [`807-arm64-dts-qcom-add-msm8916-generic-mf800b.patch`](../../msm89xx/patches/807-arm64-dts-qcom-add-msm8916-generic-mf800b.patch) | `msm8916-generic-mf800b.dts` | Full board DTS for the MF800B stick (battery fuel-gauge, bi-colour LEDs, ramoops). |
| [`852-arm64-dts-qcom-add-msm8916-generic-ufi003.patch`](../../msm89xx/patches/852-arm64-dts-qcom-add-msm8916-generic-ufi003.patch) | `msm8916-generic-ufi003_mb_v02.dts` | Full board DTS for the UFI003_MB_V02 stick (SIM/eSIM GPIO hogs, tri-colour LEDs, reset button, ramoops). |
| [`853-arm64-dts-qcom-add-msm8916-generic-mifib-v12.patch`](../../msm89xx/patches/853-arm64-dts-qcom-add-msm8916-generic-mifib-v12.patch) | `msm8916-generic-mifib-v12.dts` | Full board DTS for the HM-MIFIB-V12 dongle: 4.2 V battery + PM8916 LBC charger + VM-BMS with pack thermistor, 4-bar battery LEDs, dual-colour WLAN/WAN LEDs, thermal mitigation and the A2 pin. |
| [`867-arm64-dts-qcom-add-msm8916-generic-uf896.patch`](../../msm89xx/patches/867-arm64-dts-qcom-add-msm8916-generic-uf896.patch) | `msm8916-generic-uf896.dts` | Full board DTS for the UF896 (v1.1) 4G router: ramoops, reset button GPIO 35, tri-colour status LEDs plus six extra indicator LEDs (charger / network / Wi-Fi / data-link). SIM slot 1 is the default and needs no userspace help; selection is **not** an AP GPIO. Also sets `qcom,a2-pin` on `&bam_dmux`: r4 shipped without it on the assumption the board does not hit the A2 quiesce wedge, but field logs show `a2_power.c:1216` aborting the remoteproc at ~930 s of uptime and then crash-looping every 70–130 s. |
| [`868-arm64-dts-qcom-add-msm8916-generic-jz02.patch`](../../msm89xx/patches/868-arm64-dts-qcom-add-msm8916-generic-jz02.patch) | `msm8916-generic-jz02.dts` | Full board DTS for the JZ02 three-SIM battery MiFi (SIM switch lines, battery/charger, LEDs, ramoops, A2 pin; no software-visible reset key). |
| [`872-arm64-dts-qcom-add-msm8916-generic-jz0145.patch`](../../msm89xx/patches/872-arm64-dts-qcom-add-msm8916-generic-jz0145.patch) | `msm8916-generic-jz0145.dts` | Full board DTS for the JZ0145 V33 stick (LEDs, reset button, ramoops, voice/A2 wiring). |
| [`877-arm64-dts-qcom-add-msm8916-generic-mifid.patch`](../../msm89xx/patches/877-arm64-dts-qcom-add-msm8916-generic-mifid.patch) | `msm8916-generic-mifid.dts` | Full board DTS for the HM-MIFIB-V18 (MIFID): 128x128 ST7735S panel, PMIC MPP4 backlight, battery/charger, SIM hot-swap line, voice, qmi-raw and A2 pin. |
| [`882-arm64-dts-qcom-add-msm8916-generic-jz08c-v50.patch`](../../msm89xx/patches/882-arm64-dts-qcom-add-msm8916-generic-jz08c-v50.patch) | `msm8916-generic-jz08c-v50.dts` | Full board DTS for the JZ08C V50 battery MiFi: ST7735S SPI4 LCD, LEDs/keys, SIM hot-swap line, ramoops and A2 pin. |
| [`883-arm64-dts-qcom-add-msm8916-generic-mf800b-lcd.patch`](../../msm89xx/patches/883-arm64-dts-qcom-add-msm8916-generic-mf800b-lcd.patch) | `msm8916-generic-mf800b-lcd.dts` | Full board DTS for the MF800B-LCD: ST7735S SPI5 panel (o32 window), GPIO36 backlight, 3650 mAh battery/charger, LEDs, ramoops and A2 pin. |
| [`889-arm64-dts-qcom-add-msm8916-generic-mf601stc-v02.patch`](../../msm89xx/patches/889-arm64-dts-qcom-add-msm8916-generic-mf601stc-v02.patch) | `msm8916-generic-mf601stc-v02.dts` | Full board DTS for the THWC MF601STC_V02 (second HM-MIFIB-V18 variant): ST7735S SPI3 panel, PMIC MPP4 backlight, 3000 mAh battery, keys/LEDs, voice and A2 pin. |
| [`899-arm64-dts-qcom-msm8916-thwc-ufi001c-board-extras.patch`](../../msm89xx/patches/899-arm64-dts-qcom-msm8916-thwc-ufi001c-board-extras.patch) | `msm8916-thwc-ufi001c.dts` | Extends the upstream UFI001C DTS with ramoops, `qcom,a2-pin` A2 hold, LED role mapping and the GPIO68 aux-LTE hog; leaves the upstream GPIO2-high SIM pinctrl unchanged. |
| [`893-arm64-dts-qcom-add-ramoops-to-uf02-uz801.patch`](../../msm89xx/patches/893-arm64-dts-qcom-add-ramoops-to-uf02-uz801.patch) | `msm8916-generic-uf02.dts`, `msm8916-yiming-uz801v3.dts` | Adds the standard ramoops reserved-memory region to the UF02 and UZ801 DTBs so recovery can expose the previous boot log. |

### 1.2 BAM-DMUX network driver (808–812, 814, 820, 821, 825, 828, 831–833, 848, 850, 874, 895)

The `qcom_bam_dmux` driver bridges the modem's BAM DMA channels to Linux network
interfaces (`wwan0`, `rmnet*`). This is the largest cluster — it carries the
fixes for the AP↔modem data path across modem restarts and A2 power collapses.

| Patch | Description |
| :---- | :---------- |
| [`808-bam-dmux-stats.patch`](../../msm89xx/patches/808-bam-dmux-stats.patch) | Accurate TX/RX packet & byte statistics; frees TX skbs and clears channel bitmaps on power-off. |
| [`809-bam-dmux-tx-pm-ordering.patch`](../../msm89xx/patches/809-bam-dmux-tx-pm-ordering.patch) | Acquire the runtime-PM reference **before** reserving a TX slot, closing a NULL-deref race with the A2 power-collapse sweep. |
| [`810-bam-dmux-tx-sweep-race.patch`](../../msm89xx/patches/810-bam-dmux-tx-sweep-race.patch) | Guards `start_xmit()` against a slot being swept (freed) under it by `bam_dmux_free_skbs()`. |
| [`811-bam-dmux-deferred-tx-telemetry.patch`](../../msm89xx/patches/811-bam-dmux-deferred-tx-telemetry.patch) | Diagnostics for the deferred-TX path (did a deferred packet ever reach the BAM?). |
| [`812-bam-dmux-preserve-deferred-tx.patch`](../../msm89xx/patches/812-bam-dmux-preserve-deferred-tx.patch) | Stops the quiesce from discarding deferred packets that were only DMA-mapped, never submitted. |
| [`814-bam-dmux-ssr-powerup-retry.patch`](../../msm89xx/patches/814-bam-dmux-ssr-powerup-retry.patch) | Retries the post-SSR power-up poll instead of giving up permanently (a slow modem firmware reload used to leave `wwan0` down until reboot). |
| [`820-bam-dmux-ssr-teardown-nonblocking-cancel.patch`](../../msm89xx/patches/820-bam-dmux-ssr-teardown-nonblocking-cancel.patch) | Makes the RX watchdog cancel non-blocking during teardown to avoid an ABBA deadlock on `state_lock`. |
| [`821-bam-dmux-ssr-teardown-flush-before-powerdown.patch`](../../msm89xx/patches/821-bam-dmux-ssr-teardown-flush-before-powerdown.patch) | Runs the SSR teardown to completion **before** `rproc_stop()` powers the modem (and its BAM) down. |
| [`825-bam-dmux-pc-state-reconcile.patch`](../../msm89xx/patches/825-bam-dmux-pc-state-reconcile.patch) | Reconciles the cached `pc_state` with the wire before branching — a dropped edge used to leave it stale and drive pc-ack timeouts. |
| [`828-bam-dmux-ack-stale-deassert.patch`](../../msm89xx/patches/828-bam-dmux-ack-stale-deassert.patch) | Acknowledges a missed deassert edge so the modem's `a2_task` does not time out (`a2_task.c:3179`). |
| [`831-bam-dmux-defer-dma-release-to-powered-modem.patch`](../../msm89xx/patches/831-bam-dmux-defer-dma-release-to-powered-modem.patch) | Defers releasing DMA channels (which write BAM registers) until the modem/BAM is powered again — avoids the AP hang. |
| [`832-bam-dmux-tx-stats-uaf.patch`](../../msm89xx/patches/832-bam-dmux-tx-stats-uaf.patch) | Snapshots `skb->len` before DMA submission; reading it after the completion callback is a use-after-free. |
| [`833-bam-dmux-down-ack-serialisation.patch`](../../msm89xx/patches/833-bam-dmux-down-ack-serialisation.patch) | Android-parity: resume waits for the modem to ack the down vote before voting up. **Board-gated to HMUF02-V5.** |
| [`848-bam-dmux-a2-pin.patch`](../../msm89xx/patches/848-bam-dmux-a2-pin.patch) | Driver support for the `qcom,a2-pin` DT property — holds the modem A2 power domain alive (`pm_runtime_forbid()`). |
| [`850-bam-dmux-reattach-on-already-open.patch`](../../msm89xx/patches/850-bam-dmux-reattach-on-already-open.patch) | Re-attaches the netdev when the modem re-issues `CMD_OPEN` without a matching `CMD_CLOSE` (internal restart the AP did not see as an SSR). |
| [`874-bam-dmux-pc-irq-recheck-state-under-lock.patch`](../../msm89xx/patches/874-bam-dmux-pc-irq-recheck-state-under-lock.patch) | Re-checks `pc_state` under `state_lock` in `pc_irq`, closing a race between the IRQ and the state machine. |
| [`895-bam-dmux-ack-notoggle-pc-reconcile.patch`](../../msm89xx/patches/895-bam-dmux-ack-notoggle-pc-reconcile.patch) | If the modem misses a vote and the ACK never toggles, trusts the live PC pin over the stale cached edge and processes the power-down direction. |

### 1.3 Remoteproc / modem subsystem (815, 826, 827)

| Patch | Description |
| :---- | :---------- |
| [`815-qcom-sysmon-ignore-wcnss-modem-ssr.patch`](../../msm89xx/patches/815-qcom-sysmon-ignore-wcnss-modem-ssr.patch) | Stops forwarding modem SSR notifications to WCNSS, whose firmware faults when told about modem shutdown. |
| [`826-remoteproc-q6v5-mss-msm-subsys-restart.patch`](../../msm89xx/patches/826-remoteproc-q6v5-mss-msm-subsys-restart.patch) | Android-parity `/sys/kernel/debug/msm_subsys/modem` restart lever; also fixes the `rproc->power` refcount so `rproc_shutdown` actually cycles the modem. |
| [`827-remoteproc-q6v5-mss-gfmux-clk-src-switch-ovr.patch`](../../msm89xx/patches/827-remoteproc-q6v5-mss-gfmux-clk-src-switch-ovr.patch) | Forces the clock on during the GFMUX source switch, matching the downstream/Android power-up path. |

### 1.4 RPMSG (819, 822, 823, 887)

| Patch | Description |
| :---- | :---------- |
| [`819-rpmsg-char-guard-null-eptdev.patch`](../../msm89xx/patches/819-rpmsg-char-guard-null-eptdev.patch) | Guards `rpmsg_char` against a NULL endpoint device. |
| [`822-rpmsg-smd-drain-pollers-before-free.patch`](../../msm89xx/patches/822-rpmsg-smd-drain-pollers-before-free.patch) | Drains outstanding pollers before freeing SMD channels, closing a poll use-after-free that could reset the AP. |
| [`823-rpmsg-wwan-ctrl-no-smd-poll-registration.patch`](../../msm89xx/patches/823-rpmsg-wwan-ctrl-no-smd-poll-registration.patch) | Reports the endpoint TX state without registering the caller in the SMD wait queue (module-level instance of the 822 bug). |
| [`887-rpmsg-qcom_smd-size-bounce-buffer-to-fifo.patch`](../../msm89xx/patches/887-rpmsg-qcom_smd-size-bounce-buffer-to-fifo.patch) | Sizes the `qcom_smd` bounce buffer to the RX FIFO so larger RPMSG frames are not truncated. |

### 1.5 Power, reset & EDL (813, 890)

| Patch | Description |
| :---- | :---------- |
| [`813-msm8916-reboot-to-edl-support.patch`](../../msm89xx/patches/813-msm8916-reboot-to-edl-support.patch) | Kernel support for warm-reboot into Emergency Download (EDL / 9008) mode, matching the `lk2nd` reset sequence. |
| [`890-arm64-dts-qcom-msm8916-ufi-reserve-peripheral-mem.patch`](../../msm89xx/patches/890-arm64-dts-qcom-msm8916-ufi-reserve-peripheral-mem.patch) | Reserves the vendor 6 MiB `peripheral` memory carve-out in `msm8916-ufi.dtsi` so Linux does not allocate into memory the bootloader removed from the map. |

### 1.6 Power rail, CPR, CPU & interconnects (818, 824, 834, 838, 841–846, 849, 851, 860, 894)

| Patch | Description |
| :---- | :---------- |
| [`818-arm64-dts-qcom-msm8916-pm8916-l13-voltage-range.patch`](../../msm89xx/patches/818-arm64-dts-qcom-msm8916-pm8916-l13-voltage-range.patch) | Widens PM8916 L13 to 3.05–3.3 V so the USB HS PHY can set its 3.3 V supply. |
| [`824-arm64-dts-qcom-msm8916-rpm-master-stats.patch`](../../msm89xx/patches/824-arm64-dts-qcom-msm8916-rpm-master-stats.patch) | Adds the `qcom,rpm-master-stats` node (APSS/MPSS/PRONTO slices) for RPM power-collapse accounting. |
| [`834-arm64-dts-qcom-msm8916-cpu-interconnect.patch`](../../msm89xx/patches/834-arm64-dts-qcom-msm8916-cpu-interconnect.patch) | Declares CPU→DDR interconnect paths (`cpu-mem`) with per-OPP bandwidth votes. |
| [`838-arm64-dts-qcom-msm8916-cpu-opp-max-800mhz.patch`](../../msm89xx/patches/838-arm64-dts-qcom-msm8916-cpu-opp-max-800mhz.patch) | Removes the 998.4 MHz CPU OPP, capping the cluster at 800 MHz (Android parity, lower rail voltage). |
| [`841-soc-qcom-spm-v3.0-set-vdd.patch`](../../msm89xx/patches/841-soc-qcom-spm-v3.0-set-vdd.patch) | Adds the SPM v3.0 VCTL/PMIC_DATA voltage-register interface to the APCS/L2 SAW that drives VDD_APC. |
| [`842-pmdomain-cpr-add-msm8916.patch`](../../msm89xx/patches/842-pmdomain-cpr-add-msm8916.patch) | Adds MSM8916 support to the mainline CPR (Core Power Reduction) driver — the AP-side CPU-rail voltage scaling. |
| [`843-arm64-dts-qcom-msm8916-cpr.patch`](../../msm89xx/patches/843-arm64-dts-qcom-msm8916-cpr.patch) | Adds the CPR DT node, QFPROM fuse corners and the `cpr_opp_table` for MSM8916. |
| [`844-dt-bindings-qcom-cpr-msm8916.patch`](../../msm89xx/patches/844-dt-bindings-qcom-cpr-msm8916.patch) | Extends the `qcom,cpr.yaml` binding for the MSM8916 CPR variant. |
| [`845-cpufreq-qcom-nvmem-add-msm8916.patch`](../../msm89xx/patches/845-cpufreq-qcom-nvmem-add-msm8916.patch) | Registers MSM8916 with `qcom-cpufreq-nvmem` and wires the `cpr` power domain. |
| [`846-arm64-dts-qcom-msm8916-cpr-attach-cpus.patch`](../../msm89xx/patches/846-arm64-dts-qcom-msm8916-cpr-attach-cpus.patch) | Attaches the CPUs to the CPR genpd and sets their OPP fuse levels. |
| [`849-arm64-dts-qcom-hmuf02v5-a2-pin.patch`](../../msm89xx/patches/849-arm64-dts-qcom-hmuf02v5-a2-pin.patch) | HMUF02-V5 DTS half of the A2 pin (848): sets `qcom,a2-pin` on `&bam_dmux` so the driver holds the modem A2 powered. |
| [`851-arm64-dts-qcom-uf02-uz801-a2-pin.patch`](../../msm89xx/patches/851-arm64-dts-qcom-uf02-uz801-a2-pin.patch) | UF02 + UZ801 DTS half of the A2 pin (848): sets `qcom,a2-pin` on `&bam_dmux` on the other two HiMI-baseband boards. |
| [`860-interconnect-qcom-msm8916-add-sync-state.patch`](../../msm89xx/patches/860-interconnect-qcom-msm8916-add-sync-state.patch) | Adds `icc_sync_state` to the MSM8916 interconnect provider so the AP releases its initial bandwidth votes at handoff (Android parity for DDR clocking). |
| [`894-opp-cpufreq-silence-eprobe-defer.patch`](../../msm89xx/patches/894-opp-cpufreq-silence-eprobe-defer.patch) | Uses `dev_err_probe()` in `qcom-cpufreq-nvmem` so normal `-EPROBE_DEFER` retries do not spam the boot log. |

### 1.7 Thermal (861, 999)

| Patch | Description |
| :---- | :---------- |
| [`861-arm64-dts-qcom-msm8916-ufi-thermal-mitigation.patch`](../../msm89xx/patches/861-arm64-dts-qcom-msm8916-ufi-thermal-mitigation.patch) | Thermal zones and cooling maps for Wi-Fi (65 °C) and PMIC (90 °C), added to the **shared** `msm8916-ufi.dtsi` so every board in the target gets them. |
| [`999-tsens-propagate-eprobe-defer.patch`](../../msm89xx/patches/999-tsens-propagate-eprobe-defer.patch) | Propagates `-EPROBE_DEFER` from TSENS NV calibration so the thermal sensor probes when QFPROM arrives late. |

### 1.8 Power supply & battery (854–866, 886, 891, 896–898)

The PM8916 voltage-mode BMS (`pm8916_bms_vm`) and linear charger (`pm8916_lbc`)
are the fuel gauge and charger of the battery-equipped boards (MF800B,
HM-MIFIB-V12).  Upstream reports neither a usable state of charge nor a pack
temperature, and the charger has no way to stop charging without also cutting
the system rail — these six patches add all three.

| Patch | Description |
| :---- | :---------- |
| [`854-power-supply-pm8916-bms-vm-report-capacity.patch`](../../msm89xx/patches/854-power-supply-pm8916-bms-vm-report-capacity.patch) | Derives `CAPACITY` from voltage — prefer the hardware OCV captured while off/suspended (valid for 180 s), else fall back to the live voltage so the estimate errs low, never high. |
| [`855-power-supply-pm8916-bms-vm-report-battery-temperature.patch`](../../msm89xx/patches/855-power-supply-pm8916-bms-vm-report-battery-temperature.patch) | Reads the optional `batt-therm` IIO channel and reports `TEMP`; a board without the channel keeps the room-temperature OCV table. |
| [`856-iio-adc-qcom-spmi-vadc-expose-bat-therm-as-temperature.patch`](../../msm89xx/patches/856-iio-adc-qcom-spmi-vadc-expose-bat-therm-as-temperature.patch) | Exposes VADC `LR_MUX1_BAT_THERM` as a temperature channel (internal 100 kΩ pull-up) instead of an unscaled raw voltage. |
| [`857-power-supply-pm8916-lbc-add-charge-enabled.patch`](../../msm89xx/patches/857-power-supply-pm8916-lbc-add-charge-enabled.patch) | Adds the writable `CHARGE_ENABLED` property: writing 0 clears `CHG_EN` while `PSTG_EN` stays on, so the stick runs from VBUS with the battery held instead of charged. |
| [`858-power-supply-pm8916-bms-vm-sample-temperature-on-demand.patch`](../../msm89xx/patches/858-power-supply-pm8916-bms-vm-sample-temperature-on-demand.patch) | Fixes the temperature read: `iio_read_channel_processed()` returns `IIO_VAL_INT` (1) on success, so the old non-zero test threw away every good sample and left 25 °C. |
| [`859-power-supply-pm8916-bms-vm-report-honest-charge-status.patch`](../../msm89xx/patches/859-power-supply-pm8916-bms-vm-report-honest-charge-status.patch) | Reports `NOT_CHARGING` when the charger's `CHARGE_ENABLED` is off, instead of claiming `Charging` for any online VBUS. |
| [`862-power-supply-pm8916-bms-vm-clear-fifo-latch.patch`](../../msm89xx/patches/862-power-supply-pm8916-bms-vm-clear-fifo-latch.patch) | Clears the BMS FIFO latch after draining a sample so a stale conversion cannot lock the next read. |
| [`863-power-supply-pm8916-bms-vm-vendor-vbat-lsb.patch`](../../msm89xx/patches/863-power-supply-pm8916-bms-vm-vendor-vbat-lsb.patch) | Uses the vendor VM-BMS VBAT LSB step (`293 µV`, not `300 µV`) for correct battery voltage/capacity. |
| [`864-power-supply-pm8916-lbc-report-battery-presence.patch`](../../msm89xx/patches/864-power-supply-pm8916-lbc-report-battery-presence.patch) | Makes the linear charger report battery presence honestly instead of treating a missing pack as present. |
| [`866-power-supply-pm8916-bms-vm-clear-fifo-latch-at-probe.patch`](../../msm89xx/patches/866-power-supply-pm8916-bms-vm-clear-fifo-latch-at-probe.patch) | Clears the BMS FIFO latch during probe as well, preventing a stale sample from the bootloader being consumed. |
| [`886-power-supply-pm8916-bms-vm-ignore-zero-ocv.patch`](../../msm89xx/patches/886-power-supply-pm8916-bms-vm-ignore-zero-ocv.patch) | Ignores a zero OCV sample and uses live voltage instead, so a cold boot does not report 0 % capacity. |
| [`891-power-supply-pm8916-zero-tmp-before-16bit-bulk-read.patch`](../../msm89xx/patches/891-power-supply-pm8916-zero-tmp-before-16bit-bulk-read.patch) | Zeros the temporary buffer before the charger's 16-bit bulk register read, avoiding stale upper-byte bits in the temperature/status value. |
| [`896-power-supply-pm8916-lbc-use-constant-charge-voltage.patch`](../../msm89xx/patches/896-power-supply-pm8916-lbc-use-constant-charge-voltage.patch) | Makes the PM8916 linear charger use the pack's constant-charge voltage setting instead of a hardcoded limit. |
| [`897-power-supply-pm8916-bms-vm-stabilize-capacity.patch`](../../msm89xx/patches/897-power-supply-pm8916-bms-vm-stabilize-capacity.patch) | Subtracts charging IR drop (`I * R_internal`) before the OCV->capacity lookup, limits capacity changes to 1 % per FIFO update, and blocks upward drift while not charging; stops 20 % jumps and charge-limit oscillation. |
| [`898-arm64-dts-qcom-mf601stc-v02-battery-resistance.patch`](../../msm89xx/patches/898-arm64-dts-qcom-mf601stc-v02-battery-resistance.patch) | Adds the measured MF601 pack internal resistance (`176000` µΩ) to its `simple-battery` node for patch 897. |

### 1.9 Display, media, audio & networking additions

| Patch | Description |
| :---- | :---------- |
| [`870-media-venus-venc-gate-h264-8x8-transform-on-v4-v6.patch`](../../msm89xx/patches/870-media-venus-venc-gate-h264-8x8-transform-on-v4-v6.patch) | Gates the Venus encoder's H.264 8x8 transform capability to firmware versions that support it. |
| [`871-media-videobuf2-allow-selecting-vmalloc-allocator.patch`](../../msm89xx/patches/871-media-videobuf2-allow-selecting-vmalloc-allocator.patch) | Allows selecting the vmalloc video-buffer allocator in Kconfig for the MSM8916 Venus stack. |
| [`873-asoc-qcom-msm8916-voice.patch`](../../msm89xx/patches/873-asoc-qcom-msm8916-voice.patch) | ASoC MSM8916 call-audio stack: q6voice, internal Bluetooth SCO, and in-call record/playback paths. |
| [`875-arm64-dts-qcom-mifib-v12-enable-voice.patch`](../../msm89xx/patches/875-arm64-dts-qcom-mifib-v12-enable-voice.patch) | Enables the voice/call-audio sound card on the HM-MIFIB-V12 DTS. |
| [`876-net-sched-act-mirred-do-not-push-mac-header-on-l3-ingress.patch`](../../msm89xx/patches/876-net-sched-act-mirred-do-not-push-mac-header-on-l3-ingress.patch) | Prevents `act_mirred` from pushing an Ethernet header for L3-ingress traffic. |
| [`878-drm-tiny-st7735r-add-128x128-offset.patch`](../../msm89xx/patches/878-drm-tiny-st7735r-add-128x128-offset.patch) | Adds the 128x128 ST7735S panel variant and clears the full 132x162 GRAM to avoid border noise (mifid offsets 2/1). |
| [`879-leds-pm8916-mpp-lcd-backlight.patch`](../../msm89xx/patches/879-leds-pm8916-mpp-lcd-backlight.patch) | Adds the PM8916 MPP current-sink LED/backlight driver used by the MIFID/MF601 LCDs. |
| [`880-net-sched-act-mirred-guard-l3-pull.patch`](../../msm89xx/patches/880-net-sched-act-mirred-guard-l3-pull.patch) | Guards the `act_mirred` L3 pull path and keys it off the skb layout. |
| [`881-net-ifb-do-not-pull-unpushed-mac-header.patch`](../../msm89xx/patches/881-net-ifb-do-not-pull-unpushed-mac-header.patch) | Stops the IFB driver from pulling a MAC header that was never pushed. |
| [`884-drm-tiny-st7735r-add-128x128-o32-variant.patch`](../../msm89xx/patches/884-drm-tiny-st7735r-add-128x128-o32-variant.patch) | Adds the `o32` 128x128 ST7735S panel variant for the MF800B-LCD window offset. |
| [`885-drm-st7735r-add-mf800b-lcd-vendor-init.patch`](../../msm89xx/patches/885-drm-st7735r-add-mf800b-lcd-vendor-init.patch) | Adds the MF800B-LCD vendor panel init sequence (frame rate, power, VCOM, gamma). |
| [`888-asoc-qcom-q6asm-dai-fix-stream-teardown-race.patch`](../../msm89xx/patches/888-asoc-qcom-q6asm-dai-fix-stream-teardown-race.patch) | Fixes the q6asm-dai stream teardown race with the event handler. |
| [`892-drm-tiny-st7735r-drop-spi-id-table-match.patch`](../../msm89xx/patches/892-drm-tiny-st7735r-drop-spi-id-table-match.patch) | Drops the SPI ID-table match requirement so the ST7735R driver binds through the DT compatible. |

### 1.9.1 Other SoC fixes

| Patch | Description |
| :---- | :---------- |
| [`816-qcom-smsm-validate-mbox-before-request.patch`](../../msm89xx/patches/816-qcom-smsm-validate-mbox-before-request.patch) | Skips requesting a mailbox for the local host and validates the `mboxes` phandle first, silencing boot error spam. |

### 1.10 OpenWrt source patches (openwrt-patches/)

| Patch | Targets | Description |
| :---- | :------ | :---------- |
| [`0001-package-pack-fix-IDIR-conffiles.patch`](../../openwrt-patches/0001-package-pack-fix-IDIR-conffiles.patch) | `include/package-pack.mk` | Fixes a latent `$(...)`-counting bug that made `make package/install` emit `IDIR_<pkg>: command not found` whenever a package (e.g. `base-files`) is repacked. Corrects `$$(IDIR_$(1))` to `$(IDIR_$(1))` while preserving the intended shell command substitutions and the apk `$`-ABI separator. |
| [`809-mac80211-enable-wcn36xx.patch`](../../openwrt-patches/809-mac80211-enable-wcn36xx.patch) | `package/kernel/mac80211/ath.mk` | Enables the `wcn36xx` (and `ath10k-sdio`) kernel modules on the `msm89xx` target. |
| [`810-rstrip-skip-carrier-mcfg.patch`](../../openwrt-patches/810-rstrip-skip-carrier-mcfg.patch) | `scripts/rstrip.sh` | Excludes the bundled carrier MCFG blobs from `rstrip` — they are modem firmware (`\x7fELF`), not AP executables, and stripping corrupts them. |
| [`811-wifi-sta-guard-phy-restart.patch`](../../openwrt-patches/811-wifi-sta-guard-phy-restart.patch) | `package/network/config/wifi-scripts/` — **both** `files/lib/netifd/wireless/mac80211.sh` (shell) and `files-ucode/lib/netifd/wireless/mac80211.sh` (ucode) | **Makes a radio restart safe while Station Mode is up.** `setup()` brackets the driver bring-up with `wifi-sta-guard down` … `wifi-sta-guard up`, and `teardown()` calls `wifi-sta-guard down`. Station Mode is not a `wifi-iface`, so netifd used to restart the phy underneath a live `wpa_supplicant` and crash the WCNSS firmware (`boot_exception_c_handlers.c:108: Data Abort Exception at 0x8b6b301c`). **Both drivers are patched** because wifi-scripts installs `files-ucode/` over `files/` when `CONFIG_WIFI_SCRIPTS_UCODE=y` (the default, and what this target builds) — patching only the shell driver would silently do nothing. See [Docs/WiFi/](../WiFi/). |
| [`812-base-files-release-floor.patch`](../../openwrt-patches/812-base-files-release-floor.patch) | `package/base-files/Makefile` | Floors `base-files` `PKG_RELEASE` at the release-floor value so a new image always supersedes hotfixed/rebuilt base-files packages. |
| [`813-mac80211-kmod-release.patch`](../../openwrt-patches/813-mac80211-kmod-release.patch) | `package/kernel/mac80211/Makefile` | Pins the mac80211 kmod package release for the shipped backports set. |

---

### 1.11 OpenWrt package patches (`openwrt-overlay/`)

These are patches against individual OpenWrt **packages** (and host tools). They live in
[`openwrt-overlay/`](../../openwrt-overlay/) and are merged into the tree by `build.sh`
(`cp -a openwrt-overlay/. openwrt/`) **before** the package build, so they shadow or extend
the upstream package sources. Because the merge never deletes, a renamed/removed patch must
be deleted from the prepared tree by hand (see `Docs/PATCHES_AND_PACKAGING.md` section 2).

#### 1.11.1 wcn36xx Wi-Fi driver fixes (`package/kernel/mac80211/patches/ath/`)

| Patch | Description |
| :---- | :---------- |
| [`450-wcn36xx-only-send-mc-list-when-sta-associated.patch`](../../openwrt-overlay/package/kernel/mac80211/patches/ath/450-wcn36xx-only-send-mc-list-when-sta-associated.patch) | Only pushes the multicast (MC) address list to firmware once the STA is associated -- avoids a firmware warning/crash when the list is set pre-association. |
| [`451-wcn36xx-mfp-wpa3.patch`](../../openwrt-overlay/package/kernel/mac80211/patches/ath/451-wcn36xx-mfp-wpa3.patch) | Adds Management Frame Protection (MFP) / WPA3 support to wcn36xx: advertises `MFP_CAPABLE` and all four BIP ciphers, hands BIP keys to mac80211 as software keys, and (as originally carried) sets `SW_MGMT_TX` on every CCMP key. The software-management workaround is superseded by patch 482; WPA3/PMF aggregation and throughput are fixed in [WPA3 (PMF) versus aggregation](../WiFi/WPA3_PMF_AND_AGGREGATION.md) §13. |
| [`452-wcn36xx-iface-combinations.patch`](../../openwrt-overlay/package/kernel/mac80211/patches/ath/452-wcn36xx-iface-combinations.patch) | Declares the AP+STA concurrent interface combination so the chip can run station mode alongside the AP. |
| [`453-wcn36xx-thermal-mitigation.patch`](../../openwrt-overlay/package/kernel/mac80211/patches/ath/453-wcn36xx-thermal-mitigation.patch) | Exposes the firmware thermal-mitigation state as a Linux cooling device. **Rebased onto backports 6.18.55 for 25.12.6** (hunk 2 gained the `WCN36XX_HAL_SET_THERMAL_MITIGATION_RSP` case). |
| ~~454~~ … ~~457~~ | **Dropped in 25.12.6 — now upstream.** Backports went 6.18.26 → 6.18.55 and absorbed all four: the HAL-response length check (`HAL response too large`, smd.c:3403), the print-reg-info truncation guard (smd.c ~2870), the trigger-BA length check (smd.c:2661) and the TX-ack timer shutdown (`timer_shutdown_sync(&wcn->tx_ack_timer)`, dxe.c:1058). They were deleted from the overlay; keeping them would have made the series fail to apply. |
| [`458-wcn36xx-bmps-concurrency-guard.patch`](../../openwrt-overlay/package/kernel/mac80211/patches/ath/458-wcn36xx-bmps-concurrency-guard.patch) | Guards the BMPS (power-save) state machine against concurrent enable/disable. |
| [`459-wcn36xx-rx-survey-null-band.patch`](../../openwrt-overlay/package/kernel/mac80211/patches/ath/459-wcn36xx-rx-survey-null-band.patch) | **Fixes a kernel PANIC** (NULL deref in the RX survey path when `wiphy->bands[band]` is NULL on a 2.4 GHz-only WCN with a stale chandef at vif teardown). **LIVE-VERIFIED**, flashed `c1216b14`, zero panics since. |
| [`460-wcn36xx-scan-timeout.patch`](../../openwrt-overlay/package/kernel/mac80211/patches/ath/460-wcn36xx-scan-timeout.patch) | **Fixes a permanent station outage**: `wcn->scan_req` was only cleared by a firmware scan indication, so one unanswered scan made every later scan return `-EBUSY` (wpa_supplicant: `CTRL-EVENT-SCAN-FAILED ret=-16` forever) until the module was reloaded. Clears it on start failure, adds a 15 s timeout that completes the scan itself, and cancels on the indication / in `wcn36xx_stop()`. See `Docs/WiFi/WCN36XX_MEMORY_CORRUPTION_INVESTIGATION.md` §7. |
| [`461-wcn36xx-scan-learn-band-guard.patch`](../../openwrt-overlay/package/kernel/mac80211/patches/ath/461-wcn36xx-scan-learn-band-guard.patch) | Only tags scan-learn frames as 5 GHz when that band exists, avoiding a NULL band use on 2.4 GHz-only WCN3620. |
| [`462-wcn36xx-drop-scan-ind-after-timeout.patch`](../../openwrt-overlay/package/kernel/mac80211/patches/ath/462-wcn36xx-drop-scan-ind-after-timeout.patch) | Drops a late firmware scan indication after the scan-timeout path already completed the scan. |
| [`463-wcn36xx-retry-delete-bss-and-drop-the-handle.patch`](../../openwrt-overlay/package/kernel/mac80211/patches/ath/463-wcn36xx-retry-delete-bss-and-drop-the-handle.patch) | Retries DELETE_BSS and drops the BSS handle so a failed teardown does not wedge the next join. |
| [`464-wcn36xx-ra-start-rate.patch`](../../openwrt-overlay/package/kernel/mac80211/patches/ath/464-wcn36xx-ra-start-rate.patch) | Adds the rate-adaptation start-rate module parameter (shared default `135`/MCS 7 on r2). |
| [`465-wcn36xx-recal-debugfs.patch`](../../openwrt-overlay/package/kernel/mac80211/patches/ath/465-wcn36xx-recal-debugfs.patch) | Adds the `debugfs` recal knob that re-sends the rate-adaptation config to firmware. |
| [`466-wcn36xx-raw-stats-debugfs.patch`](../../openwrt-overlay/package/kernel/mac80211/patches/ath/466-wcn36xx-raw-stats-debugfs.patch) | Adds the `debugfs` raw firmware statistics dump (summary/class/station blocks). |
| [`467-cfg80211-flush-stale-scan-msg.patch`](../../openwrt-overlay/package/kernel/mac80211/patches/ath/467-cfg80211-flush-stale-scan-msg.patch) | Flushes stale scan messages when an interface is removed, preventing a later scan from consuming old results. |
| [`468-wcn36xx-ampdu-latch.patch`](../../openwrt-overlay/package/kernel/mac80211/patches/ath/468-wcn36xx-ampdu-latch.patch) | Releases the A-MPDU start latch when a Block-ACK start fails. |
| [`469-wcn36xx-cfgwrite-debugfs.patch`](../../openwrt-overlay/package/kernel/mac80211/patches/ath/469-wcn36xx-cfgwrite-debugfs.patch) | Exposes a `debugfs` config-write path for power-save/RA experiments. |
| [`470-wcn36xx-tx-pwr-ctrl-close-loop-params.patch`](../../openwrt-overlay/package/kernel/mac80211/patches/ath/470-wcn36xx-tx-pwr-ctrl-close-loop-params.patch) | Adds tx-power-control closed-loop module parameters. |
| [`471-wcn36xx-keep-ap-group-key-in-software.patch`](../../openwrt-overlay/package/kernel/mac80211/patches/ath/471-wcn36xx-keep-ap-group-key-in-software.patch) | Keeps the AP group key in software so broadcast/multicast traffic works reliably. |
| [`472-wcn36xx-rx-decryption-flags-only-when-decrypted.patch`](../../openwrt-overlay/package/kernel/mac80211/patches/ath/472-wcn36xx-rx-decryption-flags-only-when-decrypted.patch) | Sets RX decryption flags only when the frame was actually decrypted. |
| [`473-wcn36xx-validate-hal-message-length.patch`](../../openwrt-overlay/package/kernel/mac80211/patches/ath/473-wcn36xx-validate-hal-message-length.patch) | Validates the HAL message length in the RX callback. |
| [`474-wcn36xx-platform-get-resources-put-smem-refs.patch`](../../openwrt-overlay/package/kernel/mac80211/patches/ath/474-wcn36xx-platform-get-resources-put-smem-refs.patch) | Fixes SMEM reference leaks in the WCN36xx platform-resource path. |
| [`475-wcn36xx-release-platform-resources-on-error.patch`](../../openwrt-overlay/package/kernel/mac80211/patches/ath/475-wcn36xx-release-platform-resources-on-error.patch) | Releases platform resources on probe/error paths. |
| [`476-wcn36xx-do-not-force-irq-trigger-type.patch`](../../openwrt-overlay/package/kernel/mac80211/patches/ath/476-wcn36xx-do-not-force-irq-trigger-type.patch) | Does not force the IRQ trigger type, respecting the platform's configured interrupt. |
| [`477-wcn36xx-stop-waiting-on-dead-firmware-on-remove.patch`](../../openwrt-overlay/package/kernel/mac80211/patches/ath/477-wcn36xx-stop-waiting-on-dead-firmware-on-remove.patch) | Stops waiting on dead firmware during remove, avoiding a teardown hang. |
| [`478-wcn36xx-disable-wcn3620-powersave.patch`](../../openwrt-overlay/package/kernel/mac80211/patches/ath/478-wcn36xx-disable-wcn3620-powersave.patch) | Disables WCN3620 station power-save by default to avoid the degraded-link/throughput failure mode. |
| [`479-wcn36xx-dxe-tx-gap-param.patch`](../../openwrt-overlay/package/kernel/mac80211/patches/ath/479-wcn36xx-dxe-tx-gap-param.patch) | Adds the `tx_gap_us` module parameter (default 0 = off): a pause after each low-channel DXE kick. On the HM-MIFIB-V18 the AP's TCP downlink collapses to 0.1-1.6 Mbit/s because back-to-back frames are lost in bursts; 1500 us restores about 7 Mbit/s. A measurement aid that busy-waits under the channel lock, set only on mifid by [`wcn36xx-mifid`](../../packages/wcn36xx-mifid/); the intended fix is one low-channel frame in flight until TX complete. |
| [`482-wcn36xx-rmf-mgmt-offload.patch`](../../openwrt-overlay/package/kernel/mac80211/patches/ath/482-wcn36xx-rmf-mgmt-offload.patch) | Fixes WPA3/PMF aggregation: configures RMF on AP/STA and the BSS self station, sends robust Action/Deauth/Disassoc frames through the peer STA/PTK DPU with `rmf=1` and lets the DPU encrypt protected management frames (removes the `SW_MGMT_TX` workaround), and marks firmware-decrypted protected management RX frames as decrypted. Restores ADDBA/MCS 7 under WPA3/PMF without a firmware patch. |

#### 1.11.2 Other package / host-tool patches

| Patch | Target | Description |
| :---- | :----- | :---------- |
| [`900-wpa-cli-dispatch-ssid-temp-disabled.patch`](../../openwrt-overlay/package/network/services/hostapd/patches/900-wpa-cli-dispatch-ssid-temp-disabled.patch) | `hostapd` | When a client fails WPA with a wrong PSK, hostapd dispatches an `SSID-TEMP-DISABLED` event so `wifi-sta-wpa-event` can flag the bad credential (drives the LuCI red alert). |
| [`0001-block-skip-nonexistent-fstab-in-config-try-load.patch`](../../openwrt-overlay/package/system/fstools/patches/0001-block-skip-nonexistent-fstab-in-config-try-load.patch) | `fstools` | Skips a non-existent fstab entry at config-try-load (router flash-storage robustness). |
| [`100-aarch64-use-sys-uio.patch`](../../openwrt-overlay/tools/elfutils/patches/100-aarch64-use-sys-uio.patch) | `tools/elfutils` | Build fix: include `<sys/uio.h>` on aarch64. |
| [`001-fix-pdc-load-config-segfault.patch`](../../openwrt-overlay/feeds/packages/libs/libqmi/patches/001-fix-pdc-load-config-segfault.patch) | `libqmi` | Fixes a segfault when loading a PDC (carrier) config. |
| [`002-qmicli-pdc-chunk-256.patch`](../../openwrt-overlay/feeds/packages/libs/libqmi/patches/002-qmicli-pdc-chunk-256.patch) | `libqmi` | Splits PDC config upload into 256-byte chunks (interop with the modem PDC loader). |
| [`0005-broadband-modem-qmi-fall-back-to-uim-on-uninitialized.patch`](../../openwrt-overlay/feeds/packages/net/modemmanager/patches/0005-broadband-modem-qmi-fall-back-to-uim-on-uninitialized.patch) | `modemmanager` | Falls back to the UIM path when QMI reports an uninitialized SIM/IMSI during boot. |
| [`100-iface-modem-voice-dont-match-different-index-by-number.patch`](../../openwrt-overlay/feeds/packages/net/modemmanager/patches/100-iface-modem-voice-dont-match-different-index-by-number.patch) | `modemmanager` | Prevents voice calls with different indexes from being matched by number. |

### 1.12 Custom packages (`packages/`)

39 userspace apps, daemons and LuCI modules live in `packages/`, copied by
`build.sh` into `openwrt/package/msm8916/`. The canonical table, descriptions
and shared-rootfs runtime gating notes are in
[`Docs/Custom Packages/README.md`](../Custom%20Packages/README.md), with kernel
modules in [`Kernel-Modules.md`](../Custom%20Packages/Kernel-Modules.md). The
patch catalogue does not duplicate that table.

### 1.13 BSP / board support (`msm89xx/`)

The board-support layer is **not** a single patch but a directory `msm89xx/` that `build.sh`
copies into `target/linux/msm89xx` (and merges `base-files/` into the rootfs). It comprises:

| Component | Role |
| :-------- | :--- |
| `patches/` | The kernel patches documented in section 1.1-1.9 (copied to `target/linux/msm89xx/patches/`). |
| `boards/` | One JSON manifest per board — identity, packages, features, GPT layout, boot key/failover and optional runtime defaults; drives the generated profile database and device blocks. |
| `base-files/` | Files shipped into the rootfs: shared preinit/init scripts, `board-profile` runtime helper, failsafe USB gadget, `himi-ok-guard`, `modem-bearer-watchdog`, APK feed config and keys. |
| `image/` | Image generation (manifest-driven device blocks, extlinux bootfs generation, shared rootfs/system image, recovery assembly, flash/firmware scripts). |
| `config-6.12` | Kernel config for the production build. `config-6.12-recovery` is **legacy/unused**: the recovery image no longer builds a kernel; it reuses the production kernel (`build-recovery.sh`). |
| `modules.mk` | Kernel-package (`kmod-*`) definitions for the target (12 kernel-module packages, each with a `description` definition). |
| `msm8916/` | Shared SoC-level DTS/build fragments. |
| `recovery/` | The headless recovery initramfs (USB gadget + dnsmasq + dropbear + dashboard) and frozen-image policy/table. |
| `Makefile` | Target makefile (`DEFAULT_PACKAGES` and image build). |

> The board device trees (801–807, 852, 853, 867, 868, 872, 877, 882, 883,
> 889) are kernel patches in `msm89xx/patches/`, not part of this BSP directory.
> The JSON manifests in `msm89xx/boards/` are the board metadata source of truth.

---

## 2. Detailed Technical Breakdown

### 2.1 Device Tree — board enablement

#### 801: Device Tree Makefile Registration
- **Target**: `arch/arm64/boot/dts/qcom/Makefile`
- **Purpose**: The upstream kernel Makefile does not list our generic 4G dongle
  targets. This adds them to `dtb-$(CONFIG_ARCH_QCOM)`:
  ```makefile
  dtb-$(CONFIG_ARCH_QCOM) += msm8916-generic-hmuf02v5.dtb
  dtb-$(CONFIG_ARCH_QCOM) += msm8916-generic-uf02.dtb
  dtb-$(CONFIG_ARCH_QCOM) += msm8916-generic-ufi001b.dtb
  dtb-$(CONFIG_ARCH_QCOM) += msm8916-generic-ufi003_mb_v02.dtb
  # UFI001C (msm8916-thwc-ufi001c.dtb) and UZ801 are already in the upstream Makefile.
  dtb-$(CONFIG_ARCH_QCOM) += msm8916-generic-mf800b.dtb
  dtb-$(CONFIG_ARCH_QCOM) += msm8916-generic-mifib-v12.dtb
  ```

#### 802: MSM8916 Reserved Memory Node Label
- **Target**: `msm8916.dtsi`
- **Purpose**: Upstream defines `reserved-memory` anonymously. Board DTS files
  need to append `ramoops` buffers, so this adds the phandle label:
  ```dts
  -	reserved-memory {
  +	reserved_memory: reserved-memory {
  ```

#### 803: UZ801V3 LED Functions
- **Target**: `msm8916-yiming-uz801v3.dts`
- **Purpose**: Assigns `LED_FUNCTION_WLAN` (blue, GPIO 6) and
  `LED_FUNCTION_WAN` (green, GPIO 8) so OpenWrt's LED monitor and `uci`
  triggers identify the indicators consistently across board variants.

#### 804: Generic UF02 Board Device Tree
- **Target**: `msm8916-generic-uf02.dts`
- **Compatible**: `"uf02,250605v0s", "qcom,msm8916"`
- **Purpose**: Reset button on GPIO 23 (active-high, pull-down) and tri-colour
  status LEDs — red (GPIO 72), green (GPIO 71, WAN), blue (GPIO 73, WLAN).

#### 805: Generic HMUF02-V5 Board Device Tree
- **Target**: `msm8916-generic-hmuf02v5.dts`
- **Compatible**: `"hmuf02v5,250605v0s", "qcom,msm8916"`
- **Purpose**:
  1. **Ramoops**: 1 MB at `0x8db00000` (256 KB record / 256 KB console / 256 KB pmsg).
  2. **Reset key**: GPIO 37 (`key_freset`, active-high, pull-down).
  3. **LEDs**: green GPIO 71 (WLAN), red GPIO 72 (POWER), blue GPIO 73 (WAN).
  4. **GPIO hogs** for SIM routing/power: `sim1_en` (GPIO 119, high), `sim2_en`
     (GPIO 14, low), `sim3_en` (GPIO 12, low), `sim_hotplug` (GPIO 114),
     `bat1` (GPIO 36), `ftest` (GPIO 106).

#### 806: Generic UFI001B Board Device Tree
- **Target**: `msm8916-generic-ufi001b.dts`
- **Compatible**: `"ufi001b,250605v0s", "qcom,msm8916"`
- **Purpose**:
  1. **Ramoops**: 1 MB at `0x8db00000`.
  2. **Reset key**: GPIO 37 (`key_freset`, active-high, pull-down).
  3. **LEDs**: red GPIO 22 (POWER), green GPIO 21 (WAN), blue GPIO 20 (WLAN).
  4. **SIM pinctrl** on `&mpss`, matching mainline `msm8916-thwc-ufi001c`:
     `esim-sel` (GPIO 0 and 3, low), `sim-en` (GPIO 1, low), and `sim-sel`
     (GPIO 2, **high**) so the physical SIM slot is selected.
  5. **GPIO hog**: `lte_aux` (`4G_L3`, GPIO 68, low).
  6. **A2 hold**: `qcom,a2-pin` on `&bam_dmux`.

#### 899: Upstream UFI001C Board DTS Extensions
- **Target**: `msm8916-thwc-ufi001c.dts` (mainline upstream DTS, compatible `"thwc,ufi001c", "qcom,msm8916"`)
- **Purpose**:
  1. **Ramoops**: 1 MiB at `0x8db00000`, matching the other UFI/HiMI boards.
  2. **LED roles**: red GPIO 22 POWER (default on), green GPIO 21 WAN, blue
     GPIO 20 WLAN.
  3. **Aux LTE GPIO**: `lte_aux` (`4G_L3`, GPIO 68, low) hog.
  4. **A2 hold**: `qcom,a2-pin` on `&bam_dmux`.
  5. The upstream GPIO0/1/2/3 SIM pinctrl (`esim-sel` low, `sim-en` low,
     `sim-sel` **high**) is left unchanged.

#### 807: Generic MF800B Board Device Tree
- **Target**: `msm8916-generic-mf800b.dts`
- **Purpose**: Board DTS for the MF800B stick: a 2100 mAh / 4.35 V LiPo fuel
  gauge (stock `qcom,v-cutoff-uv` 3.35 V, no `ocv-capacity-table`), the same
  ramoops region at the top of the `0x8bd00000–0x8dbfffff` System RAM range,
  a reset button on GPIO 102 (active-high, pull-down), and three active-high
  bi-colour LEDs (Wi-Fi green GPIO 73 / red GPIO 84,
  Cellular green GPIO 85 / red GPIO 72).

#### 852: Generic UFI003_MB_V02 Board Device Tree
- **Target**: `msm8916-generic-ufi003_mb_v02.dts`
- **Compatible**: `"ufi003,mb-v02", "qcom,msm8916"`
- **Purpose**: Board DTS for the UFI003_MB_V02 stick, built on `msm8916-ufi.dtsi`:
  1. **Ramoops**: 1 MB at `0x8db00000` (256 KB record / console / pmsg).
  2. **Reset key**: GPIO 37, active-high with pull-down — the same wiring as
     UF02, UFI001B and HMUF02-V5.
  3. **LEDs**: WAN green GPIO 21, WLAN blue GPIO 20, POWER red GPIO 22
     (default on). The shared `led-r`/`led-g`/`led-b` nodes are deleted first,
     so the generic LED scripts fall back to their colour defaults.
  4. **GPIO hogs** for SIM routing: `esim_sel` (GPIO 0, low), `sim_en`
     (GPIO 1, low), `sim_sel` (GPIO 2, high), `esim2_sel` (GPIO 3, low),
     `lte_aux` (GPIO 68, low).

#### 853: Generic HM-MIFIB-V12 Board Device Tree
- **Target**: `msm8916-generic-mifib-v12.dts`
- **Compatible**: `"mifib-v12,generic", "qcom,msm8916"`
- **Purpose**: Board DTS for the HM-MIFIB-V12 dongle — the project's second
  battery board (after the MF800B) and the only one with the full battery
  indicator set:
  1. **Battery**: `simple-battery` for the 4.2 V / 2150 mAh pack (stock
     `qrd_4v2_2000mah`): 3.35–4.2 V, 1 A constant charge, 100 mA termination,
     plus the stock OCV→state-of-charge table. **Do not copy the MF800B 4.35 V
     values** — this is a 4.2 V cell.
  2. **Charger**: `pm8916_lbc` with `monitored-battery`, fast-charge limited to
     4.2 V / 1 A; `pm8916_usbin` is disabled because the LBC owns VBUS detection.
  3. **Fuel gauge**: `pm8916_bms` with `monitored-battery`, `power-supplies` and
     the pack thermistor on `batt-therm` (VADC `LR_MUX1_BAT_THERM`).
  4. **VADC**: `channel@30` for the thermistor, ratiometric, 16 ms settle.
     `qcom,hw-settle-time` is in microseconds and the binding only accepts
     multiples of 100 µs (≤1000) or 2000 µs (>1000): the invalid `<10>` that was
     here first made the whole VADC probe fail with `-EINVAL`, which then left
     the BMS without a thermistor. Use `<16000>`.
  5. **LEDs**: dual-colour WLAN (green GPIO 73 / red GPIO 84) and WAN
     (green GPIO 85 / red GPIO 72), the 4-bar gauge (`green:bat` GPIO 0,
     `red:bat` GPIO 1, `batl3` GPIO 91, `batl4` GPIO 100) and `ftest` (GPIO 32,
     `default-state = "keep"`). All are `retain-state-suspended`.
  6. **Reset key**: GPIO 102, **active-low with pull-up** — the opposite of the
     MF800B/HMUF02-V5 wiring, so do not copy their active-high/pull-down flags.
  7. **GPIO hogs**: `sim1_en` (GPIO 119, high), `sim2_en` (GPIO 112, low),
     `sim3_en` (GPIO 12, low).
  8. **Thermal**: the HMUF02-V5 mitigation maps (Wi-Fi 65 °C, PMIC 90 °C) are
     reused — same SoC, same cooling devices.
  9. **A2 pin**: `&bam_dmux { qcom,a2-pin; }`. The board carries the same HiMI
     V1.0 baseband as HMUF02-V5/UF02/UZ801, so it gets the same modem hold.

#### 867: Generic UF896 (v1.1) Board Device Tree
- **Target**: `msm8916-generic-uf896.dts`
- **Compatible**: `"uf896,v1.1", "qcom,msm8916"`
- **Purpose**: Board DTS for the UF896 v1.1 4G LTE router, built on
  `msm8916-ufi.dtsi`:
  1. **Ramoops**: 1 MB at `0x8db00000` (256 KB record / console / pmsg) — the
     original PR #1 submission omitted it; restored here to match every other
     board.
  2. **Reset key**: GPIO 35, **active-low** with pull-up (the UF02 /
     HMUF02-V5 / UFI001B family wiring).
  3. **Status LEDs**: `led_r` GPIO 8, `led_g` GPIO 9, `led_b` GPIO 10, all
     active-high and exposed as `LED_FUNCTION_STATUS`.
  4. **Extra indicator LEDs** (`leds-extra`): charger blue GPIO 77 / red
     GPIO 78, network blue GPIO 81 / red GPIO 82, Wi-Fi green GPIO 83 and
     data-link blue GPIO 84.
  5. **No SIM GPIO hogs; A2 pin enabled**: slot 1 is the modem's default, so
     no userspace SIM helper ships. The board **does** hit the A2 quiesce
     wedge — field logs show `a2_power.c:1216` at ~930 s and a crash loop
     every 70–130 s afterwards — so patch `867` sets `qcom,a2-pin` on
     `&bam_dmux`, like the other HiMI-family boards.
- **Board bring-up quirk**: the modem boots into DMS operating mode
  `factory-test` (RF disabled, cannot register). `etc/init.d/uf896-modem-online`
  (START=60, ahead of ModemManager at 70) waits for `/dev/wwan0qmi0` and runs
  `qmicli --dms-set-operating-mode=online`.

### 2.2 BAM-DMUX network driver

The driver is `drivers/net/wwan/qcom_bam_dmux.c` (all patches in this cluster).
The fixes are interdependent and reflect a long investigation into why the
AP↔modem data path breaks across A2 power collapses and modem restarts.

#### 808: Statistics & Clean Shutdown
Upstream `bam_dmux` omitted packet/byte accounting (LuCI / `ip -s link`
reported 0). This adds `DEV_STATS_INC/ADD` for tx/rx packets and bytes, and on
power-off frees pending TX skbs and clears the channel bitmap so DMA buffers do
not leak and channel state does not corrupt.

#### 809: TX Power-Management Ordering
The runtime-PM reference must be acquired **before** a TX slot is reserved.
`pm_runtime_get_sync()` can run `bam_dmux_runtime_resume()`, which votes
`SMSM_A2_POWER_CONTROL` high; the modem then asserts A2 and
`bam_dmux_pc_irq()` → `bam_dmux_pm_restart()` frees every `tx_skbs[]` slot. If
the slot were reserved first, the skb would be freed under this function and
`bam_dmux_skb_dma_map()` would dereference a NULL `skb_dma->skb`.

#### 810: TX-Sweep Race Guards
An A2 power-collapse sweep can NULL a TX slot while `start_xmit()` is between
`bam_dmux_tx_queue()` and the map call, because `start_xmit` does not hold
`state_lock`. Since the sweep also freed the skb, the patch fails cleanly
instead of dereferencing NULL, and counts every prevented crash.

#### 811: Deferred-TX Telemetry
Diagnostics for the deferred-TX path — counts how many deferred packets were
queued, actually submitted, and discarded with a live skb. This answered, with
data, whether a packet deferred while the resume was in flight ever reached the
BAM.

#### 812: Preserve Deferred TX
A deferred slot was only DMA-mapped, never submitted, so the quiesce never had
a descriptor of its own to terminate — the mapping is still valid for the
rebuilt channel. Freeing them (the old behaviour) threw away the packet
`start_xmit()` had just deferred while waiting for the very wake that ran the
free. Measured before the fix: 27 deferred, 27 wiped with a live skb, 0
submitted.

#### 814: SSR Power-Up Retry
The first power-up attempt polls the modem's A2 line for 3200 ms — enough for a
warm restart but not a full firmware reload (~5.9 s observed). On expiry the
work returned and never ran again, leaving `wwan0` down until reboot. This adds
a bounded retry (`BAM_DMUX_SSR_POWERUP_MAX_RETRIES 20`, ~77 s extra).

#### 820: SSR Teardown Non-Blocking Cancel
`bam_dmux_power_off()` is always reached under `state_lock`; a synchronous
cancel of `rx_watchdog_work` (which wants `state_lock`) is an ABBA deadlock. The
watchdog cancel is made non-blocking (it re-checks under the lock);
`rx_rearm_work` stays synchronous because it does not take `state_lock`.

#### 821: SSR Teardown Flush Before Power-Down
`rproc_stop()` fires the `BEFORE_SHUTDOWN` notifier and then, tens of ms later,
powers the modem down. The teardown work terminates and **releases** the
BAM-DMUX DMA channels, and the BAM lives in the modem's power domain. Left
asynchronous, the release raced the power-down; this patch runs the teardown to
completion before `rproc_stop()` continues.

#### 825: Reconcile `pc_state` With the Wire
`pc_state` only tracks `pc_irq` edges, so a dropped edge leaves it stale-high
while the modem is collapsed, and the branch logic never reads the wire. This
is the highest-rate pc-ack timeout class (40 % of resumes vs 2.3 % when the
wire is high). The patch trusts the wire: it clears the cached edge, and the
resync path re-reads the line under `state_lock`.

#### 828: Acknowledge a Stale Deassert
If the deassert really happened (the wire is low) but `pc_irq()` missed the
edge, the AP's ack toggle is left one short. The modem never sees its deassert
acked, its `a2_task` waits, and it asserts ~15 s later (`a2_task.c:3179`).
Measured: 8 of 8 `a2_task.c:3179` fatals followed a stale edge by 15.0–25.7 s.
The patch re-checks under `state_lock` and acks.

#### 831: Defer DMA Release to a Powered Modem
`dma_release_channel()` → `bam_free_chan()` writes BAM registers, and the BAM
sits in the modem's power domain (`qcom,powered-remotely`). The SSR teardown
always runs with the modem collapsed, so releasing there races the BAM
power-down and a register access to the unpowered BAM wedges the AP. The
release is deferred to `bam_dmux_power_on()`.

#### 832: TX Statistics Use-After-Free
Once the DMA is submitted, the completion callback can free the skb before the
accounting runs; reading `skb->len` then is a use-after-free (observed: one
freed skb accounted ~4 GB). The patch snapshots the length while the skb is
still owned.

#### 833: Down-Ack Serialisation (board-gated to HMUF02-V5)
Android parity (`bam_dmux.c ul_wakeup()`): on the HMUF02-V5 the resume waits for
the modem to ack the down vote before voting up. A flag set by
`bam_dmux_runtime_suspend()` and cleared by `bam_dmux_runtime_resume()` gates
the wait. **Gated to HMUF02-V5** via
`of_machine_is_compatible("hmuf02v5,250605v0s")`, because the UFI001B shares the
baseband line but does not manifest the fatal.

#### 848: Board-Gated A2 Pin
Adds the `qcom,a2-pin` DT property. When set, the driver calls
`pm_runtime_forbid()` on `&bam_dmux` (holds `power/control=on` forever), keeping
the modem's A2 power domain alive. Applied from `bam_dmux_netdev_open()` once
the device is runtime-ACTIVE, so the forbid's resume is a no-op.

#### 849: HMUF02-V5 DTS A2 Pin
The device-tree half of 848: sets `qcom,a2-pin` on `&bam_dmux` for the
HMUF02-V5 board. Its modem (`HIMI_U01_MODEM_V1.0`) can wedge its internal A2
quiesce handshake when the AP releases the A2 power vote and then asserts
`a2_power.c:1189`; holding the domain on is the workaround. UF02 and UZ801 set
the same property in patch 851 and HM-MIFIB-V12 in patch 853; UFI001B and
MF800B do not and keep normal runtime suspend.

#### 851: UF02 + UZ801 DTS A2 Pin
Extends 849's A2 pin to the other two boards on the same HiMI baseband line —
UF02 (`HIMI_U01_MODEM_V1.0`, same as HMUF02-V5) and UZ801 (same HiMI family).
Both are exposed to the identical `a2_power.c:1189` quiesce wedge, so both set
`qcom,a2-pin` on `&bam_dmux` (HM-MIFIB-V12 sets it in its own board file, patch
853). UFI001B (modem `MPSS.DPM.2.0.2`, V2.0) and MF800B are left on the normal
runtime-suspend path.

#### 850: Re-Attach on Already-Open
The channel can already be marked open if the modem re-issued `CMD_OPEN`
without a matching `CMD_CLOSE` (e.g. after an internal restart the AP did not
observe as an SSR). The netdev can still be detached; bailing out would leave it
detached and silently kill the data path. `netif_device_attach()` and the
netdev-registration work are idempotent, so the patch re-runs them.

### 2.3 Remoteproc / modem subsystem

#### 815: Sysmon Ignore WCNSS Modem SSR
WCNSS firmware does not implement modem SSR event handling and faults if
notified of modem shutdown. The patch skips those notifications:
```c
if (!strcmp(sysmon->name, "wcnss") && !strcmp(sysmon_event->subsys_name, "modem"))
    return NOTIFY_DONE;
```

#### 826: Android-Parity Clean-Restart Interface
Android's `subsystem_restart` framework exposes `/sys/kernel/debug/msm_subsys/<name>`;
writing `restart` shuts the subsystem down and powers it back up from a
workqueue. Mainline has no equivalent — the only lever is the synchronous
`remoteproc0/state` file, whose stop path blocks the caller inside the q6v5
force-stop handshake (and can be caught by the PMIC watchdog). This provides the
non-blocking node for the modem.
- **Refcount fix**: the lever silently no-ops when `rproc->power > 1` (a stray
  duplicate `start` inflates it, and `rproc_boot` bumps it even when
  short-circuiting). The patch does `atomic_set(&rproc->power, 1)` before
  `rproc_shutdown` so an inflated-refcount restart actually cycles the modem.

#### 827: GFMUX Clock Source Switch Override
Matches the downstream/Android q6v56 power-up path, which forces the clock on
during a source switch. The live Android `GFMUX_CTL` reads `BIT(1)|BIT(8)`; the
patch logs the bootloader value for interpretability.

### 2.4 RPMSG

#### 819: Guard NULL Endpoint Device
Returns early from `rpmsg_char` when the endpoint device is NULL.

#### 822: Drain SMD Pollers Before Free
A task blocked in `poll()`/`ppoll()` on an rpmsg endpoint holds a
`poll_table_entry` linked in `channel->fblockread_event`; it is only unlinked by
`poll_freewait()` once the woken task is scheduled again. `device_for_each_child()`
wakes it but does not wait, while the edge release callback that frees the
channels runs synchronously a few lines later — so the channel is freed while
the poller still points into it, and `poll_freewait()` walks recycled memory.
The patch adds a drain barrier.

#### 823: No SMD Poll Registration in rpmsg_wwan_ctrl
Reports the endpoint's TX state without registering the caller in the SMD wait
queue, removing a reachable instance of the 822 use-after-free without a kernel
flash (see 822 for the in-kernel drain).

### 2.5 Power, reset & EDL

#### 813: Emergency Download (EDL / 9008) Mode
Enables warm-reboot into EDL from `reboot edl`/`reboot dload`, replicating the
`lk2nd` reset sequence:
1. **IMEM cookies**: writes `0x444C4F57`/`0x12345678`/`0x56781234` at
   `0x08600FE0`.
2. **TCSR boot detect**: `qcom_scm_set_edload_mode()` sets bit 0 of
   `TCSR_BOOT_MISC_DETECT` (`0x193D100`). Note: the `QCOM_DLOAD_FULLDUMP` path
   must **not** be used — Linux encodes it into bits[5:4] (0x10), whereas
   MSM8916 PBL checks bit[0] (0x01).
3. **PM8916 PON**: warm-reset config, clears the PMIC watchdog.
4. **PMIC arbiter halt**: SCM service `0x9`, cmd `0x1` (retries cmd `0x2`).
5. **PS_HOLD assert**: writes 0 with system-off priority 130.

### 2.6 Power rail, CPR & CPU

#### 818: PM8916 L13 Voltage Range
`phy-qcom-usb-hs.c` calls `regulator_set_voltage_triplet(v3p3, 3050000, 3300000, 3300000)`.
`v3p3-supply` is PM8916 `l13`, configured fixed at 3.075 V
(`min == max`), so the regulator core rejects the request with
`l13: voltage operation not allowed`. The patch widens the constraints to
3.05–3.3 V (within the physical PLDO range).

#### 824: RPM Master Stats
Adds the `qcom,rpm-master-stats` node with APSS/MPSS/PRONTO slices. Ground
truth is the stock HMUF02-V5 DTS: `qcom,rpm-master-stats@60150` with
`qcom,master-offset = <0x1000>` and `qcom,masters = "APSS","MPSS","PRONTO"` →
`0x60150`/`0x61150`/`0x62150` (stride `0x1000`, record `0x50` =
`sizeof(struct rpm_master_stats)`).

#### 834: CPU Interconnect
Declares `interconnects = <&bimc MASTER_AMPSS_M0 &bimc SLAVE_EBI_CH0>` with
`interconnect-names = "cpu-mem"` and per-OPP `opp-peak-kBps` votes (3.2 GB/s and
8.528 GB/s). Note: the CPU→DDR fabric is RPM-only on MSM8916; from the AP this
is a vote, not a control (see the DDR investigation docs).

#### 838: Cap CPU at 800 MHz
Removes the 998.4 MHz OPP so the cluster tops out at 800 MHz, matching
Android's OPP maximum and keeping the CPU rail at a lower voltage.

#### 841: SPM v3.0 Set VDD
Adds the APCS/L2 SAW voltage-register interface. The SAW v3.0 VCTL /
PMIC_DATA_3 selector is the raw PMIC VSET value: for the ULT_HF range used by
PM8916 S2 (VDD_APC), `vlevel = (uV - 375000) / 12500` (1.15 V → 62 / `0x3e`).
The APCS/L2 SAW at `0xb012000` is the master that drives the shared VDD_APC
rail; its SPM sequence is owned by PSCI firmware, so only the voltage registers
(VCTL/PMIC_DATA_3, kicked via RST and polled through PMIC_STS) are touched.

#### 842: CPR for MSM8916
MSM8916 uses a single APC rail (PM8916 S2, SAW/SPM controlled) with three CPR
fuse corners. Per-chip voltages live in QFPROM row 27; there is no
per-corner quotient-offset fuse, so the offset is derived from the difference
between adjacent fuse-corner quotients. The ring-oscillator select fuse is 3
bits (8 step-quotient entries, all 26). This is what drops the CPU rail from
1.15 V to Android's ~1.05 V.

#### 843: CPR DT Node
Adds the CPR node, the QFPROM row-27 fuse cells (SVS/NORMAL/TURBO corners: each
a 6-bit initial voltage — MSB is a sign bit, 10 mV step — and a 12-bit target
quotient, plus a shared 3-bit ring-oscillator select) and the `cpr_opp_table`.

#### 844: CPR Binding
Extends `qcom,cpr.yaml` for the MSM8916 variant (`qcom,msm8916-cpr`), the
`qcom,cpr-loop-disable` bring-up lever, and the MSM8916 fuse-cell layout (no
per-corner quotient offset, no revision cell).

#### 845: cpufreq-nvmem for MSM8916
Registers MSM8916 with `qcom-cpufreq-nvmem` with `genpd_names = { "cpr" }`.

#### 846: Attach CPUs to CPR
Attaches the CPUs to the CPR genpd and sets their `qcom,opp-fuse-level`
(SVS/NORMAL).

### 2.7 Thermal

#### 847: HMUF02-V5 Thermal Mitigation
The WCN36XX firmware supports `WCN36XX_HAL_SET_THERMAL_MITIGATION_REQ` (level
0–4; 1–4 progressively disable TX AMPDU aggregation and reduce transmit power),
exposed as the `wcn36xx` cooling device. There is no dedicated WCNSS temperature
sensor, so — like Android's thermal-engine — the trip is driven from the CPU
cluster sensor (tsens5 / cpu0-1) at 65 °C; the PMIC trip is at 90 °C. Patch
861 puts them in `msm8916-ufi.dtsi`, which every board file includes, so all
boards share one copy.

#### 999: TSENS Propagate `-EPROBE_DEFER`
`tsens_calibrate_nvmem()` reads QFPROM NVMEM cells; if the provider has not yet
probed it returns `-EPROBE_DEFER`, which the driver used to treat as fatal,
disabling SoC thermal monitoring. The patch propagates it so the probe defers:
```c
ret = tsens_calibrate_nvmem(priv, 3);
if (ret == -EPROBE_DEFER)
    return ret;
```

### 2.8 Power supply & battery

The battery path is three drivers: `pm8916_lbc` (linear charger),
`pm8916_bms_vm` (voltage-mode fuel gauge) and `qcom-spmi-vadc` (the PMIC ADC
that samples the pack thermistor). The first two are the only place in the tree
where the user-visible battery numbers come from, and neither was usable on
this platform without the patches below.

#### 854: BMS-VM Reports Capacity
The VM-BMS is voltage-only: there is no coulomb counter and no current sense,
so state of charge has to be derived from voltage. The patch prefers the
open-circuit voltage the hardware captured while the system was off or
suspended — the only sample not distorted by system load — and treats it as
valid for `PM8916_BMS_VM_OCV_TIMEOUT_S` (180 s). Past that it falls back to the
live voltage, which reads low under load, so the resulting percentage is a
conservative (low) estimate rather than an optimistic one.

#### 855: BMS-VM Reports Battery Temperature
The pack thermistor is wired to the PMIC VADC, not to the BMS block, so it has
to be sampled separately through an optional `batt-therm` IIO channel. When the
node does not provide one the driver simply reports no temperature and keeps
using the room-temperature OCV table — a board without a thermistor is not
broken by this patch.

#### 856: VADC Exposes the Battery Thermistor as a Temperature
`LR_MUX1_BAT_THERM` was registered with `VADC_CHAN_NO_SCALE`, i.e. as a raw
voltage. It is wired to the internal 100 kΩ pull-up, which is exactly what the
downstream "ratiometric + therm scale function" pair describes, so the channel
is changed to `VADC_CHAN_TEMP(..., SCALE_THERM_100K_PULLUP)` and userspace
reads millidegrees directly.

#### 857: LBC Adds `CHARGE_ENABLED`
The charger could not stop charging without also cutting power to the system.
This adds a writable `POWER_SUPPLY_PROP_CHARGE_ENABLED` property (plus its
sysfs attribute): writing 0 clears `CHG_EN` while `PSTG_EN` stays enabled, so
the stick keeps running from VBUS and the battery is merely *held*. This is the
kernel side of the charge limiter (`battery-charge-limit`, default 85 %).

#### 858: Sample the Temperature On Demand
`iio_read_channel_processed()` returns the IIO value type on success —
`IIO_VAL_INT == 1`, not 0. The original `if (iio_read_channel_processed(...))`
therefore discarded **every** good sample and left the temperature at the
`25000` placeholder, so the gauge always looked like it was at 25 °C. The
helper now returns an int, treats only `ret < 0` as failure (`-ENODATA` when no
channel is configured) and is called on demand from the property getter.

#### 859: Report an Honest Charge Status
The BMS reported `STATUS=Charging` whenever a charger was present (VBUS online)
without checking whether charging was actually enabled. With the charge limit
holding the battery that is wrong, and LuCI showed "Charging" at 85 % forever.
The driver now queries the supplying charger's `CHARGE_ENABLED` and reports
`POWER_SUPPLY_STATUS_NOT_CHARGING` when it is off.

### 2.9 Other SoC

#### 816: SMSM Validate Mailbox Before Request
In Linux 6.12, `mbox_request_channel()` prints `can't parse "mboxes" property`
whenever `fwnode_property_get_reference_args()` fails. MSM8916 defines
`mboxes = <0>, <&apcs 13>, <0>, <&apcs 19>;` where host 0 is APPS
(`local-host`) and host 2 is the empty AUDIO placeholder. The driver looped
over all hosts unconditionally, spamming boot errors. The patch:
1. Skips the mailbox request for `smsm->local_host` (APPS never IPCs to itself).
2. Uses `of_parse_phandle_with_args()` to validate the phandle first.
3. Propagates `-EPROBE_DEFER` cleanly if the mailbox controller is still probing.

### 2.10 OpenWrt source patches

#### 0001: package-pack IDIR / conffiles fix
The upstream `include/package-pack.mk` used `$$(IDIR_$(1))` (three dollar signs) in a Make
context where two are required: Make expands `$(...)` once and passes the result to the
shell, whereas `$$(...)` is passed to the shell as a literal `$(...)` and the shell then
tries to run `IDIR_base-files` as a command -> `command not found`, build dies at
`package/install`. The fix changes every `$$(IDIR_$(1))` / `$$$$(IDIR_$(1))` to
`$(IDIR_$(1))` without touching the intended shell command substitutions
(`$$$$(cat ...)`, `$$$$(MKHASH ...)`), the shell variables (`$$$$FILE`, `$$$$CONTROL`), or
the apk `$`-ABI separator (`$(1)$$(ABIV_$(1))` must stay three-`$`). The bug is latent in
both the v25.12.5 and v25.12.6 upstream tags and only triggers when a package ipk is
repacked (e.g. a clean `rebuild`), so it was masked by incremental builds that reused a
cached ipk.

#### 809: mac80211 wcn36xx Support
Enables `kmod-wcn36xx` (WCN3660/3680 Wi-Fi) and `kmod-ath10k-sdio` in OpenWrt's
mac80211 package: adds the `@TARGET_msm89xx` dependency to `kmod-ath`, defines
`KernelPackage/wcn36xx` with autoload/probe, and enables `WCN36XX_DEBUGFS`.

#### 810: rstrip Skip Carrier MCFG
Every carrier MCFG (`mcfg_sw.mbn`) begins with the `\x7fELF` magic, so `file(1)`
reports it as an ELF executable, and `rstrip.sh` fed it to `sstrip -z`, which
rewrites the header and truncates the blob (29816 → 29813 bytes, SHA-1 changes).
These are modem firmware images, not AP executables. The patch excludes
`*/qcom-carrier-autocfg/mcfg/*` the same way `/lib/firmware` already is.

---

### 2.11 OpenWrt package patches (`openwrt-overlay/`)

Merged into the tree by `build.sh` before the package build (a `cp -a` that shadows upstream
package sources). The wcn36xx series is **six** patches (450-453, 458, 459) as of 25.12.6: the
four hardening patches (454-457) were absorbed by backports 6.18.55 and deleted. What remains:
451/452 add WPA3/MFP and AP+STA concurrency; 453 exposes firmware thermal mitigation as a
cooling device (rebased onto 6.18.55); 458 is a BMPS power-save concurrency guard; and -- most
important -- **459**, a NULL-deref PANIC in the RX survey path that was **LIVE-VERIFIED**
(flashed `c1216b14`, zero panics since). `hostapd` 900 dispatches `SSID-TEMP-DISABLED`
on a wrong-PSK failure (drives the `wifi-sta-wpa-event` LuCI red alert). `libqmi` 001/002
fix a PDC config-load segfault and split the upload into 256-byte chunks -- both required by
`qcom-carrier-autocfg`. `fstools` 0001 and `elfutils` 100 are build/runtime robustness fixes.

> **Upgrading the backports tree.** The overlay merge never deletes, so when a patch becomes
> upstream you must remove it from **both** `openwrt-overlay/` and the prepared
> `openwrt/` tree, or the series fails with `1 out of 2 hunks FAILED` and the whole
> `package/kernel/mac80211` build dies. Always regenerate a rebased patch against the
> pristine `openwrt/dl/backports-<ver>.tar.zst` with the preceding patches already applied,
> then replay 450 → 451 → 452 → 453 → 458 → 459 to confirm zero rejects.

### 2.12 Custom packages (`packages/`)

The 21 apps are catalogued in table 1.12. The ones carrying project-critical logic:

- `qcom-carrier-autocfg` -- selects/activates the MCFG/PDC carrier profile from the SIM
  (Jio/MCFG work); depends on libqmi 001/002.
- `luci-app-modem-watchdog` + the `modem-bearer-watchdog` base-file script -- SSR/zombie
  recovery (re-registers the bearer, nudges ModemManager when it dies).
- `qcom-time-daemon` -- sets the system clock from cellular time.
- `rmtfs` / `qrtr` -- the QRTR/EFS transport the above rely on.
- `reboot-edl` -- wraps the kernel EDL support for recovery.
- `uci-usb-gadget` / `luci-app-usb-gadget` -- USB gadget (ethernet/serial) management,
  including the failsafe gadget.
- `diag-bind` / `diag-efs` / `diag-logtool` -- the SMD DIAG toolchain for modem debug.

### 2.13 BSP / board support (`msm89xx/`)

The BSP is a directory, not a patch. `build.sh` copies it to `target/linux/msm89xx` and merges
`base-files/` into the rootfs. Highlights:

- `base-files/etc/apk/repositories.d/customfeeds.list` adds the **upstream 25.12.x binary
  feeds** at *runtime* (so users can `apk add` any upstream package -- including telephony and
  video -- without rebuilding), while `CONFIG_VERSION_REPO` points `apk` at our own
  kmod/userspace repo for the vermagic-locked kernel modules.
- `base-files/etc/apk/keys/` ships our signing key plus `openwrt-25.12.pem` (the upstream
  25.12.x apk key) so those feeds are trusted.
- `config-6.12` pins the kernel configuration; `modules.mk` defines the `kmod-*`
  packages; `recovery/` is the headless recovery initramfs (USB gadget + dnsmasq +
  dropbear + the WiFi modules), packed onto the production kernel as a ramdisk.
  `config-6.12-recovery` is kept for reference only — nothing builds it any more.

---

## 3. Maintenance and Patch Ingestion Workflow

When developing or updating patches:

1. **Source location**:
   - Kernel patches → [`msm89xx/patches/`](../../msm89xx/patches/)
   - OpenWrt build-tree patches → [`openwrt-patches/`](../../openwrt-patches/)
   - OpenWrt package patches -> [`openwrt-overlay/`](../../openwrt-overlay/) (merged into the tree by `build.sh` before the package build)
   - Custom packages -> [`packages/`](../../packages/) (copied to `package/msm8916/` by `build.sh`)
   - BSP / board support -> [`msm89xx/`](../../msm89xx/) (base-files, image, config, modules, recovery)
2. **Numbering scheme**: three-digit, applied in lexical order. Numbers are
   stable identifiers, not a contiguous sequence — gaps (817, 829, 830, 835–837,
   839, 840) are removed/retired patches and must not be reused casually.
   - `801–807`, `852–853`, `867`: device-tree board enablement
   - `808–851`: kernel drivers (BAM-DMUX, remoteproc, rpmsg, power, CPR, thermal)
   - `854–859`: power supply & battery (PM8916 LBC charger, VM-BMS, VADC)
   - `999`: trailing bug fixes that must sort last
3. **Format**: unified diff (`diff -u` / `git diff`) with `a/...` and `b/...`
   paths.
4. **Integration**: during a build, [`build.sh`](../../build.sh) and
   [`scripts/openwrt-prepare.sh`](../../scripts/openwrt-prepare.sh) synchronize
   [`msm89xx/patches/`](../../msm89xx/patches/) into OpenWrt's
   `target/linux/msm89xx/patches/`, and apply
   [`openwrt-patches/`](../../openwrt-patches/) to the OpenWrt source tree
   before the kernel/package build.
5. **Board-gating**: a few patches are only correct for a specific modem
   revision. Currently only **833** is gated (to HMUF02-V5 via
   `of_machine_is_compatible`). Board-specific behaviour is otherwise expressed
   through DT properties (e.g. `qcom,a2-pin` in 849/851/853), not `#ifdef`s.
