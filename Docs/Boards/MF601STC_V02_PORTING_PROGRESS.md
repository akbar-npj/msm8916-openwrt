# mf601stc-v02 — porting progress log

**Branch:** `feat/mf601stc-v02-main-port`
**Purpose:** running, test-by-test log of the porting/debugging work so a
later session can see exactly what was tried, what the device did, and what
came next. One entry per test; newest at the bottom.

Related:
- [`MF601STC_V02.md`](MF601STC_V02.md) — main board document (hardware
  verified state)
- [`MF601STC_V02_REBOOT_DIAGNOSIS.md`](MF601STC_V02_REBOOT_DIAGNOSIS.md) —
  ramoops signature table + runbook
- [`MF601STC_V02_FIRST_BOOT_RESET_FINDING.md`](MF601STC_V02_FIRST_BOOT_RESET_FINDING.md)
  — first-boot reset finding (actual oops trace + ICC-provider correction)

---

## Current status (summary)

**Current state, 2026-12-27:**

- **Merged / shipping status** — PR #251 (`feat/mf601stc-v02-main-port`) was
  merged as `b76d2ee2`, and follow-up PR #254 was merged as `c1593133`.
  `25.12.7-r1` ships `mf601stc-v02` **EXPERIMENTAL** with the explicit
  warnings in `README.md`, `RELEASE_NOTES.md` and `firmware.json`. PR #247
  is closed as superseded.
- **Verified hardware features** — early LCD/dashboard (~3.4 s boot logo,
  ~1.7 s recovery dashboard, ~5.4–5.6 s production dashboard), USB NCM/ACM,
  WCN3620 Wi-Fi AP, LTE modem, battery, 200/400/800 MHz CPU, recovery p17
  boot, and HARD reset on normal reboot all work on the test unit (T20–T41).
- **MF601 flash gate / recovery** — `msm89xx/image/flash.sh` backs up and
  restores the unit's stock `sbl1`/`rpm` across GPT rewrite; MF601
  `firmware.zip` contains only aboot/hyp/tz. The verified frozen recovery
  image is `recovery-mf601stc-v02.img` sha256
  `4318bb3253e5150b219a50781cee7af3c8ebb7a06f9b6fb2a5cde0bdab572801`.
- **Failover / fastboot** — after three failed boots MF601 now boots its
  recovery partition (`BOOT_FAILOVER_TARGET_RECOVERY=1`); other boards
  default to fastboot. Recovery web UI/CLI can reboot to fastboot
  (`/sbin/reboot-bootloader`) and `/sbin/reboot-edl` enters EDL.
- **Bootloader unlock** — the stock MF601 Android `aboot` implements legacy
  fastboot unlock: `fastboot oem device-info` / `fastboot oem unlock` (see
  `MF601STC_V02.md` §15.3). OpenWrt installs via EDL and does not require
  unlocking; lk2nd fastboot has no Android lock flag.
- **Still open — random kernel memory corruption.** T14's board-scoped ICC
  node disable fixed the immediate ICC-triggered resets and is kept, but
  pstore shows the same random-victim corruption still occurs on the current
  tree with `bimc`/`pcnoc`/`snoc` disabled (crashes at 0.3–12 s and a
  `clear_inode` `nrpages` underflow during sysupgrade unmount). The
  `init_on_alloc=1 init_on_free=1` cmdline mitigation reduces early-boot
  failures but does not prove the corruptor is gone; T39 recorded another
  early execute-from-non-executable-memory panic. The 24-cycle reboot test
  ended with a failure at cycle 24 and a hidden anomaly at cycle 10 (T40). A
  30-minute mixed stress test passed cleanly, but MF601 remains
  **EXPERIMENTAL** and is not for unattended deployment. See T23, T39 and
  `MF601STC_V02.md` §19 for evidence.

---

## Test log

### T0 — 2026-12-25: initial state snapshot

Commands / observations:

```text
git branch --show-current        -> feat/mf601stc-v02-main-port (clean tree)
git log --oneline -1             -> 6355fb66 mf601stc-v02: restore panel firmware blob; document first-boot reset root cause
lsusb                            -> 18d1:d00d Google Inc. fastboot (device is in lk2nd fastboot)
ssh 192.168.1.1 / 192.168.8.1    -> unreachable
devices on host /dev/ttyACM*     -> none
latest build output              -> 2026-12-25 03:03
```

Interpretation: the unit is in fastboot, as the finding document said. No
SSH/network until it is recovered. Next test: try the documented fastboot
software EDL routes (`fastboot oem edl`, `fastboot getvar`) with timeouts,
then fall back to the hardware reset-button / D+ to GND recovery methods in
`MF601STC_V02.md` §15.

### T1 — 2026-12-25: fastboot probe (non-destructive)

```text
timeout 8  fastboot devices        -> fe41ca7  fastboot
timeout 10 fastboot getvar version -> version: 0.5
timeout 10 fastboot getvar product -> product: lk1st-msm8916
```

Interpretation: contrary to the phone-side note in the finding (where
`fastboot getvar` hung), the unit answers fastboot cleanly right now. lk2nd
fastboot is alive, so the documented software EDL route is available.

### T2 — 2026-12-25: enter EDL from fastboot, read GPT

```text
timeout 10 fastboot oem edl       -> OKAY, then USB shows 05c6:9008
timeout 60 edl printgpt           -> rc=0, loader uploaded, GPT parsed
```

Key GPT facts (OpenWrt layout, total 0x748000 sectors):

```text
boot         offset 0x06a04400  length 0x04000000 (64 MiB)
rootfs       offset 0x0aa04400  length 0x08000000 (128 MiB)
rootfs_data  offset 0x12a04400  length 0xd54f7a00
misc         offset 0xe7efbe00  length 0x00100000 (1 MiB)
recovery     offset 0xe7ffbe00  length 0x01000000 (16 MiB)
```

Loader: edl auto-selected the MSM8916 `fhprg_peek.bin` loader (it reports
`MSM8916`, eMMC, sector-based functions; known to lack the erase op, hence
the raw zero-write wipe in the runbook). The device is now in Firehose mode
and waiting.

Next test: try to read the ramoops reserved-memory region (`0x8db00000`,
1 MiB) over EDL `peek` directly — this could recover the previous boot's
console log without rebooting and overwriting it.

### T3 — 2026-12-25: EDL `peek` of ramoops (FAILED — second EDL command)

```text
timeout 30 edl peekhex 0x8db00000 64
  -> Mode detected: firehose
  -> firehose errors: "Host's payload to target size is too large",
     "Sector size in XML 4096 does not match disk sector size 512"
  -> printed empty b'' and rc=0 (no data)
timeout 20 edl peek 0x8db00000 256 /tmp/peek256.bin
  -> "Device is in Sahara error state, please reboot the device."
  -> rc=1, no file written
```

Interpretation: the `fhprg_peek.bin` loader is a read-only peek loader, but
the ramoops region could not be read this way. More importantly, the second
EDL invocation hit the documented trap in `MF601STC_V02.md` §15.5: **one EDL
command per power cycle**. `edl printgpt` had already consumed the Sahara
session; after the next attempt the device sits at `05c6:9008` in Sahara
error state and needs a real reset/power cycle before any further EDL.

Device state after T3: `05c6:9008` (Sahara error state), no fastboot, no
network. Next: recover with the reset button / power cycle, then choose a
single-command EDL plan (no trial-and-error EDL commands in a row).

### T4 — 2026-12-25: attempt to revive the USB link (no physical access)

```text
python usb.core.find(05c6:9008).reset()  -> Errno 2 Entity not found
lsusb                                    -> device gone (only root hubs)
sleep 30 / 60 s, ping .1/.8/.10          -> still gone
timeout 10 edl reset                     -> timeout (no device)
```

Interpretation: the USB-bus reset did not bring the unit back; after 8+
minutes there is still no USB enumeration and no network. The unit needs a
physical power cycle / reset-button press. No further EDL can run until then.

### T5 — 2026-12-25: offline audit of the built image vs the proven rootfs

Compared the current `sysupgrade.bin` rootfs (`/tmp/opencode/mf-root`) with
the proven CI rootfs (`/tmp/rs-ci/...`, which is the known-good branch):

- **Missing package:** `packages/wcn36xx-mf601/` is absent from this branch
  (`git ls-tree HEAD` has no `wcn36xx-mf601`). The image therefore has
  `etc/modules.d/wcn36xx` but **no** `etc/modules.d/zz-wcn36xx` and no
  `wcn36xx-mf601` entry in the manifest. That file sets
  `wcn36xx ra_start_rate=-1`, the WCN3620 firmware workaround; 464-wcn36xx-
  ra-start-rate defaults `ra_start_rate=135`, which the MF601 firmware
  rejects. Restoring it is required for Wi-Fi.
- Other verified runtime differences in the current rootfs against the
  proven branch: `lcd-dashboard` is the newer review-fix build, and the
  debug-only `mifid-marker` / `rc.common` hooks are correctly gone.
- Kernel config drift vs proven branch (all shared/global symbols):
  current branch has `CONFIG_INTERCONNECT_QCOM_MSM8916=y` /
  `SMD_RPM=y` (proven branch had ICC off), lacks `CONFIG_INIT_STACK_ALL_ZERO=y`,
  and lacks the explicit `CONFIG_DRM_PANEL_MIPI_DBI=m` line (the module
  still builds through `msm89xx/modules.mk` KCONFIG).

### T6 — 2026-12-25: `./build.sh guard` (FAILS)

```text
./build.sh guard
  DRIFT: the =m kernel-module block differs between hmuf02v5 and mf601stc-v02.
  guard rc=1
```

Cause: `diffconfigs/mf601stc-v02` is missing
`CONFIG_PACKAGE_kmod-sound-msm8916-voice=m`, which every other board's
diffconfig has in the shared `=m` block (even though the mf601 device
package list also adds it to the image). The `v27` branch test had removed
this line by accident. Fix: put the line back.

### T7 — 2026-12-25: correction to the first-boot-reset finding

The finding dismissed the PM8916 watchdog as "inert — no DTS node binds it
in patch 889". That is **not correct**:

- `msm8916-ufi.dtsi` includes `msm8916-pm8916.dtsi` → includes
  `pm8916.dtsi`, which has an enabled `watchdog { compatible =
  "qcom,pm8916-wdt"; timeout-sec = <60>; }` child under `pon@800`. The
  built DTB contains it.
- `CONFIG_PM8916_WATCHDOG=y` is built into the kernel and its of_match
  table matches `qcom,pm8916-wdt`.
- OpenWrt's `procd` opens `/dev/watchdog` and reports
  `Watchdog has previously reset the system` when the PMIC records a
  watchdog reset; that exact line appears in the board's earlier boot log
  (`MF601STC_V02.md` §1).

So the first-boot reset may be a **PMIC watchdog reset after a hang**
(procd stops petting for 60 s), or an oops→panic reset; the current
evidence does not distinguish them. Need `console-ramoops-0` plus the next
boot's `procd` watchdog line to tell which. If ramoops ends with no
oops/panic and a clean cut, the watchdog/hang path is the leading suspect,
not the finding's oops→panic conclusion.

### T8 — 2026-12-25: porting drift found while auditing (to fix)

The main-port branch missed several proven-branch files/fixes:

1. `packages/wcn36xx-mf601` missing (documented in T5).
2. `diffconfigs/mf601stc-v02` missing the shared `=m` sound line (T6).
3. `msm89xx/base-files/lib/upgrade/platform.sh` lost `/usr/bin/tr` from
   `RAMFS_COPY_BIN` (the E14 sysupgrade `tr: command not found` fix).
4. Patch 886 (zero-OCV guard) is **active** in the series here, while the
   proven branch has it marked `.superseded` and out of the series (docs
   §16 say 854+859 cover it).
5. Patch 864 is the old strict-`bat_pres` form (proven branch makes the IRQ
   optional); the MF601 DTS inherits `bat_pres`, so this is not the current
   blocker, but it is drift.
6. `generate_firmware.sh` / lk2nd patch 001 lost the MF601 reset-button EDL
   key path (`EDL_KEY_GPIO=34`): current branch only passes
   `RECOVERY_KEY_GPIO`, and the failover target is recovery rather than
   the proven branch's fastboot. This matches why the current device (with
   old EDL-flashed aboot) still drops to fastboot.
7. A few shared files are ordered/cosmetic diffs (`95-lcd-control` /
   `lcd-control` BOARDS header, dashboard PKG_RELEASE 7 vs 10).

Fixes applied in this session (safe, non-kernel): restore
`packages/wcn36xx-mf601` from the proven branch, re-add the diffconfig line,
restore `/usr/bin/tr`. Remaining items are documented for the next
hardware-verified pass.

### T9 — 2026-12-25: apply fixes, run suites, rebuild

Changes applied:

- added `packages/wcn36xx-mf601/Makefile` and
  `packages/wcn36xx-mf601/files/etc/modules.d/zz-wcn36xx` (`wcn36xx
  ra_start_rate=-1`)
- added `CONFIG_PACKAGE_kmod-sound-msm8916-voice=m` to
  `diffconfigs/mf601stc-v02`
- added `/usr/bin/tr` back to `RAMFS_COPY_BIN` in
  `msm89xx/base-files/lib/upgrade/platform.sh`

Test results:

```text
tests/lcd-panel-firmware/run.sh   9 passed, 0 failed
tests/boot-failover-clear/run.sh  8 passed, 0 failed
tests/patch-series/run.sh         2 passed, 0 failed
tests/lcd-dashboard/run.sh        3 passed, 0 failed
tests/board-profile/run.sh --base-ref main  96 passed, 0 failed, 2 skipped
tests/firstboot-guard/run.sh      35 passed, 0 failed
```

Build result:

```text
./build.sh build mf601stc-v02  -> BUILD_EXIT=0, finished in 161 s
new sysupgrade image md5       -> b83192f8f5c13d569204cf6198f3bcea
boot.img md5                   -> 8db1c604e8329e9e08b3526174c36938 (kernel md5 unchanged e777f456...)
recovery-mf601stc-v02.img md5  -> 871eabef3a409e9db9c90d89855a1714
```

Image verification: manifest now lists `wcn36xx-mf601 - 1`; rootfs contains
`/etc/modules.d/zz-wcn36xx` with `wcn36xx ra_start_rate=-1`.
`./build.sh guard` now passes the diffconfig `=m` invariant; its only
remaining report is the gitignored generated
`msm89xx/recovery/mf601stc-v02.img` (the build regenerates it in the repo
after the pre-build sync, so the live copy stays one build behind) — not a
source drift.

Device state at end of session: still absent from USB (`lsusb` = root hubs
only), no fastboot, no ping on 192.168.1.1 / 192.168.8.1 / 192.168.10.1.
Physical reset/power-cycle needed before the next hardware step.

### T10 — 2026-12-25: unit physically reset, back in EDL mode

User power-cycled the unit; `lsusb` shows `05c6:9008` (Qualcomm QDL/EDL).
Next: avoid the fragile `peek` path. Back up the current `boot` partition
over EDL, temporarily flash `recovery-mf601stc-v02.img` into `boot`, reset,
and read `/sys/fs/pstore/console-ramoops-0` from the rescue initramfs before
restoring the normal boot image.

### T11 — 2026-12-25: boot rescue image from boot partition, inspect state

Backed up the current 64 MiB `boot` partition over EDL to
`/tmp/opencode/mf601-boot-backup.img` (md5 `7ef0349ff2699055b0dafb63f0057100`),
then wrote `recovery-mf601stc-v02.img` into `boot` and reset.
Rescue image booted, got USB DHCP address `192.168.10.9` and `/dev/ttyACM0`,
SSH at `192.168.10.1` works.

Findings inside rescue:

- `/sys/fs/pstore/` is **empty**. Reason: the earlier physical power-cycle
  cleared RAM, so the previous crash's ramoops was lost. Pstore won't help
  until we catch a fresh crash following a warm reset without a power cut.
- rescue cmdline is `earlycon console=ttyMSM0,115200 panic=5` (no
  `oops=panic`), ramoops still registers (`0x100000@0x8db00000`, ECC 16).
- `rootfs_data` (`p15`) is fully populated: `DUMPED` marker present,
  104 firmware files / 47.6 MiB, full firstboot uci config, LAN config
  `192.168.1.1/24` on `br-lan` (usb0). So the first-boot firmware dump had
  already completed; this is not a missing-firmware state.
- `misc` tail cookie read `43 46 4b 4c` = `LKFC` little-endian, count 1
  (from the rescue boot; it does not run S99recovery-bootcount).

Then wrote the newly built normal image from the rescue shell:
`p13` = 6,899,712 B boot member (kernel md5 in tar `e777f456…`), `p14` =
29,432,832 B root member (readback md5 `188755c9…` matches exactly), and
cleared the misc tail sector. Next: warm reboot from rescue with a host
monitor running to catch live logs and pstore.

### T12 — 2026-12-25: reboot from rescue powered the unit off

`ssh root@192.168.10.1 'sync; (sleep 1; reboot -f) &'` sent the reboot
request, but after 25 s there is no USB at all (no gadget, no fastboot, no
EDL). This matches the known MF601 quirk documented earlier: on this
unit/bootloader, a software `reboot` can power the SoC off instead of
resetting it; a manual power-button press is required. Host monitor
stopped; waiting for physical power-on before restarting capture.

### T13 — 2026-12-25: live boot capture and real crash trace

Correction: `reboot -f` from the rescue image did boot the normal image
(no power-off); the earlier "unit is off" conclusion was wrong. The unit
powered up for ~4.5 min then landed in fastboot at 03:58:49. USB never came
up during that boot.

A temporary diagnostic rootfs with the old preinit USB hook
(`50_usb_console` + `00-disable-usb-gadget`, captured to
`/tmp/opencode/mf601-acm-boot1.log`) streamed `/dev/kmsg` from t~11 s. That
boot reached `procd: - init -` at 68 s, powered up WCNSS at 94 s, then
stopped logging at t=115.5 s right after `bam_dmux: SSR after powerup` /
`wwan0 ports attached`; USB disconnected at 04:10:20 without a printed oops.

Next boot panicked and left a complete pstore record (downloaded to
`/tmp/opencode/pstore/`):

```
[   78.239123] Unable to handle kernel paging request at virtual address ffff03a300001ab4
[   78.304336] Internal error: Oops: 0000000096000004 [#1] PREEMPT SMP
[   78.406605] CPU: 1 UID: 0 PID: 697 Comm: hotplug-call Tainted: G O 6.12.112 #0
[   78.429012] pc : __lruvec_stat_mod_folio+0x64/0xf8
[   78.464000] x21: ffff03a300001564  ... x1: ffff4a4342cb2828
[   78.532629] Call trace:
    __lruvec_stat_mod_folio+0x64/0xf8
    folio_remove_rmap_ptes+0x64/0x148
    unmap_page_range+0x658/0xd18
    unmap_single_vma.isra.0+0x44/0x7c
    unmap_vmas+0x4c/0xec
    exit_mmap+0x94/0x238
    __mmput+0x2c/0x148 -> mmput -> do_exit -> do_group_exit ...
[   78.624080] Kernel panic - not syncing: Oops: Fatal exception
[   78.661313] Rebooting in 5 seconds..
```

Decoded: `pc = __lruvec_stat_mod_folio+0x64` is the load at `+0x64`
(`ldr x1, [x21, #0x550]`); `x21 = ffff03a300001564`, so `x21 + 0x550 =
ffff03a300001ab4` — the same garbage pointer corrupted in
`memcg->nodeinfo[0]` (or the folio/memcg chain) during `hotplug-call`
process exit. This is exactly the board's known random-victim heap
corruption family (Compare `Docs/Kernel Panics/2026-12-04-mf601-oops-series.md`),
not a userspace reboot, not the firmware dumper, and not the failover
counter. Earlier pstore also held a separate `rcu_exp_handler+0x4` oops at
t=0.392 s from an older boot.

`/sys/fs/pstore` was "empty" in the rescue shell only because pstore is a
separate filesystem; mounting `pstore` on `/sys/fs/pstore` exposes
`console-ramoops-0`, `dmesg-ramoops-0` and `dmesg-ramoops-1`.

### T14 — 2026-12-25: root cause isolated to QCOM ICC provider (DTB test)

Diff against the proven branch showed the main-port branch had re-enabled
`CONFIG_INTERCONNECT_QCOM_MSM8916=y` / `CONFIG_INTERCONNECT_QCOM_SMD_RPM=y`
in the shared `msm89xx/config-6.12`; the proven branch explicitly kept the
QCOM ICC provider off (`CONFIG_INTERCONNECT=n`, E13/v27). The `bimc`,
`pcnoc` and `snoc` provider nodes are still present and enabled in the
DTB, so `icc_smd_rpm` probes and votes over RPM-SMD during early boot.

Test (fast DTB-only, no kernel rebuild): took the built
`generic-mf601stc-v02-kernel.bin`, extracted its appended DTB
(57,182 B), added `status = "disabled"` to `/soc@0/interconnect@400000`
(`bimc`), `@500000` (`pcnoc`) and `@580000` (`snoc`), rebuilt the boot
image, wrote it to `p13` from the rescue shell, kept the diagnostic rootfs
on `p14`, cleared the misc cookie and warm-rebooted.

Result: **boot fixed immediately** — early USB console at 04:17:41, WiFi
AP `phy0-ap0` up at 23.2 s, USB NCM up, SSH at `192.168.1.1` works.
Health at 62 s / 106 s:

- no new oops/panic/WARNING; only the old pstore record replayed by the hook
- `cpufreq` present at `800000` kHz; `icc_smd_rpm` driver exists but no ICC
  device nodes bound (all three provider nodes disabled)
- `usb0`, `br-lan` (`192.168.1.1/24`), `phy0-ap0` SSID `OpenWrt`, all UP
- WCN3620 `ra_start_rate override -1` confirms the restored
  `wcn36xx-mf601` package is in use.

Permanent fix: append the three `status = "disabled"` overrides to the
MF601 board DTS patch `889-...-mf601stc-v02.patch` (board-scoped, so other
boards keep their ICC wiring) and update its hunk line count to 504. The
live test device ran this DTB for >10 minutes (uptime 606 s observed before
the permanent-image sysupgrade) with no new oops/panic.

### T15 — 2026-12-25: permanent fix build

`889` updated with board-scoped `&bimc/&pcnoc/&snoc` disable overrides,
plus the restored `wcn36xx-mf601` package, diffconfig guard line and `/usr/bin/tr`
sysupgrade fix. `tests/patch-series` and
`tests/board-profile --base-ref main` pass. Build completed:
`BUILD_EXIT=0` in **883 s** (full kernel rebuild because patch 889 changed).

Artifacts and verification:

```text
sysupgrade.bin md5: 9da0b4067ecbdee1011c52f3993c6acf (36,342,051 B)
boot.img md5:       9f73ab044e18f5ebcce76fa955df3b00
recovery.img md5:   d1a7155bf5a2d7b9ad7232f5aa4f7b9a
kernel member md5:  ceaa6d4cc865211992d7463b0b43523e
DTB: 57,254 B; bimc/pcnoc/snoc all `status = "disabled"`
rootfs: has /etc/modules.d/zz-wcn36xx; no 50_usb_console or
        00-disable-usb-gadget; has /etc/rc.d/S99usb-gadget
manifest: lists wcn36xx-mf601 - 1
tests: lcd-panel-firmware 9/9, boot-failover-clear 8/8, patch-series 2/2,
       lcd-dashboard 3/3, board-profile 96/0, firstboot-guard 35/0
```

### T16 — 2026-12-25: flash permanent image with sysupgrade -n and verify

Copied the image to the running test unit (192.168.1.1) and ran
`sysupgrade -n -v /tmp/fw-fixed.bin` (clean overlay — the exact failing
scenario). It accepted the image and rebooted into the new build.

Hardware verification on the new build:

- booted to `192.168.1.1` in ~32 s from the sysupgrade command; uptime
  checks at 52 s, 234 s and 287 s show no new oops/panic/WARNING
  (`dmesg` count 0; ICC devices 0; WiFi AP UP; cpufreq 800 MHz;
  lcd-dashboardd running; battery 100 %)
- `boot_id 45e95603-48d3-478b-86c1-a2c9469423f6`
- `/sys/fs/pstore` still exposes the old crash record; no new record was
  written by this boot
- `/sys/bus/platform/devices` contains no `bimc/pcnoc/snoc` devices (`0`)
- cpufreq available 200/400/800 MHz (running 400/800 MHz), WiFi AP
  `phy0-ap0` / SSID `OpenWrt` UP, `usb0` + `br-lan` UP
- battery `pm8916-bms-vm` capacity 100 %, firmware `DUMPED` present with
  104 files in overlay (wiped and re-dumped by the `-n` first boot)
- `/lib/preinit/50_usb_console` absent (no diagnostic hook in production);
  `/etc/modules.d/zz-wcn36xx` present with `wcn36xx ra_start_rate=-1`
- LCD fb0 present (`panel-mipi-dbi`), dashboard/lcd-control/pwrkey-monitor
  processes running; `/sys/class/backlight/backlight-lcd/brightness` = 8

Remaining note: `./build.sh guard` has one false-positive after a build:
the ignored generated `msm89xx/recovery/mf601stc-v02.img` is recreated in
the repo after the pre-build sync, so the live `openwrt/target/linux/...`
copy differs until the next build/sync. Not source drift.

### T17 — 2026-12-25: recovery image fixes (ICC DTB, pstore, LCD, WiFi)

Audited the recovery build and `p17` on the test unit. The partition still
held the older pre-fix recovery image (ICC providers enabled), and
`msm89xx/recovery/irfs/init` had no pstore mount, no panel driver/firmware or
backlight for the LCD, and loaded `wcn36xx` without `ra_start_rate=-1`.
Also added patch `893-arm64-dts-qcom-add-ramoops-to-uf02-uz801.patch` (queued
in `msm89xx/patches/series`) so `uf02` and `uz801v3` carry the same
`ramoops@8db00000` node as the other 12 boards; `build-recovery.sh` now
refuses any DTB without ramoops.

Changes verified in the built image (12,693,504 B, sha256
`a4af70055f98a992e53a3aca98d82aec1e1d8a03d948e5392782d8d7e27601e9`):

- kernel/DTB from the production boot image; `bimc@400000`, `pcnoc@500000`,
  `snoc@580000` all `status = "disabled"`; `ramoops@8db00000` present
- cmdline `earlycon ignore_loglevel console=tty0 console=ttyMSM0,115200 panic=5`
- initramfs has `panel-mipi-dbi.ko`, `st7735s-128128.bin`, pstore mount,
  `ra_start_rate=-1` on `wcn36xx`, and the text banner as the LCD fallback

Flashed `p17` over SSH with `dd ... conv=fsync`, dropped caches and read
back the exact sha256; `reboot-recovery -f` booted it. Health at uptime 20 s:
pstore mounted with `console-ramoops-0` + `dmesg-ramoops-{0,1}`, panel and
`wcn36xx` modules loaded, `/dev/fb0` present, backlight 8, ICC devices 0,
WiFi AP `OpenWrt-Recovery` up, **4 CPUs online** (`0-3`, SMP Brought up 1
node, 4 CPUs), boot triggered cleanly. `reboot -f` returned to the fixed
production image (new `boot_id`, 0 new oops/panic, ICC 0, WiFi AP and LCD
dashboard still up).

Tests run: `tests/patch-series` 2/2, `tests/board-profile` 95 pass / 0 fail
/ 3 skip, `tests/lcd-panel-firmware` 9/9, `tests/lcd-dashboard` 3/3,
`tests/lcd-render` pipeline pass, `tests/lcd-control-toggle` 8/8,
`tests/boot-failover-clear` 8/8, `tests/firstboot-guard` 35/35.
Patch 893 applies cleanly (`patch --dry-run`) and all 14 board DTBs now have
ramoops (12 live/patch trees + patch 893 for `uf02`/`uz801v3`).

### T18 — 2026-12-25: recovery LCD dashboard

Implemented the production three-band LCD dashboard in the recovery
initramfs instead of the plain text banner:

- new tracked script `msm89xx/recovery/irfs/usr/sbin/lcd-recovery-collect`
  writes the renderer's `/var/run/lcd-dashboard/{view,state}` from rescue
  data (AP clients, battery, CPU temp, traffic, IP, pstore count, EDL),
  follows production board colour order (`rgb` on `jz08c-v50`/`mf800b-lcd`,
  `modern` icons on `mf800b-lcd`) and reads AP credentials from
  `hostapd.conf`
- view: signal bars + `RECOVERY`, tiles `wifi` / `battery` / `cpu_temp` /
  `traffic`; bottom band rotates every 8 s through `SSID/KEY`,
  `IP/SSH` and `PSTORE/EDL`
- `build-recovery.sh` copies the production `lcd-dashboard` binary from the
  build tree when present (git-ignored as a generated copy); `/init` runs
  collector + renderer every 5 s and falls back to the old text banner if
  the renderer is absent
- new `tests/recovery-dashboard` guard (24 assertions) passes

Rebuilt `mf601stc-v02.img` (`12707840` B, sha256
`86aa3bc7e8b729a1b9740513bb15ffdae2942ec32392595d86cfe0cdffd4d05e`),
flashed and verified hash after `dd conv=fsync` + drop_caches, booted via
`reboot-recovery -f`. Hardware result (uptime 13 s):

- `/dev/fb0` 16bpp 128x128, backlight 8, `panel_mipi_dbi` + `wcn36xx`
  loaded, `console=tty0`, ICC devices 0, pstore 3 records
- `/var/run/lcd-dashboard/{view,state}` populated by the collector;
  processes alive (collector loop sleep 5 running)
- captured 32768-byte framebuffer had **15,848 lit pixels**; top band green,
  middle tiles/icons, bottom band blue/orange (BGR) — dashboard confirmed
  drawing; the bottom band changed between two captures 9 s apart
  (rotation working)
- WiFi AP `OpenWrt-Recovery` up, 4 CPUs online, 0 oops/panic
- `reboot -f` returned to production (`boot_id 9af8b391-…`, uptime 30 s,
  oops 0, ICC 0, WiFi AP and production dashboard running)
- observation from the fastboot/recovery reboots: the unit sometimes boots
  with WiFi working but the host does not enumerate USB until the cable is
  replugged; recovery WiFi/SSH still works. Not changed here (host/port
  USB enumeration timing, separate from the old dead-USB recovery bug).

### T19 — 2026-12-25: recovery LCD behaviour and dashboard content

Made recovery LCD behaviour match production and removed SIM/cellular data
from the rescue dashboard:

- `build-recovery.sh` now copies the tracked production
  `msm89xx/base-files/usr/sbin/lcd-control`, `sbin/pwrkey-monitor` and
  `etc/rc.button/power` into every recovery initramfs (`install_power()`).
  `/init` writes `/tmp/sysinfo/board_name` from DT compatible so
  `pwrkey-monitor`/`rc.button/power` see the same identity as production,
  creates `/dev/input` for evdev, starts `pwrkey-monitor`, starts
  `lcd-control start`, and runs a recovery `lcd-dashboardd` loop (named so
  `rc.button/power` can `killall` it for the shutdown/reboot screen).
- `lcd-control` falls back to production defaults when UCI is absent:
  `mf601stc-v02` 45 s, `mf800b-lcd` 86400 s, others 60 s.
- `lcd-recovery-collect` now emits no `sim`, `signal`, `sms_unread`,
  `call_active`, `vpn` or `traffic` fields. View: top band `AP ON`/`AP OFF` +
  `RECOVERY`; tiles Wi-Fi clients, battery, CPU temperature, pstore log
  count (`svc=3LOG`); bottom pages `ssid,key;ip,ssh;ps,edl` where `ssh` is
  `SSH+WEB no pw` and `ps` is `PSTORE:<count>`.
- Recovery clears the lk2nd failover cookie (`/dev/mmcblk0p16` last
  512-byte block, `seek=2047`) at startup after the eMMC wait and in the
  `/bin`/`/sbin` reboot wrappers, so recovery boots/reboots do not trip
  failover. Both `/bin` and `/sbin` `{reboot,poweroff,halt}` wrappers are
  created (`rc.button/power` execs `/sbin/poweroff` absolutely).

Tests: `tests/recovery-dashboard` 38/0, `tests/lcd-control-toggle` 8/0,
`tests/lcd-timeout` 9/0, `tests/power-button-press-chain` 7/0,
`tests/power-button-timing` 6/0, `tests/pwrkey-single-instance` 6/0.

First recovery build (without cookie clear, sha `02f3a4a6…`) proved
`/dev/input/event0` + pwrkey-monitor + lcd-control + lcd-dashboardd alive;
idle blanked at uptime 47.59 s (activity 1.78 s); physical button presses
(`seen_id=2`) toggled LCD on/off; handler single presses toggled 0↔8;
double-press handler triggered reboot (first attempt landed fastboot because
the unit's aboot had failover count 2 and failover ran before the cookie was
cleared). Added the cookie clear, rebuilt, and verified the recovery boot
left `misc` tail zero.

### T20 — 2026-12-25: PR #247 cherry-picks, EDL reset key, failover=3, final build/verify

Cherry-picked non-board fixes from PR #247 (`feat/board-mf601stc-v02`):

- `64730add` bootfail fastboot target + test (`275f01db`; conflict resolved
  keeping this branch's `RECOVERY_KEY_GPIO` key-selection logic)
- `e3c35ede` sysupgrade no-misc behaviour test + incident doc (`38935150`)
- `d5df69c5` **firstboot CIDR `192.168.8.1` fix** + test (`4991c698`)
- `9aae5b7e` CI board-build picker from PR file list + test (`a4758656`)
- from `cc6fdeee`: `build.sh` `-j$(nproc)` OOM fix and cpufreq/OPP
  `dev_err_probe` patch (renumbered `894-opp-cpufreq-silence-eprobe-defer.patch`
  because `893` is the uf02/uz801 ramoops DTS patch) (`f2073e1d`)

Then restored MF601 reset-button EDL and set failover count 3 (`4330a5fe`):

- `generate_firmware.sh` again maps `*mf601stc-v02*` to
  `_auto_kind=edl; _auto_gpio=34; _auto_low=1`; supports explicit
  `EDL_KEY_GPIO`/`RECOVERY_KEY_GPIO` overrides; writes
  `EDL_KEY_GPIO=34`, `EDL_KEY_ACTIVE_LOW=1`, `BOOT_FAILOVER_COUNT=3` for
  mf601. lk2nd patch `001` again has the `EDL_KEY_GPIO` block posting
  `KEY_VOLUMEUP + KEY_VOLUMEDOWN` ("EDL key pressed") when GPIO34 is held
  at power-on. Other boards keep their recovery-key GPIOs.
- `tests/lk2nd-fastboot-failover` updated to 9/9 assertions (EDL block,
  fastboot failover target, mf601→EDL GPIO34, other boards recovery keys,
  count 3, override support).
- Docs updated: `Docs/RECOVERY/README.md` (reset=EDL note, count 3),
  `Docs/POWER_BUTTON.md` (mf601 row, 400 ms double-press window),
  `msm89xx/recovery/README.md`.

Builds:

```text
build 1 (kernel full rebuild with OPP patch): 861 s, BUILD_EXIT=0
build 2 (after count3/EDL commit):            156 s, BUILD_EXIT=0
sysupgrade.bin md5    811ca46e0523a6346f0384702e402742 (36,342,051 B)
sysupgrade sha256     85fecd101d2e80add55eebb106578115e35c6484e4c2b5bd8aa2331b0e2ce353
boot.img md5          f1ad2f2f93e38a9e92a086dba7029b67
recovery sha256       fa8f8919110f8bda47b3e541a2479c929a10ad3b49ef7b47a96a6f5a3293087c (12,716,032 B)
firmware.zip sha256   3ee5f9c6443b7ed232ecb7f1b7e540dff8fc89e8dd4b0a419db770449653af3b
aboot.mbn sha256      0a06486f6b30d5e55ace0db2f0e6301104823f0a28b90549db6e0ce77b39d545
lk1st defines:        EDL_KEY_GPIO=34 / EDL_KEY_ACTIVE_LOW=1 / BOOT_FAILOVER_COUNT=3
aboot strings:        "EDL key pressed", "boot failover count: %u of %d"
key stamp:            edl gpio=34 active_low=1
```

Hardware verification:

- Flashed `recovery` p17 with sha `fa8f8919…` (`dd conv=fsync`, drop_caches
  readback matched), copied sysupgrade sha `85fecd10…`, ran
  `sysupgrade -n -v /tmp/fw-t20.bin`. Device came up at **192.168.8.1**
  (firstboot CIDR fix verified; overlay fresh, LAN `192.168.8.1`).
  Production check: `boot_id 3601d60a-…`, board `mf601stc-v02,generic`,
  cmdline with `console=tty0`, oops 0, ICC 0, OPP probe-defer error 0,
  Wi-Fi AP `OpenWrt`, LCD backlight 8 + dashboard running, `cpufreq` all
  4 CPUs at 800 MHz, pstore 3 records.
- `reboot-recovery -f` booted recovery image `fa8f8919…` (up in ~7 s):
  board `mf601stc-v02,generic`, brightness 8 state on activity 1.76 s,
  view `top_left=ap top_right=operator tile1=wifi tile2=battery
  tile3=cpu_temp tile4=svc bottom_pages=ssid,key;ip,ssh;ps,edl`, state
  `operator=RECOVERY ap=AP ON wifi_error=0 clients=0 ssid=OpenWrt-Recovery
  key=recovery battery=100 charging=1 cpu_temp=43 svc=3LOG ip=IP
  192.168.10.1 ssh=SSH+WEB no pw ps=PSTORE:3 edl=EDL:reboot-edl` — no
  SIM/cellular fields; `pwrkey-monitor`, `lcd-control`, `lcd-dashboardd`
  running; `/dev/input/event0`; `misc` tail zero; ICC 0; pstore 3; WiFi AP
  `OpenWrt-Recovery`.
- Framebuffer capture: 32,768 B, 15,848 lit pixels, top/mid/bottom bands
  drawn (green/black/blue-BGR with white text/icons).
- Idle timeout: blanked at uptime 48.09 s (activity 1.76 s), brightness 0
  state off. Single press handler toggles: 501 → brightness 0/off,
  502 → brightness 8/on (a real button press after the blank was also
  observed: `seen_id=1`, activity 51.28 s, turned panel on). Double press
  handler 601/602 rebooted to normal production, which came up at
  **192.168.8.1 after ~14 s** (`boot_id 85a2d5ab-…`, not fastboot; final
  check uptime 46 s, oops 0, ICC 0, OPP error 0, Wi-Fi AP up, LCD 8,
  dashboard running).

Test sweep (all passing): `recovery-dashboard` 38/0, `lcd-control-toggle`
8/0, `lcd-timeout` 9/0, `lcd-dashboard` 3/0, `lcd-render` pipeline pass,
`lcd-panel-firmware` 9/0, `firstboot-guard` 37/0, `lk2nd-fastboot-failover`
9/0, `sysupgrade-failover` 20/0, `board-build-picker` 4/0, `patch-series`
2/0, `board-profile` 95/0/3 skip, `boot-failover-clear` 8/0,
`power-button-press-chain` 7/0, `power-button-timing` 6/0,
`pwrkey-single-instance` 6/0.

### T21 — 2026-12-25: early LCD text on normal boot and recovery

Goal: show LCD text as early as the hardware allows instead of leaving the
panel blank/lit until the dashboard starts at ~25 s.

Changes (commit `debbc7ed`):

- `msm89xx/modules.mk`: `panel-mipi-dbi` is now a **boot-stage** kmod
  (`AUTOLOAD:=$(call AutoLoad,10,panel-mipi-dbi,1)`), loaded from
  `/etc/modules-boot.d` by preinit's kmodloader as soon as the squashfs root
  is mounted. It reads `st7735s-128128.bin` from `/lib/firmware` and brings
  up `/dev/fb0`/fbcon at ~2.5 s instead of ~14 s.
- New tracked preinit hook
  `msm89xx/base-files/lib/preinit/06_lcd_early_logo`: creates `/dev/fb0` in
  preinit's tmpfs from sysfs, runs `lcd-dashboard --logo 0 en`,
  then sets the backlight to max. It runs before the 7 s failsafe wait.
- Recovery `/init` loads `panel-mipi-dbi` first in its module loop, moves
  LCD/module setup ahead of the USB gadget and network, and paints the first
  dashboard frame before starting `lcd-control`/lighting the backlight.
- New `tests/lcd-early-boot` guard (10 checks initially; expanded in T22).

Hardware timing measured on production: panel 2.43 s, fbcon 2.86 s, fb0
2.89 s, early logo 3.31 s. Recovery: panel 1.13 s, fb0 1.63 s, dashboard
start ~1.66 s.

### T22 — 2026-12-25: early normal-boot dashboard and procd handover

Goal: show the real dashboard right after the early logo, not a static logo
for 20 s.

Changes:

- `06_lcd_early_logo` now starts `lcd-dashboardd` in the background after
  painting the logo (unless `lcd-dashboard.main.enabled` is false); the first
  frame is painted immediately (collect ~1.2 s + render).
- `lcd-dashboardd` publishes `/var/run/lcd-dashboardd.pid`, logs
  `lcd-dashboardd: first frame painted (pid ...)` to `/dev/kmsg`, and only
  removes the pidfile if it still owns it (an early preinit instance can
  exit after procd has already started its successor).
- `lcd-dashboard.init` moved from `S96` to `S18`; it stops the preinit
  instance (`TERM`, wait up to 1 s, then `KILL`) and hands over to procd.
  `pwrkey-monitor` moved `S94 → S15`, `lcd-control` `S95 → S16`.
- `20-lcd-logo` now skips the splash whenever the dashboard is enabled
  (default), so S20 cannot overwrite the real dashboard.
- Fixed the early-daemon handover bug where `/etc/init.d/lcd-dashboard`
  removed the pidfile while the old process could still `cleanup_pid` it
  afterwards; `stop_preinit_daemon()` now waits/kills and clears, and the
  daemon checks the pid before removing.

Hardware result: boot mark, logo 3.35 s, early daemon start 3.49 s, first
dashboard frame 5.41 s (pid 124); procd instance first frame 20.2–23.8 s;
the pidfile points to the procd instance after handover. `lcd-control`
idle blank and `pwrkey-monitor` run normally.

Tests: `tests/lcd-early-boot` 17/0 (new checks for pidfile handover, first
frame marker, enabled gate and early S15/S16/S18 links), `tests/lcd-dashboard`
3/0, `tests/lcd-render` pipeline pass, `tests/lcd-control-toggle` 8/0,
`tests/lcd-timeout` 9/0. `tests/lcd-render` caught that an added TERM trap
made `lcd-dashboardd` exit 0 instead of by signal; the trap was removed to
preserve the daemon's signal-termination contract (pidfile cleanup is still
handled by the init handover).

### T23 — 2026-12-25: boot reliability, sysupgrade power-off and the open corruption

Latest user report: normal boot showed early LCD text, no dashboard, then
the unit went to fastboot. Investigation:

- Captured pstore records on the current tree (ICC provider nodes verified
  `disabled` in the live FDT):
  - `0.324 s`: `rcu_gp_cleanup+0x350`, NULL dereference at `0x7`
  - `0.803 s`: `kthreadd` → `_raw_spin_lock_irq+0x20`, alignment fault at
    `0x3a` (x0 = 0x3a), `Modules linked in:` empty
  - `12.270 s`: `mount_root` `chroot_fs_refs+0x60` paging request
    `ffff2704c12b5810` during `pivot_root`
  - `1312.895 s`: `clear_inode+0x70` `BUG_ON(inode->i_data.nrpages)` during
    sysupgrade unmount (`inode->i_data.nrpages = 0xffffffffffffffc0`),
    stack `clear_inode ← evict ← dispose_list ← evict_inodes ←
    generic_shutdown_super ← kill_block_super ← cleanup_mnt`
- The `clear_inode` BUG happens while sysupgrade is stopping services and
  remounting/unmounting `/overlay` **before** writing the kernel/rootfs.
  The panic reset then boots the old image again (or, with repeated boot
  failures, lk2nd failover sends it to fastboot). This is what the user saw
  as “it turned itself off / went to fastboot after sysupgrade”.
- A manual `sysupgrade -n` at uptime 1285 s hit exactly this BUG; a second
  attempt at uptime 62 s succeeded, proving `sysupgrade` itself works when
  the corrupted-inode condition is not hit.
- Tested a mitigation boot image with
  `init_on_alloc=1 init_on_free=1` added to the cmdline. It stayed up
  22 minutes (through a sysupgrade attempt), then the same inode `nrpages`
  underflow fired at unmount — so heap-zeroing reduces early failures but
  does **not** eliminate the corruptor. The flags are kept on the MF601
  production/recovery cmdlines as a hardening measure while the corruptor
  remains open (see `Docs/Kernel Panics/`).
- Conclusion: T14's ICC-node disable remains necessary/board-scoped and the
  device is stable enough for normal operation, but random-victim memory
  corruption is still an open kernel issue, not just an ICC path.

### T24 — 2026-12-25: kernel restart reset type (PM8916 PON) and final verification

Change in kernel patch `813-msm8916-reboot-to-edl-support.patch`:

- `qcom-pon.c` now exposes `pm8916_pon_configure_reset(u32 reset_type)`
  through `msm_poweroff_register_pon_fn()`, programming
  `PON_PS_HOLD_RESET_CTL` and clearing the PON watchdog like lk2nd's
  `pm8x41_reset_configure()`.
- `msm-poweroff.c` splits the shared callback into `do_msm_restart()` and
  `do_msm_poweroff()`:
  - EDL/dload path unchanged plus PMIC arbiter halt;
  - normal restart programs `MSM_PON_RESET_WARM (0x01)` before dropping
    `PS_HOLD`;
  - explicit poweroff programs `MSM_PON_RESET_SHUTDOWN (0x04)`.
  Before this change only the EDL path programmed PON; a normal kernel
  reboot/panic reset could inherit a stale `SHUTDOWN` reset type and drop
  power instead of resetting.
- `msm8916.mk` (MF601) and `build-recovery.sh` append
  `init_on_alloc=1 init_on_free=1` to the cmdlines; `recovery-dashboard`
  test updated for the exact cmdline.
- New `tests/power-reset-type` guard: 12/0.

Verification on hardware (final images):

- `sysupgrade -n` from the new kernel (uptime 471 s) completed: kernel/rootfs
  written, `rootfs_data` formatted (fresh `12 files/33315 blocks`), rebooted
  and came up; pstore console log has
  `sysupgrade: Upgrade completed successfully. System will now reboot.`
- Four consecutive `reboot -f` runs succeeded (SSH back in 20–28 s,
  `boot_id` changed each time, oops 0); every boot logged the early logo at
  ~3.4 s and the first dashboard frame at 5.4–5.6 s.
- Final production health after the sysupgrade: oops/WARNING count 0, cmdline
  has `console=tty0 init_on_alloc=1 init_on_free=1`, brightness 8 (before
  idle blank), framebuffer 4277 lit pixels, `lcd-dashboardd`/`lcd-control`/
  `pwrkey-monitor` running.
- Final recovery image (sha256 `015de8ca…`) booted from p17: panel 1.16 s,
  fb0 1.65 s, SSH at 192.168.10.1, state `operator=RECOVERY`, no SIM/cellular
  fields, backlight 8, misc failover tail all zero; `/sbin/reboot -f` returned
  to production at 192.168.8.1 in ~18 s with misc tail still zero. (Idle
  blank at ~47 s after activity 1.78 s was verified on the immediately
  preceding recovery build with the same recovery init/scripts.)
- Final production check after that recovery round-trip:
  `boot_id 29a04d9a-4573-4da6-ad93-8f7771efdff0`, oops 0, early logo 3.39 s
  and first dashboard frame 5.47 s, brightness 8/state on.

Final artifacts:

```text
sysupgrade.bin sha256 d7baa056d09f4fb6e6fd81fdf62023943be3321a127c093aa594fb16762cb2c3
               md5    e3f6e7fccb5f29d7c16836dc9d335a7a  (36,342,051 B)
boot.img       sha256 d6625212b2f9e1b3d4df384a6c927a7fe2d1d0b0b4b69d4b734b366a28a06835
               md5    7ffe7167372c1f4fdfea3215dfdd7244
recovery.img   sha256 015de8ca9daa20d7cfb61bb47237d2c0d86f57edb4b3f5e6d2858e4e20d2bc91 (12,716,032 B)
```

Final test sweep: `lcd-early-boot` 17/0, `lcd-dashboard` 3/0,
`lcd-render` pipeline pass, `lcd-panel-firmware` 9/0,
`lcd-control-toggle` 8/0, `lcd-timeout` 9/0, `recovery-dashboard` 38/0,
`firstboot-guard` 37/0, `lk2nd-fastboot-failover` 9/0,
`sysupgrade-failover` 20/0, `board-build-picker` 4/0, `patch-series` 2/0,
`board-profile` 95/0/3 skipped, `boot-failover-clear` 8/0,
`power-button-press-chain` 7/0, `power-button-timing` 6/0,
`pwrkey-single-instance` 6/0, `power-reset-type` 12/0.

### T25 — 2026-12-25: Null-Spectra reference, S3=1.35 V and MGLRU fixes; remaining corruption

Goal: apply the hardware-derived fixes from the stable Null-Spectra Debian
image (same MF601 board, 6.6.0-msm8916 stable) and confirm whether they
eliminate the random kernel-memory corruption seen in T23.

Reference findings (`/tmp/opencode/null-spectra`, `null-boot.img` /
`null-rootfs.img`, kernel config extracted from `vmlinuz-6.6`):

- Null DTS fixes `S3` at **1.35 V** (`0x149970`); `S3` feeds `L2`, the
  1.2 V LPDDR RAM LDO. Our mainline DTS had `S3` 1.25–1.35 V and the live
  unit was at 1.30 V (1.25 V min), leaving only 50–100 mV of LDO headroom.
- Null DTS fixes `L13` at 3.075 V; that rail is the USB PHY 3.3 V supply
  on our board (`ci_hdrc.0.ulpi-v3p3` requests 3.3 V), so the L13 change
  was **not** adopted.
- Null runs the same 200/400/800 MHz CPU OPPs and has `CONFIG_LRU_GEN=y`,
  but its 6.6 kernel predates the 6.12 MGLRU reclaim bug.

Changes:

- Patch `889` now overrides `pm8916_s3` to `regulator-min/max-microvolt =
  <1350000>`. New `tests/mf601-s3-regulator` guard (3/0).
- Runtime diagnosis: the captured pstore crash was
  `list_del corruption. prev->next should be ffffff64f34da788, but was 0`
  in `__list_del_entry_valid_or_report ← lru_gen_del_folio ← isolate_folios
  ← evict_folios ← try_to_shrink_lruvec ← kswapd`, followed by a fault at
  `dead000000000108` in `kswapd0`.
- Added the upstream 6.12.114 MGLRU stable series as patches `895`–`897`
  (`f1001f3d3b68` reset tier bits on activate, `75d4c3f5fb98` use common
  dirty/writeback reactivation, `f7e698e326b2` remove the racy unevictable
  `sort_folio()` shortcut that called `lru_gen_del_folio()` with `PG_lru`
  still set and could double-`list_del` a folio). New
  `tests/mf601-mglru-fix` guard (9/0).

Results on hardware:

1. **S3=1.35 V alone is not sufficient.** With `S3=1350 mV` / `L2=1200 mV`
   visible in `regulator_summary`, four `reboot -f` cycles passed, then a
   32 MiB write/sha256 stress triggered the exact MGLRU `list_del`
   corruption at 87.25 s (`kswapd0`). Runtime disable of MGLRU
   (`echo 0 > /sys/kernel/mm/lru_gen/enabled`) let the same 5-minute
   stress finish cleanly (uptime 402 s), confirming the MGLRU path as one
   reproducible corruptor.
2. **MGLRU fixes + S3=1.35 V:** full kernel rebuild (kernel `Image` +
   modules; boot sha256 `0265087254e03a5eea4299044b785d56505ed21e54d5cae07f2baf9c7a57d84d`).
   Unit ran a 10-minute 3-worker 32 MiB write/sha256 stress cleanly
   (`boot_id 9e6aca36-a938-4a0d-9815-fe3d45b530a0`, uptime 652 s, MGLRU
   enabled `0x0001`, warnings 0). Note: an intermediate build
   (`5618afb6…`) had the live target's older 889 copy without S3, so a
   5-minute stress was also run at S3=1.25 V first (`boot_id c08197a4…`,
   clean, warnings 0).
3. **But corruption still occurs on 6.12.112.** Five consecutive
   `reboot -f` cycles were attempted with MGLRU+S3 active. Cycles 1–4
   were clean (`boot_id af6dbcb6…`, `9e3925a7…`, `1885ba0f…`,
   `54e21c80…`, warnings 0, early logo/dashboard at ~3.4–5.7 s). On
   cycle 5 the first boot panicked at **25.22 s**, then the panic reset
   booted again and came up as `eb52622c-ac67-469b-afe0-0ab1a55c67db`.
   The pstore record (`/tmp/opencode/mf601-kmalloc-crash-2026-12-25.txt`,
   29,099 B) shows:
   - `Comm: S95wifi-led-mon`, CPU 2, PID 4372
   - fault at `0017202531046851`, `pc : __kmalloc_cache_noprof+0x78/0x310`
   - `lr : alloc_pipe_info+0x64/0x220`
   - corrupted registers (`x19 = f7172025310467f1`, `x0 =
     51680431252017f7`) — the same **kmalloc-4k freelist-head corruption
     signature** documented for `hbl-mifib-v12` on 2026-12-16
     (`__kmalloc_cache_noprof+0x78`, garbage object pointer fetched from
     SLUB per-CPU freelist), not the MGLRU `list_del` stack.
   - `init_on_alloc=1 init_on_free=1` was active in the crashing boot.

Conclusion: S3=1.35 V and MGLRU 895–897 are valid fixes for the board and
for the reproducible `lru_gen_del_folio()` crash, and should be kept. They
do **not** explain all corruption on 6.12.112: a remaining kmalloc-4k
freelist corruption fired during boot under WiFi/network activity. The next
validation base should be **OpenWrt 25.12.7 / Linux 6.12.122**, which
contains 6.12.113–122 stable fixes and the MGLRU 6.12.114 series natively.

Tests run: `tests/mf601-mglru-fix` 9/0, `tests/mf601-s3-regulator` 3/0,
`tests/patch-series` 2/0, `tests/lcd-panel-firmware` 9/0,
`tests/lcd-early-boot` 17/0.

### T26 — 2026-12-26: compile-time MGLRU-off build is unstable; revert to default LRU

Goal: after the 60-minute runtime-disabled MGLRU soak on the HARD-reset
image, test `CONFIG_LRU_GEN_ENABLED=n` as a compile-time mitigation on
25.12.7 / 6.12.122.

Build and flash:

- Added `# CONFIG_LRU_GEN_ENABLED is not set` to `msm89xx/config-6.12`;
  incremental build at 21:13–21:15 rebuilt 62 mm/static-key dependents.
  Artifacts: `boot.img` sha256 `7907fb75…`, `sysupgrade.bin` `4342a297…`,
  `recovery-mf601stc-v02.img` `5f9b6455…`. Config (`kernel.config`) has
  `CONFIG_LRU_GEN=y`, `CONFIG_LRU_GEN_ENABLED` unset, `VL`/`CONFIG_LIST_HARDENED=y`,
  `SLUB_DEBUG=y`, `INIT_ON_ALLOC/FREE_DEFAULT_ON` off (cmdline enables both).
- The previous image (LRU compiled in, runtime-disabled) ran to uptime
  4058 s and completed `sysupgrade -n` at 4014 s (kernel written to p13,
  rootfs p14, data formatted p15). After the reboot, every observed boot
  failed at ~0.8 s or hung before userspace.

Post-sysupgrade crash evidence (all 6.12.122, same host `vmlinux`):

1. `/tmp/opencode/pstore-now/` — boot 0.795 s, CPU3 PID1 swapper/0:
   `fwnode_links_purge_consumers+0x3c` (`ldr x2, [x19], #-8`) with
   `fwnode->consumers.next = 0`. Raw regs: `x21/x22 = dead000000000100/122`
   are the debug-list poison constants loaded for later `list_del`, not
   evidence of prior poisoning. Trace prints
   `fwnode_links_purge_consumers ← fw_devlink_purge_absent_suppliers.part.0
   ← of_msi_configure ← of_platform_device_create_pdata ← … ← qcom_iommu_device_probe`;
   static callers show `of_msi_configure` only calls `of_msi_get_domain`, and
   only `fw_devlink_purge_absent_suppliers`/`fwnode_links_purge` call
   `fwnode_links_purge_consumers`, so the caller chain itself is bogus
   (stack/frame corruption).
2. `/tmp/opencode/recovery-capture-0019/dmesg-ramoops-0/-1` — boot 0.844 s,
   CPU1 idle: `arch_timer_set_next_event_virt_mem+0x14`, fault at
   `0x000000000a030844`; `x7 = 0x0a030808` is the `arch_timer_mem->base`
   value (object at `ffff...3400`, `evt` at +0x40). `arch_timer_mem` is a
   `kzalloc` object allocated in `arch_timer_mem_register`; its first field
   should be an `ioremap` pointer, not `0x0a030808`.
3. `/tmp/opencode/recovery-capture-0019/console-ramoops-0` — boot stalls
   after 0.908 s; CPU2 RCU self-stall at 21.946 s in
   `class_to_subsys+0x60` from deferred probe:
   `driver_bound → device_links_driver_bound → device_link_drop_managed →
   __device_link_del → device_del → class_to_subsys`. The `class_kset` list
   traversal reaches a kobject whose `entry.next == &entry` (self-loop, the
   `INIT_LIST_HEAD`/`list_del_init` state), so the loop never terminates.

Recovery p17 (old 6.12.112 recovery) remained stable for ~24 min and passed
110 passes of a 280 MB memory test (0 errors); S3/L2 stayed 1.30/1.20 V in
recovery. `/sbin/reboot -f` from recovery again entered `05c6:9006`, which
has no confirmed software exit (the 9006 mass-storage interface exposed
`/dev/sda`; a read attempt hung in uninterruptible I/O). Physical power
cycle is required.

Reverted the config change at 01:33–01:35 to the default
(`CONFIG_LRU_GEN_ENABLED=y`, no line in `msm89xx/config-6.12`) and rebuilt
the known-stable-layout candidate (same tree as the 67-minute soak image):

```text
boot.img       sha256 106b3e9035268060387c9912b0ad45167795fb240350c914f94c6d9280c02892
sysupgrade.bin sha256 392b28ae2b392ed6045dbc7171b14660a3f38529ce04fbef35a684d861e3deed
recovery.img   sha256 c47942cc265bb1b5aefc26c811cb2969538fc5b79f05dd38a417fc3c4059d1ae
Image          16,035,848 B (ends at __bss_start, 0xf4b008 offset)
```

Failing-build artifacts preserved in `/tmp/opencode/failing-build-25127-mglruoff/`.
Next: physically power-cycle the unit, capture fastboot/SSH, test the reverted
boot image (via `fastboot boot` / p13) and compare with the failing build. If
the reverted image is still unstable, use a debug cmdline (`slub_debug=FZPU`,
`nokaslr`, etc.) or a debug build to catch the overwrite source.

### T27 — 2026-12-26: reverted-LRU candidate fails; ISB fixes from 6.12.123; soak invalid

Tested the reverted-LRU candidate (`boot.img` sha256
`106b3e9035268060387c9912b0ad45167795fb240350c914f94c6d9280c02892`,
config back to default `CONFIG_LRU_GEN_ENABLED=y`):

- The first boot after `sysupgrade -n` hit `rq_online_fair+0x24/0xa0`
  (`ldr x0,[x0,#0xaa8]`, `x0=0`, `x23=0xaa8`) at 0.849 s on CPU 2
  `swapper/2`; KASLR offset `0x42a4dac00000`. Dumps and details in
  `Docs/Kernel Panics/2026-12-26-mf601-25127-rq-online-fair-panic.md`.
- The panic reboot (`panic=5`) came up as `b1447e28-d7ab-4b56-886d-57ddd4688ede`
  and was reachable by SSH at uptime ~104 s, but stopped at **629.676 s**
  with `rcu_preempt detected stalls on CPUs/tasks` on CPU 1
  (`1-...0: (1 GPs behind) idle=0afc/1/0x4000000000000002`), then the
  watchdog reset the board (`bootstatus=32` on the next boot). Dump in
  `Docs/Kernel Panics/2026-12-26-mf601-25127-rcu-stall-watchdog.md`.
- Recovery p17 (old 6.12.112 recovery) stayed stable for ~24 min and passed
  110 passes of a 280 MB memory test (0 errors); its live S3/L2 were
  1.30/1.20 V vs production's fixed 1.35/1.20 V. Config was identical except
  `CONFIG_CC_OPT_INLINE_MEMSET` and the DTB differed in the S3 range and
  runtime-injected serial/MAC/initrd/bootargs.
- Baseband/IMEI partitions were backed up before any writes to
  `/tmp/opencode/mf601-backup-20261226-014453/` with `SHA256SUMS`:
  `fsc 5f70bf18…`, `fsg 9207fc60…`, `modem 4f2db379…`,
  `modemst1 98a19bed…`, `modemst2 e590f776…`, `persist 3a724299…`,
  `sec 3b1cae78…`, `recovery cc225e06…`, `boot a4612c4a…`, plus `misc.bin`
  `30e14955…`. Backup hash check passed (9/9) before the later p13 write.

Added the two arm64 barrier fixes from 6.12.123 (stable backports
`3bec35d1…` / `c39ef673…`; upstream `bd63a474…` / `98032adc…`):

- `msm89xx/patches/895-arm64-mm-add-isb-after-remapping-kpti-page-table-slot.patch`
  (`arch/arm64/mm/proc.S`: `kpti_map_pgtbl` — `isb` after `dsb nshst`).
- `msm89xx/patches/896-arm64-pi-add-isb-after-mapping-fdt-in-initial-id-map.patch`
  (`arch/arm64/kernel/pi/map_kernel.c`: `map_fdt` — `isb()` after
  `dsb(ishst)`).
- Both queued in `msm89xx/patches/series` before `999`. In the build's
  `vmlinux` disassembly the KPTI remap now shows `dsb nshst; isb` at
  `idmap_kpti_install_ng_mappings` slots and `__pi_early_map_kernel` shows
  `dsb ishst; isb` after the FDT mapping.
- Full build at 02:20–02:25 took 924 s (`/tmp/opencode/build-mf601-isb.log`)
  and produced:
  `boot.img` `cac8a9e804b1076c052d98c15c4b698ab00fa78685a3563aff871af104c3f5b4`,
  `sysupgrade.bin` `b413db774cc048e874db4cf01bc6846b7594cc53228531ddd854692979103829`,
  `recovery.img` `52f0694d15dc5e953715a27bd66f70069a357d48a8a398d0ab9e809bcf697176`,
  kernel `Image` `415bcbf19cf176bd15bb40c65b25c043a1bdbde4e641994944c5791ef67360d1`.
  The boot image's decompressed kernel matches the build `Image` except the
  OpenWrt image pipeline zeroing the `.notes` region (`0xd170bc–0xd17108`).

Hardware test of the ISB build:

- `sysupgrade -n` from the RAM-booted ISB test kernel succeeded; p13 prefix
  hash `b7ae845491e579752025b64dbd47da7ca94540fbbe2f87f12f8ec224a77d3a91`
  matched the official `boot.img` (first 6,934,528 B; the file has a 290 B
  image-metadata trailer not present on p13). First boot `302ed2cb…` was
  healthy (cmdline `init_on_alloc=1 init_on_free=1`, LRU `0x0001`).
- Five forced `reboot -f` cycles passed (`cd6d24b3…`, `c9abf390…`,
  `021e9fa1…`, `f62d5e60…`, `c5ef9133…`): each new boot came back in
  32–45 s with `warnings=0`, `wdt_bootstatus=0`, S3 1350 mV, L2 1200 mV.
- The 60-minute soak on `c5ef9133…` started 02:34:48 and logged 57 minutes
  of clean checks with 24 MiB `/dev/urandom` write+sha256 stresses every
  5 min (`warn=0`, `lru=0x0001`, `wdt=0`), through uptime 3410 s (03:30:27).
  At 03:30:45 SSH failed; host journal shows `usb 1-1: USB disconnect,
  device number 12` at 03:30:50 and re-enumeration as device 13 at 03:31:21.
  The soak script gave up at 03:31:08, 13 s before the unit came back.
- The device did **not** stay stable: host journal recorded **18 USB
  disconnect/re-enumerate cycles between 02:27 and 09:15** on the ISB build
  (`/tmp/opencode/host-usb-reboots-20261226.txt`), with intervals from 19 s
  to ~2 h. The current boot at 09:15 (`e405ab31…`) was preceded by a
  boot-time panic at 0.496 s: `kmem_cache_alloc_noprof+0x38` from
  `copy_process`/`copy_signal`, fault at `0x800700`, `x20=0x800700`; record
  in `Docs/Kernel Panics/2026-12-26-mf601-25127-isb-kmem-cache-panic.md`.
  Therefore the ISB patches alone are **not** a fix and the 60-minute soak
  is invalid as a stability pass; PR #251 remains unpushed.
- Added `BOARDS:` markers to the five shared `base-files` files that the
  `board-profile --base-ref main` shared-file gate flagged (feed list,
  pwrkey START, 95-lcd-control comment, platform.sh `tr`, apk-key-refresh
  key name) and rebuilt (160 s, `/tmp/opencode/build-mf601-isb-markers.log`):
  `boot.img` unchanged `cac8a9e8…`; `sysupgrade.bin`
  `7f162acb1bd826bc9791b330a733fab84352eb81a76ed6802c4847076d4a0e0f`;
  `recovery.img` `4afd66b2b876f84ebc8dc6bf85747e90cd7e412bf0a4b136c0aa0f0b0dc904a9`.
  This final marker build was not flashed while the soak was failing.

Diagnostic step started at 09:37: created cmdline-only boot images over the
same kernel/DTB/initramfs for `kpti=off`, `nokaslr`, `slub_debug=FZPU`,
`init_on` off, and `maxcpus=1` (under `/tmp/opencode/diag/`, sha256 recorded).
First `fastboot boot` of `kpti=off` (`a212b2d4…`) booted as `234f98e9…` with
`CPU features: kernel page table isolation forced OFF by kpti command line
option`, then reset at ~52 s with no panic message. The p13 prefix was then
written with the same `kpti=off` image (readback hash verified) and rebooted
to `ea65645b-6a12-4117-87ea-ea6a62fe1d0f` at 09:41; a 60-minute stress soak
and a boot-change monitor are running. `/tmp/opencode/crashwatch.sh` archives
pstore and boot health on every new boot.

### T28 — 2026-12-26: revert MF601 reset-button EDL key; halt-arbiter kernel stabilizes

Goal: revert the MF601 reset-button boot-time EDL mapping (the EDL portion of
commit `4330a5fe`) and test whether it affects the warm-reboot instability.
Kept `BOOT_FAILOVER_COUNT=3` and the 400 ms double-press docs.

Changes made:

- `msm89xx/image/lk2nd-patches/001-lk2nd-recovery-key-and-boot-failover.patch`:
  removed the `EDL_KEY_GPIO` block (and restored hunk header `+85,30`), keeping
  the `RECOVERY_KEY_GPIO` block for other boards.
- `msm89xx/image/generate_firmware.sh`: removed the `*mf601stc-v02*` EDL
  mapping and `EDL_KEY_GPIO` override support (back to recovery-key-only
  selection; still writes `DEFINES += BOOT_FAILOVER_COUNT=3`).
- `tests/lk2nd-fastboot-failover`: updated to assert no `EDL_KEY_GPIO` block,
  no MF601 boot-key mapping, and no build-system EDL override; 9/0. Also
  `tests/patch-series` 2/0.
- Docs updated: `Docs/POWER_BUTTON.md`, `Docs/RECOVERY/README.md`,
  `msm89xx/recovery/README.md`, `Docs/Boards/MF601STC_V02.md` now state the
  reset button is not sampled as a boot key (reverted 2026-12-26).

Build (`./build.sh build mf601stc-v02`, 158 s, log
`/tmp/opencode/build-mf601-revert-edl-125926.log`, `BUILD_EXIT=0`):

```text
firmware.zip   sha256 7074c350b28a80fe2ffc0953402f39294dadcefaf7c264f0d24225871e5ff6a6
signed aboot   sha256 c82286d4345441f3aefb09c293681f8d990373d07923bec628217505f6c3529c
lk1st raw      sha256 80ff51936d713927d44dd2d6aebf5ab5a5519d2d658c85b69c60c2135b4a45ca
squashfs-boot  sha256 b3dc3ecb2ed5bc69e6545d9bf7c29ebc18b374d5c1f5e3a958e4d7e908f4c8ee
recovery.img   sha256 (from build; recorded in bin/sha256sums)
key stamp      none
lk1st defines  DEFINES += BOOT_FAILOVER_COUNT=3   (no EDL/RECOVERY KEY defines)
aboot strings  "boot failover count: %u of %d"; no "EDL key pressed"
```

Note: the build's `squashfs-boot.img` embeds the live `Image`
`410e163f76e755254ddc298db0a4da2e20705f5055a7af7c9aa1614cb1579145`, which is
the quick **halt-arbiter** kernel (the uncommitted live edit to
`msm-poweroff.c` adding `qcom_scm_halt_pmic_arbiter()` to normal restart). The
decompressed boot image hashes to `b509c383…` only because the OpenWrt image
pipeline zeroes the `.notes` region (same as T27). The old
`official-base-boot.img` embeds the pre-halt kernel (`a3461f86…`, prefix
`b7ae8454…`).

Hardware test 1 (new aboot + halt-arbiter kernel + WCNSS modules restored):

- Before flashing, critical partition backups re-verified in
  `/tmp/opencode/mf601-backup-20261226-014453/` (fsc/fsg/modem/modemst1/
  modemst2/persist/sec/recovery/boot hashes matched the recorded 9/9 values).
- `fastboot flash aboot /tmp/opencode/revert-edl-artifacts/aboot-no-edl-key.mbn`
  OKAY; `fastboot flash boot .../boot-halt-isb.img` OKAY; `fastboot reboot`.
- First warm reboot after flashing went dark (no USB) because the overlay
  still had WCNSS modules moved to `/root/disabled-modules` (known slow/hang
  behavior). User power-cycled; new aboot came up in fastboot at 13:05, then
  after user restart Linux gadget enumerated at 13:10:52 and SSH worked
  (`boot_id f0f93beb-4d5b-4a21-8c6a-a989a59cdafc`, uptime 103.8 s, warn 0).
  Read back from live device: `aboot` has 0 `EDL key pressed` strings and 1
  `boot failover count` string; `disabled-modules` still had
  `qcom-rproc-wcnss`, `wcn36xx`, `zz-wcn36xx`.
- Moved those 3 module files back to `/etc/modules.d/` (verified content
  matches `/tmp/opencode/wcnss-modules-backup/`), removed
  `/root/disabled-modules`, `sync`.
- Ran 5 `sync; reboot -f` cycles (`/tmp/opencode/revert-edl-cycles.sh 5`,
  log `/tmp/opencode/revert-edl-cycles.log`):
  - `f0f93beb…` → `606c2cfd…` → `8366981c…` → `f2ee8787…` → `2c25598b…` →
    `ec017569…`; each new boot in ~30–31 s, live `warn=0`,
    `wdt_bootstatus=0`, WCNSS modules loaded (`wcn36xx`, `qcom_wcnss_pil`),
    `pstore` `console-ramoops-0` archived in `/tmp/opencode/crashwatch/`
    each boot with **no** `Kernel panic|Oops|Unable to handle|WARNING|BUG`
    (sizes 23.7–25.7 KB; only expected `ECC: ... Corrected bytes` line and
    `psci: [Firmware Bug]: failed to set PC mode: -3`). Battery snapshot:
    `capacity=100 voltage_now=4208945 health=Over voltage status=Not charging`,
    `charge_enabled=0 constant_charge_current=90000 online=1` (450 mA policy
    not active during held-charge state).

Hardware test 2 (new aboot + old non-halt kernel, isolation):

- Rebooted to bootloader via `sync; /sbin/reboot-bootloader`, flashed
  `/tmp/opencode/diag/official-base-boot.img` (non-halt kernel, sha
  `b7ae8454…`) to p13, rebooted. First boot `6fa5f263…` up ~32 s, warn 0.
- Ran same cycle script: cycles 1–3 clean (`6fa5f263…`, `13964291…`,
  `7a8f67f5…`, `2d7c3535…`, each ~30 s, pstore console no panic), but cycle 4
  at 13:17:37 **failed/hung**: Linux gadget enumerated at 13:18:07 then
  disconnected at 13:18:13 with no SSH, no fastboot, no EDL, no
  re-enumeration for >150 s; required a physical power cycle. Archived
  `console-ramoops-0` for the failed boot is not available (device never
  reached SSH/pstore export); host journal shows `new high-speed USB device
  number 12` at 13:18:07 and `USB disconnect, device number 12` at 13:18:13.
- Conclusion: reverting the boot-time EDL key mapping alone is **not**
  sufficient; the halt-arbiter call in normal restart (live edit) is the
  stronger candidate for the 5 clean cycles. The old kernel still hits the
  hang on the 4th warm reboot.

Patch/test update prepared while waiting for power cycle:

- Folded the halt-arbiter live edit into
  `msm89xx/patches/813-msm8916-reboot-to-edl-support.patch`: normal restart
  now programs `MSM_PON_RESET_HARD` and calls
  `qcom_scm_halt_pmic_arbiter()` before dropping PS_HOLD (comment updated to
  match lk2nd `reboot_device()`). Patch reverse-apply dry-run on the live
  kernel tree succeeded.
- `tests/power-reset-type` extended to assert the normal-restart halt call;
  result 16/0.

Later run on the same halt-arbiter image + reverted aboot:

- p13 restored via a direct file write while Linux was up (old kernel was too
  unstable for `reboot-bootloader`/fastboot: `/sbin/reboot-bootloader` from the
  old kernel led to `05c6:9006` QHSUSB__BULK retries, then a crash/reboot
  loop). Verified `/dev/mmcblk0p13` is `PARTNAME=boot`, wrote
  `/tmp/opencode/revert-edl-artifacts/boot-halt-isb.img` with
  `dd bs=65536 conv=fsync`, readback sha256 matched `b3dc3ecb…`, then
  `sync; reboot -f`. This avoids fastboot/flash and booted `0e2f363a…` in
  ~30 s, warn 0, `pstore` present.
- 10-cycle warm reboot run (`/tmp/opencode/revert-edl-cycles.sh 10`) passed
  cycles 1–6: `0e2f363a…` → `8cdfb867…` → `73e91c3e…` → `6dbba06f…` →
  `a689e29d…` → `f74de681…` → `99fec038…` (each ~30–40 s, live warn=0,
  `bootstatus=0`). **Cycle 7 failed at 13:51:18**: USB disconnected and never
  re-enumerated; needed physical power cycle.
- User power-cycled; new boot `d194a582-dbb1-452a-980d-c47545802faa`
  (`up=43 s`, warn 0) preserved the failed boot's `console-ramoops-0`:
  `0.447946 s Unable to handle kernel paging request at 0000000000800700`,
  CPU2 PID2 `kthreadd`, `pc : kmem_cache_alloc_noprof+0x38`,
  `lr : copy_process+0x724`, `x20=0x800700`, `Kernel panic - not syncing:
  Oops: Fatal exception` at 0.651 s, `Rebooting in 5 seconds..` at 0.661 s;
  then no USB/reboot. Dump saved to
  `Docs/Kernel Panics/dumps/2026-12-26-mf601-25127-halt-arbiter-kmem-cache-console-ramoops-0.txt`
  and recorded in `Docs/Kernel Panics/2026-12-26-mf601-25127-isb-kmem-cache-panic.md`
  (README row updated).
- Earlier old-kernel pstore also preserved an Oops signature at 0.899426 s:
  `Unable to handle kernel NULL pointer dereference at 0000000000000000`,
  CPU1 PID26 `kworker/1:0`, `__wake_up_common+0x3c`←`__wake_up`←
  `process_one_work`; dumped under
  `/tmp/opencode/revert-edl-artifacts/pstore-old-kernel/`.

Conclusion: no fixed reboot-cycle count; both old and halt-arbiter images
still fail. Reverting the EDL key and adding the halt-arbiter call are not
stability fixes. `patch 813` + `tests/power-reset-type` updates are kept as
correct lk2nd-parity changes but PR #251 stays unpushed until a real fix is
proven. pstore console from a clean failed boot can persist across a physical
power cycle and is the reliable way to see hidden boot panics.

### T29 — 2026-12-26: stock Android MF601 reference audit over USB Wi-Fi dongle

Connected the second (untouched) MF601 running stock Android 4.4.4 at
`192.168.100.1` using the spare RTL8188FTV dongle (`wlu1u3`, SSID
`4G-MIFI-DEB6`; `rtl8xxxu` first probe returned `-11`, reloading the module
fixed it). All access was read-only; dumps saved under
`/tmp/opencode/android-mf601/` (dmesg, config.gz, decompiled Android DTS from
`/proc/device-tree`, regulators/CPR/clock state, partition hashes, bootloader
dumps).

Android baseline:

- Kernel `3.10.28`, build `msm8916_32_512-userdebug 4.4.4 KTU84P
  eng.hejiapeng.20251010`; 512 MB `H4G2a` eMMC; 4 CPUs online; `scaling`
  exposes only **400/533 MHz** (`a7ssmux=533 MHz`, `a53sspll=998.4 MHz`);
  `8916_s2=1.05 V`, `apc_corner` corner 4, `8916_s3=1.2 V` range 1.2–1.3
  (disabled as Linux consumer), `8916_l2=1.2 V`, `8916_l13=3.075 V`.
- Android DTS/reserved map: `external_image` 8 MB @0x86000000,
  `modem_adsp` 85 MB @0x86800000, `peripheral` 6 MB @0x8bd00000 (WCNSS),
  venus/audio CMA dynamic; no ramoops reservation.
- Android stock bootloader versions (dumped `sbl1/rpm/tz/hyp`):
  SBL1 `BOOT.BF.3.0.C4.1-00011` OEM `elinksrv3`,
  RPM `RPM.BF.2.0-00186` OEM `elinksrv3`,
  TZ `TZ.BF.2.5.3-00028` OEM `CRM`, stock HYP.
- Target OpenWrt bootloaders (`/tmp/opencode/android-mf601/target-bootloader/`,
  backed up): SBL1 `BOOT.BF.3.0-00288` OEM `CRM`,
  RPM `RPM.BF.2.0-00186` OEM `CRM`,
  TZ `TZ.BF.3.0-00714` OEM `CRM`, qhypstub HYP, lk2nd ABOOT. The present
  DragonBoard CRM code prefix matches `/tmp/opencode/null-parts` (Null Debian
  image); target partition tails differ only because `edl w` does not zero-pad
  past the file end.

Android vs target/Null differences relevant to the corruption:

- CPU rail/CPR: target OpenWrt runs 800 MHz with CPR at **1.075 V**
  (`/sys/kernel/debug/qcom_cpr/debug_info current_volt=1075000`, at ~0.95 s
  boot); Null DTS has **no CPR node** and Android/Null use lower CPU clocks
  (Android 400/533 at 1.05 V). Null DTS OPP table 200/400/800 without
  `required-opps`/CPR genpd.
- Regulators: target S3 fixed 1.35 V (same as Null, differs from Android 1.2 V
  init), S4 min 1.85 V vs Android init 1.8 V, L8 2.9 V vs Android 2.85 V,
  L13 3.3 V (USB PHY request) vs Android/Null 3.075 V.
- Kernel config vs stable Null 6.6: target uses GCC 14.3 vs GCC 13.3;
  `CONFIG_INIT_STACK_NONE` vs `INIT_STACK_ALL_ZERO`; `CONFIG_ARM64_PAN=y` vs
  off; `LIST_HARDENED`, `SLAB_FREELIST_RANDOM/HARDENED`, `SLAB_BUCKETS` on vs
  off; `CONFIG_CC_OPT_INLINE_MEMSET` only in GCC14 vDSO (not kernel-wide).
- Interconnect: Null has `CONFIG_INTERCONNECT=n` (nodes inert); target has QCOM
  ICC provider built but board DTS disables `bimc/pcnoc/snoc`.
- Timing fact: the 0.447 s `kmem_cache_alloc_noprof` panic happens **before**
  CPR probes at ~0.946 s, before cpufreq, WCNSS/modem, battery policy and
  userspace — so early corruption must be in kernel early memory/cache/CPU
  setup or bootloader/DDR, not battery/LCD/userspace.

Proposed parity tests (one variable per boot, backups on hand):

1. Boot the extracted Null 6.6 kernel/DTB on the target unit (if practical) to
   confirm the unit is stable under the known-good 6.6 stack with the same
   DragonBoard bootloaders.
2. Kernel-config/compiler A/B on 6.12.122: `INIT_STACK_ALL_ZERO=y`, then
   `ARM64_PAN=n`, checking pstore after forced cycles; try GCC13 comparison if
   available.
3. Kernel/DT A/B: remove CPR genpd/CPR node (Null parity; fixed S2 ~1.15 V)
   and/or cap CPU to 400/533 MHz (Android parity); later test L13=3.075 V.
4. If those fail, test stock MF601 vendor bootloader parity: prove target
   bootloader backups, then flash stock Android `sbl1/tz/rpm` (keeping
   qhypstub + lk2nd aboot) via EDL, with hardware EDL DP-short recovery ready.
5. Do not push PR #251 until a real stability fix is proven.

### T30 — 2026-12-26: DTB CPR-off and INIT_STACK_ALL_ZERO A/B tests fail

Test 1 — Null-parity DTB without CPR (`/tmp/opencode/tests/nocpr.img`, sha
`5401ffb1…`; removed `power-controller@b018000`, CPU `cpr` power-domain and
`required-opps`; DTB 56729 B):

- Boot result: `spm` fixed at **1150 mV** (`/sys/kernel/debug/regulator/regulator_summary`),
  no `qcom_cpr` node, cpufreq fails probe (`Required OPPs not available, can't attach genpd`, `-EINVAL`).
- First RAM `fastboot boot` still panicked at **0.909450 s**: `Unable to handle
  kernel paging request at virtual address 0000000100000005`, `mas_wr_node_store+0x2c8/0x5e0`,
  CPU1 PID53 `kworker/u16:1`, `x0=0x100000001`, `Kernel panic - not syncing: Oops:
  Fatal exception`, `Rebooting in 5 seconds..`.
- On p13: initial boot + 10 warm cycles clean, then extended 20-cycle run hit
  corruption at cycles 15–16:
  - live warning on boot `f1d9e3e2…` (`warn=2`): `virt_to_cache: Object is not
    a Slab page!` / `WARNING ... at mm/slub.c:4756 kmem_cache_free+0x1bc/0x358`,
    call trace `__sk_destruct+0x150/0x1e8 ← rcu_core`, CPU3 PID35
    `ksoftirqd/3`, tainted `BAD_PAGE`.
  - boot `bc05a70c…` (`warn=1`) plus hidden `BUG: Bad page state in process
    kthreadd pfn:81b91` at ~2.83 s and hidden `__wake_up_common+0x3c/0xe0`
    Oops/panic at ~1.0 s (`__wake_up ← irq_thread`).
  - 20-cycle run completed with remaining cycles clean; corruption is reduced
    in frequency but **not eliminated**. (First RAM boot panic already proves
    failure.)

Test 2 — kernel config `INIT_STACK_ALL_ZERO=y` (Null 6.6 parity; log
`/tmp/opencode/tests/build-initstack-zero.log`, build 781 s, `BUILD_EXIT=0`):

```text
squashfs-boot.img sha256 a4c5b57bc95906fdb6941984a89ad10eed67448a9da7d15d0c8b4dd897dfd2b3 (6,967,586 B)
kernel Image      sha256 30a4665d7b48a447fa0c076c9cb856cb77d88df4975542652fce7ed0948e199a
config            CONFIG_INIT_STACK_ALL_ZERO=y, # CONFIG_INIT_STACK_NONE is not set
```

- First boot `2b071306…` clean (`up=48 s`, warn 0, CPR 1075 mV/800 MHz);
  dmesg confirms `mem auto-init: stack:all(zero), heap alloc:on, heap free:on`.
- 15-cycle run passed cycles 1–5 (`3058c43c…`, `50e82ebe…`, `14b0e136…`,
  `2ae8d953…`, `3045c0b1…`; live warn=0); cycle 6 failed to come back
  (no new boot within 150 s). The pstore console captured on `2ae8d953…` shows
  a hidden intermediate-boot panic at **0.783245 s**: `Unable to handle kernel
  NULL pointer dereference at 0000000000000000`, `Oops: 0000000086000004`,
  `CPU: 3 PID: 1 Comm: swapper/0`, `pc : 0x0`, `Kernel panic - not syncing:
  Oops: Fatal exception` at 0.948 s, `Rebooting in 5 seconds..` at 0.979 s.
  The unit then went dark off USB; a physical power cycle is required.
- Verdict: `INIT_STACK_ALL_ZERO` alone does not fix the corruption.

Next queued: `ARM64_PAN=n` build (config variant on top of INIT_STACK_ALL_ZERO)
was started in background; then remaining DT parity tests (`cpu400`,
`l13-3075`, `s3-1300/1200`) and, only with explicit approval, stock MF601
vendor bootloader parity via EDL.

### T31 — 2026-12-26: remaining quick DT/config parity tests also fail; early clock/rail window closed

Test 1 — CPU 800 MHz OPP removed (`/tmp/opencode/tests/cpu400.img`, sha
`9dd1cd8d…`; base DTB minus `opp-800000000`):

- `qcom-cpufreq-nvmem` fails probe at 1.02 s: `genpd genpd:1:cpu0: error
  -EINVAL: failed to add to PM domain power-controller@b018000`, `Couldn't
  attach to pm_domain`, `Failed to set OPP config`, `-EINVAL`. Therefore this
  was **not** a 400 MHz test: `clk_summary` showed `a53mux@b011000 =
  800000000 Hz`, `apcs` 800 MHz, and `spm` regulator 1150 mV when cpufreq
  never bound (compare steady baseline: 800 MHz with CPR 1075 mV after ~0.95 s).
- Bootlog ordering: CPR probe ~0.96 s, `s3/s4/l2/...` fixed regulators
  ~0.97–1.08 s, cpufreq ~1.02 s, mmc0 probe ~1.08 s. Earliest panics are at
  **0.447–0.909 s**, before any of these; early CPU clock is bootloader-set
  800 MHz at fixed 1150 mV. This closes CPR/cpufreq/CPR-loop/fixed-DT-rail
  values as explanations for the sub-1 s corruption.
- 11 warm boots clean (10-cycle run + 1), then a manual read of
  `/sys/kernel/debug/qcom_cpr/debug_info` deterministically panicked in
  `cpr_debug_info_show+0x24` (NULL deref at `0xc`) while cpufreq/CPR attach
  was broken; do **not** touch that debugfs file on cpufreq-broken images.
  (CPU400 is not evidence of stability; test is invalid for frequency.)

Test 2 — `L13 = 3.075 V` (`/tmp/opencode/tests/l13-3075.img`, sha `3cd2621a…`):

- Booted, but pstore records hidden boot panics at **0.491 s**
  (`__pi_strlen+0x14/0x150`, CPU0 PID1 `swapper/0`, fault `ffff800080ca3720`,
  Oops `0000000096000006`) and **0.783 s** (`pc : 0x0`, CPU3 PID1
  `swapper/0`, Oops `0000000086000004`). Also cannot affect sub-1 s panics
  since L13 is applied ~1.08 s. Not a fix.

Test 3 — `ARM64_PAN=n` build (on top of `INIT_STACK_ALL_ZERO=y`,
`/tmp/opencode/tests/pan-off-boot.img`, sha `d467c6e9…`):

- `CONFIG_ARM64_PAN` unset verified. Photo pstore preserved from the failed
  boot (`/tmp/opencode/crashwatch/20261226-154416-a0be1e1c/`): panic at
  **0.885 s** `Unable to handle kernel NULL pointer dereference at
  0000000000000008`, CPU1 PID53 `kworker/u16:1`, `pc :
  update_sd_lb_stats.constprop.0+0x260/0x8cc`, Oops `0000000096000004`,
  `Kernel panic` at 1.163 s. Not a fix.

Test 4 — disable heap init command-line (`/tmp/opencode/tests/noiniton.img`,
sha `81d65ba8…`; baseline halt-arbiter kernel + baseline DTB, cmdline without
`init_on_alloc=1 init_on_free=1`; 15-cycle run log
`/tmp/opencode/noiniton-cycles.log`, robust v4/v6 SSH script):

- Cycles 1–8 completed clean (`03f970da…` → `ce434b71…` → `8ed7578e…` →
  … → `b36c262b…` → `ec974275…`; live warn 0, pstore clean). After cycle 9
  `sync; reboot -f` at 16:10:21 the unit did **not** return to Linux; host
  saw `05c6:9006 QHSUSB__BULK` (SBL1 DLOAD) with repeated `descriptor read/64
  -71` reset errors. Requires physical power cycle. Heap `init_on_alloc/free`
  is not the root cause.

Additional host-side evidence:

- Null-Spectra Debian 6.6 image uses the same DragonBoard CRM bootloader
  payloads (SBL1 `BOOT.BF.3.0-00288`, RPM `RPM.BF.2.0-00186`, TZ
  `TZ.BF.3.0-00714`) plus qhypstub/lk2nd and works on MF601STC with
  200/400/800 MHz OPPs and no CPR, fixed S3 1.35 V/L13 3.075 V. Bootloader
  payloads match our target (differences are only trailing partition bytes).
- Remaining meaningful parity variables: target 6.12 kernel with Null DTB
  (prepared `/tmp/opencode/tests/null-dtb-ramoops.img`, sha `4ca0e628…`,
  Null DTB + ramoops reservation) and Null 6.6 kernel+DTB with an autonomous
  initramfs test image (prepared `/tmp/opencode/tests/nullbuild/nulltest.img`,
  sha `96e8243b…`, logs cycles to p15 `/NULLTEST.LOG` and restores baseline
  boot image to p13 after 20 cycles).
- Kernel structural config deltas left vs Null 6.6: `ARM64_CONTPTE=y`,
  `EXECMEM=y`, `SCHED_STACK_END_CHECK=y`, `SLAB_BUCKETS=y`,
  `SLAB_FREELIST_RANDOM/HARDENED=y`, `LIST_HARDENED=y`, GCC 14.3 vs 13.3
  (other hardening tested above is already matched/cleared).

### T32 — 2026-12-26: Null 6.6 also fails on target; bootloader test rejected; revert to 60-min soak stage

Null 6.6 kernel test (booted from RAM via lk2nd `fastboot boot`, gzip kernel +
Null DTB + ramoops + initramfs; `/tmp/opencode/tests/nullbuild/nulltest-gz.img`
sha `1ffbbcdb…`):

- Null kernel booted and panicked at **0.369797 s**: `Unable to handle kernel
  NULL pointer dereference at virtual address 00000000000007d9`, CPU0 PID1
  `swapper/0`, `pc : psi_flags_change+0x1c/0xa4`, `lr : psi_task_switch+0x68/0x1ec`,
  call trace through `swapper`/`rcu_core`/softirq during `qcom_cc_probe` →
  `new_slab`; faulting task pointer was `1` (fault = `1 + 0x7d8`).
  `Kernel panic - not syncing: Oops: Fatal exception` at 0.732 s.
- Pstore from that boot was preserved when the known-good 6.12 kernel next
  booted (`/tmp/opencode/crashwatch/20261226-170139-53bcb789/pstore/`,
  `dmesg-ramoops-0/1`). Null kernel config log showed same SoC/DDR layout with
  `mem auto-init: stack:all(zero), heap alloc:off, heap free:off`.
- Conclusion: even the reference 6.6 kernel shows early memory/pointer
  corruption on this target unit; kernel 6.12/config/DTB/CPR differences are
  not the sole cause. Proposed stock vendor bootloader parity flash
  (`sbl1/tz/rpm`) was **not** performed: user explicitly rejected it.

User also noted the failures are reboot-triggered and asked to revert to the
last stage that ran clean for ~60 minutes. Reverted to the T26 HARD-reset /
default-LRU stage (HEAD commit `7c799ef9`, before ISB patches 895/896 and
T28-T31 changes):

- Source tree: saved current diff/patches to `/tmp/opencode/pre-revert-25127/`;
  restored tracked functional/config/test/docs files to `HEAD` (`msm89xx/config-6.12`
  back to default LRU, no `INIT_STACK_ALL_ZERO`/`ARM64_PAN=n` additions;
  `patches/series` without 895/896; patches 895/896 moved out of tree; patch
  813 restored to HARD reset without the halt-arbiter call; lk2nd patch 001 /
  `generate_firmware.sh` / tests restored with reset-key EDL mapping; T28 EDL
  docs reverted to match). Progress log and panic incident docs kept.
- Device restored to the T26 60-minute soak image
  (`/tmp/opencode/candidate-revert-lru-*`, same tree as the 67-minute soak):
  - p13 `f4b0f4abace7281c5c65f150a4f1fe5c5b19024c181536f6c2dffcb122fe8b4e`
    (6,934,528 B; prefix of `candidate-revert-lru-boot.img` sha `106b3e90…`)
  - p14 `ab0d720fe317024c33d58e8aac648f648f00ecc3280a7419c94a35b35076f5bd`
    (29,733,888 B root of `candidate-revert-lru-sysupgrade.bin` sha `392b28ae…`)
  - Both p13/p14 readback hashes verified. p15 overlay was preserved.
  - Bootloader partitions were **not** touched (current aboot remains the
    no-EDL-key test build; not reverted).
  - Forced reboot failed via `reboot` (`I/O error` after writing p14 while
    mounted) but `echo b > /proc/sysrq-trigger` reset cleanly; new boot
    `414d93f1-aafb-4e57-9670-c515a1f1c43b` came up in ~35 s, warn=0,
    S3=1350 mV, L2=1200 mV, CPR 1075 mV; runtime MGLRU re-disabled
    (`lru_gen/enabled=0x0000`) to match the soak state (resets on reboot).
- Rebuild from the reverted source started in background
  (`/tmp/opencode/build-revert-stage.log`) to refresh build artifacts. The
  build exited 1 mid-compile, so `openwrt/bin` still holds stale T30
  pan-off artifacts; do not flash them.

### T33 — 2026-12-26: PR #247 CI control aborted; soak stage restored and verified; ramoops clean

With user approval, the exact PR #247 CI artifact
(`/tmp/opencode/pr247-ci/`, boot sha `b138f01b…`, system sha `24de080b…`)
was staged as an A/B control after erasing `rootfs_data`:

- Entered software EDL via `/sbin/reboot-edl -f` (`05c6:9008`), confirmed
  `rootfs_data` start sector `610338` (`0x12a04400`), wrote CI boot to p13
  (`sector 217122`) and CI system to p14 (`sector 348194`), zero-wrote the
  p15 primary superblock with `edl ws 610338` (verified superblock bytes
  56–57 `53 ef` → `00 00`), then sent `edl reset`.
- The CI image **never actually booted**: `edl reset` after software EDL
  entry re-enumerated as `05c6:9006` (QHSUSB/SBL1 DLOAD), not a normal boot.
  This is now recorded in the reboot-diagnosis runbook: after `reboot-edl`
  an `edl reset` keeps the EDL cookie, so a physical power-cycle/battery
  pull is required to clear it.
- Device later re-appeared in fastboot (`18d1:d00d`, `fe41ca7`) due to
  lk2nd 3-strike failover, but fastboot commands (`getvar`, `oem edl`,
  `reboot`) timed out. A recovery watcher caught fastboot, entered EDL,
  rewrote the 60-minute soak stage p13/p14 (`f4b0f4ab…` / `ab0d720f…`),
  wiped p15 again (`edl ws`, `53 ef` → `00 00`, verified), and sent reset;
  that reset again landed in `05c6:9006`.
- User then power-button-cycled the unit and it booted the restored soak
  stage. Boot `83d38161-3fda-48cd-8124-0f84ddb64c85` ran at least 96 s
  clean; a subsequent manual power press produced boot
  `48413963-4fe1-4107-a146-b1abf94473f3`.
- PR #247 was abandoned as a control: user noted PR #247 is superseded by
  PR #251 (this branch), so #247 should not be merged/pushed instead. No
  bootloader partition was touched at any point.

Verification on the restored stage (boot `48413963…`, uptime ~153 s; later
rechecked):

- Kernel `6.12.122`, release `msm8916-openwrt 25.12.7-r1 r33553-be3d18fc70`.
- Cmdline: `earlycon ignore_loglevel panic=5 oops=panic console=tty0
  console=ttyMSM0,115200 root=/dev/mmcblk0p14 rootfstype=squashfs rootwait
  init_on_alloc=1 init_on_free=1`.
- p13 `f4b0f4abace7281c5c65f150a4f1fe5c5b19024c181536f6c2dffcb122fe8b4e`,
  p14 `ab0d720fe317024c33d58e8aac648f648f00ecc3280a7419c94a35b35076f5bd`
  (T26 soak image hashes verified on device).
- p15 `rootfs_data` reformatted fresh by preinit (ext4 mounted on `/overlay`,
  48.4 MiB used of 3.2 GiB); p16 `misc` reads all zero (failover cookie
  cleared).
- Fresh boot had MGLRU enabled (`lru_gen/enabled=0x0001`); set runtime to
  `0x0000` to match the 60-minute soak state (resets on reboot).
- `bootstatus=0`, `dmesg` warning/Oops/BUG count `0`.

Ramoops check (`/sys/fs/pstore`, also archived under
`/tmp/opencode/crashwatch/20261226-193836-48413963/pstore/`):

- `console-ramoops-0` is 27,275 B (md5 `2f90e2e6db78474d2f22dac247200df3`;
  it contains the previous boot `83d38161…`, ending at `96.101444 s` with
  the benign `bam-dmux … RX watchdog: quiesced 60s` line).
- No `Kernel panic`, `Unable to handle`, `Internal error: Oops`, `WARNING:`
  or `BUG:` lines anywhere in the console buffer; `pstore` ended with
  `ECC: No errors detected`; `console-ramoops-0` capture from boot
  `83d38161…` itself was also clean through its early boot.
- `dmesg-ramoops-0/1/2` are 0 bytes. `bootstatus=0` and `misc` cookie zero
  confirm the reboot between the two boots was a manual power-button event,
  not a panic or watchdog reset.

### T34 — 2026-12-26: spontaneous reboot — early-boot `finish_swait` NULL panic; previous dump overwritten

At ~19:52 the unit rebooted on its own while running the restored soak stage
(`p13 f4b0f4ab…`, `p14 ab0d720f…`, fresh p15, runtime MGLRU `0x0000` on boot
`48413963…`, which had been healthy at 19:41, uptime 186 s).

Evidence and timeline:

- Host journal: gadget USB disconnect at `19:52:03`, new `1d6b:0104` gadget
  enumerated at `19:52:43`. Current healthy boot `7023f946-91da-497a-81c4-407139117db6`
  started ~`19:52:15` (uptime 33.99 s at watcher snapshot 19:52:49) and its
  PM8xxx RTC was set to 1451 s; the intervening crash boot had set the RTC to
  1441 s (10 s earlier).
- Pstore from the intervening boot (archived at
  `/tmp/opencode/crashwatch/20261226-195249-7023f946/`; raw dumps copied to
  `Docs/Kernel Panics/dumps/2026-12-26-mf601-soak-finish-swait-*.txt`):
  - `0.835493 s`: `Unable to handle kernel NULL pointer dereference` at
    virtual address `0x8`, CPU0 PID0 `swapper/0`, `pstate 20000005 (-PAN)`,
    `ESR 0x96000004` level-0 translation fault (read, active_mm swapper).
  - `pc : finish_swait+0x24/0xa0`, `lr : handle_softirqs+0x128/0x240`,
    `x1 = 0`, `x20 = 8`, `x0 = ffffa450f0040d80`;
    `Code: a9025bf5 aa0003f5 d5384100 b900181f (c8dffe80)`.
  - Call trace: `finish_swait` ← `__do_softirq` ← `____do_softirq` ←
    `call_on_irq_stack` ← `do_softirq_own_stack` ← `irq_exit_rcu` ←
    `el1_interrupt` ← `el1h_64_irq` ← `default_idle_call` ← `do_idle` ←
    `cpu_startup_entry` ← `rest_init`.
  - `0.843317 s`: `Kernel panic - not syncing: Oops: Fatal exception in
    interrupt`; `1.981112 s`: `SMP: failed to stop secondary CPUs 2-3`;
    Kernel Offset `0x24506f200000`; pstore ECC 123 corrected / 0 unrecoverable.
  - `console-ramoops-0` is 17,183 B (sha256 `51507f7e…`), `dmesg-ramoops-0`
    17,534 B (`17d2e216…`), `dmesg-ramoops-1` 17,943 B (`6f7bb9ff…`);
    `dmesg-ramoops-2` is 0 B.
- Build match: the p13 kernel binary (`f4b0f4ab…`) is byte-identical to
  `openwrt/build_dir/.../generic-mf601stc-v02-kernel.bin`; its `vmlinux`
  disassembles `finish_swait+0x24` as `ldar x0,[x20]` with `x20 = x1 + 8`
  (`add x20,x1,#8` at `+0x10`) — i.e. `finish_swait()` entered with a **NULL
  swait queue head**. `handle_softirqs+0x128` lies on a `cbnz`, not a return
  point after a call, and the unwinder skips `handle_softirqs` — the pointer
  and control-flow context are corrupt. Same random-corruption victim class
  as T14–T32, not a real `finish_swait`/softirq bug.
- The preceding boot `48413963…` had been up ~14 min; its pstore record was
  overwritten by this second panic (ramoops keeps only the latest crash).
  Its reset at 19:52:03 was therefore not preserved; the timing (panic
  interval + 5 s `panic=5` + 10 s RTC difference) fits panic → auto-reboot →
  this early-boot panic → `panic=5` auto-reboot, but the first reset's cause
  is **not proven** from retained data.
- Healthy boot `7023f946…` verified at uptime 193 s: `warn=0`,
  `bootstatus=0`, p13/p14 hashes unchanged, pstore shows the crash above;
  runtime MGLRU set back to `0x0000`.
- New crash record added:
  `Docs/Kernel Panics/2026-12-26-mf601-soak-finish-swait-early-panic.md`
  (index row in `Docs/Kernel Panics/README.md`, raw dumps in `dumps/`).

### T35 — 2026-12-26: best-known baseline recorded; PR #251 patch gap, unit scope and release decision

User asked to record the restored soak stage as the closest to stable so far
and assess release scope against other units. Recorded in
[`MF601STC_V02.md`](MF601STC_V02.md) §19.

Baseline fact sheet:

- Source: local `feat/mf601stc-v02-main-port` HEAD
  `7c799ef9175b926af5151e12829eee9dd698a845`, version `25.12.7-r1`,
  OpenWrt `25.12.7` / Linux `6.12.122`; tree has only Docs changes.
- On-device p13 `f4b0f4abace7281c5c65f150a4f1fe5c5b19024c181536f6c2dffcb122fe8b4e`,
  p14 `ab0d720fe317024c33d58e8aac648f648f00ecc3280a7419c94a35b35076f5bd`;
  flashable baseline `candidate-revert-lru-boot.img` sha `106b3e90…`,
  `candidate-revert-lru-sysupgrade.bin` sha `392b28ae…`; cmdline includes
  `panic=5 oops=panic ... init_on_alloc=1 init_on_free=1`; runtime MGLRU
  manually disabled to `0x0000` after each boot (image boots at `0x0001`).
- Best clean run: T26 **4058 s (~67.6 min)** with 24 MiB urandom
  write+sha256 stress every 5 min and `sysupgrade -n` at 4014 s; post-upgrade
  boots still failed ~0.8 s. T34 then reproduced random corruption at ~14 min
  plus an early-boot `finish_swait` panic at 0.835 s. Current boot
  `7023f946…` healthy at uptime 1590 s (20:18 local), `warn=0`,
  `bootstatus=0`.
- Verdict: closest-to-stable so far, **not** a stable release candidate yet.

Patch level vs PR #251 (verified via `git` + `gh pr view 251`):

- PR #251 currently heads at `a5b568a8` (2026-12-24, `25.12.6-r10`,
  pre-25.12.7 base). Local branch tip `7c799ef9` is **23 commits ahead**
  (base move to 25.12.7/6.12.122, early dashboard/PON/EDL/failover/battery/
  S3+MGLRU fixes, docs pending). So it is the same branch but **not** the
  same patch level as the PR currently shows; PR #251 must be updated/pushed
  to match. PR #251 description still says "proven on hardware" and needs
  the open-corruption caveat before merge.

Unit scope:

- `Docs/Kernel Panics/README.md` tracks the same random-pointer/kmem-cache
  corruption family on four boards; HM-MIFIB-V12 alone has six records
  (10-29, 12-10, 12-15, 12-16 ×3) on 6.12.112 including kmalloc-4k freelist
  and `bam_dmux` object-head corruption. So the crash class is **not unique
  to this MF601 unit**, though MF601's early-boot instances are distinctive.
- Only one MF601 OpenWrt unit (`fe41ca7`) has been tested; the spare MF601
  runs stock Android stably, and Null 6.6 on the test unit also panicked
  early (T32). Unit-specific hardware/rail/DDR weakness is therefore not
  excluded; a second MF601 and same-image HM-MIFIB-V12 run are needed to
  separate unit vs board/firmware.

Release recommendation: do not tag/promote production stable now. Freeze
this baseline and keep soaking; optionally update PR #251 truthfully (push
pending and reviewer/CI check) and, if an early image is needed, publish only
a TEST/prerelease labelled experimental with the known random-crash warning.
Stable gate suggestion: ≥24 h idle+traffic + ≥20 reboot/sysupgrade cycles
with zero oopses across ≥2–3 units (including another MF601 and an
HM-MIFIB-V12) plus a decision on the remaining corruption root cause.

### T36 — 2026-12-26: cross-board validation build — mifib-v12 on the 25.12.7 base

To test whether the 25.12.7 branch changes are stable on another board
(`mifib-v12`, current field unit stable on `release-9` for >1 day), built
`mifib-v12` locally from the same local branch:
`feat/mf601stc-v02-main-port` HEAD `7c799ef9` (functional tree clean,
`./build.sh guard` in sync, version `25.12.7-r1`, kernel `6.12.122`).

- Command: `./build.sh build mifib-v12` — **BUILD_EXIT=0, 432 s**; log
  `/home/shaanair/build-mifib-v12-25127.log`.
- Outputs in `openwrt/bin/targets/msm89xx/msm8916/`:
  - `...-mifib-v12-squashfs-boot.img` sha256
    `0c00abca94427a55be8b87bc02bb7dc339b148e3cfa2b4250d56d638059d8c88`
  - `...-mifib-v12-squashfs-sysupgrade.bin` sha256
    `c319b633a3b9afb2ffdc226cc2635fbc309447fe8eeaf3974b87e58bb25a2bc6`
    (45,220,124 B)
  - `...-mifib-v12.manifest` sha256
    `d247f66ffae3a730c68526c7a6176b784786c0e9ce4d59067e0a35f84b6a5d27`
    (`kernel - 6.12.122~b73ff9ff…-r1`, `base-files - 1725~be3d18fc70`)
  - `recovery-mifib-v12.img` sha256
    `433e4f40aef53ac311ed45b0ffb13db1cf48aa22ab4f3d840ce0b018d205d17c`
    (12,791,808 B)
  - `...-mifib-v12-firmware.zip` sha256
    `c6b5797573f54cf223932b571c414b3cd92417510c0f31f570101171165536b0`
- Boot kernel verified as `Linux version 6.12.122 … #0 SMP PREEMPT`;
  mifib-v12 cmdline is the base default
  `earlycon console=tty0 console=ttyMSM0,115200 root=/dev/mmcblk0p14 rootfstype=squashfs rootwait`
  (no `panic=5 oops=panic init_on_alloc/free`; those are MF601-only).
- Not flashed or pushed; waiting for user hardware soak on the mifib-v12
  unit. Testing plan: flash sysupgrade (backup first), run ≥24 h with
  idle/network load and reboot checks, watch `/sys/fs/pstore` + `dmesg`
  warnings; if clean, this validates the shared 25.12.7 branch for other
  boards while MF601 remains a warned/experimental release.

### T37 — 2026-12-26: mifib-v12 10-cycle normal reboot test on the 25.12.7 build

User restored the r9 config onto the fresh 25.12.7 `mifib-v12` image and
asked for a reboot soak. Ran 10 consecutive normal `sync; reboot` cycles
(graceful userspace reboot via `/sbin/reboot`), polling SSH over the USB
management link (`192.168.9.1`, host static `192.168.9.243/24` with no
default route) and archiving health/pstore/dmesg after each boot.

Result: **10/10 clean, no crashes or warnings.**

- All boot IDs changed per cycle:
  `5403b019…` → `218a456f…` → `d940e90b…` → `544a833f…` → `07e5b2d5…` →
  `d543b909…` → `e57c3c0d…` → `0b6308c7…` → `724a41de…` → `744e1cd6…`
- Each reboot returned in 46–52 s; uptime at first health capture ~37–39 s;
  `watchdog bootstatus=0`, `dmesg` warning/Oops/BUG count **0** on every cycle.
- No `Kernel panic`, `Unable to handle`, `Oops`, `Internal error` or kernel
  `WARNING:` signatures in any `dmesg` or archived `pstore` across all 10
  cycles.
- Host journal shows exactly one USB disconnect/re-enumeration per cycle
  (no hidden extra resets).
- Final boot (uptime ~62 s): `wwan0` up `100.69.148.121/30`, default via
  `wwan0`, ModemManager connected to Airtel, `wget http://openwrt.org` =
  HTTP_OK, Wi-Fi/LAN normal. (The earlier post-restore dead RX-on-`wwan0`
  bearer did not recur on any of the 10 reboots.)
- Host networking kept internet on WiFi only: NetworkManager profile
  `usb-test-nodflt` (`enu1i2` 192.168.9.243/24, `never-default=yes`, IPv6
  off); host default route stayed on `wld0`.
- Raw artifacts: `/tmp/opencode/mifib-reboot-test-20261226-215128/` with
  per-cycle `health.txt`, `dmesg.txt`, `pstore.txt` and `run.log`.

This is a clean reboot-stability pass for the shared 25.12.7 branch on
mifib-v12; longer soak and a fresh-overlay `sysupgrade -n` test remain.

### T38 — 2026-12-26: prepare 25.12.7-r1 release with experimental MF601 warning

User accepted the evidence (mifib-v12 10/10 reboot test; MF601 experimental
only) and directed release of **25.12.7-r1 for all boards with an explicit
MF601 warning**. Release preparation in the tree:

- `version` was already `25.12.7-r1` (base bump `3fb620df`).
- `RELEASE_NOTES.md` rewritten as the single `v25.12.7-r1` entry: prominent
  MF601 experimental warning (random kernel memory corruption open; keep
  backups; no frozen `recovery-mf601stc-v02.img` yet), 25.12.7/6.12.122 base,
  MF601 board summary, HARD reboot reset, adaptive battery current limiting,
  LCD/early-dashboard/recovery work, PR #247 fixes, mifib-v12 validation.
- `README.md`: added `mf601stc-v02` to Supported Devices with ⚠️ and an
  experimental warning paragraph; added MF601 to the GPT_RECOVERY/recovery
  board lists. `Docs/Boards/README.md` now links the MF601 notes.
- `Docs/Boards/MF601STC_V02.md` status/§19.4 records the release decision;
  `msm89xx/recovery/README.md` notes MF601 has no frozen recovery image yet.
- CI release workflow (`.github/workflows/build-and-release.yml`):
  - base-files release-floor check now treats a missing
    `releases/<base>/published-versions.json` (HTTP 404) as a normal first
    release on a new base (notice, not failure); real fetch/HTTP failures still
    gate.
  - generated `firmware.json` entries can carry per-device notes:
    `scripts/gen-firmware-manifest.py --device-notes DEVICE=TEXT` is passed the
    EXPERIMENTAL MF601 warning for `generic-mf601stc-v02`, so the LuCI
    firmware-upgrade page and `firmware-upgrade` CLI show it for that board
    only.
  - all 14 `diffconfigs/*` boards (including `mf601stc-v02`) are in the release
    matrix; `RECOVERY_SOURCE_TAG` remains `v25.12.6-r4` with the four frozen
    recovery assets it actually contains (MF601 recovery asset not uploaded).
- Mifib-v12 pre-release validation summary: built `mifib-v12` locally on
  25.12.7-r1 (`BUILD_EXIT=0`, T36); after `Perform Reset`, first fresh boot
  was clean but transiently lacked internet for ~2–4 min while
  `msm-firmware-dumper` populated `/lib/firmware` and LTE attached (expected);
  restoring r9 config rebooted into a TX-only dead first LTE bearer on `wwan0`
  (RX=0), which `modem-bearer-watchdog` recovered via Stage-3 SSR by moving
  the bearer to `wwan1` (internet + firewall reload verified); the subsequent
  10 normal reboot cycles were all clean (T37). The frozen r9-config backup
  used is `/tmp/opencode/mifib-v12-r9-config/r9-config-clean-20261226.tar.gz`
  (sha256 `c5ae1ff7…`).

### T39 — 2026-12-26: MF601 in fastboot; ramoops collected — early execute-from-non-exec panic

MF601STC_V02 (`fe41ca7`) was found in lk2nd fastboot (`18d1:d00d`). Used
`fastboot boot /tmp/opencode/revert-stage/boot-p13.img` (RAM-only, no flash
writes) to bring up the baseline system; it came up healthy as
`e10c9f4e-2e7f-4b78-a8ec-5b635f236cda` (LAN 192.168.8.1 via USB; p13
`f4b0f4ab…`, p14 `ab0d720f…` unchanged; `misc` all zero; `bootstatus=0`,
`warn=0`; runtime MGLRU set to `0x0000`).

Pstore from the failed boot before fastboot (`/tmp/opencode/mf601-ramoops-20261226-224729/`,
also copied to `Docs/Kernel Panics/dumps/2026-12-26-mf601-early-exec-nonexec-*`):

- `console-ramoops-0` 15,429 B: at **0.774513 s**,
  `Unable to handle kernel execute from non-executable memory at virtual
  address 0xffffb408872b7d00`; `ESR 0x8600000f` = IABT (current EL), level-3
  permission fault; CPU3 PID1 `swapper/0`, `pstate 600000c5 (-PAN)`;
  `pc = lr = 0xffffb408872b7d00`; call trace has only that address;
  `Code: 86686e50 ffffb408 00000000 00000000 (8668030c)`.
- With KASLR offset `0x340806600000`, the fault address maps to link
  `0xffff800080cb7d00` — inside the kernel's non-executable data/rodata mapping
  (near `__sched_class`/ro_after_init data), so this is a corrupted
  control-flow target, not a real code fault. Registers are garbage (e.g.
  `x17 = 0x3832312d73353337` = ASCII `735s-128`, a fragment of the
  `sitronix,st7735s-128128` string printed one line earlier by the st7735r SPI
  registration). Same random-victim corruption class as T14–T34.
- `0.959218 s`: `Kernel panic - not syncing: Oops: Fatal exception`;
  `2.127586 s`: `Rebooting in 5 seconds..`; pstore ended
  `ECC: 78 Corrected bytes, 0 unrecoverable blocks`.
- Record added: `Docs/Kernel Panics/2026-12-26-mf601-early-exec-nonexec-ramoops.md`
  (README row + incident count updated). The MF601 unit is currently up on
  the fastboot-booted baseline for further testing; T39 and the new panic
  record are left uncommitted locally while PR #251 CI is running (no push
  during CI to avoid cancelling the all-board build).

### T40 — 2026-12-27: MF601 stock `sbl1`/`rpm` flash gate, stress test and recovery re-verification

After the T39 evidence the user reflashed stock Android on the test unit and
left it in EDL; stock GPT and bootloader dumps were verified (`sbl1`
`25c52297…`, `rpm` `490cf353…`, `tz` `d3bc9ed2…`, `hyp` `d48bff77…`,
`aboot` `45f59d25…`).

**MF601-only flash gate (follow-up to PR #251):**

- `msm89xx/image/generate_firmware.sh` omits the DragonBoard `rpm.mbn` and
  `sbl1.mbn` from the MF601 firmware bundle; MF601 `firmware.zip` now contains
  only `aboot.mbn`, `hyp.mbn`, `tz.mbn`.
- `msm89xx/image/flash.sh` backs up this unit's stock `sbl1` and `rpm` from
  the device before `flash_gpt` (must be ELF and non-empty), then writes those
  saved images into the **new** OpenWrt GPT `sbl1`/`rpm` offsets after
  repartitioning. Only `tz`, `hyp` and `aboot` are replaced. Other boards keep
  the original five-file DragonBoard bootloader flash.
- `tests/flash-gpt/run.sh` extended with MF601/other-board gate tests and
  mutants: **55 passed, 0 failed**, self-check passed. Local
  `./build.sh build mf601stc-v02` → `BUILD_EXIT=0`; generated MF601 firmware
  zip contains only the three non-stock files.
- Clean migration on the unit:
  - saved stock `saved/sbl1.bin` = `25c52297…`, `saved/rpm.bin` = `490cf353…`
  - radio backup restored and read-back verified
  - first boot `5f594574-e279-458d-b00d-01a8a682b702`, LAN/Wi-Fi up, `warn=0`

**24-cycle warm-reboot test (stock `sbl1`/`rpm`):**

- Log `/tmp/opencode/mf601-stock-sbl1-cycles.log`: **23 successful boots**.
- Cycle 10: `wdt_bootstatus=32` and elapsed 80 s (vs 43–49 s normal), consistent
  with a hidden failed boot/retry.
- Cycle 24: after `sync; reboot -f` at 01:43:03 the unit never returned within
  150 s; it was dark off USB and required a battery pull (ramoops lost).
- Conclusion: stock `sbl1`/`rpm` may reduce crash frequency (longest run so
  far), but **still does not eliminate the random corruption**. MF601 remains
  experimental.

**30-minute mixed stress test (stock `sbl1`/`rpm`):**

- Script/logs under `/tmp/opencode/mf601-stress-run/` (`host.log`, `device.log`,
  pstore capture); baseline boot `64cd3e60-6da7-4e01-962d-22242d9c3b38`.
- Workload for 1800 s: 3×24 MiB tmpfs write/sync/sha256 loops, 2×16 MiB
  overlay ext4 loops, 2 CPU sha256 loops, `/proc`+`/sys` process churn,
  `sync; echo 3 > /proc/sys/vm/drop_caches` every 10 s, and 2 local USB SSH
  data streams (one each direction); no internet routing over USB.
- Result: clean — same boot_id throughout, `warn=0`, `bootstatus=16`
  (unchanged from battery power-on), temp 50–59 °C, MemAvailable 173–239 MiB,
  final pstore capture 0 bytes, all stress files/processes cleaned up.
- One clean stress run is encouraging but does not change the experimental
  status because the 24-cycle run had already failed.

**Recovery image re-verification:**

- p17 contained image sha256
  `a010fbb7a7944954ddcf064c673df2b519fe453f36592ec2e5a1b9d1e21d4276`
  (12,752,896 B); preserved at
  `/tmp/opencode/mf601-recovery-tested-20261227-024108.img`.
- `reboot-recovery -f` booted it: recovery boot_id
  `7e515dae-cd0f-4f6c-a408-1889265422d1`, `fb0` present, Wi-Fi AP
  `OpenWrt-Recovery` on `wlan0`, SSH `192.168.10.1`, web UI served,
  `/sbin/reboot-edl` present, no oops.
- `reboot -f` returned to production boot_id
  `af9b6e74-0cbd-4198-9321-b8830263cbd1`, model `MF601STC_V02`, `warn=0`.
- A local rebuild (`22381680…`, same size) was compared: identical kernel
  payload, same 75 initramfs entries and file contents; only 19 CPIO `mtime`
  values differ (build timestamp), so it is functionally identical. The
  hardware-tested `a010fbb7…` image is the one frozen for release.

**Release actions:**

- PR #251 merged (merge commit `b76d2ee2`); PR #247 closed as superseded.
- Release workflow `52007087614` dispatched from `main` for `v25.12.7-r1`.
- MF601 download-page assets to be replaced/added separately after the
  release finishes: gated `flash.sh`, gated three-file `firmware.zip`, verified
  `recovery-mf601stc-v02.img`, and updated `sha256sums`.
- Follow-up PR carries the gate/tests/docs and adds `mf601stc-v02` to the
  frozen-recovery workflow list; the verified recovery image is uploaded to
  the frozen recovery source tag so later releases attach it automatically.

### T41 — 2026-12-27: MF601 failover target → recovery, recovery → fastboot, UFI001B A2 hold

User requested these source changes for the next firmware build (explicitly no
local firmware compile/flash this round; existing `v25.12.7-r1` build is not
changed):

- **MF601 boot-failover target is now recovery** after three failed boots:
  - lk2nd patch `001` selects `boot_into_recovery = 1` when
    `BOOT_FAILOVER_TARGET_RECOVERY` is defined, else keeps the previous
    `boot_into_fastboot = 1` default.
  - `generate_firmware.sh` maps `*mf601stc-v02*` to
    `_auto_failover=recovery` (all other boards default `fastboot`), supports
    `BOOT_FAILOVER_TARGET=recovery|fastboot` as an explicit override, includes
    the target in the lk2nd build-cache stamp, strips stale
    `DEFINES += BOOT_FAILOVER_TARGET_RECOVERY=` lines, and emits
    `DEFINES += BOOT_FAILOVER_TARGET_RECOVERY=1` for MF601 only.
  - `tests/lk2nd-fastboot-failover` updated to 10 checks (target selection in
    patch, MF601 recovery target, other-board fastboot default, comments);
    local run will be recorded with the follow-up commit.
- **Recovery can now reboot back to fastboot**:
  - new executable `msm89xx/recovery/irfs/sbin/reboot-bootloader` invokes
    `/sbin/reboot-mode-raw bootloader` (a symlink to `reboot-mode-raw` would
    default to `edl`, so a wrapper is used).
  - recovery web UI (`www/index.html`) adds **Reboot to Fastboot** and
    `www/cgi-bin/power` accepts `action=fastboot` → `/sbin/reboot-bootloader`.
  - recovery `/init` banner/status and `lcd_banner` mention
    `/sbin/reboot-bootloader`; `Docs/RECOVERY/README.md` and
    `msm89xx/recovery/README.md` document it.
  - Built locally with `./build-recovery.sh mf601stc-v02` (size 12,752,896 B,
    sha256 `4318bb3253e5150b219a50781cee7af3c8ebb7a06f9b6fb2a5cde0bdab572801`)
    and tested on hardware: p17 write verified by readback, `reboot-recovery -f`
    booted `c932e329-…` with fb0, SSH, Wi-Fi AP and web UI `Reboot to Fastboot`;
    both `/sbin/reboot-bootloader` and `POST /cgi-bin/power?action=fastboot`
    reached fastboot (`18d1:d00d`, `fe41ca7`), then `fastboot reboot` returned to
    production `5923dd0c-…` (`warn=0`). The new image was uploaded to the
    frozen-recovery source tag `v25.12.6-r4` (clobbering the old `a010fbb7…`
    asset).
- **UFI001B enables the A2 modem hold**:
  - patch `806-arm64-dts-qcom-add-msm8916-generic-ufi001b.patch` now adds
    `&bam_dmux { qcom,a2-pin; };` (same driver-managed `pm_runtime_forbid()`
    hold as HMUF02-V5/UF02/UZ801/UFI003/etc.); patch `851`/`849` comments and
    `msm89xx/base-files/etc/config/modem-watchdog` and `Docs/Boards/UFI001B.md`
    updated accordingly.
- **PR #254**: all of the above were merged into `main` as `c1593133`; the
  old in-flight release workflow was cancelled and a fresh `25.12.7-r1`
  build was dispatched from merged `main`, so the rebuilt recovery image
  (`4318bb32…`) and the gated MF601 flash/firmware assets are built/attached
  automatically. (At the time T41 was written the old workflow was still
  running; this paragraph records the follow-up.)

### T42 — 2026-12-27: documentation refresh; fastboot bootloader unlock

- Stock MF601 `aboot` inspection confirmed the fastboot command table has
  legacy `oem unlock` and `oem device-info` plus `Device unlocked: %s` /
  `use_signed_kernel=…, is_unlocked=…`. Unlike DragonBoard
  `emmc_appsboot.mbn` it has no `flashing unlock` command. Documented the
  procedure and caveats in `MF601STC_V02.md` §15.3.
- Refreshed stale cross-repo documentation: `README.md` (shipped recovery
  images, MF601 feature/recovery rows, current `qcom,a2-pin` enablement
  including UFI001B and MF601, stock-MF601 fastboot unlock note),
  `RELEASE_NOTES.md` (PR #254 changes in 25.12.7-r1), `Docs/RECOVERY/README.md`
  and `msm89xx/recovery/README.md` (nine GPT_RECOVERY boards, MF601 key),
  `Docs/ANDROID_BOOTLOOP_RECOVERY.md` (MF601 `oem unlock` note), and board /
  release docs with stale counts or "next release" wording.
- No bootloader or firmware code changed in this documentation-only commit.

### T43 — 2026-12-28: stock-sbl1/rpm stability check; rebuilt 25.12.7-r1

- Bench unit at `192.168.8.1` (`mf601stc-v02`, boot id
  `5fb55ab5-7886-439a-a960-2b1e4b132741`): uptime **17 h 34 m** (`63,285 s`),
  `bootstatus=0`, load normal, MemAvailable ~255 MiB, modem present, **0**
  panic/Oops/WARNING signatures in the current `dmesg`. The pstore file is the
  previous pre-flash boot ending in the deliberate EDL reboot, not a crash.
- Live bootloader partitions match the saved stock copies: `sbl1`
  `25c52297d27166a991aaabf083da828396e422508a4c89dfebde548bbc449fcf`,
  `rpm` `490cf3531ba5cd0b441075dbba6fc2f9324ebc7fdd89ecc1ce3cf6f0404f116e`,
  matching `/home/shaanair/mf601-ci-flash/saved/{sbl1,rpm}.bin`. The earlier
  instability is attributed to flashing non-stock `sbl1`/`rpm`.
- Rebuilt `25.12.7-r1` from current `main` (includes #256, #258, #259, #260)
  and promoted it to production after CI + bench validation; earlier `r1`
  test-build devices must reflash manually because the version is unchanged.

- PR #247 user-feedback audit folded into the rebuild: battery DTS now matches
  the spare stock Android unit at `192.168.100.1` (generic vendor reference
  `qrd_skub_4v2_1400mAh`; physical pack is 3000 mAh and design capacity/OCV
  stay at 3000 mAh; `max-voltage-uv=4200000`, `vddmax-mv=4200`,
  `vddsafe-mv=4350`): patch 896
  makes `pm8916_lbc` use `constant-charge-voltage-max-microvolt`, so MF601
  keeps the 4.20 V charge target with a 4.35 V design/health ceiling. PBL
  `FORCE_USB_BOOT`/`FB` test-pad EDL entry documented, `kmod-nf-conntrack-netlink=y`
  enabled and `ip-full` selected in place of the default `ip-tiny` variant,
  a compact 128×104 `lcd-dashboard` layout added and
  selected by default on MF601 for the M9S-LCD bezel, and generic/unknown
  carrier MCFG handling now activates the official `Gen_3GPP` profile plus
  `volte-setup` IMS EFS items when `ufi-voice` VoLTE is enabled. Remaining
  feedback items not changed here are recorded in the PR audit: MPSS auth
  retry script, watchdog SSR retry/board default, and diag_efs 0x7d escaping.

### T44 — 2026-12-28: rebuilt 25.12.7-r1 build, release assets and MF601 smoke test

- Release build `52197210476` on `main` (`39f1cb36`, PR #265 build fixes)
  succeeded for all 14 boards and published `v25.12.7-r1` (106 assets). The
  first two attempts failed on the stale patch 889 DTS hunk header (515 vs
  520 lines) and the `ip-full`/`ip-tiny` conflict; PR #265 fixed both (also
  verified locally with kernel `cpp`+`dtc` and OpenWrt `make defconfig`).
- Downloaded release assets verified: 14 sysupgrade images, MF601 `flash.sh`
  with required recovery preflight, MF601 firmware zip containing only
  `aboot.mbn`/`hyp.mbn`/`tz.mbn`, and frozen `recovery-mf601stc-v02.img`
  `4318bb32…`; all hashes match `sha256sums`.
- Installed the rebuilt `25.12.7-r1` on the MF601 bench unit with
  `sysupgrade -n` of the release sysupgrade image
  (`b66545c6…`). Stock bootloaders and radio were not touched: live
  `sbl1` `25c52297…` and `rpm` `490cf353…` match
  `/home/shaanair/mf601-ci-flash/saved/{sbl1,rpm}.bin`; `tz`/`hyp`/`aboot`
  stayed at their existing hashes.
- First boot (`48a81834-59f7-4fe5-8b99-cb54920ecac5`) verified: version
  `25.12.7-r1`; battery `voltage_max_design=4350000`,
  `constant_charge_voltage_max=4200000`, health `Good`; `lcd-dashboard` r8
  with `layout=compact` in UCI and `/var/run/lcd-dashboard/view`; `ip-full`
  installed and `/sbin/ip -> /usr/libexec/ip-full` (no `ip-tiny`),
  `kmod-nf-conntrack-netlink` installed, `qcom-carrier-autocfg` r20; Wi-Fi AP
  `OpenWrt`, USB `usb0`/`br-lan` up; no panic/Oops/real WARN in `dmesg`.
- Plain `sync; reboot` returned cleanly as boot id
  `0240ab4c-3768-4933-8f9a-6dc4fa26ae49` (about 44 s uptime at first SSH);
  `sbl1`/`rpm` hashes unchanged, battery/compact settings persisted, pstore
  previous-boot console had no panic/Oops.
- Cellular data could not be verified with the bench BSNL/CellOne test SIM:
  ModemManager reports `state: searching` with LTE
  `no-cells-in-location-area` network rejection; the #261 fix did re-enable
  the modem after the power cycle (`disabled -> enabling -> searching`).
  Modem signal was present (LTE RSSI -84 dBm, RSRQ -14 dB, SNR 7.4 dB).

### T45 — 2026-12-28: optional fourth LCD status strip, hardware test on MF601

- Added `lcd-dashboard` `layout=status`: keeps the compact top 128×104 bands
  and uses the remaining bottom 24 px for a fourth strip with two-line cells
  (`VPN`/`ON|OFF|ВКЛ|ВЫКЛ`, `CALL`/`IDLE|RING`, `SMS`/unread count). `layout=compact`
  remains the MF601 default for stock clipped bezels; status is opt-in for
  housings exposing the full 128×128 panel. Config/ctl/collector/LuCI updated
  (same package release r11, LuCI r7).
- Local package build (`./build.sh package lcd-dashboard mf601stc-v02` and
  `luci-app-lcd-dashboard`) installed on the MF601 bench unit:
  - `layout=compact`: framebuffer rows 104–127 all black.
  - `layout=status`: rows 104–127 render `VPN` / `CALL` / `SMS` labels and
    `OFF` / `IDLE` / `0` values; with mock `vpn=on call_active=1 sms_unread=3`
    the feedback values render green (`ON`, `RING`, `3`). Tested via fb0
    capture (132×132 RGB565) and ASCII decode; all three cells fit 42 px
    without crossing separators.
- Offline tests: `tests/lcd-render/run.sh` 51 previews + pipeline pass;
  `tests/lcd-timeout/run.sh --self-check` 11/11; `tests/board-profile/run.sh`
  105 passed.

### T46 — 2026-12-28: anti-aliased LCD font and icons, hardware test on MF601

- Replaced the 5×7 monospaced bitmap text with two embedded 4-bit
  anti-aliased Noto Sans atlases (SemiBold 9 px for labels/status strip,
  Regular 15 px for main lines), covering ASCII and Cyrillic, blended into
  RGB565/XRGB8888. Replaced all hand-drawn rect icons with 4-bit
  anti-aliased masks generated at 8× supersampling (33 masks: signal bars,
  SIM, Wi-Fi/router states, traffic arrows, battery fill levels, bolt,
  VPN lock/shield, SMS/call and alert arrows).
- Improved alert layout: with an alert plate the operator moves below it and
  the top-left label is raised to the top row and fitted, so neither overlaps
  the plate or operator. `icon_set=modern` now also works on the MF601's
  132×132 framebuffer (the old `xres==128` guard silently forced classic).
- Package `lcd-dashboard` r12 (`PKG_LICENSE:=GPL-2.0-only AND OFL-1.1`),
  LuCI unchanged at r7. Generator tools (`tools/gen-font.py`,
  `tools/gen-icons.py`) and `LICENSE.NotoSans` are tracked; generated headers
  are committed so the OpenWrt build only needs a C compiler.
- Local tests: `tests/lcd-render/run.sh` 51 previews + pipeline pass;
  `tests/lcd-dashboard/run.sh --self-check` 3/3; `lcd-timeout` 11/11;
  `lcd-preferences` 31/31; `recovery-dashboard` 42/42; `lcd-early-boot`
  17/17; `lcd-panel-firmware` 9/9; `board-profile --base-ref origin/main`
  98/0.
- Local r12 installed on the MF601 bench (`192.168.8.1`): fb0 captures at
  132×132 RGB565 show crisp anti-aliased `CellOne`, `SSID:OpenWrt`,
  `KEY:NONE`, `VPN/OFF`, `CALL/IDLE`, `SMS/0`; classic and modern icon sets
  both render, compact rows 104–127 stay black, status strip fits 42 px
  cells. Snapshot kept in `scratch/mf601`/host `/tmp/opencode` captures only
  (no repo binary assets).

### T47 — 2026-12-28: MF601 network/speed/temp tiles, wake text flash, battery gauge

- Dashboard refinements (packages `lcd-dashboard` r13, `luci-app-lcd-dashboard`
  r8):
  - First row now reports network status: carrier name only when the SIM is
    present and ModemManager reports `registration: home|roaming`; otherwise
    `No SIM` or `No Network` (localised to Russian in the renderer). With
    signal bars on the left the text uses the full remaining 96 px so
    `No Network` stays on the large font.
  - MF601's second row is now `DATA / WIFI / BATTERY / TEMP` (fresh
    uci-defaults + one-shot migration of the old `sim/wifi/traffic/battery`
    order in `95-lcd-dashboard`; `lcd-dashboard-ctl --reset` uses the same
    board defaults).
  - `traffic` (DATA) shows the current combined `wwan0` throughput formatted
    as `B/s`, `K/s` or `M/s` (timestamped byte deltas between collector runs);
    the up/down arrows still show RX/TX activity.
  - `cpu_temp` (TEMP) now shows an anti-aliased thermometer symbol on top and
    the hottest thermal-zone temperature below, coloured green `<60 °C`,
    yellow `60–74 °C` (new theme option `color_tile_warn`, default `#f9a825`)
    and red `>=75 °C`. The collector takes the maximum across all valid
    thermal zones (CPU clusters, modem, GPU, camera, PMIC) instead of stopping
    at the first CPU zone.
  - `lcd-dashboard.init` detaches fbcon from fb0 once the dashboard service
    starts (`vtcon1/bind=0`).  The MF601 keeps `console=tty0` for early boot
    diagnostics, but kernel log lines (`bam-dmux` watchdog every ~60 s) can
    no longer overwrite the dashboard for 1–4 s after a wake/press; ttyMSM0
    remains the serial fallback. Verified by injecting `/dev/kmsg`: fb0 MD5
    stayed identical before/after.
- Battery capacity stabilisation (patches 897/898, MF601 DTS battery node):
  - The PM8916 VM-BMS is voltage-only; charging at 450 mA raises the terminal
    by ~79 mV, and the steep 4.0 V OCV table turned that into 74 % ↔ 96 %
    jumps that also made `battery-charge-limit` oscillate every ~50 s.
  - Added `factory-internal-resistance-micro-ohms = <176000>` on the MF601
    battery node (measured 79.1 mV / 0.45 A) and taught `pm8916_bms_vm` to
    subtract `I * R` when charging, keep the reported capacity to at most
    1 % per FIFO update (~50 s), and never let capacity rise while not
    charging (avoids post-charge surface-charge bounce).
- Local checks: `tests/lcd-render/run.sh` 57 previews + pipeline pass;
  `lcd-dashboard` 3/3; `lcd-timeout` 16/16; `lcd-preferences` 31/31;
  `recovery-dashboard` 42/42; `lcd-early-boot` 17/17; `lcd-panel-firmware`
  9/9; `board-profile --base-ref origin/main` 98/0.
- Flashed local test image (25.12.7-r1 + patches/package changes, sha
  `d5641edb…`) on MF601 via sysupgrade, new boot id
  `83aed3a8-5fc0-474d-93e4-137979cf58f8`, config preserved (`layout=status`,
  `classic`, tiles `traffic/wifi/battery/cpu_temp`), DTB carries the 176 mΩ
  property, vtcon bind 0, LCD shows `No Network`, `0B/s`, temperature icon +
  value and the status strip. After boot, capacity stayed at 85 across
  several FIFO updates while the terminal relaxed from 4.123 V to 4.094 V
  instead of jumping; with `battery-charge-limit` temporarily stopped and
  450 mA charging forced, the terminal rose to 4.10 V (uncompensated would
  be ~96 %) while reported capacity stepped only 85→85→84→83 (at most 1 %
  per FIFO update), and after restoring the service it resumed normally at
  80 %.

### T48 — 2026-12-28: MF601 four-row status layout default; README badge refresh

- MF601 fresh-flash defaults and `lcd-dashboard-ctl --reset` now select
  `layout=status` (the four-row layout: network status top, DATA/WIFI/BATTERY/
  TEMP row, SSID/KEY bottom, VPN/CALL/SMS strip) matching the reference bench
  unit at `192.168.8.1`. A one-shot `layout_defaults=status` migration moves
  old units still on the shipped `compact` default; explicit later choices are
  kept, and `compact` remains selectable for clipped bezels.
- README top badge is centered and the animated WebP subtitle now reads
  `BASED ON OPENWRT LATEST STABLE BRANCH`; links below it are `All releases ·
  Release notes · SHA-256 checksums`.

### T49 — 2026-12-29: r2 shared-rootfs validation; MF601 `ra_start_rate=135`

- I flashed the r2 shared-rootfs sysupgrade image over the r1 test install on
  the MF601 bench (192.168.8.1, keep settings). It returned in ~50 s with
  `DISTRIB_RELEASE='25.12.7-r2'`, board profile `mf601stc-v02,generic`, the
  runtime cmdline intact, `ra_start_rate=-1` from the preinit hook, AP
  `OpenWrt` up, LCD dashboard and the gated battery/voice services running,
  and the saved configuration preserved. Backed up config:
  `/home/shaanair/mf601-r2-test/mf601-r1-config.tar.gz`.
- Hardware A/B of the MF601 WCN3620 RA start rate contradicted the old
  "firmware rejects 135" claim:
  - runtime `wifi down; echo 135 > .../ra_start_rate; wifi up` logged
    `ra_start_rate override 135` and `phy0-ap0` came back up; no
    `hal_start response failed`;
  - a rebuilt image whose preinit hook wrote `ra_start_rate=135` cold-booted
    on the MF601 through `sysupgrade -v` (keep settings) at uptime ~50 s with
    `ra_start_rate override 135`, `ra=135`, no error, and the AP serving;
  - throughput was measured in both directions with a spare RTL8188FTV USB
    client (`wlu1`, static 192.168.8.50/24, never default route). The client
    was also moved to channel 11 because channel 1 carried the host's strong
    Home-Mifib-v12 AP; on channel 11 the client's 2.4 GHz link was still
    noisy/short-range and rate adaptation oscillated for both values
    (~0.5-0.7 MB/s sustained downlink, 3-5 MB/s upload), so the A/B
    throughput difference was inconclusive. Startup and traffic worked with
    `135`, which is the point.
- Removed the MF601-only workaround package (`packages/wcn36xx-mf601`), its
  manifest/DEVICE_PACKAGES entries, and the recovery `ra_start_rate=-1`
  override. All boards now use the shared patch-464 default `135`. The old
  T5/T9/T15/T17 claims that the MF601 firmware rejects `135` came from the
  December bring-up stack and did not reproduce with the r2 stack on this
  unit (same WCN3620 CRM `00110` / API 1.5.1.2).

### T50 — 2026-12-29: MF601 kernel cmdline aligned; bootloader-only update validated

- Removed the MF601 per-board `cmdline` override from
  `msm89xx/boards/mf601stc-v02.json` and regenerated the profile database and
  device blocks. MF601 now uses the shared default:
  `earlycon console=tty0 console=ttyMSM0,115200 root=/dev/mmcblk0p14 rootfstype=squashfs rootwait`
  Removed extras: `ignore_loglevel`, `panic=5`, `oops=panic`,
  `init_on_alloc=1`, `init_on_free=1` (`maxcpus=1` was already gone).
  These were console/crash-capture workarounds from the pre-stock-`sbl1`/`rpm`
  investigation, not hardware requirements.
- Updated `board-profiles`, `lk2nd-extlinux`, `lk2nd-fastboot-failover` and
  `lk2nd-extlinux` static checks to expect the shared cmdline and no old
  extras. `./build.sh build-all` (172 s), `./build.sh guard`,
  board-profiles (73 + self-check), board-profile (105, 3 skipped +
  self-check), lk2nd-extlinux (15), lk2nd-fastboot-failover (16),
  shared-rootfs (33), recovery-dashboard (44) and boot-failover-clear (8) all
  pass.
- Hardware: `sysupgrade` updated `extlinux.conf`, but `/proc/cmdline` still
  showed the old extras because lk2nd's extlinux loader prefers
  `lk2nd,cmdline` from its control DTB. Ran
  `flash.sh --mode bootloader --board mf601stc-v02 --yes` over EDL from the
  freshly built `flash.sh` + `firmware.zip` (no recovery staged, so the
  recovery partition was left untouched). The script's read-only check
  reported current `sbl1`/`rpm` as non-DragonBoard and wrote only
  `aboot`/`hyp`/`tz`.
- After the bootloader update and reboot: `/proc/cmdline` is exactly
  `earlycon console=tty0 console=ttyMSM0,115200 root=/dev/mmcblk0p14 rootfstype=squashfs rootwait`;
  `DISTRIB_RELEASE='25.12.7-r2'`, `ra_start_rate=135`, AP `OpenWrt` channel 1
  up, CPUs `0-3` online, LCD/battery/voice services up, no new Oops/panic
  (only old pstore record remains). The host default route stayed on `wld0`
  throughout; USB was used only for local management/EDL, never for
  internet.

### T51 — 2026-12-29: LCD dashboard colour order, icons, Wi-Fi/VPN/battery states

- **MF601 panel colour order:** visual feedback showed red `tile_off` states
  rendering blue (and blue backgrounds/tiles wrong). The panel is RGB-wired,
  so `lcd_colour_order=rgb` is now in the MF601 runtime profile and used by
  `94-lcd-colour-order`, `06_lcd_early_logo`, `lcd-dashboard-ctl --reset` and
  `lcd-recovery-collect`. Existing configs migrate once via
  `colour_order_defaults=mf601-rgb`; because a config-preserving sysupgrade
  keeps old overlay uci-defaults whiteouts, the migration lives in the
  always-started `lcd-dashboardd` as well as `95-lcd-dashboard`.
- **Icons/states (`lcd-dashboard` r18):**
  - Traffic arrows: 11x16 masks generated with exact subpixel coverage
    (solid 3px/5px shafts), centered in the 32px tile, and always `tile_on`
    brightness (activity uses thick arrows) so DATA is no longer faded.
  - Battery: charging bolt drawn in classic + modern; new 9x12 cutout mask.
    Collector reports `charging=1` when BMS is Charging/Full or any USB
    power supply is online (`usb_online=1`), covering the 85% hold state.
  - Wi-Fi: AP icon green while AP is healthy even with 0 clients; W0/count
    label red at 0 clients or AP error (separate icon/label colours).
  - VPN: `off` blue, `on` green, `down` (enabled but no tunnel up) red.
    Collector detects tunnel iface flags correctly (`<UP,>`/`,UP,` instead of
    the old broken `' UP '` match), plus configured WireGuard/AmneziaWG,
    OpenVPN, Tailscale and ZeroTier enabled states.
- **Tests:** `tests/lcd-render/run.sh` 67 previews + mutation + pipeline
  (including new `collector-vpn` off/down/on), `lcd-dashboard` 3/3,
  `lcd-preferences` 31/31, `lcd-timeout` 16/16, `lcd-early-boot` 17/17,
  `lcd-control-toggle` 8/8, `lcd-panel-firmware` 9/9, `recovery-dashboard`
  44/44, `board-profiles` 73/self-check, `board-profile` 105/self-check.
- **Hardware (r18 sysupgrade keep settings):** booted with
  `colour_order='rgb'` + `colour_order_defaults='mf601-rgb'`; fb capture shows
  green data arrows/text, green Wi-Fi icon + red W0, green battery with dark
  charging bolt (`battery=100 charging=1 usb_online=1`), blue VPN OFF.
  Created a temporary `wg0`: `vpn=down` gave red OFF, `ifup` gave `vpn=on`
  and green ON, deleting gave `vpn=off` and blue OFF (state restored off).
- **Battery 100% / 85% limit:** confirmed limit active — `battery-ctl` shows
  `limit 85`, `charge_enabled 0`, `status Not charging`, log
  `cap 100% >= limit 85%: charging stopped (CHG_EN=0, hold 90 mA)`. The pack
  was already above 85% so it is held at 100% until it drains to 80%; the
  dashboard correctly shows the raw gauge capacity (100%).
- **PR #283 merged (lcd-dashboard r19):** `gh pr merge 283` merged
  `fix/lcd-dashboard-live-settings-wan` into `origin/main` (`75d20a5a`); it is
  merged into the r2 test branch with `PKG_RELEASE:=19`. The PR adds live
  interval/redraw scheduling, collector publication locking and active modem
  `l3_device` traffic/IP tracking, plus `tests/lcd-dashboard-timing` and
  `tests/lcd-dashboard-modem`. The timing fixture now stubs `board-profile`
  for the r2 shared-rootfs `has lcd` gate.
- **PR #287 merged (lcd-dashboard r20):** `gh pr merge 287` (`951f6b5c`)
  adds short-write failure handling so a truncated view file fails the
  collection instead of publishing a partial view, and stops save/restore from
  reporting success after a failed publication. Merged cleanly into r2 on top
  of the r2 test-branch additions.

### T52 — 2026-12-29: clean migration path when no frozen recovery exists

- Added `flash.sh --allow-missing-recovery` for `--mode migrate` and
  `--mode repartition`. Default behavior still refuses when the GPT has a
  recovery partition and `recovery-<board>.img` is absent; with the explicit
  flag the migration/repartition completes but warns that the recovery
  partition contains no working rescue image. The verified recovery image can
  be flashed later with `--mode bootloader` when available.
- Rejected the cross-board recovery placeholder idea (e.g. flashing
  mifib-v12/mifid images under other boards' names); a mismatched recovery
  carries the donor DTB/kernel/WiFi NV and is not a trustworthy rescue system.
  Updated `RELEASE_NOTES.md`, `README.md`, migration guide, recovery README
  and MF800B-LCD owner guide to document the flag and the four boards without
  frozen recovery assets (`mf800b`, `mf800b-lcd`, `jz02`, `jz08c-v50`).
- `tests/flash-gpt/run.sh --self-check` passes 128/0 plus self-check
  (migrate/repartition with flag, empty file treated as missing, warning text,
  no recovery write, and flag rejected for other modes).
- Follow-up before r2 release: merged PR #288 and uploaded the verified
  `recovery-mf800b-lcd.img` to `v25.12.6-r4` (downloaded back; size
  12,177,408 B and sha256 `a5ca870c…` matched). r2 now ships that image too;
  only `mf800b`, `jz02` and `jz08c-v50` remain without frozen recovery
  images.
