# OpenWrt for Qualcomm Snapdragon 410 (MSM8916) 4G LTE USB Sticks & Modems

[![OpenWrt Version](https://img.shields.io/badge/OpenWrt-25.12.7-blue.svg)](https://openwrt.org/)
[![Kernel](https://img.shields.io/badge/Linux_Kernel-6.12.122-green.svg)](https://kernel.org/)
[![Architecture](https://img.shields.io/badge/Arch-aarch64-orange.svg)](https://en.wikipedia.org/wiki/AArch64)
[![License](https://img.shields.io/badge/License-GPL--2.0-lightgrey.svg)](LICENSE)
[![Latest Release](https://img.shields.io/github/v/release/akbar-npj/msm8916-openwrt?label=Release&color=2ea44f)](https://github.com/akbar-npj/msm8916-openwrt/releases/latest)

<p align="center">
  <a href="https://github.com/akbar-npj/msm8916-openwrt/releases/latest">
    <img src="Docs/assets/download-latest.webp" alt="Download latest OpenWrt release" height="64">
  </a><br>
  <sub>
    <a href="https://github.com/akbar-npj/msm8916-openwrt/releases">All releases</a> ·
    <a href="RELEASE_NOTES.md">Release notes</a> ·
    <a href="https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/sha256sums">SHA-256 checksums</a>
  </sub>
</p>

A production-ready, fully open-source OpenWrt port for Qualcomm Snapdragon 410 (MSM8916 / MSM8939) based 4G LTE USB modems, dongles, and pocket routers.

Features a modern **Linux 6.12 mainline kernel**, **ModemManager 1.24**, **Qualcomm WCN36xx Wi-Fi with WPA3-SAE**, **Bluetooth (BlueZ 5.83 + SPP)**, **USB ConfigFS CDC NCM/ACM**, **mainline CPR CPU-rail scaling**, **true persistent eMMC EXT4 overlay storage**, and working **reboot-to-EDL and reboot-to-Fastboot recovery paths**.

## 🤖 AI-assisted development

Some code, tests, documentation, and automation changes in this project are
drafted with the help of AI tools when it is useful. AI is used only as an
assistant: every AI-assisted change is reviewed by a human, checked locally
with the relevant tests and build, and tested on real hardware where behavior
needs it before it is proposed or released.

The project's safeguards still apply:

- Changes reach `main` only through reviewed pull requests with passing CI.
- No PR is opened until the change has been tested locally and is stable
  enough.
- Releases are always built and validated first as **TEST prereleases**;
  production promotion happens only after validation and explicit approval.
- AI tools are not given private signing keys, device credentials, or
  personal/account secrets.
- The maintainer remains responsible for every merged change and published
  release.

> 📚 **Docs:** [Wiki](https://github.com/akbar-npj/msm8916-openwrt/wiki) · [Build & Flashing Reference](https://github.com/akbar-npj/msm8916-openwrt/wiki/Build-and-Flashing-Reference) · [Architecture](Docs/ARCHITECTURE.md) · [Upstreaming Strategy](Docs/OPENWRT_UPSTREAMING_STRATEGY.md) · [BBR](Docs/BBR_TCP_CONGESTION_CONTROL.md) · [Stock Android Debug Toolkit](Docs/STOCK_ANDROID_SSH_AND_DEBUG_TOOLKIT_GUIDE.md) · [CI/CD Pipelines](Docs/Github%20Actions/README.md) · [LED Setup](Docs/LED_SETUP.md) · [LED hotfix for r8](Docs/LED_HOTFIX.md) · [Printing &amp; scanning](Docs/Printing.md) · [Releasing Firmware](Docs/RELEASING_FIRMWARE.md) · [Releases & Hotfixes](https://github.com/akbar-npj/msm8916-openwrt/wiki/How-Releases-and-Hotfixes-Work) · [Release notes](RELEASE_NOTES.md)

---

## ⬇️ Download Firmware

**Latest production release:** [**OpenWrt 25.12.7-r4**](https://github.com/akbar-npj/msm8916-openwrt/releases/latest) · [All releases](https://github.com/akbar-npj/msm8916-openwrt/releases) · [Release notes](RELEASE_NOTES.md) · [SHA-256 checksums](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/sha256sums)

Every download link below resolves to the **latest release**, so you do not
need to scroll through the release page's asset list. Download the **fresh
install** set for a first-time flash, or the **OpenWrt upgrade** image for
`sysupgrade` / LuCI. The fresh install set is board specific: `mf800b`, `jz02`
and `jz08c-v50` have a recovery partition but no frozen `recovery-<board>.img`
yet; `mf800b-lcd`'s verified recovery image is attached.

> **EDL stop for `mf800b` and `mf800b-lcd`:** host writes require
> `edl getstorageinfo` to report a matching `board:` line. The current EDL
> loader does not supply that line, so `flash.sh --mode migrate`, `update`,
> `bootloader` and `repartition` stop before any write. Read-only
> `--mode backup` and normal `sysupgrade` on an existing OpenWrt install remain
> available. The fresh-install links below for these two boards are not usable
> until that check is available.

For `jz02` and `jz08c-v50`, stock migration still works with
`flash.sh --allow-missing-recovery`, which leaves the recovery partition
without a rescue system until a verified image is flashed later; without that
flag the flasher refuses rather than substituting another board's image. See the
[MF800B-LCD owner guide](Docs/Boards/MF800B_LCD.md#identify-your-board-and-download-the-right-file)
and the [r1 → r2 migration guide](Docs/MIGRATION_25.12.7-r1_TO_25.12.7-r2.md).
On the current release, *System → Firmware Upgrade* or
`firmware-upgrade upgrade` can also do the update on-device — see
[Upgrading from the device](#upgrading-from-the-device).

| Board target | Device | Fresh install (stock / EDL) | OpenWrt upgrade |
| :--- | :--- | :--- | :--- |
| `hmuf02v5` | HMUF02-V5 | [firmware.zip](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-hmuf02v5-firmware.zip) · [flash.sh](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-hmuf02v5-flash.sh) | [sysupgrade.bin](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-hmuf02v5-squashfs-sysupgrade.bin) |
| `jz0145` | JZ0145 V33 | [firmware.zip](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-jz0145-firmware.zip) · [flash.sh](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-jz0145-flash.sh) | [sysupgrade.bin](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-jz0145-squashfs-sysupgrade.bin) |
| `jz02` | JZ02 Battery MiFi | [firmware.zip](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-jz02-firmware.zip) · [flash.sh](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-jz02-flash.sh) | [sysupgrade.bin](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-jz02-squashfs-sysupgrade.bin) |
| `jz08c-v50` | JZ08C V50 | [firmware.zip](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-jz08c-v50-firmware.zip) · [flash.sh](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-jz08c-v50-flash.sh) | [sysupgrade.bin](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-jz08c-v50-squashfs-sysupgrade.bin) |
| `mf601stc-v02` | MF601STC_V02 | [firmware.zip](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-mf601stc-v02-firmware.zip) · [flash.sh](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-mf601stc-v02-flash.sh) | [sysupgrade.bin](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-mf601stc-v02-squashfs-sysupgrade.bin) |
| `mf800b` | Generic MF800B | [firmware.zip](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-mf800b-firmware.zip) · [flash.sh](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-mf800b-flash.sh) | [sysupgrade.bin](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-mf800b-squashfs-sysupgrade.bin) |
| `mf800b-lcd` | [MF800B-LCD](Docs/Boards/MF800B_LCD.md) | [stock migration procedure](Docs/Boards/MF800B_LCD.md#identify-your-board-and-download-the-right-file) (`recovery-mf800b-lcd.img` is attached) | [sysupgrade.bin](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-mf800b-lcd-squashfs-sysupgrade.bin) |
| `mifib-v12` | HM-MIFIB-V12 | [firmware.zip](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-mifib-v12-firmware.zip) · [flash.sh](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-mifib-v12-flash.sh) | [sysupgrade.bin](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-mifib-v12-squashfs-sysupgrade.bin) |
| `mifid` | HM-MIFIB-V18 | [firmware.zip](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-mifid-firmware.zip) · [flash.sh](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-mifid-flash.sh) | [sysupgrade.bin](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-mifid-squashfs-sysupgrade.bin) |
| `uf02` | UF02 / UF2 | [firmware.zip](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-uf02-firmware.zip) · [flash.sh](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-uf02-flash.sh) | [sysupgrade.bin](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-uf02-squashfs-sysupgrade.bin) |
| `uf896` | UF896 v1.1 | [firmware.zip](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-uf896-firmware.zip) · [flash.sh](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-uf896-flash.sh) | [sysupgrade.bin](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-uf896-squashfs-sysupgrade.bin) |
| `ufi001b` | Generic UFI001B | [firmware.zip](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-ufi001b-firmware.zip) · [flash.sh](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-ufi001b-flash.sh) | [sysupgrade.bin](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-ufi001b-squashfs-sysupgrade.bin) |
| `ufi001c` | Generic UFI001C | [firmware.zip](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-ufi001c-firmware.zip) · [flash.sh](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-ufi001c-flash.sh) | [sysupgrade.bin](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-ufi001c-squashfs-sysupgrade.bin) |
| `ufi003` | UFI003 MB V02 | [firmware.zip](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-ufi003-mb-v02-firmware.zip) · [flash.sh](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-ufi003-mb-v02-flash.sh) | [sysupgrade.bin](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-generic-ufi003-mb-v02-squashfs-sysupgrade.bin) |
| `uz801` | YiMing UZ801 v3 | [firmware.zip](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-yiming-uz801v3-firmware.zip) · [flash.sh](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-yiming-uz801v3-flash.sh) | [sysupgrade.bin](https://github.com/akbar-npj/msm8916-openwrt/releases/latest/download/msm8916-openwrt-msm89xx-msm8916-yiming-uz801v3-squashfs-sysupgrade.bin) |

> **Where host EDL writes are available:** `flash.sh --mode migrate` preserves
> the unit's own stock `sbl1`/`rpm` and restores the radio partitions; see the
> bootloader policy below and
> [`Docs/MIGRATION_25.12.7-r1_TO_25.12.7-r2.md`](Docs/MIGRATION_25.12.7-r1_TO_25.12.7-r2.md).

---

## 🆕 Release Highlights

Recent additions on top of the base port:

* **⬆️ In-device firmware upgrade**: the device checks the published `firmware.json`, downloads the image for **its own board**, verifies the SHA-256 and flashes it from **System → Firmware Upgrade** in LuCI or `firmware-upgrade` on the console. No `scp`, no manual download; settings are kept by default (untick **Keep settings** for `sysupgrade -n`), and a `min_version` floor refuses a jump the device could not apply. **The client ships in the current release, so a fresh flash updates itself from then on.**
* **📦 Custom packages that update without a reflash** — the LED monitors, station-mode helpers, watchdog and upgrade pages live in `packages/` rather than `base-files`, so a fix reaches devices as a **signed package hotfix** (`apk update && apk upgrade <name>`) instead of a 35 MB flash. CI rebuilds the one package against the released toolchain and kernel, splices it into the live feed and re-signs the index; `luci-app-update-notify` shows "N package updates are available" on the dashboard.
* **📲 Physical SIM hot-swap** — pull the card and insert another: `sim-hotplug` detects the swap, re-announces the card to the baseband, re-reads it through ModemManager and restores data in **~15 s**, with **no reboot** (even a different carrier).
* **🆘 Rescue image in the recovery partition** — the shipped frozen recovery images (`hmuf02v5`, `mifib-v12`, `jz0145`, `mifid`, `mf601stc-v02` and `mf800b-lcd`) boot the **production kernel** and bring up USB **and** a Wi-Fi AP (`OpenWrt-Recovery`, 802.11n + WMM) with a web UI to reflash the rootfs, write a single partition, **reset to defaults** (erase the overlay without flashing any firmware), reboot to EDL or reboot to fastboot. Its DHCP lease is address-only, so joining it never hijacks the client's internet. See [`Docs/RECOVERY/`](Docs/RECOVERY/) and the frozen-image table in [`msm89xx/recovery/README.md`](msm89xx/recovery/README.md#shipped-frozen-images).
* **🛟 Failsafe mode** — a single tap of the **Restart button** during the first 7 s of boot drops a headless dongle into a rescue shell over USB (`192.168.10.1` or `/dev/ttyACM0`); a **5-second hold** performs a factory reset. The failsafe DHCP lease carries no router and no DNS, so plugging the dongle in does not replace the host's default route.
* **🔵 Bluetooth** — the WCNSS BT core (SMD) with BlueZ 5.83, an SSP pairing-repair guard, and a Bluetooth **Serial Port Profile** server/client (a serial console or TCP bridge over Bluetooth).
* **🔐 WPA3-SAE Wi-Fi** — PMF/SAE support in the wcn36xx driver, plus **multi-SSID** (two APs on the one radio) and **concurrent AP+STA** (the radio keeps serving its AP while it joins another network as a client).
* **📶 Station Mode that behaves** — several saved upstream networks with automatic failover, a red **Wrong password** alert naming the SSID, a channel pin that stops `channel='auto'` from wedging the radio, a guard that makes a *Save & Apply* radio restart safe with the station up, and a dedicated **Network → Station Mode** LuCI app. See [the guide](Docs/WiFi/AP_STA_AND_LUCI_APP.md).
* **🌡️ Thermal & power** — the CPU rail is now managed by **mainline CPR** (matching Android's rail voltage), the top CPU OPP is capped at 800 MHz, the DDR clock runs at **400 MHz** (exact Android parity, patch 860 + `opp-peak-kBps` 3200000), and Wi-Fi + PMIC cooling maps are in the shared `msm8916-ufi.dtsi` so every board gets them.
* **🛡️ Modem stability** — the A2 power rail is held on in the driver (`a2_pin=1`), the modem NV `HiMI_OK` marker is rewritten after every boot, the passive bearer watchdog escalates confirmed stalls through a bounded recovery ladder (zombie/bearer re-drive and async SSR), also detects an IPv6-alive/carrier-IPv4-black-holed bearer and recovers it with a bounded async SSR (or opt-in CLAT where NAT64 exists), and a failed `--simple-connect` no longer latches the interface dead (the proto reports `MM_CONNECT_FAILED` so netifd retries with `autostart` intact).
* **🔑 Signed package feed with self-heal** — the OTA `apk` feed is signed with a pinned key, and every device re-syncs that key from a stable URL at boot, **on any interface coming up**, before an apk commit and from an `apk()` shell wrapper — best-effort, so it never blocks or fails the package command.
* **🔐 HTTPS on by default** — every board ships `px5g-mbedtls` and generates a per-device self-signed certificate on first boot, so LuCI answers on `https://192.168.8.1` as well as HTTP. **Reboot to EDL**, **Reboot to Recovery** and **Reboot to Fastboot** are now in the System menu. See [`Docs/HTTPS.md`](Docs/HTTPS.md).
* **🎨 Feelgood theme** — the vendored **Feelgood** theme is the default UI, with a fixed horizontal-nav drawer (no more frozen page scroll) and a login page whose icon no longer covers the form.
* **📡 Carrier auto-provisioning** — automatic SIM/carrier MBN deployment with the QMI time daemon anchoring the modem clock before LTE attach.
* **🔋 Battery, power button and LEDs** — seven boards (`mifib-v12`, `mf800b`, `mf800b-lcd`, `mifid`, `jz02`, `jz08c-v50`, `mf601stc-v02`) report real capacity and charge status, with an 85 % charge limit and a `luci-app-battery` page (battery temperature too where a thermistor is wired); on the PMIC-power-key boards (`mifib-v12`, `mf800b`, `jz02`, `mf800b-lcd`, `mf601stc-v02`), `pwrkey-monitor` also gives double-press reboot and long-press power-off.
* **🚦 BBR TCP congestion control is the default** — the image no longer uses CUBIC. BBR is model-based (it measures the bearer's bandwidth and RTT) instead of loss-based, so it does not mistake LTE radio loss for congestion and does not fill the base station's buffer. Result: **latency stays near idle under a full-speed download** instead of climbing to hundreds of milliseconds. See [BBR](Docs/BBR_TCP_CONGESTION_CONTROL.md).

---

## 🚀 Key Features

* **⚡ Plug-and-Play USB Networking**: High-speed **CDC NCM Ethernet** automatically bound to `br-lan` at `192.168.8.1/24` with a built-in DHCP server (avoids `192.168.1.x` subnet collisions with upstream home routers).
* **📟 Built-in USB Serial Console**: Instant root shell on `/dev/ttyACM0` (115200 baud) over USB via CDC ACM for zero-setup terminal access, debugging, and recovery.
* **📶 First-Boot Wi-Fi Auto-Start**: Automatically extracts Qualcomm WCNSS blobs, starts the remoteproc in-place, binds the physical radio path, and broadcasts an open `OpenWrt` 2.4 GHz AP (Channel 1, 2.412 GHz) on clean first boot.
* **🔐 WPA3-SAE and Multi-SSID**: The wcn36xx driver advertises WPA3-SAE (PMF/IGTK), aggregates protected traffic at MCS 7 like WPA2, and the radio can host **two AP interfaces** at once.
* **🔵 Bluetooth + Serial Port Profile**: WCNSS Bluetooth over SMD with BlueZ 5.83, an SSP pairing-repair guard, and an SPP server/client for a Bluetooth serial console or TCP bridge. Bluetooth is not usable on UZ801 v3 because that board has no Bluetooth antenna. See [Bluetooth](#-bluetooth).
* **🌡️ Thermal & Power Management**: Mainline **CPR** CPU-rail scaling (Android-parity voltage), an 800 MHz CPU OPP cap, and Wi-Fi/PMIC thermal mitigation on the HMUF02-V5. See [Thermal & Power Management](#-thermal--power-management).
* **🛡️ Modem Stability Guard**: The A2 power rail is pinned on (`a2_pin=1`), the modem's `HiMI_OK` NV marker is rewritten after every modem boot, and `modem-bearer-watchdog` detects stalls and runs a bounded recovery ladder (stuck-bearer re-drive, zombie recovery, async SSR). See [Modem Stability](#-modem-stability).
* **🌐 4G LTE Cellular Data & Carrier Auto-Provisioning**: Native **ModemManager** integration with automatic SIM carrier detection (`qcom-carrier-autocfg`), dynamic APN and Qualcomm Carrier MBN deployment, safe empty PLMN home operator attachment, and continuous self-healing daemon monitoring (`modem-led-monitor`).
* **🚦 BBR TCP Congestion Control**: `tcp_bbr` is preinstalled, autoloaded and selected at boot via `/etc/sysctl.d/10-bbr.conf`. On an LTE bearer this keeps RTT flat under load (no bufferbloat), survives radio loss without collapsing the window, and paces the sender to suit the modem's grant-based uplink. See [BBR Congestion Control](Docs/BBR_TCP_CONGESTION_CONTROL.md).
* **💾 Permanent eMMC Storage**: Automated `/dev/mmcblk0p15` (`rootfs_data`) EXT4 formatting and mounting, with preinit filesystem checking and automatic safe repair using `e2fsck -p`, providing persistent overlay storage without unnecessarily formatting an existing filesystem.
* **💡 Intuitive Hardware Status LEDs**:

  * 🟢 **Green LED** (`green:wlan`): Wi-Fi AP state and wireless client transmission. Solid = AP ready, 250 ms blink = a client joined, **100 ms blink = AP + station (repeater) both active**.
  * 🔵 **Blue LED** (`blue:wan`): 4G LTE registration, data bearer, and internet activity.
  * 🔴 **Red LED** (`red:power`): Modem processor and subsystem health indicator. It also **fast-blinks for the first 7 s of every boot** — the failsafe window, i.e. "a single tap now enters rescue mode".
  * ⚫ **No SIM** = both modem LEDs (red and blue) are **off**: the modem cannot register, so there is nothing to report.
  * The boot blink is **batteryless boards only** — the battery boards blink their own battery lamp at boot. No-SIM and AP+STA apply everywhere.
  * 🔋 **Battery boards** (`mifib-v12`, `mf800b`, `mf800b-lcd`, `mifid`, `jz02`, `jz08c-v50`, `mf601stc-v02`) get three pairs instead: `wan`, `wlan` and `bat`/`charging`. The third pair reports **charging and faults only** — green slow-blink = charging, green solid = complete, red fast-blink = gauge fault, off = discharging normally. Capacity lives in LuCI, not on a lamp.
* **⬆️ Self-Updating Firmware**: The device reads the published `firmware.json`, downloads the image for its board, verifies the SHA-256 and hands it to `sysupgrade`, from **System → Firmware Upgrade** or `firmware-upgrade check|download|apply|upgrade`. The configuration is kept unless you ask for a clean install (`--no-keep`). See [Upgrading from the device](#upgrading-from-the-device).
* **🔄 Bulletproof Sysupgrade**: Graceful pre-upgrade service teardown (`platform_pre_upgrade`) eliminates kernel linked-list panics during LuCI web and CLI firmware upgrades, backed by step-by-step diagnostic logging to stdout and `/dev/kmsg`.
* **🆘 Failsafe Mode & Factory Reset**: A single Restart-button tap during the first 7 s of boot starts OpenWrt's pre-init rescue shell over a self-contained USB gadget (NCM + ACM) at `192.168.10.1` (or `/dev/ttyACM0`), so a broken config is recoverable on a screen-less dongle without opening it; a **5-second hold** wipes the overlay. See [Recovery and Reboot Modes](#-recovery-and-reboot-modes).
* **🔑 Signed OTA Package Feed**: Pre-compiled `kmod-*` and application packages served over GitHub Pages, signed with a pinned key and self-healing on-device. This project's own tools ship here too, so a fix is an `apk upgrade` rather than a reflash. See [Package Repository](#-official-package--kernel-driver-repository).
* **🚑 Reboot to Qualcomm EDL**: `reboot-edl` cleanly triggers Qualcomm Emergency Download (EDL / USB `05c6:9008`) mode without requiring hardware test-point access.
* **⚙️ Reboot to Bootloader/Fastboot**: `reboot-bootloader` switches the device into Qualcomm Fastboot mode for bootloader-level recovery and flashing.
* **🔧 Recovery Without Physical Access**: EDL and Fastboot reboot targets provide software-triggered recovery paths directly from a running OpenWrt system.

---

## 📟 Supported Devices

| Board Target  | Profile Name      | Device Model               | SoC     | RAM    | Storage   | LED mapping             |
| :------------ | :---------------- | :------------------------- | :------ | :----- | :-------- | :---------------------- |
| **`mf800b-lcd`** | `generic-mf800b-lcd` | MF800B-LCD 4G MiFi | MSM8916 | 512 MB | 4 GB eMMC | None (no LEDs); 128x128 ST7735S SPI5 LCD |
| **`mifid`** | `generic-mifid` | HM-MIFIB-V18 | MSM8916 | 512 MB | 4 GB eMMC | None (no LEDs); 128x128 ST7735S SPI LCD |
| **`jz08c-v50`** | `generic-jz08c-v50` | JZ08C V50 | MSM8916 | 512 MB | 4 GB eMMC | None (no LEDs); 128x128 ST7735S SPI4 LCD |
| **`hmuf02v5`**   | `generic-hmuf02v5`   | HMUF02-V5 (was HMU05) (250605 V0S) | MSM8916 | 512 MB | 4 GB eMMC | Green / Blue / Red      |
| **`ufi001b`** | `generic-ufi001b` | Generic UFI001B 4G Stick   | MSM8916 | 512 MB | 4 GB eMMC | Green / Blue / Red      |
| **`ufi001c`** | `generic-ufi001c` | Generic UFI001C 4G Stick   | MSM8916 | 512 MB | 4 GB eMMC | Green / Blue / Red      |
| **`ufi003`**  | `generic-ufi003-mb-v02` | UFI003 MB V02 (also sold as QRZL903-01) | MSM8916 | 512 MB | 4 GB eMMC | Green / Blue / Red      |
| **`uz801`**   | `yiming-uz801v3`  | YiMing UZ801 v3 Dongle     | MSM8916 | 512 MB | 4 GB eMMC | Green / Blue / Red      |
| **`uf02`**    | `generic-uf02`    | Generic UF02 / UF2 Stick   | MSM8916 | 512 MB | 4 GB eMMC | Green / Blue / Red      |
| **`mf800b`**  | `generic-mf800b`  | Generic MF800B 4G MiFi     | MSM8916 | 512 MB | 4 GB eMMC | Bi-colour WLAN/WAN      |
| **`mifib-v12`** | `generic-mifib-v12` | HM-MIFIB-V12 4G LTE Dongle | MSM8916 | 512 MB | 4 GB eMMC | Bi-colour WLAN/WAN, 4-bar battery, SIM hot-swap |
| **`mf601stc-v02`** | `generic-mf601stc-v02` | MF601STC_V02 | MSM8916 | 512 MB | 4 GB eMMC | None (no LEDs); 128x128 ST7735S SPI LCD |
| **`uf896`**     | `generic-uf896`     | UF896 (v1.1) 4G LTE Router  | MSM8916 | 512 MB | 4 GB eMMC | Tri-colour + charger/network/wifi/data LEDs |
| **`jz02`**      | `generic-jz02`      | JZ02 Battery MiFi (3 SIM switch lines) | MSM8916 | 512 MB | 4 GB eMMC | Network tri-colour + Wi-Fi red + battery red/green |
| **`jz0145`**    | `generic-jz0145`    | JZ0145 V33 Stick | MSM8916 | 512 MB | 4 GB eMMC | Green / Blue / Red |

> **Bootloader policy (every board).** `flash.sh --mode migrate` preserves the
> unit's own stock `sbl1` and `rpm` on all boards — never write DragonBoard
> bootloader images onto a unit. `firmware.zip` carries only `aboot`, `hyp` and
> `tz`; the flasher restores the stock `sbl1`/`rpm` and backs up/restores the
> radio partitions. Keep EDL/radio backups and the board's verified
> `recovery-<board>.img` (where one exists) available. See
> [`Docs/Boards/MF601STC_V02.md`](Docs/Boards/MF601STC_V02.md) for the MF601
> board-specific status and recovery asset, and
> [`Docs/MIGRATION_25.12.7-r1_TO_25.12.7-r2.md`](Docs/MIGRATION_25.12.7-r1_TO_25.12.7-r2.md)
> for the full migration policy.

### Per-board feature matrix

| Board     | Failsafe mode | Bluetooth | WPA3-SAE / Multi-SSID | CPU CPR + 800 MHz cap | Wi-Fi/PMIC cooling maps | `a2_pin` modem hold | `qcom-time-daemon` |
| :-------- | :-----------: | :-------: | :-------------------: | :-------------------: | :---------------------: | :-----------------: | :----------------: |
| `hmuf02v5`   |      ✅       |    ✅     |          ✅           |          ✅           |           ✅            |         ✅          |         ✅         |
| `ufi001b` |      ✅       |    ✅     |          ✅           |          ✅           |           ✅            |         ✅           |         —          |
| `ufi001c` |      ✅       |    ✅     |          ✅           |          ✅           |           ✅            |         ✅           |         —          |
| `ufi003`  |      ✅       |    ✅     |          ✅           |          ✅           |           ✅            |         ✅          |         —          |
| `uz801`   |      ✅       |    ❌     |          ✅           |          ✅           |           ✅            |         ✅          |         —          |
| `uf02`    |      ✅       |    ✅     |          ✅           |          ✅           |           ✅            |         ✅          |         —          |
| `mf800b`  |      ✅       |    ✅     |          ✅           |          ✅           |           ✅            |         —           |         —          |
| `mifib-v12` |    ✅       |    ✅     |          ✅           |          ✅           |           ✅            |         ✅          |         —          |
| `uf896` |    ✅       |    ✅     |          ✅           |          ✅           |           ✅            |         ✅          |         —          |
| `jz02` |    —       |    ✅     |          ✅           |          ✅           |           ✅            |         ✅          |         —          |
| `jz0145` |    ✅    |    ✅    |          ✅           |          ✅           |           ✅            |         ✅          |         —          |
| `mf800b-lcd` |    ✅    |    ✅    |          ✅           |          ✅           |           ✅            |         ✅          |         —          |
| `mf601stc-v02` | ✅ |    ✅     |          ✅           |          ✅           |           ✅            |         ✅          |         —          |
| `jz08c-v50` |    ✅    |    ✅     |          ✅           |          ✅           |           ✅            |         ✅          |         —          |
| `mifid`     |    ✅    |    ✅     |          ✅           |          ✅           |           ✅            |         ✅          |         —          |

* UZ801 v3 has no Bluetooth antenna; its image includes the software, but Bluetooth is unavailable on that board.
* **Concurrent AP+STA** (Station Mode) is available on **every board** — the service, the mac80211 patches and `luci-app-wifi-sta` are all target-wide; see [the guide](Docs/WiFi/AP_STA_AND_LUCI_APP.md).

### Per-board hardware features

| Board     | Battery + charge limit | Power button | Recovery partition | SIM hot-swap |
| :-------- | :--------------------: | :----------: | :----------------: | :----------: |
| `hmuf02v5`   |           —            |      —       |         ✅         |      ✅      |
| `jz08c-v50`  |           ✅           |      —       |         ✅         |      ✅      |
| `mifid`      |           ✅           |      —       |         ✅         |      ✅      |
| `ufi001b` |           —            |      —       |         —          |      —       |
| `ufi001c` |           —            |      —       |         —          |      —       |
| `ufi003`  |           —            |      —       |         —          |      —       |
| `uz801`   |           —            |      —       |         —          |      —       |
| `uf02`    |           —            |      —       |         —          |      —       |
| `mf800b`  |           ✅           |      ✅      |         ✅         |      —       |
| `mifib-v12` |         ✅           |      ✅      |         ✅         |      ✅      |
| `uf896` |         —           |      —      |         —         |      —      |
| `jz02` |         ✅           |      ✅      |         ✅         |      —      |
| `jz0145` |       —            |      —       |         ✅         |      —      |
| `mf800b-lcd` |           ✅           |      ✅      |         ✅         |      —      |
| `mf601stc-v02` |      ✅           |      ✅      |         ✅         |      —      |

* **Recovery partition** — the 17-partition layout (`misc` + `recovery`).  A `—` means the board keeps the 15-partition layout; see [`Docs/RECOVERY/`](Docs/RECOVERY/).
* **3-SIM selection** — the JZ02 has three SIM switch lines (GPIO 1 / 22 / 23) but only the external slot (3) is accessible on the tested unit; the `sim-select` init script picks the slot from `uci sim.slot` (default 3). It is not automatic hot-swap.
* **Power button** — mifib-v12, mf800b, mf800b-lcd, jz02 and mf601stc-v02 have a PMIC power key; see [`Docs/POWER_BUTTON.md`](Docs/POWER_BUTTON.md).
* **SIM hot-swap** — the `sim-hotplug` service ships in the shared rootfs and gates itself on the board profile/feature. `hmuf02v5` is verified end-to-end; `mifib-v12`, `mifid` and `jz08c-v50` define the DTS `sim_hotplug` line but still need hardware verification. A `—` means the board has no `sim_hotplug` line — see [`Docs/SIM_HOT_SWAP.md`](Docs/SIM_HOT_SWAP.md).

> The Wi-Fi/PMIC cooling maps are in the **shared `msm8916-ufi.dtsi`** (patch 861), which every board in the target includes, so all boards get them. The `a2_pin` modem-rail hold (`qcom,a2-pin` on `&bam_dmux`) is enabled on **every board except MF800B**: HMUF02-V5, UZ801, UF02, HM-MIFIB-V12, JZ02, UFI003, UFI001B, UFI001C, MIFID, MF800B-LCD, UF896, JZ0145, JZ08C-V50 and MF601STC_V02. The first four carry the same HiMI baseband family (`HIMI_U01_MODEM_V1.0`) exposed to the `a2_power.c:1189` quiesce wedge; the JZ02 (`M8936FAAAANUZM`) hit the same SSR loop (`modem pc-ack timeout during resume`); UFI003, UFI001B (patch 806), UFI001C (patch 899) and MF601STC_V02 (patch 889) set it on their board DTS; and the remaining board DTSes (patch 851/853/867/868/872/877/882/883) follow the same driver-managed hold. Everything else applies to every board. Failsafe mode is enabled on **every board except the JZ02**, whose reset pinhole is not software-visible (hardware test: no GPIO, PMIC-GPIO or power-key event), so it has no button-triggered rescue mode; failsafe has been **live-verified on the HMUF02-V5 and JZ0145**.

### 🛠️ Adding a new board

Want to port a new MSM8916 device? See **[`Docs/ADDING_A_DEVICE_BOARD.md`](Docs/ADDING_A_DEVICE_BOARD.md)** — the r2 manifest workflow (DTS patch + `msm89xx/boards/<alias>.json` + regenerated runtime profile/device block + `diffconfigs/`, unified extlinux/lk2nd, shared-rootfs runtime gates, `./build.sh guard && ./build.sh build-all`, flash/verify and hardware signoff). The **legacy r1 manual `Device/<profile>` workflow** is preserved as an appendix for maintaining the `v25.12.7-r1` tag.

---

## 🔄 Recovery and Reboot Modes

OpenWrt provides both an in-band rescue shell (**failsafe mode**) and
software-triggered reboot paths for Qualcomm recovery modes.

On the nine boards with the 17-partition layout (**hmuf02v5**, **jz02**,
**jz0145**, **jz08c-v50**, **mf800b**, **mf800b-lcd**, **mifib-v12**, **mifid**,
**mf601stc-v02**) there is also a real **recovery partition**: run
`reboot-recovery`, use **System → Reboot to Recovery** in LuCI, or let the
bootloader fall back to recovery after three failed boots (every board with a
recovery partition uses recovery failover; the five boards without a recovery
partition use fastboot). Recovery images can reboot
back to fastboot through their web UI **Reboot to Fastboot** button or
`/sbin/reboot-bootloader`; `/sbin/reboot-edl` enters EDL, and the web UI can
also reboot to normal OpenWrt. The physical recovery key is board-specific.
See **[`Docs/RECOVERY/`](Docs/RECOVERY/)** for the layout, the key per board and
the failover counter.

### Failsafe mode (recover a broken config)

These dongles have no Ethernet and no serial header, so failsafe mode brings up
its own USB gadget. To enter it:

1. Power on (or reboot) the dongle.
2. **Press the Restart button once within the first 7 seconds.** A single tap is
   enough — no hold needed. The **red LED fast-blinks (100 ms) for exactly those
   7 s**, so you can see the window without a console. Once failsafe is active
   the LED switches to a faster **40 ms blink** (~12 Hz; red where the board has
   one, else green, else any) — so "press now" and "you are in" look different.
3. Reach the device at **`192.168.10.1`** (USB NIC) or **`/dev/ttyACM0`**
   (USB serial, 115200):

   ```bash
   ssh root@192.168.10.1
   screen /dev/ttyACM0 115200
   ```

Inside, run `mount_root` to mount the overlay, repair `/etc/config/*`, or
`firstboot && reboot` to reset to defaults. Full guide:
[`Docs/Failsafe/`](Docs/Failsafe/README.md).

> A **5-second hold** of the Restart button on a *running* system performs a
> **factory reset + reboot**; a short press is ignored.

### Reboot to EDL

From an SSH shell or USB serial console:

```bash
reboot-edl
```

The device reboots directly into **Qualcomm Emergency Download (EDL) mode**.

On the host, verify that the Qualcomm EDL USB device is detected:

```bash
lsusb | grep 05c6:9008
```

Expected USB identification:

```text
05c6:9008 Qualcomm HS-USB QDLoader 9008
```

This allows the device to be recovered or reflashed using Qualcomm EDL tools such as `edl` or `qdl`.

### Reboot to Fastboot

From OpenWrt:

```bash
reboot-bootloader
```

The device reboots into **Fastboot mode**, allowing bootloader-level operations from the host.

Verify the device from the host with:

```bash
fastboot devices
```

### Android/ADB EDL

Where ADB is available, the standard Android command can also be used:

```bash
adb reboot edl
```

The OpenWrt-specific `reboot-edl` command is useful when the device is already running OpenWrt and ADB is not present.

---

## ⚡ Flashing Firmware to Device

### 1. Putting the Device into Qualcomm EDL Mode (`05c6:9008`)

Put the USB modem into **Qualcomm Emergency Download (EDL) Mode** using any of the following methods:
* Short the hardware **EDL test points** while plugging the stick into a USB port.
* From Android shell (where ADB is available): `adb reboot edl`
* From OpenWrt shell: `reboot-edl`
* From LuCI: **System → Reboot to EDL** (installed by the `reboot-edl` package). The same menu offers **System → Reboot to Fastboot**, and on boards with a recovery partition (`hmuf02v5` / `jz02` / `jz0145` / `jz08c-v50` / `mf800b` / `mf800b-lcd` / `mifib-v12` / `mifid` / `mf601stc-v02`) also **System → Reboot to Recovery**.

Verify that the host detects the device in Qualcomm EDL mode:

```bash
lsusb | grep 05c6:9008
# Expected: 05c6:9008 Qualcomm HS-USB QDLoader 9008
```

---

### Scenario A: Migrating from Stock Android to OpenWrt (Mandatory First-Time Flash Script)

> [!CAUTION]
> **Do NOT directly flash individual boot and rootfs partitions when migrating from stock Android.**
> Stock Android devices have a completely different partition table (GPT) layout, different bootloader/firmware partitions, and critical radio/calibration data (`fsc`, `fsg`, `modemst1`, `modemst2`, `modem`, `persist`, `sec`) that must be preserved. Directly flashing OpenWrt partitions over stock Android will cause bootloops, soft bricks, or permanent loss of IMEI, MAC addresses, and RF calibration.

To migrate from stock Android to OpenWrt safely, you **MUST** use the automated flash script generated during compilation in `openwrt/bin/targets/msm89xx/msm8916/`:

```bash
cd openwrt/bin/targets/msm89xx/msm8916/
chmod +x msm8916-openwrt-msm89xx-msm8916-generic-<board>-flash.sh
./msm8916-openwrt-msm89xx-msm8916-generic-<board>-flash.sh
```

The script shows an interactive menu with **five** choices — **`1` Migrate** (stock Android → OpenWrt), **`2` Update** (existing OpenWrt → OpenWrt), **`3` Bootloader** (update `aboot`/`hyp`/`tz` and recovery), **`4` Repartition** (add the recovery partition) and **`5` Backup** (full-device EDL dump, recommended before anything else) — choose **`5`** first to make a backup, then **`1`** for a first-time migration:

```
=== OpenWrt MSM8916 EDL Flash Script ===

  1) Migrate from stock Android to OpenWrt
     (DESTRUCTIVE: repartitions the eMMC, flashes the bootloader, wipes Android)
  2) Update an existing OpenWrt install
     (flashes boot + rootfs only; partition table left untouched)
  3) Update the bootloader of an existing OpenWrt install
     (flashes aboot + hyp + tz and recovery; keeps sbl1/rpm, GPT,
      boot, rootfs, overlay and misc untouched)
  4) Repartition an existing OpenWrt install
     (rewrites the GPT, adds misc + recovery, wipes the overlay;
      boot + rootfs are kept)
  5) Back up the whole device (EDL dump - do this FIRST; named after the device)

Choice [1/2/3/4/5]:
```

*(For unattended use, `--mode migrate --yes` selects the same path; `./...flash.sh --help` lists all flags.)*

#### What the Script Automatically Handles:

* **Full-Device Dump (recommended first)**: `./...flash.sh --mode backup` reads the **whole device** over EDL — either as one raw image (`edl rf` → `./<device>-dump.bin`) or partition-wise (`edl rl` → `./<device>-dump/`, restore one partition with `edl w <part> <file>`). The dump is **named after the device**: the name comes from `--device-name`, a remembered `.flash-device-name`, or a prompt at backup time, so a dump from one unit is never mistaken for another's. Before any destructive mode the script checks for a dump **for this device** and, unless `--yes`, refuses to continue without one.
* **Safety Backup**: Backs up all critical device-unique radio/calibration partitions (`fsc`, `fsg`, `modemst1`, `modemst2`, `modem`, `persist`, `sec`) into a local `saved/` directory. Every read is validated; if any backup fails (error, or an empty/short file) the script **aborts before writing anything**, leaving the device untouched.
* **GPT Repartitioning**: Flashes the OpenWrt partition table (`*-squashfs-gpt_both0.bin`) via raw sector writes (`primary.bin`, `backup_entries.bin`, `backup_header.bin`) to repartition the eMMC safely. Units that shipped with the smaller 7,405,568-sector eMMC get the board's `*-squashfs-gpt-7405568.bin` table instead — the script reads the medium's real size first and never writes a table past its end.
* **Firmware Flashing**: Extracts `aboot.mbn`, `hyp.mbn` and `tz.mbn` from the board's `*-firmware.zip`. `firmware.zip` carries **neither** `sbl1` nor `rpm`: the script saves the unit's own stock `sbl1`/`rpm` before repartitioning (refusing a missing/invalid backup or known DragonBoard images) and writes them back afterwards.
* **OpenWrt Installation**: Flashes the OpenWrt extlinux boot image (`*-squashfs-boot.img`), the shared rootfs image (`*-shared-squashfs-system.img`, same package set for every board), and wipes `rootfs_data` (fast 2 MiB superblock wipe, reformatted on next boot).
* **Partition Restoration**: Restores all previously backed-up calibration and radio partitions back to the device.
* **Automatic Reboot**: Reboots the device straight into OpenWrt (`edl reset`).

---

### Scenario B: Updating or Re-Flashing an Existing OpenWrt Device

If your device is already running OpenWrt and has already been repartitioned to the OpenWrt GPT layout:

* **Recommended (Sysupgrade)**: Use the standard sysupgrade path to preserve configuration (see [Sysupgrade](#-sysupgrade)).
* **Clean Re-flash via EDL**: Use the **same `*-flash.sh`** (menu `2`, or `--mode update`) and choose **`2` (Update an existing OpenWrt install)**. It flashes only `boot` + `rootfs` and never touches the partition table, bootloader or radio/calibration partitions:

```bash
cd openwrt/bin/targets/msm89xx/msm8916/
./msm8916-openwrt-msm89xx-msm8916-generic-<board>-flash.sh
```

  Update mode first confirms the device has an OpenWrt GPT (`edl printgpt` lists `boot` + `rootfs`), then asks whether to **KEEP** or **ERASE** the config overlay:

```
Config overlay (rootfs_data):
  y) KEEP  - preserve /etc, packages and the dumped modem/Wi-Fi firmware
  n) ERASE - wipe the overlay for a factory-clean first boot
             (fast: 2 MiB superblock wipe, reformatted on boot;
              modem firmware is re-dumped automatically)
Keep configuration? [Y/n]:
```

  * **KEEP** (default) matches a normal `sysupgrade`.
  * **ERASE** gives a factory-clean first boot via a fast 2 MiB superblock wipe.

  *(Unattended: `--mode update --keep-config --yes` or `--mode update --erase-config --yes`.)*

* **Bootloader update via EDL**: Use `--mode bootloader` (menu `3`) to update unified lk2nd (`aboot`, `hyp`, `tz`) and the matching recovery image (when available) without touching `sbl1`/`rpm`, GPT, `boot`, `rootfs`, overlay or configuration:

```bash
./msm8916-openwrt-msm89xx-msm8916-generic-<board>-flash.sh --mode bootloader --board <board> --yes
```

* **Manual EDL alternative** (equivalent to update mode with KEEP):

```bash
# Flash kernel boot and shared rootfs partitions
edl w boot openwrt/bin/targets/msm89xx/msm8916/msm8916-openwrt-msm89xx-msm8916-generic-<board>-squashfs-boot.img
edl w rootfs openwrt/bin/targets/msm89xx/msm8916/msm8916-openwrt-msm89xx-msm8916-shared-squashfs-system.img

# Optional: wipe the persistent overlay superblock to start clean on next boot
# (reformatted automatically on boot). NOTE: `edl e` / `edl ep` do NOT work with
# this device's firehose loader (they silently no-op), so wipe with a raw write:
START=$(( $(edl printgpt | sed -n 's/^rootfs_data:.*Offset 0x\([0-9a-f]*\),.*/\1/p') / 512 ))
dd if=/dev/zero of=/tmp/zeros.bin bs=512 count=4096
edl ws "$START" /tmp/zeros.bin

# Reboot the device
edl reset
```

---

### Scenario C: Repartition an Existing OpenWrt Install (add the recovery partition)

If a device is already running OpenWrt but its image was built **without** the
recovery partition (the 15-partition layout) and you want the rescue partition
(see [the wiki *Recovery* page](https://github.com/akbar-npj/msm8916-openwrt/wiki/Recovery)),
this mode rewrites the GPT to add `misc` + `recovery` and flashes the rescue
image **without touching `boot`/`rootfs`**.

> **Only applies to boards whose image ships a `recovery` partition** —
> `hmuf02v5`, `jz02`, `jz0145`, `jz08c-v50`, `mf800b`, `mf800b-lcd`, `mifib-v12`,
> `mifid`, `mf601stc-v02`. On boards without `GPT_RECOVERY=1` the script
> refuses before writing anything.

It is menu `4` (`--mode repartition`): it rewrites the GPT, wipes the overlay
(fast 2 MiB superblock wipe), and flashes `recovery-<board>.img`. Because
`boot`/`rootfs` are kept, follow it with a normal update if you also want to
change the running firmware:

```bash
./msm8916-openwrt-msm89xx-msm8916-generic-<board>-flash.sh --mode repartition --yes
./msm8916-openwrt-msm89xx-msm8916-generic-<board>-flash.sh --mode update --keep-config --yes
```

If `recovery-<board>.img` is not available yet for a board with a recovery
partition, add `--allow-missing-recovery` to `migrate` or `repartition` to
create the partition without a rescue image; flash the verified image later
with `--mode bootloader` when it becomes available.

See the wiki for the full recovery layout, the per-board key, and the 3-strike
failover.

---

## 🔧 Fastboot Recovery

If the device is already running OpenWrt and supports the software Fastboot reboot:

```bash
reboot-bootloader
```

Then verify the device:

```bash
fastboot devices
```

Fastboot can be used for bootloader-level recovery operations where supported by the device's bootloader. On **MF601STC_V02's stock Android bootloader**, the legacy unlock command is available: `fastboot oem device-info` reports the state and `fastboot oem unlock` unlocks it (see [`Docs/Boards/MF601STC_V02.md`](Docs/Boards/MF601STC_V02.md#153-unlocking-the-stock-bootloader-with-fastboot)). OpenWrt ships lk2nd as `aboot`, and its EDL-based install does not require unlocking.

---

## 🔄 Sysupgrade

The OpenWrt sysupgrade path preserves the persistent `rootfs_data` overlay.

Before upgrading, the platform code performs the required service/subsystem teardown to avoid the previously observed reboot/kernel issues.

After flashing a new sysupgrade image, the persistent `/overlay` filesystem remains available:

```bash
mount | grep overlay
```

Expected:

```text
/dev/mmcblk0p15 on /overlay type ext4 (rw,noatime)
overlayfs:/overlay on / type overlay (...)
```

The preinit filesystem check verifies the EXT filesystem before `mount_root`:

```text
rootfs_data: ext filesystem detected
rootfs_data: running e2fsck -p
rootfs_data: filesystem errors repaired
mount_root: switching to ext4 overlay
```

An existing EXT filesystem is **not reformatted merely because it requires repair**. A new EXT4 filesystem is created only when no existing EXT filesystem is detected.

### Upgrading from the device

The device finds, verifies and installs new releases by itself. No `scp`, no manual download:

* **LuCI** — *System → Firmware Upgrade*. Shows the running version, the published version for this board, the image size and the release notes, then downloads, checks the SHA-256 and flashes. **Keep settings** is ticked by default; untick it for a clean install (`sysupgrade -n`).
* **CLI** — `firmware-upgrade check` (JSON availability), `download`, `apply [--no-keep]`, or `upgrade [--no-keep]` for all three.

The client reads `firmware.json`, the manifest the release pipeline publishes next to the images, and compares it with this device's `DISTRIB_RELEASE`. It honours a `min_version` floor, so a device that is too old to jump is told to flash once by hand rather than being handed an image it cannot apply.

> The engine is `msm89xx-firmware-upgrade`, the page is `luci-app-firmware-upgrade` (both in `DEFAULT_PACKAGES`, so every board has them). See [How Releases and Hotfixes Work](https://github.com/akbar-npj/msm8916-openwrt/wiki/How-Releases-and-Hotfixes-Work).

---

## 📶 Wi-Fi

The WCN36xx 2.4 GHz radio comes up automatically on first boot and broadcasts an **open** `OpenWrt` AP on channel 1. It is driven by the mainline `wcn36xx` driver plus a small set of mac80211 backport patches carried in this tree.

* **WPA3-SAE (Personal)** is supported. Configure it from LuCI (*Network → Wireless → Edit → Wireless Security*) or UCI; a WPA3 client will negotiate SAE + PMF, and WPA2 clients continue to work unchanged.
* **Multi-SSID** is supported: up to **two AP interfaces** on the same radio (for example a main SSID and a guest SSID).
* **Concurrent AP + STA** is supported: the radio keeps beaconing its AP **and** joins another network as a client. Configure it from **Network → Station Mode** (or `/etc/config/wifista`) — see [Concurrent AP+STA and the Station Mode LuCI app](Docs/WiFi/AP_STA_AND_LUCI_APP.md). The station is created by a service **after** the AP is up; it is deliberately *not* a `wifi-iface`, because netifd restarts the phy on every wireless change and a phy restart with a station interface configured crashes the WCNSS firmware.

> [!WARNING]
> **Do not disable U-APSD.** Leave `wireless.default_radio0.uapsd_advertisement_enabled` at `1`.
> With it off, an Android client falls back to legacy PS-Poll: the AP buffers frames until the DTIM
> and the client wakes in a narrow window, which pins the link at MCS0 and gives second-scale
> latency. The misleading part is that `tx retries`, `tx failed` and interface drops all stay at
> **zero** — nothing is being retried, the frames are simply waiting for the client's next wake
> window. Measured on one UFI003, same phone, same spot, same traffic: with `uapsd=0`, ping loss
> AP→phone 16–100 % and RTT 2.8–3.8 s at 6.5 Mbit/s MCS0; with `uapsd=1`, 0 % loss over 9/9 samples
> across 5 minutes, RTT 4–93 ms, 65–72 Mbit/s MCS7. A re-association clears the symptom, so it looks
> fixed for a few minutes and sends you looking at rate control, RF and the driver instead of the
> flag you changed.

> [!NOTE]
> Saving anything under *Network → Wireless* restarts the phy — the very thing that crashes the firmware. That is handled: netifd's wireless driver is wrapped by `wifi-sta-guard` (`openwrt-patches/811`), which stops the station before the phy is touched and restarts it afterwards, so **`wifi reload` and Save & Apply are safe with station mode up**. Only a radio reset that bypasses netifd (a raw `iw dev del`, `rmmod wcn36xx`, a driver rebind) still needs the manual sequence:
> ```sh
> /etc/init.d/wifi-sta-late stop; <the thing>; /etc/init.d/wifi-sta-late start
> ```

---

## 🔵 Bluetooth

The device's Bluetooth controller is the WCNSS core reached over the SMD transport (`kmod-btqcomsmd` + `kmod-btqca`), with **BlueZ 5.83** userspace (`bluetoothd`, `bluetoothctl`, `hcitool`, `btmgmt`, `rfcomm`, `sdptool`, `bt-agent`).

> **UZ801 v3 hardware limitation:** This board has no Bluetooth antenna. The Bluetooth software is present in its image, but Bluetooth cannot be used as a normal over-the-air feature on UZ801 v3.

Bring up the controller and pair from the console:

```bash
bluetoothctl
[bluetooth]# power on
[bluetooth]# scan on
[bluetooth]# pair <BD_ADDR>
```

### SSP pairing guard (`bt-ssp-guard`)

The controller's Secure Simple Pairing capability is gated by a single LMP-feature bit stored in Bluetooth NVM tag 6. If that bit is ever cleared, BR/EDR pairing falls back to legacy PIN pairing and fails. `bt-ssp-guard` checks the bit at boot and repairs it if needed:

```bash
bt-ssp-guard status    # report the feature bit / SSP mode
bt-ssp-guard repair    # check and repair; add --wait to poll for hci0 first
```

In the normal case it is a silent no-op — it exists as insurance against a cleared feature bit.

### Serial Port Profile (`bt-spp`)

`bt-spp` provides a Bluetooth **SPP** endpoint, so a paired phone or PC can reach the device as a serial port:

* A **server** (enabled at boot) listens on RFCOMM channel 1 and waits for an incoming connection.
* A **client** is run on demand against a peer address.

Both use a configurable **bridge** — either a login shell on a pty (a serial console over Bluetooth) or a local TCP socket:

```bash
uci show bt-spp           # current configuration
uci set bt-spp.server.bridge='tcp'
uci set bt-spp.server.tcp_port='5000'
uci commit bt-spp
/etc/init.d/bt-spp restart
```

> **Note:** `bluetoothd` runs with `--compat` so the local SDP Unix socket exists (required by `sdptool`/`rfcomm`). A `br-connection-profile-unavailable` error means the *profile* is missing, not that authentication failed.

---

## 🌡️ Thermal & Power Management

These devices run hot in a small enclosure, and the modem's behaviour is sensitive to the power rails. This port brings the CPU rail and thermal policy in line with stock Android.

* **CPU rail (mainline CPR)** — the CPU voltage is managed by mainline **CPR** (Core Power Reduction) rather than a fixed rail, matching Android's voltage for the silicon's fused speed bin. This lowers idle and mid-load CPU voltage versus a static setting.
* **CPU OPP cap** — the top 998.4 MHz operating point is removed, so the CPUs run at up to **800 MHz** (matching Android's cap on these parts).
* **Wi-Fi + PMIC thermal mitigation (all boards)** — the `wcn36xx` driver exposes a cooling device that throttles the Wi-Fi transmit path, and the PMIC's thermal zone is bound to the CPU cooling device. Trips are triggered from the CPU cluster sensor, mirroring Android's `thermal-engine` "wlan" action (shared `msm8916-ufi.dtsi`, patch 861).
* **Battery and charge limit (mifib-v12, mf800b, mf800b-lcd, mifid, jz02, jz08c-v50, mf601stc-v02)** — the PM8916 fuel gauge and charger are enabled (capacity, honest charge status; temperature where the PCB wires a thermistor, `mf800b-lcd` reports `-ENODATA`) and charging is capped at **85 %** (resume at 80 %) to spare the cell.  A LuCI page, a battery LED monitor and `battery-ctl` ship in `luci-app-battery`.  See **[`Docs/BATTERY.md`](Docs/BATTERY.md)**.
* **Power button (mifib-v12, mf800b, jz02, mf800b-lcd, mf601stc-v02)**: a long press powers off (or reboots cleanly while plugged in); `mf800b-lcd` restarts after a USB-powered poweroff, so unplug USB first if it must stay off. A double press reboots. See **[`Docs/POWER_BUTTON.md`](Docs/POWER_BUTTON.md)**.

```bash
# Inspect the thermal zones and their cooling devices
for z in /sys/class/thermal/thermal_zone*; do
    echo "$z: $(cat $z/type) = $(cat $z/temp)"
done
```

The full investigation — the OpenWrt-vs-Android comparison, the root-cause
analysis, and the CPR port — is in **[`Docs/Thermal/`](Docs/Thermal/README.md)**.

---

## 🛡️ Modem Stability

The Qualcomm baseband on these sticks can hit a **~900 s deadline** after a warm modem restart, and it can wedge when the A2 (AP↔modem) power handshake fails under a data bearer. This port ships several **AP-side** mitigations that run automatically — no user action is required:

| Component | What it does |
| :--- | :--- |
| **`a2_pin` (all boards except MF800B)** | Holds the A2 power rail **on** in the `qcom_bam_dmux` driver so the modem is not power-collapsed mid-handshake. Enabled via `qcom,a2-pin` in each board DTS (UFI001B added in patch 806, MF601 in patch 889). |
| **`himi-ok-guard`** | Rewrites the modem NV item `HiMI_OK` after **every** modem boot (cold and each SSR), so the RF task's identity check passes and the ~900 s deadline never arms. Enabled on the HMUF02-V5, UZ801 v3 and UF02 boards; writes only when the item reads all-zero (factory data is never overwritten). |
| **`modem-bearer-watchdog`** | Passively watches the modem/data bearer RX counters and, after confirmed stalls, re-drives stuck bearers, recovers a zombie bearer/ModemManager, and uses the async `msm_subsys` restart as the last rung without a reboot. Per-family health probes also detect a carrier IPv4 black-hole while IPv6 works: it holds the normal stall ladder and uses opt-in CLAT where NAT64 exists, otherwise a bounded async SSR after `carrier_v4_recover_secs` (default 120 s). Automatically switches to a handover-safe **30/5 stall profile when moving** (`auto_mobile`, on by default — detects serving-cell changes over ModemManager D-Bus), reverting to the stationary profile after `mobile_grace_secs` (180 s) of stillness, and vice versa. A manual `mobile_optimized` force mode is also available. Optional voice-only SIM handling (`voice_alive`, `data_plan`, `drop_default_route`) is off by default; see [watchdog configuration](Docs/Modem%20Stability/MODEM_BEARER_WATCHDOG.md#2-configuration). |
| **`qcom-time-daemon`** | Anchors the modem's time base (ATS) before LTE attach so the QMI time sync is valid. |

Verify the guard is active:

```bash
logread | grep -i himi-ok        # guard activity
ubus call network.interface.modem status   # data bearer state
```

> An **optional baseband binary patch** is also available for users who prefer it over the AP-side guard. The binary-patch code is deliberately **not shipped** in this firmware — see **[`Docs/Modem Stability/HMU05_900S_FATAL_FIX_USER_GUIDE.md`](Docs/Modem%20Stability/HMU05_900S_FATAL_FIX_USER_GUIDE.md)** ("Choose Your Fix") for the trade-offs and the manual procedure.

---

## 🔌 Default Device Access

| Service                  | Access Details                  | Default Credentials              |
| :----------------------- | :------------------------------ | :------------------------------- |
| **Web Interface (LuCI)** | `http://192.168.8.1` and `https://192.168.8.1` | No password (set on first login); HTTPS uses a self-signed cert — see [`Docs/HTTPS.md`](Docs/HTTPS.md) |
| **Modem Watchdog**       | Automatic + LuCI (Services → Modem Watchdog) | Passive stall detection, zombie/bearer recovery, bounded SSR, auto handover profile |
| **SMS Management**       | LuCI: **Services $\to$ SMS**    | View / Send SMS via Web UI       |
| **SSH Terminal**         | `ssh root@192.168.8.1`          | No password required             |
| **USB Serial Console**   | `screen /dev/ttyACM0 115200`    | Direct root shell                |
| **Wi-Fi Access Point**   | SSID: `OpenWrt` (2.4 GHz, Ch 1) | Open (WPA3-SAE configurable)     |
| **Bluetooth**            | `bluetoothctl` / `bt-spp`       | SPP server on RFCOMM channel 1   |
| **Failsafe Mode**        | Button tap ≤7 s → `ssh root@192.168.10.1` | Rescue shell (LED flash) |
| **Factory Reset**        | Hold Restart button 5 s         | Wipes overlay, then reboots      |
| **EDL Recovery**         | `reboot-edl`                    | Qualcomm USB `05c6:9008`         |
| **Fastboot Recovery**    | `reboot-bootloader`             | `fastboot devices`               |

---

## 📡 SIM Detection, Carrier Auto-Provisioning & Reboot Behavior

When you plug in the modem stick with a SIM card inserted — or physically swap the card — the device **connects automatically, with no reboot**. `sim-hotplug` notices the physical swap and re-announces the card to the baseband; carrier detection, APN/network configuration, band selection, radio-cache flush, and LTE bearer bring-up are then performed live by the `qcom-carrier-autocfg` daemon.

> [!NOTE]
> **Earlier builds rebooted once after ~10–15 seconds to reload a carrier MBN. That behavior has been removed.** The device no longer uses `mcfg.mbn` / `MCFG_SW.MBN`, and no provisioning step reboots the system.

### Why Is There No Reboot Anymore?

1. **The AP no longer applies carrier MCFG.** The engine used to load and activate a per-carrier **Carrier MBN** (`mcfg_sw.mbn`) through the modem's PDC service (QMI), with a legacy fallback that copied the file over `/lib/firmware/MCFG_SW.MBN`. Both paths are gone.
2. **Activating an MCFG forces the modem to self-reset.** The firmware's own `mcfg_utils.c:186` descriptor logs `"MCFG:Modem Initiated Reset. This crash is expected!!!"`. For some carriers the activation never even commits (the config stays Inactive while the already-Active config keeps serving — HMUF02-V5/Jio: `ROW_Generic_3GPP`). The AP then re-attempted it on **every** boot, and each attempt is a modem restart → SSR → A2-handshake desync (`a2_power.c:1189`) → crash loop.
3. **The modem already serves the carrier on the Active MCFG config**, so the dynamic load bought nothing. It has therefore been disabled: `provision_carrier_mbn()` is now a log-only no-op (`return 1`).

### What `qcom-carrier-autocfg` Still Does (All Live, No Reboot)

* **SIM detection & matching**: reads the SIM's IMSI and MCC-MNC operator code via ModemManager, then matches the carrier against its APN database (see the custom-DB path below).
* **APN / network config**: writes the carrier's APN and IP stack (IPv4/IPv6) into `/etc/config/network`.
* **Band selection**: applies the carrier-appropriate band set via QMI.
* **Radio-cache flush**: refreshes baseband registration state through ModemManager QMI DMS (`set-power-state-low` / `-on`). Raw `AT+CFUN=0/1` is **disabled on purpose** — on pristine stock firmware it triggers a fatal baseband assertion (`lte_ml1_common_dump.c:213`).
* **Bearer bring-up**: verifies clock sync with the Qualcomm QMI Time Daemon (`qcom-time-daemon`) and commands ModemManager to connect the 4G LTE bearer. The blue WAN LED lights up to indicate active cellular internet.

### SIM Hot-Swapping Behavior

Pull the card, insert another, and the device recovers **live, without a reboot**, even when the new card is from a different carrier.

These dongles have **no AP-side card-detect line**. GPIO 114 (`sim_hotplug`) is an *output* that the AP drives to make the baseband re-read the card, and the baseband firmware has `feature_support_hotswap` **disabled**: it notices a card **removal** (UIM reports `possibly-removed`) but **never notices an insertion** — a card can sit in the slot for minutes and the modem will not see it until the AP pulses `sim_hotplug`.

The `sim-hotplug` service handles this:

| State | Behaviour |
| :--- | :--- |
| Card present + modem registered | one UIM check every **60 s** |
| Card present + modem searching | one UIM check every **5 s** (cadence only — `searching` alone never means "swap", so a train/cell reselection triggers nothing) |
| Card believed absent | pulse `sim_hotplug` → wait 4 s → check, every **6 s** |

On `absent → present` it waits for registration, forces ModemManager to re-read the SIM (`mmcli -d` + `-e`, which is what makes a **different** card's IMSI/APN visible to `qcom-carrier-autocfg`), then brings the bearer back up.

Measured end to end on hardware: **~15 s** for a ~4 s swap (removal detected in 5–7 s, insertion in ≤10 s).

```sh
sim-hotplug --help                  # options and log tag
/etc/init.d/sim-hotplug status
/etc/init.d/sim-hotplug rescan      # force one re-announce now
logread -e sim-hotplug
```

Tuning lives in `/etc/config/sim-hotplug`: `idle_interval` (60), `active_interval` (5), `absent_interval` (6), `pulse_ms` (300).

> [!NOTE]
> A swap **shorter than the modem's own removal debounce** is invisible: the modem keeps its cached card, stays `connected`, and UIM keeps answering `present`, so there is nothing for the AP to detect. This is harmless when the same card goes back in. If a *different* card is inserted that quickly, run `/etc/init.d/sim-hotplug rescan` — or let the bearer watchdog's SSR re-initialise UIM when data fails.

The service uses `qmicli --device-open-proxy` (sharing the port with ModemManager through `qmi-proxy`), one short-lived client at a time, always under `timeout`; it never issues `mmcli -r` or an SSR itself. This avoids the `ClientIdsExhausted` failure that a naive `qmicli` poll loop causes.

> [!IMPORTANT]
> Hot-swap is verified end-to-end on **HMUF02-V5** (GPIO114 `sim_hotplug`). **HM-MIFIB-V12**, **MIFID** and **JZ08C-V50** define the same line in DTS but still need owner hardware verification; the remaining boards have no `sim_hotplug` node. Full procedure and board matrix in **[`Docs/SIM_HOT_SWAP.md`](Docs/SIM_HOT_SWAP.md)**.

### Custom SIM Carrier Installation

If your carrier is missing or mis-detected, add it to the user override database at **`/etc/qcom-carrier-autocfg/custom-apns.tsv`** — it takes priority over the built-in `/usr/share/qcom-carrier-autocfg/apns.tsv` and is **preserved across OpenWrt sysupgrades**. Entries are tab-separated:

```text
MCC_MNC<TAB>Operator_Name<TAB>APN<TAB>IP_Type<TAB>Mode<TAB>MBN_Path
```

For example, to add Reliance Jio (MCC-MNC `405861`):

```text
405861	Reliance Jio	jionet	ipv4v6	4g	generic/apac/reliance/commerci/mcfg_sw.mbn
```

> [!NOTE]
> The trailing `MBN_Path` column is **retained for reference only** — carrier MCFG is no longer applied (see above), so the value is logged but never loaded.

### Monitoring Auto-Provisioning in Real Time

You can observe carrier detection, profile matching, and bearer bring-up live via SSH or USB serial console (`/dev/ttyACM0`):

```bash
logread -f -e carrier-autocfg
```

**Example Log Output on Initial SIM Detection:**

```text
[carrier-autocfg] Started MSM8916 SIM Carrier Auto-Provisioning Engine
[carrier-autocfg] Matched carrier in global APN database for MCC-MNC 405861
[carrier-autocfg] Carrier MCFG dynamic loading is disabled; the modem uses the MCFG config that is already Active (requested: generic/apac/reliance/commerci/mcfg_sw.mbn).
[carrier-autocfg] Boot-time carrier provisioning completed successfully. No reboot required.
[carrier-autocfg] [QMI-TIME] Modem ATS_USER time sync verified before LTE attach.
[carrier-autocfg] Requesting ModemManager bearer connection for APN 'jionet' (ipv4v6)...
```

**Example Log Output on SIM Hot-Swap:**

```text
[carrier-autocfg] Matched carrier in global APN database for MCC-MNC 40445
[carrier-autocfg] HOT-SWAP: Live APN and baseband caches flushed.
[carrier-autocfg] Hot-swap handled live without reboot. Connection restored.
```

---

## 🌐 IPv6 on the LAN

`network.lan.ip6assign='60'` is the **stock OpenWrt default**, and the LAN bridge
advertises an IPv6 prefix by router advertisement. On a carrier that routes only
the modem's own `/128` — no prefix delegation, no NAT66 — clients still configure
a global address from that advertisement, prefer it over IPv4, and stall. On
Android the network shows "connected, no internet" and stops auto-reconnecting.

This is documented rather than changed: a carrier that *does* delegate a routable
prefix must keep working, and the two cases look identical in configuration. If
you see the symptom, stop advertising on the LAN:

```sh
uci set dhcp.lan.ra='disabled'
uci set dhcp.lan.dhcpv6='disabled'
uci set dhcp.lan.ndp='disabled'
uci commit dhcp
/etc/init.d/odhcpd restart
```

The router keeps its own IPv6; clients fall back to IPv4 only. The full
explanation, the stronger `network.lan.ipv6='0'` variant, and how to re-enable
it are in [`Docs/IPV6_ON_LAN.md`](Docs/IPV6_ON_LAN.md).

---

## 📂 Partition Layout (eMMC /dev/mmcblk0)

| Partition    | Label               | Size     | Type     | Purpose                                                              |
| :----------- | :------------------ | :------- | :------- | :------------------------------------------------------------------- |
| `p1` / `p3`  | `modem`             | ~64 MB   | VFAT     | Stock Qualcomm modem & WCNSS firmware blobs                          |
| `p6` / `p24` | `persist`           | ~32 MB   | EXT4     | Factory calibration and Wi-Fi NVRAM (`WCNSS_qcom_wlan_nv.bin`)       |
| `p13`        | `boot`              | ~32 MB   | Raw      | OpenWrt Linux 6.12 kernel + DTB (`boot.img`)                         |
| `p14`        | `system` / `rootfs` | ~1.5 GB  | SquashFS | OpenWrt read-only root filesystem (shared image in r2)               |
| `p15`        | `rootfs_data`       | ~1.5 GB+ | EXT4     | Writable persistent overlay storage (configurations, packages, logs) |

---

## 📦 Official Package & Kernel Driver Repository

This repository hosts a live APK feed on GitHub Pages with all pre-compiled Qualcomm MSM8916 kernel modules (`kmod-*`) and applications:

* **Landing Page**: https://akbar-npj.github.io/msm8916-openwrt/

The feed is **signed with a pinned key**. Every image ships the matching public key and a boot service (`apk-key-refresh`) that re-syncs it from a stable URL, so a device flashed with an older image can never be left rejecting the feed with `UNTRUSTED signature`.

### Package Feeds (already configured)

Every feed URL this project serves is written into
`/etc/apk/repositories.d/distfeeds.list` at build time, from the release the
image was built for, so a device tracks its own release with no help:

```bash
apk update
cat /etc/apk/repositories.d/distfeeds.list
```

`customfeeds.list` is the upstream placeholder for feeds *you* add, and
`msm89xx-customfeeds.list` carries the upstream `download.openwrt.org` packages
(telephony, video, …). Do not add this project's URLs to `customfeeds.list` by
hand: they are already in `distfeeds.list`, and a hand-copied line pins one
release version and silently stops tracking it at the next firmware update.

### Install Extra Drivers & Packages

```bash
# Install USB Ethernet driver
apk add kmod-usb-net-rtl8152

# Install WireGuard VPN
apk add luci-app-wireguard

# Install AmneziaWG VPN (optional feed packages, matching kernel module)
apk add kmod-amneziawg amneziawg-tools luci-proto-amneziawg

# Install the modem bearer watchdog web UI
apk add luci-app-modem-watchdog
```

### Update This Project's Own Packages (no reflash)

The tools this project authors — the modem and Wi-Fi LED monitors, the station-mode helpers, the watchdog and upgrade pages — live in [`packages/`](packages/), **not** in `base-files`. A fix therefore reaches the device as a signed package update instead of a 35 MB image:

```bash
apk update
apk upgrade msm89xx-scripts            # the LED/station helpers
apk upgrade luci-app-firmware-upgrade  # the upgrade page
```

CI rebuilds the one changed package against the **same toolchain and kernel** as the released firmware, splices it into this feed and re-signs the index with the pinned key — so no repository line and no key ever change on the device. `luci-app-update-notify` puts a *"N package updates are available"* notice on the dashboard.

`apk upgrade` also ends with an error that is expected, not a fault:

```
The following packages are no longer available from a repository:
  base-files
1 error; 309 packages
```

`base-files` is pinned in `/etc/apk/world` (every OpenWrt image does this) and the
shared feed deliberately does not carry it, so a device on an older revision is
never offered an update it cannot apply. The upgrades listed above the message
are still applied — only the exit status is affected. Do **not** reach for
`apk upgrade --prune` to silence it: apk treats the unavailable `base-files` as
prunable and deletes it.

What a hotfix **cannot** carry is anything baked into the image: the kernel, a driver, a preinit hook, `base-files`. Those need a firmware release, which the device then installs itself (see [Upgrading from the device](#upgrading-from-the-device)). The full process is in [Releases & Hotfixes](https://github.com/akbar-npj/msm8916-openwrt/wiki/How-Releases-and-Hotfixes-Work).

The packages authored and vendored in this repo (DIAG tools, carrier autoconfig,
Bluetooth SPP, LuCI apps, …) are documented in
**[`Docs/Custom Packages/`](Docs/Custom%20Packages/README.md)**.

Every custom on-device program answers `--help` (or `-h`) with its options, the
`uci` keys it reads, and the `logread` tag to watch — for example
`diag-bind --help`, `modem-bearer-watchdog --help`, `diag_nv --help`.

---

## 🙏 Acknowledgements

**VoLTE and call audio** exist here because of
**[@isprogrammer](https://github.com/isprogrammer)**, whose
[`voice_calls_new`](https://github.com/isprogrammer/msm8916-openwrt/tree/voice_calls_new) branch
we ported rather than reinvented: the `q6voice` kernel patch, the `ufi-voice` package
(`imsdcm` verbatim, `ufi-voiced` as the base), the voice-aware `modem-bearer-watchdog` gate and
its test suite, and the LuCI watchdog options. The `q6voice` driver inside that patch is
**Stephan Gerhold**'s work from [msm8916-mainline](https://github.com/msm8916-mainline/linux).
The exact file-by-file record is in
[`Docs/Modem Stability/221_VOLTE_GUIDE.md`](Docs/Modem%20Stability/221_VOLTE_GUIDE.md#17-acknowledgements-and-provenance).

Board bring-up, the failsafe console, the modem-stability investigation and the DIAG tooling are
the work of this repo's maintainers and contributors; per-board credits are listed in
[`MAINTAINERS.md`](MAINTAINERS.md).

---

## 📜 License

This project is licensed under the **GNU General Public License v2.0 (GPL-2.0)**.

Qualcomm firmware dumper components are licensed under the BSD-3-Clause License.
