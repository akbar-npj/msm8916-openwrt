# ufi-lcd

The screen program for the 128x128 LCD of the HM-MIFIB-V18 (`mifid`), written in Go, in place of `lcd-dashboard`. It
draws ten dashboards (clock, mobile network, phone, addresses and power, system, Wi-Fi QR code, air quality, cell tower,
LTE signal, GPS), a splash and boot animation, the incoming and active call screen and a pop-up for a new SMS. It is
based on [kstick-router](https://github.com/caseypaite/kstick-router) (MIT, `src/LICENSE.kstick-router`); `rsc.io/qr`
is vendored under `src/third_party/qr` (BSD-3-Clause).

## Where it runs

The shared rootfs installs it on every board; it acts only where the board profile has **`ufi_lcd`** (today `mifid`,
which has no `lcd` feature, so `lcd-dashboard` and its preinit logo stay inert there) and `/dev/fb0` is the
framebuffer it draws (32 bpp, 128 pixels wide).

* preinit `02_ufi_lcd_splash`: the first picture, a few seconds into boot.
* `ufi-lcd-logo` (S00): the boot animation until the daemon starts.
* `ufi-lcd` (S97): stops and disables `lcd-logo`, `lcd-dashboard`, `lcd-control`, `pwrkey-monitor` and `lcd-reader`
  (they draw on the same panel, and `pwrkey-monitor` would turn the paging key into reboots), notes the ones it
  disabled in `/etc/ufi-lcd.held` and runs the dashboards. It does this again on every boot, so a sysupgrade that
  enabled them again is undone.

**LuCI, System, UFI LCD, "Enable ufi-lcd"** (`ufi-lcd.main.enabled`, default `1`) switches it off: the services listed
in `/etc/ufi-lcd.held` are enabled and started again (power-key handling comes back) and the panel stays dark. The
setting is a conffile and survives a sysupgrade. The preinit splash reads the image's config, so it still shows once
per boot after ufi-lcd was switched off.

## Controls

One key, the power button: a short press shows the next dashboard, two quick presses (within 320 ms) go back one,
holding it for 3 seconds powers off (reboots when on the charger). A press closes a call or SMS pop-up instead of
paging.

## Where the data comes from

* **Calls**: `/tmp/ufivoice/call.json`, written by `ufi-voiced` every second while a call lives.
* **SMS**: `ufi-sms` sends every received SMS to the panel as a SIP `MESSAGE` on `127.0.0.1:5071`. The text stays in
  RAM (30 messages, 7 days); the log only says who wrote and how long the message was.
* **VoLTE badge**: the modem's own IMS registration (`qmicli --imsa-get-ims-registration-status`, cached for 15 s).
  If an AP-side `imsd` runs, its `/var/run/imsd/status.json` is used instead.
* **Air quality**: open-meteo.com, fetched only while that page is on screen and only when `latitude` and
  `longitude` are set (the page is not in the default list).
* **GPS**: while the `gps` page is on screen, ModemManager's GPS is enabled; it is switched off a minute after the
  page is left.

## Settings (`/etc/config/ufi-lcd`)

| option | meaning |
| --- | --- |
| `enabled` | `1` (default): ufi-lcd runs on `ufi_lcd` boards; `0`: off, the stock services come back |
| `theme`, `dark_from`, `dark_to` | `light`, `dark`, or `auto` (dark from the hour `dark_from` to `dark_to`, local time) |
| `colour_order`, `invert` | panel wiring; the HM-MIFIB-V18 needs `rgb` and `invert 1` |
| `sleep`, `brightness`, `pages`, `start_page` | screen timeout, backlight 1..8, which dashboards in which order, the one shown on wake |
| `city`, `latitude`, `longitude` | place for the air quality page |

To measure the wiring of another panel, stop the service and run `ufi-lcd --colortest`: red, green, blue, white and
black, two seconds each.

## Build and test

The package builds `src/` with the feed's Go (`golang/host`); no module is downloaded. On a workstation:

    cd src && go test ./... && GOOS=linux GOARCH=arm64 CGO_ENABLED=0 go build -trimpath -ldflags='-s -w' .

The daemon uses about 2.5 % of one core while the screen is on and under 0.5 % while it sleeps.
