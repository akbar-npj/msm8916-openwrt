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

**Verified on hardware, 2026-12-25 (T20–T24):**

- **Early LCD on normal boot and recovery** — `panel-mipi-dbi` is a
  boot-stage module and `06_lcd_early_logo` paints the logo from preinit at
  ~3.4 s (recovery: dashboard from ~1.7 s). The same preinit hook starts an
  early dashboard daemon, so the normal-boot dashboard is visible from
  ~5.4–5.6 s instead of ~25 s; procd takes over the daemon at
  `S18lcd-dashboard`.
- **Recovery** — LCD dashboard (no SIM/cellular fields), 45 s idle blank,
  single-press toggle, double-press reboot to production, pstore mount and
  lk2nd failover cookie clear all verified on the final image. Recovery
  reuses the production `lcd-control`, `pwrkey-monitor` and
  `rc.button/power` scripts.
- **Reboot reset type** — patch `813` now programs PM8916 PON PS_HOLD to
  WARM_RESET on every normal restart (and SHUTDOWN on poweroff). Without
  this, a kernel reboot could inherit a stale PON reset type and power the
  unit off instead of resetting it.
- **MF601 EDL key / failover** — `EDL_KEY_GPIO=34` active-low restore and
  `BOOT_FAILOVER_COUNT=3` are in `aboot.mbn` and the unit's aboot carries
  `EDL key pressed` / failover strings.
- **PR #247 non-board fixes** — sysupgrade no-misc handling, firstboot
  `192.168.8.1` CIDR fix, CI board picker, `build.sh -j$(nproc)` OOM fix and
  the OPP `dev_err_probe` patch (`894`) are cherry-picked.

**Still open — random kernel memory corruption.** T14's board-scoped ICC
node disable fixed the immediate ICC-triggered resets and is kept, but
pstore shows the same random-victim corruption still occurs on the current
tree with `bimc`/`pcnoc`/`snoc` disabled (crashes at 0.3–12 s and a
`clear_inode` `nrpages` underflow during sysupgrade unmount). The
`init_on_alloc=1 init_on_free=1` cmdline mitigation reduces early-boot
failures (4/4 clean manual reboots, successful `sysupgrade -n`) but does
not prove the corruptor is gone. See T23 for the evidence and raw crash
signatures.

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
EDL invocation hit the documented trap in `MF601STC_V02.md` §15.4: **one EDL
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
