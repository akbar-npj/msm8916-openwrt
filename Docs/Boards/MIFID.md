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
- 128x128 ST7735S SPI LCD with PM8916 MPP4 backlight (`lcd` profile); the
  panel window uses the mifid offsets (patch 878).
- Li-ion battery with PM8916 VM-BMS fuel gauge and linear charger (`battery`
  profile, 85 %/80 % charge limit from `luci-app-battery`).
- VoLTE/call-audio stack (`voice` profile): `ufi-voice`, `luci-app-ufi-voice`
  and the voice kernel stack (patch 873).
- SIM hot-swap line (`sim_hotplug`, GPIO114) and raw QMI tooling (`qmi_raw`).
- 17-partition GPT (`misc` + `recovery`); reset-to-EDL boot key GPIO102,
  active-low; recovery-partition failover target `recovery`; stock
  `sbl1`/`rpm` preserved.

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
