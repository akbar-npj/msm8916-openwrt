# WCN3620 powersave candidate fix

## Evidence

Two reports on WCN3620 hardware point at a firmware power or park state:

- #200 (JZ02, WCN3620, `CNSS-PR-1-4-2-c4-00084`): AP beacons were emitted only as a side effect of BSS reconfiguration, and RX degraded between those wakeups. A userspace `hostapd update_beacon` loop kept the radio awake.
- #122 (UFI003, WCN3620): AP downlink stalled after cold boot until a scan or IDLE transition re-armed the radio.

Both reports fit a radio that parks until host-driven SMD activity wakes it. The WCN3610 upstream series reported the same family of long hangs with station powersave enabled and omitted `STA_POWERSAVE` / `IEEE80211_HW_SUPPORTS_PS` for that chip. This change applies the same per-chip guard for WCN3620.

This is a candidate fix. Hardware validation is still pending.

## Behaviour

- Default (`wcn3620_disable_ps=1`): for `RF_IRIS_WCN3620` (`rf_id 0x3620`) only, the driver clears `IEEE80211_HW_SUPPORTS_PS` and does not advertise `STA_POWERSAVE` in the firmware feature exchange.
- `wcn3620_disable_ps=0`: restores the previous WCN3620 powersave behaviour for A/B testing.
- Other chips (including WCN3660 and WCN3680) are unchanged.
- The parameter is read during probe/start. Changing it requires a driver reload or reboot because the mac80211 powersave capability is fixed during probe.

At probe, dmesg records which arm ran:

```text
wcn36xx: rf_id 0x3620: WCN3620 powersave disabled
```

or

```text
wcn36xx: rf_id 0x3620: WCN3620 powersave enabled
```

## A/B test

Control arm (old behaviour):

```sh
wifi down
echo 0 > /sys/module/wcn36xx/parameters/wcn3620_disable_ps
rmmod wcn36xx
wifi up
dmesg | grep 'WCN3620 powersave'
```

Candidate arm (default):

```sh
wifi down
echo 1 > /sys/module/wcn36xx/parameters/wcn3620_disable_ps
rmmod wcn36xx
wifi up
dmesg | grep 'WCN3620 powersave'
```

To make the control arm persistent across reboot:

```sh
sed -i 's/^wcn36xx$/wcn36xx wcn3620_disable_ps=0/' /etc/modules.d/wcn36xx
reboot
```

Remove the module option to return to the default candidate.
