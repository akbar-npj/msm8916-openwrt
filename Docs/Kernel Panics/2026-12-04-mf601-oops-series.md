# 2026-12-04/05 — MF601 (THWC) — oops series across unrelated subsystems

| | |
|---|---|
| Board | MF601 (THWC), `mifid-v18-3000` silk `MF601STC_V02` |
| Kernel | `6.12.112 #0` |
| Uptime | from ~3 271 s to ~23 518 s across the captures |
| Raw dumps | [`dumps/2026-12-04-mf601-*.txt`](dumps/), [`dumps/2026-12-05-mf601-r9-boot-oops.txt`](dumps/2026-12-05-mf601-r9-boot-oops.txt) |
| Status | **OPEN** — corruption confirmed, corruptor unidentified |

## Summary

Five oops captures taken while bringing this board up (the files also contain the
`MIFID-DBG` hook lines of the capture wrapper). Each one faults in a *different*
subsystem, which is the point:

| Capture | Fault | Victim | Approx. uptime |
|---|---|---|---|
| `grep-pc0` | call to `0x0` | corrupted function pointer | 3 271 s |
| `exit_signals` | `exit_signals+0xe8` | task exit path | 4 338 s |
| `kmemfree` | paging request at `ffff800080d8f628` | `kmem_cache_free_bulk` ← `mt_destroy_walk` ← `__mt_destroy` (page-table teardown) | 12 449 s |
| `slub-cred` | paging request at `cccccccccccccd54` | `set_cred_ucounts` ← `begin_new_exec` ← `load_elf_binary` | 14 654 s |
| `slub-vma` | NULL at `000000000000007f` | `vma_interval_tree_insert` ← `vma_link_file` ← `__mmap_region` | 23 518 s |

The `0xcccccccccccccd54` address is decisive: `0xcc` is the SLUB poison byte, so
the kernel read a **freed object** as if it were live. The rest are the same
story with different luck — a call through a poisoned pointer, a bogus page-table
walk, a corrupt VMA tree node.

A separate boot on 2026-12-05 (`mf601-r9`) faulted at **0.3 s** with
`Unable to handle kernel paging request at virtual address 000000010000011f`,
before userspace was up — consistent with a corrupted static/heap object left
from the previous boot or with early boot memory corruption.

## Reading

No single subsystem can be blamed: `execve`, `mmap`, page-table free and task
exit do not share a plausible bug. This is heap corruption with random victims,
the same family as:

- [2026-10-29 HM-MIFIB-V12](2026-10-29-hbl-mifib-v12-kmem-cache-corruption.md)
- [2026-12-10 HM-MIFIB-V12](2026-12-10-hbl-mifib-v12-icc-kmalloc-panic.md)

The MF601 runs the same out-of-tree `wcn36xx` and `qcom_bam_dmux` modules, so
the suspect list is the same.

## Next step

Same as the 2026-12-10 record: `slub_debug=FZPU` (or KASAN) on a test image, and
capture the *first* report rather than the crash. These dumps were collected by
a hook wrapper, so they show victims; only an allocator-debug build shows the
corruptor.
