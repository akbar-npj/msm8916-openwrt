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
| Backlight | PM8916 MPP4 current sink via `qcom,pm8916-mpp-led` + `led-backlight`, `backlight-lcd` (same as MIFID) |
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
- **`95-lcd-control-mf601stc-v02`** sets the idle blank timeout to 45 s.
- **`generate_firmware.sh` / lk2nd patch** define reset GPIO34 (active-low) as
  an EDL key: holding reset at power-on posts VOLUMEUP+VOLUMEDOWN and aboot
  enters EDL. The 3-strike recovery failover is unchanged.
- **Power button** uses the shared `pwrkey-monitor` and `/etc/rc.button/power`
  handler. A single short press toggles the LCD, two short presses within
  800 ms reboot, and a hold of 4 s powers off.
- **VoLTE and call audio** are enabled through `kmod-sound-msm8916-voice`,
  `ufi-voice`, `ufi-voice-asterisk`, `qmi-raw` and `luci-app-ufi-voice`, with
  the default `ufivoice.main.volte='1'`, `mode='both'` and `session='auto'`.
  The MF601 DTS includes `msm8916-ufi-voice.dtsi`, so the `msm8916voice`
  QDSP6 sound card (in-call record/playback and internal BT SCO) probes at
  boot. `imsdcm`, `ims-profile`, `ufi-voiced` and Asterisk are enabled by the
  package init scripts.
- **Patch 893** uses `dev_err_probe()` for OPP power-domain attach and OPP
  config errors. `qcom-cpufreq-nvmem` probes before `qcom-cpr` registers its
  power domain, so the expected `-EPROBE_DEFER` retry no longer logs
  `Couldn't attach to pm_domain: -517` or `Failed to set OPP config`.

## CPU OPP and interconnect

Shared patch 834 adds CPU interconnect paths and `opp-peak-kBps`. The QCOM ICC
provider's RPM/SMD path prevents boot on this board, so patch 889 disables
`&bimc`, `&pcnoc` and `&snoc` and removes both properties from CPU0..CPU3 and
the CPU OPP table. The shared `CONFIG_INTERCONNECT*` options stay enabled. CPR
and the 800 MHz cap remain enabled.

`CMDLINE` keeps all four CPUs online: the 4-core boot was tested on the unit
with CPUs 0-3 online at 200/400/800 MHz. `console=tty0` is omitted so fbcon
cannot overwrite the LCD dashboard.

## Sign-off status (2026-12-21 recovery build)

After the bootloop was traced to the `maxcpus=1` SMP workaround (not the
backlight change), the CMDLINE was restored to all four CPUs and the images
were rebuilt with `./build.sh rebuild mf601stc-v02` and re-flashed via
fastboot. The unit came up clean and the following were verified on the
running device (LAN `192.168.1.1`):

- **4 CPUs online** — `dmesg` reports `smp: Brought up 1 node, 4 CPUs`;
  the boot image CMDLINE is
  `earlycon console=ttyMSM0,115200 root=/dev/mmcblk0p14 rootfstype=squashfs
  rootwait` with no `maxcpus`.
- **No OPP error** — the `cpu0: Failed to set OPP config` / `-EPROBE_DEFER`
  messages are gone from `dmesg` (patch 893). Only an unrelated
  `psci: [Firmware Bug]: failed to set PC mode: -3` line remains.
- **45 s idle blank** — `logread` shows `lcd-control: idle 45s - blanking
  LCD` firing on schedule; `backlight-lcd` present, `bl_power` toggles.
- **Power button** — `logread` shows `pwrkey-monitor: press detected` /
  `released after 0 s`; single-press LCD toggle, 800 ms double-press reboot
  and 4 s hold power-off are wired in `/etc/rc.button/power` + `lcd-control`.
- **Services up** — `pwrkey-monitor` and `lcd-control` both report running;
  `uci lcd-control.general.timeout='45'`.

The build also surfaced and fixed an OOM bug: `build.sh` used `-j$(nproc)+1`,
which OOM-killed gcc mid-compile on the 7 GB builder and surfaced as missing
`.o` link errors; it now uses `-j$(nproc)`. Committed as `c41f563b` on
`test/mf601-board`.

## Prior sign-off (pre-recovery)

The branch was tested on the unit with all four CPUs online: cpufreq
200/400/800 MHz, CPR, modem and Wi-Fi attach, 16bpp dashboard, battery gauge
and 85 % charge limit. The 4-core boot stayed up for about 11 minutes with 60/60
health samples and no oops, BUG or warning. The final build was flashed and
verified on the unit: the 45 s idle blank fired, a simulated short press
toggled brightness 8 <-> 0, dmesg had no OPP defer messages, and the
`msm8916voice` sound card probed with the QDSP6 voice mixers. `volte-setup`
wrote `IMS_enable=01`, `ims_hybrid_enable=01` and `voice_domain_pref=03`; the
modem EFS on this unit still lacks `qp_ims_reg_config` and `ims_operation_mode`,
so IMS registration and a real VoLTE call are not verified yet. The EDL key is
still to be verified.

## Post-flash notes

- Hold reset at power-on to enter EDL (VOLUMEUP+VOLUMEDOWN); recovery remains
  available with `reboot recovery` and the 3-strike failover.
- Wi-Fi country, channel and transmit power settings are per-deployment and are
  not in the image.
