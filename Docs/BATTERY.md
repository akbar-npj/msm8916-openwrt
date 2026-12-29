# Battery, charge limit and battery LEDs

Seven boards carry a Li-ion pack: **mifib-v12** (4.2 V / 2150 mAh), **mf800b**
(4.35 V / 2100 mAh), **mf800b-lcd** (4.2 V / 3650 mAh), **mifid**,
**jz08c-v50**, **jz02** and **mf601stc-v02** (4.2 V charge / 3000 mAh;
4.35 V design ceiling).  Everything
battery-related ships in one package,
[`packages/luci-app-battery`](../packages/luci-app-battery/), which only the
battery boards install — the others have no cell, so they get no LuCI page and
no services.

---

## What is in the package

| File | Role |
| :--- | :--- |
| `etc/config/battery` | the charge-limit and adaptive-current settings (`enabled`, `limit`, `resume`, `adaptive`) |
| `usr/sbin/battery-charge-limit` | the charge-limit and adaptive-current monitor (procd service) |
| `usr/sbin/battery-led-monitor` | drives the green/red battery LED pair |
| `usr/sbin/battery-session` | records how long the unit has run on battery |
| `usr/sbin/battery-ctl` | CLI: show status, toggle charging, edit the limit |
| `luci/controller/battery.lua` + `view/battery/status.htm` | the **System → Battery** page |

Both init scripts are enabled automatically when the package is installed
(`default_postinst` enables everything under `/etc/init.d/`), so there is no
uci-defaults of its own.

---

## The LuCI page

**System → Battery** shows capacity, voltage, temperature, charge status and
health, the charge-limit state, and the current battery session (how long the
unit has been unplugged and how much capacity that cost).  The page is read-only
apart from the charge-limit switches; use `battery-ctl` or uci for the rest.

---

## Charge limit

Default policy: **stop charging at 85 %, resume at 80 %.**  Li-ion cells age
fastest when held at full charge, and these sticks are usually plugged in for
weeks at a time.

How it works — the PM8916 linear charger has no "stop charging but keep the
system powered" bit upstream, so patch **857** adds one:

* writing `0` to `charge_enabled` clears `CHG_EN` while `PSTG_EN` stays set,
  so the stick keeps running from VBUS and the pack is merely **held**;
* the monitor also floors `constant_charge_current` at its 90 mA minimum as a
  belt-and-braces measure;
* when capacity falls to `resume`, charging is re-enabled.
* if the pack is already above `limit` when the monitor starts (for example
  after an upgrade or a period with the limit disabled), it stops charging
  immediately and holds the pack at its present capacity; it does not force a
  discharge down to `limit`. The dashboard/LuCI value is the real fuel-gauge
  capacity, so it can show a number above the configured limit while the
  charger is held off (`charge_enabled=0`).

Config (`/etc/config/battery`):

```
config charge
	option enabled  '1'     # master switch for the limit
	option limit    '85'    # stop charging at this %
	option resume   '80'    # resume at this % (hysteresis)
	option adaptive '1'     # adaptive charge-current limiting
```

CLI:

```sh
battery-ctl                  # live status + current policy
battery-ctl limit 90         # change the stop level
battery-ctl resume 85        # change the resume level
battery-ctl enable|disable   # turn the monitor on/off
battery-ctl adaptive on|off  # enable/disable adaptive current limiting
battery-ctl charge on|off    # one-shot nudge (the monitor re-applies its policy)
```

---

## Adaptive charge current

Ported from the Null-Spectra MF601 Debian port.  While charging, the same
monitor adjusts `constant_charge_current` between 360 mA and 900 mA:

* **PC USB (UDC `configured`)**: cap at **450 mA**; if the BMS reports
  `Over voltage` or VBAT ≥ 4.22 V, cap at **360 mA**.
* **Dedicated charger (UDC not configured)**: cap at **900 mA**.
* **Sag or heat**: if VBUS < 4.34 V or the PMIC die is ≥ 60 °C, step down by
  90 mA (never below 360 mA).
* **Recovery**: below 55 °C, step up by 90 mA when VBUS is ≥ 4.46 V (or
  ≥ 4.58 V on PC USB).

The 85 % hold still takes precedence: while held, `charge_enabled` is 0 and
the current stays at the 90 mA floor.  The adaptive loop runs every 5 s and
uses the PM8916 VADC channels (`iio:device0/in_voltage0_input` and
`in_temp8_input`); missing VADC channels simply leave the voltage/thermal
derating inactive.  The MF601 DTS uses the stock Android 4.20 V charge limit
(`constant-charge-voltage-max-microvolt = 4200000`, matching the spare
unit's `max-voltage-uv`/charger `vddmax-mv`) with the 4.35 V cell rating as
the design/health ceiling; kernel patch 896 makes `pm8916_lbc` prefer the
explicit constant-charge voltage instead of treating the design maximum as
the charge target.  Null's 2100 mAh config is not used.

---

## Charge status tells the truth

Upstream reported `Charging` whenever VBUS was online, so a stick held at 85 %
showed "Charging" forever.  Patch **859** makes the fuel gauge query the
charger's `CHARGE_ENABLED` and report:

| State | Meaning |
| :---- | :------ |
| `Charging` | VBUS present **and** charging enabled |
| `Not charging` | VBUS present, pack held at the limit |
| `Discharging` | running from the pack |

---

## Battery removal

There is deliberately **no** guard service.  The PM8916 LBC can only
supplement the pack, not replace it, so pulling the cell leaves the AP running
on VBUS for a moment and then the rail collapses — on a loaded system that is a
hard brownout with no chance to sync.

A 200 ms poller shipped in 1.0-r2 and was removed in 1.0-r3.  It could never
win that race (measured: the collapse beats even a 1 s sampler), and its only
demonstrated effect was powering off a USB-powered unit that did not need to
shut down.  The unit now keeps running for as long as the rail holds.

The driver still reports `POWER_SUPPLY_PROP_PRESENT` and logs
`battery removed`, so the event stays visible in `dmesg` after the fact.

---

## LEDs

`battery-led-monitor` polls every few seconds and drives the battery pair —
`green:bat` / `red:bat` on mifib-v12, `green:charging` / `red:charging` on
mf800b (the names are resolved per board; mf800b's `red:charging` is bound to
the kernel trigger `pm8916-bms-vm-charging`, and the monitor takes the lamp
over so both boards behave the same):

| Pattern | Meaning |
| :------ | :------ |
| green slow blink (1 s) | charging |
| green solid | charge complete |
| red fast blink (150 ms) | gauge present but capacity unreadable (driver/thermistor fault) |
| both off | discharging normally, or no battery device |

The pair reports **charge state and faults only**. Capacity is deliberately not
encoded: a percentage cannot be read off a blink, and a threshold colour is not
memorable. Capacity, runtime estimate, voltage, temperature and the charge limit
are on the Battery page in LuCI.

"No battery" and "battery broken" are deliberately different states: the first
is silent, the second blinks fast.

The boot blink in `/etc/diag.sh` is a plain "booting" blink on `green:bat` —
it no longer colour-codes capacity either.

---

## sysfs and the kernel side

```sh
/sys/class/power_supply/pm8916-bms-vm/     # fuel gauge
    capacity  voltage_now  temp  status  health
/sys/class/power_supply/pm8916-lbc-chgr/   # charger
    online  charge_enabled  constant_charge_current
/sys/class/udc/*/state                     # "configured" on PC USB
/sys/bus/iio/devices/iio:device0/
    in_voltage0_input  in_temp8_input      # PM8916 VADC VBUS / die temp
```

Those attributes exist because of the PM8916 power-supply series — see
[`Docs/Patches/README.md`](Patches/README.md) §1.8 (patches 854–859).  The
two that matter most in practice:

* **854** derives `capacity` from voltage (the VM-BMS has no coulomb counter),
  preferring the open-circuit voltage captured while suspended and falling
  back to the live voltage, so the number errs low rather than high;
* **858** fixes the temperature read — `iio_read_channel_processed()` returns
  `IIO_VAL_INT` (1) on success, and the original non-zero test discarded every
  good sample, leaving the gauge stuck at 25 °C.
* **897/898** stabilise capacity: the driver subtracts the charging IR drop
  (`constant_charge_current * factory-internal-resistance`) before the OCV
  lookup and limits the reported value to 1 % per FIFO update (~50 s), with
  no upward correction while not charging.  On MF601 the battery node sets
  `factory-internal-resistance-micro-ohms = <176000>` (measured 79 mV at
  450 mA); this stops the charge-limit monitor oscillating between ~74 % and
  ~96 % when charging toggles.

---

## Troubleshooting

```sh
battery-ctl
logread | grep -E "battery-charge-limit|battery-led-monitor"
cat /sys/class/power_supply/pm8916-bms-vm/capacity
cat /sys/class/power_supply/pm8916-lbc-chgr/charge_enabled
```

| Symptom | Cause |
| :------ | :---- |
| no Battery page in LuCI | the package is not installed — only the battery boards ship it |
| capacity jumps around | check patches 897/898 and the board battery node's `factory-internal-resistance-micro-ohms`; voltage-only gauges still need IR compensation |
| temperature always 25 °C | patch 858 missing, or the board has no `batt-therm` channel |
| status says `Charging` at 85 % | patch 859 missing |
| red fast blink | the gauge is present but unreadable — check `dmesg` for BMS/VADC probe errors |