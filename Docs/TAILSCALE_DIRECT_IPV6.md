# Direct IPv6 between the dev host and a unit over Tailscale

Tailscale relays through DERP whenever it cannot find a direct path.  For the
remote bench unit the direct path is IPv6: the unit has a global IPv6 from its
carrier, the dev host does not get one automatically, and once the host has an
address inside the unit's /64 the two find each other in tens of milliseconds
instead of the 140–490 ms the Mumbai relay costs.

This page is the recipe and the two traps.  It covers **host ↔ unit**.  The
local board can also be a tailnet node — `94-tailscale-default` leaves
`tailscaled` off on a fresh install, but once it is enabled (or `enabled=1`
is restored from a config backup, which `tailscale-service-sync` applies at
boot) the same recipe gives a board ↔ board link.

## Why it relays by default

- The unit is behind carrier NAT64 for IPv4: no inbound IPv4 is possible, so
  the IPv4 path can only work through a relay.
- The unit does have a global IPv6 (`ip -6 addr show scope global`) and its
  firewall accepts the WireGuard port on both families.
- The dev host had no global IPv6 at all.

No path in either family, so DERP.  `tailscale netcheck` says it plainly:

```
* IPv6: no, but OS has support
```

## Why the host gets no IPv6 from the AP

The host joins the local unit's AP.  That router does serve a global /64 on
`br-lan` and answers router solicitations — its `Icmp6OutRouterAdvertisements`
counter rises — but the group-addressed frames never reach this client:

- `ip -s link show wld0` multicast RX stays flat while the router pings `ff02::1`
- a tcpdump on `wld0` sees zero frames
- `snooping=0`, `ap_isolate=0`, client power save off — none of the usual
  suspects

DHCPv4 still works because its replies are unicast.  So SLAAC never completes
and the host stays IPv4-only on that link.

## The fix: a static address in the router's /64

The prefix is the carrier-delegated /64 the router puts on `br-lan`.  Read it
from the router rather than typing it — it changes with the bearer (see the
trap below):

```sh
prefix=$(ssh root@192.168.9.1 \
    "ifstatus lan | jsonfilter -e '@[\"ipv6-prefix-assignment\"][0].address'")
# -> 2001:db8:xxxx:yyyy::   (the /64, with its trailing ::)

gw=$(ssh root@192.168.9.1 \
    "ifstatus lan | jsonfilter -e '@[\"ipv6-prefix-assignment\"][0][\"local-address\"].address'")
# -> 2001:db8:xxxx:yyyy::1
```

Then put `::100` in that /64 on the host's Wi-Fi interface (NetworkManager
profile `Home-Mifib-v12`, device `wld0`):

```sh
nmcli con mod Home-Mifib-v12 \
    ipv6.method manual \
    ipv6.addresses "${prefix}100/64" \
    ipv6.gateway "$gw"
nmcli con up Home-Mifib-v12
```

`nmcli con up` re-activates `wld0`; the AP re-associates in a few seconds.  If
the SSH session to the router runs over that same link it drops and comes back
with the new address.

Do not pick `::1` (the router) or an address a DHCPv6 client could be handed.

## Verify

```sh
tailscale netcheck            # must say: IPv6: yes, [addr]:port
tailscale ping mifib-v12-1    # must say: via [2400:...]:41641
tailscale status              # the peer must not show relay "bom"
```

A direct reply looks like:

```
pong from mifib-v12-1 (100.x.y.z) via [2400:9500:...]:41641 in 34ms
```

`via DERP(bom)` means the host has no usable IPv6 — go back to `netcheck`, and
if that says `IPv6: no`, the prefix has moved.

## The unit's firewall

Tailscale's own nftables table does not open the WireGuard port; the unit's
wan input has to accept it on both families.  Check:

```sh
nft list ruleset | grep 41641
# udp dport 41641 counter ... accept     (one rule per family)
```

On the remote unit both rules carried traffic (≈4k and ≈9k packets), so the
port is genuinely in use, not merely open.

## Trap: the prefix belongs to the current bearer

The /64 is handed out per bearer.  If the local unit re-attaches with a
different prefix, the host's static address lands in a /64 the carrier no
longer routes: `netcheck` drops to `IPv6: no, but OS has support` and Tailscale
silently falls back to DERP.  Nothing in `tailscale status` explains why — the
peer simply shows `relay "bom"` again.

Seen on 2026-12-08: `br-lan` moved to a new /64 while the host still held
`::100` in the old one, and both directions went back to `via DERP(bom)`.

Fix: re-run the two `ifstatus` queries and the `nmcli` block.  If the host
should not need a static address at all, the real fix is to make the AP deliver
IPv6 multicast so the RA arrives — that is an open bug on the local unit, not a
Tailscale problem.

## Trap: the data plane desyncs while the control plane looks healthy

`tailscaled` can keep its control-plane connection — `tailscale status` lists
every peer as Online, the netmap is current, `tailscale ping` answers — while
the data plane is gone: `tailscale0` has no `100.x/32` address and table 52
(the accepted subnet routes) is empty.  The interface still exists and is UP,
so nothing looks wrong until traffic is sent:

```
$ ip route get 192.168.8.1
192.168.8.1 via 100.72.206.49 dev wwan1      # the carrier, not the tunnel
$ ip -4 addr show tailscale0                 # only fe80::..., no 100.x
$ ip route show table 52                     # empty
```

Seen on 2026-12-09 on `hbl-mifib-v12`, right after the peer reconnected (its
discokey changed and `wgengine` reconfigured).  A peer's LAN became unreachable
with no error anywhere; the local host's own route sent the packet to the unit,
which then forwarded it to the carrier.

Fix: `/etc/init.d/tailscale restart`.  The address takes ~20–30 s to reappear,
so a check a few seconds after the restart is not evidence of failure.

`tailscale-guard` (in `msm89xx-scripts`, enabled by default) watches for exactly
this signature — tailscaled running, logged in, and either no `100.x` address
on `tailscale0` or an empty table 52 — restarts tailscaled, and waits up to 90 s
for recovery.  It leaves a deliberate logout alone (`tailscale status` fails
there) and rate-limits restarts to one per 300 s.  Verified by deleting the
address and flushing table 52 on the bench unit: recovery in 3 s.

## Scope

- Host ↔ unit is the documented case; the local board can also join the
  tailnet once `tailscaled` is enabled.
- The units' LANs are also reachable over the tunnel as subnet routes
  (`192.168.9.0/24`, `192.168.8.0/24`).  This page is about the transport, not
  the routes.
