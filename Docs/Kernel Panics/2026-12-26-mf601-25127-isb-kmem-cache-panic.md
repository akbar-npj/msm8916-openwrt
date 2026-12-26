# 2026-12-26 — MF601 (THWC) — ISB build boot panic in `kmem_cache_alloc_noprof`

| | |
|---|---|
| Board | MF601STC_V02 (`mf601stc-v02`), THWC |
| Kernel / release | `6.12.122 #0` / `25.12.7-r1` + arm64 ISB patches `895`/`896` |
| Test image | `boot.img` sha256 `cac8a9e804b1076c052d98c15c4b698ab00fa78685a3563aff871af104c3f5b4` (p13 prefix `b7ae8454…`) |
| Uptime at panic | `0.496054 s` (panic reset; next boot at 09:15 was `e405ab31…`) |
| Raw dumps | [`isb-kmem-cache-dmesg-ramoops-0`](dumps/2026-12-26-mf601-25127-isb-kmem-cache-dmesg-ramoops-0.txt), [`isb-kmem-cache-dmesg-ramoops-1`](dumps/2026-12-26-mf601-25127-isb-kmem-cache-dmesg-ramoops-1.txt) |
| Status | **OPEN** — reproduced after the 60-minute ISB soak image had already rebooted repeatedly |

## Context

The arm64 ISB fixes built as patches `895` (KPTI page-table slot) and `896`
(FDT initial ID map) booted cleanly through five forced `reboot -f` cycles and
ran for 57 minutes of soak with 12 stress passes, then the unit began a long
series of USB disconnect/reconnect cycles (18 reboots visible on the host
between 03:30 and 09:15). This capture is the pstore record from the boot
immediately before `e405ab31…`, which came up at 09:15:46.

## Signature

At 0.496 s CPU 2, PID 2 (`kthreadd`), took a translation fault on a low
address while cloning a kernel thread:

```text
[    0.496054] Unable to handle kernel paging request at virtual address 0000000000800700
[    0.549083] Internal error: Oops: 0000000096000004 [#1] PREEMPT SMP
[    0.561392] CPU: 2 UID: 0 PID: 2 Comm: kthreadd Not tainted 6.12.122 #0
[    0.575609] pc : kmem_cache_alloc_noprof+0x38/0x340
[    0.582225] lr : copy_process+0x724/0x1270
[    0.608943] x20: 0000000000800700 x19: ffff51d7821ae580 ...
[    0.651589] x2 : 0000000000000000 x1 : 0000000000000dc0 x0 : ffff51d781004200
[    0.658770] Call trace:
[    0.665814]  kmem_cache_alloc_noprof+0x38/0x340
[    0.668138]  kernel_clone+0x48/0x378
[    0.672588]  kernel_thread+0x68/0x80
[    0.676408]  kthreadd+0x15c/0x1f4
[    0.680028]  ret_from_fork+0x10/0x20
[    0.683182] Code: 2a0103f7 a9025bf5 f9002bfb f90037ff (f9400280)
[    0.698419] Kernel panic - not syncing: Oops: Fatal exception
```

The inline caller is `copy_signal()` → `kmem_cache_zalloc(signal_cachep,
GFP_KERNEL)` (`kernel/fork.c:1887`, inlined at `copy_process+0x700`). The
faulting instruction is `ldr x0, [x20]` at `kmem_cache_alloc_noprof+0x38`;
the reported base is the low/unmapped value `0x800700`. `x0` still shows the
valid `signal_cachep`-looking pointer (`ffff51d781004200`), so the register
state itself is internally inconsistent by the time the Oops is printed; the
consistent observation is that the cache pointer/base became `0x800700`
before the first slab access.

## Assessment

This is another random-victim corruption syndrome on the ISB-patched kernel,
not a deterministic bug in `kthreadd`. A host watcher saw 18 USB resets
between 03:30 and 09:15 on this image, with crash-free intervals varying from
seconds to an hour. The soak result is invalid as a stability pass and the
next step is a diagnostic cmdline (`kpti=off` / `nokaslr`) or debug build to
find the corruptor.

## Subsequent reproduction — 2026-12-26 13:51, halt-arbiter kernel + reverted EDL aboot

The same boot-time panic signature recurred on the test image combining the
MF601 EDL-key revert (`aboot.mbn` sha256
`c82286d4345441f3aefb09c293681f8d990373d07923bec628217505f6c3529c`) with the
halt-arbiter kernel (`squashfs-boot.img` sha256
`b3dc3ecb2ed5bc69e6545d9bf7c29ebc18b374d5c1f5e3a958e4d7e908f4c8ee`, embedded
raw `Image` `410e163f…`).

- Six consecutive warm `sync; reboot -f` cycles succeeded (`0e2f363a…` →
  `8cdfb867…` → `73e91c3e…` → `6dbba06f…` → `a689e29d…` → `f74de681…` →
  `99fec038…`), all live `warn=0`, `bootstatus=0`.
- Rebooting from `99fec038…` at 13:51:18 failed: USB disconnected immediately
  and did not re-enumerate; a physical power cycle was required. The next boot
  was `d194a582-dbb1-452a-980d-c47545802faa`.
- Its `console-ramoops-0` preserved the failed boot's panic:
  `[0.447946] Unable to handle kernel paging request at virtual address
  0000000000800700`, CPU2 PID2 `kthreadd`, `pc : kmem_cache_alloc_noprof+0x38`,
  `lr : copy_process+0x724`, `x20=0x800700`, `Kernel panic - not syncing:
  Oops: Fatal exception` at 0.651 s, `Rebooting in 5 seconds..` at 0.661 s.
  The panic reset did not return; the unit stayed off USB.
- Raw dump:
  [`halt-arbiter-kmem-cache-console-ramoops-0`](dumps/2026-12-26-mf601-25127-halt-arbiter-kmem-cache-console-ramoops-0.txt).

**Status (2026-12-26):** reverted EDL boot-key mapping and normal-restart
`qcom_scm_halt_pmic_arbiter()` do **not** eliminate the random memory
corruption. The failure is not tied to a fixed reboot count (old non-halt
kernel failed warm cycle 4; halt kernel passed 5 then 6 cycles in separate runs
and failed the next); when the boot panic hits before USB/userspace, the
`panic=5` reboot path can also fail to re-enumerate and require a physical
power cycle.
