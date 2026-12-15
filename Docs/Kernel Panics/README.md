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

### The cross-cutting pattern

Four boards, six incidents, and the victims have nothing in common: `execve`,
`mmap`, page-table teardown, `poll()`, cpufreq/RPM, SMD, and now IPv4 NAT
forwarding. What they *do* share is the shape of the fault — a **pointer that
is garbage rather than NULL** (`d987c0eff6b2173c`, `0xcccccccccccccd54`, a
bogus list head, `001b1d802000160`), which is the signature of **heap/slab
corruption**, not of six independent bugs.

Two corruptors are plausible and not yet excluded: `qcom_bam_dmux` (data path,
allocates skbs per RX/TX) and `wcn36xx` (out-of-tree Wi-Fi driver, already the
subject of a dedicated investigation). The 2026-09-20 oops is *inside* bam-dmux;
the 2026-12-10 panic is in an skb allocation in the SMD IRQ path while bam-dmux
channels are active. Neither is proof, but both point the same way.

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
