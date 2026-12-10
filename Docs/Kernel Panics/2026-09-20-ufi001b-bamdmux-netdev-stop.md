# 2026-09-20 — UFI001B — NULL deref in bam-dmux when the netdev is closed

| | |
|---|---|
| Board | UFI001B |
| Kernel | `6.12.94` |
| Uptime at oops | 159.9 s |
| Raw dump | [`dumps/2026-09-20-ufi001b-bamdmux-netdev-stop-oops.txt`](dumps/2026-09-20-ufi001b-bamdmux-netdev-stop-oops.txt) |
| Status | **OPEN** (no fix recorded) |

## Signature

```text
[  159.883904] Unable to handle kernel NULL pointer dereference at virtual address 00000000000000c8
[  159.939664] Internal error: Oops: 0000000096000006 [#1] PREEMPT SMP
[  160.127188] Call trace:
[  160.134297]  bam_dmux_skb_dma_map+0x20/0xf8 [qcom_bam_dmux]
[  160.136561]  bam_dmux_send_cmd+0x98/0x120 [qcom_bam_dmux]
[  160.142114]  bam_dmux_netdev_stop+0x48/0x6c [qcom_bam_dmux]
[  160.147670]  __dev_close_many+0xa8/0x114
[  160.153049]  __dev_change_flags+0xbc/0x200
[  160.157216]  dev_change_flags+0x20/0x64
[  160.161121]  dev_ifsioc+0x280/0x38c
[  160.164853]  dev_ioctl+0x258/0x4f4
[  160.168326]  sock_do_ioctl+0xbc/0x110
```

## Reading

Bringing the wwan netdev **down** (an `ioctl` → `dev_change_flags` →
`ndo_stop`) sends a bam-dmux command, and `bam_dmux_skb_dma_map` dereferences
`NULL + 0xc8`. So some object that `send_cmd` expects (the BAM device or the
DMA channel) is already gone by the time `ndo_stop` runs.

This is a **deterministic-looking NULL deref in the data-path driver**, not a
random victim. It is included here because bam-dmux is also the prime suspect in
the heap-corruption family ([2026-12-10](2026-12-10-hbl-mifib-v12-icc-kmalloc-panic.md)),
and a `NULL + 0xc8` here is worth re-checking when that driver is audited.

## Not established

- Whether this was fixed by a later bam-dmux change (the dump predates the
  2026-10 patches by weeks).
- Whether it reproduces on the current image — the capture came from a stock-boot
  RF check, not a targeted test.
