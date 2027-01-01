# MF800B-LCD (H807 Pro, MF800B-E)

OpenWrt profile and hardware notes for the **MF800B-LCD** 4G LTE battery MiFi:
an MF800B / H807 Pro variant on the HM-MIFIB-V18 PCB with a 128x128 SPI LCD
and no discrete status LEDs.

## Owner guide

The sections below cover identifying the board, upgrading,
day-to-day use, recovery and LTE troubleshooting. The rest of this
page is hardware and bench detail.

### Identify your board and download the right file

Three names identify this board:

- `mf800b-lcd`: the build alias and download prefix
- `generic-mf800b-lcd`: the OpenWrt device profile
- `mf800b-lcd,generic`: the board compatible reported at runtime

Stock product names alone (H807 Pro, MF800B-E) do not identify a safe
image: plain `mf800b` is a different target with a different device
tree. If OpenWrt is already running, check the board name first:

```sh
cat /tmp/sysinfo/board_name
```

It must read `mf800b-lcd,generic`. On stock firmware, use the board
and panel identifiers in the hardware notes below instead.

**Host EDL writes stop for `mf800b` and `mf800b-lcd`.** `flash.sh` requires
`edl getstorageinfo` to report a matching `board:` line before any write. The
current EDL loader does not supply that line, so `--mode migrate`, `update`,
`bootloader` and `repartition` stop before any write. Read-only `--mode backup`
and normal `sysupgrade` on an existing OpenWrt install remain available. Do not
start a stock migration until this check can pass.

Two different downloads exist, and they are not interchangeable:

- OpenWrt upgrade: the `*-squashfs-sysupgrade.bin` file, for a
  device already running OpenWrt.
- Stock migration: `flash.sh` run in one directory with the full
  matching set for this board, `firmware.zip` (bootloader blobs),
  `*-squashfs-gpt_both0.bin` (GPT), `*-squashfs-boot.img` (boot),
  the shared `*-shared-squashfs-system.img` (system) and
  `recovery-mf800b-lcd.img`.  The flasher stops before writing anything
  if any of them is missing or is for a different board, unless
  `--allow-missing-recovery` is passed to `--mode migrate`/`--mode
  repartition`.

`recovery-mf800b-lcd.img` is the frozen image (`2898268a…`) that passed a
one-shot RAM boot via `fastboot boot`; installed p17 boot and recovery
sysupgrade are untested. The six recovery assets live on the upstream
[`recovery-freeze-pr295` prerelease](https://github.com/akbar-npj/msm8916-openwrt/releases/tag/recovery-freeze-pr295).
The flasher refuses a missing
`recovery-mf800b-lcd.img` by default; passing `--allow-missing-recovery` to
`--mode migrate` or `--mode repartition` permits the missing image, leaves the
recovery partition without a working rescue system, and the verified image can
be flashed later with `--mode bootloader`. Do not substitute a sibling file
(`recovery-mf800b.img` is a different board). The OTA manifest lists
`mf800b-lcd,generic`; that only confirms the sysupgrade target.

Verify release files against the release `sha256sums` file. `flash.sh` requires
that record and refuses a missing or empty one. For a locally built
image set, generate an explicit manifest with:

```sh
python3 scripts/gen-local-manifest.py --board mf800b-lcd \
    --dir <build-dir> --out local-manifest.txt
```

then pass `--local-manifest local-manifest.txt`. A manifest verifies a locally
built firmware ZIP and the selected images. A loose `.mbn` folder is still
refused. Keep backups of the original device's stock and radio data private.

If a migration or radio restore stops partway, stop and preserve `./saved/` and
its `.migrate-in-progress` or `.restore-in-progress` marker. Do not delete the
marker, do not run `--refresh-backup`, and inspect the device and backup before
any manual recovery.

### Choose the right upgrade or reset

Two ways to update an OpenWrt device, plus a reset that is not an
update:

- OTA: LuCI **System → Firmware Upgrade** installs a newer published
  image for this board. The **Keep settings** box stays ticked to
  keep settings; untick it for a clean upgrade (`sysupgrade -n`).
- File upload: LuCI **System → Backup / Flash Firmware** accepts a
  downloaded `*-squashfs-sysupgrade.bin` file. The **Keep settings
  and retain the current configuration** box makes the same keep or
  wipe choice. Or run `sysupgrade <file>` by hand, with `-n` for a
  clean upgrade.
- Factory reset: restores factory defaults; this is not a firmware
  update.

Back up OpenWrt settings before upgrading, and never use
`sysupgrade -F` to override a board mismatch: a mismatch means the
wrong file.

Package reinstall is separate from firmware upgrades. From
`v25.12.7-r2` the shared rootfs includes the LCD and battery packages
and the shared feed publishes them for on-demand `apk add`.

### Use it day to day

Connect with a USB data cable: the board enumerates as CDC NCM and
LuCI is at `https://192.168.8.1`. See [HTTPS guidance](../HTTPS.md)
for the certificate, and set a root password first.

A blank display is not necessarily a dead router. The power button:

- short press (under 2 s) toggles the LCD
- double press reboots
- hold of 2 to under 4 s does nothing
- hold of 4 s or more requests poweroff while still held

With USB power still connected the board starts again after
poweroff, so unplug USB first if it must stay off. Plain `mf800b`
behaves differently: a long press on VBUS reboots cleanly.

LuCI pages: **System → LCD Dashboard** and
**Status → Battery & Charge Limit**. Fresh flashes default the
dashboard to `rgb` and `modern` icons, the backlight is binary, and
the idle timeout is 86,400 seconds. **Restore defaults** resets
dashboard preferences only; it does not reset the backlight policy
or router settings.

Battery defaults are 85 % stop and 80 % resume. The board has no
thermistor and no discrete status LEDs, so prefer LuCI charge
status over any LED instructions. The default dashboard can show
the Wi-Fi key, so hide it before posting screenshots.

### Recover without choosing the wrong reset path

Normal OpenWrt is at `https://192.168.8.1`. The two rescue
environments both use `192.168.10.1`, and they are not the same
thing:

- OpenWrt pre-init failsafe: `192.168.10.1`, entered by a single
  short press of the reset button within the first 7 seconds of
  boot. See [Failsafe](../Failsafe/README.md).
- p17 recovery image: also `192.168.10.1`, entered by holding the
  reset button at power-on; GPIO 23, active-low, is the bootloader
  recovery key. See [Recovery](../RECOVERY/README.md).

There is no status LED, so tell them apart by the USB device name:
failsafe presents as `OpenWrt Failsafe`, recovery as
`OpenWrt Recovery`. The historical "held through power-on" SSH
observation does not prove which environment booted, so check the
USB name before assuming. A five-second hold is a different action
again, not the bootloader recovery path: once OpenWrt has booted,
releasing the hold after the overlay mounts wipes settings (factory
reset). Holding the button at power-on enters bootloader recovery
instead. A recovery menu entry or partition is not evidence that a
bootable image is installed. Do not flash a recovery image for
another board. The default boot-count failover for this board targets
recovery (this board has a verified frozen recovery image).

### Troubleshoot LTE and prepare a report

Insert the SIM before boot. Attach and retry are tested; hot-swap
is not supported: this board has no `sim_hotplug` node for the
shared live-swap service. Check USB access, the SIM, carrier/APN
and modem status before recommending a reflash. APN guidance is
in [Custom SIM Carrier Installation](../../README.md#custom-sim-carrier-installation);
the board-specific retry sign-off is in [Sign-off status](#sign-off-status).

Optional settings one owner applied are listed under
[Post-flash user settings](#post-flash-user-settings).

For a report, include the board ID, image or revision and the
relevant state transitions, with identifiers, credentials, Wi-Fi
keys, backups and calibration data removed.

## Build identity and storage

- Build alias: `mf800b-lcd`
- OpenWrt device profile: `generic-mf800b-lcd`
- DTS: `msm8916-generic-mf800b-lcd` (patch 883)
- Board compatible: `mf800b-lcd,generic`
- eMMC: 7,634,944 sectors × 512 bytes (`GPT_TOT_SECTORS := 7634944`)
- Recovery partition: **yes** (`misc` + `recovery`)

## How the pins were established

Taken from the stock Android device tree (`boot.img` DTB, firmware
MF800-V4.3.7, panel node `jspider`) and confirmed on the live unit through
`/sys/kernel/debug/gpio` and a working stock status screen:

| Signal | Stock DT | Mainline node |
| --- | --- | --- |
| Bus | `spi@78b9000` (BLSP SPI5) native CS | `&blsp_spi5`, CS pad GPIO18 driven as GPIO |
| D/C | `jspider,dc-gpio` = TLMM 24 | `dc-gpios = <&tlmm 24 GPIO_ACTIVE_HIGH>` |
| RESET | `jspider,reset-gpio` = TLMM 25 | `reset-gpios = <&tlmm 25 GPIO_ACTIVE_HIGH>` |
| Backlight | `jspider,bkl-gpio` = TLMM 36 | `gpio-backlight` on GPIO36 |
| Panel enable | `jspider,external-gpio` = PMIC MPP2, active low | pinctrl `mpp2-en-state` |
| Panel size | 128x128, RGB565 | `sitronix,st7735s-128128-o32` |

The stock init sequence programs **CASET 0..127** and **RASET 32..159**, so the
visible window sits 32 GRAM rows below the top of the 132x162 controller
memory. That is a different module from the `mifid` board (offsets 2/1) and
from the `jz08c-v50` board (offsets 2/3), hence the dedicated
`sitronix,st7735s-128128-o32` panel variant in patch 884. The kernel driver
matches the stock MADCTL value `0xC8` (`MY|MX|BGR`) with `rotation = <0>` and
`.rgb = true`.

The dashboard has its own `colour_order` setting. Its `bgr` default swaps
red and blue in software, which reverses those colours on `mf800b-lcd`.
On a fresh flash, `94-lcd-colour-order` sets
`lcd-dashboard.main.colour_order='rgb'` and
`lcd-dashboard.main.icon_set='modern'` so the dashboard writes colours without
the swap and uses the 128x128 icon set. Restore defaults keeps both board
defaults.

## LCD dashboard

The panel runs `lcd-dashboard`, configured from **System → LCD Dashboard** or
`/etc/config/lcd-dashboard`:

- `icon_set` selects `classic` or `modern`; boards without a board-specific
  default keep `classic`
- `tile_rotate=1` cycles the four middle tiles through `tile_pages`, with pages
  separated by `;` and zones by `,` (up to four sources per page)
- `bottom_rotate=1` cycles the bottom band through `bottom_pages`, with up to
  two sources per page (for example `ssid,key;ip,custom1`)
- `rotate_interval` sets the seconds per page (default 10); each page list is
  limited to 255 bytes
- the `missed` source shows live call status and incoming calls; this modem
  firmware keeps no missed-call history
- when an unread SMS or active call source is hidden from the middle tiles, a
  high-contrast top-band plate shows `SMS <count>` or `CALL`; an active call
  takes priority over SMS. A text `top_left` label that would reach the plate
  is drawn at scale 1 and clipped to the space left of it

Rotating pages are off by default, so `tile1` to `tile4` and `bottom1` to
`bottom2` remain in use until enabled.

## Battery

- **Fitted pack: DC3650, 3.7 V nominal, 3650 mAh (13.505 Wh).**
- The stock firmware ships the generic `qrd_skui_4v35_2100mah` profile and
  charges to about 4.34 V. That profile does not match this cell; the DTS sets
  the charger to **4.2 V** and 3650 mAh instead.
- PM8916 linear charger, 1 A constant-charge current, 85 % charge limit from
  `luci-app-battery`.
- The gauge reports a stored OCV of 0 right after power-on. Patch 886 ignores
  a zero sample and uses the live voltage, so capacity no longer reads 0 % for
  the first three minutes and the charge limit engages immediately. This is a
  shared `pm8916-bms-vm` fix and changes only the first OCV timeout window:
  while `last_ocv` is zero, capacity comes from `vbat_now` and `VOLTAGE_OCV`
  returns no data; once a sample is stored, behaviour is unchanged. Other
  boards with this gauge hit the same three-minute 0 % window on cold boot.
- The OCV table tops out at 4.15 V while a charged cell reads higher, but
  `power_supply_ocv2cap_simple()` already returns the endpoint capacity
  outside the table; no core change is needed.
- A pack left over-charged by stock firmware (4.3 V or more) will read
  `Over voltage`; the charge limit keeps it off charge until the voltage
  falls below the 4.2 V design maximum. Charge voltage is 4.2 V, not 4.35 V.
- No battery thermistor is wired to the PMIC VADC on this PCB. The gauge
  reports no temperature (`-ENODATA`) and its thermal zone disables itself at
  boot; capacity uses the 25 C OCV table.

## Notes

- **No LEDs.** The stock `gpio-leds` node is `status = "disabled"`; GPIO24/25
  (stock `bat_red`/`bat_green`) are the panel D/C and RESET lines on this
  variant.
- **Panel supplies.** VDD 2.85 V on `pm8916_l17` and VDDIO 1.8 V on
  `pm8916_l6`, both held always-on in the DTS. This was the white-screen
  cause on the first live boot: the bootloader left `l17` on, the kernel then
  disabled the unclaimed rail, and the panel kept the boot text until the
  frame memory was lost.
- **Reset polarity.** The mainline `mipi_dbi_hw_reset()` ends with
  `gpiod_set_value(reset, 1)`. The DT therefore declares GPIO25
  `GPIO_ACTIVE_HIGH` so the pin ends physically high; with `GPIO_ACTIVE_LOW`
  it ends physically low and the panel stays in reset.
- **Panel init.** The module needs the vendor `jspider` frame-rate, power,
  VCOM and gamma values, not the generic ST7735R defaults; patch 885 selects
  them for the `-o32` variant.
- **Backlight levels.** GPIO36 is a 0/1 gpio-backlight, not the mifid board's
  0..8 PMIC sink. `lcd-control` now clamps its restore level to
  `max_brightness`, otherwise a restore writes 8, gets `EINVAL` and leaves
  the panel dark.
- Restart/failsafe button reuses the stock `key_reset` line (GPIO23, active
  low). The same line is the bootloader recovery key (see the owner guide);
  a press during OpenWrt's pre-init window is the failsafe path at
  `192.168.10.1`, which is a different path from holding the button at
  power-on.
- Single micro-SIM slot. GPIO12/112/114/119 are unclaimed; GPIO119 reads low
  on this unit and the modem still sees the SIM in slot 1, so the `sim*_en`
  hogs used on `mifid` are not needed here.

## Sign-off status

Verified on the live unit (2026-12-14; A2 hold and dashboard fixes re-verified
on 2026-12-15; fresh-flash colour order and icon set verified on 2026-12-17;
OpenWrt 25.12.6-r10, kernel 6.12.112):

- boot, USB NCM network and `/dev/ttyACM0` console
- Wi-Fi AP with WPA2 and client traffic
- LTE attach on a test SIM, IPv4 bearer, ping and HTTP through the router
- 128x128 panel: vendor init, offsets, framebuffer colour order, backlight,
  MPP2 output
- fresh flash set `colour_order=rgb` and `icon_set=modern` on first boot with
  no pending dashboard changes; the dashboard framebuffer showed the modern
  icons with the correct colour order
- the colour-order panel test showed red, green, blue, white and black in
  order, for five seconds each; the dashboard returned to its original
  settings after the test
- dashboard icon set and states captured from the live framebuffer on
  2026-12-17: classic and modern icons, SIM present and absent, client counts,
  active and idle traffic, charging, alert badges and rotated pages
- battery gauge, 85 % charge limit, 4.2 V charge voltage
- rescue entry: reset held through power-on landed on `192.168.10.1`
  and SSH answered, without identifying which rescue environment booted
- three cold boots bring LTE back in about a minute via
  `base-files/etc/init.d/modem-autoconnect` and netifd
- dashboard arrows and operator label fit the top band; `lcd-control` clamps
  the restore level to `max_brightness`
- 20 minute soak on the A2-fixed boot: 240 pings, 0 failures, 20/20 HTTP 200,
  no A2 assertion or crash at 27 minutes uptime; the `bam_dmux: SSR` lines in
  dmesg are the normal boot-time powerup sequence (the earlier kernel crashed
  at 790 s)
- modem recovers to connected within 20 s after a forced disable; the retry
  loop logs state changes
- recovery image boot-tested on 2026-12-15: boots the initramfs, SSH
  `root@192.168.10.1` answers on kernel 6.12.112, and a reboot returns to
  production with the settings intact

Open:

- longer term modem stability beyond the 20 minute soak

## Post-flash user settings

These are not in the image, and a fresh flash returns to the
defaults. They are one owner's optional settings, not required
defaults: DoH, disabling IPv6 and Wi-Fi tuning are examples only.

- `https-dns-proxy` (Quad9 DoH on 127.0.0.1:5053/5054, `force_dns_port=53`
  only), dnsmasq `noresolv=1` and IPv4-only `filter_aaaa=1`
- IPv6 off (lan/modem/stawan, dhcpv6/ra/ndp, ula_prefix, clat, odhcpd,
  `disable_ipv6=1`, plus a hotplug script that keeps `wwan0.disable_ipv6=1`)
- Wi-Fi country, channel and transmit power for the local regulatory domain
- `kernel.printk=1 4 1 7` in `/etc/sysctl.conf` to keep the boot log quiet on
  the panel console
- a carrier APN entry in `/etc/qcom-carrier-autocfg/custom-apns.tsv` when the
  carrier is not in the stock `apns.tsv`
- root password and SSH key
