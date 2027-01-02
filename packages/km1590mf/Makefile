# SPDX-License-Identifier: GPL-2.0-only
#
# Konica Minolta pagepro 1590MF / 1580MF / bizhub 15 / 16.
#
# The vendor Linux driver was 32-bit i386 and stopped working on modern
# systems.  This is the open-source replacement: a CUPS filter that turns
# CUPS raster into the Brother 1030 run-length format, a native SANE
# backend, and an eSCL/AirScan shim.  All of it is source, GPL-2.0.
#
# The printer is a host-based GDI engine: it has no onboard rasterizer, so
# the filter (not the printer) does the work.  The PPD declares
#   *cupsFilter: "application/vnd.cups-raster 33 rastertokm1590mf"
# which means CUPS must produce CUPS raster first.  That needs a PDF
# interpreter on the router; see the ghostscript package.

include $(TOPDIR)/rules.mk

PKG_NAME:=km1590mf
PKG_VERSION:=1.0.0
PKG_RELEASE:=9

PKG_SOURCE_VERSION:=b8c37bc3985629f449cf48332edb74077ea194b7
PKG_SOURCE:=$(PKG_SOURCE_VERSION).tar.gz
PKG_SOURCE_URL:=https://github.com/akbar-npj/KonicMinolta1590MF/archive/
PKG_HASH:=ea38e1e8f27ec4ed29976723911359ecd549d2927f61f5f86eb8fc15e1f69da3
PKG_BUILD_DIR:=$(BUILD_DIR)/KonicMinolta1590MF-$(PKG_SOURCE_VERSION)

PKG_LICENSE:=GPL-2.0-only
PKG_LICENSE_FILES:=LICENSE
PKG_BUILD_PARALLEL:=1

# cups-config and the libcups headers/libs come from the cups source package
# (packages/cups).  The filter only needs to link libcups; it carries its own
# copy of cups_raster.h, so no CUPS headers are required.
PKG_BUILD_DEPENDS:=cups

include $(INCLUDE_DIR)/package.mk

define Package/km1590mf
  SECTION:=utils
  CATEGORY:=Utilities
  SUBMENU:=Printing
  TITLE:=Konica Minolta pagepro 1590MF CUPS filter and PPDs
  DEPENDS:=+cups-libs +libstdcpp +libpng +zlib +ghostscript
  URL:=https://github.com/akbar-npj/KonicMinolta1590MF
endef

define Package/km1590mf/description
CUPS filter (rastertokm1590mf) and PPDs for the Konica Minolta pagepro
1590MF / 1580MF and bizhub 15 / 16.  The filter converts CUPS raster into
the Brother 1030 run-length format wrapped in PJL; the printer is a
host-based GDI engine with no onboard rasterizer.

km1590mf-topdf converts plain text, JPEG and PNG jobs to PDF so they reach
the same chain; CUPS itself has no such filter on this feed (texttopdf and
imagetoraster live in cups-filters) and ghostscript cannot read bitmaps.

ghostscript is a hard dependency: its pdftoraster filter is what turns a
PDF into the CUPS raster this filter expects, and CUPS has shipped no PDF
filter of its own since 1.6.  Install cups-daemon as well.

The package also installs a km1590mf:// backend.  Point the queue at
km1590mf://<printer>:9100 instead of socket:// to get the engine's state
reported: it reads @PJL USTATUS blocks during the job and turns them into
printer-state-reasons (media-jam-error, cover-open-error, media-empty-error,
offline-report), so a jam is visible in lpstat and to IPP clients instead of
silently stalling the queue.  socket:// still works, it just cannot see the
engine.
endef

define Package/km1590mf-sane
  SECTION:=utils
  CATEGORY:=Utilities
  SUBMENU:=Printing
  TITLE:=Konica Minolta pagepro 1590MF SANE backend
  DEPENDS:=+libsane +libusb-1.0 +libjpeg
  URL:=https://github.com/akbar-npj/KonicMinolta1590MF
endef

define Package/km1590mf-sane/description
Native SANE backend for the scanner half of the pagepro 1590MF series.
Talks to the device over USB (libusb) or over the Brother brscan protocol
on TCP 54921 for the networked models.

Add "net <printer-ip>" to /etc/sane.d/km1590mf.conf to scan over the
network.  The backend is enabled through /etc/sane.d/dll.conf.
endef

define Package/km1590mf-sane/conffiles
/etc/sane.d/km1590mf.conf
endef

define Package/km1590mf-sane/postinst
#!/bin/sh
[ -f /etc/sane.d/dll.conf ] || touch /etc/sane.d/dll.conf
grep -qx km1590mf /etc/sane.d/dll.conf || echo km1590mf >> /etc/sane.d/dll.conf
exit 0
endef

define Package/km1590mf-escl
  SECTION:=utils
  CATEGORY:=Utilities
  SUBMENU:=Printing
  TITLE:=Konica Minolta pagepro 1590MF eSCL/AirScan shim
  DEPENDS:=+zlib +libmbedtls
  URL:=https://github.com/akbar-npj/KonicMinolta1590MF
endef

define Package/km1590mf-escl/description
Small eSCL (AirScan) daemon that exposes the pagepro 1590MF scanner to
iOS, macOS and any other eSCL client.  It reaches the scanner over TCP
54921 and answers mDNS itself, so no libusb, SANE or Avahi is needed.

It speaks plain HTTP and TLS on the same port and advertises both
_uscan._tcp and _uscans._tcp, because some clients (iOS OpenAirScan among
them) browse only for the HTTPS variant.  The certificate is self-signed
and generated on first start; such clients accept an untrusted chain for a
local device.

Configure the printer address in /etc/config/escl_shim; the service is
enabled by default and starts as soon as a host is set.
endef

define Package/km1590mf-escl/conffiles
/etc/config/escl_shim
endef

define Build/Compile
	$(TARGET_CC) $(TARGET_CFLAGS) $(TARGET_CPPFLAGS) -Wall \
		-c -o $(PKG_BUILD_DIR)/km1590mf-topdf.o \
		$(PKG_BUILD_DIR)/printer/src/km1590mf-topdf.c
	$(TARGET_CC) $(TARGET_LDFLAGS) -o $(PKG_BUILD_DIR)/km1590mf-topdf \
		$(PKG_BUILD_DIR)/km1590mf-topdf.o -lpng16 -lz
	$(TARGET_CC) $(TARGET_CFLAGS) $(TARGET_CPPFLAGS) $(TARGET_LDFLAGS) -Wall \
		-o $(PKG_BUILD_DIR)/km1590mf \
		$(PKG_BUILD_DIR)/printer/backend/km1590mf.c
	# Name the filter explicitly: the upstream Makefile's default target also
	# builds the topdf helper and the backend, and those would be compiled
	# with the host compiler.
	$(MAKE) -C $(PKG_BUILD_DIR)/printer rastertokm1590mf \
		CXX="$(TARGET_CXX)" \
		CXXFLAGS="$(TARGET_CXXFLAGS) $(TARGET_CPPFLAGS) -std=gnu++11" \
		LIB_CUPS="$(TARGET_LDFLAGS) -lcupsimage -lcups"
	$(MAKE) -C $(PKG_BUILD_DIR)/scanner \
		CC="$(TARGET_CC)" \
		CFLAGS="$(TARGET_CFLAGS) $(TARGET_CPPFLAGS) -fPIC" \
		LDFLAGS="$(TARGET_LDFLAGS)" \
		LIBUSB_CFLAGS="-I$(STAGING_DIR)/usr/include/libusb-1.0" \
		LIBUSB_LIBS="-lusb-1.0"
	$(CP) $(CURDIR)/src/escl_tls.c $(CURDIR)/src/escl_tls.h \
		$(PKG_BUILD_DIR)/escl/
	$(MAKE) -C $(PKG_BUILD_DIR)/escl \
		CC="$(TARGET_CC)" \
		CFLAGS="$(TARGET_CFLAGS) $(TARGET_CPPFLAGS)" \
		LDFLAGS="$(TARGET_LDFLAGS)" \
		ZLIB=1
endef

define Package/km1590mf/install
	$(INSTALL_DIR) $(1)/usr/lib/cups/filter
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/printer/rastertokm1590mf \
		$(1)/usr/lib/cups/filter/rastertokm1590mf
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/km1590mf-topdf \
		$(1)/usr/lib/cups/filter/km1590mf-topdf
	$(INSTALL_DIR) $(1)/usr/share/cups/model
	$(INSTALL_DATA) $(PKG_BUILD_DIR)/printer/ppd/*.ppd \
		$(1)/usr/share/cups/model/
	# application/postscript -> CUPS raster.  Ghostscript's pdftoraster
	# reads PostScript too, and cups-filters' psftoraster is not on this
	# feed.
	$(INSTALL_DIR) $(1)/usr/share/cups/mime
	$(INSTALL_DATA) ./files/km1590mf-postscript.convs \
		$(1)/usr/share/cups/mime/km1590mf-postscript.convs
	# application/pdf -> CUPS raster.  ghostscript's pdftoraster does the
	# work, but nothing on this feed declares the conversion, so a PDF job
	# would reach cupsd with no filter able to produce CUPS raster.  This
	# rule belongs to this package (the driver's conversion chain); the
	# ghostscript package must not also install it.
	$(INSTALL_DATA) ./files/km1590mf.convs \
		$(1)/usr/share/cups/mime/km1590mf.convs
	# text/plain and bitmaps -> PDF, which the PDF rule then rasterises.
	$(INSTALL_DATA) ./files/km1590mf-import.convs \
		$(1)/usr/share/cups/mime/km1590mf-import.convs
	# km1590mf:// backend: same transport as socket://, plus PJL status.
	$(INSTALL_DIR) $(1)/usr/lib/cups/backend
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/km1590mf \
		$(1)/usr/lib/cups/backend/km1590mf
endef

define Package/km1590mf-sane/install
	$(INSTALL_DIR) $(1)/usr/lib/sane
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/scanner/libsane-km1590mf.so.1.0.0 \
		$(1)/usr/lib/sane/libsane-km1590mf.so.1.0.0
	$(LN) libsane-km1590mf.so.1.0.0 $(1)/usr/lib/sane/libsane-km1590mf.so.1
	$(LN) libsane-km1590mf.so.1.0.0 $(1)/usr/lib/sane/libsane-km1590mf.so
	$(INSTALL_DIR) $(1)/etc/sane.d
	$(INSTALL_CONF) $(PKG_BUILD_DIR)/scanner/km1590mf.conf \
		$(1)/etc/sane.d/km1590mf.conf
	$(INSTALL_DIR) $(1)/etc/udev/rules.d
	$(INSTALL_DATA) $(PKG_BUILD_DIR)/scanner/99-km1590mf.rules \
		$(1)/etc/udev/rules.d/99-km1590mf.rules
endef

define Package/km1590mf-escl/install
	$(INSTALL_DIR) $(1)/usr/bin
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/escl/escl_shim $(1)/usr/bin/escl_shim
	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_BIN) ./files/escl_shim.init $(1)/etc/init.d/escl_shim
	$(INSTALL_DIR) $(1)/etc/config
	$(INSTALL_CONF) ./files/escl_shim.config $(1)/etc/config/escl_shim
endef

define Package/cups-printer-km1590mf
  SECTION:=utils
  CATEGORY:=Utilities
  SUBMENU:=Printing
  TITLE:=Konica Minolta pagepro 1590MF full print/scan bundle
  DEPENDS:=+cups-print-server +km1590mf +km1590mf-sane +km1590mf-escl +sane-frontends
  URL:=https://github.com/akbar-npj/KonicMinolta1590MF
endef

define Package/cups-printer-km1590mf/description
Install everything for the 1590MF family in one package: the CUPS base
print server, km1590mf print driver and PPDs, SANE scanner backend with
scanimage, and the eSCL/AirScan shim.
endef

define Package/cups-printer-km1590mf/install
	$(INSTALL_DIR) $(1)/usr/share/doc/cups-printer-km1590mf
	$(INSTALL_DATA) ./files/cups-printer-km1590mf.README $(1)/usr/share/doc/cups-printer-km1590mf/README
endef

$(eval $(call BuildPackage,km1590mf))
$(eval $(call BuildPackage,km1590mf-sane))
$(eval $(call BuildPackage,km1590mf-escl))
$(eval $(call BuildPackage,cups-printer-km1590mf))
