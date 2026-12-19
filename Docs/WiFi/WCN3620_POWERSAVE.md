# WCN3620 powersave candidate fix

## Evidence

Two reports on WCN3620 hardware point at a firmware power or park state:

- #200 (JZ02, WCN3620, `CNSS-PR-1-4-2-c4-00084`): the latest capture says `bss_load_update_period=0` produced about 2450 beacons in 282 s with no BSS reconfiguration. Some boots park; others self-sustain.
- #122 (UFI003 and others): reports also fit a radio that parks until host-driven SMD activity wakes it.
- Upstream WCN3610 support omitted `STA_POWERSAVE` for that chip because of BMPS/long-hang reports. The 2015 WCN3620 patch cleared `SUPPORTS_PS` for the same family of powersave instability.

This change applies the per-chip WCN3620 guard. It is a candidate fix, not a proven root cause. Hardware validation is still pending.

## Behaviour

- Default (`wcn3620_disable_ps=1`): for `RF_IRIS_WCN3620` (`rf_id 0x3620`) only, the driver clears `IEEE80211_HW_SUPPORTS_PS` and does not advertise `STA_POWERSAVE` in the firmware feature exchange.
- `wcn3620_disable_ps=0`: restores the previous WCN3620 powersave behaviour for A/B testing.
- Other chips (including WCN3660 and WCN3680) are unchanged.
- The parameter is applied at module load/probe. Changing it requires a driver reload or reboot because the mac80211 powersave capability is fixed at probe.

At probe, dmesg records which arm ran:

```text
wcn36xx: rf_id 0x3620: WCN3620 powersave disabled
```

or

```text
wcn36xx: rf_id 0x3620: WCN3620 powersave enabled
```

## A/B test

Persistent control arm (`wcn3620_disable_ps=0`):

```sh
sed -i 's/^wcn36xx$/wcn36xx wcn3620_disable_ps=0/' /etc/modules.d/wcn36xx
reboot
dmesg | grep 'WCN3620 powersave'
```

Persistent candidate arm (default):

```sh
sed -i 's/^wcn36xx wcn3620_disable_ps=0$/wcn36xx/' /etc/modules.d/wcn36xx
reboot
dmesg | grep 'WCN3620 powersave'
```

One-shot control arm without editing module options:

```sh
wifi down
rmmod wcn36xx
modprobe wcn36xx wcn3620_disable_ps=0
wifi up
dmesg | grep 'WCN3620 powersave'
```

One-shot candidate arm:

```sh
wifi down
rmmod wcn36xx
modprobe wcn36xx wcn3620_disable_ps=1
wifi up
dmesg | grep 'WCN3620 powersave'
```
