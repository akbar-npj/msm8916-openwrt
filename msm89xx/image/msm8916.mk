# SPDX-License-Identifier: GPL-2.0-only

ifeq ($(SUBTARGET),msm8916)

# Shared-rootfs build: one rootfs image for the whole release.  The per-device
# boot and sysupgrade images are still generated (their extlinux bootfs carries
# the board-id/cmdline selection), but a per-device -squashfs-system.img would
# only duplicate the same squashfs with different metadata.  Emit one shared
# image whose metadata accepts every board, and make install-images build it.
ifeq ($(SHARED_ROOTFS),1)
SHARED_ROOTFS_IMAGE := $(BIN_DIR)/$(IMG_PREFIX)-shared-squashfs-system.img
# Recursive assignment: STICK_SUPPORTED_DEVICES is emitted by the generated
# device blocks at the bottom of this file, after this target declaration.
$(SHARED_ROOTFS_IMAGE): SUPPORTED_DEVICES = $(STICK_SUPPORTED_DEVICES)
$(SHARED_ROOTFS_IMAGE): DEVICE_NAME := shared-rootfs
$(SHARED_ROOTFS_IMAGE): $(KDIR)/root.squashfs FORCE
	@mkdir -p $(BIN_DIR)
	@rm -f $@ $@.sha256sum $@.sig $@.ucert
	cat $(KDIR)/root.squashfs > $@
	echo $(call metadata_json) | fwtool -I - $@
	sha256sum "$@" | cut -d" " -f1 > "$@.sha256sum"
	[ ! -s "$(BUILD_KEY)" -o ! -s "$(BUILD_KEY).ucert" -o ! -s "$@" ] || { \
		cp "$(BUILD_KEY).ucert" "$@.ucert" ;\
		usign -S -m "$@" -s "$(BUILD_KEY)" -x "$@.sig" ;\
		ucert -A -c "$@.ucert" -x "$@.sig" ;\
		fwtool -S "$@.ucert" "$@" ;\
	}
endif

# Custom per-device variables MUST be declared here.  `Device/Export` turns each
# one into a target-specific variable, but it runs after every device has been
# evaluated - so an undeclared variable is just a plain global and every device
# ends up with the value of whichever device assigned one LAST.  That is how
# hmuf02v5 silently got the mf800b/mifib-v12 `GPT_RECOVERY=1` layout.
DEVICE_VARS += GPT_TOT_SECTORS GPT_RECOVERY

define Build/generate-squashfs-gpt
	chmod +x $(TOPDIR)/target/linux/$(BOARD)/image/generate_squashfs_gpt.sh
	TOT_SECTORS="$(GPT_TOT_SECTORS)" RECOVERY="$(GPT_RECOVERY)" \
	$(TOPDIR)/target/linux/$(BOARD)/image/generate_squashfs_gpt.sh $@
endef

# Same generator, size given as an argument.  Every board ships a second table
# for the smaller eMMC population: the sticks come with 7,569,408 / 7,634,944 /
# 7,405,568 sectors, and some uz801v3 units report 7,400,000 (#173), so which
# one a unit has is only known at flash time.  flash.sh picks the board's own
# table when it fits the medium and the largest one that fits otherwise (#103);
# on a large unit the extra files are simply unused.
define Build/generate-squashfs-gpt-size
	chmod +x $(TOPDIR)/target/linux/$(BOARD)/image/generate_squashfs_gpt.sh
	TOT_SECTORS="$(1)" RECOVERY="$(GPT_RECOVERY)" \
	$(TOPDIR)/target/linux/$(BOARD)/image/generate_squashfs_gpt.sh $@
endef

define Build/install-flasher
	$(CP) $(TOPDIR)/target/linux/$(BOARD)/image/flash.sh $@
	chmod +x $@
endef

define Build/generate-firmware
	chmod +x $(TOPDIR)/target/linux/$(BOARD)/image/generate_firmware.sh
	TOPDIR="$(TOPDIR)" \
	$(TOPDIR)/target/linux/$(BOARD)/image/generate_firmware.sh $@
endef

# Extlinux boot partition: one gzip kernel, every board DTB under /dtbs/qcom,
# an extlinux.conf using fdtdir, and /extlinux/board-id identifying this
# build's board.  lk2nd selects the DTB at boot from the board-id (or
# auto-detection) and applies the board-specific cmdline from its control DTB.
define Build/generate-bootfs
	chmod +x $(TOPDIR)/target/linux/$(BOARD)/image/generate_bootfs.sh
	$(TOPDIR)/target/linux/$(BOARD)/image/generate_bootfs.sh \
		--root "$(TOPDIR)/.." \
		--out "$@" \
		--board "$(DEVICE_NAME)" \
		--kernel "$(IMAGE_KERNEL)" \
		--dtb-dir "$(KDIR)" \
		$(foreach dts,$(STICK_BOOT_DTS),--dts $(dts))
endef

define Device/msm8916
	SOC := msm8916
	# 4 GB eMMC fitted to the modem sticks; override per device when it differs.
	GPT_TOT_SECTORS := 7569408
	# Reset per device.  GPT_RECOVERY is NOT in OpenWrt's DEVICE_VARS, so it
	# is a plain global: without this default it leaks from the first device
	# that sets it to 1 into every device evaluated afterwards (observed:
	# hmuf02v5 silently got misc+recovery even though it never asks for them).
	GPT_RECOVERY := 0
	CMDLINE := "earlycon console=tty0 console=ttyMSM0,115200 root=/dev/mmcblk0p14 rootfstype=squashfs rootwait"
	KERNEL := kernel-bin | gzip
	IMAGE/boot.img := generate-bootfs | append-metadata
	FEATURES := squashfs
	IMAGE/system.img := append-rootfs | append-metadata
	IMAGE/sysupgrade.bin := generate-bootfs | sysupgrade-tar kernel=$$$$@ | append-metadata
	ARTIFACTS := squashfs-gpt_both0.bin squashfs-gpt-7405568.bin flash.sh firmware.zip
	ARTIFACT/squashfs-gpt_both0.bin := generate-squashfs-gpt
	ARTIFACT/squashfs-gpt-7405568.bin := generate-squashfs-gpt-size 7405568
	ARTIFACT/flash.sh := install-flasher
	ARTIFACT/firmware.zip := generate-firmware
endef

# BEGIN generated device blocks (scripts/board-profiles.py)
STICK_BOOT_DTS := msm8916-generic-hmuf02v5 msm8916-generic-jz0145 msm8916-generic-jz02 msm8916-generic-jz08c-v50 msm8916-generic-mf601stc-v02 msm8916-generic-mf800b msm8916-generic-mf800b-lcd msm8916-generic-mifib-v12 msm8916-generic-mifid msm8916-generic-uf02 msm8916-generic-uf896 msm8916-generic-ufi001b msm8916-generic-ufi003_mb_v02 msm8916-yiming-uz801v3

STICK_SUPPORTED_DEVICES := hmuf02v5,250605v0s hmu05,250605v0s jz0145,v33 jz02,generic jz08c-v50,generic mf601stc-v02,generic mf800b,generic mf800b-lcd,generic mifib-v12,generic mifid,generic uf02,250605v0s uf896,v1.1 ufi001b,250605v0s ufi003,mb-v02 yiming,uz801-v3

$(foreach dts,$(STICK_BOOT_DTS),$(eval $(call Device/Build/dtb,$(dts),$(DTS_DIR)/qcom,$(dts))))

define Device/generic-hmuf02v5
	$(Device/msm8916)
	# Real eMMC confirmed from the stock Android GPT: 0x748000 sectors
	# (userdata fills to 0xE8FFBE00 of 0xE9000000). The 7569408 default
	# leaves 32 MiB unused and puts the backup GPT header off the disk end.
	# Recovery partition enabled for testing on the safe board (EDL push
	# button + batteryless, so a bad failover is always recoverable).  The
	# button paths are unchanged: power-on -> EDL, 7 s window -> failsafe,
	# 5 s hold -> factory reset.  Remove this line to go back to 15
	# partitions and reclaim ~17 MB of rootfs_data.
	DEVICE_VENDOR := Generic
	DEVICE_MODEL := HMUF02-V5
	DEVICE_DTS := msm8916-generic-hmuf02v5
	SUPPORTED_DEVICES := hmuf02v5,250605v0s hmu05,250605v0s
	FILESYSTEMS := squashfs
	GPT_TOT_SECTORS := 7634944
	GPT_RECOVERY := 1
	DEVICE_PACKAGES := msm89xx-scripts wpad-basic-wolfssl rmtfs uci-usb-gadget \
		block-mount f2fs-tools tar msm-firmware-dumper reboot-edl \
		qcom-carrier-autocfg qcom-time-daemon 464xlat kmod-nat46 diag-efs \
		diag-logtool msm89xx-firmware-upgrade luci-app-update-notify \
		luci-app-led-setup
endef
TARGET_DEVICES += generic-hmuf02v5

define Device/generic-jz0145
	$(Device/msm8916)
	DEVICE_VENDOR := Generic
	DEVICE_MODEL := JZ0145
	DEVICE_DTS := msm8916-generic-jz0145
	SUPPORTED_DEVICES := jz0145,v33
	FILESYSTEMS := squashfs
	GPT_TOT_SECTORS := 7569408
	GPT_RECOVERY := 1
	DEVICE_PACKAGES := msm89xx-scripts wpad-basic-wolfssl rmtfs uci-usb-gadget \
		block-mount f2fs-tools tar msm-firmware-dumper reboot-edl \
		qcom-carrier-autocfg 464xlat kmod-nat46 diag-efs diag-logtool \
		msm89xx-firmware-upgrade luci-app-update-notify luci-app-led-setup \
		kmod-sound-msm8916-voice alsa-utils ufi-voice ufi-voice-asterisk qmi-raw
endef
TARGET_DEVICES += generic-jz0145

define Device/generic-jz02
	$(Device/msm8916)
	# 3-SIM battery MiFi; same 4 GB eMMC as the other boards.
	# misc + recovery, like the other battery boards (no rescue image yet).
	DEVICE_VENDOR := Generic
	DEVICE_MODEL := JZ02 4G LTE MiFi
	DEVICE_DTS := msm8916-generic-jz02
	SUPPORTED_DEVICES := jz02,generic
	FILESYSTEMS := squashfs
	GPT_TOT_SECTORS := 7634944
	GPT_RECOVERY := 1
	DEVICE_PACKAGES := msm89xx-scripts wpad-basic-wolfssl rmtfs uci-usb-gadget \
		block-mount f2fs-tools tar msm-firmware-dumper reboot-edl \
		qcom-carrier-autocfg 464xlat kmod-nat46 diag-efs diag-logtool \
		msm89xx-firmware-upgrade luci-app-update-notify luci-app-led-setup \
		luci-app-battery
endef
TARGET_DEVICES += generic-jz02

define Device/generic-jz08c-v50
	$(Device/msm8916)
	# 4 GB eMMC (0x748000 sectors, verified via /sys/block/mmcblk0/size).
	# Battery MiFi with misc + recovery partitions.
	DEVICE_VENDOR := Generic
	DEVICE_MODEL := JZ08C V50 4G LTE MiFi
	DEVICE_DTS := msm8916-generic-jz08c-v50
	SUPPORTED_DEVICES := jz08c-v50,generic
	FILESYSTEMS := squashfs
	GPT_TOT_SECTORS := 7634944
	GPT_RECOVERY := 1
	DEVICE_PACKAGES := msm89xx-scripts wpad-basic-wolfssl rmtfs uci-usb-gadget \
		block-mount f2fs-tools tar msm-firmware-dumper reboot-edl \
		qcom-carrier-autocfg 464xlat kmod-nat46 diag-efs diag-logtool \
		msm89xx-firmware-upgrade luci-app-update-notify luci-app-led-setup \
		luci-app-battery lcd-dashboard luci-app-lcd-dashboard
endef
TARGET_DEVICES += generic-jz08c-v50

define Device/generic-mf601stc-v02
	$(Device/msm8916)
	# THWC MF601 (PCB silk MF601STC_V02), not an HM-MIFIB-V18 variant.
	# Same 4 GB eMMC and partition layout as generic-mifid.
	# ignore_loglevel: this unit is diagnosed from the 128x128 panel console,
	# so nothing may be filtered out of the boot log.
	# console=tty0: bind fbcon to the LCD panel (as on generic-mifid), so
	# kernel boot text and shutdown messages appear on the panel; the
	# dashboard daemon repaints over it when it starts (S96). Without it
	# the panel stays at the pinctrl default (lit, blank) until the
	# dashboard paints fb0. ttyMSM0 stays the serial fallback.
	# panic=5 + oops=panic: an oops becomes a warm reset (ramoops survives
	# it) instead of a silent hang, so the next boot can read the record.
	# Full iproute2 (ip-full) conflicts with the target-default ip-tiny; swap
	# the variant for MF601 (steer-like tools need the full ip).
	DEVICE_VENDOR := Generic
	DEVICE_MODEL := MF601STC_V02
	DEVICE_DTS := msm8916-generic-mf601stc-v02
	SUPPORTED_DEVICES := mf601stc-v02,generic
	FILESYSTEMS := squashfs
	GPT_TOT_SECTORS := 7634944
	GPT_RECOVERY := 1
	CMDLINE := "earlycon ignore_loglevel panic=5 oops=panic console=tty0 console=ttyMSM0,115200 root=/dev/mmcblk0p14 rootfstype=squashfs rootwait init_on_alloc=1 init_on_free=1"
	DEVICE_PACKAGES := msm89xx-scripts wpad-basic-wolfssl rmtfs uci-usb-gadget \
		block-mount f2fs-tools tar msm-firmware-dumper reboot-edl \
		qcom-carrier-autocfg 464xlat kmod-nat46 diag-efs diag-logtool \
		msm89xx-firmware-upgrade luci-app-update-notify luci-app-led-setup \
		luci-app-battery lcd-dashboard luci-app-lcd-dashboard qmi-raw wcn36xx-mf601 \
		kmod-drm-panel-mipi-dbi kmod-nf-conntrack-netlink kmod-sound-msm8916-voice \
		alsa-utils ufi-voice ufi-voice-asterisk luci-app-ufi-voice -ip-tiny ip-full
endef
TARGET_DEVICES += generic-mf601stc-v02

define Device/generic-mf800b
	$(Device/msm8916)
	# Slightly larger eMMC than the sticks (cat /sys/block/mmcblk0/size).
	# No EDL push-button: needs the recovery + misc partitions.
	DEVICE_VENDOR := Generic
	DEVICE_MODEL := MF800B
	DEVICE_DTS := msm8916-generic-mf800b
	SUPPORTED_DEVICES := mf800b,generic
	FILESYSTEMS := squashfs
	GPT_TOT_SECTORS := 7634944
	GPT_RECOVERY := 1
	DEVICE_PACKAGES := msm89xx-scripts wpad-basic-wolfssl rmtfs uci-usb-gadget \
		block-mount f2fs-tools tar msm-firmware-dumper reboot-edl \
		qcom-carrier-autocfg 464xlat kmod-nat46 diag-efs diag-logtool \
		msm89xx-firmware-upgrade luci-app-update-notify luci-app-led-setup \
		luci-app-battery
endef
TARGET_DEVICES += generic-mf800b

define Device/generic-mf800b-lcd
	$(Device/msm8916)
	# No EDL push-button: needs the recovery + misc partitions.
	# Slightly larger eMMC than the sticks (cat /sys/block/mmcblk0/size).
	DEVICE_VENDOR := Generic
	DEVICE_MODEL := MF800B-LCD 4G MiFi
	DEVICE_DTS := msm8916-generic-mf800b-lcd
	SUPPORTED_DEVICES := mf800b-lcd,generic
	FILESYSTEMS := squashfs
	GPT_TOT_SECTORS := 7634944
	GPT_RECOVERY := 1
	DEVICE_PACKAGES := msm89xx-scripts wpad-basic-wolfssl rmtfs uci-usb-gadget \
		block-mount f2fs-tools tar msm-firmware-dumper reboot-edl \
		qcom-carrier-autocfg 464xlat kmod-nat46 diag-efs diag-logtool \
		msm89xx-firmware-upgrade luci-app-update-notify luci-app-led-setup \
		luci-app-battery lcd-dashboard luci-app-lcd-dashboard
endef
TARGET_DEVICES += generic-mf800b-lcd

define Device/generic-mifib-v12
	$(Device/msm8916)
	# Same eMMC size as the mf800b (0x748000 sectors).
	# No EDL push-button: needs the recovery + misc partitions.
	DEVICE_VENDOR := Generic
	DEVICE_MODEL := HM-MIFIB-V12
	DEVICE_DTS := msm8916-generic-mifib-v12
	SUPPORTED_DEVICES := mifib-v12,generic
	FILESYSTEMS := squashfs
	GPT_TOT_SECTORS := 7634944
	GPT_RECOVERY := 1
	DEVICE_PACKAGES := msm89xx-scripts wpad-basic-wolfssl rmtfs uci-usb-gadget \
		block-mount f2fs-tools tar msm-firmware-dumper reboot-edl \
		qcom-carrier-autocfg 464xlat kmod-nat46 diag-efs diag-logtool \
		msm89xx-firmware-upgrade luci-app-update-notify luci-app-led-setup \
		luci-app-battery kmod-sound-msm8916-voice alsa-utils ufi-voice \
		ufi-voice-asterisk luci-app-ufi-voice
endef
TARGET_DEVICES += generic-mifib-v12

define Device/generic-mifid
	$(Device/msm8916)
	# misc + recovery, like the other battery boards (no rescue image yet).
	# 3-SIM battery MiFi; same 4 GB eMMC as the other boards.
	DEVICE_VENDOR := Generic
	DEVICE_MODEL := HM-MIFIB-V18
	DEVICE_DTS := msm8916-generic-mifid
	SUPPORTED_DEVICES := mifid,generic
	FILESYSTEMS := squashfs
	GPT_TOT_SECTORS := 7634944
	GPT_RECOVERY := 1
	DEVICE_PACKAGES := msm89xx-scripts wpad-basic-wolfssl rmtfs uci-usb-gadget \
		block-mount f2fs-tools tar msm-firmware-dumper reboot-edl \
		qcom-carrier-autocfg 464xlat kmod-nat46 diag-efs diag-logtool \
		msm89xx-firmware-upgrade luci-app-update-notify luci-app-led-setup \
		luci-app-battery lcd-dashboard luci-app-lcd-dashboard \
		kmod-sound-msm8916-voice alsa-utils ufi-voice ufi-voice-asterisk qmi-raw \
		luci-app-ufi-voice
endef
TARGET_DEVICES += generic-mifid

define Device/generic-uf02
	$(Device/msm8916)
	DEVICE_VENDOR := Generic
	DEVICE_MODEL := UF02 (250605 V0S)
	DEVICE_DTS := msm8916-generic-uf02
	SUPPORTED_DEVICES := uf02,250605v0s
	FILESYSTEMS := squashfs
	GPT_TOT_SECTORS := 7569408
	DEVICE_PACKAGES := msm89xx-scripts wpad-basic-wolfssl rmtfs uci-usb-gadget \
		block-mount f2fs-tools tar msm-firmware-dumper reboot-edl \
		qcom-carrier-autocfg 464xlat kmod-nat46 diag-efs diag-logtool \
		msm89xx-firmware-upgrade luci-app-update-notify luci-app-led-setup
endef
TARGET_DEVICES += generic-uf02

define Device/generic-uf896
	$(Device/msm8916)
	# Batteryless UFI-family stick (same 4 GB eMMC as ufi003); the build
	# default GPT_TOT_SECTORS is used.  flash.sh refuses to write a table that
	# does not fit the medium, so a unit with the smaller eMMC population stops
	# before the first write instead of being left in EDL (#71).
	# qmi-utils provides qmicli, needed by etc/init.d/uf896-modem-online
	# to switch the modem out of factory-test mode at boot.
	DEVICE_VENDOR := Generic
	DEVICE_MODEL := UF896 (v1.1)
	DEVICE_DTS := msm8916-generic-uf896
	SUPPORTED_DEVICES := uf896,v1.1
	FILESYSTEMS := squashfs
	GPT_TOT_SECTORS := 7569408
	DEVICE_PACKAGES := msm89xx-scripts wpad-basic-wolfssl rmtfs uci-usb-gadget \
		block-mount f2fs-tools tar msm-firmware-dumper reboot-edl \
		qcom-carrier-autocfg qmi-utils 464xlat kmod-nat46 diag-efs diag-logtool \
		msm89xx-firmware-upgrade luci-app-update-notify luci-app-led-setup
endef
TARGET_DEVICES += generic-uf896

define Device/generic-ufi001b
	$(Device/msm8916)
	DEVICE_VENDOR := Generic
	DEVICE_MODEL := UFI001B
	DEVICE_DTS := msm8916-generic-ufi001b
	SUPPORTED_DEVICES := ufi001b,250605v0s
	FILESYSTEMS := squashfs
	GPT_TOT_SECTORS := 7569408
	DEVICE_PACKAGES := msm89xx-scripts wpad-basic-wolfssl rmtfs uci-usb-gadget \
		block-mount f2fs-tools tar msm-firmware-dumper reboot-edl \
		qcom-carrier-autocfg 464xlat kmod-nat46 diag-efs diag-logtool \
		msm89xx-firmware-upgrade luci-app-update-notify luci-app-led-setup
endef
TARGET_DEVICES += generic-ufi001b

define Device/generic-ufi003-mb-v02
	$(Device/msm8916)
	DEVICE_VENDOR := UFI
	DEVICE_MODEL := UFI003 MB V02
	DEVICE_DTS := msm8916-generic-ufi003_mb_v02
	SUPPORTED_DEVICES := ufi003,mb-v02
	FILESYSTEMS := squashfs
	GPT_TOT_SECTORS := 7634944
	DEVICE_PACKAGES := msm89xx-scripts wpad-basic-wolfssl rmtfs uci-usb-gadget \
		block-mount f2fs-tools tar msm-firmware-dumper reboot-edl \
		qcom-carrier-autocfg 464xlat kmod-nat46 diag-efs diag-logtool \
		msm89xx-firmware-upgrade luci-app-update-notify luci-app-led-setup \
		kmod-sound-msm8916-voice alsa-utils ufi-voice ufi-voice-asterisk
endef
TARGET_DEVICES += generic-ufi003-mb-v02

define Device/yiming-uz801v3
	$(Device/msm8916)
	# Some uz801v3 sticks report 7,400,000 sectors from `edl printgpt` (#173);
	# the other tables do not fit those and flash.sh refuses rather than
	# writing a backup header past the last sector.
	DEVICE_VENDOR := YiMing
	DEVICE_MODEL := uz801v3
	DEVICE_DTS := msm8916-yiming-uz801v3
	SUPPORTED_DEVICES := yiming,uz801-v3
	FILESYSTEMS := squashfs
	GPT_TOT_SECTORS := 7569408
	DEVICE_PACKAGES := msm89xx-scripts wpad-basic-wolfssl rmtfs uci-usb-gadget \
		block-mount f2fs-tools tar msm-firmware-dumper reboot-edl \
		qcom-carrier-autocfg 464xlat kmod-nat46 diag-efs diag-logtool \
		msm89xx-firmware-upgrade luci-app-update-notify luci-app-led-setup
	ARTIFACTS += squashfs-gpt-7400000.bin
	ARTIFACT/squashfs-gpt-7400000.bin := generate-squashfs-gpt-size 7400000
endef
TARGET_DEVICES += yiming-uz801v3
# END generated device blocks

endif
