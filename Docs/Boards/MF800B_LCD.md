# MF800B-LCD (H807 Pro, MF800B-E)

OpenWrt profile and hardware notes for the **MF800B-LCD** 4G LTE battery MiFi:
an MF800B / H807 Pro variant on the HM-MIFIB-V18 PCB with a 128x128 SPI LCD
and no discrete status LEDs.

## Build identity and storage

- Build alias: `mf800b-lcd`
- OpenWrt device profile: `generic-mf800b-lcd`
- DTS: `msm8916-generic-mf800b-lcd` (patch 883)
- Board compatible: `mf800b-lcd,generic`
- eMMC: 7,634,944 sectors × 512 bytes (`GPT_TOT_SECTORS := 7634944`)
- Recovery partition: **yes** (`misc` + `recovery`)

## How the pins were established

Taken from the stock Android device tree (`boot.img` DTB, firmware
MF800-V4.3.7, panel node `jspider`), not guessed:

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
`sitronix,st7735s-128128-o32` panel variant in patch 884. The stock MADCTL is
0xC8 (MY|MX|BGR), which matches the driver with `rotation = <0>` and
`.rgb = true`; no `colour_order` override is needed.

## Battery

- Stock profile: `qrd_skui_4v35_2100mah`
- 2100 mAh, 4.35 V maximum charge voltage
- PM8916 linear charger + voltage-mode fuel gauge, 85 % charge limit from
  `luci-app-battery`

## Notes

- **No LEDs.** The stock `gpio-leds` node is `status = "disabled"`; GPIO24/25
  (stock `bat_red`/`bat_green`) are the panel D/C and RESET lines on this
  variant.
- Restart/failsafe button reuses the stock `key_reset` line (GPIO23, active
  low). Bias is unverified; a single tap in the first 7 s should enter failsafe
  at `192.168.10.1`.
- Single micro-SIM slot. The stock DT exposes no `sim*_en` lines; if the modem
  reports `sim-missing` after a flash, probe GPIO119 / GPIO112 as on `mifid`.
- Panel supplies are assumed to come from always-on rails, as on the
  HM-MIFIB-V18 reference design.

## Sign-off status

Draft. Verified from stock firmware: SoC (MSM8916), eMMC size, battery profile,
keys, panel and bus wiring. **Not yet booted on hardware.** Open before it
leaves draft:

- boot + USB console, LTE attach and Wi-Fi AP on a real unit
- panel bring-up: offsets, colour order, backlight, MPP2 enable polarity
- restart button / failsafe window
- SIM detection without `sim*_en` hogs
