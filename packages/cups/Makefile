# SPDX-License-Identifier: Apache-2.0
#
# OpenWrt Package Makefile for the CUPS network print server.
#
# This is a fork of the feed's libcups recipe (feeds/packages/libs/libcups),
# which is BUILDONLY and only produces the library.  It adds the scheduler
# (cupsd) and the client tools, builds the full "all" component set, and ships
# the runtime libraries as cups-libs.
#
# The version tracks OpenWrt master rather than the pinned feed: 2.2.12 was
# from 2019 and missed years of security fixes, and cupsd listens on the LAN.

include $(TOPDIR)/rules.mk

PKG_NAME:=cups
PKG_VERSION:=2.4.20
PKG_RELEASE:=13

PKG_SOURCE:=$(PKG_NAME)-$(PKG_VERSION)-source.tar.gz
PKG_SOURCE_URL:=https://github.com/OpenPrinting/cups/releases/download/v$(PKG_VERSION)/
PKG_HASH:=ab4d9cd7f3e58060091d2b24972223d6401675f11c49b65abf4f6ef31dea22ff
PKG_MAINTAINER:=Luiz Angelo Daros de Luca <luizluca@gmail.com>
PKG_LICENSE:=Apache-2.0
PKG_LICENSE_FILES:=LICENSE NOTICE
PKG_CPE_ID:=cpe:/a:openprinting:cups

PKG_INSTALL:=1
PKG_BUILD_PARALLEL:=1
PKG_BUILD_DEPENDS:=zlib

include $(INCLUDE_DIR)/package.mk

define Package/cups/Default
  URL:=https://openprinting.github.io/cups/
  SUBMENU:=Printing
endef

define Package/cups-daemon
$(call Package/cups/Default)
  SECTION:=net
  CATEGORY:=Network
  # avahi publishes the queues over mDNS: this CUPS is built --with-dnssd=no,
  # so without it nothing advertises _ipp._tcp and phones only find the
  # printer's own service, which prints blank pages.
  DEPENDS:=+cups-libs +libpthread +zlib +avahi-dbus-daemon
  TITLE:=Common UNIX Printing System - Server Daemon (cupsd)
endef

define Package/cups-daemon/description
  Common UNIX Printing System - Full Network Print Server Daemon (cupsd)
  with IPP, raw socket and web administration on port 631.
endef

define Package/cups-daemon/conffiles
/etc/cups/cupsd.conf
/etc/cups/printers.conf
endef

define Package/cups-client
$(call Package/cups/Default)
  SECTION:=utils
  CATEGORY:=Utilities
  DEPENDS:=+cups-libs
  TITLE:=Common UNIX Printing System - Client Utilities (lp, lpadmin, lpstat)
endef

define Package/cups-libs
$(call Package/cups/Default)
  SECTION:=libs
  CATEGORY:=Libraries
  DEPENDS:=+zlib +libpthread
  TITLE:=Common UNIX Printing System - shared libraries
endef

define Package/cups-print-server
$(call Package/cups/Default)
  SECTION:=utils
  CATEGORY:=Utilities
  DEPENDS:=+cups-daemon +cups-client +ghostscript +luci-app-cups \
           +tailscale +luci-app-tailscale-community
  TITLE:=CUPS print server base bundle
endef

define Package/cups-print-server/description
Install the common CUPS print-server stack in one package: the cupsd daemon,
client tools, Ghostscript PDF/raster filter, the LuCI printing page, and
Tailscale plus its LuCI page for remote printing over the tailnet. Printer
families add their own cups-printer-<family> bundle on top of this.
endef

define Package/cups-print-server/install
endef

# 2.4 renamed most of the old --disable-* switches: TLS and DNS-SD are
# selected with --with-*, and libpng/libjpeg are no longer linked.  libusb is
# off on purpose: every msm8916 board is a USB peripheral, so the usb backend
# could never bind.
CONFIGURE_ARGS+= \
	--with-cups-user="nobody" \
	--with-cups-group="nogroup" \
	--with-components="all" \
	--with-dnssd=no \
	--with-tls=no \
	--enable-shared \
	--disable-acl \
	--disable-dbus \
	--disable-gssapi \
	--disable-libusb \
	--disable-pam \
	UNAME="Linux"

# CUPS' install honours BUILDROOT/DSTROOT rather than DESTDIR alone.
MAKE_INSTALL_FLAGS += \
	DSTROOT="$(PKG_INSTALL_DIR)" \
	BUILDROOT="$(PKG_INSTALL_DIR)"

define Build/InstallDev
	$(INSTALL_DIR) $(1)/usr/bin
	$(INSTALL_BIN) $(PKG_INSTALL_DIR)/usr/bin/cups-config $(1)/usr/bin/
	$(INSTALL_DIR) $(2)/bin
	$(LN) $(STAGING_DIR)/usr/bin/cups-config $(2)/bin
	$(INSTALL_DIR) $(1)/usr/include
	$(CP) $(PKG_INSTALL_DIR)/usr/include/cups $(1)/usr/include/
	$(INSTALL_DIR) $(1)/usr/lib
	$(CP) $(PKG_INSTALL_DIR)/usr/lib*/libcups*.so* $(1)/usr/lib/
endef

define Package/cups-libs/install
	$(INSTALL_DIR) $(1)/usr/lib
	$(CP) $(PKG_INSTALL_DIR)/usr/lib*/libcups*.so* $(1)/usr/lib/
endef

define Package/cups-daemon/install
	$(INSTALL_DIR) $(1)/usr/sbin
	$(INSTALL_BIN) $(PKG_INSTALL_DIR)/usr/sbin/cupsd $(1)/usr/sbin/
	$(INSTALL_BIN) $(PKG_INSTALL_DIR)/usr/sbin/cupsfilter $(1)/usr/sbin/
	$(INSTALL_DIR) $(1)/usr/lib/cups/backend
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/cups/backend/* $(1)/usr/lib/cups/backend/ 2>/dev/null || true
	$(INSTALL_DIR) $(1)/usr/lib/cups/filter
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/cups/filter/* $(1)/usr/lib/cups/filter/ 2>/dev/null || true
	# cups-exec is the privilege/limit helper the scheduler execs before every
	# filter.  Without it no filter starts ("Unable to fork ... cups-exec").
	$(INSTALL_DIR) $(1)/usr/lib/cups/daemon
	$(INSTALL_BIN) $(PKG_INSTALL_DIR)/usr/lib/cups/daemon/cups-exec $(1)/usr/lib/cups/daemon/
	# The web interface is served by these CGIs (ServerBin/cgi-bin) plus the
	# static tree under DocumentRoot, which configure sets to
	# /usr/share/doc/cups.  Without either, every page 404s:
	#   /usr/lib/cups/cgi-bin/printers.cgi not available
	$(INSTALL_DIR) $(1)/usr/lib/cups/cgi-bin
	$(INSTALL_BIN) $(PKG_INSTALL_DIR)/usr/lib/cups/cgi-bin/*.cgi $(1)/usr/lib/cups/cgi-bin/
	$(INSTALL_DIR) $(1)/usr/share/doc/cups
	$(CP) $(PKG_INSTALL_DIR)/usr/share/doc/cups/* $(1)/usr/share/doc/cups/
	# cupsd 2.4 calls cupsdLoadBanners() even though the banner templates are
	# no longer shipped, and logs an error at every start when the directory
	# is absent.  An empty directory is enough to keep the log clean.
	$(INSTALL_DIR) $(1)/usr/share/cups/banners
	# _ipp._tcp publication for the local queues (CUPS has no DNS-SD).
	$(INSTALL_DIR) $(1)/usr/lib/cups
	$(INSTALL_BIN) ./files/avahi-announce $(1)/usr/lib/cups/avahi-announce
	# avahi publishes the LAN IPv6 GUA, but the mobile bearer hands out a new
	# prefix on every reconnect.  Clients that cached the old address keep
	# sending print jobs into the void, so announce IPv4 only.
	$(INSTALL_BIN) ./files/avahi-no-ipv6 $(1)/usr/lib/cups/avahi-no-ipv6
	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_BIN) ./files/avahi-no-ipv6.init $(1)/etc/init.d/avahi-no-ipv6
	# Ship the rc.d symlink in the package: it has to run before avahi-daemon
	# (S61), and an enable done only at build time does not survive a
	# sysupgrade - uci-defaults and postinst do not re-run on the overlay.
	$(INSTALL_DIR) $(1)/etc/rc.d
	$(LN) ../init.d/avahi-no-ipv6 $(1)/etc/rc.d/S19avahi-no-ipv6
	$(INSTALL_DIR) $(1)/usr/share/cups/templates
	$(CP) $(PKG_INSTALL_DIR)/usr/share/cups/templates/* $(1)/usr/share/cups/templates/ 2>/dev/null || true
	$(INSTALL_DIR) $(1)/usr/share/cups/mime
	$(CP) $(PKG_INSTALL_DIR)/usr/share/cups/mime/* $(1)/usr/share/cups/mime/ 2>/dev/null || true
	# AirPrint clients require image/urf in document-format-supported, but
	# CUPS only lists a format it has a conversion path for and this build has
	# no URF decoder.  urf-placeholder supplies the (never-taken) path so the
	# IPP format list matches the DNS-SD pdl list; iOS still sends PDF.
	$(INSTALL_BIN) ./files/urf-placeholder $(1)/usr/lib/cups/filter/urf-placeholder
	$(INSTALL_CONF) ./files/airprint-urf.convs $(1)/usr/share/cups/mime/airprint-urf.convs
	$(INSTALL_DIR) $(1)/etc/cups
	$(CP) $(PKG_INSTALL_DIR)/etc/cups/* $(1)/etc/cups/ 2>/dev/null || true
	$(INSTALL_CONF) ./files/cupsd.conf $(1)/etc/cups/cupsd.conf
	$(INSTALL_BIN) ./files/cupsd.init $(1)/etc/init.d/cupsd
endef

define Package/cups-client/install
	$(INSTALL_DIR) $(1)/usr/bin
	$(INSTALL_BIN) $(PKG_INSTALL_DIR)/usr/bin/lp* $(1)/usr/bin/ 2>/dev/null || true
	$(INSTALL_BIN) $(PKG_INSTALL_DIR)/usr/bin/cancel $(1)/usr/bin/ 2>/dev/null || true
	$(INSTALL_DIR) $(1)/usr/sbin
	$(INSTALL_BIN) $(PKG_INSTALL_DIR)/usr/sbin/lp* $(1)/usr/sbin/ 2>/dev/null || true
	$(INSTALL_BIN) $(PKG_INSTALL_DIR)/usr/sbin/cupsenable $(1)/usr/sbin/ 2>/dev/null || true
	$(INSTALL_BIN) $(PKG_INSTALL_DIR)/usr/sbin/cupsdisable $(1)/usr/sbin/ 2>/dev/null || true
	$(INSTALL_BIN) $(PKG_INSTALL_DIR)/usr/sbin/cupstestppd $(1)/usr/sbin/ 2>/dev/null || true
endef

$(eval $(call BuildPackage,cups-libs))
$(eval $(call BuildPackage,cups-daemon))
$(eval $(call BuildPackage,cups-client))
$(eval $(call BuildPackage,cups-print-server))
