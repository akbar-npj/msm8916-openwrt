# WCN3620 AP mode drops group-addressed frames — LAN-to-LAN is broken

Status: **root cause confirmed and fixed 2026-12-08 on a mifib-v12 (WCN3620)**.
Two patches, built into `kmod-wcn36xx` and **hardware-validated** with an
old/new A/B on the live AP.

Related: [`WPA3_PMF_AND_AGGREGATION.md`](WPA3_PMF_AND_AGGREGATION.md) — same
function (`wcn36xx_set_key`) and the same "keep it in software" pattern for the
IGTK; [`WCN36XX_AP_STA_RE.md`](WCN36XX_AP_STA_RE.md) — driver/AP+STA companion.

## 1. Symptom

Two clients of the same AP cannot reach each other. A printer behind a
WT32-ETH01 Wi-Fi bridge gets a DHCP lease and answers the **router**, but no
phone or laptop can open `9100` on it. The router itself can reach the printer
only while its ARP entry is still cached; the moment that entry expires,
everything to the printer fails.

This is not printer-specific and not bridge-specific: any two wireless clients
on the AP are isolated the same way, because their ARP cannot be resolved.

## 2. Ruled out — it is not configuration

Every knob that could isolate clients was checked on the live AP:

| Knob | Value | Verdict |
|---|---|---|
| `hostapd` `ap_isolate` | `0` | not isolating |
| bridge port `isolated` | `0` | not isolating |
| bridge port `hairpin_mode` | `1` | reflective relay already on |
| `unicast_flood` / `broadcast_flood` | `1` / `1` | flooding on |
| `multicast_to_unicast` | `1` (also tried `0`) | no effect |
| `br_netfilter` | not loaded | bridged traffic bypasses iptables/nft |
| `ebtables` / nft L2 drops | none | — |
| `proxyarp` / `proxyarp_wifi` | tried `1` | no effect (reverted) |
| FDB | both stations learned on `phy0-ap0` | correct |

So the bridge is configured correctly and the frames are being lost below it.

## 3. Evidence

Reachability from three vantage points (printer at `192.168.9.100`, ESP32
station MAC `4c:c3:82:e8:72:84`):

| Path | ARP state | Result |
|---|---|---|
| router → printer | **cached** (`REACHABLE`/`STALE`) | 2/2, 73 ms, 5/5 earlier |
| router → printer | **fresh** (entry deleted) | `FAILED`, 0/3 |
| client `wlu1` → printer | fresh | 0/4, `No route to host` |
| client `wlu1` → printer | cached MAC | 0/5, entry goes to `PROBE` |

**The decisive measurement is a fresh-ARP ping, not a station counter.**
`iw dev <ap> station dump` counts only frames that carry a `sta` pointer, so
group-addressed traffic never moves `tx packets` — the counters stay flat even
when broadcast is working. An earlier version of this document used "counter
unchanged after a broadcast" as proof that nothing was transmitted; that
reading was wrong and is retracted.

The A/B that does decide it, run on `hbl-mifib-v12` (r10, firmware API
1.5.1.2) with the neighbour entry deleted before every attempt:

| Module | AP → client fresh ARP |
|---|---|
| unpatched (srcversion `BF10B61B…`) | `INCOMPLETE`, 0/3, three times |
| patches 471+472 (srcversion `CA334A7B…`) | `REACHABLE`, 3/3, three times |

Client → AP was tested the same way with the patched module, from the host's
second interface so a failure could not cut the SSH path:

| Direction | Result |
|---|---|
| client `wlu1` → AP, fresh ARP | 3/3, `REACHABLE` |

**Why DHCP still works:** `dnsmasq` sends the OFFER as L2 **unicast** to the MAC
it learned from the DISCOVER, so clients get leases even though broadcast is
broken. That asymmetry (lease yes, ping no) is the fingerprint of this bug.

## 4. Root cause

**In AP mode the firmware installs the BSS group key (`SET_BSSKEY`) but does not
encrypt/transmit group-addressed frames with it.** Broadcast and multicast are
therefore silently dropped on the AP→station path. Unicast (PTK) is unaffected.

ARP is broadcast, so ARP dies; with ARP dead, no client can resolve another
client's MAC and all LAN-to-LAN traffic fails. The router only ever worked
because its neighbor entry was cached.

This is the known Pronto/WCN3680 defect in
[msm8916-mainline/linux#459](https://github.com/msm8916-mainline/linux/issues/459).
The test board here reports `rf_id 0x3620` (WCN3620, same Pronto data path) and
firmware API 1.5.1.2, and reproduces it exactly.

## 5. The fix — two patches

Both live in `openwrt-overlay/package/kernel/mac80211/patches/ath/`:

**`471-wcn36xx-keep-ap-group-key-in-software.patch`** — two hunks.

`drivers/net/wireless/ath/wcn36xx/main.c` (`wcn36xx_set_key()`): return `1`
for an AP non-pairwise (group) key so mac80211 keeps the GTK in software
instead of pushing it to the firmware. `return 1` matches the existing
AES-CMAC/IGTK block a few lines above; mac80211 treats `1` and `-EOPNOTSUPP`
identically here (`net/mac80211/key.c`:
`if (ret != -ENOSPC && ret != -EOPNOTSUPP && ret != 1)`).

`drivers/net/wireless/ath/wcn36xx/txrx.c` (`wcn36xx_set_tx_data()`): if
mac80211 already encrypted the frame with a software key
(`!info->control.hw_key` and the Protected bit set), set `bd->dpu_ne = 1` so
the DPU does not encrypt it a second time.

**`472-wcn36xx-rx-decryption-flags-only-when-decrypted.patch`** — required by
471, not optional.

Once the GTK is software-only the firmware has no key and cannot decrypt
group-addressed frames coming **from** clients, but `wcn36xx_rx_skb()`
unconditionally set `RX_FLAG_IV_STRIPPED | RX_FLAG_MMIC_STRIPPED |
RX_FLAG_DECRYPTED` on every frame. mac80211 therefore skipped decryption and
forwarded ciphertext. The patch sets those flags only when the frame really
was decrypted by hardware: `!bd->dpu_ne`, not a management frame, and the
Protected bit set. It also stops management frames and unencrypted EAPOL from
being mislabelled as decrypted.

The patch is the pending upstream submission
[`ath-next v2 1/3`](https://patchwork.kernel.org/patch/15043934/) by
Vladimir Bely (not merged as of 2026-12-08).

`Docs/WiFi/wcn36xx-keep-ap-group-key-in-software.patch` is the original
standalone copy of 471; the overlay file is the canonical one.

## 6. Apply and build

The shipped driver is the **backports 6.18.55** build, not the in-kernel
6.12.112 one, so both patches belong to the mac80211 package (they are already
installed there on `fix/wcn36xx-ap-group-key`):

```sh
cd ~/Projects/msm8916-openwrt-clean
ls openwrt-overlay/package/kernel/mac80211/patches/ath/47[12]-*
./build.sh package mac80211
```

Then install the resulting `kmod-wcn36xx` and reload:

```sh
wifi down; rmmod wcn36xx; modprobe wcn36xx; wifi up
```

**Trap:** after `rmmod`/`modprobe` the phy index increments — the AP comes back
as `phy1-ap0`, then `phy2-ap0`, and so on. Discover it instead of hard-coding:

```sh
AP=$(iwinfo | awk '/ESSID/{print $1; exit}')
```

A reboot resets the numbering to `phy0`. Also note that
`apk add --force-overwrite` will *not* replace a same-version package whose
files were overwritten by hand; extract the `.apk` (`apk extract
--allow-untrusted --destination /tmp/kn <apk>`) and copy the `.ko`, or bump
`PKG_RELEASE`.

## 7. Verification

```sh
# 1. AP -> client broadcast (this is the whole bug)
AP=$(iwinfo | awk '/ESSID/{print $1; exit}')
ip neigh del <client-ip> dev br-lan
ping -c3 <client-ip>            # expect 3/3 and REACHABLE

# 2. client -> AP broadcast (validates the RX half, patch 472)
#    from the client:
ip neigh del <ap-ip> dev <client-if>
ping -I <client-if> -c3 <ap-ip> # expect 3/3

# 3. unicast unchanged
ping -c3 <client-ip>
```

Do **not** use `iw station dump` counters for group traffic — see §3.

Also confirm `dmesg` has no new decrypt errors. The usual
`hal_remove_stakey response failed err=5` on a station leaving, and occasional
`Spurious TX complete indication`, predate this patch.

## 8. Rollback

Remove 471 and 472, rebuild the kmod, reload. No runtime state is involved.

## 9. Open item — intra-BSS unicast

In one test `wlu1` could not reach the printer even with a cached MAC entry (the
neighbor moved to `PROBE`). That is *not* explained by the GTK bug alone and may
be a second firmware limitation on the RX intra-BSS path, or a power-save
artifact of that particular run. The printer was powered off at the end of this
session, so client ↔ client unicast has not been re-tested since the fix.
**Re-test client↔client with the printer on** before treating LAN-to-LAN as
closed. If it still fails, the next thing to look at is whether the firmware
delivers a frame received from one station and addressed to another up to
mac80211 at all.

## 10. Upstream status (checked 2026-12-08)

Backports 6.18.55 already contains the 2026 wcn36xx security and teardown
fixes; they are **not** missing from our tree (verified by reverse-applying
each patch to the build tree):

| Upstream commit | Subject | In 6.18.55 |
|---|---|---|
| `88a240d` | heap overflow from oversized HAL response | yes |
| `df2187a` | OOB read from firmware count in PRINT_REG_INFO | yes |
| `b5e6f21` | OOB read from short trigger-BA response | yes |
| `d9be5e7` | use-after-free in TX ack timer teardown | yes |

Pending on linux-wireless at the time of writing; **all five are now backported**
and apply cleanly on top of 471/472:

| Patch | Local | Why it matters |
|---|---|---|
| [15043934](https://patchwork.kernel.org/patch/15043934/) RX decryption flags | **472** | required by 471 |
| [14710918](https://patchwork.kernel.org/patch/14710918/) validate HAL message length in rx callback | **473** | firmware-controlled length read before the header check |
| [15040554](https://patchwork.kernel.org/patch/15040554/) fix reference leaks in platform_get_resources | **474** | probe error paths leak smem-state refs |
| [15040535](https://patchwork.kernel.org/patch/15040535/) drop SMEM refs on registration failure | **475** | same teardown, shared with remove |
| [15037964](https://patchwork.kernel.org/patch/15037964/) do not force `IRQF_TRIGGER_HIGH` | **476** | trigger type comes from DT (`GIC_SPI 145/146 LEVEL_HIGH`, so a no-op here) |
| [15037963](https://patchwork.kernel.org/patch/15037963/) stop waiting on a dead firmware during remove | **477** | avoids a 10 s stall per teardown command after a WCNSS crash |

475 and 477 needed local context: our thermal-mitigation patch (453) sits
between `wcn36xx_platform_get_resources()` and `wcn36xx_probe()`, and 475
rewrites the `wcn36xx_remove()` body that 477 anchors on. The rebased copies
in the overlay are the ones that apply.

Also adopted: [15043936](https://patchwork.kernel.org/patch/15043936/) MFP v2
**replaces** our original `451` in place — all four BIP ciphers
(AES-CMAC, BIP-CMAC-256, BIP-GMAC-128, BIP-GMAC-256) are advertised and handed
to mac80211 as software keys, and `SW_MGMT_TX` is set on every CCMP key rather
than only pairwise ones. See §11.

Still not taken:

- [14884444](https://patchwork.kernel.org/patch/14884444/) and
  [14900474](https://patchwork.kernel.org/patch/14900474/) add frequency
  validation on top of our `461` / `459`.
- `0bd50e3` (`chan_survey` in the main allocation) is cosmetic.
- [15043935](https://patchwork.kernel.org/patch/15043935/) is WoWLAN-only; our
  boards never suspend.

## 11. MFP / WPA3 (patch 451, upstream v2)

`451` used to advertise only AES-CMAC and return `1` from `wcn36xx_set_key()`
before taking `conf_mutex`. It now follows upstream `ath-next v2 3/3`:

- the four BIP ciphers are handled by a `switch` case that returns
  `-EOPNOTSUPP` (mac80211 treats `-EOPNOTSUPP` and `1` identically: keep the
  key in software) and drops the error log;
- `IEEE80211_KEY_FLAG_SW_MGMT_TX` is set on **every** CCMP key, not only
  pairwise ones, so unicast *and* group robust management frames are
  CCMP-protected in software — `wcn36xx_set_tx_mgmt()` always sets
  `dpu_ne = 1`, so the firmware would otherwise send them in the clear;
- `wcn36xx_init_ieee80211()` advertises the four BIP suites plus
  `IEEE80211_HW_MFP_CAPABLE`.

Data frames still use the hardware DPU. `WCN36XX_TXBD_SSN_FILL_DPU_NON_QOS`
does not invalidate CCMP or BIP MICs: the 802.11 sequence number is masked out
of the CCMP AAD and excluded from the BIP AAD.

Without this, cfg80211 rejects the IGTK with `-EINVAL`, so WPA3-SAE, OWE and
WPA2-PSK-SHA256 with MFPR cannot associate at all.

### 11.1 Hardware result (2026-12-08)

Tested on `hbl-mifib-v12` (WCN3620, r10 + the rebuilt `wcn36xx.ko`), with a
USB `rtl8xxxu` dongle as the client:

| Step | Result |
|---|---|
| AP `encryption=sae`, `ieee80211w=2`, `sae_require_mfp=1` | hostapd starts, BSS beacons |
| Client scan | `MFP-Test` shows `WPA3`, RSN flags `pair_ccmp group_ccmp sae` |
| Association + 4-way handshake | `WPA: pairwise key handshake completed (RSN)`, `EAPOL-4WAY-HS-COMPLETED` |
| IGTK install | accepted — no `-EINVAL`, no `IGTK` error in dmesg |
| `iw dev <ap> station dump` | `authorized: yes`, `authenticated: yes`, **`MFP: yes`** |
| Client `iw dev wlu1 station dump` | `authorized: yes`, **`MFP: yes`** |
| Data path | `ping -I <client-ip> 192.168.9.1` — 4/4, 1.6 ms |
| Protected deauth (client disconnect) | accepted by the AP, no "unprotected" complaint |

Notes from the run:

- Two APs on one radio is the maximum (`#{ AP } <= 2` from patch 452), which is
  what makes a side-by-side WPA2 + WPA3 test possible without touching the
  production SSID.
- `wpad-basic-wolfssl` does support SAE and 802.11w here: `hostapd` 2.12 no
  longer has a `CONFIG_IEEE80211W` compile guard (the symbol appears nowhere in
  the source), so the commented-out `#CONFIG_IEEE80211W=y` in the OpenWrt
  config fragment is inert.
- `wcn36xx: ERROR hal_remove_stakey response failed err=5` is logged on station
  teardown. It is pre-existing (it also appears on the WPA2 SSID during
  reconnect churn) and does not affect the handshake.
- **Do not add a monitor interface to this radio.** `iw phy … interface add
  mon0 type monitor` wedges the driver: beacons keep going out but no
  authentication is ever answered, and only a reboot recovers it.

### 11.2 What WPA3 costs — PMF vs aggregation

Making WPA3 *work* is not the same as making it *fast*. PMF and A-MPDU
aggregation are mutually exclusive in this firmware, and WPA3 cannot run
without PMF, so enabling WPA3 always pays the cost:

| AP config | downlink | uplink | A-MPDU | AP TX rate |
|---|---|---|---|---|
| `sae-mixed`, `ieee80211w=1` (PMF) | 8–13 Mbit/s | 14.9 | none | MCS 0–1 |
| `psk2`, `ieee80211w=0` | 39.7 Mbit/s | 34.3 | `TX=1 RX=1` | MCS 6–7 |

Chain: PMF forces `IEEE80211_KEY_FLAG_SW_MGMT_TX`, because the firmware has no
management-frame encryption path; mac80211 then builds the ADDBA Request
already encrypted, and the firmware never puts an AP Action frame to a keyed
peer on air. No Block Ack ⇒ no A-MPDU *and* no rate ramp (the firmware's own
RA has no per-frame feedback), hence the ~4× loss rather than a few percent.

This is a firmware limitation, not a driver bug: eight descriptor/channel
variants, including a full peer-DPU path behind a module parameter, all
produce zero Action frames. The firmware is PIL-signed, so it cannot be
patched like the modem. The shipped mitigation is `ra_start_rate=135` (MCS 7
start), worth ~40 % under PMF and neutral under WPA2, plus defaulting to
`psk2` with a LuCI warning when WPA3 is selected.

Full analysis, dead ends and the exact A/B numbers:
[`WPA3_PMF_AND_AGGREGATION.md`](WPA3_PMF_AND_AGGREGATION.md).

## 12. References

- msm8916-mainline/linux issue #459 — *wcn36xx: WCN3680 in AP mode: WPA2
  broadcast not delivered with the group key in firmware*
- `openwrt-overlay/package/kernel/mac80211/patches/ath/` — wcn36xx patches
  450–477
- `build_dir/.../backports-6.18.55/drivers/net/wireless/ath/wcn36xx/{main.c,txrx.c}`
- `build_dir/.../backports-6.18.55/net/mac80211/key.c` — `set_key` return-value
  handling
