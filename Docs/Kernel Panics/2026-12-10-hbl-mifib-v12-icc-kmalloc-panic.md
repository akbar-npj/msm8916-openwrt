# 2026-12-10 — HM-MIFIB-V12 — kmalloc paging fault in the SMD IRQ path

| | |
|---|---|
| Board | HM-MIFIB-V12 (`hbl-mifib-v12`, DT `HM-MIFIB-V12 4G LTE USB WiFi Dongle`) |
| Kernel | `6.12.112 #0` |
| Image | `test/ncell-ipv6` build line, r15 carrier package |
| Uptime at crash | **53.98 s** |
| Boot id | `34869cf0-6033-4876-8449-25371351399c` (crashed boot) |
| Raw dump | [`dumps/2026-12-10-hbl-mifib-v12-icc-kmalloc-panic.txt`](dumps/2026-12-10-hbl-mifib-v12-icc-kmalloc-panic.txt) |
| Status | **OPEN** — one occurrence, not reproduced |

> The dump above is the pstore `console-ramoops` region, ASCII-sanitised
> (NUL bytes → spaces, control bytes stripped) so it renders in the browser.
> The region itself is ECC-damaged — its own trailer reads
> `ECC: 609 Corrected bytes, 99 unrecoverable blocks` — so expect scattered
> single-byte garbage in the log text (e.g. `Internal erpkr: O/ps`). The panic
> trace is intact. Original raw file md5 `115523cce984be8238dafdd512618298`.

## What the user saw

Nothing directly: the unit was being driven over SSH after a deliberate reboot.
The session died mid-command ("Connection reset by peer"), the unit came back on
its own ~30 s later, and `pstore` held this dump.

## Signature

```text
[   53.982638] Unable to handle kernel paging request at virtual address d987c0eff6b2173c
[   54.031466] Internal error: Oops: 0000000096000004 [#1] PREEMPT SMP
[   54.142151] CPU: 0 UID: 0 PID: 90 Comm: sugov:0 Tainted: G           O       6.12.112 #0
[   54.181420] pc : __kmalloc_node_track_caller_noprof+0xd0/0x3d8
[   54.188147] lr : kmalloc_reserve+0x8c/0x12c
[   54.265666] Call trace:
[   54.272957]  __kmalloc_node_track_caller_noprof+0xd0/0x3d8
[   54.275030]  kmalloc_reserve+0x8c/0x12c
[   54.280578]  __alloc_skb+0x70/0x16c
[   54.282514]  rpmsg_pttcb+0x34/0xa8
[   54.283778]  qcom_smd_channel_intr+0x15c/0x29c
[   54.291262]  qcom_smd_edge_intr+0x50/0x13c
[   54.295398]  __handle_irq_event_percpu+0x44/0x11c
...
[   54.340328]  _raw_spin_unlock_irqrestore+0x8/0x40
[   54.343524]  schedule_timeout+0x6c/0xc0
[   54.348289]  wait_for_completion_timeout+0x60/0x154
[   54.352148]  qcom_rpm_smd_write+0xf4/0x130
[   54.356696]  qcom_icc_rpm_smd_send+0x48/0x54
[   54.361172]  qcom_icc_rpm_set+0x88/0xfc
[   54.365389]  qcom_icc_set+0x120/0x35c
[   54.368946]  apply_constraints+0x68/0xa4
[   54.372963]  icc_set_bw+0x104/0x110
[   54.376753]  _set_opp_bw+0x50/0xd4
[   54.379962]  _set_opp+0x17c/0x480
[   54.383345]  dev_pm_opp_set_rate+0xf8/0x248
[   54.386936]  set_target+0x2c/0x40
[   54.390728]  __cpufreq_driver_target+0x118/0x27c
[   54.394212]  sugov_work+0x50/0x68
[   54.470212] Kernel panic - not syncing: Oops: Fatal exception in interrupt
```

## Reading of the trace

- The fault address (`d987c0eff6b2173c`) and the argument registers
  (`x0 = 3c17b2f6efc087d9`, `x19 = d987c0eff6b20f3c`) are **garbage, not NULL**.
  A load inside `__kmalloc_node_track_caller` dereferenced one of them.
- The *interrupted* context is `sugov:0` doing an OPP change:
  `dev_pm_opp_set_rate → icc_set_bw → qcom_icc_rpm_set → qcom_rpm_smd_write`,
  sleeping in `wait_for_completion_timeout`.
- The *faulting* context is the SMD edge IRQ: `qcom_smd_edge_intr →
  qcom_smd_channel_intr → rpmsg callback → __alloc_skb → kmalloc`.
- So the victim is the allocator, hit from an interrupt while a normal task was
  waiting on an RPM reply. Garbage pointers in `kmalloc` mean **slab metadata or
  an skb/queue pointer was already corrupt** before this trace started. This is
  the same family as the 2026-10-29 panic (`Docs/WiFi/WCN36XX_MEMORY_CORRUPTION_INVESTIGATION.md`)
  and the 2026-12-04 MF601 series: a random victim of an earlier corruptor.

## Context before the crash

- The boot ran `qcom-carrier-autocfg` r15, which found an empty initial-EPS-bearer
  APN and therefore **flushed the baseband cache**, i.e. two
  `mmcli --set-power-state-low/on` cycles at ~30 s uptime.
- The crash came ~20 s later, while the bearer was coming up and `tailscaled`
  was reconnecting (netcheck/DERP retry storm in the log).
- The same boot logged `cpu cpu0: Failed to set OPP config` twice at 0.88 s and
  1.03 s — same OPP/ICC subsystem as the interrupted task. Correlation only.
- No SQM/ifb was configured (only a root `cake` qdisc on `wwan0`), so this is
  **not** the ifb/mirred bug.

## Reproduction attempts

Five runs, all on the same unit, all including the boot-time baseband flush:

| # | Workload | Duration | Result |
|---|---|---|---|
| 1 | 3× 20 MB HTTPS streams + HTTP loop + ping, from uptime 49 s | 240 s | survived |
| 2 | same, from uptime 63 s (the crash window) | 180 s | survived |
| 3 | 25 CPU OPP cycles (200↔800 MHz) under 2× 20 MB + ping | 120 s | survived |
| 4 | 4× `tailscale restart` storms + 2× 20 MB + DNS churn | 120 s | survived |
| 5 | fresh boot, load from uptime 60 s (flush window) | 120 s | survived |

**Not reproduced.** Treat as a one-off heap corruption until a run catches it.

## Proven / not proven

- Proven: the fault is inside `kmalloc` called from the SMD IRQ path; the
  registers/address are garbage; the kernel panicked because the oops happened
  in interrupt context.
- Proven: the preceding boot did a baseband-cache power-cycle and the crash
  followed ~20 s later.
- Not proven: that the power-cycle is the trigger (five repeats did not crash),
  or which driver corrupted the heap.
- Ruled out: ifb/mirred (not configured), a plain NULL deref, a bad build of
  this kernel (the same image ran 5.5 h before and hours after).

## Next step

Boot with `slub_debug=FZPU` (or a KASAN test image) and re-run workloads 3+4.
That converts a random-victim panic into a report that names the allocator and
freeing stacks. `pstore` keeps only the latest dump — copy it off-unit before
every reboot.
