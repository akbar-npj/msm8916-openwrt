# SPDX-License-Identifier: Apache-2.0
#
# Base CUPS print-server metapackage.
#
# This lives in its own package directory rather than in packages/cups:
# cups-print-server pulls in ghostscript at runtime, and ghostscript has a
# build-time dependency on cups (for libcups headers and cups-config).  If the
# bundle were declared inside the cups Makefile, OpenWrt would make cups/compile
# depend on ghostscript/compile while ghostscript/compile already depends on
# cups/compile.  On a populated build tree the existing stamps hide the cycle;
# on a cold build make drops one edge and ghostscript's configure fails with
# "libcups/libcupsimage not found".  A separate metapackage keeps the build
# graph acyclic.

include $(TOPDIR)/rules.mk

PKG_NAME:=cups-print-server
PKG_VERSION:=1.0
PKG_RELEASE:=1

PKG_LICENSE:=Apache-2.0

include $(INCLUDE_DIR)/package.mk

define Package/cups-print-server
  SECTION:=utils
  CATEGORY:=Utilities
  SUBMENU:=Printing
  DEPENDS:=+cups-daemon +cups-client +ghostscript +luci-app-cups \
           +tailscale +luci-app-tailscale-community
  TITLE:=CUPS print server base bundle
  PKGARCH:=all
endef

define Package/cups-print-server/description
Install the common CUPS print-server stack in one package: the cupsd daemon,
client tools, Ghostscript PDF/raster filter, the LuCI printing page, and
Tailscale plus its LuCI page for remote printing over the tailnet. Printer
families add their own cups-printer-<family> bundle on top of this.
endef

define Build/Prepare
endef

define Build/Configure
endef

define Build/Compile
endef

define Package/cups-print-server/install
	$(INSTALL_DIR) $(1)/usr/share/doc/cups-print-server
	$(INSTALL_DATA) ./files/README $(1)/usr/share/doc/cups-print-server/README
endef

$(eval $(call BuildPackage,cups-print-server))
