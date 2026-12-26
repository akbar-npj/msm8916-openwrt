# SPDX-License-Identifier: GPL-2.0-only

define KernelPackage/qcom-rproc
  SUBMENU:=$(OTHER_MENU)
  TITLE:=Qualcomm remoteproc support
  DEPENDS:=@TARGET_msm89xx
  KCONFIG:=\
    CONFIG_QCOM_MDT_LOADER \
    CONFIG_QCOM_RPROC_COMMON \
    CONFIG_QCOM_PIL_INFO
  FILES:=\
    $(LINUX_DIR)/drivers/soc/qcom/mdt_loader.ko \
    $(LINUX_DIR)/drivers/remoteproc/qcom_common.ko \
    $(LINUX_DIR)/drivers/remoteproc/qcom_pil_info.ko
  AUTOLOAD:=$(call AutoProbe,mdt_loader qcom_common qcom_pil_info)
endef

define KernelPackage/qcom-rproc/description
Support for loading remoteprocs in some Qualcomm chipsets
endef

$(eval $(call KernelPackage,qcom-rproc))

define KernelPackage/drm-panel-mipi-dbi
  SUBMENU:=$(VIDEO_MENU)
  TITLE:=MIPI DBI panel driver (module, loads firmware from rootfs)
  DEPENDS:=@TARGET_msm89xx
  KCONFIG:=CONFIG_DRM_PANEL_MIPI_DBI=m
  FILES:=$(LINUX_DIR)/drivers/gpu/drm/tiny/panel-mipi-dbi.ko
  # Boot-stage module (modules-boot.d, loaded by preinit's kmodloader at
  # ~2.4 s) rather than the late /etc/modules.d pass (~14 s).  The rootfs is
  # already mounted there, so the driver can load its panel firmware and fb0
  # + fbcon text appear as early as possible.
  AUTOLOAD:=$(call AutoLoad,10,panel-mipi-dbi,1)
endef

define KernelPackage/drm-panel-mipi-dbi/description
  Generic panel-mipi-dbi-spi DRM driver.  Kept as a module because a
  built-in driver probes before the root filesystem is mounted and cannot
  load its panel command firmware (e.g. st7735s-128128.bin) from
  /lib/firmware.  It is loaded from /etc/modules-boot.d so it probes in
  early preinit (~2.4 s) instead of the late modules.d pass (~14 s), and
  /lib/preinit/06_lcd_early_logo paints a boot logo immediately after.
endef

$(eval $(call KernelPackage,drm-panel-mipi-dbi))

define KernelPackage/video-qcom-venus
  SUBMENU:=$(VIDEO_MENU)
  TITLE:=Qualcomm Venus video encoder/decoder
  DEPENDS:=@TARGET_msm89xx +kmod-qcom-rproc +kmod-video-core +kmod-video-mem2mem +kmod-video-dma-contig +qcom-venus-firmware
  KCONFIG:=CONFIG_MEDIA_PLATFORM_SUPPORT=y CONFIG_VIDEO_QCOM_VENUS
  FILES:=\
    $(LINUX_DIR)/drivers/media/platform/qcom/venus/venus-core.ko \
    $(LINUX_DIR)/drivers/media/platform/qcom/venus/venus-enc.ko \
    $(LINUX_DIR)/drivers/media/platform/qcom/venus/venus-dec.ko
  AUTOLOAD:=$(call AutoProbe,venus-core venus-enc venus-dec)
endef

define KernelPackage/video-qcom-venus/description
  V4L2 memory-to-memory hardware video encoding and decoding on Qualcomm
  SoCs. Includes the required MSM8916 Venus 1.8 firmware dependency.
endef

$(eval $(call KernelPackage,video-qcom-venus))

define KernelPackage/qcom-rproc-wcnss
  SUBMENU:=$(OTHER_MENU)
  TITLE:=Qualcomm WCNSS remoteproc support
  DEPENDS:=@TARGET_msm89xx +kmod-qcom-rproc
  KCONFIG:=\
    CONFIG_QCOM_WCNSS_PIL \
    CONFIG_QCOM_WCNSS_CTRL
  FILES:=\
    $(LINUX_DIR)/drivers/remoteproc/qcom_wcnss_pil.ko \
    $(LINUX_DIR)/drivers/soc/qcom/wcnss_ctrl.ko
  AUTOLOAD:=$(call AutoProbe,qcom_wcnss_pil wcnss_ctrl)
endef

define KernelPackage/qcom-rproc-wcnss/description
Firmware loading and control for the WCNSS remoteproc
endef

$(eval $(call KernelPackage,qcom-rproc-wcnss))

define KernelPackage/qcom-rproc-modem
  SUBMENU:=$(OTHER_MENU)
  TITLE:=Qualcomm modem remoteproc support
  DEPENDS:=@TARGET_msm89xx +kmod-qcom-rproc +kmod-wwan
  KCONFIG:=\
    CONFIG_QCOM_Q6V5_COMMON \
    CONFIG_QCOM_Q6V5_MSS
  FILES:=\
    $(LINUX_DIR)/drivers/remoteproc/qcom_q6v5.ko \
    $(LINUX_DIR)/drivers/remoteproc/qcom_q6v5_mss.ko
  AUTOLOAD:=$(call AutoProbe,qcom_q6v5 qcom_q6v5_mss)
endef

define KernelPackage/qcom-rproc-modem/description
Firmware loading and control for the modem remoteproc.
endef

$(eval $(call KernelPackage,qcom-rproc-modem))

define KernelPackage/rpm-master-stats
  SUBMENU:=$(OTHER_MENU)
  TITLE:=Qualcomm RPM master sleep statistics
  DEPENDS:=@TARGET_msm89xx
  KCONFIG:=CONFIG_QCOM_RPM_MASTER_STATS
  FILES:=$(LINUX_DIR)/drivers/soc/qcom/rpm_master_stats.ko
endef

define KernelPackage/rpm-master-stats/description
 Per-subsystem RPM sleep/wake counters read from the RPM message RAM,
 exposed as /sys/kernel/debug/qcom_rpm_master_stats/{APSS,MPSS,PRONTO}.

 Deliberately NOT autoloaded: the driver ships no MODULE_DEVICE_TABLE
 ("that's a debugging module, to be loaded manually only"), so load it
 with `modprobe rpm_master_stats` when you want the counters.

 Requires the msm8916.dtsi master-stats node (patch 824).
endef

$(eval $(call KernelPackage,rpm-master-stats))

define KernelPackage/rpmsg-wwan-ctrl
  SUBMENU:=$(NETWORK_DEVICES_MENU)
  TITLE:=RPMSG WWAN Control
  DEPENDS:=@LINUX_6_1||LINUX_6_6||LINUX_6_12 +kmod-wwan
  KCONFIG:=CONFIG_RPMSG_WWAN_CTRL
  FILES:=$(LINUX_DIR)/drivers/net/wwan/rpmsg_wwan_ctrl.ko
  AUTOLOAD:=$(call AutoProbe,rpmsg_wwan_ctrl)
endef

define KernelPackage/rpmsg-wwan-ctrl/description
 Driver for RPMSG WWAN Control
 This exposes all modem control ports like AT, QMI that use RPMSG
endef

$(eval $(call KernelPackage,rpmsg-wwan-ctrl))

define KernelPackage/bam-dmux
  SUBMENU:=$(NETWORK_DEVICES_MENU)
  TITLE:=Qualcomm BAM-DMUX WWAN network driver
  DEPENDS:=@TARGET_msm89xx +kmod-wwan +kmod-qcom-rproc
  KCONFIG:=CONFIG_QCOM_BAM_DMUX
  FILES:=$(LINUX_DIR)/drivers/net/wwan/qcom_bam_dmux.ko
  AUTOLOAD:=$(call AutoProbe,qcom_common qcom_bam_dmux)
endef

define KernelPackage/bam-dmux/description
  Kernel modules for Qualcomm BAM-DMUX WWAN interface
endef

$(eval $(call KernelPackage,bam-dmux))

define KernelPackage/btqca
  SUBMENU:=$(BLUETOOTH_MENU)
  TITLE:=Qualcomm Bluetooth firmware helper
  DEPENDS:=@TARGET_msm89xx +kmod-bluetooth
  KCONFIG:=CONFIG_BT_QCA
  FILES:=$(LINUX_DIR)/drivers/bluetooth/btqca.ko
endef

define KernelPackage/btqca/description
  Qualcomm Bluetooth helper routines (ROM patch / NVM download, BD address).

  Provides qca_set_bdaddr_rome(), used by the btqcomsmd SMD transport.
  Deliberately NOT autoloaded: it has no platform driver of its own and is
  loaded as a dependency of kmod-btqcomsmd.
endef

$(eval $(call KernelPackage,btqca))

define KernelPackage/btqcomsmd
  SUBMENU:=$(BLUETOOTH_MENU)
  TITLE:=Qualcomm SMD based HCI support
  DEPENDS:=@TARGET_msm89xx +kmod-bluetooth +kmod-btqca +kmod-qcom-rproc-wcnss
  KCONFIG:=CONFIG_BT_QCOMSMD
  FILES:=$(LINUX_DIR)/drivers/bluetooth/btqcomsmd.ko
  AUTOLOAD:=$(call AutoProbe,btqca btqcomsmd)
endef

define KernelPackage/btqcomsmd/description
  HCI over Qualcomm SMD, bridging Bluetooth onto the shared-memory
  channels of the WCNSS (Pronto/RIVA) core.

  Binds to the "qcom,wcnss-bt" platform device created when the WCNSS
  remoteproc boots, so the WCNSS firmware (wcnss.mdt) must be present.
endef

$(eval $(call KernelPackage,btqcomsmd))

define KernelPackage/sched-bbr
  SUBMENU:=$(NETWORK_SUPPORT_MENU)
  TITLE:=BBR TCP congestion control
  DEPENDS:=@TARGET_msm89xx
  KCONFIG:=CONFIG_TCP_CONG_BBR
  FILES:=$(LINUX_DIR)/net/ipv4/tcp_bbr.ko
  AUTOLOAD:=$(call AutoLoad,30,tcp_bbr)
endef

define KernelPackage/sched-bbr/description
  Google's BBR (Bottleneck Bandwidth and Round-trip propagation time) TCP
  congestion control.  Model-based instead of loss-based: it measures the
  link's bandwidth and RTT and paces packets to match, instead of filling
  buffers until they drop -- the usual cause of bufferbloat latency spikes
  on LTE bearers.

  The image makes BBR the default congestion control via
  /etc/sysctl.d/10-bbr.conf (net.ipv4.tcp_congestion_control=bbr), which
  applies at boot because tcp_bbr is autoloaded.  Override per-destination
  with `ip route change ... congctl bbr`.

  The module itself is already built by the target kernel config
  (CONFIG_TCP_CONG_BBR=m); this package only ships it in the feed.
endef

$(eval $(call KernelPackage,sched-bbr))

define KernelPackage/sound-msm8916-voice
  SUBMENU:=$(SOUND_MENU)
  TITLE:=MSM8916 call audio (QDSP6 voice, internal BT SCO)
  DEPENDS:=@TARGET_msm89xx +kmod-sound-soc-core
  KCONFIG:=\
    CONFIG_QCOM_APR \
    CONFIG_QCOM_PDR_HELPERS \
    CONFIG_QCOM_PDR_MSG \
    CONFIG_SND_SOC_QCOM \
    CONFIG_SND_SOC_APQ8016_SBC \
    CONFIG_SND_SOC_QDSP6 \
    CONFIG_SND_SOC_QDSP6_Q6VOICE \
    CONFIG_SND_SOC_BT_SCO
  FILES:=\
    $(LINUX_DIR)/drivers/soc/qcom/apr.ko \
    $(LINUX_DIR)/drivers/soc/qcom/pdr_interface.ko \
    $(LINUX_DIR)/drivers/soc/qcom/qcom_pdr_msg.ko \
    $(LINUX_DIR)/sound/soc/codecs/snd-soc-bt-sco.ko \
    $(LINUX_DIR)/sound/soc/qcom/snd-soc-qcom-common.ko \
    $(LINUX_DIR)/sound/soc/qcom/snd-soc-apq8016-sbc.ko \
    $(LINUX_DIR)/sound/soc/qcom/qdsp6/snd-q6dsp-common.ko \
    $(LINUX_DIR)/sound/soc/qcom/qdsp6/q6core.ko \
    $(LINUX_DIR)/sound/soc/qcom/qdsp6/q6afe.ko \
    $(LINUX_DIR)/sound/soc/qcom/qdsp6/q6afe-dai.ko \
    $(LINUX_DIR)/sound/soc/qcom/qdsp6/q6afe-clocks.ko \
    $(LINUX_DIR)/sound/soc/qcom/qdsp6/q6adm.ko \
    $(LINUX_DIR)/sound/soc/qcom/qdsp6/q6routing.ko \
    $(LINUX_DIR)/sound/soc/qcom/qdsp6/q6asm.ko \
    $(LINUX_DIR)/sound/soc/qcom/qdsp6/q6asm-dai.ko \
    $(LINUX_DIR)/sound/soc/qcom/qdsp6/q6voice-common.ko \
    $(LINUX_DIR)/sound/soc/qcom/qdsp6/q6mvm.ko \
    $(LINUX_DIR)/sound/soc/qcom/qdsp6/q6cvs.ko \
    $(LINUX_DIR)/sound/soc/qcom/qdsp6/q6cvp.ko \
    $(LINUX_DIR)/sound/soc/qcom/qdsp6/q6voice.ko \
    $(LINUX_DIR)/sound/soc/qcom/qdsp6/q6voice-dai.ko
  AUTOLOAD:=$(call AutoProbe,apr q6core q6afe q6afe-dai q6afe-clocks q6adm q6routing q6asm q6asm-dai q6voice-common q6mvm q6cvs q6cvp q6voice-dai snd-soc-bt-sco snd-soc-apq8016-sbc)
endef

define KernelPackage/sound-msm8916-voice/description
 Call audio for MSM8916 sticks: the QDSP6 services of the modem firmware
 (APR), q6voice with the internal BT SCO link of WCNSS, and the in-call
 record taps / in-call playback for host-side audio (msm8916-ufi-voice.dtsi).
endef

$(eval $(call KernelPackage,sound-msm8916-voice))
