# Printing and scanning: Konica Minolta pagepro 1590MF

The firmware can act as a **print server and scan gateway** for the Konica
Minolta pagepro 1590MF / 1580MF and bizhub 15 / 16, using the open-source
driver suite at [`akbar-npj/KonicMinolta1590MF`](https://github.com/akbar-npj/KonicMinolta1590MF).

Everything ships as **installable packages**. Nothing is added to
`DEVICE_PACKAGES`, so an image that does not print is byte-for-byte the same as
before; you opt in on the device with `apk add`.

> **These printers have no USB host on any board.** Every msm8916 board is
> wired as a USB *peripheral* (`dr_mode = "peripheral"`), so the router cannot
> enumerate a USB printer or scanner. Only the **network** models work: the
> printer is on Ethernet or Wi-Fi, and the router talks to it over TCP.

## Why a PDF interpreter is involved

The 1590MF is a **host-based GDI engine**. It has no onboard rasterizer, so the
PPD declares:

```
*cupsFilter: "application/vnd.cups-raster 33 rastertokm1590mf"
```

CUPS must hand the filter a **CUPS raster** page, and the filter compresses it
into the Brother 1030 run-length format wrapped in PJL. The filter that produces
that raster, `pdftoraster`, has not been part of CUPS since 1.6 (2012): it lives
in `cups-filters`, which is not in this feed — it would drag in poppler, qpdf,
glib and dbus. Ghostscript's own `cups` device emits the same raster stream (it
is what `cups-filters`' `gstoraster` calls), so the `ghostscript` package is the
PDF interpreter and a small `pdftoraster` filter in front of it parses the CUPS
options.

```
application/pdf
   └─ pdftoraster          (ghostscript, -sDEVICE=cups)
        └─ application/vnd.cups-raster
             └─ rastertokm1590mf   (km1590mf)
                  └─ PJL + Brother 1030 raster  ──►  socket://printer:9100
```

Text, JPEG and PNG join the same chain one step earlier: `km1590mf-topdf`
converts them to PDF, and `pdftoraster` takes it from there.

```
text/plain, image/jpeg, image/png
   └─ km1590mf-topdf       (km1590mf)
        └─ application/pdf  ──► as above
```

## Packages

| Package | Installs | Pulls in |
| :--- | :--- | :--- |
| `cups-print-server` | Base CUPS print-server bundle, including remote tailnet printing | `cups-daemon`, `cups-client`, `ghostscript`, `luci-app-cups`, `tailscale`, `luci-app-tailscale-community` |
| `cups-printer-km1590mf` | Complete print/scan bundle for the 1590MF family | `cups-print-server`, `km1590mf`, `km1590mf-sane`, `km1590mf-escl`, `sane-frontends` |
| `cups-daemon` | `cupsd`, the web UI, `cupsd.conf` listening on `:631` | `cups-libs` |
| `cups-client` | `lp`, `lpadmin`, `lpstat`, `cancel` | `cups-libs` |
| `ghostscript` | `gs` with the `cups` device, `pdftoraster` | `cups-libs`, freetype, fontconfig, tiff, jpeg, png, expat, zlib |
| `km1590mf` | `rastertokm1590mf`, the four PPDs in `/usr/share/cups/model/`, the `km1590mf.convs` rule (PDF → CUPS raster) | `cups-libs`, `libstdcpp`, `ghostscript` |
| `km1590mf-sane` | SANE backend, `/etc/sane.d/km1590mf.conf`, udev rule | `libsane`, `libusb-1.0`, `libjpeg` |
| `km1590mf-escl` | `escl_shim` (AirScan, HTTP and TLS), init script, UCI config | `zlib`, `libmbedtls` |
| `sane-frontends` | `scanimage` (from the feed) | `libsane`, `libjpeg`, `libpng` |
| `luci-app-cups` | LuCI **Services → Printing** link page to the CUPS UI (ships on images; menu appears when `cupsd` is installed) | `luci-base`, `rpcd-mod-file` |

## Install

For a normal print + scan setup, install the printer bundle:

```sh
apk update
apk add cups-printer-km1590mf
```

That one package pulls in the shared `cups-print-server` base
(`cups-daemon`, `cups-client`, `ghostscript`, `luci-app-cups`, plus
`tailscale` and `luci-app-tailscale-community` for remote printing over the
tailnet) and all km1590mf packages (`km1590mf`, `km1590mf-sane`,
`km1590mf-escl`, `sane-frontends`).

The Tailscale CUPS support itself is part of `cups-daemon`: its `cupsd.conf`
allows the tailnet range `100.64.0.0/10` (covered by `tests/cups-tailscale`).
There is no separate `cups-tailscale` package; installing `tailscale` and the
LuCI app is what enables remote tailnet printing.

The same bundles are available in LuCI under **Services → Printing** even
before CUPS is installed. The page discovers every `cups-printer-*` package in
the feed automatically, lists its components with **all checkboxes selected by
default**, and lets the user uncheck optional pieces (for example Tailscale or
the scanning stack) before installing the rest with one click.

For a minimal print-only install, the individual packages remain available:

```sh
apk add cups-daemon cups-client ghostscript km1590mf
```

Then add scanning separately if needed:

```sh
apk add km1590mf-sane sane-frontends     # command line, scanimage
apk add km1590mf-escl                    # AirScan for phones / macOS
```

### Printer bundle naming

Each printer family gets a `cups-printer-<family>` metapackage depending on
`cups-print-server` plus its driver and scan packages. Adding a new driver
bundle to the feed is therefore enough for a future LuCI setup page to list it
automatically: the page can read the available packages from the package
manager (`package-manager-call list-available`) and filter names starting with
`cups-printer-`; no central maintained list is required.

The packages are built by CI (`.github/workflows/build-and-release.yml`, the
"Compile Extra Packages (CUPS print stack)" step) and published to the same
signed feed as everything else, so `apk add` works on a released unit without
a reflash.

## Getting a wired printer onto the LAN

None of these boards has an Ethernet port, so the printer has to be reachable
over Wi-Fi. Two shapes:

- **The printer is already on a network the router can reach** — plugged into
  the home router or a switch. Put the router on that same network as a Wi-Fi
  client (`wifista`, see [`Docs/WiFi/AP_STA_AND_LUCI_APP.md`](WiFi/AP_STA_AND_LUCI_APP.md))
  and point CUPS at the printer's address. Nothing else is needed.
- **The printer must sit where there is no cable.** Use a WT32-ETH01 running
  [esp32-printer-bridge](https://github.com/akbar-npj/esp32-printer-bridge):
  it joins the router's own access point as a station and bridges one wired
  device onto the LAN, so the printer gets a normal lease from `dnsmasq` and
  there is no second subnet.

  That firmware is Espressif's `sta2eth` example, which is a **1-1** bridge,
  so exactly one device may sit on the Ethernet port. The printer can use
  DHCP or a static address: the bridge learns the wired MAC from the first
  unicast frame the printer sends and, until it has learned it, broadcasts
  everything destined for that port, so a printer that never speaks first
  (most are servers and stay silent) is still reachable after a reboot.
  IPv4 and ARP only; IPv6 is not translated.

Either way give the printer a fixed address (`/etc/config/dhcp` static lease),
because every command below needs one.

## Printing

### 1. Start CUPS

```sh
/etc/init.d/cupsd enable
/etc/init.d/cupsd start
```

`cupsd` listens on all interfaces on port 631. The shipped `cupsd.conf`
restricts `/admin` to the LAN ranges and allows printing from them.

### 2. Create the queue

The printer accepts jobs over three transports; pick one:

```sh
# AppSocket / JetDirect (simplest, what the driver's docs recommend)
lpadmin -p KM1590 -E \
  -v "socket://192.168.8.50:9100" \
  -P /usr/share/cups/model/km-pagepro1590mf.ppd

# Native IPP transport on the printer's own port 631
lpadmin -p KM1590 -E \
  -v "ipp://192.168.8.50/ipp/port1" \
  -P /usr/share/cups/model/km-pagepro1590mf.ppd

# LPD
lpadmin -p KM1590 -E \
  -v "lpd://192.168.8.50/binary_p1" \
  -P /usr/share/cups/model/km-pagepro1590mf.ppd
```

Then make it the default and check it:

```sh
lpadmin -d KM1590
lpstat -t
```

The pagepro powers its Wi-Fi down in sleep mode, so a job can arrive while
`192.168.8.50:9100` is unreachable. The default CUPS `stop-printer` policy
turns that one failed connect into a disabled queue that stays down until
someone runs `cupsenable`. The shipped `cupsd.conf` instead sets:

```
ErrorPolicy retry-job
JobRetryInterval 30
JobRetryLimit 20
```

so CUPS keeps the queue enabled and retries the job every 30 seconds for up
to 20 attempts, printing it as soon as the printer wakes.

The policy is per queue and can be changed in the CUPS web UI under
**Printers → `<queue>` → Administration: Set Default Options → Policies →
Error Policy** (`luci-app-cups` adds a **Services → Printing** shortcut to
that UI):

| UI choice | Policy | Behaviour |
| :--- | :--- | :--- |
| Queued - retry later (recommended) | `retry-job` | Hold and retry the job; queue stays enabled |
| Discard failed job | `abort-job` | Abort the job; queue stays enabled for the next print |
| Stop queue on error | `stop-printer` | Pause the queue until `cupsenable` (the old CUPS default) |
| Retry immediately (not recommended) | `retry-current-job` | Retry without delay; can spin while the printer is offline |

From the command line the same setting is:

```sh
lpadmin -p KM1590 -o printer-error-policy=retry-job
```

Queues created before `retry-job` became the shipped default keep
`ErrorPolicy stop-printer` in `/etc/cups/printers.conf`; set them once via the
UI or `lpadmin`, and if the queue is already stopped run `cupsenable KM1590`.

The PPD files in `/usr/share/cups/model/` are:

| PPD | Model |
| :--- | :--- |
| `km-pagepro1590mf.ppd` | pagepro 1590MF (flatbed + ADF, duplex) |
| `km-pagepro1580mf.ppd` | pagepro 1580MF (flatbed, manual duplex) |
| `km-bizhub16.ppd` | bizhub 16 (flatbed + ADF, duplex) |
| `km-bizhub15.ppd` | bizhub 15 (flatbed, manual duplex) |

### 3. Test

**Accepted formats are PDF, PostScript, plain text, JPEG and PNG.** The
last three are converted on the router by `km1590mf-topdf`:

| Format | Path |
| :--- | :--- |
| PDF | `pdftoraster` (the ghostscript shim) produces the CUPS raster the PPD filter eats. |
| PostScript | Same filter — ghostscript reads PS natively. `km1590mf-postscript.convs` adds the missing `application/postscript` → raster rule. |
| Plain text | `km1590mf-topdf` lays the text out in Courier 10 pt on the job's page size and emits a PDF. |
| JPEG | `km1590mf-topdf` passes the JPEG through as a `/DCTDecode` PDF image — no decode, no re-encode, so quality and memory are unaffected. |
| PNG | `km1590mf-topdf` decodes with libpng (palette, 16-bit, alpha and interlaced files all handled) and re-deflates as an RGB PDF image. |

CUPS has no filter for text or bitmaps of its own: `texttopdf`,
`imagetoraster` and `psftoraster` all live in cups-filters, which this feed
does not carry, and ghostscript cannot read JPEG or PNG at all. That is why
the conversion is done by a small filter shipped with `km1590mf` rather
than by a dependency.

Anything else — Word documents, HTML, TIFF — still has to be converted on
the client; `lp` will say `Unsupported document-format`.

```sh
lp -d KM1590 /path/to/document.pdf
lp -d KM1590 /path/to/document.ps
lp -d KM1590 /path/to/notes.txt
lp -d KM1590 /path/to/photo.jpg
lpstat -o
```

If nothing comes out, watch the filter chain:

```sh
tail -f /var/log/cups/error_log
```

### The web interface

`http://<router>:631/` serves the standard CUPS UI: queues, jobs, and an
administration tab that can add a printer and upload a PPD from a browser.
When `luci-app-cups` is installed (it is in the default package set and hides
itself unless `/usr/sbin/cupsd` exists), LuCI exposes it under **Services →
Printing**, with direct buttons for CUPS Printers, Jobs and Administration so
there is no URL to type.

`cups-daemon` ships the CGI programs in `/usr/lib/cups/cgi-bin` and the static
pages in `/usr/share/doc/cups` (the compile-time `DocumentRoot`). If either is
missing every page fails with

```
File "/usr/lib/cups/cgi-bin/printers.cgi" not available
```

The default `/etc/cups/cupsd.conf` allows the RFC 1918 ranges on `<Location />`
and `/admin`. `/admin/conf` (editing `cupsd.conf` itself) still asks for the
`@SYSTEM` password, i.e. the root account. The queue options page labels the
error-policy choices (`Queued - retry later`, `Discard failed job`,
`Stop queue on error`, `Retry immediately`) while still storing the standard
CUPS policy keywords. Do not expose port 631 to the internet: CUPS 2.4 has no
authentication on the queue-management operations.

### Sharing with phones and desktops

CUPS can accept jobs from the LAN and render them itself, which is what makes
the printer usable from iOS, Android and Windows without a driver on each
client:

```sh
cupsctl --share-printers --remote-any
lpadmin -p KM1590 -o printer-is-shared=true
```

Clients can also add the queue by IPP URI:

```
ipp://192.168.8.1:631/printers/KM1590
```

> **mDNS.** This `cups` build is configured `--with-dnssd=no`, so cupsd
> itself advertises nothing. `cups-daemon` publishes each shared queue
> through avahi instead: `/usr/lib/cups/daemon/avahi-announce` reads
> `printers.conf` and writes `/etc/avahi/services/cups-<queue>.service`
> (regenerated by `/etc/init.d/cupsd start`, removed on stop). The record
> carries `rp`, `ty`, `pdl=application/pdf,application/postscript`,
> `adminurl` and the queue UUID, so clients find a queue that converts
> PDF. `avahi-dbus-daemon` is a dependency of `cups-daemon`.
>
> **AirPrint needs two things that a plain `_ipp._tcp` record lacks**, and
> without either the queue is invisible on an iPhone even though Linux and
> Android clients see it:
>
> * the `_universal._sub._ipp._tcp` subtype — iOS 17/18 browses only the
>   AirPrint subtype, never plain `_ipp._tcp`;
> * the AirPrint TXT keys. Discovery resolves the service first and then
>   discards it if the TXT record has no `URF` key; `product`, `usb_MFG`,
>   `usb_MDL`, `Color`, `Duplex` and `kind` are part of the same required
>   set (Apple's *Bonjour Printing Specification*).
> * **`image/urf` in `pdl` *and* in `document-format-supported`.** The
>   `URF` key alone is not enough: iOS checks `pdl` and, with only
>   `application/pdf` there, drops the printer (*No AirPrint Printers
>   Found*). It checks the IPP format list too, and with `image/urf` in
>   `pdl` but not in `document-format-supported` the printer is listed and
>   selectable but **Print silently does nothing** — no `Create-Job` ever
>   arrives (the log shows only `Get-Printer-Attributes` polling). CUPS
>   lists a format only when it has a conversion path, and this build has
>   no URF decoder, so `cups-daemon` ships a placeholder filter
>   (`/usr/lib/cups/filter/urf-placeholder` + `mime/airprint-urf.convs`)
>   whose sole job is to make CUPS advertise `image/urf`. It never runs:
>   `application/pdf` is advertised too and `document-format-preferred` is
>   `application/pdf`, so iOS sends PDF, which the queue renders.
>
> The announcer also expands the host name itself: avahi substitutes `%h`
> in `<name>` only, so a `%h` inside a TXT record is published literally
> and `adminurl` would be an unusable URL.
>
> **`ServerAlias` is required for AirPrint to work at all.** cupsd
> validates the `Host:` header of every request and answers `400 Bad
> Request` to a name it does not know; the special case for `*.local`
> host names sits inside `#ifdef HAVE_DNSSD`, which this build does not
> define. An AirPrint client always connects to `<hostname>.local`, so
> without the alias the printer appears in the dialog and then vanishes
> the moment it is selected (`error_log`: *using invalid Host: field*).
> `/etc/init.d/cupsd` appends `ServerAlias <host>` and
> `ServerAlias <host>.local` to `cupsd.conf` on start.
>
> **`media-default` must appear in `media-ready`.** cupsd builds the
> "ready" paper list from `DefaultPaperSize`, which for the C/POSIX locale
> this image runs in defaults to *Letter* — while the PPD defaults to *A4*.
> The queue then advertises `media-default=A4` with a `media-ready` of only
> Letter/Legal/Env10. iOS validates the job's media against `media-ready`
> and, finding its default not ready, silently refuses to submit (again:
> listed, selectable, Print does nothing). `cupsd.conf` therefore sets
> `DefaultPaperSize A4`, so A4 (and A5/A6/DL) are ready. The `image/urf`
> and `media-ready` faults produce the *same* symptom, so fix both together.
>
> Do **not** print to the printer's own `_ipp._tcp` record (`1590mDNS`):
> it advertises `pdl=application/vnd.brother-hbp` and expects the host-based
> GDI stream, so a PDF sent there comes out blank.
>
> Scanning needs no help: `km1590mf-escl` runs its own mDNS responder and
> advertises `_uscan._tcp` (eSCL) for AirScan clients.

Do not point a phone at the printer's IP address directly. The printer has no
rasterizer and will print blank or corrupted pages; the job must go through
CUPS so `pdftoraster` + `rastertokm1590mf` run.

## Firewall

CUPS and the scan shim are reachable only if the firewall allows them. Add
these rules (LuCI → Network → Firewall → Traffic Rules, or `/etc/config/firewall`):

```sh
# printing from the LAN
uci add firewall rule
uci set firewall.@rule[-1].name='Allow-CUPS'
uci set firewall.@rule[-1].src='lan'
uci set firewall.@rule[-1].proto='tcp'
uci set firewall.@rule[-1].dest_port='631'
uci set firewall.@rule[-1].target='ACCEPT'

# eSCL scanning from the LAN
uci add firewall rule
uci set firewall.@rule[-1].name='Allow-eSCL'
uci set firewall.@rule[-1].src='lan'
uci set firewall.@rule[-1].proto='tcp'
uci set firewall.@rule[-1].dest_port='8080'
uci set firewall.@rule[-1].target='ACCEPT'

uci commit firewall
/etc/init.d/firewall reload
```

The router is the **client** for outbound connections to the printer, so no
rule is needed for `socket://` / `ipp://` / port 54921 egress.

## Flash wear and the spool

**Printing does not write to the flash.** `/var` is a symlink to `/tmp` on
OpenWrt, so CUPS's spool (`/var/spool/cups`), logs (`/var/log/cups`), cache
(`/var/cache/cups`) and state (`/var/run/cups`) all live in RAM. A job is
buffered there and deleted when it finishes; the overlay is untouched.

The only flash writes are `/etc/cups/printers.conf`, `classes.conf` and the
PPD copies, and cupsd only saves them when you add or change a queue — the
job-driven printer-state transitions call `cupsdSetPrinterState(..., update=0)`,
so a normal print does not rewrite them.

The trade-off is RAM, not flash:

- A 600 dpi A4 CUPS raster page is about 4.3 MB (4960 × 7022 bits), so a long
  job is buffered in `/tmp`, which is a fraction of RAM (these units have
  512 MB–1 GB).
- `PreserveJobHistory` defaults to `Yes` and keeps a small history file per
  job in the spool. Set `PreserveJobHistory No` in `/etc/cups/cupsd.conf` if
  you print often and want a hard cap. `PreserveJobFiles` is already `No`, so
  the job data itself is removed as soon as it has been sent.

Do **not** add a tmpfs mount for `/var/spool/cups`: it is already RAM, and the
mount point would be hidden behind the `/var` symlink.

If a single job is large enough to fill `/tmp`, the whole router notices, not
just CUPS. Print long documents at 300 dpi, or send them in chunks.

## Scanning

### Command line (SANE)

The backend reads `/etc/sane.d/km1590mf.conf`. Add one line per printer:

```
net 192.168.8.50
# net KonicaPrinter:54921
```

The package's post-install appends `km1590mf` to `/etc/sane.d/dll.conf`, so the
backend is loaded by the `dll` meta-backend automatically.

```sh
scanimage -L                                  # should list the device
scanimage --format=png --resolution 300 > /tmp/scan.png
scanimage --source ADF --batch=/tmp/page-%03d.pnm   # ADF, one file per sheet
```

`--source` accepts the flatbed and ADF sources the backend advertises; use
`scanimage -A` (or `--help`) to list them for the connected model. ADF
multi-sheet jobs work — the backend advances the feeder itself.

These boards have no USB host controller, so `/dev/bus/usb` does not exist and
`libusb_init()` always fails. Since `km1590mf-sane` r2 the backend treats that
as "USB unavailable" instead of a fatal `sane_init()` error, so the `net`
targets are listed and scanning works with no USB stack installed. Set
`SANE_DEBUG_KM1590MF=1` to see the message. A 150 dpi colour A4 page takes
about 17 s and is about 6.5 MB as PNM.

### Phones and macOS (AirScan / eSCL)

`escl_shim` exposes the scanner as an eSCL device and advertises it over mDNS,
so iOS Notes, macOS Preview and any AirScan client find it without an app.
It is **enabled by default**; only the printer address has to be supplied.

```sh
uci set escl_shim.main.host='192.168.8.50'
uci commit escl_shim
/etc/init.d/escl_shim restart
```

| Option | Default | Meaning |
| :--- | :--- | :--- |
| `enabled` | `1` | with `0` the service exits silently |
| `host` | — | printer address; the service refuses to start (and logs why) without it |
| `port` | `54921` | the printer's brscan scan port |
| `listen_port` | `8080` | the HTTP port the shim serves eSCL on |
| `name` | `Konica Minolta pagepro 1590MF` | the mDNS instance name clients see |
| `adf_batch` | `0` | `1` returns a whole ADF job as one multi-page PDF |

`adf_batch=1` is off-spec but is the only way some clients keep every page of
an ADF job; try `0` first.

**HTTPS.** The shim answers plain HTTP and TLS on the same port and advertises
two mDNS records: `_uscan._tcp` (HTTP) and `_uscans._tcp` (HTTPS). That is not
decoration — some clients browse only for `_uscans._tcp` and otherwise ask the
user for a URL. iOS **OpenAirScan** is one: it is built on SwiftESCL, which
tries `_uscans._tcp` first and only falls back to `_uscan._tcp` when nothing
answers.

Both records carry the same TXT key `rs=eSCL`. `rs` is the resource *path*, not
the scheme — clients build `<scheme>://<host>:<port>/<rs>/…` and take the scheme
from the service type, so an `rs=eSCLs` would send them to `/eSCLs/…`, a path
that does not exist.

The certificate is self-signed, generated on first start and kept in
`/etc/escl_shim/cert.pem` and `key.pem` (EC P-256, ten years). This is what the
clients expect: they cannot validate a certificate for a device that only has a
private address, and the ones that support HTTPS accept an untrusted chain.
`curl` will still warn unless you pass `-k`, and a browser will too.

To regenerate the certificate (for example after renaming the device), delete
both files and restart the service.

Check it:

```sh
logread -e escl_shim
wget -qO- http://127.0.0.1:8080/eSCL/ScannerStatus | head
```

## Building the packages yourself

CI builds and publishes these packages (see below); you only need this section
if you change them.

```sh
./build.sh                 # one board: builds the image and the selected packages
```

A package is only turned into an `.apk` when it is selected in `.config`
(`package-pack.mk` wraps the packaging target in
`ifneq ($(CONFIG_PACKAGE_<name>),)`). To build the print stack as **feed-only**
packages — built, but not installed into the image — select them as `=m` and
let `defconfig` pull the dependency closure:

```sh
cd openwrt
for p in cups-daemon cups-client cups-print-server ghostscript \
         km1590mf km1590mf-sane km1590mf-escl \
         cups-printer-km1590mf sane-frontends; do
    grep -q "^CONFIG_PACKAGE_$p=" .config || echo "CONFIG_PACKAGE_$p=m" >> .config
done
make defconfig
make package/msm8916/cups/compile \
     package/msm8916/ghostscript/compile \
     package/msm8916/cups-print-server/compile \
     package/msm8916/km1590mf/compile \
     package/feeds/packages/sane-backends/compile \
     package/index V=s
```

The `.apk` files land in `openwrt/bin/packages/aarch64_generic/base/`.
`scripts/openwrt-prepare.sh` copies `packages/*` into
`openwrt/package/msm8916/`, so a new package only has to exist under
`packages/` — but a package added *while* a tree is already configured needs a
re-scan before `make package/<name>/compile` stops saying "Nothing to be done".

To ship a rebuilt package to a unit without a reflash, use
`publish-package.yml` (see [Shipping a package without a
reflash](Custom%20Packages/README.md#shipping-a-package-without-a-reflash)).
Remember to **push the branch before dispatching** — the runner checks out the
remote ref, and a `PKG_RELEASE` bump that only exists locally is invisible to
the build.

## Troubleshooting

| Symptom | Cause |
| :--- | :--- |
| `lp: Unsupported document-format "..."` | PDF, PostScript, plain text, JPEG and PNG are accepted. Anything else (Word, HTML, TIFF) must be converted on the client. |
| Job stops at "Sending data to printer" and nothing prints | The printer got raw PDF. Check the queue's PPD is one of the `km-*.ppd` files and that `ghostscript` is installed — without `pdftoraster` CUPS has no raster producer and the job fails in the filter chain. |
| Printer was asleep; queue says `disabled` / `State Stopped`, or jobs from a phone are canceled | The printer drops Wi-Fi in sleep mode. The shipped default is `ErrorPolicy retry-job` (30 s, 20 tries), which keeps the queue enabled and prints when it wakes. Set an older queue to **Queued - retry later** in CUPS (Printers → Set Default Options → Policies → Error Policy) or `lpadmin -p KM1590 -o printer-error-policy=retry-job`, and run `cupsenable KM1590` if it is already stopped. |
| `lp: Error - unable to access ... - No such file or directory` | `cupsd` is not running: `/etc/init.d/cupsd start`. |
| `rastertokm1590mf` exits 1 in `error_log` | It was handed a non-raster stream. `application/vnd.cups-raster` must be produced first; verify `/usr/share/cups/mime/km1590mf.convs` exists and that `gs -h \| grep cups` lists the `cups` device. |
| `scanimage -L` prints "No scanners were identified" | `net <ip>` missing from `/etc/sane.d/km1590mf.conf`, or the printer's scan port is unreachable (`nc -z <ip> 54921`). On `km1590mf-sane` r1 the cause is instead the fatal `libusb_init()` — upgrade to r2. |
| `scanimage: setting of option --resolution failed` | Only 100/150/200/300/600 dpi exist; `--resolution 75` is rejected. |
| Blank pages from a phone | The phone bypassed CUPS and sent PWG/PDF straight to the printer. Add the queue by IPP URI instead. |
| Printer appears twice on Android | Two queues for one device; set `printer-is-shared=false` on the one you do not want advertised. |
| `/tmp` (and the router) fills up | A job is buffered in RAM. Print at 300 dpi or in smaller chunks; see [Flash wear and the spool](#flash-wear-and-the-spool). |

## Limitations

- **No USB printing or scanning.** Every board is a USB peripheral; there is no
  host controller exposed. Network models only — see
  [Getting a wired printer onto the LAN](#getting-a-wired-printer-onto-the-lan)
  for the two ways to reach one over Wi-Fi.
- **Discovery is avahi's job, not CUPS's.** The `cups` package is built with
  `--with-dnssd=no`; `cups-daemon` publishes each queue through avahi instead,
  and scanning is advertised by the eSCL shim's own mDNS.
- **No driverless printing.** The printer is host-based; every job must be
  rendered on the router by `pdftoraster` + `rastertokm1590mf`.
- **Scan resolution and page size** are whatever the backend negotiates with
  the printer; the eSCL shim maps the standard eSCL profiles onto those.
- **CUPS 2.4.20**, tracking OpenWrt master rather than the 25.12.6 feed (which
  still carries 2.2.12 from 2019). It is Apache-2.0 and needs only zlib and
  libpthread; TLS and DNS-SD are off, so there is no IPPS and cupsd does not
  browse the LAN (avahi publishes the queues, see above). The
  queue is meant to be reachable only from the LAN: keep port 631 off the WAN.
  The shipped `cupsd.conf` trusts RFC1918 addresses and allows queue
  administration from them without a password, so treat the LAN as trusted.
