# MF601STC_V02 — USB / Wi-Fi bring-up (headless boot)

Status: **PORT WORKS / SHIPPED IN 25.12.7-r1 AND THE 25.12.7-r2 SHARED-ROOTFS RELEASE** — board
bring-up, USB NCM/ACM, Wi-Fi AP, LCD dashboard, modem, battery and cpufreq
200/400/800 MHz all work. r2 aligns its kernel cmdline with every other board,
uses the shared `ra_start_rate=135` Wi-Fi default, adds RGB panel colour-order
migration, and includes the voice stack. See `MF601STC_V02_PORTING_PROGRESS.md`
T49–T52 for the r2 validation record. **Every board, including MF601, keeps the unit's own
stock `sbl1` and `rpm`**: `flash.sh --mode migrate` saves them before
repartitioning, writes them back, replaces only `tz`/`hyp`/`aboot`, and backs
up/restores the radio partitions. Latest bench check (2026-12-28): the unit ran 17 h 34 m with
`bootstatus=0`, zero panic/Oops/WARNING signatures in the current boot, and
live `sbl1`/`rpm` hashes matching the saved stock copies; the
hardware-verified `recovery-mf601stc-v02.img` (`4318bb32…`) is included in the
release assets. The rebuilt `25.12.7-r1` release was then installed on the
same bench unit with `sysupgrade -n` (stock `sbl1`/`rpm` untouched) and passed
boot + clean-reboot smoke checks with the 4.20 V charge target / 4.35 V design
ceiling (`HEALTH=Good`), compact 128×104 LCD layout, and `ip-full` installed
(T44). The historical incident record and earlier stability testing are kept
below unchanged (§19.4 records the 2026-12-28 updates). The first-boot-reset
root cause was the QCOM interconnect provider left enabled on the main-port
branch, see §17 and `MF601STC_V02_PORTING_PROGRESS.md`. This document records
every test run so the next session can resume without repeating work.

Build codename: `mf601stc-v02` · patch 889 (board DTS) + 890 (peripheral
carve-out). Branch: `test/mf601stc-v02`.

---

## 0. Board identity: this is a THWC MF601, not an HM-MIFIB-V18 variant

The PCB silk reads **`MF601STC_V02`** (with `Z8X 07-05`, `E465280 HF01 Z02
94V-0`, `13U00004A`). That is the **Tong Heng Wei Chuang MF601** LTE/Wi-Fi
dongle family, and upstream mainline already carries a device tree for it:

| Source | What it gives |
|---|---|
| `msm8916-mainline/linux` commit `08065d5` ("arm64: dts: qcom: msm8916-thwc-mf601xx: Add initial device tree", Yang Xiwen) | `msm8916-thwc-mf601xx.dtsi` + `msm8916-thwc-mf601sl-v7.dts`. Declares USB device/host, modem, SDHC, buttons, LEDs, UART as **working**. |
| `msm8916-mainline/linux` issue **#452** (2026-09-20) | Exactly this silk (`MF601STC_V02`) and the same `mdss_mdp.panel=1:spi:0:qcom,mdss_spi_st7735s_128128_cmd` cmdline match. Reporter: *"It boots and works fine (WiFi, USB, modem) using the generic-uf02 image, but the device actually has a physical display that isn't supported."* **The ST7735S panel GPIO map is still unpublished** — that gap is what patch 878/889 filled. |
| `PTHyperdrive/MF800-H907Pro` teardown | MSM8916-6VV, SK Hynix H9TQ32A4GTMC (4 GB eMMC + 512 MB LPDDR3), PM8916, WCN3620, WTR4905, SMMI S5643-11 PA. |
| `lk2nd` commit `ab827ab` (`msm8916-512mb-mtp.dts`) | The board matches `zhihe,various` / "Unknown 4G Modem Stick" (same cmdline as UFI_001B/C and UFI003_MB_V02). The shared node lists `edl`=GPIO37 (comment: UFI-001C only), `reset`=GPIO34 (active-low), `wps`=GPIO107 (active-low). On MF601 the real keys are RESET=GPIO34 and WPS=GPIO107 — see §15. |

Consequences for this port:

1. **The DTS base is wrong in one important way.** `msm8916-ufi.dtsi` enables
   `pm8916_usbin` and gives both `&usb` and `&usb_hs_phy` that extcon. Patch 889
   had overridden it — copied from the *mifid* port — to disable
   `pm8916_usbin` and feed the PHY `pm8916_charger` instead, plus
   `dr_mode = "peripheral"`. Upstream MF601 does the opposite:
   `pm8916_usbin` **okay**, `extcon = <&pm8916_usbin>`, `usb-role-switch`, and
   **no `dr_mode`**. That difference is now removed (see §11).
2. **The "USB ID on GPIO110" theory in §5 is wrong for this board.** On MF601,
   GPIO110 is the *battery red LED*, not a USB ID pin. GPIO38 (`exvbus`) may
   still be real, but it is no longer the leading hypothesis.
3. **The panel work is genuinely novel.** Upstream deliberately leaves the
   display disabled (`&gcc` drops `dsi_phy0` "to make sure that gcc probes with
   display disabled"), and issue #452 is still open for want of the pin map.
   Patch 878/889 already solved it here.
4. **Wi-Fi is WCN3620**, and `msm8916-ufi.dtsi` already sets
   `&wcnss_iris { compatible = "qcom,wcn3620"; }`, so that part matches.

**On-device state at time of writing (2026-12-04):** preinit is confirmed
working; the box reaches `procd: - init -` and then stalls before the first
init script paints anything. A second diagnostic build (rcS script logging +
a 90 s post-boot status dump) was started to name the stalling service. The
unit is hung and needs a power-cycle to reach fastboot again.

---

## 1. The symptom

| | |
|---|---|
| USB | No gadget on the host. `lsusb` shows nothing but root hubs; `fastboot devices` empty after boot. |
| Network | No reply on `192.168.8.1` or `192.168.10.1`. |
| LCD | Kernel log renders through `procd: - init -` at ~14.8 s, then the screen stays static (no logo, no dashboard). |
| Recovery (RAM) | Boots and reaches its own `/init`; gadget **binds** but the host still sees nothing. |

**The boot is not stuck in preinit.** An earlier run froze the LCD at
`[3.579777] init: - preinit -`, but that was an artifact (§4): with the
instrumented image the log shows preinit finishing and procd starting at
`[14.6]`:

```
[   14.609535] procd: - watchdog -
[   14.610762] procd: - ubus -
[   14.772377] procd: - init -
```

Immediately **before** that there is a kernel warning trace whose header has
scrolled off the 128 px panel; only its tail is visible:

```
...iler+0xc0/0xe0
...plot_64_sync+0x14c/0x150
[   14.304478] ---[ end trace 0000000000000000 ]---
```

The warning header (file:line and the top frames) has **not** been read yet.

After `procd: - init -` nothing else is printed and nothing starts: no boot
splash (`S20lcd-logo`), no dashboard (`S96lcd-dashboard`), no USB gadget
(`S99usb-gadget`), and never `procd: - init complete -`. About 60 s later the
**PMIC watchdog resets the SoC**; lk2nd's 3-strike counter then lands the unit
in fastboot.

The kernel log ends at the preinit hand-off:

```
[14.735569] MIFID-DBG: hook-begin run_init
[14.743860] MIFID-DBG: hook-end run_init rc=1     <-- benign, see §4
[14.760978] procd: - early -
[14.763662] procd: - watchdog -
[14.767104] procd: Watchdog has previously reset the system
```

Test unit: lk2nd fastboot serial `fe41ca7`, `product: lk1st-msm8916`.
A second, identical board is kept **Android-only** as the ground-truth reference.

---

## 2. Test matrix (2026-12-03 / 12-04)

All OpenWrt runs below were flashed with `flash.sh --mode update` or `fastboot
flash`, then rebooted. "No USB" means no device on the bus for ≥ 100 s.

| # | Image | eMMC mode | Result |
|---|---|---|---|
| 1 | **r9** (`mifib-v12` build, boot 6462 KB / rootfs 27191 KB) | DDR52 (inherited) | No USB / no network after ~115 s. **FAIL** |
| 2 | r10-era V18-3000 image (pre-HS200) | DDR52 | No USB after ~110 s. **FAIL** |
| 3 | HEAD v18-3000 (patches 889 + 890) | DDR52 | No USB. **FAIL** |
| 4 | v18-3000 + HS200 (`mmc-hs200-1_8v`, `max-frequency = <150000000>`) | HS200 @ 100 MHz (clock table floors 150 → 100 MHz) | No USB / no network. **FAIL** |
| 5 | **Recovery initramfs** (`recovery-mifib-v18-3000.img`, `fastboot boot`, RAM only) | n/a (no eMMC rootfs) | Boots. `mmcblk0rpmb: mmc0:0001 H4G2a 4.0 MiB`; `configfs-gadget.g1 gadget.0: HOST MAC 02:1d:6b:00:00:02` / `MAC 02:1d:6b:00:00:01` at 3.37 s. **Gadget binds, host never enumerates.** |
| 6 | **Android** spare unit (rooted, `debugfs`) | HS200 SDR200 @ 177.77 MHz | Works. Reference values below. |

The HS200 DTB was verified in the shipped image:
`mmc-hs200-1_8v` present and `max-frequency = 0x8f0d180` (150 MHz) in
`image-msm8916-generic-mifib-v18-3000.dtb`.

### Android ground truth (unit `30a7b8a4`, root)

```
mmc0: new HS200 MMC card
timing spec: 8 (mmc high-speed SDR200)   max_clock 177770000   clk_delay 8
32-bit ADMA                              no vqmmc/vmmc regulator found
eMMC: H4G2a, 3.64 GiB, cid 90014a4834473261110230a7b8a46500
regulator: LDO5 (VCCQ) = 1800000 uV   LDO8 (VCC) = 2900000 uV
```

> `ios` prints "signal voltage: 0 (3.30 V)" on this downstream kernel — that
> field is stale. The authoritative `regulator` debugfs values above are
> **identical** to OpenWrt's (L5 = 1.8 V, L8 = 2.9 V).

---

## 3. What is ruled out

1. **A recent regression.** r9, the r10-era V18 image and current HEAD all fail
   identically, while the RAM initramfs boots. The fault is common to every
   version, not introduced by patches 889/890.
2. **eMMC supply voltage.** LDO5/LDO8 are byte-identical between Android and
   OpenWrt (1.8 V / 2.9 V).
3. **eMMC timing mode as the sole cause.** Untuned DDR52, untuned high-speed
   and tuned HS200 all fail. HS200 changed nothing.
4. **eMMC read failure.** The squashfs rootfs on `mmcblk0p14` mounts, `/sbin/init`
   runs, and the recovery kernel probes the same part (`H4G2a`) fine.
5. **`mmc-ddr-1_8v` presence.** The r9 `mifib-v12` DTB also carries it.
6. **`usb-role-switch` blocking the role.** Chipidea starts the gadget role
   regardless: `ci_get_role()` returns `CI_ROLE_GADGET` for `dr_mode =
   "peripheral"`, then `ci_role_start()` runs at probe. The role switch is not
   the gate.
7. **`role-switch-default-mode`.** Only `dwc3` reads that property; chipidea
   ignores it. Adding it would be a no-op.
8. **A DTS USB difference vs the working V12.** V12 uses the *identical* block
   (`dr_mode = "peripheral"; extcon = <&pm8916_charger>;` on both `&usb` and
   `&usb_hs_phy`) and its USB works.
9. **devtmpfs for the USB failure.** The gadget binds on the recovery boot, so
   the UDC/PHY probe path is alive.

---

## 4. The important new finding: the LCD "freeze" is partly an illusion

The kernel is built **without `CONFIG_DEVTMPFS`**. `/dev` is a tmpfs that mdev
fills from `/sys`, so during preinit **`/dev/tty0` does not exist**. Every
`echo ... > /dev/tty0` that preinit makes (e.g. the "Press the [f] key" banner
in `30_failsafe_wait`) is silently written to a *regular file*, never to the
panel.

Consequence: the screen stopping at `init: - preinit -` does **not** prove the
boot is stuck there — preinit may be running invisibly. Any instrumentation
must write to `/dev/kmsg` (with the node created explicitly):

```sh
[ -c /dev/kmsg ] || mknod /dev/kmsg c 1 11
echo "marker" > /dev/kmsg
```

The production cmdline already carries `ignore_loglevel console=tty0`, so
`/dev/kmsg` writes do render on the LCD.

`MIFID-DBG: hook-end run_init rc=1` is **benign**: `run_init` is only the last
preinit hook (`preinit_ip_deconfig`), whose `[ -n "$pi_ifname" ] && ...`
returns 1 when there is no preinit interface. It is the preinit child's exit
status, not a failure — procd (PID 1) continues normally.

---

## 5. USB hypothesis (⚠ conditional — see §8)

> **Read §8 first.** rcS never runs while procd is stalled in `STATE_EARLY`, so
> the gadget script never executes. The theory below only becomes testable once
> procd reaches rcS; the "no USB" symptom may be entirely downstream.

`drivers/phy/qualcomm/phy-qcom-usb-hs.c`:

* `power_on()` reads `extcon_get_state(EXTCON_USB)` and drives
  `ULPI_MISC_A_VBUSVLDEXT` accordingly.
* `set_mode()` sets `ULPI_MISC_A_VBUSVLDEXTSEL` when an extcon is present.

So with an extcon bound, the PHY trusts the **external VBUS valid** signal. If
`pm8916_lbc` never reports `EXTCON_USB` (its `PM8916_LBC_USB_USBIN_VALID` bit
stays clear), the PHY sees no session → no D+ pull-up → **the gadget binds in
software but the host never enumerates**. That is exactly test #5.

Why the charger might not see VBUS on this board — not yet measured. The vendor
DTB carries hardware the mainline port does not model:

```dts
qcom,hsusb-otg-mode   = <3>;        /* OTG, not plain peripheral */
qcom,dp-manual-pullup;              /* explicit D+ pull-up control */
qcom,usbid-gpio       = <&tlmm 110 0>;
qcom,exvbus_gpio      = <&tlmm  38 0>;
/* pinctrl group "exotg_vbus_gpio" drives TLMM pin 38 as an output */
```

GPIO 38 ("external OTG VBUS") is a candidate for a VBUS switch/gate that the
mainline driver never asserts. This is a hypothesis, not a conclusion.

---

## 6. Instrumentation added (temporary — remove before shipping)

| File | What it does |
|---|---|
| `msm89xx/base-files/lib/preinit/00_mifid_diag` | Creates `/dev/kmsg` and `/dev/tty0`; redefines `boot_run_hook()` to log `hook-begin <fn>` / `hook-end <fn> rc=` for every preinit hook; dumps UDC, extcon, `power_supply`, `mmcblk0` size, **`/etc/inittab`, the `/etc/rc.d` listing and whether `/etc/rc.common` carries the marker**. A detached **pager** then re-wraps the previous boot's pstore log to the real fbcon geometry and shows it **one screen per 5 s**, looping, with a `P<n>/<total>` header. |
| `msm89xx/base-files/etc/rc.common` | Two added lines log `RCS-BEGIN <script> <action>` to `/dev/kmsg` for **every** init script, so the LCD shows exactly how far rcS gets. |
| `msm89xx/base-files/etc/init.d/mifid-marker` + `etc/rc.d/S00mifid-marker` | Plain `#!/bin/sh` script (no `rc.common` dependency) that logs `MIFID-RCS: S00 marker reached`. Proves whether procd's built-in rcS reaches `/etc/rc.d` at all. |
| `msm89xx/recovery/irfs/init` | Adds `diag_dump pre` and `diag_dump post-udc` (same fields) via `say()` → `/dev/kmsg`. |

How to read it: **the last `hook-begin` without a matching `hook-end` names the
preinit function that blocks; if `MIFID-RCS: S00 marker reached` never appears,
procd never queued any rcS script (the problem is in `STATE_INIT`/inittab, not
in a service).**

### The pager (2026-12-04)

An 8-line, 16-column panel cannot show a kernel trace, so the pager pages the
**previous** boot's log out of pstore instead:

* source: `/sys/fs/pstore/console-ramoops-0` (see §8), **filtered to this
  bring-up** — `usb|ci_hdrc|chipidea|ulpi|extcon|vbus|otg|gadget|udc|configfs|
  dwc3|phy|wcnss|wcn36|wlan|wifi|rpmsg|remoteproc|pil_|mdt|smd|regulator|
  warning:|bug:|call trace|oops|panic|fail|error|timeout`. If nothing matches,
  it falls back to the warning block and then to the last 40 lines, so the
  screen is never blank for no reason;
* the `[  123.456789] ` timestamp prefix is stripped, tabs flattened, and the
  text re-wrapped to the console width with `awk` (`fold` is not in this
  busybox);
* geometry comes from the kernel's own banner — `Console: switching to colour
  frame buffer device WxH` — so a page is exactly `ROWS-1` text lines plus a
  `P<n>/<total> <PID1-state>` header, i.e. one screen;
* writes go to **`/dev/tty0`, not `/dev/kmsg`**: a `/dev/kmsg` write is
  timestamped by the kernel and that prefix alone would consume a 16-column
  line;
* 5 s per page, looping, so the operator can photograph every page in order and
  the header gives the ordering even if a page is missed;
* the LCD backlight is toggled every 3 s by a **separate** child that starts
  before anything else and does not depend on pstore or `/dev/tty0` — it is the
  console-independent liveness signal. It previously sat after the pstore
  check, so an empty pstore killed the blink too; that ordering is fixed.

Note: `/dev` is swapped by procd's coldplug, so the pager re-creates
`/dev/tty0` (`c 4 0`) at the top of every page.

Recovery image for a one-shot diagnostic boot (production kernel + diagnostic
initramfs, cmdline patched for the LCD):

```sh
./build-recovery.sh mf601stc-v02          # writes msm89xx/recovery/mf601stc-v02.img
# then patch the 512-byte cmdline at offset 0x40 to add: console=tty0
fastboot boot /tmp/rec_diag_lcd.img
```

---

## 7. Wi-Fi status

Wi-Fi has **not** been tested independently — it was never reachable because
the board does not complete a normal boot, and the bench host has only one
WLAN adapter so the recovery AP cannot be joined while staying online.

What is known:

* `wcn36xx`, `mac80211`, `cfg80211`, `compat`, `qcom_wcnss_pil`,
  `qcom_common`, `qcom_pil_info`, `mdt_loader` are built as **modules** and are
  present in both the rootfs and the recovery initramfs.
* The recovery `/init` loads them in dependency order and tries to start
  hostapd on `wlan0`; we never saw the banner that follows, so module load or
  WCNSS firmware bring-up may also be stalling.
* The WCNSS node is `status = "okay"` in the board DTB (inherited from
  `msm8916-ufi.dtsi`).

Wi-Fi cannot be closed out until userspace runs; treat it as blocked on §5/§6.

---

## 8. Where procd stops (read from the procd source, 2026-12-04)

`/etc/init.d/rcS` being absent is a **red herring**. procd's `sysinit` handler
(`inittab.c:runrc`) does not exec that path — it only splits the inittab line
into argv and calls the **built-in** `rcS(argv[1], argv[2])`, i.e.
`rcS("S", "boot")`. `rcS.c` then globs `/etc/rc.d/S*` and runs each script as
`<script> boot`, one at a time (`max_running_tasks = 1`).

The state machine (`state.c`) is:

```
STATE_EARLY   -> coldplug                       "- early -"
STATE_UBUS    -> watchdog_init, start ubusd     "- ubus -"
STATE_INIT    -> parse /etc/inittab
                 run respawn/askconsole/askfirst/sysinit
                 sysinit -> runrc -> rcS("S","boot", rcdone)
STATE_RUNNING -> only entered from rcdone()      "- init complete -"
```

`procd_state_next()` (which prints `- init complete -`) is reached **only** via
`rcdone()`, and `rcdone()` is the runqueue's empty callback. So procd stays in
`STATE_INIT` forever if the `sysinit` action never queues any script.

Observed: `- init -` prints, no `RCS-BEGIN`, no `- init complete -`. That means
either

* `/etc/inittab` is unreadable/unmatched at runtime → no `sysinit` action → no
  `rcdone` (procd `ERROR`s and returns, leaving the queue empty but unarmed), or
* the `sysinit` action ran but `rcS` queued zero scripts (glob miss).

Both are now instrumented: the preinit dump prints `/etc/inittab`, the
`/etc/rc.d` listing and whether `/etc/rc.common` carries the marker, and a
plain `S00mifid-marker` (no `rc.common` dependency) logs to `/dev/kmsg` if the
runqueue reaches `/etc/rc.d` at all.

The boot order is:

```
S00mifid-marker → S20lcd-logo → S20sim-select → S60uf896-modem-online
→ S61imsdcm → S94ims-profile → S94pwrkey-monitor → S95lcd-control
→ S96lcd-dashboard → S97hfp-ag → S97himi-ok → S97ims-profile-watch
→ S98sim-hotplug → S99recovery-bootcount → S99ufi-voiced → S99usb-gadget
→ S99usb-gadget-probe
```

Checked and cleared:

* `S20sim-select` exits unless the board is `jz02`.
* `S60uf896-modem-online` returns immediately unless the board is `*uf896*`.
* `S94ims-profile` is synchronous and can wait up to 60 s for `/dev/wwan0qmi0`,
  but it runs *after* `S00`/`S20`, so it cannot explain the missing marker.

### Why the stop point moves between boots — `procd_coldplug()`

`STATE_EARLY` runs `procd_coldplug()` (`plug/coldplug.c:44`), which is not the
harmless device-node pass it looks like:

```c
umount2("/dev/pts", MNT_DETACH);
umount2("/dev/", MNT_DETACH);
mount("tmpfs", "/dev", "tmpfs", ..., "mode=0755,size=512K");
mknod("/dev/null", S_IFCHR | 0666, makedev(1, 3));   /* only this node */
mkdir("/dev/pts", 0755);
mount("devpts", "/dev/pts", "devpts", ...);
...
udevtrigger.pid = fork();  execvp("udevtrigger", argv);
uloop_process_add(&udevtrigger);          /* callback on child exit */
```

Two consequences, both of which we hit:

1. **`/dev/kmsg` is destroyed** a few seconds after preinit, because `/dev` is
   replaced by a bare 512 KB tmpfs. Every later `echo > /dev/kmsg` — the
   `RCS-BEGIN` lines, the `S00` marker, the `late-*` dump — silently writes
   nowhere. This is why none of that instrumentation ever appeared on the LCD.
2. **procd does not advance to `STATE_UBUS` until the `udevtrigger` child
   exits** and a 500 ms `HOTPLUG_WAIT` timer expires (`hotplug_last_event()`).
   If that child never exits, procd sits in `STATE_EARLY` forever: no
   `- ubus -`, no `- init -`, no rcS, no services.

This also explains the **variable stop point** between boots: one boot reached
`- ubus -` and `- init -` (photo 31), another stopped immediately after
`- watchdog -` (photo 33). A fixed missing file cannot do that; a race in the
coldplug/udevtrigger hand-off can.

**Reframing:** `S99usb-gadget`, `S96lcd-dashboard` and the Wi-Fi stack all live
in rcS. If rcS never runs, "no USB, no dashboard, no Wi-Fi" is *one* symptom,
not three. §5's PHY/extcon theory is therefore **not yet established** — it may
be entirely downstream of this stall.

### Watchdog reset chain

The `/sbin/init` wrapper opens `/dev/watchdog` (60 s) at `- watchdog -`, hands
the fd to procd, and procd re-opens it in `STATE_UBUS`. When procd stops
advancing, nothing pets it, so the PMIC resets the SoC after ~60 s — that is the
~80 s "self reboot into fastboot" observed. `procd: Watchdog has previously
reset the system` is procd reporting exactly that on the next boot.

**Correction (2026-12-04):** `watchdog_open()` is **single-open**
(`drivers/watchdog/watchdog_dev.c:879`, `test_and_set_bit(_WDOG_DEV_OPEN)` →
`-EBUSY`), so a second opener cannot pet it. And `watchdog_release()` **stops**
the watchdog when `WDIOF_MAGICCLOSE` is not advertised — so a stray open/close
can silently disarm the timer. Do not poke `/dev/watchdog` from diagnostics.

The keepalive itself is `watchdog_timeout_cb`, a **userspace `uloop` timer**
(`watchdog.c`) that pings and re-arms itself every `wdt_frequency` seconds. That
gives a useful liveness probe: if the unit hangs and **never** resets, the
kernel and the wrapper's userspace are still running — otherwise the 60 s timer
would have fired. The 2026-12-04 heartbeat boot did exactly that (no reset for
5+ min), so the kernel was alive and only the panel stopped updating.

**Operational consequence:** because the wrapper keeps petting while it waits
for `/etc/preinit`, a hang *inside preinit* is permanent. The watchdog never
fires, the 3-strike failover never runs, and the unit does **not** return to
fastboot on its own — it needs a power-cycle. Only a dead kernel (or a dead
wrapper) trips the reset path.

### pstore — the previous boot's log survives

The board DTS already reserves a ramoops zone, and the kernel has
`CONFIG_PSTORE_RAM=y`, `CONFIG_PSTORE_CONSOLE=y`, `CONFIG_PSTORE_PMSG=y`:

```dts
ramoops@8db00000 {
	reg = <0x0 0x8db00000 0x0 0x00100000>;
	record-size  = <0x00040000>;
	console-size = <0x00040000>;
	pmsg-size    = <0x00040000>;
	ecc-size     = <16>;
};
```

So **the complete kernel console log of the previous boot is readable on the
next boot** at `/sys/fs/pstore/console-ramoops-0`, no mount required. This is
how the WARNING header that scrolled off the 8-line panel can be recovered —
grep it for `warning:`/`bug:` and print just the `at <file>:<line>` part.

### The 7.7 s WARN (photo 35, 2026-12-04)
```
do_el0_svc+0x18/0x20
el0_svc+0x18/0x6..
el0t_64_sync_handler+0xc0/0xe0
el0t_64_sync+0x14c/0x150
[ 7.711041] ---[ end trace 0000000000000000 ]---
```

A WARN triggered by a **userspace syscall** during preinit (preinit runs
~4.1–14.7 s, so 7.7 s is inside `30_failsafe_wait`'s 7 s sleep). Only the tail
is visible; the header and the frames above it scrolled off. A WARN alone does
not hang a kernel, so this is likely a symptom, not the stall — but its
`file:line` is still worth having, hence the pstore dump.

### Photo 37 — preinit reached 14.17 s and stopped in `preinit_apk_overlay_heal`

The panel showed the hook trace cleanly:

```
hook-end do_urandom_seed rc=1          (benign: no seed file)
[14.169] hook-end do_config_generate rc=0
[14.175] hook-begin preinit_apk_overlay_heal   <-- nothing after
```

`preinit_apk_overlay_heal` runs `/usr/sbin/apk-overlay-heal --boot`, which scans
`/overlay/upper`, drops stale kmods, and merges the apk database and world — all
unrelated to USB or Wi-Fi, but a plausible place to stall on a preserved overlay
after a flash.

**Tested and refuted (2026-12-04):** `85_apk_overlay_heal` was made a no-op
(`MIFID-DBG: apk-overlay-heal SKIPPED (diagnostic)`) and the image rebuilt,
flashed and booted. **No USB after 2 minutes**, exactly as before. So the hook
is not the blocker — like the 7.7 s WARN, it is most likely just where the panel
stopped rendering.

Also note the stop points seen so far are all different — 4.22 s, 7.71 s,
14.18 s, and (earlier builds) procd's `- init -` at 14.7 s. A stall caused by a
specific script would land at a fixed point; this spread points at the **panel /
fbcon output path dying at a variable time**, not at a particular hook.

## 9. Next steps (in order)

1. **Watch the LCD backlight.** It is toggled every 5 s by the heartbeat,
   independently of the panel's SPI/fbcon path. Blinking ⇒ kernel + userspace
   alive and the panel output is the only casualty; steady ⇒ the heartbeat
   never ran, and the stall is before/at preinit_main.
2. **Read `MIFID-PS`** — the previous boot's WARNING header as
   `at <file>:<line>`. That names the code path behind the 7.7 s trace.
3. **Read `MIFID-HB p1=<state>/<wchan> sys=<nr>`**:
   * `p1=S/do_wait` + a live `udevtrigger` in the task list → coldplug's child
     never exits (see §8).
   * `p1=S/poll_schedule_timeout` → procd is idle in `uloop`, waiting on an
     event that never arrives.
   * `t=` advancing with `p1=R` → not a wait; a kernel fault is more likely.
4. If coldplug is confirmed, the cheapest experiment is to make
   `udevtrigger` unnecessary: ship a stub `/sbin/udevtrigger` that exits 0
   immediately, or pre-create the nodes it would create. Either one lets procd
   reach rcS and tells us whether the rest of the boot is sound.
5. Then read the `MIFID-RCS`/`RCS-BEGIN` sequence: the last one names the
   stalling service. `S94ims-profile` can wait 60 s for `/dev/wwan0qmi0`; it
   runs before the dashboard and gadget, so it may need to be backgrounded.
6. Once rcS completes, check whether the gadget enumerates. Only then does
   §5's PHY/extcon theory become testable.
7. Only after USB works: validate Wi-Fi (WCNSS firmware load, `wlan0`, hostapd).

### Getting bytes off the board

**Solved 2026-12-04 — full oopses are now captured over USB device mode.** The
`50_usb_console` preinit hook binds a CDC-ACM gadget and runs
`cat /dev/kmsg > /dev/ttyGS0`; `/dev/kmsg` replays the ring buffer from the
start, so an oops that fired at 4.16 s is still present when the gadget binds
at 11.77 s. A host-side loop re-opens `/dev/ttyACM0` because the port vanishes
whenever procd coldplugs `/dev`. The complete method, pitfalls and decoding
steps are in **[`Docs/HEADLESS_OOPS_CAPTURE.md`](../HEADLESS_OOPS_CAPTURE.md)**.

Two constraints:

* The gadget only appears if the boot survives to `preinit_main` position 50,
  i.e. past `preinit_ip`. When the crash happens before that, the panel and
  pstore remain the only channels.
* `fastboot reboot` / `fastboot boot` leave the USB PHY driven by the
  bootloader, so a **cold boot (unplug/replug) is mandatory** before any
  capture.

pstore is *not* a reliable channel on this board: it needs a warm reset, and
the board has no battery, so every recovery unplug loses DRAM. EDL
(`05c6:90b4`) remains the last-resort channel.

## 10. Reproduce a build

```sh
git checkout test/mf601stc-v02
./build.sh build mf601stc-v02
# boot  : openwrt/bin/targets/msm89xx/msm8916/*v18-3000-squashfs-boot.img
# rootfs: openwrt/bin/targets/msm89xx/msm8916/*v18-3000-squashfs-system.img
```

A base-files-only change rebuilds in ~4 min; a DTS change recompiles the kernel
(~20 min).

## 11. 2026-12-04 — MF601 USB extcon test

Patch 889's USB block was replaced with the upstream MF601 wiring:

```dts
&pm8916_usbin  { status = "okay"; };
&pm8916_charger { status = "disabled"; };
&usb          { extcon = <&pm8916_usbin>; usb-role-switch; };
&usb_hs_phy   { extcon = <&pm8916_usbin>; };
&pm8916_bms   { status = "disabled"; };
```

`pm8916_usbin` and `pm8916_charger` both claim SPMI `0x1300` and the VBUS
interrupt, so enabling one means disabling the other. The charger and the gauge
are therefore off for this test; **restore them once USB is confirmed**, either
by keeping `pm8916_usbin` and moving the battery to a `simple-battery` +
userspace gauge, or by finding out why the charger's extcon never reports
`EXTCON_USB`.

Also added, both temporary:

* `msm89xx/base-files/lib/preinit/01_usb_console` — binds the gadget (ACM +
  NCM) from the **first** `preinit_main` hook, in a detached subshell so preinit
  is never delayed. This is the first test of "normal power-on boot + early
  gadget bind": the only previous "gadget binds, host never enumerates" run
  (test #5) used `fastboot boot`, i.e. after the bootloader had already driven
  the PHY.
* `00_mifid_diag` now paints a `LIVE-USB` page first:
  `X<extcon>=<state>`, `P<power_supply>=<online><status>`, `UDC=`, `ST=` (the
  UDC state). One photo of that page says whether the PMIC sees VBUS.

Pass criterion: `lsusb` shows `1d6b:0104`, and `fastboot devices` stays empty
(the gadget is bound, not the bootloader). If it enumerates, SSH is at
`root@192.168.10.1` with no password and the ACM console is `/dev/ttyACM0`.

## 12. Result — USB fixed; the early death is a floating button pin

**USB device mode works with the MF601 extcon.** The board enumerated as
`1d6b:0104 Multifunction Composite Gadget` (`Product: OpenWrt Preinit`), with
`cdc_acm` → `/dev/ttyACM0` and `cdc_ncm` → `enu1i2`, carrier up. A root shell
came up over ACM (`msm8916-openwrt 25.12.6-r10` banner), and `192.168.10.1`
answered ICMP. `dropbear` started (`rc=0`). So the whole "no USB" family is
closed: it was the extcon, exactly as §11 predicted.

What remains is a **separate early-death bug**, and it is not the same thing:

| Observation | Value |
|---|---|
| Panic (photo 38) | `[3.599251] init: - preinit -` → `[3.605298] Kernel panic - not syncing: Attempted to kill init! exitcode=0x0000000b` |
| `0xb` | signal 11, **SIGSEGV in PID 1** (`/sbin/init`, procd's `initd`) |
| Freeze (photo 39) | last line `[4.167316] MIFID-DBG: hook-begin preinit_ip`, nothing after |
| Healthy boots | gadget binds at uptime ~17 s, then the board dies at 19–34 s |
| Reset | PMIC watchdog at ~61 s (nothing pets it), then lk2nd 3-strike → fastboot |
| pstore | **empty** — ramoops does not register on this board despite `compatible = "ramoops"`, so there is no post-mortem log |

`initd` runs `kmodloader /etc/modules-boot.d/` **before** preinit. That
directory contains ten entries, and the recovery initramfs loads none of them —
which is why the same kernel in recovery is rock stable. One of them is
`30-gpio-button-hotplug`.

**Root cause found:** `button-default-state` configured only `gpio34`, but the
WPS key is on **GPIO107** (`&{/gpio-keys}/key-key-wps`, active-low). An
unconfigured button pin floats; `gpio-button-hotplug` arms it and the resulting
interrupt storm starves the CPU, which matches the variable stop points (3.6 s,
4.2 s, 19 s, 34 s) and the console dying mid-line. Upstream
`msm8916-thwc-mf601xx.dtsi` biases both pins together
(`pins = "gpio34", "gpio107"; bias-pull-up;`) — patch 889 only did gpio34.

Fix applied: `&button_default { pins = "gpio34", "gpio107"; bias-pull-up; };`

Also note for later: the pager was **disabled** (`#boot_hook_add preinit_main
mifid_pager` in `00_mifid_diag`), because repainting `/dev/tty0` every 5 s was
overwriting the panic text that is now the only late-boot evidence on the LCD.
`01_usb_console` now also streams `/dev/kmsg` to the ACM port, so a panic that
happens after the gadget is up is captured on the host.



---

## 13. 2026-12-04 — the oops is a wild jump, not a pointer bug

The gpio107 bias fix did **not** close the failure. With the USB capture
method (§8, `Docs/HEADLESS_OOPS_CAPTURE.md`) a complete oops was finally read
from the board on a `nokaslr` cold boot:

```text
Unable to handle kernel paging request at virtual address ffff800082334590
ESR = 0x0000000096000007   FSC = 0x07: level 3 translation fault
pte = 0000000000000000
Internal error: Oops: 0000000096000007 [#1] PREEMPT SMP
Modules linked in: gpio_button_hotplug(O)
CPU: 1 PID: 124 Comm: board_detect
pc : exit_signals+0xe8/0x18c
lr : do_signal+0xfc/0xcb4
sp : ffff800082333d10
Call trace:
 exit_signals+0xe8
 do_notify_resume+0xd0
 el0_svc+0x44
 el0t_64_sync_handler+0xc0
 el0t_64_sync+0x14c
```

What it means:

* `lr = do_signal+0xfc` is the instruction after `bl get_signal` at
  `do_signal+0xf8`, so execution was inside `get_signal()` and then entered
  `exit_signals+0xe8` **without a call**. `exit_signals` is not reachable from
  `get_signal`; this is a wild jump into the middle of an unrelated function.
* `x19` still held `get_signal()`'s stack-local `&ksig`. `exit_signals` treats
  `x19` as a `task_struct *` and loads `[x19+0x6e0]`, which lands past the top
  of the 16 KiB vmap stack → guard page → `pte=0`. The zero PTE is the guard
  page working as designed, not page-table corruption.
* The oops is **recoverable**: `hook-end preinit_ip rc=1`, and the boot went on
  to `run_init` at 14.2 s.
* An earlier boot produced the same class of fault in
  `net_dim_get_def_tx_moderation+0x28` from `do_sys_openat2`, with `x1 = 0`.
  That function's own prologue derives `x1` from `x0`, so `x1 = 0` is
  impossible legitimately. Two different wild jumps on two boots ⇒ random
  control-flow corruption.

Still ruled out: reserved-memory overlap (the map is clean, §2), eMMC timing
(HS200 changes nothing, test #4), `console=tty0` (the working `mifid` board uses
the identical cmdline), and the boot image header.

Remaining suspects, in order: the SPI3 ST7735S panel (the only new continuous
DMA path on this board, active from 2.55 s — `spi@78b7000`, channels 8/9 of the
BLSP1 BAM at `0x7884000`), `gpio_button_hotplug` (the only out-of-tree module
loaded), and bad RAM (the recovery initramfs uses far less memory and is
stable). Test by disabling `spi@78b7000`, then `gpio-keys`, then booting with
`mem=256M`.

Captured artifacts: `scratch/mf601/boot-nokaslr-2026-12-04.log` (8355 lines),
`scratch/mf601/oops-exit_signals-2026-12-04.txt`.

---

## 14. 2026-12-04 — stock-Android reference measurements

A second, identical unit runs the vendor's stock Android 4.4.4 and works
end-to-end. It was measured read-only (adb port-forward + ssh, see
[the comparison doc](MF601STC_V02_ANDROID_VS_OPENWRT.md)) to separate
"hardware is broken" from "our software config is wrong".

Headline results:

* **The hardware is good.** Same eMMC part (`H4G2a`, serial `0x30a7b8a4`),
  and Android runs it in **HS200 at 177 770 000 Hz** — *faster* than our
  `max-frequency = <150000000>`. So HS200 is supported and is **not** the
  cause. (Consistent with the earlier HS200 test showing no change.)
* The eMMC timeout in §13 is therefore a **victim**, not the trigger: the
  `nokaslr` and `spi3off-nokaslr` 4-CPU boots have zero mmc errors and still
  oops.
* **CPU/rail is the live asymmetry.** Android runs the A53 through the
  downstream `msm` cpufreq driver with `8916_s2` at **1.05 V** and a PLL that
  can reach 998.4 MHz. Our kernel logs `cpu cpu0: Failed to set OPP config`
  twice, so **cpufreq never registers** — no DVFS at all, at 4 cores. If the
  rail sits at the 533 MHz operating point while the cores run at the 998.4 MHz
  PLL rate, that is an undervolt, which matches every symptom (SMP-only,
  page-granularity reuse, recoverable oops, userspace SIGSEGV/SIGBUS).
* Both stacks log an OPP-table failure (`rc=-22`); Android survives it because
  its cpufreq driver has its own table. Ours does not.
* PSCI: firmware refuses PC mode (`-3`) yet the kernel uses OSI mode with
  PC-encoded `arm,psci-suspend-param` values. Real, but `cpuidle.off=1` still
  hangs, so idle is not the corruption trigger.

**Panel offsets are unverified on MF601.** The shared `sitronix,st7735s-128128`
config in patch 878 uses `left_offset = 2, top_offset = 1`, measured on
HM-MIFIB-V18 hardware. MF601 inherits those values; its own glass boundaries
have not been measured (the vendor writes the full 132x132 window, so its
sequence does not reveal them). If MF601 later shows a shifted or clipped image,
add a dedicated compatible/variant with measured offsets — see
[the comparison doc §8.2](MF601STC_V02_ANDROID_VS_OPENWRT.md).

Full tables, raw register dumps and the tuning list:
**[MF601STC_V02_ANDROID_VS_OPENWRT.md](MF601STC_V02_ANDROID_VS_OPENWRT.md)**.

---

## 15. Hardware EDL entry and board test pads (researched 2026-12-16)

There is **no dedicated pad silkscreened "EDL"** on the MF601STC_V02 PCB.
The entry methods are:

### 15.1 Hardware PBL EDL — short D+ (DP) to GND (bootloader-independent)

This is the only method that works with a dead or non-enumerating bootloader.
The MSM8916 PBL samples USB D+ at power-on; pulling D+ low forces the ROM code
into EDL (`05c6:9008`) instead of booting `sbl1`/`aboot`.

On the component side of the MF601STC_V02 (SIM/shield side), immediately to the
left of the micro-USB receptacle, the PCB exposes three gold test pads
silkscreened **`VBUS`**, **`DM`**, **`DP`** (visible in the
[`PTHyperdrive/MF800-H907Pro`](https://github.com/PTHyperdrive/MF800-H907Pro)
board photos of the identical `MF601STC_V02` silk). `DM` and `DP` are a
side-by-side pair; `DP` is the right-hand pad, closest to the connector.

Procedure:

1. Unplug USB. Short the **`DP`** pad to the **micro-USB metal shell (GND)**
   with fine tweezers — do **not** touch `VBUS`.
2. Plug USB into the host while holding the short for ~3 s, then release.
3. The host should enumerate `05c6:9008` (Qualcomm HS-USB QDLoader 9008).

Equivalent without opening the case: short D+ to GND on a USB cable/connector —
USB-A: green (D+) to black (GND), i.e. pins 3–4; micro-USB: pin 3 (D+) to pin 5
(GND) (pin 4 is ID, not GND). This D+/GND method is the standard MSM8916 /
410-dongle hardware EDL trigger (confirmed on UZ801 v3.2, SP970 and UFI
boards); it is **not** explicitly reported for MF601STC_V02 yet, so treat it as
expected-but-unverified on this exact silk. The board's labeled `DP`/`DM` pads
make it the lowest-risk physical entry to try.

**Confirmed PBL-level `FORCE_USB_BOOT` test-pad method (2026-12-22 hardware
test on a hard-bricked unit):** disconnect battery and USB for ~5 s, then
bridge the **middle-top unmarked square pad** next to the `TX`/`RX`/`RES` edge
pads (`FORCE_USB_BOOT` / GPIO37, 0 V with USB connected and not shorted to GND)
to the **right-top square pad labelled `FB`** (~1.8 V; a 1–4.7 kΩ resistor is
recommended for safety). Hold the bridge while plugging USB, wait 2–3 s, then
release. The unit enumerates immediately as `05c6:9008` (`QHSUSB__BULK`); this
restored a full 3.7 GB eMMC image on a unit whose SBL1 hung before USB init.
The five round pads on the opposite edge (`VCC RES CLK DATA GND`) are the
SIM/eSIM interface, not eMMC. See ArgynSys's redacted teardown:
<https://github.com/ArgynSys/MF601STC_V02-M9S-LCD>.

### 15.2 Reset button / `RES` pad — bootloader-dependent, not PBL

The board has one white tactile reset switch on the bottom edge and exposes a
gold **`RES`** pad next to the UART `TX`/`RX` pads. Per the stock MF601 DTS
(Null-Spectra and Evsdrg MF601SL), the reset button is **GPIO34, active-low**
(Null-Spectra `key-freset`, code `0xd8`; our port `button_restart`); the second
key is **GPIO107** (`key-wps`, active-low).

Holding reset while plugging USB enters EDL only if the bootloader maps it that
way. Our lk2nd build does:

- **Implemented for MF601STC_V02** (`boot.key_kind=edl`, `key_gpio=34`,
  `key_active_low=true` in `msm89xx/boards/mf601stc-v02.json`, emitted into the
  lk2nd control DTB and sampled at runtime): lk2nd samples GPIO34 at power-on
  and, when held, posts both `KEY_VOLUMEUP` and `KEY_VOLUMEDOWN`. `aboot` takes that pair as the `dload mode key sequence`
  and calls `reboot_device(EMERGENCY_DLOAD)` → `05c6:9008` EDL. So hold the
  reset button (or short the `RES` pad to ground) while plugging USB.
  The same convention is used by Null-Spectra's
  `bootloader/patch_lk2nd_edl.py`, which maps GPIO34 in lk2nd's DTB to both
  key codes.
- **Recovery is still reachable**: WPS (GPIO107) is lk2nd's default
  VOLUMEUP target, so holding WPS at power-on boots the recovery partition;
  the 3-strike boot failover now targets recovery on MF601 (was fastboot),
  and `fastboot oem edl` / `fastboot reboot edl` / OpenWrt `reboot-edl`
  remain available. Recovery itself can reboot to fastboot through its web UI
  or `/sbin/reboot-bootloader`.
- **Plain upstream lk2nd** (or our build before this change) maps GPIO34 to
  `KEY_HOME` / no key, which enters **fastboot**, not EDL. From lk2nd fastboot,
  `fastboot oem edl` or `fastboot reboot edl` enters 9008.
- Evsdrg's docs likewise say hold reset (or short the reset pad to ground)
  while plugging USB to enter EDL, on their bootloader.

**GPIO37 is not an MF601 button.** lk2nd's shared `zhihe-various` node also
lists `edl { gpios = <&tlmm 37 ...>; }`, but its own comment says *"The EDL
button is the only one available on UFI-001C"*; the MF601 keys are the `reset`
(GPIO34) and `wps` (GPIO107) entries. Both the Null-Spectra stock DTS and our
patch 889 have only GPIO34/GPIO107. GPIO37 is instead wired to the
`FORCE_USB_BOOT` test pad described in §15.1; it is not a user button.

### 15.3 Unlocking the stock bootloader with fastboot

The **stock MF601 Android bootloader** (`aboot`) implements the legacy
fastboot unlock command. Its command table contains `oem unlock` and
`oem device-info`, and it prints `Device unlocked: %s` /
`use_signed_kernel=%d, is_unlocked=%d, is_tampered=%d` (inspected in the stock
MF601 `aboot` dump, 2026-12-27). It does **not** implement the newer
`flashing unlock` spelling seen in the DragonBoard `emmc_appsboot.mbn`.

From stock Android with ADB (or whenever the stock bootloader is already in
fastboot):

```sh
adb reboot bootloader          # or power-cycle into fastboot
fastboot devices
fastboot oem device-info       # shows: Device unlocked: false
fastboot oem unlock
fastboot oem device-info       # verify: Device unlocked: true
fastboot reboot
```

Caveats:

- Unlocking the stock bootloader can clear user data or change verified-boot
  state; back up anything you need first.
- This is the **stock Android bootloader** path. OpenWrt replaces `aboot` with
  **lk2nd**, whose fastboot accepts `boot`/`rootfs` flashes directly and does
  not use the Android unlock flag. `flash.sh --mode migrate` installs via EDL
  and does not require unlocking either.
- Never flash `sbl1`/`rpm`/bootloader partitions without a full backup and a
  hardware EDL fallback (D+ to GND, §15.1).

### 15.4 Software routes

`adb reboot edl` (stock Android), `fastboot oem edl` / `fastboot reboot edl`
(lk2nd), or OpenWrt `reboot-edl` (patch 813 + `packages/reboot-edl`).

### 15.5 Other exposed test pads (same photos)

| Pads | Location | Use |
|---|---|---|
| `VCC RES CLK DATA GND` | top edge, 5 round pads | SIM interface test points |
| `TX RX RES` | bottom edge, right of the reset switch | UART (`ttyMSM0`) + reset line |
| `VBUS DM DP` | left of micro-USB | USB power / D− / D+ test pads |
| unmarked middle-top + `FB` | component side next to `TX RX RES` | `FORCE_USB_BOOT` (GPIO37) to `FB` probes: PBL EDL entry (§15.1) |

Caution: the battery keeps the SoC powered, so a cable pull is not a power
cycle; use one EDL command per power cycle (Sahara can otherwise be left in an
error state). Use Miko's bundled MSM8916 loader; public Firehose loaders are
rejected by these boards (Evsdrg).

## 16. 2026-12-19 — Batch 1: battery (3000 mAh) + LCD driver port (build verified)

Goal: port the battery/LCD stack that is already proven on the identical
unit under Null-Spectra Debian (see `MF601STC_V02_NULL_SPECTRA_DEBIAN.md`).

Null-Spectra rootfs audit confirmed it uses the same drivers we already
have in the series — nothing new was needed from the image except the
validation itself:

- Battery: `pm8916_bms_vm` + `pm8916_lbc` (same authors, Nikita Travkin;
  we carved `pm8916_bms_vm.ko` / `pm8916_lbc.ko` from the Null rootfs to
  confirm the driver names).
- LCD: `panel-mipi-dbi-spi` + ST7735R-class init, same as our
  `kmod-drm-panel-mipi-dbi` path used by the E17 dashboard.

### Changes (commit 24aac123)

1. **864 (lbc battery presence) softened** — the `bat_pres` GPIO IRQ is
   optional: probe warns (`dev_warn`) instead of failing. Matches how the
   hardware actually presents on mf601.
2. **886 (zero-OCV guard) dropped from series** — its logic is already
   covered by 854 (capacity reporting) + 859 (honest charge status).
   The patch file is kept as `*.superseded`.
3. **Series restored to a complete, ordered set (37 patches)** — added
   back 852 (ufi003 DTS, a prerequisite file for 873), 873 (q6voice
   driver) and 888 (q6asm-dai teardown race fix). 873 is *required*:
   every board diffconfig shares `CONFIG_PACKAGE_kmod-sound-msm8916-voice=m`
   and the guard check enforces that the `=m` block stays identical on all
   14 boards. Dropping the module from the mf601 diffconfig was tried and
   failed the guard; the correct fix was the driver, not the config.
   875 (mifib-v12 voice DTS) stays out — it touches files that do not
   exist on this branch.

### Build result (v8)

- `./build.sh build mf601stc-v02` — **finished in 795 s, no failures**.
- `kmod-sound-msm8916-voice-6.12.112-r1.apk`, `kmod-drm-mipi-dbi`,
  `kmod-drm-panel-mipi-dbi` all packaged.
- `./build.sh guard` — **clean** (`=m` block identical on every board,
  no drift).
- Images: `openwrt/bin/targets/msm89xx/msm8916/
  msm8916-openwrt-msm89xx-msm8916-generic-mf601stc-v02-squashfs-sysupgrade.bin`
  (35 M) and `recovery-mf601stc-v02.img` (13 M), 2026-12-19 12:55.

### Pending on-device verification

The unit must be plugged into the build machine over USB (gadget IP
192.168.1.1) before flashing:

```sh
scp openwrt/bin/targets/msm89xx/msm8916/msm8916-openwrt-msm89xx-msm8916-generic-mf601stc-v02-squashfs-sysupgrade.bin root@192.168.1.1:/tmp/
ssh root@192.168.1.1 'sysupgrade -n /tmp/msm8916-openwrt-msm89xx-msm8916-generic-mf601stc-v02-squashfs-sysupgrade.bin'
```

After reboot check: `cat /sys/class/power_supply/*/capacity`,
`dmesg | grep -i "pm8916\|bms\|lbc"`, and the colour LCD dashboard at
192.168.1.1. (192.168.9.1 is the main router — never flash or touch it.)

### Flash result (2026-12-19, wifi at 192.168.1.1)

Batch-1 image flashed via `sysupgrade -n` over wifi (SHA-256 verified on
device before flashing). Post-flash checks:

- Battery (`pm8916-bms-vm`): **98 %, 4.158 V, health Good, design
  3 000 000 µAh (3000 mAh pack)**, Discharging — correct.
- `pm8916-lbc-chgr`: present, online=0 (USB not connected at test time).
- Panel: `st7735r` on `spi0.0`, `fb0` up, dashboard processes running.
- **Blank-display bug found and fixed**: `lcd-control` blanks after its
  idle timeout (60 s default), so the panel went dark whenever the unit
  sat idle. mf800b-lcd already ships `timeout=86400` via uci-default;
  mf601 lacked it. Fixed on-device (`uci set lcd-control.general.timeout
  86400`) and permanently in `etc/uci-defaults/
  95-lcd-control-mf601stc-v02` (commit 74973f81). After the fix:
  brightness 8/8, PWM duty 1000000 ns (100 %), dashboard rendering.

The blank-display fix (commit eafa3f51): the board CMDLINE carried
`console=tty0`, which bound fbcon to the st7735r framebuffer; fbcon then
repainted over every dashboard frame, so the panel was lit but blank.
`console=tty0` removed from `msm89xx/image/msm8916.mk` (mf601 board only).
Verified on device: cmdline ttyMSM0-only, fbcon unbound, dashboard visible,
PWM duty 1000000 ns (100 %), battery 97 % Good 3000 mAh design.

**2026-12-28 follow-up (battery/LCD feedback):** the spare stock Android unit
at `192.168.100.1` reports the generic vendor battery reference
`qrd_skub_4v2_1400mAh` (the physical pack is 3000 mAh, so MF601 keeps the
3000 mAh design capacity/OCV scaling) with `max-voltage-uv=4200000`, charger
`vddmax-mv=4200` and `vddsafe-mv=4350`, so the MF601 DTS keeps the stock
4.20 V charge target, uses 4.35 V only as the design/health ceiling, and
patch 896 makes `pm8916_lbc` honour `constant-charge-voltage-max`. The
M9S-LCD bezel physically covers the bottom ~24 px of the 128×128 panel on some
housings; `lcd-dashboard` provides a `layout=compact` 128×104 mode for those,
while MF601's UCI defaults now select the four-row `layout=status` mode
matching the reference bench unit. Its fourth strip in the last 24 px shows
VPN state, live call/ring state, and unread SMS count (green when active).
`lcd-dashboard` r12 renders all text and icons through 4-bit anti-aliased
masks (Noto Sans + supersampled icons), replacing the earlier blocky 5×7
bitmap font; `icon_set=modern` is also selectable on the 132×132 fb.
r13 refines the MF601 dashboard further: row 1 reports carrier / `No Network`
/ `No SIM` (registration-aware), row 2 defaults to `DATA / WIFI / BATTERY /
TEMP` (current throughput in B/s–K/s–M/s; thermometer icon and hottest thermal
zone with green/yellow/red thresholds), and fbcon is detached once the
dashboard starts so kernel log lines cannot flash text over the panel on wake.
The MF601 battery node now supplies its measured internal resistance
(176 mΩ, patch 898) and `pm8916_bms_vm` compensates charging IR drop and
slew-limits capacity (patch 897), stopping the charge-limit oscillation that
used to jump the gauge between ~74 % and ~96 %.

---

## 17. 2026-12-25 — main-port status: first-boot reset fixed (ICC provider)

### Root cause

After the main-port port, `sysupgrade -n` boots resets within ~1–2 minutes
with `oops=panic panic=5` and then lands in the lk2nd failover. The real
trace was captured via the preinit USB-console hook:

```text
[   78.239123] Unable to handle kernel paging request at virtual address ffff03a300001ab4
[   78.304336] Internal error: Oops: 0000000096000004 [#1] PREEMPT SMP
[   78.406605] CPU: 1 UID: 0 PID: 697 Comm: hotplug-call ...
[   78.429012] pc : __lruvec_stat_mod_folio+0x64/0xf8
[   78.532629] Call trace:
  __lruvec_stat_mod_folio <- folio_remove_rmap_ptes <- unmap_page_range
  <- unmap_single_vma <- unmap_vmas <- exit_mmap <- __mmput <- mmput
  <- do_exit <- do_group_exit
[   78.624080] Kernel panic - not syncing: Oops: Fatal exception
[   78.661313] Rebooting in 5 seconds..
```

The faulting load is `ldr x1, [x21, #0x550]` with garbage
`x21 = ffff03a300001564` (random-victim kernel heap corruption). An older
pstore record also had an unrelated `rcu_exp_handler+0x4` oops at
`t=0.392 s`.

The main-port branch had re-enabled `CONFIG_INTERCONNECT_QCOM_MSM8916=y` and
`CONFIG_INTERCONNECT_QCOM_SMD_RPM=y`, which the proven branch had kept off
(E13/v27). The `bimc` / `pcnoc` / `snoc` provider nodes then probed via
RPM-SMD during early boot and triggered the corruption. Note the PM8916
watchdog is *not* inert — its `qcom,pm8916-wdt` node is inherited from
`pm8916.dtsi` and `procd` uses `/dev/watchdog` — but the captured panic was
an oops→panic reset.

### Fix and verification

- Patch `889` now disables the three provider nodes **only for this board**
  (`&bimc`, `&pcnoc`, `&snoc { status = "disabled"; };`) so other boards keep
  their ICC wiring on the shared main config.
- Restored the missed `packages/wcn36xx-mf601` package (`/etc/modules.d/
  zz-wcn36xx` with `wcn36xx ra_start_rate=-1`; removed again in r2 after
  hardware validation of the default `135`, see 2026-12-29 update below),
  re-added the shared diffconfig `=m` sound line so `./build.sh guard` passes
  its diffconfig invariant, and restored `/usr/bin/tr` in the sysupgrade ramfs.
- Rebuilt image (883 s full kernel rebuild): sysupgrade md5
  **`9da0b4067ecbdee1011c52f3993c6acf`**, boot.img md5
  `9f73ab044e18f5ebcce76fa955df3b00`, DTB 57,254 B with
  `bimc/pcnoc/snoc = disabled`.
- Flashed with **`sysupgrade -n`** (fresh overlay): came up at
  `192.168.1.1` in ~32 s; verified USB NCM/ACM, Wi-Fi AP `OpenWrt`,
  LCD fb0 + dashboard/lcd-control/pwrkey-monitor running, cpufreq
  200/400/800 MHz, battery 100 %, firmware dump 104 files, and zero new
  oops/panic/WARNING through the soak window (`boot_id 45e95603-...`).
- Test log: [`MF601STC_V02_PORTING_PROGRESS.md`](MF601STC_V02_PORTING_PROGRESS.md)
  (T13–T16), including the preinit console capture and EDL recovery steps.
- Recovery (p17) rebuilt with the same ICC-disabled DTB and rescue features:
  `console=tty0` + `panel-mipi-dbi` + panel firmware + backlight, pstore
  mounted at `/sys/fs/pstore` (previous-boot ramoops readable on every board),
  and wcn36xx RA handling for the rescue WiFi AP (default `ra_start_rate=135`
  as of the 2026-12-29 update below). The recovery LCD
  uses the production three-band renderer with a rescue collector (no
  SIM/cellular fields): AP status + `RECOVERY`, Wi-Fi clients, battery, CPU
  temperature, pstore log count; bottom pages cycle SSID/KEY, IP/SSH+WEB,
  PSTORE/EDL. It shares the production `lcd-control`, `pwrkey-monitor` and
  `rc.button/power` scripts: 45 s idle blank on MF601, single press toggles,
  double press reboots to normal OpenWrt; recovery also clears the lk2nd
  boot-failover cookie at startup and before rebooting. Verified on hardware
  (T17–T20).
- PR #247 non-board fixes cherry-picked: firstboot CIDR `192.168.8.1` fix
  (verified by `sysupgrade -n` on hardware, device came up at `192.168.8.1`),
  boot failover test/fastboot target, sysupgrade no-misc test/doc, CI board
  picker; plus `-j$(nproc)` build OOM fix and OPP probe-defer patch (as
  patch `894`). MF601 reset-button EDL support restored (`EDL_KEY_GPIO=34`,
  lk2nd patch `001`) and `BOOT_FAILOVER_COUNT=3`; production build verified
  `aboot.mbn` contains `EDL key pressed` and the generated `lk1st` defines
  are `EDL_KEY_GPIO=34` / `EDL_KEY_ACTIVE_LOW=1` / `BOOT_FAILOVER_COUNT=3`.
  Test log: [`MF601STC_V02_PORTING_PROGRESS.md`](MF601STC_V02_PORTING_PROGRESS.md)
  (T13–T20).


### Update after T23 (2026-12-25): corruption is not fully eliminated

Later pstore captures with the ICC provider nodes verified `disabled` show
the same random-victim corruption class still occurs (0.324 s
`rcu_gp_cleanup`, 0.803 s `kthreadd`/`_raw_spin_lock_irq`, 12.27 s
`chroot_fs_refs` during `mount_root`, and a `clear_inode` `nrpages`
underflow during sysupgrade unmount). The ICC node disable remains required
for this board and fixed the early ICC-triggered resets, but it is not the
whole root cause. `init_on_alloc=1 init_on_free=1` is now in the MF601
production/recovery cmdlines as a mitigation; the corruptor remains open.
Full evidence and the early LCD/dashboard + reboot-reset work are in
§18 below and T21–T24 of
[`MF601STC_V02_PORTING_PROGRESS.md`](MF601STC_V02_PORTING_PROGRESS.md).

## 18. 2026-12-25 — early LCD/dashboard, reboot reset type and current status

- **Early LCD text**: `panel-mipi-dbi` is a boot-stage module
  (`/etc/modules-boot.d`) and the preinit hook
  `06_lcd_early_logo` paints the logo at ~3.4 s (panel/fb0 at ~2.5 s).
  Recovery loads the panel first and paints its dashboard at ~1.7 s.
- **Early dashboard**: the same preinit hook starts a temporary
  `lcd-dashboardd` (first frame ~5.5 s); `pwrkey-monitor`/`lcd-control` run at
  `S15`/`S16`, procd takes over the dashboard at `S18`, and `S20lcd-logo`
  skips the splash while the dashboard is enabled.
- **Reboot reset type**: kernel patch `813` now programs PM8916 PON
  `PS_HOLD` to WARM_RESET on every normal restart and SHUTDOWN on poweroff
  (via `pm8916_pon_configure_reset()`), fixing kernel reboot/sysupgrade
  resets that could inherit a stale reset type and power the unit off.
- **Verified on hardware**: 4 consecutive manual reboots (20–28 s, early
  dashboard every time), `sysupgrade -n` completed and formatted the overlay,
  recovery boot with LCD dashboard and misc cookie clear, and reboot back to
  production at `192.168.8.1`. Final images:
  sysupgrade sha256 `d7baa056…`, boot `d6625212…`, recovery `015de8ca…`.
- **Open issue**: random kernel memory corruption (see §17 update and T23)
  still occurs rarely and can crash a boot or a sysupgrade unmount; the
  `init_on_alloc=1 init_on_free=1` cmdline mitigation helps early boots but
  does not prove the corruptor is fixed.

### Update after T25 (2026-12-25): S3 fix and MGLRU fix validated; corruption remains

- Added the Null-Spectra-derived `S3=1.35 V` board override in patch `889`
  and the upstream 6.12.114 MGLRU fix series as patches `895`–`897`.
- Hardware: `S3=1350 mV` / `L2=1200 mV` verified; a 10-minute write/hash
  stress ran clean with MGLRU enabled, and `lru_gen_del_folio()` no longer
  reproduces.
- However, during five-consecutive-reboot validation the fifth boot
  panicked at 25.22 s in `__kmalloc_cache_noprof+0x78` (`S95wifi-led-mon`,
  `alloc_pipe_info`) with corrupted SLUB kmalloc-4k freelist registers —
  the same corruption family as the 2026-12-16 `hbl-mifib-v12` record.
  Full log: T25 of
  [`MF601STC_V02_PORTING_PROGRESS.md`](MF601STC_V02_PORTING_PROGRESS.md).
- Plan: do not treat 25.12.6 as the final validation base. Move `main` to
  **OpenWrt 25.12.7 / Linux 6.12.122** (contains 6.12.113–122 stable fixes
  and MGLRU 895–897 natively), then port MF601STC_V02 onto that base and
  re-run the stress/reboot/sysupgrade validation there.

## 19. 2026-12-26 — best-known baseline, patch level vs PR #251, scope and release assessment

### 19.1 Current best-known baseline ("closest to stable so far")

Source: local branch `feat/mf601stc-v02-main-port` at commit
`7c799ef9175b926af5151e12829eee9dd698a845` (project version `25.12.7-r1`,
base OpenWrt `25.12.7` / Linux `6.12.122`); working tree has only Docs
changes/uncommitted logs, no functional edits.

On-device / artifact identity:

| Item | Value |
|---|---|
| p13 boot (on device) | `f4b0f4abace7281c5c65f150a4f1fe5c5b19024c181536f6c2dffcb122fe8b4e` (6,934,528 B) |
| p14 rootfs (on device) | `ab0d720fe317024c33d58e8aac648f648f00ecc3280a7419c94a35b35076f5bd` (29,733,888 B) |
| Full boot.img baseline | `106b3e9035268060387c9912b0ad45167795fb240350c914f94c6d9280c02892` (`/tmp/opencode/candidate-revert-lru-boot.img`; same as `openwrt/bin/...-squashfs-boot.img`) |
| Full sysupgrade baseline | `392b28ae2b392ed6045dbc7171b14660a3f38529ce04fbef35a684d861e3deed` (`/tmp/opencode/candidate-revert-lru-sysupgrade.bin`) |
| Cmdline | `earlycon ignore_loglevel panic=5 oops=panic console=tty0 console=ttyMSM0,115200 root=/dev/mmcblk0p14 rootfstype=squashfs rootwait init_on_alloc=1 init_on_free=1` |
| Soak runtime tweak | MGLRU runtime-disabled (`/sys/kernel/mm/lru_gen/enabled=0x0000`) after every boot to match the T26 soak; default is `0x0001` on boot |

Evidence on this exact stage:

- T24: 4 consecutive clean `reboot -f` cycles; LCD/early dashboard ~3.4/5.5 s.
- T25: MGLRU reclaim crash (`lru_gen_del_folio`) reproducible before the
  fix; after `S3=1.35 V` + native 6.12.122 MGLRU fixes, a 10-minute 3-worker
  32 MiB write/sha256 stress ran clean. A remaining kmalloc-4k freelist
  corruption still appeared on 25.12.6 (T25/T23).
- T26: best single clean run so far: **4058 s (~67.6 min)** uptime with
  24 MiB `/dev/urandom` write+sha256 stresses every 5 min, and `sysupgrade -n`
  completed at 4014 s — but post-sysupgrade boots failed at ~0.8 s
  (`fwnode_links_purge_consumers`, `arch_timer_set_next_event_virt_mem`,
  RCU self-stall), so it is not stable.
- T27–T28: ISB/halt-arbiter experiments still rebooted/crashed (18 USB
  disconnect cycles; boot-time 0.496 s slab panic).
- T32–T33: same baseline image restored to p13/p14 with fresh p15 and clean
  boot (`boot 83d38161…` ≥96 s; `48413963…` healthy at 186 s).
- T34: random corruption recurred on this baseline at ~14 min
  (`48413963…` reset at 19:52:03), followed by an early-boot `finish_swait`
  NULL panic at 0.835 s and a `panic=5` auto-reboot. Current boot
  `7023f946-91da-497a-81c4-407139117db6` was healthy at uptime 1590 s
  (~26.5 min, 20:18 local), `lru=0x0000`, `warn=0`, `bootstatus=0`.

Verdict: this is the **closest-to-stable stage so far**, but the longest
clean single run is ~1 h and random corruption still fires within minutes to
hours, including in early boot. It is a bench baseline / release candidate
at best, not a proven stable firmware.

### 19.2 Patch level vs PR #251

*Snapshot from 2026-12-26; kept for history.* PR #251 on GitHub
(`feat/mf601stc-v02-main-port`) pointed at
`a5b568a8255a870c19d62187edbcd7d117df0eb9` (2026-12-24, project version
`25.12.6-r10`, pre-25.12.7 base), while local branch tip `7c799ef9` was 23
commits ahead (`version` `25.12.7-r1`, base 25.12.7 / 6.12.122, early
dashboard/PON/EDL/failover/battery/S3/MGLRU/PR#247 fixes).

**Current state (2026-12-27):** PR #251 was merged as `b76d2ee2`, and the
follow-up PR #254 was merged as `c1593133`. Both the tested baseline and the
MF601 flash gate / failover-to-recovery / recovery-to-fastboot changes are now
on `main`. The PR title/description and these docs consistently record that
the board works but random kernel memory corruption is still open and that
MF601 ships **EXPERIMENTAL**.

### 19.3 Is the crash only on this unit? Other boards (HM-MIFIB-V12 etc.)

No, the same class of random pointer corruption has been recorded on other
boards; it is **not proven to be unique to this MF601 unit**:

- `Docs/Kernel Panics/README.md` indexes 19 incidents across four boards
  (MF601, HM-MIFIB-V12, UFI001B, HMU05) with garbage-pointer/kmem-cache
  signatures; the suspected shared corruptors are `qcom_bam_dmux` and
  `wcn36xx` (not yet proven).
- **HM-MIFIB-V12** has repeated same-family crashes on 6.12.112: corrupted
  `kmem_cache *` killing init at ~8 h 12 m (2026-10-29), kmalloc paging fault
  in the SMD IRQ path at 54 s (12-10), `nf_nat_setup_info` garbage pointer
  at 168 s (12-15), `pskb_expand_head`/`ip_forward` garbage pointer at 47 s
  (12-16), kmalloc-4k freelist Oops storm (12-16), and a zeroed
  `bam_dmux` object head from an ethtool ioctl (12-16). None has a fix.
- **MF601** specifically has only **one OpenWrt test unit** (`fe41ca7`),
  while the second/touched MF601 is the stock Android reference unit —
  stock Android runs stable (5 h+ reference), and the 6.6 Null kernel on
  the OpenWrt test unit also panicked early (T32). That shows the hardware
  can run a stable OS, but does not isolate unit hardware from kernel/DTS/
  bootloader/configuration; unit-specific silicon/DDR/rail weakness is not
  excluded. Testing another MF601 and an HM-MIFIB-V12 on the same 25.12.7
  image would answer whether MF601's early-boot crashes are board-specific.

### 19.4 Release recommendation and next steps

**Update 2026-12-26 — release decision:** after the `mifib-v12` 10-cycle
clean reboot test on 25.12.7-r1 (T37) and the user's decision, the baseline is
included in the **25.12.7-r1 release for all boards**, with `mf601stc-v02`
marked **EXPERIMENTAL** and this warning carried in `RELEASE_NOTES.md`,
`README.md` and the per-board `firmware.json` notes. This is not a
stable-MF601 claim; the remaining validation/root-cause items below still
apply. **Update 2026-12-27:** MF601 `flash.sh --mode migrate` now preserves the
unit's stock `sbl1`/`rpm` (saved before repartitioning and written back;
`tz`/`hyp`/`aboot` are still replaced), a hardware-verified
`recovery-mf601stc-v02.img` (`4318bb32…`) is included in the recovery assets,
and a 30-minute mixed stress run passed without a crash (T40). The 24-cycle
reboot run still ended with a failure at cycle 24 and a hidden boot anomaly at
cycle 10, and a clean stress run is not a stability proof — MF601 remains
**EXPERIMENTAL**.

**Update 2026-12-27 (included via PR #254):** the MF601 boot failover target
is now the hardware-verified recovery partition
(`BOOT_FAILOVER_TARGET_RECOVERY=1` from `generate_firmware.sh`; other boards
stay on fastboot), and recovery exposes a fastboot reboot path
(`/sbin/reboot-bootloader` and the web UI **Reboot to Fastboot** button).
UFI001B also enables the driver-managed `qcom,a2-pin` A2 power-rail hold.
These changes are merged on `main` (`c1593133`) and included in the rebuilt
`25.12.7-r1` release. The stock MF601 bootloader can also be unlocked via
fastboot (`fastboot oem unlock`; see §15.3). MF601 still remains
**EXPERIMENTAL** because the random corruption issue is unresolved.

**Update 2026-12-28:** the bench unit on the stock-`sbl1`/`rpm` migration path
ran 17 h 34 m with `bootstatus=0`, zero panic/Oops/WARNING signatures in the
current boot, and live `sbl1`/`rpm` hashes (`25c52297…`/`490cf353…`) matching
the saved stock copies. The earlier crashes are attributed to the non-stock
bootloader path; the rebuilt `25.12.7-r1` release ships MF601 with
`flash.sh --mode migrate` preserving the unit's stock `sbl1`/`rpm` and radio
partitions and includes the verified recovery image. This supersedes the
earlier experimental status.

**Historical recommendation (2026-12-26/27, superseded 2026-12-28; kept for
record):**
Do not promote this as a stable production release yet. It is the best
local baseline, so preserving/documenting it is right, but the observed
crash rate is incompatible with a "stable" claim on unattended devices.

Suggested path:

1. **Freeze the baseline** (done in this section + T35) and keep the target
   soaking with `crashwatch` archiving pstore on every boot; leave MGLRU at
   `0x0000` for comparability and note that default boot is `0x0001`.
2. **Keep PR/release notes truthful** (PR #251 and PR #254 are merged): every
   release note, board page and manifest must keep the experimental warning
   and the open random-corruption known issue visible. Do not describe the
   board as proven/stable until the release gate below is met.
3. **If an early build is needed**, publish it only as a TEST/prerelease
   (`Docs/RELEASING_FIRMWARE.md`) labelled experimental for MF601, with a
   clear "may reboot/crash; early-boot panics observed; flash only via
   EDL/recovery with backups" note. Keep production channels/tags off it.
4. **Multi-unit validation before stable**: test at least 2–3 MF601 units
   and one HM-MIFIB-V12 on the same 25.12.7/6.12.122 build; require e.g.
   ≥24 h idle+traffic soak and ≥20 clean reboots/sysupgrade cycles with
   zero oopses across units. Check whether corruption scales with MF601
   specifically (shared firmware/DTS issue) or with a particular unit.
5. **Targeted root cause**: since MF601 early-boot crashes happen before
   userspace (`0.3–0.8 s`), split the two possibilities: (a) reproduce on a
   second MF601 to rule hardware in/out; (b) compare early-boot memory
   layout/voltage with the stable stock Android and Null 6.6 reference
   (DDR/CPR/rails already partly tested); (c) on the shared crash class,
   test the `qcom_bam_dmux` / `wcn36xx` suspects and collect identical
   crash fingerprints across boards; (d) keep bootloader unchanged (user
   decision) unless a later controlled experiment justifies it.

### Update (2026-12-29): MF601-specific `ra_start_rate=-1` workaround removed

r2 shared-rootfs validation re-tested the WCN3620 RA start rate on this MF601
unit (firmware `WCN v2.0 RadioPhy vUnknown with 19.2MHz XO`, CRM `00110`,
API 1.5.1.2). `ra_start_rate=135` (the patch-464 default) started the MAC on a
cold boot (`wcn36xx: ... ra_start_rate override 135`, no `hal_start` error),
brought `phy0-ap0` up and carried bidirectional Wi-Fi traffic with a USB
client. `ra_start_rate=-1` and `135` behaved equivalently in a controlled
A/B throughput check with that client; neither showed a startup failure.

The historical `hal_start response failed err=-5` observation from the
December bring-up did not reproduce on the r2 stack, so the MF601-only
`wcn36xx-mf601` package and the recovery `-1` override were removed. Every
board now uses the shared patch-464 default `135`.

### Update (2026-12-29): kernel cmdline aligned with other boards

With the unit running its stock `sbl1`/`rpm`, MF601 no longer needs a
board-specific kernel command line. It uses the same shared default as every
other board:

```
earlycon console=tty0 console=ttyMSM0,115200 root=/dev/mmcblk0p14 rootfstype=squashfs rootwait
```

Removed from the MF601 cmdline:

- `ignore_loglevel` — diagnostic console verbosity only (all kernel log levels
  printed to the LCD/serial console); not a stability fix.
- `panic=5` + `oops=panic` — crash-capture policy to turn an oops into a warm
  reset and preserve ramoops; not needed once the crashes stopped.
- `init_on_alloc=1 init_on_free=1` — heap-zeroing mitigation added while
  investigating the memory corruption; not a hardware requirement.

`maxcpus=1` was already gone from the r2 cmdline (all CPUs `0-3` are online).
The shared recovery image retains its rescue-only cmdline defaults. The board
DTS still carries the separate MF601 hardware deltas and the ICC-provider
disable/interconnect workaround from patch `889`; this change only aligns the
kernel command line.

### Update (2026-12-29): LCD dashboard panel colour order and icon states

- **Panel colour order:** the MF601 `panel-mipi-dbi` ST7735S is RGB-wired, not
  BGR. The software `colour_order=bgr` default swapped red and blue (red
  `tile_off` states appeared blue). The board profile now exposes
  `lcd_colour_order=rgb`, used by `94-lcd-colour-order`, the early boot logo,
  `lcd-dashboard-ctl --reset` and the recovery collector. A one-shot migration
  (`colour_order_defaults=mf601-rgb`) in `lcd-dashboardd` and
  `95-lcd-dashboard` updates existing configs even when a config-preserving
  sysupgrade keeps old uci-defaults whiteouts.
- **Data/traffic icon:** redrawn as crisp 11x16 masks with solid 3px idle /
  5px active shafts; both arrows and the speed/DATA label now use full-bright
  `tile_on` green like the other tiles, with activity shown by arrow weight.
- **Battery:** enlarged to a 24x20 cell with a 2px terminal.  While
  discharging the empty part is white and the charge fill is green, drawn from
  the bottom in proportion to the percentage (5 % is one green row, 95 % is
  nineteen green rows).  Charging overlays a yellow `tile_warn` 9x12 lightning
  bolt (not an arrow) with a `mid_bg` halo, so it stays readable over both the
  white empty area and the green fill.  The percentage label stays red below
  20 % as the low-battery warning.  The collector marks `charging=1` when the
  BMS reports Charging/Full **or** a USB power supply is online, so the
  cable/hold state at the 85 % charge limit is visible.
- **Wi-Fi:** the AP icon is green whenever the AP is healthy, even with zero
  clients; the client-count label (`W0` classic, `0` modern) is red at zero
  clients (and red on an AP error).  Classic Wi-Fi is a 24x22 icon with three
  clearly separated arcs plus a dot (the old layout merged into two arcs), and
  the modern router/phone outlines are heavier so it matches the other tiles.
- **Top-bar alerts:** in `layout=status` the bottom strip already shows the
  SMS counter, so the top-right SMS alert plate is suppressed (the CALL fallback
  and live-call plate still work when the call source is hidden).
- **Typography/red:** tile labels (below DATA/WIFI/BATTERY/TEMP and the other
  middle-band tiles) use a new 11 px Noto Sans Bold face (scale 3) and sit 1 px
  higher; the red `tile_off` default moved from dark `#c62828` to brighter
  `#ff5252`, with a one-shot migration for existing configs.
- **LTE signal dBm:** the top bar shows LTE RSRP in dBm under the signal bars
  on a dark plate: green >= -90 dBm, yellow >= -105 dBm, red below; hidden
  when no live RSRP is available.  Parsed from the same `qmicli` strength
  response as the signal bars (no extra QMI transaction).
- **Screen timeout:** default is 60 s on MF601 (was 45 s) and configurable
  from LuCI LCD Dashboard (`screen_timeout`, 5–86400 s) or
  `lcd-control.general.timeout`.  The timeout also closes an open SMS/call
  reader without repainting and blanks the panel; an old 45 s default is
  migrated once, custom values kept.
- **Reader text:** INBOX menu, SMS/CALL lists, message pages, headers and both
  footer hint lines use the larger 11 px Noto Sans Bold tile face; long
  headers keep the full sender/number and shorten the date to DD/MM first.
- **Reader navigation:** dashboard double tap opens the INBOX menu; single
  tap moves/scrolls, double tap opens/selects/back; two-line footer always
  explains single/double action in context; 3 s hold toggle removed.
- **Shared finalized defaults:** the packaged config and `lcd-dashboard-ctl
  --reset` now default every LCD board to `layout=status` and the second row
  `traffic / wifi / battery / cpu_temp`; `95-lcd-dashboard` migrates only the
  old shipped `standard` + `sim/wifi/traffic/battery` defaults via
  `layout_defaults=status` / `tile_defaults=final-v1`, preserving custom
  choices.  Hardware-specific colour order, icon set and backlight settings
  remain in the board profiles.
- **VPN:** three states are tracked: `off` (blue), connected `on` (green), and
  enabled-but-disconnected `down` (red). The collector detects
  `wg/awg/tun/tap/ovpn/ipsec/tailscale/zt` interfaces (fixed the interface
  flags check so an UP WireGuard tunnel is recognised) plus WireGuard,
  AmneziaWG, OpenVPN, Tailscale and ZeroTier enabled/config states.
- **Battery at 100 % with limit 85 %:** `battery-charge-limit` is active
  (`charge_enabled=0`, log `cap 100% >= limit 85%: charging stopped`); the pack
  was already above 85 % when the limit applied, so it is held at 100 % until
  it drains to the 80 % resume point. The dashboard shows the raw fuel-gauge
  capacity, not a clamped limit.

### Update (2026-12-30): r4 clean-boot USB/Wi-Fi delay and recovery reset option

On r1 MF601 the shared r4 rootfs adds `ufi-voice`. Its `S94ims-profile`
service called `ims-profile-setup` synchronously, and that helper waited up to
60 s for `/dev/wwan0qmi0`. On a clean first boot the modem firmware is not
dumped yet (that is `S95msm-firmware-dumper`, which cannot start until S94
finishes), so the wait always burned the full 60 s and delayed `S99usb-gadget`
and Wi-Fi bring-up by roughly a minute. `S94ims-profile` now launches the
idempotent helper detached and the `wwan` hotplug handles the QMI port when it
appears; the firmware dump (~45 s on a clean overlay) is the only expected
first-boot delay.

`recovery-mf601stc-v02.img` from the r4 release has the Reset-to-defaults web
UI (`e68e1a91…`). The r1 frozen recovery (`4318bb32…`) predates that UI. In
`flash.sh --mode bootloader`, make sure the complete r4 release asset set —
including `recovery-mf601stc-v02.img` — is in the working directory and the
board token is exact (`mf601stc-v02`, not `mf601stc-v2`); the script now
rejects an unknown token instead of silently skipping the recovery update.
Recovery's **Flash sysupgrade** button writes the tar's `kernel` member (the
16 MiB ext2 bootfs with `/dtbs` and `/extlinux/board-id`) raw to `boot`, the
squashfs `root` to `rootfs`, and zeroes the head of `rootfs_data` (equivalent
to `sysupgrade -n`), so overlay settings and the dumped-firmware marker are
lost and re-dumped on the next boot.

Hardware check on the MF601 bench unit (2026-12-30): a clean `sysupgrade -n`
to the fixed build started `S95msm-firmware-dumper` immediately (no S94 wait),
brought up USB/SSH in ~56 s, created `/var/run/ims-profile-ready` and the
`ims` WDS profile, and started the Wi-Fi AP. The new `flash-recovery` helper
updated `p17` in place from the old r1 image (`4318bb32…`) to the r4 image
(`e68e1a91…`) with readback verified; `reboot-recovery` brought up the r4
recovery UI at `192.168.10.1`, and **Reset to defaults** erased a test marker
in the overlay and booted clean OpenWrt. The LuCI System menu lists **Reboot
to Fastboot**; selecting it put the unit in fastboot (`fastboot devices`
found `fe41ca7`) and `fastboot reboot` returned to OpenWrt. The unit's
`aboot`/`hyp`/`tz` already match the r4 firmware ZIP
(`b7483294…`/`c6414843…`/`2daaedaa…`), so no bootloader rewrite was needed.
