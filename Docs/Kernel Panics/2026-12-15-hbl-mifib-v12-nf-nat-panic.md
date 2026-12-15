# 2026-12-15 — HM-MIFIB-V12 — paging fault in `nf_nat_setup_info` on the forwarding path

| | |
|---|---|
| Board | HM-MIFIB-V12 (`hbl-mifib-v12`, DT `HM-MIFIB-V12 4G LTE USB WiFi Dongle`) |
| Kernel | `6.12.112 #0` SMP PREEMPT Sat Oct 17 21:45:38 2026 |
| Image | `25.12.6-r10` (`r33311-981c978eff`) |
| Uptime at crash | **168.4 s** (fault); panic at 168.99 s |
| Boot id | crashed boot not captured; post-crash boot `14de0449-9d20-4fd4-a3ca-a0e1d9c9deb1` |
| Raw dump | [`dumps/2026-12-15-hbl-mifib-v12-nf-nat-panic.txt`](dumps/2026-12-15-hbl-mifib-v12-nf-nat-panic.txt) |
| Status | **OPEN** — one occurrence, no reproduction attempt yet |

> The dump is the pstore `console-ramoops` region, ASCII-sanitised (NUL bytes →
> spaces, control bytes stripped) so it renders in the browser. The region is
> heavily ECC-damaged — its own trailer reads
> `ECC: 5 Corrected bytes, 204 unrecoverable blocks` — so most of the log text
> has scattered byte corruption (e.g. `I`terjal errob: OopC2`). The fault
> address, `pc`/`lr`, the panic line and the broad shape of the call trace are
> legible; the exact `+0x.../0x...` offsets on several trace lines are not.
> Original raw file md5 `bb593b1de6fe4db3ad045d6c3c061d06` (26157 bytes).

## What the user saw

The unit rebooted on its own about three minutes after a boot. The user noticed
the reboot and asked to check `ramoops`; `pstore` held this dump. No panic was
triggered by hand, and the preceding boot had been healthy enough to carry
normal LAN traffic.

## Signature

```text
[  168.41143] Unable to handle kernel paging request at virtual address 001b1d802000160
[  168.51870]   ESR = 0x0000000096000004
[  168.53034]   FSC = 0x04: level 0 translation fault
[  168.56071] Internal error: Oops: 0000000096000004 [#1] PREEMPT SMP
[  168.67082] CPU: 3 UID: 0 PID: 0 Comm: swapper/3 ...
[  168.70099] Hardware name: HM-MIFIB-V12 4G LTE USB WiFi Dongle (DT)
[  168.709158] pc : nf_nat_setup_info+0x8c/0xb34 [nf_nat]
[  168.704904] lr : nf_nat_setup_info+0x80/0x1b4 [nf_nat]
[  168.794959] Call trace:
[  168.819504]  nf_nat_setup_info+0x8c/0xb34 [nf_nat]
[  168.843370]  nf_nat_ipv4_manip_pkt+0xd8/0x14c [nf_nat]
[  168.809200]  0xffff... (ECC-garbled frame)
[  168.814200]  nft_do_chain+0x... [nf_tables]
[  168.817545]  0xffff... (ECC-garbled frame)
[  168.822212]  nf_nat_ipv4_fn+0x... [nf_nat]
[  168.825074]  nf_nat_ipv4_... [nf_nat]
[  168.829360]  nf_hook_slow+0x.../0x120
[  168.835221]  ip_output+0x.../0xe4
[  168.839012]  ip_forward_finish+0x.../0xa0
[  168.842280]  ip_forward+0x5e/0x620
[  168.846168]  ip_rcv_finish+0x8c/0xb0
[  168.849448]  ip_rcv+0x.../0x... 
[  168.851194]  __netif_receive_skb_one_core+0x.../0x50
[  168.850200]  netif_receive_skb+0x.../0x...
[  168.860803]  br_handle_frame_finish+0x158/0x1bc
[  168.864115]  br_handle_frame+0x.../0x5c8
[  168.868899]  __netif_receive_skb_core.constprop.0+0x.../0x... 
[  168.874091]  __netif_receive_skb_core+0x.../0x...
[  168.883126]  process_backlog+0xac/0x1c0
[  168.885747]  __napi_poll+0x34/0x174
[  168.891560]  net_rx_action+0x.../0x310
[  168.895090]  handle_softirqs+0x.../0x...
[  168.898843]  do_softirq+0x.../0x...
[  168.90585 ]  __do_softirq+0xc/0x20
[  168.906117]  call_on_irq_stack+0x30/0x60
[  168.909871]  do_softirq_on_irq_stack+0x18/0x20
[  168.913783]  irq_exit_rcu+0x8c/0xc0
[  168.917756]  el1_interrupt+0x34/0x60
[  168.924982]  cpuidle_enter_state+0x.../0x...
[  168.928946]  cpuidle_enter+0x34/0x38
[  168.9316349] do_idle+0x4/0x244
[  168.940171]  cpu_startup_entry+0x30/0x38
[  168.943884]  secondary_start_kernel+0x110/0x11c
[  168.947211]  __secondary_switched+0x6c/0x70
[  168.987640] Kernel panic - not syncing: Oops: Fatal exception in interrupt
[  168.9875] SMP: stopping secondary CPUs
[  169.224482] Rebooting in 30 seconds..
```

## Reading of the trace

- Fault address (`001b1d802000160`) is **garbage, not NULL**: it is below the
  kernel linear map and outside the user range (`address between user and
  kernel address ranges`). The registers carry the same kind of garbage
  (`x23: 001b1d802000160`, `x5: 2b"0...`, `x6: ...`). A load inside
  `nf_nat_setup_info` dereferenced a bad `struct nf_conntrack_tuple` /
  NAT-binding pointer.
- The fault happens in **softirq context** on CPU 3, in the forwarding path:
  a frame arrives on a bridged LAN port (`br_handle_frame → ip_rcv →
  ip_forward → nft_do_chain → nf_nat_ipv4_manip_pkt → nf_nat_setup_info`),
  i.e. a normal routed packet from a LAN client. Because it faults in
  interrupt context the oops is fatal.
- `swapper/3` was idle in `cpuidle_enter_state`; the network softirq ran on
  exit from idle. There is no task context to blame.
- Garbage pointer again points at **heap/slab corruption** rather than a logic
  bug in `nf_nat`: the NAT hook was processing a packet whose conntrack/NAT
  data had already been overwritten. Same family as the 2026-10-29
  `kmem_cache` panic and the 2026-12-10 SMD-IRQ `kmalloc` panic on this same
  unit.
- `nf_flow_offload`, `nf_flow_table`, `nf_nat`, `nf_tables` and `nf_conntrack`
  are all loaded and `firewall.@defaults[0].flow_offloading='1'` is set, so
  flow offloading is on the path. That is **correlation, not proof**: the
  offload path can also be another victim of corrupted conntrack/skb data.

## Context before the crash

- `25.12.6-r10` image, booted ~169 s before the crash. The dump shows normal
  boot, `rootfs_data` recovered cleanly, overlay mounted, then modules loaded:
  `wireguard`, `wcn36xx(O)`, `qcom_bam_dmux(O)`, the `q6*` audio stack,
  `nft_*`/`nf_*`, `sch_cake`/`sch_tbf`, `act_gact`, `cls_u32`, etc.
- Boot log shows the known `wcn36xx: ERPOP hal_add_ba_resp... err=5` warnings
  at ~2 s and ~7 s (same as other boots), no WARNING/Oops before the fault.
- The dump contains no userspace log, so the exact traffic at 168 s is not
  known. The unit had been rebooted earlier in the evening and was serving
  LAN clients (bridge + IPv4 forwarding) when it went down.
- No SQM/ifb configuration is indicated by the modules loaded (`sch_cake` is
  only the root qdisc), so this is not the `act_mirred`/ifb panic.
- The user had also just had the unit's LAN address reset by a `base-files`
  apk upgrade and restored it; that is a config change on the previous boot,
  not a kernel-side trigger.

## Reproduction attempts

None yet. This is the first occurrence and it has not been retried.

## Proven / not proven

- Proven: the panic is a fatal oops in softirq on the IPv4 forwarding path,
  inside `nf_nat_setup_info` called from `nft_do_chain`/`nf_nat_ipv4_manip_pkt`.
- Proven: the fault address and registers are garbage, not NULL; the pattern
  matches the heap/slab corruption family already recorded here.
- Proven: flow offloading is enabled on the unit (`flow_offloading=1`) and
  the `nf_flow_*` modules are loaded.
- Not proven: which driver corrupted the heap (same open suspects as before:
  `qcom_bam_dmux`, `wcn36xx`), or whether flow offloading is involved at all.
- Ruled out: ifb/mirred (not configured); a plain NULL deref; a bad kernel
  build (same r10 image ran for hours before and after).

## Next step

Keep `flow_offloading=0` for an A/B on the same unit while watching for the
next crash, and if it recurs boot with `slub_debug=FZPU` (or a KASAN test
image) so the allocator names the corruptor. Copy `console-ramoops-0` off the
unit before every reboot; pstore keeps only the latest dump.
