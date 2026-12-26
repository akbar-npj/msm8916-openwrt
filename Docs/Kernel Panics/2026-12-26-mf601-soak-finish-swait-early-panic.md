# 2026-12-26 — MF601 (THWC) — `finish_swait` boot panic on the restored 60-min soak image

| | |
|---|---|
| Board | MF601STC_V02 (`mf601stc-v02`), THWC |
| Kernel / release | `6.12.122 #0` / `msm8916-openwrt 25.12.7-r1 r33553-be3d18fc70` |
| Image | restored T26 60-min soak stage: p13 `f4b0f4ab…`, p14 `ab0d720f…`, fresh p15 |
| Uptime at panic | `0.835493 s` Oops, `0.843317 s` panic (before rootfs/init) |
| Boot id (subsequent healthy boot) | `7023f946-91da-497a-81c4-407139117db6` |
| Raw dumps | [`console-ramoops-0`](dumps/2026-12-26-mf601-soak-finish-swait-console-ramoops-0.txt), [`dmesg-ramoops-0`](dumps/2026-12-26-mf601-soak-finish-swait-dmesg-ramoops-0.txt), [`dmesg-ramoops-1`](dumps/2026-12-26-mf601-soak-finish-swait-dmesg-ramoops-1.txt) |
| Status | **OPEN** — random pointer corruption still present on the restored soak stage |

## What the user saw

The unit spontaneously rebooted around 19:52 (host saw the gadget USB
disconnect at `19:52:03`, re-enumerate as a new gadget at `19:52:43`).

## Signature

```text
[    0.835493] Unable to handle kernel NULL pointer dereference at virtual address 0000000000000008
[    0.835570] Internal error: Oops: 0000000096000004 [#1] PREEMPT SMP
[    0.835589] CPU: 0 UID: 0 PID: 0 Comm: swapper/0 Not tainted 6.12.122 #0
[    0.835606] pstate: 20000005 (nzCv daif -PAN -UAO -TCO -DIT -SSBS BTYPE=--)
[    0.835617] pc : finish_swait+0x24/0xa0
[    0.835632] lr : handle_softirqs+0x128/0x240
[    0.835800] x2 : 00000000fffea138 x1 : 0000000000000000 x0 : ffffa450f0040d80
[    0.835817] Call trace:
[    0.835822]  finish_swait+0x24/0xa0
[    0.835833]  __do_softirq+0x10/0x18
...
[    0.835918]  default_idle_call+0x24/0x40
[    0.835931]  do_idle+0x224/0x244
[    0.835956]  rest_init+0xd4/0xe0
[    0.835999] Code: a9025bf5 aa0003f5 d5384100 b900181f (c8dffe80)
[    0.843317] Kernel panic - not syncing: Oops: Fatal exception in interrupt
[    1.981112] SMP: failed to stop secondary CPUs 2-3
[    1.981121] Kernel Offset: 0x24506f200000 from 0xffff800080000000
```

## Reading of the trace

- Fault address is **NULL + 0x8** (read, `ESR 0x96000004`, level-0
  translation fault); `[0000000000000008] user address but active_mm is
  swapper`. CPU0 is in `swapper/0` softirq handling returned from idle.
- The exact build's `vmlinux` (p13 kernel binary sha `f4b0f4ab…` matches
  `openwrt/build_dir/.../generic-mf601stc-v02-kernel.bin`) disassembles
  `finish_swait+0x24` as `ldar x0,[x20]`, where `x20 = x1 + 8` from
  `finish_swait+0x10`. The log has `x1 = 0`, `x20 = 8` — i.e.
  `finish_swait()` was invoked with a **NULL swait queue head** and faults on
  `&q->task_list`.
- `finish_swait` is not normally called from `handle_softirqs`; the logged
  `lr = handle_softirqs+0x128` lands on a conditional branch (`cbnz`), not a
  call return point, and the unwinder skips `handle_softirqs` on the stack.
  Both the argument and control-flow context are invalid → random pointer /
  stack corruption (same victim class as T14–T32), not a functional bug in
  swait/softirq.
- Prior boot `48413963…` had been healthy at uptime 186 s (19:41) and went
  down at ~19:52:03; its pstore was overwritten by this crash (ramoops keeps
  only the latest crash). Host disconnect `19:52:03`, crash-boot RTC 1441 s,
  current-boot RTC 1451 s (10 s later), current kernel start ~19:52:15 —
  consistent with panic → `panic=5` auto-reboot → this early panic →
  `panic=5` auto-reboot → healthy boot `7023f946…`. The first reset's exact
  cause is not proven because its dump was overwritten.

## Context before the crash

Restored T26 60-min soak stage with freshly reformatted `rootfs_data`, runtime
MGLRU off (`0x0000`), `misc` cookie zero, bootloader untouched. The crashing
boot died at 0.835 s before rootfs mount / userspace; no workload involved.

## Proven / not proven

- Proven: an Oops in early-boot softirq context (`finish_swait` with NULL
  swait queue, fault `0x8`) caused the panic and `panic=5` auto-reboot.
- Proven: the crash occurred on the same restored soak image whose p13/p14
  hashes were verified on-device; no bootloader change.
- Not proven: the cause of the preceding `48413963…` reset (overwritten
  pstore); timing fits another panic + `panic=5` reset, but a manual/warm
  reset cannot be excluded from retained data.

## Next step

Keep the soak image as baseline, capture pstore after every boot, and treat
consecutive panics as one event whose earlier dump can be lost — if the goal
is to preserve the first crash, avoid letting a second panic overwrite ramoops
(e.g. stop the `panic=5` reboot loop around the collection window).
