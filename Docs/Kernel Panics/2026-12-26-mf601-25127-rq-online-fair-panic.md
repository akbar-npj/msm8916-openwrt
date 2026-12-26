# 2026-12-26 — MF601 (THWC) — `rq_online_fair` NULL runqueue dereference at 0.849 s

| | |
|---|---|
| Board | MF601STC_V02 (`mf601stc-v02`), THWC |
| Kernel / release | `6.12.122 #0` / `25.12.7-r1` (pre-ISB candidate, `CONFIG_LRU_GEN_ENABLED=y`) |
| Test image | `boot.img` sha256 `106b3e9035268060387c9912b0ad45167795fb240350c914f94c6d9280c02892` |
| Uptime at panic | `0.849668 s` (rebooted by `panic=5` at `2.356659 s`) |
| Raw dumps | [`rq-online-fair-console-ramoops-0`](dumps/2026-12-26-mf601-25127-rq-online-fair-console-ramoops-0.txt), [`rq-online-fair-dmesg-ramoops-0`](dumps/2026-12-26-mf601-25127-rq-online-fair-dmesg-ramoops-0.txt), [`rq-online-fair-dmesg-ramoops-1`](dumps/2026-12-26-mf601-25127-rq-online-fair-dmesg-ramoops-1.txt) |
| Status | **OPEN** — reproduced on the reverted-LRU candidate before the arm64 ISB fixes; candidate ISB build is under soak |

## Context

This was the first boot after `sysupgrade -n` to the reverted-LRU candidate
(the same config as the earlier stable-layout image, without the arm64 ISB
patches). Kernel command line had `init_on_alloc=1 init_on_free=1`,
`oops=panic`, `panic=5`; KPTI was forced on by KASLR. No modules were loaded
at the time of the fault.

## Signature

At 0.849668 s CPU 2 (PID 0, `swapper/2`) took an abort while waking an idle
CPU through a scheduler IPI:

```text
[    0.849668] Unable to handle kernel NULL pointer dereference at virtual address 0000000000000aa8
[    0.953812] Internal error: Oops: 0000000096000004 [#1] PREEMPT SMP
[    0.972551] CPU: 2 UID: 0 PID: 0 Comm: swapper/2 Not tainted 6.12.122 #0
[    0.986854] pc : rq_online_fair+0x24/0xa0
[    0.993471] lr : place_entity+0x8/0x110
[    1.011880] x23: 0000000000000aa8 x22: 0000000000000000 x21: 0000000000000009
[    1.061767] x2 : 0000000000000009 x1 : ffff11e8c115e600 x0 : 0000000000000000
[    1.068826] Call trace:
[    1.075932]  rq_online_fair+0x24/0xa0
[    1.078254]  enqueue_task_fair+0x9c/0x444
[    1.082011]  activate_task+0x48/0x88
[    1.086005]  ttwu_do_activate.isra.0+0x54/0x120
[    1.089713]  sched_ttwu_pending+0x9c/0x120
[    1.093905]  __flush_smp_call_function_queue+0xf8/0x250
...
[    1.121050]  gic_handle_irq+0x48/0xe0
[    1.145004]  cpuidle_enter_state+0xac/0x300
[    1.152411]  do_idle+0x134/0x244
[    1.169444]  secondary_start_kernel+0x110/0x11c
[    1.185829] Kernel panic - not syncing: Oops: Fatal exception in interrupt
[    2.329618] Kernel Offset: 0x42a4dac00000 from 0xffff800080000000
[    2.333328] PHYS_OFFSET: 0xffffee17c0000000
[    2.356659] Rebooting in 5 seconds..
```

The instruction at `rq_online_fair+0x24` is `f9455400`
(`ldr x0, [x0, #0xaa8]`): `x0` is NULL and `x23`/the fault address are
`0xaa8`. `lr = place_entity+0x8` is an earlier scheduler call left in the
link register, not the direct caller of `rq_online_fair`.

## Assessment

The fault is a NULL base pointer dereferenced at a fixed `struct rq` offset
during secondary-CPU wakeup, on a build whose code had previously run for
67 minutes. It has the same non-deterministic corruption shape as the
`cgroup_rstat`, `fwnode_links_purge_consumers`, and `arch_timer` crashes:
one kernel data field read back wrong in an otherwise unrelated subsystem.
The candidate was subsequently replaced by the build carrying upstream
arm64 ISB patches `895`/`896` from 6.12.123.
