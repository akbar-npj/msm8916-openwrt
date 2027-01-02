# MIFID / HM-MIFIB-V18

| Item | Value |
| :--- | :--- |
| Board target | `mifid` |
| Device profile | `generic-mifid` |
| Model | HM-MIFIB-V18 |
| DTS compatible | `mifid,generic` |
| Board manifest | [`msm89xx/boards/mifid.json`](../../msm89xx/boards/mifid.json) |
| DTS patch | `877-arm64-dts-qcom-add-msm8916-generic-mifid.patch` |

## Hardware and features

- MSM8916 / 512 MB RAM / 4 GB eMMC.
- 128x128 ST7735S SPI LCD with PM8916 MPP4 backlight; the panel window uses
  the mifid offsets (patch 878). `ufi-lcd` drives it (`ufi_lcd` profile, see
  below); the board has no `lcd` feature, so `lcd-dashboard` stays inert.
- Li-ion battery with PM8916 VM-BMS fuel gauge and linear charger (`battery`
  profile, 85 %/80 % charge limit from `luci-app-battery`).
- VoLTE/call-audio stack (`voice` profile): `ufi-voice`, `luci-app-ufi-voice`
  and the voice kernel stack (patch 873).
- SIM hot-swap line (`sim_hotplug`, GPIO114) and raw QMI tooling (`qmi_raw`).
- 17-partition GPT (`misc` + `recovery`); reset-to-EDL boot key GPIO102,
  active-low; recovery-partition failover target `recovery`; stock
  `sbl1`/`rpm` preserved.

## Screen: ufi-lcd

The LCD runs [`ufi-lcd`](../../packages/ufi-lcd/): its splash from preinit,
a boot animation from S00, and from S97 the dashboards, the call screen
(`/tmp/ufivoice/call.json` from `ufi-voiced`) and SMS pop-ups (SIP `MESSAGE`
from `ufi-sms` on `127.0.0.1:5071`). The power key pages through the
dashboards. The board profile has `ufi_lcd` and no `lcd`, so
`06_lcd_early_logo` and `lcd-dashboard` stay inert even though the shared
rootfs carries them.

While it runs, `ufi-lcd` stops and disables `lcd-logo`, `lcd-dashboard`,
`lcd-control`, `pwrkey-monitor` and `lcd-reader` and notes which of them it
disabled in `/etc/ufi-lcd.held`. **System, UFI LCD, "Enable ufi-lcd"**
(`ufi-lcd.main.enabled`) switches it off; that enables and starts those
services again (power-key handling comes back) and leaves the panel dark.

It needs the 32 bpp, 128-pixel framebuffer of the ST7735S panel; on a unit
where `/dev/fb0` is anything else it does nothing.

## GC9107 panel variant

Some HM-MIFIB-V18 units carry a **GC9107** panel instead of the ST7735S. Seen on
a HiMi/Himilink-branded unit (stock firmware `HMIFI_X4S1U2W2_AM_V03_0105`,
Android 4.4.4, same 7,634,944-sector eMMC as `mifid`).

**Symptom with the shipped `sitronix,st7735s-128128` node:** only a horizontal
band of the screen is drawn (about rows 64-95, full width), with red and blue
swapped and the picture upside down.

**How to tell the variants apart before flashing:** look at the panel node with
`qcom,cont-splash-enabled` in the stock DTB. On this unit that is
`qcom,mdss_spi_gc9107_128128_cmd`; the `st7735s_128128` node is also present but
carries placeholder values and no continuous splash.

**What works:** the in-tree `panel-mipi-dbi-spi` driver, with no kernel rebuild.
Compared with patch 877, the `panel@0` node becomes:

```dts
panel@0 {
	compatible = "gc9107-128128", "panel-mipi-dbi-spi";
	write-only;
	width-mm = <26>;
	height-mm = <26>;
	/* reg, spi-max-frequency, reset-gpios, dc-gpios, backlight and
	 * pinctrl stay as in patch 877; "rotation" is removed. */

	panel-timing {
		hactive = <128>;
		vactive = <128>;
		hback-porch = <0>;
		vback-porch = <0>;
		clock-frequency = <0>;
		hfront-porch = <0>;
		hsync-len = <0>;
		vfront-porch = <0>;
		vsync-len = <0>;
	};
};
```

The init sequence, taken from the stock DTB, goes in
`/lib/firmware/gc9107-128128.bin` (118 bytes, `MIPI DBI` format version 1).
This recreates it byte for byte:

```sh
python3 - <<'EOF'
init = """
fe ef b0:c0 b2:2f b3:03 b6:19 b7:01 ac:c8 ab:07 b4:04 a8:0c 3a:05 b8:08
e8:20 e9:44 ea:44 eb:b0 c6:3d c7:10
f0:0f202535263f306026030009131a
f1:00287f39a50f30600005010f0f1f
f4:0000ff 11 +120 29 +20
""".split()
out = b"MIPI DBI" + bytes(7) + b"\x01"
for item in init:
    if item[0] == "+":                       # delay in ms
        out += bytes([0, 1, int(item[1:])])
        continue
    cmd, _, arg = item.partition(":")
    arg = bytes.fromhex(arg)
    out += bytes([int(cmd, 16), len(arg)]) + arg
open("gc9107-128128.bin", "wb").write(out)
EOF
```

The driver is built in, so it probes before the overlay is mounted and fails
with `-2` when the blob only lives there. Either ship the blob in the image, or
bind the device again early in boot:

```sh
[ -e /dev/fb0 ] || echo spi0.0 > /sys/bus/spi/drivers/panel-mipi-dbi-spi/bind
```

Tested on one unit: picture, colours and orientation are correct and the setup
survives reboots. Only the `boot` partition was rewritten.

## Verification status

- Listed as a supported board since the initial MIFIB/MIFID port and included
  in the shared-rootfs build.
- `recovery-mifid.img` is one of the frozen recovery assets; verify the release
  asset hashes in [`msm89xx/recovery/README.md`](../../msm89xx/recovery/README.md).
- Hardware bring-up notes for the related HM-MIFIB-V18 variant are in
  [MF601STC_V02.md](MF601STC_V02.md); MF601 is a second V18 hardware variant,
  not the MIFID board.

## Related documentation

- [Battery and charge limit](../BATTERY.md)
- [VoLTE guide](../Modem%20Stability/221_VOLTE_GUIDE.md)
- [Recovery layout](../RECOVERY/README.md)
- [Adding a device board](../ADDING_A_DEVICE_BOARD.md)
