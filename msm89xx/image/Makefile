# SPDX-License-Identifier: GPL-2.0-only

include $(TOPDIR)/rules.mk
include $(INCLUDE_DIR)/image.mk

# In the shared-rootfs multi-profile build (TARGET_MULTI_PROFILE with
# TARGET_PER_DEVICE_ROOTFS disabled) every device resolves to the same
# $(KDIR)/root.squashfs.  Do not emit one metadata-bearing copy per device:
# msm8916.mk builds one shared system image for the release instead.
ifeq ($(CONFIG_TARGET_MULTI_PROFILE),y)
ifeq ($(CONFIG_TARGET_PER_DEVICE_ROOTFS),)
SHARED_ROOTFS:=1
endif
endif

define Build/Compile
	$(CP) $(LINUX_DIR)/COPYING $(KDIR)/COPYING.linux
endef

### Image scripts ###
define Build/aboot-img
	mkbootimg \
		--kernel $@ \
		--ramdisk /dev/null \
		--cmdline $(CMDLINE) \
		-o $@.new
	mv $@.new $@
endef

### Devices ###
define Device/Default
	PROFILES := Default
	KERNEL = kernel-bin | gzip | append-dtb | aboot-img
	IMAGES := boot.img $(if $(SHARED_ROOTFS),,system.img) sysupgrade.bin
	IMAGE/boot.img := append-kernel | append-metadata
	IMAGE/system.img := append-rootfs | append-metadata
	IMAGE/sysupgrade.bin := sysupgrade-tar | append-metadata
	DEVICE_DTS_DIR := $(DTS_DIR)/qcom
	DEVICE_DTS = $$(SOC)-$(lastword $(subst _, ,$(1)))
	CMDLINE := "earlycon console=ttyMSM0,115200 rw"
endef

include $(SUBTARGET).mk

$(eval $(call BuildImage))

ifeq ($(SHARED_ROOTFS),1)
install-images: $(SHARED_ROOTFS_IMAGE)
endif
