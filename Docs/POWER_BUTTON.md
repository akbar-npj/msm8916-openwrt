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
| single short tap | toggles the LCD on boards with `backlight-lcd` (`mifid`, `mf800b-lcd`, `mf601stc-v02`); no-op elsewhere. On boards with `lcd-reader` installed the tap is delayed ~300 ms so double tap can be distinguished: on the dashboard it wakes/toggles the panel; inside the reader it moves to the next item/page |
| **double** tap (second press starts within 300 ms of the first release) | on `lcd-reader` boards: opens the INBOX menu from the dashboard, or confirms/opens/returns inside the menu; double-press reboot is disabled. On non-LCD boards: clean `sync; reboot` |
| hold 2 to <4 s | nothing (the old 3 s reader toggle was removed) |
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
power button doubles as the inbox control.  Navigation is **Option 1**
(two-level menu):

* **Dashboard**: single tap wakes/toggles the panel (delayed ~300 ms to
  distinguish it from a double tap); **double tap** opens the INBOX menu.
* **INBOX menu**: rows `SMS (n)`, `Missed calls (n)`, `Back to dashboard`.
  Single tap moves the highlight; double tap opens the selected list or
  returns to the dashboard.  Footer shows `1 TAP: NEXT ITEM` and
  `2 TAP: OPEN` / `2 TAP: EXIT`.
* **SMS / missed-call list**: single tap moves through entries (the last row
  is `Back`); double tap opens the selected message/call or goes back.
  Footer shows `1 TAP: NEXT ITEM` and `2 TAP: READ` / `2 TAP: BACK`.
* **Read view**: single tap advances/wraps pages; double tap returns to the
  same list position.  Footer shows `1 TAP: NEXT PAGE p/n` and `2 TAP: BACK`.
* Text is wrapped to the 128 px panel and paginated eight 11 px bold lines per
  page; selected menu/list rows use the blue highlight bar.
* SMS are read live from ModemManager (`mmcli --messaging-list-sms` and
  `mmcli -s <id> -K`).  A `receiving` message with no text yet is shown as a
  placeholder rather than hidden.
* Missed calls are incoming `ringing-in`/`waiting` calls that end without
  becoming `active`; `ufi-voiced` prepends them to
  `/etc/ufivoice/missed-calls` (newest first, capped at 20, mode 0600).  The
  dashboard's status strip shows `M<n>` in red when there is no live call.
* **Idle timeout**: the default is **60 s** (per-board profiles can differ),
  configurable via LuCI LCD Dashboard → **Screen timeout (seconds)** or
  `uci set lcd-control.general.timeout=…` (5–86400 s).  The timeout also
  applies while the reader is open: it closes the reader without repainting
  and blanks the panel, so a forgotten menu does not stay lit.  The next
  single tap wakes the dashboard.
* `lcd-dashboard` gives `/var/run/lcd-dashboard/reader` priority over the
  dashboard and notification overlay, so the normal 5 s collector loop cannot
  overwrite the page.
* **Responsiveness**: on LCD boards `/etc/init.d/lcd-reader` runs
  `lcd-reader daemon`, a resident FIFO worker (`/var/run/lcd-reader.fifo`)
  that owns the 300 ms single/double tap arbiter and reuses its Python
  interpreter across presses.  `pwrkey-monitor` sends `press` on key-down and
  the power handler sends `tap` on release, so the window runs from the first
  release to the second press-down (a normal double tap is accepted even when
  the second release lands slightly after 300 ms).  If the daemon is
  unavailable the handler falls back to the one-shot script and background
  tap timer, so navigation still works identically.
   Opening the INBOX menu also starts an SMS prefetch in a background thread,
  so confirming the SMS row usually finds the list already loaded.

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
        ├─ lcd-reader boards, released SEEN ≤ 2 → 300 ms tap arbiter:
        │       single tap → reader single / LCD wake-toggle
        │       double tap → reader double (open/select/back)
        ├─ other boards, released SEEN ≤ 2 → double-press reboot (if enabled), else LCD toggle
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
| `DBL_WINDOW` | 300 | double-press window (milliseconds) |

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
/etc/init.d/lcd-reader running && echo reader-daemon-ok
ls -l /var/run/lcd-reader.fifo /var/run/lcd-reader.pid
```

| Symptom | Cause |
| :------ | :---- |
| nothing happens on any press | `pwrkey-monitor` not running, or no `pm8941_pwrkey` node (board has no power key) |
| a 2 to 4 s hold does nothing | the release is above `SHORT_MAX` and below `LONG_HOLD` |
| board reboots ~10 s into a long press | PMIC hard reset, not the script |
| double press does not reboot | the two presses were more than 300 ms apart |