# 2026-12-26 — MF601 (THWC) — `__kmem_cache_create_args` panic on the `kpti=off` diagnostic build

| | |
|---|---|
| Board | MF601STC_V02 (`mf601stc-v02`), THWC |
| Kernel / release | `6.12.122 #0` / `25.12.7-r1` + ISB patches `895`/`896`, diagnostic cmdline `kpti=off` |
| Test image | base `boot.img` sha256 `cac8a9e8…` with cmdline `kpti=off` (`a212b2d4…`) |
| Uptime at panic | `0.552621 s` on the failed boot attempt before successful boot `d64f74d9…` |
| Raw dump | [`kpti-off-kmem-cache-create-console-ramoops-0`](dumps/2026-12-26-mf601-25127-kpti-off-kmem-cache-create-console-ramoops-0.txt) |
| Status | **OPEN** — reproduced with KPTI disabled; diagnostic `maxcpus=1` run in progress |

## Signature

A boot attempt on the `kpti=off` image panicked at 0.55 s while the kernel
initialised the TCP/IP fib trie slab cache:

```text
[    0.552621] Unable to handle kernel paging request at virtual address 00202000d4201fa0
[    0.603417] [00202000d4201fa0] address between user and kernel address ranges
[    0.621823] CPU: 0 UID: 0 PID: 1 Comm: swapper/0 Not tainted 6.12.122 #0
[    0.636124] pc : __kmem_cache_create_args+0x330/0x440
[    0.720269] Call trace:
[    0.727436]  __kmem_cache_create_args+0x330/0x440
[    0.729636]  fib_trie_init+0x38/0x80
[    0.734494]  ip_fib_init+0x10/0x90
[    0.738200]  ip_rt_init+0x1b8/0x230
[    0.741352]  ip_init+0xc/0x1c
[    0.744735]  inet_init+0x1d0/0x2c0
[    0.747921]  do_one_initcall+0x4c/0x1b8
[    0.751161]  kernel_init_freeable+0x204/0x260
[    0.754897]  kernel_init+0x1c/0x120
[    0.759469]  ret_from_fork+0x10/0x20
[    0.778415] Kernel panic - not syncing: Oops: Fatal exception
```

The reported corrupted pointer registers contain a repeated 32-bit pattern:

```text
x19: d4202000d4201f98   x0 : d4202000d4202000   x3 : d4202000d4202000
x1 : 00000000d4202000   x20: 0000000000002100
```

The console ring had `ECC: 411 Corrected bytes, 13 unrecoverable blocks`, so
parts of the register dump are garbled; the call trace and repeated pointer
pattern are the useful evidence.

## Context

This is the second boot panic captured on the `kpti=off` diagnostic image,
hidden before successful boot `d64f74d9…` during the 8-cycle reboot test.
The panic occurs while walking/creating slab caches during `inet_init`,
well before userspace. Together with the separate `note_interrupt` panic it
shows that disabling KPTI does not address the corruptor; the next diagnostic
is `maxcpus=1` to separate SMP effects from single-CPU memory corruption.
