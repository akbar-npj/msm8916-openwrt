# mf601stc-v02 — first-boot reset after `sysupgrade -n` (finding)

**Date:** 2026-12-24/25. **Branch:** `feat/mf601stc-v02-main-port`.
**Image:** panel-firmware restore build (00:30, 2026-12-25), kernel md5
`e777f456029eb2ae1c58ed0d2eb88c78`. Flashed with `sysupgrade -n`.

## Symptom

After `sysupgrade -n` the unit booted, the LCD dashboard came up, USB and
WiFi appeared after ~6 minutes, then the device reset. Repeated boots landed
in fastboot (`18d1:d00d`); `fastboot reboot` failed; the unit dropped to
Qualcomm 9006 and battery pulls looped back to fastboot after 5–6 minutes.

## Finding: the reset is a kernel fault, not userspace and not the failover

Ruled out by inspection of the current tree:

| Candidate | Verdict |
|---|---|
| Userspace `reboot`/`poweroff`/`sysrq`/`watchdog` writes in `msm89xx/base-files/` or `packages/` | None. Only shutdown paths (`umount-overlay` STOP=98, `reboot-mode.sh`) and `reboot-edl` syscalls. |
| `msm-firmware-dumper` "reboot once" | Stale header comment. The code only `touch "$MARKER"` and exits 0 (line 256). |
| PM8916 watchdog | `CONFIG_PM8916_WATCHDOG=y` is inert — no DTS node binds it in patch 889. |
| lk2nd failover counter | Consequence, not cause. It only increments on boots that do **not** reach `S99recovery-bootcount`, and only trips at count ≥ 3. The first boot *did* reach S99 (USB/WiFi up), so it cleared. |
| Thermal trips | Throttle only (patch 861); no poweroff. |

What remains is a **kernel oops converted to a reset** by the board cmdline:

```
oops=panic panic=5
```

One oops → 5 s → warm reset → counter increments → three incomplete boots
trip the lk2nd failover into fastboot. The same signature was recorded
before as **E11** (2026-12-18): NULL-pointer deref at `S97bt-spp`, oops at
1027 s, trace lost when the USB link dropped.

The trigger is the **first-boot SSR storm**: after `sysupgrade -n` there is
no firmware on the overlay, so the kernel boots the remoteprocs with no
firmware, the dumper fills `/lib/firmware` late, and the modem SSRs
repeatedly for minutes. The bam-dmux driver has a history of exactly this
failure class (patch 810 TX sweep NULL deref, patch 814 NULL rx/tx after
SSR teardown). The screenshots show the churn: SSR powerup at t=81, SSR
after powerup at t=158, CMD_OPEN attach at t=459.

## Screenshot data (LCD console, OCR via tesseract)

| Shot | Kernel time | Content |
|---|---|---|
| 1 | ~59.4 s | `Bluetooth: RFCOMM` — bluetoothd up |
| 2 | ~62.4 s | `modloader: done loading kernel modules` |
| 3 | ~62.6 s | `wcn36xx: mac address`, `WCNSS620 powersave disabled` |
| 4 | — | `remoteproc: MBA booted … loading mpss`, zram swap added |
| 5 | ~158.2 s | `bam-dmux: SSR after powerup` |
| 6 | ~459.0 s | `bam-dmux: received CMD_OPEN … attach` |
| 7 | ~81.1 s | `bam-dmux: SSR powerup: modem po_state -1 (waited 620 ms)` |
| 8 | — | Illegible |

No panic/oops text is visible in any shot — the oops, if present, happens
after the last screenshot or its trace never reaches the panel. Shots 6 and
7 are from **different boots** (t=459 vs t=81), so the set is not one
continuous boot.

## Why early-clear does not fix it

Clearing the failover cookie in preinit stops the count from accumulating,
but it does not stop the reset. The unit would still reset ~5–6 minutes
into every clean first boot; only the fastboot trap would be avoided.
The cause (kernel fault during the SSR storm) must be fixed or made
diagnosable.

## Fix direction

1. Keep `oops=panic panic=5` (it makes faults visible as a reset with a
   ramoops record instead of a silent hang) — but ensure the previous
   boot's record is readable: patch 889 does define
   `ramoops@8db00000`, and `CONFIG_PSTORE_RAM=y` is set. The next boot
   that reaches SSH must dump `tail -30 /sys/fs/pstore/console-ramoops-0`.
2. Reduce first-boot SSR churn: the dumper restarts both remoteprocs
   unconditionally; a failed first boot (no firmware) should not leave
   the modem SSR-cycling while rc is still running.
3. Regression test: assert the failover clear only runs at S99 (unchanged)
   and that the dumper init does not write to `remoteproc/state` before
   the marker exists — i.e. no double-start of remoteprocs.

## Status

- Panel firmware blob + `tests/lcd-panel-firmware/run.sh`: staged/untracked,
  not yet committed.
- Device is in fastboot/9006; no `console-ramoops-0` readable yet.
  `fastboot getvar` hangs (30 s timeout).
- Next: recover the unit (EDL), boot the panel-firmware image, read
  `console-ramoops-0` from the first boot that reaches SSH, then fix the
  actual oops and document the trace.

---

## Correction (2026-12-25) — actual trace captured; ICC provider is the trigger

Full test-by-test log: [`MF601STC_V02_PORTING_PROGRESS.md`](MF601STC_V02_PORTING_PROGRESS.md).

The pstore record was eventually captured by temporarily mounting the
`pstore` filesystem from the rescue initramfs and by streaming `/dev/kmsg`
through the old preinit USB-console hook. The crash is the board's known
random-victim heap corruption, not the SSR-storm theory above:

```text
[   78.239123] Unable to handle kernel paging request at virtual address ffff03a300001ab4
[   78.304336] Internal error: Oops: 0000000096000004 [#1] PREEMPT SMP
[   78.406605] CPU: 1 UID: 0 PID: 697 Comm: hotplug-call ...
[   78.429012] pc : __lruvec_stat_mod_folio+0x64/0xf8
[   78.464000] x21: ffff03a300001564 ... x1: ffff4a4342cb2828
[   78.532629] Call trace:
  __lruvec_stat_mod_folio+0x64/0xf8 <- folio_remove_rmap_ptes+0x64/0x148
  <- unmap_page_range <- unmap_single_vma <- unmap_vmas <- exit_mmap
  <- __mmput <- mmput <- do_exit <- do_group_exit ...
[   78.624080] Kernel panic - not syncing: Oops: Fatal exception
[   78.661313] Rebooting in 5 seconds..
```

The faulting instruction is `ldr x1, [x21, #0x550]` with garbage `x21 =
ffff03a300001564`. An older pstore record also had an unrelated
`rcu_exp_handler+0x4` oops at t=0.392 s. Both are random-victim corruption.

Also, the PM8916 watchdog is **not inert**: its `qcom,pm8916-wdt` node is
inherited from `pm8916.dtsi`, `CONFIG_PM8916_WATCHDOG=y` binds it, and procd
opens `/dev/watchdog`. That claim is withdrawn.

Root cause isolated on 2026-12-25: the main-port branch re-enabled the QCOM
interconnect provider (`CONFIG_INTERCONNECT_QCOM_MSM8916=y` and
`CONFIG_INTERCONNECT_QCOM_SMD_RPM=y`), which the proven branch kept off.
Adding board-scoped `status = "disabled"` to `&bimc`, `&pcnoc` and `&snoc`
in the MF601 DTS (patch 889; other boards keep their ICC wiring) fixed the
boot: USB, dashboard, WiFi AP and SSH came up by ~23 s and the unit stayed
healthy past the previous ~78 s panic point and through a multi-minute test
window with zero new oopses. The permanent fix is in patch 889.
