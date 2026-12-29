# SPDX-License-Identifier: GPL-2.0-only

include $(TOPDIR)/rules.mk

PKG_NAME:=wcn36xx-mf601
PKG_RELEASE:=2

PKG_LICENSE:=GPL-2.0-only

include $(INCLUDE_DIR)/package.mk

define Package/wcn36xx-mf601
  SECTION:=kernel
  CATEGORY:=Kernel modules
  TITLE:=WCN3620 RA start-rate workaround for the THWC MF601
  DEPENDS:=+kmod-wcn36xx
  PKGARCH:=all
endef

define Package/wcn36xx-mf601/description
The MF601's WCN3620 firmware rejects the HAL_START request when
ENABLE_DYNAMIC_RA_START_RATE is 135 (the default patch 464 sends), so
wcn36xx fails to start the MAC and there is no wlan0.  This board-scoped
option keeps the in-table value 133, which the firmware accepts.

The shared rootfs installs this package on every board, so the option is
written by a preinit hook only when the board profile is mf601stc-v02.
Other boards keep the patch-464 135 default.  The hook runs after the
overlay is mounted and before /etc/init.d/boot invokes kmodloader, so the
first kmodloader pass already sees the option.

Why /etc/modules.d and not /etc/modprobe.d: this image's kmodloader
(ubox) only parses options from /etc/modules.conf and from the module
lines in /etc/modules.d/*; it never opens /etc/modprobe.d.  The entry is
named zz-wcn36xx so it sorts after kmod-wcn36xx's own "wcn36xx" line and
the option is merged into the module object before the single load pass,
and so it does not start with a digit (a numeric name makes kmodloader
load immediately, before the WCNSS remoteproc is up).
endef

define Build/Compile
endef

define Package/wcn36xx-mf601/install
	$(INSTALL_DIR) $(1)/lib/preinit
	$(INSTALL_BIN) ./files/lib/preinit/90-wcn36xx-mf601 $(1)/lib/preinit/
endef

$(eval $(call BuildPackage,wcn36xx-mf601))
