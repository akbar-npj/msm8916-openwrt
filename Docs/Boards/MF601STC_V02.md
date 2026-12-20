# THWC MF601STC_V02

OpenWrt profile and hardware notes for the **THWC MF601STC_V02** 4G LTE battery
MiFi on the MF601 family PCB: MSM8916, 512 MB RAM, 4 GB eMMC, 3000 mAh pack,
WCN3620 Wi-Fi, and a 128x128 ST7735S LCD on SPI3.

## Build identity and storage

- Build alias: `mf601stc-v02`
- OpenWrt device profile: `generic-mf601stc-v02`
- DTS: `msm8916-generic-mf601stc-v02` (patch 889)
- Board compatible: `mf601stc-v02,generic`
- eMMC: 7,634,944 sectors × 512 bytes (`GPT_TOT_SECTORS := 7634944`)
- Recovery partition: **yes** (`misc` + `recovery`)

## Hardware wiring

| Signal | Wiring |
| --- | --- |
| LCD | ST7735S 128x128 on BLSP SPI3 (`&blsp_spi3`), 16 MHz |
| LCD control | CS GPIO10, D/C GPIO23, RESET GPIO25 (active-high) |
| Backlight | PM8916 LPG PWM (`pm8916_pwm`) + MPP4 current sink, `backlight-lcd` |
| Panel firmware | `/lib/firmware/st7735s-128128.bin`, `panel-mipi-dbi-spi` |
| Reset button | GPIO34, active-low |
| WPS button | GPIO107, active-low |
| SIM | 18 stock `gpio-leds` entries; SIM_EN (GPIO24) defaults on |
| Modem | `qcom,a2-pin` on `&bam_dmux` |
| eMMC | DDR52, `pm8916_l8` / `pm8916_l5` supplies |
| Battery | 3000 mAh pack; charger, BMS and charger extcon enabled |

## Board-specific and companion changes

- **Patch 801** adds `msm8916-generic-mf601stc-v02.dtb` to the qcom Makefile.
- **Patch 889** adds the board DTS, the 6 MiB `peripheral@8bd00000` `no-map`
  reserve, the battery OCV table, and the board keys/panel/backlight wiring.
- **Patch 891** zeroes the stack variable before each 16-bit bulk read in
  `pm8916_lbc` and `pm8916_bms_vm`, so charger and gauge probes are reliable.
- **Patch 892** removes the `st7735s-128128` SPI ID from `st7735r` so it does
  not claim the panel; `panel-mipi-dbi-spi` binds using the same compatible
  string and loads the firmware blob.
- **`wcn36xx-mf601`** sets `wcn36xx ra_start_rate=-1`. The WCN3620 firmware on
  this board rejects the default dynamic RA start rate, leaving no `wlan0`.
- **`lcd-dashboard`** supports 16bpp RGB565, flushes `panel-mipi-dbi` by writing
  the framebuffer back, and paints immediately at service start.
- **`95-lcd-control-mf601stc-v02`** sets the idle blank timeout to 86400 s.
- **`generate_firmware.sh` / lk2nd patch** define reset GPIO34 (active-low) as
  an EDL key: holding reset at power-on posts VOLUMEUP+VOLUMEDOWN and aboot
  enters EDL. The 3-strike recovery failover is unchanged.

## CPU OPP and interconnect

Shared patch 834 adds CPU interconnect paths and `opp-peak-kBps`. The QCOM ICC
provider's RPM/SMD path prevents boot on this board, so patch 889 disables
`&bimc`, `&pcnoc` and `&snoc` and removes both properties from CPU0..CPU3 and
the CPU OPP table. The shared `CONFIG_INTERCONNECT*` options stay enabled. CPR
and the 800 MHz cap remain enabled.

`CMDLINE` sets `maxcpus=1`: all four CPUs hit an unresolved memory corruption
on this board. `console=tty0` is omitted so fbcon cannot overwrite the LCD
dashboard.

## Sign-off status

The predecessor branch tested the same hardware with `maxcpus=1`: cpufreq
200/400/800 MHz, CPR, modem and Wi-Fi attach, 16bpp dashboard, battery gauge
and 85 % charge limit, with no oops during the soak. This branch folds in the
board-scoped ICC provider disable; that exact combination, the EDL key and the
final build are still to be verified on the unit.

## Post-flash notes

- Hold reset at power-on to enter EDL (VOLUMEUP+VOLUMEDOWN); recovery remains
  available with `reboot recovery` and the 3-strike failover.
- Wi-Fi country, channel and transmit power settings are per-deployment and are
  not in the image.
