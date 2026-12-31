# UFI001C

This page records the OpenWrt profile and hardware notes for the
**UFI001C_MB_V01** MSM8916 modem stick (including boards silkscreened
`UFI001C_MB_V01`, firmware revision `UFI001CT`).  It follows the same package
and feature baseline as [UFI001B](UFI001B.md) and uses the upstream mainline
device tree published for the board (`thwc,ufi001c`).

## Build identity and storage

- Build alias: `ufi001c`
- OpenWrt device profile: `generic-ufi001c`
- DTS: `msm8916-thwc-ufi001c` (upstream `msm8916-thwc-ufi001c.dts`, extended by patch 899)
- `SUPPORTED_DEVICES`: `thwc,ufi001c`
- Stock Android/Linux model: `ufi-001c/ufi-001b 4G Modem Stick`
- eMMC: 7,569,408 sectors × 512 bytes (4 GB class)
- GPT total sectors: 7,569,408
- Recovery partition: **no** (15-partition layout)
- Ramoops: yes (`ramoops@8db00000`, 1 MiB, added by patch 899)

The mainline DTS provides the reset key (GPIO 37, active-high, pull-down) and
the three LEDs (red GPIO 22, green GPIO 21, blue GPIO 20).  Patch 899 adds the
project's UFI001B-equivalent extras: ramoops, the `qcom,a2-pin` A2 rail hold,
the LED role mapping (green WAN, blue WLAN), and the GPIO68 aux-LTE hog.

## SIM

The upstream UFI001C SIM pinctrl on `&mpss` selects the external physical SIM
slot:

| GPIO | Line | State |
| ---: | :--- | :--- |
| 0 | `ESIM_SEL` | low |
| 1 | `SIM_EN` | low |
| 2 | `SIM_SEL` | **high** (physical SIM selected) |
| 3 | `ESIM2_SEL` | low |
| 68 | `4G_L3` | low (hog, patch 899) |

This is the same electrical setup as [UFI001B](UFI001B.md); `SIM_SEL` GPIO 2
must be high for ModemManager to see either physical card.  The reporter of
issue #126 had both MegaFon SIMs fail with `sim-missing` and
`GW primary session index unknown` because the old UFI001B image drove GPIO2
low.  A UFI001C unit should flash the `ufi001c` image; a UFI001B image updated
with the GPIO2-high fix also selects the physical slot.

Physical SIM hot-swap (`sim_hotplug`) is **untested** — no `sim-presence` node
is exposed.

## Profile feature selection

Same baseline as UFI001B:

- failsafe (button, unverified on this variant)
- Bluetooth
- WPA3-SAE and multi-SSID
- CPU CPR and the 800 MHz cap
- `qcom,a2-pin` modem A2 hold

The profile leaves out HMUF02-V5 thermal maps, `qcom-time-daemon`, and the
recovery partition.  It is **not** an `ap_ims` board: the modem's native IMS
stack is used, and the shared rootfs gates the AP-side IMS services off.

## Notes

- The stock DTB and mainline source: `arch/arm64/boot/dts/qcom/msm8916-thwc-ufi001c.dts`
  (mainline since v6.3; compatible `thwc,ufi001c`, `qcom,msm8916`).
- The UFI001C shares the RF/transceiver layout with the stock MSM8916 MTP, not
  the HMU05/HMUF02 RF transplant line.  See
  [Modem Stability](../Modem%20Stability/README.md).
