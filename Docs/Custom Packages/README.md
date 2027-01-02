# Custom Packages

Beyond the upstream OpenWrt tree, this project ships **39 package source
directories** under [`packages/`](../../packages/) — the tools, daemons and
LuCI apps that make an MSM8916 USB dongle usable as a headless router with a
Qualcomm baseband. The tables below list **43 installable packages**, because
`cups` and `km1590mf` each build extra subpackages from one directory.

They fall into two groups:

- **In-repo** — written or maintained for this project, including the
  MSM8916 modem/DIAG/Bluetooth/battery helpers and the project's LuCI pages.
- **Vendored** — upstream or third-party packages carried in-tree (often with
  local patches) so the firmware build is self-contained.

> Most kernel modules live in
> [`msm89xx/modules.mk`](../../msm89xx/modules.mk). See
> [**Kernel-Modules.md**](Kernel-Modules.md). The vendored out-of-tree
> `kmod-amneziawg` lives in `packages/` so it can be built against the release
> kernel and installed from the feed.

---

## Authored in-repo

| Package | What it does |
| :--- | :--- |
| [`ats-probe`](../../packages/ats-probe/) | Reads the modem's own **ATS_RTC uptime counter** over QMI TIME (service 22) and stamps each read with the AP's `CLOCK_BOOTTIME`, so a modem-side timestamp can be correlated with an AP-side one. Sends only the read-only `GENOFF_GET 0x0021` — it cannot write to the modem. Used to decide whether the ~902 s fatal is a counter wrap, an always-on clock, or a modem-local condition. |
| [`bt-spp`](../../packages/bt-spp/) | Bluetooth **Serial Port Profile** server and client. `bt-spp serve` bridges incoming SPP connections to a login shell (pty) or a TCP host:port; `bt-spp connect` bridges a remote SPP device to a local shell/TCP listener. Target selected in `/etc/config/bt-spp`. |
| [`bt-ssp-guard`](../../packages/bt-ssp-guard/) | Ensures the WCNSS Bluetooth controller **advertises Secure Simple Pairing**. The SSP LMP feature bit (NVM tag 6, byte 6, bit 3) is RAM-only, so this re-checks each boot and rewrites it when missing — without it, BR/EDR pairing falls back to legacy PIN pairing and fails. |
| [`diag-bind`](../../packages/diag-bind/) | Exposes the modem's SMD DIAG channels as character devices by binding `remoteproc0:smd-edge.DIAG` / `DIAG_CNTL` to the `rpmsg_chrdev` driver (`/dev/rpmsg0` data, `/dev/rpmsg1` control). Ships a one-shot helper **and** a procd service that re-binds whenever the modem subsystem restarts (SSR). |
| [`diag-efs`](../../packages/diag-efs/) | Reads/writes the modem **EFS** through the DIAG EFS2 subsystem (0x13) over `/dev/rpmsg0`. The modem decrypts its own EFS on the fly, exposing the live decrypted NV tree without the per-chip storage key. `list/read/stat/get/dump` (read-only) plus a guarded `put` that refuses calibration paths (`rfnv/`, `mcs/`) without `--force`. |
| [`diag-logtool`](../../packages/diag-logtool/) | Qualcomm **DIAG client** for the SMD DIAG channels (`/dev/rpmsg0`, `/dev/rpmsg1`). Round-trip/raw probes, decode/capture the DIAG stream, and control the log mask via `DIAG_LOG_CONFIG_F` (0x73). |
| [`msm-firmware-dumper`](../../packages/msm-firmware-dumper/) | Dumps the Qualcomm firmware partitions into `/lib/firmware` on first boot. |
| [`qcom-carrier-autocfg`](../../packages/qcom-carrier-autocfg/) | Automatic **SIM detection, carrier-profile matching, APN provisioning** and a dynamic connection manager for the MSM8916 Snapdragon modem. |
| [`qcom-time-daemon`](../../packages/qcom-time-daemon/) | **QMI Time synchronization** daemon: syncs host time with the modem's ATS/TOD and provides periodic keepalives to keep the modem DRX sleep state machine stable. |
| [`reboot-edl`](../../packages/reboot-edl/) | Safely quiesces background services, remounts filesystems read-only, and reboots the device into **EDL (9008), DLOAD (9006), Fastboot (bootloader) or recovery**; also ships `flash-recovery`, which updates the recovery partition from running OpenWrt with magic/board/size/SHA-256 checks and readback verification. |
| [`lcd-dashboard`](../../packages/lcd-dashboard/) | Colour **ST7735R LCD status dashboard** (`/usr/sbin/lcd-dashboard`, collector, daemon and boot logo): signal/SIM, Wi-Fi mode and client count, battery, data traffic, VPN state, CPU temperature, SMS/call status, SSID/IP and custom text. Runtime-gated by the board `lcd` profile; coexists with `lcd-control` and supports classic, modern and status-strip layouts and RGB/BGR colour order. |
| [`luci-app-lcd-dashboard`](../../packages/luci-app-lcd-dashboard/) | LuCI page for configuring the LCD dashboard: source selection per band, colours, icon set, custom text and notification popups. |
| [`ufi-lcd`](../../packages/ufi-lcd/) | **Alternative LCD screen program** (Go, built from source with the feed Go): ten dashboards, boot animation, call screen from `ufi-voiced` and SMS pop-ups from `ufi-sms`. Off by default (`ufi-lcd.main.enabled=0`); ticking it in LuCI stops and disables the stock screen services it replaces and unticking brings them back. Runs only on `lcd` boards with a 128-pixel 32 bpp framebuffer. In the `mifid` manifest. |
| [`luci-app-ufi-lcd`](../../packages/luci-app-ufi-lcd/) | LuCI page (System, UFI LCD) with the checkbox that switches the LCD between `lcd-dashboard` and `ufi-lcd`, plus theme, brightness, sleep, pages, panel wiring and the air quality place. |
| [`luci-app-clients`](../../packages/luci-app-clients/) | LuCI page listing associated Wi-Fi clients (read-only): signal, TX/RX rates, connected time and power-save state. |
| [`luci-app-cups`](../../packages/luci-app-cups/) | LuCI page linking to the CUPS printer, job and administration pages, plus an auto-discovered printer-bundle installer with per-component checkboxes (all selected by default). |
| [`luci-app-led-setup`](../../packages/luci-app-led-setup/) | LuCI LED role and pattern setup: assign physical LEDs to Wi-Fi/LTE/fault/battery roles, identify a lamp, and tune per-scenario blink patterns. |
| [`luci-app-ufi-voice`](../../packages/luci-app-ufi-voice/) | LuCI page for VoLTE calling: SIP accounts, call routing, audio tuning and live IMS/registration status. |
| [`ufi-voice`](../../packages/ufi-voice/) | **VoLTE and call audio stack** for MSM8916 sticks: `imsdcm` IMS PDN service, `ufi-voiced` call handling, DSP voice routing, Bluetooth HFP/SCO, Asterisk SIP phones (`ufi-voice-asterisk`), EFS IMS profile setup and low-latency `voicebridge`. Included in voice-capable board manifests; services gate on `board-profile has voice`. |
| [`luci-app-battery`](../../packages/luci-app-battery/) | Battery status, **charge limit** and battery LEDs for the seven battery-capable boards (`mifib-v12`, `mf800b`, `mf800b-lcd`, `mifid`, `jz02`, `jz08c-v50`, `mf601stc-v02`): a LuCI page with capacity/voltage/temperature/health and the battery session, the 85 %/80 % charge-limit monitor (`charge_enabled` on the PM8916 LBC), the green/red LED monitor, and `battery-ctl`. In the shared rootfs its page/services gate on `board-profile has battery`; temperature is reported only where a pack thermistor is wired. |
| [`msm89xx-scripts`](../../packages/msm89xx-scripts/) | The **userspace half of the board support** as a package: the modem and Wi-Fi LED monitors with their procd services, the boot blink (`led-boot`), the Wi-Fi station (repeater) helpers that `luci-app-wifi-sta` drives, and `time-sync` (clock restore + timezone, see below). These used to live in the target's `base-files`, which meant an LED or station fix cost a full firmware flash; as a package they can be pushed through the signed feed (see [Shipping a package without a reflash](#shipping-a-package-without-a-reflash)). Boot-critical pieces deliberately stay in `base-files`: `/etc/diag.sh`, the `/lib/preinit` hooks and `/lib/batteryless.sh`. |
| [`msm89xx-firmware-upgrade`](../../packages/msm89xx-firmware-upgrade/) | The **in-device firmware upgrade engine**. `firmware-upgrade check` reads `firmware.json` — the manifest the release pipeline publishes next to the images — and prints availability as JSON for this board; `download` fetches the image and verifies its SHA-256; `apply [--no-keep]` hands it to `sysupgrade` (keeping the configuration, or wiping it with `-n`); `upgrade` does all three. `apply` detaches with `setsid`, because rpcd's 30 s timeout is shorter than a 35 MB LTE download. |
| [`luci-app-firmware-upgrade`](../../packages/luci-app-firmware-upgrade/) | LuCI page for the above — *System → Firmware Upgrade*. Shows the running version, the published version for this board, the image size and the release notes, then downloads, verifies and flashes, with a **Keep settings** box (default on; untick for a clean install). Ships in `DEFAULT_PACKAGES`, so every board has it from r3 on. |
| [`luci-app-wifi-sta`](../../packages/luci-app-wifi-sta/) | LuCI support for **Station Mode** (concurrent AP+STA): configures the late-brought-up station interface of the wcn36xx radio without touching the wireless config. |
| [`wcn36xx-mifid`](../../packages/wcn36xx-mifid/) | HM-MIFIB-V18 only: a preinit hook writes `wcn36xx tx_gap_us=1500` (patch 479) to `/etc/modules.d/zz-wcn36xx` when the board profile is `mifid`, so the AP's TCP downlink does not collapse. |
| [`luci-app-modem-watchdog`](../../packages/luci-app-modem-watchdog/) | LuCI web UI for the **modem bearer watchdog** — status banner, enable/disable, the automatic `auto_mobile` handover profile (on by default) plus the manual `mobile_optimized` force mode, stall-timeout/check-interval, keepalive, voice-aware hold and recovery-escalation settings (including carrier IPv4/CLAT fallback). |
| [`luci-app-update-notify`](../../packages/luci-app-update-notify/) | Dashboard notice for **available package updates**. A small daemon runs `apk update` every 6 h and writes `/tmp/update-notify.json`; the LuCI dashboard include renders "N package updates are available" with a link to the package manager, and nothing at all when the device is current. Counts the `Upgrading` lines of `apk upgrade --simulate`, so the version-pinned `base-files`/`kernel`/`libc` — and anything else pinned in `/etc/apk/world` — are never advertised. (`apk list --upgradable --world` looked right but is not: `--world` only adds world packages to the selection, so a pinned package still counted.) A **Dismiss** button stores the count that was on screen in `update-notify.settings.dismissed_count`, so the banner stays away until a *different* number of updates is pending — silence for this batch on a metered SIM, but a new batch still speaks up. |

## Vendored

| Package | What it does |
| :--- | :--- |
| [`cups`](../../packages/cups/) | **CUPS 2.4.20** print server (`cupsd`) with IPP, raw socket and web administration on port 631. Built with DNS-SD and TLS off, so it does not advertise Bonjour and has no IPPS; clients add queues by IPP URI. |
| [`cups-print-server`](../../packages/cups-print-server/) | **`cups-print-server`** base bundle metapackage (`cups-daemon`, `cups-client`, `ghostscript`, `luci-app-cups`, `tailscale`, `luci-app-tailscale-community`). Kept in its own package directory so the bundle's runtime dependency on ghostscript does not create a build-time cycle with ghostscript's dependency on the cups headers/libs. |
| [`ghostscript`](../../packages/ghostscript/) | Ghostscript with the **`cups` raster device**, plus a small `pdftoraster` filter and the `.convs` rule that routes `application/pdf` to it. CUPS dropped its own `pdftoraster` back in 1.6 (2012) — it lives in `cups-filters`, which this feed does not carry — so this is the PDF interpreter the host-based GDI printers need. Bundled lcms2mt/jbig2dec/openjpeg avoid missing feed packages. |
| [`km1590mf`](../../packages/km1590mf/) | Open-source **Konica Minolta pagepro 1590MF / 1580MF / bizhub 15 / 16** driver: the `rastertokm1590mf` CUPS filter (CUPS raster → Brother 1030 + PJL) and four PPDs. Network printers only — every board is a USB peripheral. See [`Docs/Printing.md`](../Printing.md). |
| [`km1590mf-sane`](../../packages/km1590mf/) | SANE backend for the scanner half of the 1590MF series, over the network brscan protocol on TCP 54921. Post-install enables it in `dll.conf`. |
| [`km1590mf-escl`](../../packages/km1590mf/) | **eSCL / AirScan** shim: exposes the networked scanner to iOS, macOS and other AirScan clients, with its own mDNS responder (no Avahi needed). Configured in `/etc/config/escl_shim`. |
| [`cups-printer-km1590mf`](../../packages/km1590mf/) | **One-package print/scan bundle** for the 1590MF family: pulls `cups-print-server`, `km1590mf`, `km1590mf-sane`, `km1590mf-escl` and `sane-frontends`. |
| [`qrtr`](../../packages/qrtr/) | Qualcomm **IPC Router** userspace — `libqrtr` plus `qrtr-utils` (tools and nameservice daemon). |
| [`rmtfs`](../../packages/rmtfs/) | Qualcomm **Remote Filesystem service** daemon — serves the modem's remote-filesystem requests from the AP. |
| [`luci-app-cpu-perf`](../../packages/luci-app-cpu-perf/) | LuCI page for CPU performance information and management. |
| [`luci-app-sms-manager`](../../packages/luci-app-sms-manager/) | LuCI JS interface for **SMS / USSD / AT commands** via ModemManager. |
| [`luci-app-usb-gadget`](../../packages/luci-app-usb-gadget/) | Web interface for managing **USB gadget** functions (RNDIS, ECM, NCM, ACM, Mass Storage). |
| [`luci-theme-feelgood`](../../packages/luci-theme-feelgood/) | The **Feelgood** LuCI theme, carried in-tree and locally patched (the login-page cascade is shipped unminified — `csstidy` mis-orders the rules and covers the login form). |
| [`uci-usb-gadget`](../../packages/uci-usb-gadget/) | **UCI-based USB gadget manager** built on the kernel configfs interface. Configures the device as a USB peripheral and integrates the USB-Ethernet interface into the LAN bridge; auto-detects the UDC controller. |
| [`dongie-ims`](../../packages/dongie-ims/) | Vendored userspace **IMS/VoWiFi** daemon (`derpyspike/dongie-ims`, Go, VoWiFi-only mode). Disabled by default (`dongie-ims.main.enabled=0`); optional and separate from the VoLTE `ufi-voice` stack. |
| [`qmi-raw`](../../packages/qmi-raw/) | Development tool for sending arbitrary raw QMI requests through `libqmi`/GLib. |
| [`kmod-amneziawg`](../../packages/kmod-amneziawg/) | Out-of-tree **AmneziaWG kernel module** (obfuscated WireGuard-compatible VPN). Optional feed package (`=m`), not installed in default images. |
| [`amneziawg-tools`](../../packages/amneziawg-tools/) | AmneziaWG userspace control program (`awg`), netifd protocol helper and re-resolve watchdog. Optional feed package. |
| [`luci-proto-amneziawg`](../../packages/luci-proto-amneziawg/) | LuCI protocol/status UI for AmneziaWG VPN. Optional feed package. |

**Tailscale is not vendored.** The LuCI page is the luci feed's
`luci-app-tailscale-community`, selected in `DEFAULT_PACKAGES`; the daemon and
its init script come from the feed's `tailscale` package. The vendored asvow
copy was removed because it shipped its own `/etc/init.d/tailscale` and
`/etc/config/tailscale` and renamed them over the feed package's files in
postinst, which left a dangling `/etc/rc.d/S90tailscale.luci` and let an
`apk upgrade tailscale` replace the init script with one that ignores the
page's options. `/etc/config/tailscale` survives the switch (it is the feed
package's conffile) and the community page reads the same `settings` section.
The feed init has no `enabled` gate, so `default_postinst` alone would start
tailscaled on every boot. `msm89xx-scripts` ships
`/etc/uci-defaults/94-tailscale-default`, which keeps the old behaviour
instead: **Tailscale is installed but disabled by default** on a fresh install
(including `sysupgrade -n`). Its sibling `95-tailscale-community` performs the
switch on an upgraded unit — install the community app first, then drop the
vendored one, so a unit that cannot reach the feed keeps a working page. Both
live in the package rather than in `base-files` so the whole change can ship as
a package hotfix (see [Shipping a package without a
reflash](#shipping-a-package-without-a-reflash)).

A clean flash followed by restoring an old config archive is the tricky case:
94 has already run against the default config and deleted itself, and the
old archive's generated `10_disable_services` can still disable the feed
service, while `/etc/rc.d/S80tailscale` is not a package conffile. The boot
service `/etc/init.d/tailscale-service-sync` (START=79) closes that gap. It
reads `tailscale.settings.enabled`, records the last value it acted on in
`/etc/tailscale-service.state`, and when the option changes (for example a
restored `enabled '1'`) enables `S80tailscale` and starts the daemon itself if
the boot run queue cannot pick the new link up. When the option is unchanged
the symlink remains authoritative, so a deliberate **System → Startup**
enable/disable is not overridden. `/lib/upgrade/keep.d/tailscale-service`
keeps both the symlink and the state file in every config backup, so a
config-preserving sysupgrade — including a remote one — keeps Tailscale on.
`96-tailscale-service-sync` enables the boot service and the package also
ships `etc/rc.d/S79tailscale-service-sync` for an in-place `apk upgrade`.
Turn Tailscale on from **System → Startup**, or
`/etc/init.d/tailscale enable && /etc/init.d/tailscale start`.
The community page has no on/off switch of its own — it only logs in and out of
a running daemon.

---

## Base-files services

Some on-device programs ship in `msm89xx/base-files/` rather than as a package
(they are part of the target's default configuration):

| Program | What it does |
| :--- | :--- |
| `sim-hotplug` | Detects a physical SIM swap and re-announces the card to the baseband (`/etc/init.d/sim-hotplug`, `rescan` command). |
| `himi-ok-guard` | Rewrites the modem NV `HiMI_OK` marker after every modem boot. |
| `modem-bearer-watchdog` | Passively watches the modem/data bearer RX counters, verifies stalls with active probes, re-drives stuck bearers, recovers zombie bearers/ModemManager and uses async SSR as the last rung (logs as `modem-stall-watchdog`); also carries the mobility profile, voice-aware hold, opt-in CLAT fallback and bounded async SSR recovery for a confirmed carrier IPv4 black-hole when no NAT64 path exists. |
| `apk-key-refresh` | Re-syncs the pinned APK feed signing key at boot. |
| `apk-overlay-heal` | Repairs the overlay after a flash that kept the configuration: clears whiteouts hiding files the image ships, drops packages built for another kernel and overlay copies of package files the image now ships in a different version, and merges the stale `/etc/apk/world` and package database with the image's. Runs from preinit; see [Shipping a package without a reflash](#shipping-a-package-without-a-reflash). |

The LED monitors, the boot blink and the Wi-Fi station helpers used to be listed
here too; they now ship as the [`msm89xx-scripts`](../../packages/msm89xx-scripts/)
package so they can be updated through the feed. What stays in `base-files` is
exactly what must exist **before** a package could be installed: `/etc/diag.sh`,
`/lib/preinit/*` and `/lib/batteryless.sh`.

### Clock and timezone (`time-sync`)

These boards have no battery-backed RTC: `/dev/rtc0` exists but cannot be set
(`RTC_SET_TIME: No such device`), so a cold boot starts at 1970, and
`sysfixtime`'s newest-mtime fallback is not enough — measured on the bench
unit, the clock was still 1970 after 45 minutes. `time-sync` (in
`msm89xx-scripts`) closes that gap:

- **Clock.** On the first uplink and at boot, a one-shot `ntpd -q` steps an
  implausible clock; `sysntpd` handles the normal case (busybox `ntpd` in
  daemon mode never steps a ~1.8×10⁹ s offset). The last good time is written
  to `/etc/time-last` every 30 minutes and restored at boot, so an unclean
  power cut costs at most the save interval plus the time the unit was off.
- **Timezone.** Only while the value is still the stock `UTC`: NITZ from the
  modem first (`qmicli --dms-get-time` — registration is enough, a data
  session is not), then the public IP's geolocation when there is no SIM. A
  timezone the user chose is never overridden.
- **No SIM and no uplink.** Nothing can give absolute time. The clock is the
  saved time plus uptime and the zone stays as last detected until the next
  uplink steps the clock and re-detects.

It deliberately never calls `hwclock -w`, and the PM8916 `allow-set-time` DT
property must not come back: r6 shipped it so `hwclock -w` would work, and
`sysfixtime` then became the first code to write the RTC registers over SPMI at
START=00, which wedged the boot before userspace (r7 reverted it). The RTC
stays read-only — its set path returns `-ENODEV` before any SPMI transaction.

There is no `/usr/share/zoneinfo` on the image, so the functional value is a
POSIX TZ string (`IST-5:30`); `system.zonename` is the label LuCI shows. The
geo lookup sends one request to `ipapi.co` only when NITZ gave nothing; set
`TIME_SYNC_GEO=0` to disable it.

**Every custom program — package or base-files — answers `-h`/`--help`** with its
options, the `uci` keys it honours, and the `logread` tag to watch:

```sh
sim-hotplug --help
modem-bearer-watchdog --help
diag-bind --help
diag_nv --help
```

---

## What ships where

| Layer | File | Scope |
| :--- | :--- | :--- |
| `DEFAULT_PACKAGES` | [`msm89xx/Makefile`](../../msm89xx/Makefile) | every board — all shared packages |
| Board manifest `packages`/`features` | [`msm89xx/boards/*.json`](../../msm89xx/boards/) | per-board package list and runtime feature flags; rendered into the generated `DEVICE_PACKAGES` in [`msm8916.mk`](../../msm89xx/image/msm8916.mk) and installed in the r2 shared-rootfs package union |
| `diffconfigs/<board>` | [`diffconfigs/`](../../diffconfigs/) | per board: the `=m` driver feed, option symbols, failsafe tuning and device selection |

Everything identical across all boards used to be hand-copied into each
`diffconfigs/<board>`; it now lives in `DEFAULT_PACKAGES`, so a new board
gets it automatically. The `=m` entries stay in the diffconfigs on purpose —
they are external modules and `DEFAULT_PACKAGES` would force them built-in.
`./build.sh guard` checks both invariants.

Packages are built by [`build.sh`](../../build.sh) and also published to the
signed APK feed (see the main [README → Official Package & Kernel Driver
Repository](../../README.md#-official-package--kernel-driver-repository)), so
they can be installed on-device with `apk add`.

## Shipping a package without a reflash

A full firmware build is the wrong tool for a one-line change in, say,
`wifi-led-monitor`: the image is ~34 MB and costs a flash cycle on every board.
[`publish-package.yml`](../../.github/workflows/publish-package.yml) rebuilds
**one** package against the same toolchain and kernel as the released firmware,
splices the new `.apk` into the **already published** feed and re-signs the index.
The feed URL does not change, so devices pick it up with:

```sh
apk update
apk upgrade msm89xx-scripts   # 'apk add' if the package is not installed yet
```

This normally works for files that belong to a **package**. The kernel, a
driver and preinit hooks are baked into the image and need a firmware release,
installed through *System → Firmware Upgrade* (see [Releases & Hotfixes](https://github.com/akbar-npj/msm8916-openwrt/wiki/How-Releases-and-Hotfixes-Work)).
`base-files` is world-pinned and has a special target-package hotfix path:
publish it with `target_package=true`, a `pkg_release` above the published
high-water mark, `scope=revision` and a `hotfix_title`; users install it with
`apk add 'base-files=<version>'` (not `apk upgrade`). The full checklist is in
[`Docs/HOTFIX_CHECKLIST.md`](../HOTFIX_CHECKLIST.md).

### Dispatch

```sh
# bump PKG_RELEASE, build, publish (the usual case)
gh workflow run publish-package.yml --ref main \
  -f package=msm89xx-scripts -f hotfix_title="one line for the LuCI page"

# rebuild the same version (e.g. after a failed publish)
gh workflow run publish-package.yml --ref main \
  -f package=msm89xx-scripts -f bump=false -f hotfix_title="one line for the LuCI page"

# base-files target-package hotfix (world-pinned)
gh workflow run publish-package.yml --ref main \
  -f package=base-files -f target_package=true -f pkg_release=1727 \
  -f scope=revision -f hotfix_title="one line for the LuCI page" \
  -f hotfix_restart=modem-bearer-watchdog
```

| Input | Default | Meaning |
| :--- | :--- | :--- |
| `package` | — | directory name under `packages/` (or `base-files` with `target_package=true`) |
| `base` | `./version` minus `-rN` | which `releases/<base>/` feed to publish into |
| `board` | `hmuf02v5` | build config; only matters for `kmod-*` (vermagic) |
| `bump` | `true` | increment `PKG_RELEASE` first |
| `target_package` | `false` | target package (e.g. `base-files`) — requires `pkg_release` |
| `pkg_release` | — | explicit release for a target package, above the published high-water mark |
| `scope` | `all` | `all` writes shared `releases/<base>`; `revision` writes only `releases/<version>` (required for pinned packages) |
| `hotfix_title` | — | required for package publishes; written to `hotfix.json` |
| `hotfix_restart` | — | services to restart after install (e.g. `modem-bearer-watchdog`) |

### What the job does

1. Prepares the OpenWrt tree and injects the persistent `APK_SIGNING_KEY`.
2. **Downloads the published feed** from the `gh-pages` branch into
   `openwrt/bin/` — see the trap below.
3. Bumps `PKG_RELEASE` (unless `bump=false`) and builds the one package.
4. Re-runs `make package/index`, which re-signs every feed index with the
   persistent key.
5. Refuses to publish if the total package count dropped.
6. Copies the feed back over `gh-pages` and commits it.

### Why the feed is downloaded first

`make package/index` indexes whatever `.apk` files happen to be in
`openwrt/bin/packages`. A single-package build fills exactly one directory, so
re-indexing a fresh tree would publish an index listing **one** package and every
other package would silently disappear from `apk search` / `apk add`. The job
therefore restores the published tree first and asserts the count never shrinks.

### Things that will bite

- **`PKG_RELEASE` must change.** apk compares versions; rebuilding `1.0-r1` and
  re-uploading it is invisible to devices. `bump=true` handles it, but the bump
  only exists inside the CI run — commit `packages/<name>/Makefile` afterwards or
  the next build starts from the old number again (the job summary reminds you).
- **kmods are vermagic-locked.** A `kmod-*` hotfix only installs on a device
  running the exact kernel it was built against. Everything else is
  architecture-independent and safe.
- **The package must already be in the feed.** This publishes into an existing
  `releases/<base>/`; a package that was never part of a release has no feed
  entry to extend — cut a release first.
- **Moving a file between packages leaves a whiteout.** When a path stops being
  owned by `base-files` and starts being owned by a new package, the preserved
  overlay can still carry a whiteout (a `0,0` character device) for it. The new
  package installs, `apk info` lists it, the symlinks exist in `/rom` — and the
  merged view still shows nothing, so the service silently never starts.
- **The package database is the previous image's.** `/lib/apk/db/installed` is
  copied up to the overlay the first time apk writes it, so after an image
  change the device keeps the old view of who owns what — `apk info -W` names
  the wrong package, and `apk add` can fail with a file conflict.
- **So is `/etc/apk/world`.** It lists the packages apk considers explicitly
  installed. A world from the previous image does not list a package the new
  image added, so apk treats that package as unwanted and **drops it from the
  database on the next transaction** — the files stay on disk, the record does
  not. This is the one that bites a boot *after* the flash: the package works,
  then quietly disappears.
- **A kmod installed from the feed outlives its kernel.** A kernel module's
  record pins the kernel build it was compiled against —
  `D:kernel=<kernel-version>~<vermagic>-r1` — and the vermagic changes with every kernel
  build. After a flash that record can no longer be satisfied, so **every** apk
  transaction fails with `breaks: kmod-x[kernel=...]`, and the module could not
  load anyway. This is the one that stops `apk upgrade` and the LuCI firmware
  updater from running at all.
- **Overlay copies of package files shadow the image.** The overlay always wins.
  A file a package owns gets copied up the first time anything writes to it, and
  that copy then outlives every flash — so after an image change the merged view
  serves the *old* file while `apk info` reports the new version. No error is
  logged anywhere: the daemon just runs the previous release. A LuCI theme is the
  loudest case, because the stylesheet and the template that links it are both
  stale, so the page looks untouched and `apk` swears the update landed.

All five are repaired **automatically** by
[`apk-overlay-heal`](../../msm89xx/base-files/usr/sbin/apk-overlay-heal), run
from `/lib/preinit/85_apk_overlay_heal` — after the overlay is mounted, before
any init script — and **only on the first boot after an image change**. It

1. removes every whiteout whose path the running image ships (whiteouts under
   `/etc/uci-defaults` are left alone — they are how OpenWrt records that a
   one-shot script already ran),
2. drops every package built for a kernel other than the one the image ships:
   its record is left out of the merged database and its files are removed, so
   the next `apk add`/`apk upgrade` installs the build the feed has for *this*
   kernel. It stays in `/etc/apk/world`, which is what makes that a reinstall
   rather than a silent uninstall. A package the image itself ships is not
   affected — the image's record wins in step 5,
3. drops overlay copies of package files that differ from the image's, so the
   merged view serves the file the image actually ships. This is upstream's
   `sysupgrade -o` rule (*"preserve all changed files in /, except those from
   packages but including changed confs"*) applied at boot instead of at
   upgrade time: conffiles — `*.conffiles_static`, `/etc/sysupgrade.conf`,
   `/lib/upgrade/keep.d` — are never reverted, and neither is anything the image
   does not ship, which is how a package installed from the feed keeps its
   files. A file that already matches the image is left as it is, so the pass
   does nothing on a device that was never hand-edited. And a package you
   *upgraded* from the feed is newer than the image — reverting it would be a
   silent downgrade — so its files are kept too, and step 5 keeps the matching
   database record instead of the image's. That one needs a version compare
   (`apk version -t`, falling back to `sort -V`), because the overlay has the
   files in both cases and only the recorded version tells them apart,
4. merges `/etc/apk/world` the same way (image entries plus anything added on
   the overlay), and
5. merges the overlay's database with the image's: the image wins for every
   package it ships — unless the overlay records a *higher* version, in which
   case that record is kept so it still matches the files step 2 preserved —
   and packages installed from the feed are kept. It refuses the merge and
   keeps the overlay copy if the result would not parse.

The image change is tracked by `/etc/apk/.image_id` (an md5 of the image's
database); on an ordinary boot the hook returns immediately.

The gate matters: a whiteout is *also* how a legitimate `apk del` removes a file
the image ships, so healing on every boot would resurrect packages the user
uninstalled. Right after a flash there is no such ambiguity — the new image's
package set is authoritative.

> **No reboot is needed after `apk add`.** A package update goes through apk
> normally and takes effect immediately, exactly like upstream OpenWrt. The
> heal only exists because *this project* keeps the overlay across a firmware
> flash; it is part of the boot the flash already costs, not an extra one.

Check it with `logread -e apk-overlay-heal`, `apk info -W <file>` and
`ps w | grep led` (busybox `pgrep` truncates names to 15 characters, so
`pgrep modem-led-monitor` silently matches nothing).

### Adding a new package

A package that is new to the tree is invisible to the build until the scan
notices it, and the failure does not say so:

    make[1]: *** No rule to make target 'package/msm8916/<name>/compile'.  Stop.
    WARNING: your configuration is out of sync. Please run make menuconfig...

`include/scan.mk` builds the package list with
`grep 'call (Build/DefaultTargets|BuildPackage|KernelPackage)'` over every
`Makefile` — a text search, not a parse. A `luci.mk` package's only build call
lives *inside* `luci.mk`, so its `Makefile` must carry the trailing comment
line that makes it match:

    include $(TOPDIR)/feeds/luci/luci.mk

    # call BuildPackage - OpenWrt buildroot signature

Without it the directory is skipped in silence. A files-only package (no
`src/`) also needs an empty `Build/Compile` — otherwise the default rule runs
`make -C $(PKG_BUILD_DIR)` and fails with "No targets specified and no makefile
found" — and any `rc.d` symlink it wants must be created explicitly, because
nothing runs `default_postinst` at build time.

After adding one, refresh the scan and the config (`./build.sh package <name>`
does the sync; the container commands are):

    rm -f tmp/info/.files-packageinfo* tmp/info/.overrides-packageinfo* \
          tmp/.packageinfo tmp/.packagedeps
    make prepare-tmpinfo && make defconfig

`CONFIG_DEFAULT_<name>=y` comes from `DEFAULT_PACKAGES`; `CONFIG_PACKAGE_<name>=y`
only appears after the metadata has been regenerated, so run `defconfig` a
second time — the first pass is what writes the `DEFAULT_` symbol.

## Related docs

- [**Kernel-Modules.md**](Kernel-Modules.md) — the in-repo `kmod-*` drivers.
- [**Docs/Patches/README.md**](../Patches/README.md) — every kernel patch,
  including the driver changes these packages rely on.
- [**Docs/Modem Stability/**](../Modem%20Stability/) — the modem/DIAG tooling in
  context.
