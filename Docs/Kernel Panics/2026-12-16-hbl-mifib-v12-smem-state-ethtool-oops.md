# 2026-12-16 — HM-MIFIB-V12 — NULL deref in `qcom_smem_state_update_bits` from a netifd ethtool ioctl

| | |
|---|---|
| Board | HM-MIFIB-V12 (`hbl-mifib-v12`, DT `HM-MIFIB-V12 4G LTE USB WiFi Dongle`) |
| Kernel | `6.12.112 #0` SMP PREEMPT Sat Oct 17 21:45:38 2026 |
| Image | `25.12.6-r10` + local build with patch 884 (`q6asm-dai` stream teardown race fix), installed by `sysupgrade -F` the same night |
| Uptime at crash | **46.9 s** (Oops in `netifd`); the dump runs on to 346.85 s |
| Boot id | crashed boot not captured; the next (current) boot `3c0c5d3b-80bf-464e-8c98-b71738043f18` |
| Raw dump | [`dumps/2026-12-16-hbl-mifib-v12-smem-state-ethtool-oops.txt`](dumps/2026-12-16-hbl-mifib-v12-smem-state-ethtool-oops.txt) |
| Status | **OPEN** — one occurrence; the corruption of the `bam_dmux` object head is not explained |

> The dump is the pstore `console-ramoops` region, ASCII-sanitised (NUL bytes →
> spaces, control bytes stripped) so it renders in the browser. The region is
> ECC-damaged — its trailer reads `ECC: 551 Corrected bytes, 104 unrecoverable
> blocks` — so some timestamps and text are garbled. The `pc`, `lr`, register
> values, call trace and the watchdog lines are legible. Original raw file md5
> `e3837139abb1f87b2cd5ad2fed28ba24` (25539 bytes).
>
> Note on the log level: `kernel.printk = 6 4 1 6` suppresses KERN_INFO on the
> console, so boot-time `dev_info` lines (modem powerup, bam_dmux probe/CMD_OPEN)
> are absent. The arm64 die path calls `console_verbose()`, raising the console
> level to 15 for the rest of the boot — that is why the `dev_info` SSR line at
> 346 s *is* present. Absence of a `dev_info` line before 46.9 s does **not**
> prove the event did not happen.

## What the user saw

The unit came up after a fresh `sysupgrade` but had no internet; the user
rebooted it. `pstore` held this dump from that boot. The kernel did not panic —
the Oops killed `netifd` and the unit stayed up with bam-dmux quiesced.

## Signature

```text
[   46.875264] Unable to handle kernel NULL pointer dereference at virtual address 0000000000000004
[   46.883292]   ESR = 0x0000000096000006
[   46.897918]   FSC = 0x06: level 2 translation fault
[   46.931155] Internal error: Oops: 0000000096000006 [#1] PREEMPT SMP
[   47.044787] CPU: 3 UID: 0 PID: 2265 Comm: netifd Tainted: G           O       6.12.112 #0
[   47.074925] Hardware name: HM-MIFIB-V12 4G LTE USB WiFi Dongle (DT)
[   47.084489] pc : qcom_smem_state_update_bits+0x0/0x40
[   47.091366] lr : 0xffffb0895df308ac
[   47.096632] sp : ffff800083d8b9c0
[   47.110462] x23: 0000000adf81399a x22: ffff37ad4199f410 x21: ffff37ad44e89c20
[   47.117642] x20: ffff37ad44e890c0 x19: ffff37ad44e89080 x18: 0000000000000000
[   47.160348] x2 : 0000000000000000 x1 : 0000000000000000 x0 : 0000000000000000
[   47.167406] Call trace:
[   47.174523]  qcom_smem_state_update_bits+0x0/0x40
[   47.176843]  pm_generic_runtime_resume+0x28/0x40
[   47.181644]  __rpm_callback+0x44/0x190
[   47.186395]  rpm_callback+0x34/0x70
[   47.189889]  rpm_resume+0x38c/0x62c
[   47.193270]  __pm_runtime_resume+0x54/0x78
[   47.196811]  __dev_ethtool+0x90/0x1d00
[   47.200911]  dev_ethtool+0xe8/0x200
[   47.204643]  dev_ioctl+0x2f8/0x4f4
[   47.208032]  sock_do_ioctl+0xbc/0x110
[   47.211563]  sock_ioctl+0x2a4/0x320
[   47.215233]  __arm64_sys_ioctl+0x94/0xd0
[   47.218534]  invoke_syscall+0x50/0xf0
[   47.222767]  el0_svc_common.constprop.0+0x40/0xdc
[   47.226261]  do_el0_svc+0x18/0x20
[   47.230942]  el0_svc+0x18/0x60
[   47.234299]  el0t_64_sync_handler+0xc0/0xe0
[   47.237192]  el0t_64_sync+0x14c/0x150
[   47.241276] Code: 17ffff20 88dffe94 88dffeb5 00000000 (39401003)
[   47.245163] ---[ end trace 0000000000000000 ]---
[   81.365925] (NULL device *): bam_dmux: RX watchdog: quiesced 60s (pc_state=0, pc_line=0, rx=held, ring disarmed)
[  141.275932] (NULL device *): bam_dmux: RX watchdog: quiesced 120s (pc_state=0, pc_line=0, rx=held, ring disarmed)
[  201.315829] (NULL device *): bam_dmux: RX watchdog: quiesced 180s (pc_state=0, pc_line=0, rx=held, ring disarmed)
[  261.282947] (NULL device *): bam_dmux: RX watchdog: quiesced 240s (pc_state=0, pc_line=0, rx=held, ring disarmed)
[  321.362536] (NULL device *): bam_dmux: RX watchdog: quiesced 300s (pc_state=0, pc_line=0, rx=held, ring disarmed)
[  346.854576] (NULL device *): bam_dmux: SSR before shutdown: scheduling teardown work
```

(The dump text is ECC-damaged; the lines above are the cleaned transcription.
`qcom_smem_state_update_bits+0x0/0x40` has its size field garbled in the raw
text.)

## Reading of the trace

- Fault address `0x4` is NULL + offset 4. The faulting instruction
  `(39401003)` is `ldrb w3, [x0, #4]` — the first instruction of
  `qcom_smem_state_update_bits()` reading `state->orphan`
  (`drivers/soc/qcom/smem_state.c:45`). `x0 = 0`: the `state` pointer passed in
  was NULL.
- `lr = 0xffffb0895df308ac` is a raw `qcom_bam_dmux` address that the kernel did
  not symbolize: `bam_dmux_runtime_resume+0x8c` (module base
  `0xffffb0895df30820`), the return address after `bl qcom_smem_state_update_bits`
  in `bam_dmux_pc_vote(dmux, true)`. Verified against the disassembly of the
  built `qcom_bam_dmux.ko` (`bam_dmux_runtime_resume` 0x820: `ldr x0,[x19,#16]`
  at 0x898, `bl qcom_smem_state_update_bits` at 0x8a8, return at 0x8ac).
- The registers confirm the caller is the live bam-dmux object: `x19` is
  `dmux` (`ffff37ad44e89080`), `x20 = dmux + 0x40` (`pc_ack_completion`),
  `x21 = dmux + 0xba0` (`state_lock`), so `mutex_lock(&dmux->state_lock)`
  succeeded. The value loaded into `x0` was `dmux->pc` (offset 16) = 0.
- Trigger path: `netifd` issues `SIOCETHTOOL` (`system_get_ethtool_gro()` /
  `ETHTOOL_GGRO` while configuring an interface). `__dev_ethtool()` calls
  `pm_runtime_get_sync(dev->dev.parent)` (`net/ethtool/ioctl.c:3310`); for a
  `wwanN` netdev the parent is the `4080000.remoteproc:bam-dmux` platform
  device, whose runtime-PM resume callback is `bam_dmux_runtime_resume()` →
  `bam_dmux_pc_vote(dmux, true)` → `qcom_smem_state_update_bits(dmux->pc, ...)`.
- Why `dmux->pc == NULL`: probe acquires `dmux->pc` with
  `devm_qcom_smem_state_get()` before `platform_set_drvdata()`, netdev creation
  and `pm_runtime_enable()`, and returns `dev_err_probe` on failure. No code
  path sets `dmux->pc = NULL`. The netdev exists (netifd is doing ethtool on
  it) and the rest of the object is usable (mutex lock/unlock works; the
  watchdog reads its state), so this is not a legitimate probe-order state.
- Independent second indicator in the same dump: the watchdog and SSR warnings
  carry the `(NULL device *)` prefix, i.e. `dmux->dev == NULL`
  (`dev_warn(dmux->dev, ...)`), while later fields (`pc_ack_completion` at
  0x40, `rx` at 0x60, `state_lock` at 0xba0) still work and the watchdog
  reports `pc_state=0, pc_line=0, rx=held, ring disarmed`. The head of the live
  `struct bam_dmux` object has been zeroed at offsets 0 (`dev`) and 16 (`pc`) —
  a partial overwrite, not a wholesale free/reallocation.
- After the Oops kills `netifd` (`panic_on_oops=0`, process context), bam-dmux
  stays quiesced and never re-arms RX. At 346.85 s the SSR notifier runs (the
  unit is being shut down/rebooted). No panic line is present.

## Context before the crash

- First boot after `sysupgrade -F` to a local r10 build with patch 884
  (`q6asm-dai` stream teardown race fix). The previous boot had crashed with
  the kmalloc-4k Oops storm (separate record).
- Console log: normal boot, modules, `wcn36xx` up at ~16 s, two known
  `wcn36xx: ERROR hal_add_ba_session response failed err=5` warnings at 24 s
  and 35 s, then the Oops at 46.9 s.
- KERN_INFO is suppressed on the console until the Oops (see the note above),
  so the dump has no `bam_dmux` probe/`CMD_OPEN` lines; the watchdog's
  `quiesced 60s` at 81.36 s puts the last RX activity around ~21 s, before the
  Oops.
- No user action at the crash; the unit stayed up with no network until the
  user rebooted it.

## Reproduction attempts

None yet. This is the first occurrence of this signature.

## Proven / not proven

- Proven: the Oops is a NULL dereference at offset 4 of the
  `struct qcom_smem_state *` passed to `qcom_smem_state_update_bits()`,
  reached from `__dev_ethtool+0x90` (runtime-PM resume of the bam-dmux parent)
  → `pm_generic_runtime_resume` → `bam_dmux_runtime_resume` →
  `bam_dmux_pc_vote`.
- Proven: `dmux->pc` (offset 16) was 0 at the fault, and `dmux->dev` (offset 0)
  was also NULL (the `(NULL device *)` warnings), while later fields of the
  same object were intact.
- Proven: source and probe ordering never leave `dmux->pc` NULL for a live,
  probed bam-dmux device; the object head was corrupted/zeroed after probe.
- Not proven: what wrote the zeros into the head of the `struct bam_dmux`
  object (overflow from a preceding slab object, partial reuse after free, or a
  stray write).
- Not proven: whether this shares a corruptor with the kmalloc-4k freelist
  corruption seen the same night (12-16 storm record), the 12-15
  `nf_nat_setup_info` panic, the 12-10 SMD kmalloc panic and the 10-29
  `kmem_cache` panic.
- Ruled out: a probe failure leaving `dmux->pc` NULL (the netdev exists and the
  object is otherwise live); a legitimate NULL from probe ordering.

## Next step

Soak the same image with `slub_debug=FZPU` (or a KASAN build) so the allocator
records the write that zeroes the `bam_dmux` object head; copy
`console-ramoops-0` off the unit before every reboot. Watch for the
`(NULL device *)` prefix on `bam_dmux` messages as an early warning that the
head has been zeroed again.
