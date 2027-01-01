# SPDX-License-Identifier: GPL-2.0-only
include $(TOPDIR)/rules.mk

LUCI_TITLE:=LuCI page for the CUPS print server
LUCI_DESCRIPTION:=Links from LuCI to the CUPS printers, jobs and administration pages.
LUCI_PKGARCH:=all
LUCI_DEPENDS:=+luci-base +rpcd-mod-file +luci-app-package-manager

PKG_VERSION:=1.0
PKG_RELEASE:=2
PKG_LICENSE:=GPL-2.0-only
PKG_MAINTAINER:=akbar-npj

include $(TOPDIR)/feeds/luci/luci.mk

# call BuildPackage - OpenWrt buildroot signature
