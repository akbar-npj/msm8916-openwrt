# UFI001B

This page records the OpenWrt profile and hardware validation for the
**UFI001B** MSM8916 modem stick. It is the *reference* board the other profiles
are baselined against. The **UFI001C_MB_V01** board shares the same profile
and DTS (`thwc,ufi001c` is a secondary compatible; see issue #126). Its modem
is a V2.0 revision; the board now carries the same driver-managed
**`qcom,a2-pin` A2 power-rail hold** as the other boards (patch 806).

## Build identity and storage

- Build alias: `ufi001b`
- OpenWrt device profile: `generic-ufi001b`
- DTS: `msm8916-generic-ufi001b`
- `SUPPORTED_DEVICES`: `ufi001b,250605v0s`, `thwc,ufi001c`
- eMMC: 7,569,408 sectors × 512 bytes (4 GB class)
- GPT total sectors: 7,569,408
- Recovery partition: **no** (15-partition layout)
- Ramoops: yes (`ramoops@8db00000`, 1 MiB)

## LEDs

| GPIO | Function | Note |
| ---: | :------- | :--- |
| 22 | `power` (red) | default **on** — modem/subsystem health |
| 21 | `wan` (green) | 4G / internet activity |
| 20 | `wlan` (blue) | Wi-Fi AP activity |

## Reset / failsafe button

- GPIO **37**, **active-high, pull-down** (same wiring as HMUF02-V5).
- Short press in first 7 s → failsafe; 5 s hold → factory reset.
- Verified on hardware? **Not yet** — declared active-high/pull-down but
  unconfirmed. Serial `f` key is the fallback.

## SIM

The board patch defines the SIM routing lines as an `&mpss` pinctrl state
(matching mainline `msm8916-thwc-ufi001c`):

| GPIO | Line | State |
| ---: | :--- | :--- |
| 0 | `ESIM_SEL` | low |
| 1 | `SIM_EN` | low |
| 2 | `SIM_SEL` | **high** (physical SIM selected) |
| 3 | `ESIM2_SEL` | low |
| 68 | (aux LTE GPIO) | low (hog) |

`SIM_SEL` (GPIO 2) **must be high** on UFI001B/UFI001C. Driving it low selects
no card and leaves the modem at `sim-missing` with ModemManager reporting
`GW primary session index unknown` (issue #126).

Physical SIM hot-swap (`sim_hotplug`) is **untested** — no `sim-presence`
node is exposed. See [SIM Hot-Swap](../SIM_HOT_SWAP.md).

## Profile feature selection

Follows the common baseline:

- failsafe (button, unverified)
- Bluetooth
- WPA3-SAE and multi-SSID
- CPU CPR and the 800 MHz cap
- **`qcom,a2-pin` modem A2 hold** — keeps the modem BAM power domain pinned on
  through `qcom_bam_dmux` (patch 806, enabled 2026-12-27)

Leaves out the HMUF02-V5 thermal maps, `qcom-time-daemon`, and the recovery
partition. It is **not** an `ap_ims` board: the modem's native IMS stack is
used, so only the early `ims` WDS profile setup is enabled and the AP-side
`imsdcm`/`ims-profile-watch` services stay off even if an old config has
`ufivoice.main.volte=1`.

## Notes

The UFI001B shares the RF/transceiver layout with the stock MSM8916 MTP; unlike
the HMU05/HMUF02 line it is **not** an RF transplant candidate. See
[Modem Stability](../Modem%20Stability/README.md) in the wiki.
