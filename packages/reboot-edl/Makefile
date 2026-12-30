# SPDX-License-Identifier: GPL-2.0-only

include $(TOPDIR)/rules.mk

PKG_NAME:=reboot-edl
PKG_RELEASE:=6

PKG_LICENSE:=GPL-2.0-only

include $(INCLUDE_DIR)/package.mk

define Build/Prepare
	mkdir -p $(PKG_BUILD_DIR)
	$(CP) ./src/* $(PKG_BUILD_DIR)/
endef

define Build/Compile
	$(TARGET_CC) $(TARGET_CFLAGS) $(TARGET_LDFLAGS) \
		-o $(PKG_BUILD_DIR)/reboot-mode-raw $(PKG_BUILD_DIR)/reboot-mode-raw.c
endef

define Package/reboot-edl
  SECTION:=utils
  CATEGORY:=Utilities
  TITLE:=Safely reboot Qualcomm MSM device into EDL / DLOAD / Fastboot modes
  DEPENDS:=+busybox
endef

define Package/reboot-edl/description
Safely quiesces background services, unmounts/remounts filesystems read-only,
and reboots Qualcomm MSM8916 devices into EDL (9008), DLOAD (9006), bootloader,
or recovery modes.
endef

define Package/reboot-edl/install
	$(INSTALL_DIR) $(1)/sbin
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/reboot-mode-raw $(1)/sbin/reboot-mode-raw
	$(INSTALL_BIN) ./files/reboot-mode.sh $(1)/sbin/reboot-mode
	ln -sf reboot-mode $(1)/sbin/reboot-edl
	ln -sf reboot-mode $(1)/sbin/reboot-dload
	ln -sf reboot-mode $(1)/sbin/reboot-bootloader
	ln -sf reboot-mode $(1)/sbin/reboot-recovery
	$(INSTALL_BIN) ./files/flash-recovery $(1)/sbin/flash-recovery
	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_BIN) ./files/recovery-bootcount.init $(1)/etc/init.d/recovery-bootcount
	# Ship the rc.d symlink in the package, not only via the build-time
	# postinst enable.  The image's package list recorded the symlink, so an
	# in-place "apk upgrade" to a package that listed only the init script
	# removed it -- leaving a whiteout that hid the image's symlink and
	# silently disabled the boot-failover counter reset.  Other packages here
	# (lcd-dashboard, uci-usb-gadget, ufi-voice) ship their symlinks the same
	# way.  START=99 in the init script matches S99.
	$(INSTALL_DIR) $(1)/etc/rc.d
	$(LN) ../init.d/recovery-bootcount $(1)/etc/rc.d/S99recovery-bootcount
endef

$(eval $(call BuildPackage,reboot-edl))
