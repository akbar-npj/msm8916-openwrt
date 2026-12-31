# The power button

These boards in this project have a power button:

| Board | Power key | Reset button |
| :---- | :-------- | :----------- |
| `mifib-v12` | `pm8941_pwrkey` (PMIC PON) | GPIO 102; held at power-on enters Qualcomm 9008 EDL |
| `mf800b` | `pm8941_pwrkey` (PMIC PON) | GPIO 102; held at power-on enters Qualcomm 9008 EDL |
| `mf800b-lcd` | PMIC power key | GPIO 23; held at power-on enters Qualcomm 9008 EDL |
| `jz02` | `pm8941_pwrkey` (PMIC PON) | none software-visible (failsafe unavailable) |
| `mf601stc-v02` | `pm8941_pwrkey` (PMIC PON) | GPIO 34; held at power-on (USB connect) enters Qualcomm 9008 EDL |
| `hmuf02v5`, `ufi001b`, `ufi003`, `jz0145`, `uf02`, `uz801`, `uf896` | none | reset GPIO; held at power-on enters Qualcomm 9008 EDL (GPIO37 strap or lk2nd runtime key; see `Docs/RECOVERY/README.md`) |

On the buttonless boards `pwrkey-monitor` is not started and the handler is
never invoked; nothing else changes.

---

## What each press does

| Press | Result |
| :---- | :----- |
| short press (released in under 2 s) | toggles the LCD on boards with `backlight-lcd` (`mifid`, `mf800b-lcd`, `mf601stc-v02`); while the SMS/missed-call reader is open it advances one page instead; no-op on the other power-key boards |
| **two** short presses within 400 ms | clean `sync; reboot` on non-LCD boards and on LCD boards only when `lcd-control.general.double_press_reboot=1`; disabled by default on LCD boards so it cannot interfere with reader paging |
| hold ~3 s (`SEEN=3`, about 2.5–3.4 s on MF601) | on LCD boards with `lcd-reader` installed (`mf601stc-v02`, `mifid`), opens the SMS / missed-call reader, or closes it when already open; a busy reader consumes short presses for paging |
| hold ≥ 4 s | `mf800b-lcd`: `poweroff` at the threshold, skipping the LED blink; other power-key boards: long action on release (`poweroff` on battery, clean reboot on VBUS) |
| hold ≥ ~10–15 s | the PMIC hard-resets on its own; software cannot prevent it |

### Long press and VBUS

On `mf800b-lcd` the handler has no VBUS special case: a long press always runs
`/sbin/poweroff`, and `pwrkey-monitor` fires it at `LONG_HOLD` while the key is
held. On VBUS the PMIC re-applies power after that poweroff, so the board boots
again. Unplug USB first if the board must stay off.

Other power-key boards keep their previous policy: the long action runs on
release, and a long press on VBUS requests a clean reboot instead of
`poweroff`.

---

## SMS and missed-call reader (LCD boards)

On LCD boards that also install `ufi-voice` (`mf601stc-v02`, `mifid`) the
power button doubles as the inbox control:

* **hold ~3 s** opens the reader (and wakes the panel); hold ~3 s again closes
  it and paints the dashboard.
* **short press while the reader is open** advances one page; after the last
  page the next press returns to the dashboard.  Double-press reboot is
  disabled by default while an LCD is present, so repeated short presses are
  safe; set `uci set lcd-control.general.double_press_reboot=1` to restore it.
* Text is wrapped to the 128 px panel and paginated eight small-font lines per
  page.  The header shows the sender/number and date/time, and the footer
  shows `page/total` plus `TAP>NEXT HOLD>EXIT`.
* SMS are read live from ModemManager (`mmcli --messaging-list-sms` and
  `mmcli -s <id> -K`).  A `receiving` message with no text yet is shown as a
  placeholder rather than hidden.
* Missed calls are incoming `ringing-in`/`waiting` calls that end without
  becoming `active`; `ufi-voiced` prepends them to
  `/etc/ufivoice/missed-calls` (newest first, capped at 20, mode 0600).  The
  dashboard's status strip shows `M<n>` in red when there is no live call.
* While the reader is open `lcd-control` does not blank the panel on its idle
  timeout.  `lcd-dashboard` gives `/var/run/lcd-dashboard/reader` priority over
  the dashboard and notification overlay, so the normal 5 s collector loop
  cannot overwrite the page.

Missed calls are captured from the moment this version of `ufi-voiced` is
running; the modem firmware does not provide a call-history query.

---

## How it works

```
pm8941_pwrkey  (evdev, /dev/input/eventN)
        │
        │  /sbin/pwrkey-monitor   (procd, START=15)
        ▼
/etc/rc.button/power            ACTION=long SEEN=4 BUTTON=power
                                ACTION=released SEEN=<seconds> BUTTON=power
                                ACTION=dead SEEN=0 BUTTON=power
        │
        ├─ mf800b-lcd: ACTION=long, or released with SEEN ≥ 4 → skip blink if no LED + poweroff
        ├─ mf800b-lcd: ACTION=dead → activity recorded, no action
        ├─ other boards: released with SEEN ≥ 4 → blink + poweroff, or clean reboot on VBUS
        ├─ released with SEEN ≤ 2  → double-press window (400 ms) → reboot, else LCD toggle
        ├─ released with 2 < SEEN < 4 → nothing
        └─ otherwise → nothing
```

`pwrkey-monitor` exists because procd only dispatches `/etc/rc.button/*` for
**GPIO** keys reported by `kmod-gpio-button-hotplug`.  The PMIC power key is a
plain evdev device and never produces those uevents, so the monitor decodes it
and supplies the same `ACTION`/`SEEN`/`BUTTON` environment.

On `mf800b-lcd` the monitor starts a timer on press for `LONG_HOLD` (read from
the handler script). If the key is still down when the timer fires, it invokes
the handler with `ACTION=long`; a release before the threshold invokes it with
`ACTION=released` for a short press or `ACTION=dead` for the 2 to 4 s dead
zone. A release after a long action has already fired does nothing. Other
boards use the previous release-only bridge: press records the start time, and
release sends `ACTION=released` with the measured duration.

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
| `SHORT_MAX` | 2 | short-press threshold (seconds); `mf800b-lcd` treats releases strictly under this as short |
| `LONG_HOLD` | 4 | hold that triggers poweroff (seconds); on `mf800b-lcd` the monitor fires it while held |
| `DBL_WINDOW` | 400 | double-press window (milliseconds) |

Keep `LONG_HOLD` below ~10 s: past that the PMIC resets the board itself before
the long action can run.

The LED used for the goodbye blink is the first existing of `red:wan`,
`green:wan`, `red:bat`, `green:bat`, `green:wlan`. On `mf800b-lcd` none of
these exists, so the handler clears the fallback, skips the blink, and runs
`poweroff` immediately at the threshold. Other boards keep the previous blink
sequence.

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
| double press does not reboot | the two presses were more than 400 ms apart |