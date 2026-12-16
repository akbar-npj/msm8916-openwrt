# 2026-12-16 — HM-MIFIB-V12 — kmalloc-4k freelist Oops storm ending in `rmtfs` Oops during `rproc_shutdown`

| | |
|---|---|
| Board | HM-MIFIB-V12 (`hbl-mifib-v12`, DT `HM-MIFIB-V12 4G LTE USB WiFi Dongle`) |
| Kernel | `6.12.112 #0` SMP PREEMPT Sat Oct 17 21:45:38 2026 |
| Image | `25.12.6-r10` + local build with patch 888 (`q6asm-dai` stream teardown race fix), first boot after `sysupgrade -F` |
| Uptime at crash | visible log starts **959.1 s**; final Oops at **1250.76 s**, last line 1251.16 s (the console ring had wrapped; the boot and the first Oopses are lost) |
| Boot id | crashed boot not captured |
| Raw dump | [`dumps/2026-12-16-hbl-mifib-v12-kmalloc4k-oops-storm.txt`](dumps/2026-12-16-hbl-mifib-v12-kmalloc4k-oops-storm.txt) |
| Status | **OPEN** — recurring storm, no reproduction attempt yet |

> The dump is the pstore `console-ramoops` region, ASCII-sanitised (NUL bytes →
> spaces, control bytes stripped). The 232 KB region is heavily ECC-damaged —
> its trailer reads `ECC: 5547 Corrected bytes, 757 unrecoverable blocks` — so
> many timestamps and words are garbled; the `pc`/`lr`, register lines, call
> traces and the A2 assertion are legible. Original raw file md5
> `a0e8546cf2dd52173624af16339ca96e` (232739 bytes; it contained no NUL bytes).
>
> The dump begins mid-Oops at 959.13 s because the console ring wrapped; the
> first Oops and the event that corrupted the heap are **not** in this dump.
> Because the first Oops happened before the visible window, `console_verbose()`
> had already raised the console log level to 15, so the visible log includes
> `dev_info` messages.

## What the user saw

The unit rebooted on its own about 21 minutes after the post-sysupgrade boot.
The user noticed the reboot; `pstore` held this dump.

## Signature

```text
[  959.181338] Internal error: Oops: 0000000096000004 [#338] PREEMPT SMP
[  959.291453] CPU: 3 UID: 0 PID: 11361 Comm: cat Tainted: G      D W  O       6.12.112 #0
[  959.312745] pc : __kmalloc_cache_noprof+0x78/0x310
[  959.239495] lr : kernfs_iop_get_link+0x34/0x1f0
[  959.359493] x23: 0000000000000dc0 x22: 000000000001379b x21: a7edaf3b92434a29
[  959.366661] x20: ffff42bec1001d00 x19: d975c4fe2e01b5d6 x18: 0000000000000000
[  959.409406] x2 : 00000000000137a3 x1 : ffff42bec22fab80 x0 : d6bd012efec475d9
[  959.416428] Call trace:
[  959.423510]  __kmalloc_cache_noprof+0x78/0x310
[  959.425862]  kernfs_iop_get_link+0x34/0x1f0
[  959.430294]  step_into+0x538/0x640
[  959.434369]  walk_component+0x48/0x184
[  959.437903]  link_path_walk.part.0.constprop.0+0x20c/0x380
[  959.441590]  path_openat+0x8c/0xdd8
[  959.447104]  do_filp_open+0x6c/0x100
[  959.450431]  do_sys_openat2+0x8c/0xc0
[  959.454251]  __arm64_sys_openat+0x4c/0x7c
[  959.480530] Code: f9405e95 8b040260 b9400823 dac00c00 (f8646a64)
[  959.484306] ---[ end trace 0000000000000000 ]---
```

The same Oops repeats from `[#338]` at 959.18 s to `[#389]` at 1250.76 s
(at least 32 legible Oops headers; `[#169]` at 1032 s is ECC corruption of
`#369`). The last one:

```text
[ 1250.608822] bam-dmux 4080000.remoteproc:bam-dmux: bam_dmux: SSR before shutdown: scheduling teardown work
[ 1250.691130] bam-dmux 4080000.remoteproc:bam-dmux: bam_dmux: executing serialized asynchronous SSR teardown
[ 1250.757270] qcom-q6v5-mss 4080000.remoteproc: fatal error received: a2_power.c:3017:A2 Assertion Failed
[ 1250.760686] Internal error: Oops: 0000000096000004 [#389] PREEMPT SMP
[ 1250.766115] remoteproc remoteproc0: crash detected in 4080000.remoteproc: type fatal error
[ 1250.895378] CPU: 3 UID: 0 PID: 16400 Comm: rmtfs Tainted: G      D W  O       6.12.112 #0
[ 1250.936874] pc : __kmalloc_cache_noprof+0x78/0x310
[ 1250.943877] lr : kobject_uevent_env+0xa8/0x548
[ 1250.963674] x23: 0000000000000dc0 x22: 000000000001379b x21: a7edaf3b92434a29
[ 1250.970731] x20: ffff42bec1001d00 x19: d975c4fe2e01b5d6
[ 1251.013513] x2 : 00000000000137a3 x1 : ffff42bed0944880 x0 : d6bd012efec475d9
[ 1251.020618] Call trace:
[ 1251.027643]  __kmalloc_cache_noprof+0x78/0x310
[ 1251.029912]  kobject_uevent_env+0xa8/0x548
[ 1251.034484]  kobject_uevent+0x10/0x18
[ 1251.038502]  device_del+0x248/0x370
[ 1251.042230]  cdev_device_del+0x1c/0x60
[ 1251.045534]  rpmsg_ctrldev_remove+0x54/0x84
[ 1251.049353]  rpmsg_dev_remove+0x34/0x64
[ 1251.053447]  device_remove+0x48/0x80
[ 1251.057310]  device_release_driver_internal+0x1cc/0x220
[ 1251.061081]  device_release_driver+0x14/0x20
[ 1251.066023]  bus_remove_device+0xcc/0x160
[ 1251.070594]  device_del+0x14c/0x370
[ 1251.074434]  device_unregister+0x14/0x2c
[ 1251.077737]  qcom_smd_remove_device+0xc/0x18
[ 1251.081967]  device_for_each_child+0x4c/0x94
[ 1251.086160]  qcom_smd_unregister_edge+0x40/0x13c
[ 1251.090480]  qcom_unregister_dump_segments+0xc0/0x100 [qcom_common]
[ 1251.095031]  rproc_stop_subdevices+0x38/0x60
[ 1251.101005]  rproc_stop+0x40/0x100
[ 1251.105396]  rproc_shutdown+0x88/0x120
[ 1251.108541]  state_store+0xac/0x100
[ 1251.112223]  dev_attr_store+0x14/0x24
[ 1251.115734]  sysfs_kf_write+0x40/0x4c
[ 1251.119487]  kernfs_fop_write_iter+0x128/0x1f4
[ 1251.123140]  vfs_write+0x1c8/0x3c8
[ 1251.127547]  __arm64_sys_pwrite64+0x74/0xb0
[ 1251.153785] Code: f9405e95 8b040260 b9400823 dac00c00 (f8646a64)
[ 1251.157681] ---[ end trace 0000000000000000 ]---
```

## Reading of the trace

- The fault address (`0075c4fe2e01bdd6`, identical in every legible Oops) is
  garbage, between user and kernel address ranges. The faulting instruction
  `(f8646a64)` is `ldr x4, [x19, x4]` with `x4 = 0x800`: SLUB reading the
  next-freelist pointer at object+0x800 (the freepointer offset for the 4 KiB
  kmalloc cache) from the object pointer in `x19`.
- `x19 = 0xd975c4fe2e01b5d6`; masking the top byte gives
  `0x0075c4fe2e01b5d6`, and `+0x800` is the fault address. The per-CPU
  kmalloc-4k freelist head on CPU 3 is corrupted; the allocator dereferences
  the garbage object pointer.
- All Oopses carry the **identical** register state — `x19 d975c4fe2e01b5d6`,
  `x21 a7edaf3b92434a29`, `x0 d6bd012efec475d9`, `x2 0x137a3`,
  `x20 ffff42bec1001d00`, `x23 0xdc0`/`0xcc0`, `x24 0x1000` or `0xa20` (both
  round up to the 4 KiB kmalloc cache) — and all run on CPU 3. This is not a
  series of independent corruptions: the same corrupted freelist head is hit
  again and again because the Oops kills the task before the freelist can be
  updated, so the next kmalloc-4k on CPU 3 faults identically.
- The victims are unrelated allocation paths: `cat` and `usb-gadget-prob`
  walking sysfs links (`kernfs_iop_get_link` → `kzalloc(PAGE_SIZE)`),
  `killall`/`procd` (`proc_pid_readlink`), `squashfs_page_actor_init_special`
  during `execve`, and `rmtfs` (`kobject_uevent_env`). They are victims, not
  causes.
- At 1250.61–1250.76 s the dump shows `bam_dmux: SSR before shutdown`,
  `executing serialized asynchronous SSR teardown`, the
  `a2_power.c:3017:A2 Assertion Failed` fatal error and the `rmtfs` Oops while
  writing `stop` to `/sys/class/remoteproc/remoteproc0/state`. These are late
  in the storm (the visible Oopses began 291 s earlier), not the trigger.
- At 1209.8–1210.2 s, after Oops #387 killed `procd`, `do_exit` warns
  (`WARNING: CPU: 3 PID: 15919 at kernel/exit.c:892`) and
  `BUG: Bad rss-counter state` follows — expected fallout of a task dying from
  an Oops mid-exit.

## Context before the crash

- First boot after `sysupgrade -F` to a local r10 build with patch 884
  (`q6asm-dai` stream teardown race fix). The console ring wrapped, so the
  boot log and the first Oopses are gone; the visible window covers 959–1251 s.
- No user action at the time; the unit rebooted on its own.
- The next boot produced the NULL-deref Oops in `qcom_smem_state_update_bits`
  (separate record).

## Reproduction attempts

None yet. First occurrence of this kmalloc-4k freelist-corruption signature
(same heap-corruption family as the 10-29, 12-10, 12-15 and 12-16 records).

## Proven / not proven

- Proven: the faulting instruction is the SLUB freelist-pointer read
  (`ldr x4, [x19, x4]`, `x4 = 0x800`) in `__kmalloc_cache_noprof`, on a garbage
  object pointer `x19` with identical registers across every Oops on CPU 3 →
  one corrupted kmalloc-4k per-CPU freelist head, hit repeatedly.
- Proven: the victims are unrelated allocation paths (kernfs/sysfs, procfs,
  squashfs, `kobject_uevent`) — victims, not causes.
- Proven: the A2 assertion and the `rmtfs` Oops during `rproc_shutdown` happen
  ~290 s after the visible storm begins; they are late consequences, not the
  trigger.
- Not proven: what corrupted the kmalloc-4k freelist head (same open corruptor
  question as the other records).
- Ruled out: independent per-caller bugs; the A2 assertion or `rmtfs` shutdown
  being the trigger; a normal allocation failure.

## Next step

Boot with `slub_debug=FZPU` (or a KASAN test image) to catch the overwrite of
the kmalloc-4k freelist / the `bam_dmux` object head; copy
`console-ramoops-0` off the unit before every reboot. Use the identical
register signature (`x19=d975c4fe2e01b5d6`, fault `0075c4fe2e01bdd6`) as the
fingerprint of this corruption in later dumps.
