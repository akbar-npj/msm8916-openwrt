# 2026-10-29 — HM-MIFIB-V12 — corrupted `kmem_cache *` kills init

| | |
|---|---|
| Board | HM-MIFIB-V12 (`mifib-v12`), 25.12.6-r2 |
| Kernel | `6.12.112` |
| Uptime at panic | 29 630 s (~8 h 12 m) |
| Raw dump | not stored here — the full analysis lives in the WiFi tree |
| Status | **OPEN** — repeating corruption, soak ongoing |

## Summary

The unit rebooted on its own after ~8 h. The 16th oops of that boot landed in
**PID 1 (`procd`) inside `execve()`**, in `kmem_cache_alloc_noprof`, with one
corrupted `struct kmem_cache *`. Killing init is fatal by design, so the kernel
panicked:

```text
[29630.459423] Internal error: Oops: 0000000096000004 [#16] PREEMPT SMP
[29630.524090] CPU: 3 UID: 0 PID: 1 Comm: procd
[29630.564611] pc : kmem_cache_alloc_noprof+0x78/0x340
[29630.790886] Kernel panic - not syncing: Attempted to kill init! exitcode=0x0000000b
```

15 of those 16 oopses were identical and occurred in a 9-second burst
(29 621 → 29 630 s). A **vmap corruption appeared 7.8 h earlier** in the same
boot (856 → 1 540 s), which is the strongest hint that this is heap corruption
that accumulated rather than an `execve` bug.

## Where the full record is

[`Docs/WiFi/WCN36XX_MEMORY_CORRUPTION_INVESTIGATION.md`](../../WiFi/WCN36XX_MEMORY_CORRUPTION_INVESTIGATION.md)
— evidence-first write-up: the three boots, the vmap-first ordering, the
radio-up/radio-down soak arms (panic after 38 min with the radio up, then a
3 h 47 m clean run), the pstore collector, and the open questions.

## Why it is in this archive

It is the same failure family as the 2026-12-10 panic and the 2026-12-04 MF601
series: a pointer that is *garbage*, not NULL, surfacing at an unrelated
victim. Any future corruptor hunt should treat these as one problem until a
`slub_debug`/KASAN run says otherwise.
