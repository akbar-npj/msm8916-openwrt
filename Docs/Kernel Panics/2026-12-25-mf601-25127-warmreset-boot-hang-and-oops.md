# 2026-12-25 — MF601 (THWC) — boot hang and `finish_task_switch` Oops after Linux `reboot -f`

| | |
|---|---|
| Board | MF601STC_V02 (`mf601stc-v02`), THWC |
| Kernel / release | `6.12.122 #0` / `25.12.7-r1` |
| When | after Linux `reboot -f` with all services (modem, WCNSS, WiFi, USB) up |
| Raw dumps | [`warmreset-console-ramoops-0`](dumps/2026-12-25-mf601-25127-warmreset-console-ramoops-0.txt), [`warmreset-dmesg-ramoops-0`](dumps/2026-12-25-mf601-25127-warmreset-dmesg-ramoops-0.txt), [`warmreset-dmesg-ramoops-1`](dumps/2026-12-25-mf601-25127-warmreset-dmesg-ramoops-1.txt) |
| Status | **EXPLAINED / FIXED in `7c799ef9`** — normal reboot used PM8916 WARM reset instead of HARD reset |

## Context

Two of the `reboot -f` cycles on the first 25.12.7 image failed to come back.
The 25.12.7 build was otherwise clean for a 10-minute stress and two earlier
`reboot -f` cycles. Both failed boots had been started from a running Linux
with the modem and WCNSS active, and both pstore records come from the
`6.12.122` build (`#0 SMP PREEMPT Sat Dec 19 16:48:45 2026`).

## Capture 1 — boot never reaches userspace (`warmreset-console-ramoops-0`)

The kernel prints up to:

```text
[    0.758183] qcom-iommu 1ef0000.iommu: iommu sec: pgtable size: 94208
[   21.716537] rcu: INFO: rcu_preempt detected stalls on CPUs/tasks:
[   21.716719] rcu:     2-...!: (0 ticks this GP) idle=0a7c/1/0x4000000000000000 softirq=25/25 fqs=0
[   21.730260] Sending NMI from CPU 3 to CPUs 2:
```

No NMI stack is captured from CPU2. At 31.7 s the RCU GP kthread's timer
wakeup is overdue and CPU3 is in `default_idle_call`; the same stall repeats
through `847 s` until the capture ends. Boot stops between `qcom-iommu` and
the SPI/panel driver init.

## Capture 2 — `finish_task_switch` with garbage `rq->prev_mm` (`warmreset-dmesg-ramoops-0/1`)

The next failed boot Oopses at `1.016 s` on CPU 1 (`PID 53 Comm:
kworker/u16:1`, workqueue `ipv6_addrconf`):

```text
Unable to handle kernel paging request at virtual address 00000000000a7374
pc : finish_task_switch.isra.0+0x88/0x1a0
lr : finish_task_switch.isra.0+0x5c/0x1a0
x21: ffff0a0f02316b30 ... x21=0xa7374
```

Disassembly (`finish_task_switch.isra.0+0x88`) is the `ldxr w1, [x21]`
inside `mmdrop_lazy_tlb_sched(mm)`. `x21` is `rq->prev_mm`; for a
kernel-thread switch that field should be NULL (or a valid `mm_struct *`),
not user address `0xa7374`. The fault triggers `oops=panic` →
`Kernel panic - not syncing: Oops: Fatal exception`.

## Cause and fix

The new reset-type support in patch `813` programmed the PM8916 PON
`PON_PS_HOLD_RESET_CTL` with **WARM** (`0x01`) for a normal Linux restart.
`lk2nd`'s `reboot_device()` actually uses **HARD** (`0x07`) for normal
reboots and reserves WARM for `FASTBOOT_MODE` / dload / recovery; the
downstream header describes WARM as "Reset the MSM but not all PMIC
peripherals". A Linux reboot with WARM therefore leaves peripheral/remote
processor state live across the reset, while the next kernel reinitializes
RAM and drivers.

Commit `7c799ef9` adds `MSM_PON_RESET_HARD` and uses it for the normal
`do_msm_restart()` path, keeping `MSM_PON_RESET_WARM` on the explicit EDL
path and `MSM_PON_RESET_SHUTDOWN` for poweroff. `tests/power-reset-type`
was extended to assert both restart branches (15/0).

## Hardware check after the fix

Image built from `7c799ef9` (with battery adaptive-current changes) was
flashed via `sysupgrade -n`; then 5 consecutive `reboot -f` cycles with the
modem/WiFi active and ≥60 s uptime before each reboot all returned cleanly:

- `boot_id` changed every time; SSH back in 12–16 s; `warnings=0`;
- S3 `1350000 µV`, L2 `1200000 µV`, SPM/VDD_APC `1075000 µV`;
- misc failover tail all zero; recovery bootcount unchanged.

A runtime soak was started afterwards; the separate `cgroup_rstat`
corruption record reproduced at 238 s on this build, so its own record stays
OPEN while the HARD-reset fix remains valid for the warm-reset boot failures.
