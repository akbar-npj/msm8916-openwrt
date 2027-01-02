# SPDX-License-Identifier: MIT

include $(TOPDIR)/rules.mk

LUCI_TITLE:=LuCI page for ufi-lcd
LUCI_DESCRIPTION:=Settings page for ufi-lcd: switch it on or off, theme, brightness, sleep, pages, panel wiring and air quality place.
LUCI_DEPENDS:=+luci-base +ufi-lcd
LUCI_PKGARCH:=all

PKG_VERSION:=1.2.0
PKG_RELEASE:=2
PKG_LICENSE:=MIT
PKG_MAINTAINER:=naeternitas <naeternitas@gmail.com>

include $(TOPDIR)/feeds/luci/luci.mk

# call BuildPackage - OpenWrt buildroot signature
