# WCN3620 2.4 GHz HT40 fallback collapses client throughput

## Symptom

On an HM-MIFIB-V12 (`mifib-v12`) AP with a legacy configuration:

```
wireless.radio0.band='2g'
wireless.radio0.channel='auto'
wireless.radio0.htmode='HT40'
```

the AP comes up on channel 1 at 20 MHz, but connected clients can still
negotiate/report 40 MHz rates.  Measured 2027-01-01 on `mifib-v12` with the
spare RTL8188FTV (`wlu1u1u2`) client, 5 s `curl` download from the AP's
`uhttpd`:

| AP config | AP `iw dev` | AP station dump | Client link | TCP downlink |
| :--- | :--- | :--- | :--- | :--- |
| `channel=auto htmode=HT40` (old config) | ch1, width **20 MHz** | `tx bitrate: 13.5 MBit/s MCS 0 40MHz` | `rx 6.5 MBit/s MCS 0`, `tx 6.0 MBit/s 40MHz` | **~0.3–0.4 MB/s** |
| `channel=auto htmode=HT20` | ch1, width 20 MHz | `tx bitrate: 72.2 MBit/s MCS 7 short GI` | `rx 39.0 MBit/s MCS 4` | **~2.5–3.5 MB/s** |

No `Spurious TX complete indication` warnings appeared in either short run;
the HT40 case was simply pinned at MCS0.

`logread` on the HT40 boot shows why the AP is 20 MHz:

```
hostapd: phy0-ap0: ACS-COMPLETED freq=2412 channel=1
hostapd: phy0-ap0: interface state ACS->HT_SCAN
hostapd: 20/40 MHz operation not permitted on channel pri=1 sec=5 based on overlapping BSSes
hostapd: Fallback to 20 MHz
hostapd: phy0-ap0: interface state HT_SCAN->ENABLED
```

## Driver-workaround test result

The issue is **not** fixed by the WCN3620 TX pacing / A-MSDU patch
(`480-wcn36xx-wcn3620-tx-pacing.patch`) or by `tx_gap_us=1500`:

| Test on HT40 boot | TCP downlink |
| :--- | :--- |
| stock module / `tx_pace_us=0`, `tx_gap_us=0` | ~0.3–0.4 MB/s |
| `tx_pace_us=-1 tx_amsdu=0` (pacing only) | ~0.25–0.35 MB/s |
| `tx_gap_us=1500` (busy-wait diagnostic) | ~0.39 MB/s |
| `tx_pace_us=-1 tx_amsdu=1 tx_amsdu_max=2300` + client MTU 1100 | ~0.25–0.37 MB/s |

On HT20 the same mifib-v12 unit is healthy (cold boot, 70 s idle, and 2 min
continuous downloads all stayed at 1.2–3.5 MB/s with MCS7 and no driver
warnings).  The pacing workaround still works as designed there: with
`tx_amsdu=0`, throughput scaled down from ~2.7 MB/s (`tx_pace_us=0`) to
~1.9 MB/s (800 us), ~1.2 MB/s (1500 us), and ~0.96 MB/s (2000 us).

## Fix

OpenWrt's `wifi config` generator already uses HT20 for 2 GHz bands, but
existing units carry older `/etc/config/wireless` across sysupgrade.  The
boot migration `93-wifi-2g-ht20` rewrites any 2 GHz radio whose `htmode` is
one of `HT40`, `HT40+`, `HT40-`, `VHT40`, `HE40`, or `EHT40` to `HT20` once.
Explicit `HT20` and non-HT modes are unchanged.
