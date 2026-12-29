# In-Repo Kernel Modules

These `kmod-*` packages are defined in
[`msm89xx/modules.mk`](../../msm89xx/modules.mk) — they are the out-of-tree /
not-yet-upstream Qualcomm drivers the MSM8916 port needs. They are gated to
`@TARGET_msm89xx` and published to the signed APK feed like any other package.

| Package | Module(s) | Autoload | Purpose |
| :--- | :--- | :--- | :--- |
| `kmod-qcom-rproc` | `mdt_loader`, `qcom_common`, `qcom_pil_info` | ✅ | Qualcomm **remoteproc** support — loading firmware for the on-SoC remote processors. |
| `kmod-drm-panel-mipi-dbi` | `panel-mipi-dbi` | ✅ boot-stage (`modules-boot.d`) | Generic **MIPI DBI SPI panel** DRM driver, used by MF601's ST7735S panel firmware (`st7735s-128128.bin`). Kept as a module loaded in early preinit (~2.4 s) rather than built in, because the panel command firmware must be read from the mounted rootfs. |
| `kmod-video-qcom-venus` | `venus-core`, `venus-enc`, `venus-dec` | ✅ | Qualcomm **Venus** V4L2 hardware video encoder/decoder (with the MSM8916 Venus 1.8 firmware dependency). |
| `kmod-qcom-rproc-wcnss` | `qcom_wcnss_pil`, `wcnss_ctrl` | ✅ | **WCNSS** (Wi-Fi/BT Pronto core) remoteproc firmware loading and control. |
| `kmod-qcom-rproc-modem` | `qcom_q6v5`, `qcom_q6v5_mss` | ✅ | **Modem** (MPSS/Q6) remoteproc firmware loading and control. |
| `kmod-rpm-master-stats` | `rpm_master_stats` | ❌ manual | Per-subsystem **RPM sleep/wake counters** read from the RPM message RAM, exposed under `/sys/kernel/debug/qcom_rpm_master_stats/{APSS,MPSS,PRONTO}`. Ships no `MODULE_DEVICE_TABLE` (a debugging module), so load it with `modprobe rpm_master_stats`. Requires the `msm8916.dtsi` master-stats node (patch 824). |
| `kmod-rpmsg-wwan-ctrl` | `rpmsg_wwan_ctrl` | ✅ | **RPMSG WWAN Control** — exposes the modem control ports (AT, QMI) that use RPMSG. |
| `kmod-bam-dmux` | `qcom_bam_dmux` | ✅ | Qualcomm **BAM-DMUX** WWAN network driver — the `wwan0` data interface. This is the driver that carries the A2 pin and the many AP-side stability fixes (see [Docs/Modem Stability/](../Modem%20Stability/)). |
| `kmod-btqca` | `btqca` | ❌ dependency | Qualcomm **Bluetooth helper** routines (ROM patch / NVM download, BD address). Provides `qca_set_bdaddr_rome()`; no platform driver of its own, loaded as a dependency of `kmod-btqcomsmd`. |
| `kmod-btqcomsmd` | `btqcomsmd` | ✅ | **HCI over Qualcomm SMD** — bridges Bluetooth onto the WCNSS shared-memory channels. Binds to the `qcom,wcnss-bt` platform device created when the WCNSS remoteproc boots, so `wcnss.mdt` must be present. |
| `kmod-sched-bbr` | `tcp_bbr` | ✅ | Google's **BBR TCP congestion control** — model-based (measures bandwidth/RTT) instead of loss-based, so it avoids filling the carrier's buffers on LTE links. Listed in `DEFAULT_PACKAGES` (`msm89xx/Makefile`), so every board preinstalls and autoloads it. The kernel symbol stays `=m`: the module is an external `.ko` shipped in the image, **not** compiled into vmlinux. **BBR is the image's default congestion control**, not merely an available option: [`/etc/sysctl.d/10-bbr.conf`](../../msm89xx/base-files/etc/sysctl.d/10-bbr.conf) sets `net.ipv4.tcp_congestion_control=bbr` at boot (autoload runs at `START=10`, sysctl at `START=11`). Rationale, caveats and the A/B recipe: [**Docs/BBR_TCP_CONGESTION_CONTROL.md**](../BBR_TCP_CONGESTION_CONTROL.md). The module is built by the target kernel config (`CONFIG_TCP_CONG_BBR=m`); this package just ships it. |
| `kmod-sound-msm8916-voice` | `apr`, `q6core`, `q6afe*`, `q6adm`, `q6routing`, `q6asm*`, `q6voice*`, `snd-soc-bt-sco`, `snd-soc-apq8016-sbc` | ✅ | **MSM8916 call audio** stack: QDSP6 APR/voice services, internal Bluetooth SCO and the ASOC card used by `ufi-voice` on voice-capable boards (enabled per board manifest `voice` feature). |

> **Autoload** uses OpenWrt's `AutoProbe`, which writes a `modules.d` alias so the
> listed modules load at boot. Modules marked ❌ are intentionally left
> manual/dependency-loaded.

## Related

- [**README.md**](README.md) — the userspace packages.
- [**Docs/Patches/README.md**](../Patches/README.md) — the kernel patches that
  add the DT nodes and driver changes these modules depend on.
- [**Docs/Bluetooth/**](../Bluetooth/) — Bluetooth bring-up (uses `btqca` /
  `btqcomsmd`).
