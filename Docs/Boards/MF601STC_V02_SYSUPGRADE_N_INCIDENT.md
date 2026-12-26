# mf601stc-v02 — `sysupgrade -n` regression incident (2026-12-21)

Status: **resolved 2026-12-21** — cause identified and the fix verified on
hardware. The sysupgrade platform scripts were reverted to main (no misc
handling at all); after reflashing, `sysupgrade -n` reboots normally and a
plain reboot is clean. The boot-failover rescue path was also verified on
hardware (forced failing boots land the device in fastboot). The original
observation report is kept below for the record.

## Resolution (2026-12-21)

- **Cause:** the misc-partition handling introduced by `7f0076d4`
  (`clear_failover_cookie`: whole-partition erase on `sysupgrade -n`).
  The dark-boot behaviour disappeared once that code was gone.
- **Fix:** `msm89xx/base-files/lib/upgrade/platform.bash` and
  `platform.sh` reverted byte-identical to `main` (no misc writes from
  sysupgrade; the failover cookie is cleared only by
  `S99recovery-bootcount` on a healthy boot, as on mainline).
- **Tests:** `tests/sysupgrade-failover/run.sh` rewritten to assert main
  behaviour (misc byte-identical after `do_upgrade`, keep and `-n`);
  proven to fail against the pre-revert code (14 failures). Full project
  sweep: all suites green.
- **Hardware verification (2026-12-21, device 192.168.8.1):**
  1. EDL flash of aboot + boot + rootfs from the 19:05 rebuild → boots.
  2. `sysupgrade -n` with the new firmware → reboots successfully (the
     original regression: dark screen, battery-pull recovery — gone).
  3. Plain reboot → boots normally.
  4. Forced failing boots → device lands in **fastboot**, confirming the
     aboot boot-failover path (`BOOT_FAILOVER_COUNT=2`) works end to end.

## What was flashed

| Component | Artifact | Commit in play |
|---|---|---|
| aboot (lk2nd+aboot) | `firmware.zip` → `aboot.mbn`, flashed via EDL | `7f0076d4` (boot-failover patch, `BOOT_FAILOVER_COUNT=2`, fastboot target, **no EDL/GPIO key**) |
| boot | `squashfs-boot.img` via EDL | same build |
| rootfs | `squashfs-system.img` via EDL | same build |

Verified good before the test: device booted normally, 4 CPUs online,
failover cookie in misc read all-zero (the `S99recovery-bootcount` hook
clears it), no panics/reboots in `logread`.

## Observed behaviour with `sysupgrade -n`

1. `sysupgrade -n -v /tmp/sysupgrade-test.bin` runs, device reboots.
2. **Screen goes dark — no sign of life.** Not reachable on LAN, no USB
   enumeration on the host, no ping. (Not EDL — EDL would enumerate as a
   Qualcomm 9008 device.)
3. Only recovery: **pull the battery, reinsert it while the USB cable stays
   connected to the laptop.**
4. After battery reinsert the device **boots to recovery** (recovery HTTP
   server reachable — dashboard renders).
5. From the recovery dashboard, `reboot`: **sometimes** boots normally,
   **sometimes** returns to recovery again after the dashboard is displayed
   on the LCD.

## Working model (unconfirmed)

`misc` (mmcblk0p16, 1 MiB) carries three independent boot-state records:

- page 0 — FFBM cookie,
- page 1 — **recovery BCB** (`boot-recovery` → aboot boots the recovery
  partition),
- last 512-byte block — the lk2nd/aboot **boot-failover cookie**
  (`LKFC` magic + count; ≥ `BOOT_FAILOVER_COUNT` → fastboot, count cleared
  on trip).

`sysupgrade -n` (commit `7f0076d4`) erases the **entire** misc partition
(`dd bs=512 count=2048`), so after a clean flash none of these should be
set — in theory. Two candidate explanations for the observation:

1. **The flashed sysupgrade.bin predates the misc-erase fix.** The
   sysupgrade artifact used for this test was built 17:23 while the
   rootfs staging dir does contain `clear_failover_cookie`; if the image
   packaging did not pick it up, the old code (tail-block-only zeroing)
   ran and any pre-existing BCB/FFBM in misc survived the flash.
2. **Something writes the BCB during the post-flash first boot** (e.g. the
   recovery-bootcount hook or a failing-service path issuing a
   `reboot,boot-recovery`), which then diverts every subsequent boot to
   recovery until something clears misc. The intermittent "sometimes normal,
   sometimes back to recovery" pattern after a recovery reboot fits a BCB
   that is set and cleared by different code paths.

Also note: after a battery pull the PMIC may keep the USB/UART rail in a
state where the dark first boot is actually stuck rather than simply
silent — indistinguishable without a serial console.

## Recovery procedure (field-tested)

1. Disconnect power; **remove the battery**.
2. Keep the **USB cable connected to the laptop**.
3. Reinsert the battery. The device boots to recovery.
4. Reach the recovery HTTP dashboard, `reboot`. Repeat step 2–4 if it
   lands back in recovery.
5. Once booted normally, immediately clear misc to drop any stale BCB:
   `dd if=/dev/zero of=/dev/mmcblk0p16 bs=512 count=2048` then reboot.

## Next diagnostic steps (superseded — kept for the record)

- [x] Verify the sysupgrade image actually contains the `7f0076d4`
      `platform.bash`: done in reverse — the 17:23 build was confirmed to
      contain `clear_failover_cookie`; the 19:05 rebuild was verified to
      contain the reverted (main) scripts, byte-identical.
- [x] Reproduce with the OLD rootfs (pre-`7f0076d4`) to bisect whether the
      regression comes from the misc-erase change itself: resolved without
      needing the bisect — reverting the scripts removed the behaviour.
- [ ] (Optional, for future incidents) Attach a serial console for the next
      clean-flash test — the dark screen phase would be diagnosable with it.

## Related commits

- `7f0076d4` bootfail: clear_failover_cookie erases whole misc partition on
  sysupgrade -n — **confirmed cause**; its changes to the two sysupgrade
  scripts were reverted (working tree, uncommitted) on 2026-12-21. The
  commit remains in local history, not on origin.
- `f5114ba6` fix(firstboot): strip CIDR prefix when matching default LAN IP.
- `7f62fe54` docs(mf601stc-v02): record verified 2026-12-21 recovery build —
  last commit present on `private/test/mf601-board` (origin).