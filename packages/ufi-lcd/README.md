# ufi-lcd

An alternative screen program for the 128x128 LCD of the HM-MIFIB-V18 (`mifid`), written in Go. It draws ten
dashboards (clock, mobile network, phone, addresses and power, system, Wi-Fi QR code, air quality, cell tower, LTE
signal, GPS), a boot animation, the incoming and active call screen and a pop-up for a new SMS. It is based on
[kstick-router](https://github.com/caseypaite/kstick-router) (MIT, `src/LICENSE.kstick-router`); `rsc.io/qr` is
vendored under `src/third_party/qr` (BSD-3-Clause).

## Off by default, one checkbox

The package sits in the image next to `lcd-dashboard` and does nothing until it is switched on:

* **LuCI, System, UFI LCD, "Use this screen"**, or `uci set ufi-lcd.main.enabled=1; uci commit ufi-lcd`.
  The init script stops and disables `lcd-logo`, `lcd-dashboard`, `lcd-control`, `pwrkey-monitor` and `lcd-reader`
  (they draw on the same panel, and `pwrkey-monitor` would turn the paging key into reboots), notes the ones it
  disabled in `/etc/ufi-lcd.held` and starts `ufi-lcd`.
* **Untick the box** (`enabled=0`): the services listed in `/etc/ufi-lcd.held` are enabled and started again and the
  stock dashboard comes back. A service that was already off before stays off.

The setting is a conffile, so it survives a sysupgrade; if the new image enables the stock services again, `ufi-lcd`
(START=97) switches them off on the first boot.

It runs only on boards with the `lcd` feature and only when `/dev/fb0` is the framebuffer it draws on (32 bpp,
128 pixels wide). Anywhere else the box has no effect and the stock screen stays.

Boot: preinit still paints the stock early logo (`06_lcd_early_logo`), then `ufi-lcd-logo` (S00) stops the early
stock dashboard and plays the ufi-lcd animation until the daemon starts at S97.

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
| `enabled` | `0` (default): stock screen; `1`: ufi-lcd |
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
