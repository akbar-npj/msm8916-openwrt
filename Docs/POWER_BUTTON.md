# The power button

These boards in this project have a power button:

| Board | Power key | Reset button |
| :---- | :-------- | :----------- |
| `mifib-v12` | `pm8941_pwrkey` (PMIC PON) | GPIO 102, also the recovery key |
| `mf800b` | `pm8941_pwrkey` (PMIC PON) | GPIO 102, also the recovery key |
| `mf800b-lcd` | PMIC power key | GPIO 23, also the recovery key |
| `hmuf02v5`, `uf02`, `ufi001b`, `ufi003`, `uz801` | none | GPIO 37 / GPIO 23 — plain reset, no power key |

On the buttonless boards `pwrkey-monitor` is not started and the handler is
never invoked; nothing else changes.

---

## What each press does

| Press | Result |
| :---- | :----- |
| short press (released within 2 s) | toggles the LCD on boards with `backlight-lcd` (`mifid`, `mf800b-lcd`); no-op on the other power-key boards |
| **two** short presses within 800 ms | clean `sync; reboot`; the first short press toggles the LCD |
| hold ≥ 4 s | `poweroff`; the LED blinks 6× first when a usable LED exists, and `mf800b-lcd` skips the blink |
| hold 2–4 s | nothing |
| hold ≥ ~10–15 s | the PMIC hard-resets on its own; software cannot prevent it |

### Long press and VBUS

The handler has no VBUS special case. A long press always runs `/sbin/poweroff`; unplug USB first if the board must stay off.

---

## How it works

```
pm8941_pwrkey  (evdev, /dev/input/eventN)
        │
        │  /sbin/pwrkey-monitor   (procd, START=94)
        ▼
/etc/rc.button/power            ACTION=long SEEN=4 BUTTON=power
                                ACTION=released SEEN=<seconds> BUTTON=power
        │
        ├─ ACTION=long, or released with SEEN ≥ 4 → blink if LED exists + poweroff
        ├─ released with SEEN ≤ 2  → double-press window (800 ms) → reboot, else LCD toggle
        ├─ released with 2 < SEEN < 4 → nothing
        └─ otherwise → nothing
```

`pwrkey-monitor` exists because procd only dispatches `/etc/rc.button/*` for
**GPIO** keys reported by `kmod-gpio-button-hotplug`.  The PMIC power key is a
plain evdev device and never produces those uevents, so the monitor decodes it
and supplies the same `ACTION`/`SEEN`/`BUTTON` environment.

On press the monitor starts a timer for `LONG_HOLD` (read from the handler
script). If the key is still down when the timer fires, it invokes the handler
with `ACTION=long`; a release before the threshold invokes it with
`ACTION=released` and the measured duration. A release after a long action has
already fired does nothing.

Implementation notes (all learned the hard way):

* the key is **`0x74`** (`KEY_POWER` = 116) inside an `EV_KEY` record; do not
  trust the `capabilities/key` bitmap on this kernel.
* Linux 6.12 on arm64 uses a 24-byte `struct input_event` (16-byte timeval plus
  type, code and value). The reader takes 32-byte chunks and scans a sliding
  window, so the timestamp width does not affect the match.
* it waits up to 60 s for the `pm8941_pwrkey` input node before giving up.  A
  bare `exit 1` at start-up makes procd respawn it in a tight loop, because the
  driver can probe after the service starts.

---

## Tuning

Thresholds are constants at the top of
[`etc/rc.button/power`](../msm89xx/base-files/etc/rc.button/power); the monitor
reads `LONG_HOLD` from that file:

| Variable | Default | Meaning |
| :------- | :------ | :------ |
| `SHORT_MAX` | 2 | longest release still counted as "short" (seconds) |
| `LONG_HOLD` | 4 | hold that triggers poweroff (seconds); the monitor fires it while held |
| `DBL_WINDOW` | 800 | double-press window (milliseconds) |

Keep `LONG_HOLD` below ~10 s: past that the PMIC resets the board itself before
the timer fires.

The LED used for the goodbye blink is the first existing of `red:wan`,
`green:wan`, `red:bat`, `green:bat`, `green:wlan`. Boards with none of these,
including `mf800b-lcd`, skip the blink and run `poweroff` immediately.

---

## Troubleshooting

```sh
logread | grep -E "pwrkey-monitor|power-button"
cat /sys/class/input/input*/name          # expect pm8941_pwrkey
/etc/init.d/pwrkey-monitor running && echo ok
```

| Symptom | Cause |
| :------ | :---- |
| nothing happens on any press | `pwrkey-monitor` not running, or no `pm8941_pwrkey` node (board has no power key) |
| a 2 to 4 s hold does nothing | the release is above `SHORT_MAX` and below `LONG_HOLD` |
| board reboots ~10 s into a long press | PMIC hard reset, not the script |
| double press does not reboot | the two presses were more than 800 ms apart |