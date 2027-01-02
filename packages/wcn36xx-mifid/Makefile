# SPDX-License-Identifier: GPL-2.0-only

include $(TOPDIR)/rules.mk

PKG_NAME:=wcn36xx-mifid
PKG_RELEASE:=1

PKG_LICENSE:=GPL-2.0-only

include $(INCLUDE_DIR)/package.mk

define Package/wcn36xx-mifid
  SECTION:=kernel
  CATEGORY:=Kernel modules
  TITLE:=WCN3620 TX spacing for the HM-MIFIB-V18 (mifid)
  DEPENDS:=+kmod-wcn36xx
  PKGARCH:=all
endef

define Package/wcn36xx-mifid/description
On the HM-MIFIB-V18 TCP downlink from the AP collapses to 0.1-1.6 Mbit/s
while uplink runs at 46 Mbit/s: frames handed to the low DXE TX channel
less than about 1 ms apart are lost in bursts.  Patch 479 adds the
tx_gap_us module parameter (0 = off); 1500 us restored 7.3 Mbit/s there.

The shared rootfs installs this package on every board, so the option is
written by a preinit hook only when the board profile is mifid, the same
way wcn36xx-mf601 did: after the overlay is mounted and before
/etc/init.d/boot runs kmodloader, as /etc/modules.d/zz-wcn36xx (kmodloader
does not read /etc/modprobe.d).  Other boards keep tx_gap_us=0.
endef

define Build/Compile
endef

define Package/wcn36xx-mifid/install
	$(INSTALL_DIR) $(1)/lib/preinit
	$(INSTALL_BIN) ./files/lib/preinit/90-wcn36xx-mifid $(1)/lib/preinit/
endef

$(eval $(call BuildPackage,wcn36xx-mifid))
