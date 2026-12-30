# Modem Bearer Watchdog & Mobility Profile

The `modem-bearer-watchdog` daemon keeps the LTE data bearer healthy on these
MSM8916 dongles. It passively watches the data interface's RX counters, uses
active probes to confirm a genuine user-plane stall (eNodeB DRB de-scheduling /
RF freeze) before acting, re-drives a stuck bearer, recovers a "zombie"
bearer/ModemManager, and uses an async modem subsystem restart (SSR) as the
last rung without a cold reboot. It also probes IPv4 and IPv6 separately: a
confirmed carrier IPv4 black-hole (IPv6 alive, native IPv4 dead) is held off
the ordinary stall ladder and recovered with a bounded async SSR when no
CLAT/NAT64 path is available.

On top of that, it has a **mobility profile**: it automatically switches to a
handover-safe stall configuration while the device is moving, and back to the
stationary configuration when it stops. This document explains how that works
and how to tune it.

> Board status: the mobility profile was validated on **HMU05** over a ~20-minute
> city drive (zero spurious stalls). The other boards use the same code but
> have not been drive-tested — see the call for per-board maintainers.
> The voice-only SIM hold and route handling were validated on **UFI003 with a voice-only SIM**; other boards have not been voice-hold tested.

---

## 1. How the mobility profile works

The watchdog resolves an **effective profile** every loop, in this precedence:

| Precedence | Condition | Profile | Stall / check |
| :--- | :--- | :--- | :--- |
| 1 | `mobile_optimized = 1` | **mobile-forced** | 30 s / 5 s (always) |
| 2 | `auto_mobile = 1` **and moving** | **mobile-detected** | 30 s / 5 s |
| 3 | `auto_mobile = 1` **and stationary** | **stationary-detected** | your configured values (60 s / 10 s) |
| 4 | both off | **config** | your configured values |

### `auto_mobile` (default **on**)

When enabled, the watchdog **boots in the stationary profile** and watches the
serving cell. On a genuine *forward* cell change it switches to the mobile
profile (30/5) and starts a grace timer. While you keep moving, each new cell
refreshes the timer, so it stays in the mobile profile for the whole journey.
When the cell stops changing for `mobile_grace_secs` (180 s) it reverts to
stationary.

**Why a "forward" change, not any change:** a device parked on a cell boundary
bounces between exactly two cells. That ping-pong must **not** toggle the mobile
profile, so a return to the previous cell is ignored — only a *third*, genuinely
different cell counts as forward movement. The very first cell transition after
startup is also suppressed, so re-acquiring the network at boot never trips it.

**How the cell is read (important):** the serving cell is read over
**ModemManager's D-Bus** via `mmcli --location-get` (MCC+MNC : area : cell-id).
This reuses ModemManager's own QMI client, so it never opens a second QMI
session. A `qmicli` poll loop, by contrast, previously **exhausted QMI
ClientIds** and wedged the modem (`ClientIdsExhausted`) — do not poll the modem
with `qmicli` from your own scripts while this is running.

### `mobile_optimized` (default **off**)

Manual force mode: always use the 30/5 profile regardless of movement. Use this
if you know the device will always be in a vehicle and don't want the
auto-detection. It is hidden in the LuCI UI unless `auto_mobile` is off.

---

## 2. Configuration

All options live in `/etc/config/modem-watchdog` (section `general`):

| Option | Default | Meaning |
| :--- | :--- | :--- |
| `enabled` | `1` | Master on/off for the watchdog. |
| `stall_timeout` | `60` | Seconds the bearer may be quiet before a stall is declared (stationary profile). |
| `check_interval` | `10` | How often RX counters are sampled (stationary profile). |
| `cooldown_seconds` | `60` | Minimum gap between recovery attempts. |
| `mobile_optimized` | `0` | Force the 30/5 profile always (manual mode). |
| `auto_mobile` | `1` | Automatic movement detection (the mobility profile). |
| `mobile_grace_secs` | `180` | How long to stay in the mobile profile after the last forward cell change. |
| `cell_poll_secs` | `15` | How often the serving cell is sampled for movement (throttled). |

A profile change resets the stall counter, so switching between profiles never
carries a half-accumulated count across the different thresholds.

Section `recovery` (read on every check, no restart needed):

| Option | Default | Meaning |
| :--- | :--- | :--- |
| `ssr_enabled` | `1` | Allow the last-resort modem subsystem restart. |
| `clat_fallback` | `0` | Opt-in 464XLAT/CLAT fallback when the carrier black-holes native IPv4 while IPv6 works (requires carrier NAT64/DNS64). |
| `clat_prefix` | `""` | Optional explicit NAT64 prefix (e.g. `64:ff9b::/96`) when the carrier runs NAT64 without DNS64. |
| `carrier_v4_recover_secs` | `120` | Confirmed native IPv4 outage (IPv6 alive, no working CLAT) to tolerate before a bounded async SSR; `0` disables the IPv4 recovery path. |
| `bearer_down_recover_secs` | `30` | Re-drive a netifd interface still down this long after a rebuild. |
| `zombie_nudge_secs` | `60` | Seconds without a modem object before the `online` nudge (0 = off). |
| `voice_alive` | `0` | Opt-in voice-aware hold. When enabled, skip the ladder for a missing downlink while a call is in progress, or, for a voice-only SIM, while the modem is alive for voice (IMS registered, or registered with live serving-cell measurements). |
| `data_plan` | `1` | `1`: data SIM (default; no SIM-plan inference); `0`: voice-only SIM; `auto`: opt-in inference from downlink history for the current SIM (by ICCID), used only when `voice_alive=1`. |
| `voice_hold_secs` | `300` | How long an enabled hold lasts before it is rechecked; any downlink packet ends it. |
| `drop_default_route` | `0` | Opt-in route removal while an enabled voice-only hold is active. When set to `1`, remove the modem's default routes (restored when the hold ends) so traffic does not fall back to the empty bearer while another uplink reconnects. It only removes them when another uplink has a default route or had one in the last 5 minutes; with the modem as the only uplink, the route stays. On UFI003 (2026-11-03) such fallbacks during calls came with `a2_power.c:1216` modem fatals. |

Voice-aware handling is **opt-in** and disabled by the shipped defaults. With `voice_alive=0`, the watchdog does not perform call checks or SIM-plan inference for a voice hold, and it does not remove default routes. To enable voice-only SIM handling (validated on UFI003 with a voice-only SIM), configure:

```sh
uci set modem-watchdog.recovery.voice_alive='1'
uci set modem-watchdog.recovery.data_plan='0'
uci set modem-watchdog.recovery.drop_default_route='1'
uci commit modem-watchdog
/etc/init.d/modem-bearer-watchdog restart
```

Set `data_plan='auto'` only when you explicitly want SIM-plan inference from downlink history. A data SIM remains classified as a data SIM with the default `data_plan='1'`.

Most recovery controls are on the LuCI Modem Watchdog page; `carrier_v4_recover_secs` is currently UCI-only (listed by `modem-bearer-watchdog --help`). Saving the LuCI form requests a watchdog restart so changed settings take effect.

### Carrier IPv4 black-hole recovery

Some carriers can settle into a dual-stack bearer with a valid IPv4 address and
route but a black-holed native IPv4 path (IPv4 TX increases, RX stays zero)
while IPv6 and DNS still work. The watchdog probes the two families separately
on the normal loop (pinned to the modem data interface, so a second uplink
cannot answer for it), even when aggregate RX keeps advancing via IPv6.
Each probe tries the bearer's own resolver **and** public anycast anchors by
ICMP; a resolver that filters ICMP (as Airtel's IPv4 resolver does) no longer
looks like an outage. If every ICMP probe fails on an ICMP-filtering network,
the probe falls back to a family-specific DNS query (skipped while CLAT owns
the IPv4 default or another uplink is present).

- On confirmation it sets `CARRIER_V4_DOWN` and does **not** run the ordinary
  stall ladder (which would churn a healthy IPv6 bearer).
- If `clat_fallback=1` and the carrier's NAT64/DNS64 comes up, CLAT carries
  IPv4 over IPv6 and the modem is left alone.
- Otherwise, after `carrier_v4_recover_secs` (default **120 s**) of confirmed
  outage, it calls the existing async `modem_restart` (`msm_subsys/modem`),
  bounded to at most **2 attempts per outage** with a **300 s cooldown**.
  Logs: `CARRIER IPv4 DOWN`, the bounded SSR attempt/result, and
  `CARRIER IPv4 RECOVERED`.
- State resets when native IPv4 answers again or the bearer goes down.
  `ssr_enabled=0` (or a missing restart lever) logs once and holds instead of
  restarting.

This was added for the EMM detach/registration case where a simple netifd
down/up kept the same dead IPv4 gateway but an async modem SSR restored IPv4
in about 12 s. It uses the same restart lever and lock-free async path as the
ordinary stall ladder's Stage 3, with its own attempt bound and logging so it
cannot churn.

### Examples

```bash
# Automatic (default): boot stationary, go mobile while driving, revert when parked
uci set modem-watchdog.general.auto_mobile='1'
uci commit modem-watchdog
/etc/init.d/modem-bearer-watchdog restart

# Manual force: always 30/5 (e.g. a car router that never sits still)
uci set modem-watchdog.general.auto_mobile='0'
uci set modem-watchdog.general.mobile_optimized='1'
uci commit modem-watchdog
/etc/init.d/modem-bearer-watchdog restart

# Tune the grace window / poll rate
uci set modem-watchdog.general.mobile_grace_secs='120'
uci set modem-watchdog.general.cell_poll_secs='10'
uci commit modem-watchdog
/etc/init.d/modem-bearer-watchdog restart

# Change the confirmed native-IPv4-outage threshold before bounded SSR
# (default 120 s; 0 disables the IPv4 recovery path)
uci set modem-watchdog.recovery.carrier_v4_recover_secs='120'
uci commit modem-watchdog
/etc/init.d/modem-bearer-watchdog restart
```

---

## 3. Web UI (LuCI)

`luci-app-modem-watchdog` is part of the shared rootfs package union and
shows **Services → Modem Watchdog** on every board. It adds:

- a daemon status banner,
- enable/disable,
- the `auto_mobile` toggle + `mobile_grace_secs` / `cell_poll_secs` tuning,
- the manual `mobile_optimized` flag,
- `stall_timeout` / `check_interval`, keepalive, and recovery-escalation
  settings, including the voice liveness hold (`voice_alive`, `data_plan`,
  `voice_hold_secs`, `drop_default_route`).

Save & Apply restarts the daemon (the ACL grants exec on
`/etc/init.d/modem-bearer-watchdog`, which the status banner also needs).

---

## 4. Recovery ladder (context)

The mobility profile only changes *how patient* the watchdog is before it acts.
The actual recovery it triggers is unchanged:

1. **Stall detected** → verify with a retrying DNS probe (the first uplink
   packet after RRC-idle is routinely dropped, so a single probe would be a
   false stall).
2. **Bearer down & stuck** → re-arm the interface (`ifup modem`).  The
   stuck test is `autostart=true` (a down interface that is *supposed* to be
   up) **or** a recorded `MM_CONNECT_FAILED` or
   `MM_FAILED_SETTING_PREFERRED_MODE` error — a proto failure is never an
   intentional `ifdown` (a clean ifdown leaves `errors` empty), and netifd
   leaves autostart false in that state. The preferred-mode error was observed
   after a UFI003 modem fatal when netifd retried while the modem object was
   disabled; the first re-drive recovered it. Live case 2026-10-25: the
   first LTE attach after a cold boot timed out (`Network timeout`), the
   interface went down with `autostart=false` while the modem itself
   re-registered and attached seconds later — the autostart-only gate then
   skipped it on every check and the bearer stayed down for over an hour with
   no default route.  The re-drive itself is `ubus call network.interface.modem
   up` + `notify_proto {action:5, available:true}`, cooldown-bounded at 60 s.
3. **Zombie modem** (no ModemManager object after a fatal) → a bounded
   `qmicli --dms-set-operating-mode=online` nudge.
4. **Last resort** → modem subsystem restart via the async `msm_subsys` node
   (Android-equivalent `subsystem_restart`), never the blocking remoteproc
   stop/start.

The 30/5 mobile profile simply means steps 1–2 fire faster during the brief RX
gaps that accompany a handover, so a user sees far less "no internet" time
while driving.
