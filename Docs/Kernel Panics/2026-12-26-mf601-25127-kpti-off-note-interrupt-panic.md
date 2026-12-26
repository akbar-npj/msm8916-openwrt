# 2026-12-26 — MF601 (THWC) — `note_interrupt` panic on the `kpti=off` diagnostic build

| | |
|---|---|
| Board | MF601STC_V02 (`mf601stc-v02`), THWC |
| Kernel / release | `6.12.122 #0` / `25.12.7-r1` + ISB patches `895`/`896`, diagnostic cmdline `kpti=off` |
| Test image | base `boot.img` sha256 `cac8a9e8…` with cmdline `kpti=off` (`a212b2d4…`) |
| Uptime at panic | `0.910865 s` on the failed boot attempt before successful boot `aaefbcb7…` |
| Raw dump | [`kpti-off-note-interrupt-console-ramoops-0`](dumps/2026-12-26-mf601-25127-kpti-off-note-interrupt-console-ramoops-0.txt) |
| Status | **OPEN** — reproduced with KPTI disabled; diagnostic `maxcpus=1` run in progress |

## Signature

A failed boot attempt on the `kpti=off` diagnostic image panicked at 0.91 s
while waking from idle after a PMIC arbiter interrupt:

```text
[    0.910865] Unable to handle kernel NULL pointer dereference at virtual address 0000000000000001
[    0.953193]   FSC = 0x21: alignment fault
[    0.984092]   CM = 0, WnR = 1, TnD = 0, TagAccess = 0, GCS = 0
[    1.002934] Internal error: Oops: 0000000096000061 [#1] PREEMPT SMP
[    1.032266] CPU: 0 UID: 0 PID: 0 Comm: swapper/0 Not tainted 6.12.122 #0
[    1.046308] pc : note_interrupt+0x34/0x350
[    1.052925] lr : handle_irq_event+0x94/0xa0
[    1.128716] Call trace:
[    1.132821]  note_interrupt+0x34/0x350
[    1.138142]  handle_irq_event+0x94/0xa0
[    1.141901]  handle_edge_irq+0xa8/0x21c
[    1.145633]  handle_irq_desc+0x30/0x50
[    1.149514]  generic_handle_irq+0x1c/0x24
[    1.153271]  periph_interrupt+0xbc/0x180
[    1.157353]  pmic_arb_chained_irq+0x12c/0x340
[    1.169246]  gic_handle_irq+0x48/0xe0
[    1.193201]  cpuidle_enter_state+0xac/0x300
[    1.207760]  rest_init+0xd4/0xe0
[    1.236329] Kernel panic - not syncing: Oops: Fatal exception in interrupt
[    2.380009] SMP: failed to stop secondary CPUs 1
[    2.380118] Kernel Offset: 0x5be19ce00000 from 0xffff800080000000
```

The pstore console ring reported `ECC: 488 Corrected bytes, 6 unrecoverable
blocks`, interleaving/garbling some register values; the call trace and
`note_interrupt` frame are readable. The fault address is `0x1` with a write
(`WnR=1`) and alignment fault (`FSC=0x21`), i.e. an invalid IRQ descriptor
data write.

## Context

This appeared while testing cmdline diagnostics after the ISB build showed
repeated reboots. The failed boot was hidden between fastboot reboot and
the successful `aaefbcb7…` boot; the next boot's `console-ramoops-0` retained
this panic. The same diagnostic image also produced a boot panic in
`__kmem_cache_create_args` (separate record). `kpti=off` therefore does not
remove the random-victim corruption.
