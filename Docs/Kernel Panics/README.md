# Kernel panic & oops archive

Public record of every kernel crash collected on this project's devices, kept so a
future investigation does not have to re-derive the signatures. Raw dumps live in
[`dumps/`](dumps/); one markdown record per incident sits next to this file.

This is evidence, not a changelog: a record says what the kernel printed, on which
build, after what, and what is proven vs. suspected. Analysis that turned into a
fix belongs in the normal `Docs/` tree and should be linked from here.

---

## Index

| Date | Board | Kernel | Class | Signature | Record |
|---|---|---|---|---|---|
| 2026-09-20 | UFI001B | 6.12.94 | Oops — NULL deref | `bam_dmux_skb_dma_map+0x20` ← `bam_dmux_send_cmd` ← `bam_dmux_netdev_stop`, addr `0xc8` | [record](2026-09-20-ufi001b-bamdmux-netdev-stop.md) |
| 2026-09-21 | HMU05 | 6.12.94 | WARNING — list corruption | `__list_del_entry_valid_or_report` ← `remove_wait_queue` ← `poll_freewait`, comm `qmi-proxy` | [record](2026-09-21-hmu05-list-corruption.md) |
| 2026-10-29 | HM-MIFIB-V12 | 6.12.112 | Panic — init killed | `kmem_cache_alloc_noprof` with a corrupted `kmem_cache *`, then `Attempted to kill init` | [record](2026-10-29-hbl-mifib-v12-kmem-cache-corruption.md) |
| 2026-12-04/05 | MF601 (THWC) | 6.12.112 | Oops series — poisoned/corrupt pointers | `0xcccccccccccccd54`, NULL `0x7f`/`0x0`, `kmem_cache_free_bulk` ← `mt_destroy_walk` | [record](2026-12-04-mf601-oops-series.md) |
| 2026-12-10 | HM-MIFIB-V12 | 6.12.112 | Panic — kmalloc in IRQ | `__kmalloc_node_track_caller_noprof` ← SMD/rpmsg IRQ, garbage fault address | [record](2026-12-10-hbl-mifib-v12-icc-kmalloc-panic.md) |
| 2026-12-15 | HM-MIFIB-V12 | 6.12.112 | Panic — forwarding softirq | `nf_nat_setup_info+0x8c` ← `nft_do_chain` ← `ip_forward`, garbage fault address | [record](2026-12-15-hbl-mifib-v12-nf-nat-panic.md) |
| 2026-12-16 | HM-MIFIB-V12 | 6.12.112 | Panic — forwarding softirq | `__kmalloc_node_track_caller_noprof+0xd0` ← `kmalloc_reserve` ← `pskb_expand_head` ← `ip_forward`, garbage fault address | [record](2026-12-16-hbl-mifib-v12-ipforward-pskb-panic.md) |
| 2026-12-16 | HM-MIFIB-V12 | 6.12.112 | Oops storm — kmalloc-4k freelist | `__kmalloc_cache_noprof+0x78` (`x19=d975c4fe2e01b5d6`) repeated on CPU 3; ends in A2 assertion + `rmtfs` Oops during `rproc_shutdown` | [record](2026-12-16-hbl-mifib-v12-kmalloc4k-oops-storm.md) |
| 2026-12-16 | HM-MIFIB-V12 | 6.12.112 | Oops — NULL deref via ethtool runtime PM | `qcom_smem_state_update_bits+0x0` ← `pm_generic_runtime_resume` ← `__dev_ethtool+0x90`, addr `0x4` | [record](2026-12-16-hbl-mifib-v12-smem-state-ethtool-oops.md) |
| 2026-12-25 | MF601 | 6.12.122 | Boot hang / Oops — warm-reset peripheral state | `finish_task_switch+0x88` on `rq->prev_mm=0xa7374`; separate boot stuck in qcom-iommu with RCU stalls at 21 s | [record](2026-12-25-mf601-25127-warmreset-boot-hang-and-oops.md) |
| 2026-12-25 | MF601 | 6.12.122 | Oops — NULL cgroup rstat link | `cgroup_rstat_flush_locked+0x13c` (`cgroup_rstat_push_children`, `child->rstat_flush_next` at `0x2c0`), comm `kworker/u16:1` | [record](2026-12-25-mf601-25127-cgroup-rstat.md) |
| 2026-12-26 | MF601 | 6.12.122 | Oops series — MGLRU-off build boot deaths | `fwnode_links_purge_consumers+0x3c` NULL; `arch_timer_set_next_event_virt_mem+0x14` at `0xa030844`; `class_to_subsys+0x60` RCU self-stall at 21.9 s | [record](2026-12-25-mf601-25127-mglruoff-boot-oops-series.md) |
| 2026-12-26 | MF601 | 6.12.122 | Oops — NULL scheduler runqueue base | `rq_online_fair+0x24` (`ldr x0,[x0,#0xaa8]`, `x0=0`), CPU2 `swapper/2` at 0.849 s, KASLR `0x42a4dac00000` | [record](2026-12-26-mf601-25127-rq-online-fair-panic.md) |
| 2026-12-26 | MF601 | 6.12.122 | Hang — RCU stall and watchdog reset | `rcu_preempt detected stalls on CPUs/tasks` CPU1 at 629.676 s, no NMI stack; next boot `bootstatus=32` | [record](2026-12-26-mf601-25127-rcu-stall-watchdog.md) |
| 2026-12-26 | MF601 | 6.12.122 | Oops — ISB build boot-time slab panic | `kmem_cache_alloc_noprof+0x38` (`ldr x0,[x20]`), fault `0x800700`, `x20=0x800700`, called from `copy_process`/`copy_signal` on `kthreadd` at 0.496 s; **recurred 0.447 s** on halt-arbiter kernel + reverted-EDL `aboot` at warm cycle 7 (13:51), panic reset left unit off USB | [record](2026-12-26-mf601-25127-isb-kmem-cache-panic.md) |
| 2026-12-26 | MF601 | 6.12.122 | Oops — kpti=off boot IRQ panic | `note_interrupt+0x34` alignment write fault at `0x1` on CPU0 `swapper/0`, from `handle_edge_irq`←`pmic_arb_chained_irq` at 0.910 s | [record](2026-12-26-mf601-25127-kpti-off-note-interrupt-panic.md) |
| 2026-12-26 | MF601 | 6.12.122 | Oops — kpti=off `kmem_cache_create` panic | `__kmem_cache_create_args+0x330` fault `00202000d4201fa0`, repeated `d4202000` pointer pattern, from `fib_trie_init` at 0.552 s | [record](2026-12-26-mf601-25127-kpti-off-kmem-cache-create-panic.md) |
| 2026-12-26 | MF601 | 6.12.122 | Oops — cpuidle-off tick panic | `tick_nohz_handler+0xe0` load fault at `0x1` on CPU1 `swapper/1`, from `hrtimer_interrupt`←`default_idle_call` at 0.765 s | [record](2026-12-26-mf601-25127-cpuidle-off-tick-nohz-panic.md) |
| 2026-12-26 | MF601 | 6.12.122 | Oops — restored-soak `finish_swait` boot panic | `finish_swait+0x24` (`ldar x0,[x20]`, `x20=8`, `x1=0`) NULL swait queue in CPU0 `swapper/0` softirq at 0.835 s; panic → `panic=5` auto-reboot | [record](2026-12-26-mf601-soak-finish-swait-early-panic.md) |
| 2026-12-26 | MF601 | 6.12.122 | Oops — early execute from non-executable memory | `IABT` level-3 permission fault at `0xffffb408872b7d00` (= link `0xffff800080cb7d00` data) on CPU3 PID1 `swapper/0` at 0.774 s; `PC=LR` garbage, `x17` ASCII `735s-128`; panic → `panic=5` reboot | [record](2026-12-26-mf601-early-exec-nonexec-ramoops.md) |

### The cross-cutting pattern

Four boards, twenty incidents, and the victims have nothing in common: `execve`,
`mmap`, page-table teardown, `poll()`, cpufreq/RPM, SMD, IPv4 NAT forwarding,
the RX forwarding softirq, sysfs/procfs/squashfs lookups and an ethtool ioctl.
What they *do* share is the shape of the fault — a **pointer that is garbage
rather than NULL** (`d987c0eff6b2173c`, `0xcccccccccccccd54`, a bogus list head,
`001b1d802000160`, `0xd975c4fe2e01b5d6`), which is the signature of **heap/slab
corruption**, not of nine independent bugs. The 2026-12-16 ethtool Oops adds a
different shape — a NULL `dmux->pc` in a live `struct bam_dmux` whose head was
zeroed while the rest of the object still worked — which points at the same
kind of stray overwrite rather than a probe bug.

Two corruptors are plausible and not yet excluded: `qcom_bam_dmux` (data path,
allocates skbs per RX/TX) and `wcn36xx` (out-of-tree Wi-Fi driver, already the
subject of a dedicated investigation). The 2026-09-20 oops is *inside* bam-dmux;
the 2026-12-10 panic is in an skb allocation in the SMD IRQ path while bam-dmux
channels are active; the 2026-12-16 storm is a corrupted kmalloc-4k per-CPU
freelist head on CPU 3, and the 2026-12-16 ethtool oops shows the head of a live
`struct bam_dmux` object zeroed. None is proof, but they point the same way.

---

## Collecting from a live unit

`pstore` keeps only the **latest** crash, so copy it off the unit before rebooting.

```sh
ls -l /sys/fs/pstore/
cat /sys/fs/pstore/console-ramoops-0 > /tmp/console-ramoops-0.txt
for f in /sys/fs/pstore/dmesg-ramoops-*; do echo "== $f"; head -1 "$f"; done
# pull them to the dev host
```

`dmesg-ramoops-*.enc.z` are sometimes unreadable after a second crash
(`pstore: zlib_inflate() failed, ret = -3`); the console dump is the reliable one.

Useful context to capture with every dump:

```sh
cat /proc/sys/kernel/random/boot_id; cut -d. -f1 /proc/uptime
cat /proc/version; cat /tmp/sysinfo/board_name
dmesg | grep -E 'WARNING: CPU|Internal error|Oops' | tail
```

## Adding a record

1. Copy the raw dump(s) to `dumps/<date>-<board>-<slug>.txt` (keep them verbatim).
2. Write `<date>-<board>-<slug>.md` from [`TEMPLATE.md`](TEMPLATE.md).
3. Add a row to the index above.
4. Commit on `docs/kernel-panics` and push.

Do not rewrite a dump to "clean it up". If a dump is unreadable, say so and keep
whatever fragment survives.
