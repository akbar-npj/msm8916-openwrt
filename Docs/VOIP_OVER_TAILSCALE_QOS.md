# VoIP over a Tailscale tunnel: why DSCP is lost, and how to prioritise voice anyway

**Status:** mechanism confirmed and measured on hardware; the workaround is
**persisted** as the opt-in `voip-qos` service in `msm89xx-scripts` — see
[Keeping it applied](#11-keeping-it-applied).
**Applies to:** any board running `tailscaled` (userspace `wireguard-go`) that
carries a voice service — Asterisk/PJSIP, a softphone, anything RTP — reached
over the tailnet.

Related: [`TAILSCALE_DIRECT_IPV6.md`](TAILSCALE_DIRECT_IPV6.md) (getting a
direct path), [`UFI003_VOICE.md`](UFI003_VOICE.md) (the on-board Asterisk/IMS
stack).

---

## TL;DR

- DSCP lives in the **IP header**. A tunnel encrypts the whole inner packet and
  builds a **new outer header**. WireGuard sets the outer DSCP to **0** and
  never copies the inner value — deliberately, because copying it leaks traffic
  classification to anyone on the path.
- `tc`/cake attach to the physical interface (`wwan0`) and only ever see the
  **outer** header. By then the inner EF is ciphertext. `diffserv4` therefore
  cannot put voice in the Voice tin — verified: 1500 EF-marked packets in,
  **Voice tin 0 packets**.
- Kernel WireGuard (Linux ≥ 5.7) preserves `skb->hash`, which lets the outer
  qdisc distinguish *flows* — but **not** the DSCP. Tailscale here runs
  **userspace `wireguard-go`**, so not even that applies: the whole tunnel is a
  single UDP 5-tuple flow.
- **Workaround that works with Tailscale:** mark the **outer** packet after
  encapsulation, by size (voice packets are ~320 B on the wire, bulk is
  ~1560 B). Cake then sees EF and the Voice tin fills. Shipped as the opt-in
  `voip-qos` service — see [§11](#11-keeping-it-applied).
- **Idle calls need no shaping at all.** On a ~1.1–1.2 Mbit/s LTE uplink a
  G.711 stream measured **0 % loss, 4.8 ms jitter**. Shaping only matters when
  bulk traffic shares the link — and then the *carrier*, not the queue, is the
  usual bottleneck.
- **Kernel WireGuard would not fix this.** Tailscale has no kernel data plane on
  Linux (magicsock/DERP/tstun), and kernel WG preserves only the flow hash, not
  the DSCP — see [§5](#5-why-not-just-use-kernel-wireguard).

---

## 1. The two headers

DSCP is the top 6 bits of the IP header's Traffic Class / TOS byte. When a
packet enters a WireGuard tunnel, the entire inner packet — header included — is
encrypted into the payload of a fresh outer packet:

```
inner:  [IP  DSCP=EF ][UDP 160 B][RTP]                    <- your voice, plaintext
                     │  ChaCha20-Poly1305
outer:  [IPv6 DSCP=0 ][UDP 41641][WG counter][ciphertext]  <- what wwan0 / cake sees
```

`tc qdisc ... dev wwan0` runs on the outer packet. The inner header is not
visible and, because it is encrypted, cannot be reconstructed by the qdisc. That
is the whole reason `diffserv4`, `prio`, HTB + DSCP filters, and every other
DSCP-based classifier fail on tunnelled traffic.

## 2. Why WireGuard does not copy it

It is a deliberate anti-leak design, not an oversight. If the outer header
carried the inner DSCP, an observer on the path could tell *"this tunnel is
carrying VoIP"* or *"this is bulk"* from the outer header alone, defeating part
of the point of encrypting it.

The cake author (Toke Høiland-Jørgensen) wrote a BPF program to restore the mark
across encapsulation, and the README opens with a warning:

> **PRESERVING DSCP MARKS ACROSS ENCAPSULATION LEAKS DATA! DON'T DO THIS IF
> YOUR TUNNEL GOES ACROSS THE PUBLIC INTERNET!**

## 3. What kernel WireGuard does preserve — and why it still doesn't help

Since Linux 5.7, kernel WireGuard preserves **`skb->hash`** across encryption
(commit `c78a0b4a7883`, *"wireguard: queueing: preserve flow hash across packet
scrubbing"*). That lets the outer qdisc tell individual inner flows apart for
**per-flow queueing** — but it carries no DSCP. From the sch_cake thread
([dtaht/sch_cake#141](https://github.com/dtaht/sch_cake/issues/141)):

> The DSCP does not propagate **at all** unless you do the BPF stuff. The only
> thing the wg preserving of the hash does is that it makes the outer qdisc able
> to distinguish individual flows. It can't see anything *about* those flows,
> only that they are different. This is enough to get per-flow queueing and
> sparse flow optimisation, but **no tin selection**.

## 4. Tailscale specifically: userspace, and no DSCP knob

Tailscale does not use the kernel WireGuard module on Linux; it runs
`wireguard-go` inside `tailscaled`. Verified on a unit running 1.98.3-1
(OpenWrt):

| Check | Result |
| :--- | :--- |
| `ip link show type wireguard` | empty — no kernel `wg` interface |
| `/sys/module/wireguard/refcnt` | `0` — module loaded but unused |
| running processes | only `tailscaled` |
| `tailscaled --help`, `tailscale up --help`, `tailscale debug prefs` | **no DSCP / TOS / QoS option** |

Two consequences:

1. The `skb->hash` preservation above does not apply, so the outer qdisc sees
   the **whole tunnel as one UDP 5-tuple flow**. Voice and bulk compete 1:1.
2. There is no setting to turn DSCP passthrough on. You must mark the outer
   packet yourself.

## 5. Why not just use kernel WireGuard?

Short answer: Tailscale does not ship a kernel data plane on Linux, and even if
it did it would **not** restore DSCP — it would only restore per-flow fairness.

### Tailscale cannot use it

The OpenWrt build (1.98.3-1) exposes only `-tun`; there is no engine flag:

```
$ tailscaled --help | grep -iE "wg|engine|kernel"
  -tun string
        tunnel interface name; use "userspace-networking" ...
```

The Linux data plane is `wireguard-go` inside `tailscaled` by design
([tailscale#426](https://github.com/tailscale/tailscale/issues/426)):

> wireguard-go is used because the NAT traversal implementation requires changes
> in **where and how packets are sent** as it discovers direct paths or needs to
> go through relays. Implementing changes in kernel wireguard for N different
> operating systems wasn't feasible.

Three concrete blockers:

| Blocker | Why kernel WG cannot do it |
| :--- | :--- |
| **magicsock** (NAT traversal) | kernel WG has a fixed peer endpoint; Tailscale continuously re-targets the same peer between a direct path and a relay |
| **DERP** | the relay is a TCP/HTTPS protocol with its own framing; kernel WG has no notion of it |
| **tstun** | MagicDNS (`100.100.100.100` intercept), ACL enforcement, packet injection and conntrack all live in the userspace path ([tailscale#3264](https://github.com/tailscale/tailscale/issues/3264), "the harder part") |

Tailscale's own KB is explicit: *"On Linux, WireGuard is available as a kernel
module. Tailscale currently uses the userspace WireGuard implementation, which
has more overhead."*

An experimental forked kernel module exists
([tailscale#22267](https://github.com/tailscale/tailscale/pull/22267)), but it is
**open, unmerged, GPL-2.0 and explicitly experimental**, with "no packet filter
yet" as its biggest documented gap.

### Even kernel WG would not fix DSCP

| What | Kernel WG | Tailscale (userspace) |
| :--- | :---: | :---: |
| inner DSCP copied to the outer header | **no** | **no** |
| `skb->hash` (flow identity) preserved | **yes** (≥ 5.7) | **no** |
| outer qdisc can tell inner flows apart | yes | no — one 5-tuple |

So `diffserv4` would still see everything as Best Effort. Kernel WG preserves
the *flow hash*, not the DSCP; you would still need the `preserve-dscp` BPF hack
(and its data leak).

### What it *would* give

**Per-flow fairness.** With `skb->hash` preserved, cake/`fq_codel` on `wwan0`
would see the voice stream and the bulk transfer as two flows and give each a
fair share. Voice is a tiny flow, so it would get what it needs — the 15–34 %
loss we measured would largely disappear, *without any DSCP marking*. That is
the real attraction of kernel WG here: fairness between tunnel flows, not QoS
classification.

### Options

| Option | Gets you | Cost |
| :--- | :--- | :--- |
| **Tailscale + outer size marking** (this doc) | Voice tin filled, works today | heuristic, runtime-only, small DSCP leak |
| **Separate plain kernel WG tunnel for RTP** (over public IPv6) | per-flow fairness, and enables `preserve-dscp` | both ends need a reachable endpoint; units are behind CGNAT, so a VPS/relay or stable public IPv6 is required; loses DERP for that path |
| **Wait for `tswg` (#22267)** | kernel data plane inside Tailscale | unmerged, no packet filter, not in OpenWrt 1.98.x |
| **Replace Tailscale with plain WG** | kernel WG | CGNAT means no NAT traversal or DERP; needs a public relay |

## 6. What we measured

Test setup: two units joined by a direct-IPv6 Tailscale tunnel, remote running
Asterisk. Voice simulated with a Python UDP stream, **160-byte payload every
20 ms** (G.711 profile, ≈ 87 kbit/s with headers), `IP_TOS = 0xB8` (EF), sink on
the local unit. Bulk load = a 5–10 MB `dd` over SSH across the same tunnel.

| Condition | Voice loss | Jitter | Where the loss was |
| :--- | ---: | ---: | :--- |
| **Idle** (no bulk) | **0 %** (1342/1342) | **4.8 ms** | — |
| Bulk load, `fq_codel` (no shaping) | 34.4 % | 18.8 ms | carrier: qdisc dropped **0** |
| Bulk load, `cake 1100k` best-effort | 15.6 % | 8.5 ms | cake dropped 462, **all Best Effort** |
| Bulk load, `cake 1100k diffserv4` + size-marked EF | 24.5 %\* | 13.5 ms | Voice tin **0 drops**; loss downstream |

\* the last run happened while the uplink was collapsing (a 10 MB transfer that
had taken 72 s at 1166 kbit/s was crawling at ~434 kbit/s), so it is not a clean
comparison. It does show the classification working: **1697 packets in the
Voice tin, 0 dropped there.**

The decisive DSCP check: with `diffserv4` and *inner* EF marking, all 1842
packets landed in **Best Effort** and **Voice got 0**. With *outer* size marking,
Voice got 1697. Inner DSCP is invisible; outer DSCP is not.

## 7. The workaround: mark the outer packet

Set the DSCP on the outer WireGuard packet **after** encapsulation, on the
physical interface, so the qdisc can see it. Voice packets are small; bulk is
not:

| Packet | On the wire |
| :--- | ---: |
| G.711 RTP (160 B payload) | inner 220 B + WG ~40 B + outer IPv6/UDP 48 B ≈ **310 B** |
| Bulk TCP (1500 B MSS) | ≈ **1560 B** |

A `< 400` byte threshold cleanly separates them. On the unit that *sends* the
voice (the remote, for audio toward the local side):

```
tc qdisc replace dev wwan0 root cake bandwidth 1100kbit diffserv4

nft add table inet voipqos
nft "add chain inet voipqos post { type filter hook postrouting priority mangle; }"
nft add rule inet voipqos post oifname "wwan0" meta l4proto udp meta length lt 400 ip6 dscp set ef
nft add rule inet voipqos post oifname "wwan0" meta l4proto udp meta length lt 400 ip dscp set ef
```

Notes on the rule:

- `meta l4proto udp` keeps it to UDP, so small **TCP ACKs are not** swept into
  the Voice tin. It does also mark small DNS/NTP/QUIC and WireGuard
  handshakes — harmless, and DNS benefits.
- `ip6` and `ip` variants cover both outer families; the tunnel may fall back
  from IPv6 to IPv4 depending on the carrier.
- The qdisc must be `diffserv4` (or `diffserv8`); plain `cake ... besteffort`
  has only one tin and will ignore the mark.

### Verifying it

```
tc -s qdisc show dev wwan0
```

Look at the per-tin block. Before the rule, `Voice` has `pkts 0`; after it,
`Voice` counts the voice stream while `Best Effort` carries the bulk. If `Voice`
stays at 0, the mark is not reaching the qdisc (check the `oifname`, the
`meta length` threshold, and that the outer family matches the `ip6`/`ip` rule).

## 8. Caveats

- **It leaks the same information** the BPF tool does: the outer DSCP is visible
  on the path. For a personal link this is a minor concern; for a shared or
  hostile path, weigh it.
- **It is a heuristic.** Anything small and UDP gets EF. A video call with large
  RTP packets would not be classified as voice; adjust the threshold or classify
  by outer port instead.
- **The Voice tin has its own ceiling.** `diffserv4` sizes the Voice tin at
  ~25 % of the configured bandwidth. With `bandwidth 1100kbit` that is ~275
  kbit — plenty for one or two G.711 calls, not for a conference bridge.
- **It only helps while the carrier has headroom.** If the uplink itself is
  saturated, the carrier drops packets after they leave the qdisc and no
  prioritisation can save them. See [§10](#10-the-link-capacity-is-not-constant).

## 9. What did NOT work

- **`diffserv4` alone** (inner EF marking): Voice tin never fills. Inner DSCP is
  invisible.
- **`fq_codel`** (the stock default): worst result — 34 % loss. Its own drop
  counter was **0**, i.e. it never rate-limited, the carrier did. Unshaped
  upload into a 1.1 Mbit/s LTE bearer just overruns the base station.
- **`cake` at 700 kbit**: paced *below* the link but its CoDel target at that
  rate is only ~24 ms (≈ 1.4 packets), so it dropped ~5 % on its own and
  delivered only 599 kbit/s. Worse throughput, no better voice.
- **`cake` at 1100 kbit** (near the measured 1166 kbit/s capacity) is the best
  pacing point found, but it is still at the carrier's edge.

## 10. The link capacity is not constant

The remote unit's LTE uplink measured **1166 kbit/s** sustained on one 10 MB
transfer and **~434 kbit/s** minutes later, then dropped entirely. Any fixed
shaper is therefore a compromise: tune it for the good case and it is too high
when the carrier degrades; tune it for the bad case and bulk is crippled. For
voice, the practical rule is:

- **No concurrent bulk** → no shaping needed. Idle voice was perfect (0 % loss,
  4.8 ms jitter).
- **Bulk expected during calls** → `cake` at ~1100 kbit/s plus the outer size
  marking, and accept that a carrier collapse still wins.

## 11. Keeping it applied

The `tc` and `nft` commands above are now shipped as `voip-qos` in
`msm89xx-scripts`, **off by default** (it shapes the whole uplink, which is only
worth it when a call shares the link with bulk traffic):

```
uci set voip-qos.general.enabled=1
uci set voip-qos.general.bandwidth=1050     # ~90% of the measured uplink
uci commit voip-qos
/etc/init.d/voip-qos enable
/etc/init.d/voip-qos start
```

`voip-qos status` prints the resolved uplink, the live qdisc with its per-tin
counters, and the nft table; `voip-qos clear` removes both.

**The uplink is resolved, never hardcoded.** bam-dmux hands out its data
channels dynamically, so the bearer is `wwan0` on one boot and `wwan1` on the
next (and the two can swap after a modem restart). The first, manual version of
this experiment hardcoded `wwan0`; by the time it was revisited the default
route was `dev wwan1`, so the qdisc was pacing an idle interface while the real
uplink ran unshaped — silently, with no error. The script therefore takes the
device from `ip route get 1.1.1.1` on every apply, and a small watch loop
(`voip-qos watch`, 20 s) re-applies when the device changes or when the qdisc
disappears (ifdown, modem restart). The nft table is rebuilt only when the
device or the threshold changes, so the rules are not flushed every cycle.

Measured on the bench unit 2026-12-09 (bearer on `wwan1`, `cake 1050kbit
diffserv4`), 500 synthetic G.711 packets sent at 20 ms while a 64 KB upload ran
in a loop:

| Tin | Packets | Drops | Avg delay |
| :--- | ---: | ---: | ---: |
| Voice | 874 | **0** | 1.28 ms |
| Best Effort | 3836 | 71 (CoDel) | 11.3 ms |

Deleting the qdisc by hand and waiting one watch cycle restored it
(`fq_codel` → `cake 1050Kbit diffserv4` within 20 s), which is the behaviour a
modem restart needs.

**Choosing the rate.** Measure the uplink, then shape a little below it —
90–95 % is the usual range, because cake must be the queue that drops, not the
carrier. On this bearer six 64 KB uploads sustained ~1.15 Mbit/s, so the shipped
default is 1050 kbit/s. `diffserv4` gives the Voice tin 25 % of that (~262
kbit), enough for two or three G.711 calls; raise `bandwidth` if the link is
better, but remember [§10](#10-the-link-capacity-is-not-constant) — a rate tuned
for the good case is above the link when the carrier degrades.

**Do not run it next to SQM.** `clear` removes the root qdisc on the current
uplink; if another shaper owns that qdisc the two will fight. There is no SQM on
this image (it cannot be installed on 25.12.6 without iptables), so `voip-qos` is
the only owner.

## References

- [`dtaht/sch_cake#141`](https://github.com/dtaht/sch_cake/issues/141) — DSCP
  does not propagate; only `skb->hash` is preserved.
- Linux commit `c78a0b4a7883` — *wireguard: queueing: preserve flow hash across
  packet scrubbing* (v5.7).
- [`xdp-project/bpf-examples/preserve-dscp`](https://github.com/xdp-project/bpf-examples/tree/master/preserve-dscp)
  — the BPF approach (kernel WireGuard only) and its data-leak warning.
- Tailscale 1.98.3-1 on-unit `tailscaled --help`, `tailscale up --help`,
  `tailscale debug prefs` — no DSCP/QoS option.
