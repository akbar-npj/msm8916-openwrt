# 2026-12-26 — MF601 (THWC) — early-boot execute-from-non-executable-memory panic

| | |
|---|---|
| Board | MF601STC_V02 (`mf601stc-v02`), THWC |
| Kernel / release | `6.12.122 #0` / `25.12.7-r1 r33553-be3d18fc70` |
| Image | restored 60-min soak baseline: p13 `f4b0f4ab…`, p14 `ab0d720f…` |
| Uptime at Oops / panic | `0.774513 s` / `0.959218 s` |
| Raw dumps | [`console-ramoops-0`](dumps/2026-12-26-mf601-early-exec-nonexec-console-ramoops-0.txt), [`dmesg-ramoops-0`](dumps/2026-12-26-mf601-early-exec-nonexec-dmesg-ramoops-0.txt), [`dmesg-ramoops-1`](dumps/2026-12-26-mf601-early-exec-nonexec-dmesg-ramoops-1.txt) |
| Status | **OPEN** — random control-flow/memory corruption; no new root cause |

## What the user saw

The unit landed in lk2nd fastboot after failed boots; the previous failed boot's
latest crash remained in pstore until it was collected.

## Signature

```text
[    0.772935] SPI driver st7735r has no spi_device_id for sitronix,st7735s-128128
[    0.774513] Unable to handle kernel execute from non-executable memory at virtual address ffffb408872b7d00
[    0.790539]   ESR = 0x000000008600000f
[    0.793231]   EC = 0x21: IABT (current EL), IL = 32 bits
[    0.805383]   FSC = 0x0f: level 3 permission fault
[    0.820231] Internal error: Oops: 000000008600000f [#1] PREEMPT SMP
[    0.838632] CPU: 3 UID: 0 PID: 1 Comm: swapper/0 Not tainted 6.12.122 #0
[    0.852934] pc : 0xffffb408872b7d00
[    0.859551] lr : 0xffffb408872b7d00
[    0.891330] x17: 3832312d73353337 ...
[    0.934102] Call trace:
[    0.941145]  0xffffb408872b7d00
[    0.943409] Code: 86686e50 ffffb408 00000000 00000000 (8668030c)
[    0.959218] Kernel panic - not syncing: Oops: Fatal exception
[    2.127586] Rebooting in 5 seconds..
```

## Reading of the trace

- The fault is an **instruction abort** (`IABT`, execute permission fault) on
  `0xffffb408872b7d00`; with KASLR slide `0x340806600000` (`Kernel Offset:
  0x340806600000 from 0xffff800080000000`) that maps to link address
  `0xffff800080cb7d00`, inside the kernel's non-executable data/rodata mapping.
- `PC` and `LR` are both that non-code address and the call trace has only one
  frame; the instruction bytes shown are data, and registers contain garbage
  (e.g. `x17 = 0x3832312d73353337` = ASCII `735s-128`, a fragment of the
  `sitronix,st7735s-128128` compat string). The crash happened immediately
  after the `st7735r` SPI driver registration message, but this is a
  **corrupted control-flow target**, not evidence of a real bug in the panel
  driver — the same random-victim corruption class has hit `finish_swait`,
  `kmem_cache`, etc. before (T14–T34).
- `console-ramoops-0` ended with `ECC: 78 Corrected bytes, 0 unrecoverable
  blocks`; `dmesg-ramoops-0/1` hold the same `Oops#1 Part1`.

## Context before the crash

Restored baseline image on the MF601 test unit; the crash occurred at 0.774 s,
before rootfs/userspace. The device later appeared in lk2nd fastboot; booting
the baseline p13 image via `fastboot boot` (RAM-only, no flash writes) brought
up a healthy system (`boot e10c9f4e…`, warn=0, p13/p14 hashes unchanged, misc
all zero). No bootloader or partition writes were performed.
