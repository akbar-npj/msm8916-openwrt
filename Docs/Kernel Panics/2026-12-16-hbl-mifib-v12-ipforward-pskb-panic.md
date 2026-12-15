# 2026-12-16 — HM-MIFIB-V12 — panic in `ip_forward` → `pskb_expand_head` → `kmalloc_reserve` softirq

| | |
|---|---|
| Board | HM-MIFIB-V12 (`hbl-mifib-v12`, DT `HM-MIFIB-V12 4G LTE USB WiFi Dongle`) |
| Kernel | `6.12.112 #0` SMP PREEMPT Sat Oct 17 21:45:38 2026 |
| Image | `25.12.6-r10` (`r33311-981c978eff`), before the patch-884 `sysupgrade` |
| Uptime at crash | **46.6 s** (fault); panic at 47.0 s |
| Boot id | crashed boot not captured |
| Raw dump | [`dumps/2026-12-16-hbl-mifib-v12-ipforward-pskb-panic.txt`](dumps/2026-12-16-hbl-mifib-v12-ipforward-pskb-panic.txt) |
| Status | **OPEN** — one occurrence, no reproduction attempt yet |

> The dump is the pstore `console-ramoops` region, ASCII-sanitised (NUL bytes →
> spaces, control bytes stripped). The region is very heavily ECC-damaged — its
> trailer reads `ECC: 5 Corrected bytes, 198 unrecoverable blocks` — so the
> fault address, most register values and several trace frames are garbled.
> The `pc`/`lr`, the broad shape of the call trace and the panic line are
> legible. Original raw file md5 `6d30e8e96f78e37e1090c6593114650f`
> (25269 bytes).

## What the user saw

The unit rebooted on its own about 47 s after boot. `pstore` held this dump.

## Signature

```text
[   46.59438 ] Unable to handle kernel paging request at virtual address b38...2e1b6f... (ECC-garbled)
[   46.601548]   ESR = 0x0000000096000004
[   46.61655 ]   FSC = 0x04: level 0 translation fault
[   46.627808] [...] address between user and kernel address ranges
[   46.6434  ] Internal error: Oops: 0000000096000004 [#1] PREEMPT SMP
[   46.6832  ] CPU: 2 UID: 0 PID: 0 Comm: swapper/2 (ECC-garbled) ...
[   46.791053] pc : __kmalloc_node_track_caller_noprof+0xd0/0x3d8
[   46.800003] lr : kmalloc_reserve+0x8c/0x12c
[   46.87040 ] x2 : 000000000006caa? x1 : ffff78d2c?15ab80 x0 : c?6f...2e4e620cb2 (garbage)
[   46.87590 ] Call trace:
[   46.88462 ]  __kmalloc_node_track_caller_noprof+0xd0/0x3d8
[   46.886968]  kmalloc_reserve+0x8c/0x12c
[   46.902442]  pskb_expand_head+0x74/0x... (ECC-garbled)
[   46.896176]  ip_forward+0x404/0x600
[   46.904 0  ]  ip_rcv_finish+0x8c/0xb0
[   46.901512]  ip_rcv+0x.../0x...
[   46.91717 ]  __netif_receive_skb_core+0x.../0x...
[   46.90299 ]  process_backlog+0x.../0x1c0
[   46.904928]  __napi_poll+0x34/0x174
[   46.908 4 ]  net_rx_action+0x.../0x310
[   46.9222  ]  handle_softirqs+0x.../0x...
[   46.912207]  __do_softirq+0xc/0x20
[   46.91298 ]  call_on_irq_stack+0x.../0x...
[   46.937062]  do_softirq_on_irq_stack+0x18/0x20
[   46.940863]  irq_exit_rcu+0x8c/0xc0
[   46.94441 ]  el1_interrupt+0x34/0x60
[   46.952175]  el1h_64_irq+0x64/0x68
[   46.956130]  cpuidle_enter_state+0x.../0x...
[   46.959473]  cpuidle_enter+0x34/0x38
[   46.96... ]  do_idle+0x.../0x244
[   46.967442]  cpu_startup_entry+0x30/0x38
[   46.970477]  secondary_start_kernel+0x110/0x11c
[   46.974476]  __secondary_switched+0x6c/0x70
[   46.978808] Code: f9405e95 8b040260 b9400823 dac00c00 (f8646a64)
[   46.98... ] ---[ end trace 0000000000000000 ]---
[   47.03022 ] Kernel panic - not syncing: Oops: Fatal exception in interrupt
[   47.00... ] SMP: stopping secondary CPUs
[   47.23730 ] Rebooting in 30 seconds..
```

## Reading of the trace

- Fault address and registers are garbage (the address is "between user and
  kernel address ranges"), not NULL. The faulting instruction `(f8646a64)` is
  the same SLUB freelist-pointer read `ldr x4, [x19, x4]` as in the
  2026-12-16 kmalloc-4k Oops storm — this is the same heap/slab corruption
  family, hit here in the RX forwarding path.
- The fault is in **softirq context** on CPU 2: the CPU was idle
  (`cpuidle_enter_state` → `do_idle` → `secondary_start_kernel`), and the
  network softirq ran on exit from idle. A forwarded IPv4 packet on a bridged
  LAN port takes `ip_forward` → `skb_cow` → `pskb_expand_head` →
  `kmalloc_reserve` → `__kmalloc_node_track_caller_noprof`. Because it faults
  in interrupt context the Oops is fatal: `Kernel panic - not syncing: Oops:
  Fatal exception in interrupt`.
- ECC damage is heavy (198 unrecoverable blocks), so the fault address and
  registers cannot be used as a fingerprint; the call trace and panic line are
  what identify the incident.

## Context before the crash

- r10 image, booted 46.6 s before the fault; the dump covers boot from 0.0 s.
- Boot log shows the normal module load, wcnss/wcn36xx up at ~15–16 s, two
  known `wcn36xx: ERROR hal_add_ba_session response failed err=5` warnings at
  ~24 s and ~35 s, then the fault at 46.6 s.
- Same night as the 12-15 `nf_nat_setup_info` panic and the later 12-16
  kmalloc-4k Oops storm and ethtool Oops on the same unit; part of the same
  heap-corruption cluster.
- No user action at the time.

## Reproduction attempts

None yet. First occurrence.

## Proven / not proven

- Proven: fatal Oops in softirq on the IPv4 forwarding path inside SLUB
  allocation (`__kmalloc_node_track_caller_noprof` ← `kmalloc_reserve` ←
  `pskb_expand_head` ← `ip_forward` ← `ip_rcv` ← `__netif_receive_skb_core`),
  with the same faulting instruction as the kmalloc-4k Oops storm.
- Proven: the fault address and registers are garbage, not NULL.
- Not proven: what corrupted the slab/freelist (same open corruptor question
  as the other records).
- Ruled out: a plain NULL dereference; a malformed packet (the fault is in
  allocator metadata, not packet parsing).

## Next step

Same as the other records: boot with `slub_debug=FZPU` (or a KASAN test image)
to catch the overwrite, and copy `console-ramoops-0` off the unit before every
reboot. The shared faulting instruction and code bytes with the 12-16
kmalloc-4k storm support a single corruption mechanism across these crashes.
