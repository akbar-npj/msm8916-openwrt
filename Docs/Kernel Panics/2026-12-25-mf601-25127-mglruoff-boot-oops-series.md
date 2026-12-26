# 2026-12-25/26 — MF601 (THWC) — MGLRU-off test build boot Oops series

| | |
|---|---|
| Board | MF601STC_V02 (`mf601stc-v02`), THWC |
| Kernel / release | `6.12.122 #0` / `25.12.7-r1` (`CONFIG_LRU_GEN_ENABLED=n` test build) |
| Test image | `boot.img` sha256 `7907fb7587ba02abf86f3730f4cc98a5945681ded04625c910293afd90ad9426`, `sysupgrade.bin` sha256 `4342a297c5605d18fcd152932d3ad2d0901a47eb051325e2568c9d6cdd756efb` |
| When | after `sysupgrade -n` to the compile-time MGLRU-off build |
| Raw dumps | A (fwnode): [`fwnode-links-purge-console-ramoops-0`](dumps/2026-12-26-mf601-25127-fwnode-links-purge-console-ramoops-0.txt), [`fwnode-links-purge-dmesg-ramoops-0`](dumps/2026-12-26-mf601-25127-fwnode-links-purge-dmesg-ramoops-0.txt), [`fwnode-links-purge-dmesg-ramoops-1`](dumps/2026-12-26-mf601-25127-fwnode-links-purge-dmesg-ramoops-1.txt); B (timer): [`arch-timer-dmesg-ramoops-0`](dumps/2026-12-26-mf601-25127-arch-timer-dmesg-ramoops-0.txt), [`arch-timer-dmesg-ramoops-1`](dumps/2026-12-26-mf601-25127-arch-timer-dmesg-ramoops-1.txt); C (stall): [`class-to-subsys-console-ramoops-0`](dumps/2026-12-26-mf601-25127-class-to-subsys-console-ramoops-0.txt) |
| Status | **OBSERVED / build retired** — config change reverted; the reverted-LRU candidate then hit the separate `rq_online_fair` panic and 629 s RCU stall |

## Context

This build disabled MGLRU at compile time
(`# CONFIG_LRU_GEN_ENABLED is not set`) instead of runtime. Every observed
boot after the `sysupgrade -n` either Oopsed before userspace or stalled in
deferred probe. The previous image (MGLRU compiled in, runtime-disabled) had
completed a 4058 s soak and the sysupgrade itself; the new image changed only
the LRU configuration and dependent mm code.

Kernel command line in all captures:
`earlycon ignore_loglevel panic=5 oops=panic console=tty0
console=ttyMSM0,115200 root=/dev/mmcblk0p14 rootfstype=squashfs rootwait
init_on_alloc=1 init_on_free=1`.

## A — `fwnode_links_purge_consumers +0x3c` at 0.795 s

CPU 3, PID 1, `Comm: swapper/0`, during
`qcom_iommu_device_probe -> devm_of_platform_populate ->
of_platform_populate`. Fault is a NULL dereference at `0x0`:

```text
[    0.795446] Unable to handle kernel NULL pointer dereference at virtual address 0000000000000000
[    0.876692] pc : fwnode_links_purge_consumers+0x3c/0xfc
[    0.883311] lr : fwnode_links_purge_consumers+0x28/0xfc
[    0.961331] Call trace:
[    0.968376]  fwnode_links_purge_consumers+0x3c/0xfc
[    0.970699]  fw_devlink_purge_absent_suppliers.part.0+0x2c/0x7c
[    0.975499]  of_msi_configure+0x18/0x28
...
[    1.079648] Kernel panic - not syncing: Oops: Fatal exception
[    1.111031] Rebooting in 5 seconds..
```

`x19` is zero at the fault, and `x21/x22` hold the list-debug poison
constants `dead000000000100`/`dead000000000122` loaded for the later
`list_del`. The trace shows `of_msi_configure` calling
`fw_devlink_purge_absent_suppliers`; normal callers do not chain that way, so
the stack/frame also does not match the expected probe path.

## B — `arch_timer_set_next_event_virt_mem +0x14` at 0.844 s

A separate boot Oopsed on CPU 1, PID 0 (`swapper/1`), while programming the
timer from idle:

```text
[    0.844504] Unable to handle kernel paging request at virtual address 000000000a030844
[    0.944068] pc : arch_timer_set_next_event_virt_mem+0x14/0x60
[    0.950688] lr : clockevents_program_event+0xa0/0x120
[    1.000577] x7 : 000000000a030808 x8 : 000000000a030844
[    1.028991] Call trace:
[    1.036157]  arch_timer_set_next_event_virt_mem+0x14/0x60
[    1.038362]  clockevents_program_event+0xa0/0x120
[    1.043975]  tick_broadcast_set_event+0x40/0xb0
[    1.100567] Kernel panic - not syncing: Oops: Fatal exception
```

`x7 = 0x0a030808` should be the `ioremap` base of `arch_timer_mem`, but looks
like a small garbage value; the dereference at `0xa030844` follows. The
`arch_timer_mem` object is a `kzalloc` allocated by `arch_timer_mem_register`.

## C — `class_to_subsys +0x60` RCU self-stall at 21.9 s

A further boot did not panic; it booted only to 0.9 s and then stopped
progressing in deferred probe. At 21.946 s CPU 2 reported a self-detected RCU
stall in `kworker/u16:1` (`deferred_probe_work_func`):

```text
[   21.946053] rcu: INFO: rcu_preempt self-detected stall on CPU
[   21.946267] rcu: 	2-....: (6300 ticks this GP) idle=0a0c/1/0x4000000000000000 softirq=38/38 fqs=2100
[   21.960138] CPU: 2 UID: 0 PID: 53 Comm: kworker/u16:1 Not tainted 6.12.122 #0
[   21.960156] Workqueue: events_unbound deferred_probe_work_func
[   21.960185] pc : class_to_subsys+0x60/0xc0
[   21.960197] lr : class_to_subsys+0x2c/0xc0
```

The stack leads from device link teardown into `class_to_subsys`: a list
walk reaches a kobject whose `entry.next` points back to itself (the
`INIT_LIST_HEAD`/`list_del_init` state) instead of terminating, so the CPU
never returns to userspace.

## Assessment

Three distinct symptoms in one boot window — a NULL fwnode consumer link, a
garbage timer base pointer, and a self-looping kobject list — with no common
subsystem. They were treated as memory corruption, not three independent
driver bugs. The build was retired and `msm89xx/config-6.12` was reverted to
the default `CONFIG_LRU_GEN_ENABLED=y`; the reverted candidate then produced
the `rq_online_fair` panic and 629 s RCU stall recorded separately.
