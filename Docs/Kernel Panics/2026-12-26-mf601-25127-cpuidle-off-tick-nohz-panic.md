# 2026-12-26 — MF601 (THWC) — `tick_nohz_handler` panic on the `cpuidle.off=1` diagnostic

| | |
|---|---|
| Board | MF601STC_V02 (`mf601stc-v02`), THWC |
| Kernel / release | `6.12.122 #0` / `25.12.7-r1` + ISB patches `895`/`896`, diagnostic cmdline `cpuidle.off=1` |
| Test image | base `boot.img` sha256 `cac8a9e8…` with cmdline `cpuidle.off=1` (`4c0171f4…`) |
| Uptime at panic | `0.765445 s` on the failed boot attempt before successful boot `028fa578…` |
| Raw dump | [`cpuidle-off-tick-nohz-console-ramoops-0`](dumps/2026-12-26-mf601-25127-cpuidle-off-tick-nohz-console-ramoops-0.txt) |
| Status | **OPEN** — reproduced with cpuidle disabled (full SMP); CPR loop-off test in progress |

## Signature

A boot attempt on the `cpuidle.off=1` image panicked at 0.76 s in the timer
interrupt path on secondary CPU 1:

```text
[    0.765445] Unable to handle kernel NULL pointer dereference at virtual address 0000000000000001
[    0.765537] CPU: 1 UID: 0 PID: 0 Comm: swapper/1 Not tainted 6.12.122 #0
[    0.765567] pc : tick_nohz_handler+0xe0/0x140
[    0.765583] lr : tick_nohz_handler+0xd4/0x140
[    0.765744] x2 : 00000000239068ef x1 : 0000000023c345c4 x0 : 0000000000000001
[    0.765761] Call trace:
[    0.765765]  tick_nohz_handler+0xe0/0x140
[    0.765776]  __hrtimer_run_queues+0x12c/0x17c
[    0.765792]  hrtimer_interrupt+0xe4/0x238
[    0.765806]  arch_timer_handler_virt+0x28/0x40
[    0.765819]  handle_percpu_devid_irq+0x78/0x120
[    0.765851]  gic_handle_irq+0x48/0xe0
[    0.765913]  default_idle_call+0x24/0x40
[    0.765926]  do_idle+0x224/0x244
[    0.765950]  secondary_start_kernel+0x110/0x11c
[    0.765961]  __secondary_switched+0x6c/0x70
[    0.765979] Code: 97ffbd04 f9401bf7 52800020 a94153f3 (f9400016)
[    0.772871] Kernel panic - not syncing: Oops: Fatal exception in interrupt
[    2.182183] Kernel Offset: 0x46474e200000 from 0xffff800080000000
```

The faulting load `f9400016` dereferences a base that reads as `0x1` (with
`x28 = 1`), in the timer tick handler while CPU 1 is in `default_idle_call`.
`cpuidle.off=1` eliminated the PSCI cpuidle driver (`failed to register
cpuidle driver`) but did not eliminate the early boot corruption.

## Context

This appeared on cycle 5 of the 8-cycle cpuidle-off reboot test, hidden
before successful boot `028fa578…`. The same image also reproduced the
`kpti=off` boot-panic class, confirming the corruptor is independent of both
KPTI and cpuidle. The next test disables the CPR closed voltage loop to check
whether lower VDD_APC (1.075 V vs 1.1125 V fused target) is the trigger.
