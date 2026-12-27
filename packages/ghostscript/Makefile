# SPDX-License-Identifier: GPL-2.0-only
#
# Ghostscript, built for the CUPS raster path.
#
# The pagepro 1590MF PPD declares a filter that consumes
# application/vnd.cups-raster.  CUPS has not shipped pdftoraster since 1.6;
# it lives in cups-filters, which is not in this feed (it would pull in
# poppler, qpdf, glib and dbus).  Ghostscript's own "cups" device emits the
# same raster stream -- it is what cups-filters' gstoraster calls -- so this
# package is the PDF interpreter and files/pdftoraster is the thin option
# parser in front of it.
#
# Ghostscript's build runs its own echogs/genconf/genarch tools, so a host
# build is required even when target and host are the same architecture.
# The cross build is based on the recipe used by the OpenWrt printing
# feed (jastheace/openwrt-printing-packages), which targets the same
# aarch64_cortex-a53/musl combination.

include $(TOPDIR)/rules.mk

PKG_NAME:=ghostscript
PKG_VERSION:=10.04.0
PKG_VERSION_LIBDIR:=10.04.0
PKG_RELEASE:=1

PKG_SOURCE:=$(PKG_NAME)-$(PKG_VERSION).tar.xz
PKG_SOURCE_URL:=https://github.com/ArtifexSoftware/ghostpdl-downloads/releases/download/gs10040/
PKG_HASH:=527eef0b6cd04ecf1c8d7a11796c69a52d34ffe36afca86a400729a2fc01c887

PKG_LICENSE:=AGPL-3.0-or-later
PKG_LICENSE_FILES:=LICENSE
PKG_BUILD_DEPENDS:=ghostscript/host cups
PKG_INSTALL:=1

HOST_PATCH_DIR := ./patches-host

include $(INCLUDE_DIR)/host-build.mk
include $(INCLUDE_DIR)/package.mk

# Ghostscript 10.04 is C17 code: base/stdpre.h does "typedef int bool", and
# several declarations rely on bool being an int (gp.h declares
# gp_fseekable_impl() returning int while gp_unifs.c defines it bool).  GCC 15
# defaults to -std=gnu23, where bool is a one-byte keyword, so the host build
# dies at the first of those mismatches.  Pin the host compiler to C17; the
# target toolchain (gcc 14) already defaults to gnu17.
HOST_CFLAGS += -std=gnu17

define Package/ghostscript
  SECTION:=utils
  CATEGORY:=Utilities
  SUBMENU:=Printing
  TITLE:=Ghostscript interpreter with the CUPS raster device
  DEPENDS:=+cups-libs +libfreetype +fontconfig +libtiff +libjpeg \
	+libpng +libexpat +zlib
  URL:=https://www.ghostscript.com/
endef

define Package/ghostscript/description
Ghostscript, an interpreter for PostScript and PDF, with the CUPS raster
device enabled.  This is the PDF interpreter the CUPS print path needs:
the pagepro 1590MF filter consumes CUPS raster, and CUPS alone cannot turn
a PDF into it.

The bundled lcms2mt, jbig2dec and openjpeg sources are used, so no lcms2
or libjbigkit package is required.  The package also installs the
pdftoraster filter and the .convs rule that routes application/pdf to it.
endef

define Build/Configure
	(cd $(PKG_BUILD_DIR) && $(RM) -r expat jasper lcms2 lcms libpng tiff zlib)
	$(call Build/Configure/Default, \
	CPPFLAGS="-I$(STAGING_DIR)/usr/include/freetype2 " \
	LDFLAGS="-L$(STAGING_DIR)/usr/lib " \
	--disable-gtk \
	--without-libidn \
	--without-x \
	--with-jbig2dec \
	--enable-cups \
	--without-tesseract \
	--with-libiconv=no \
	--without-ijs \
	--without-urf \
	--without-so \
	--with-fontpath /usr/share/fonts/ghostscript/fonts/:/usr/share/ghostscript/$(PKG_VERSION_LIBDIR)/Resource/Font/:/usr/share/fonts/default/ghostscript/:/usr/share/fonts/default/TrueType/:/usr/share/fonts/default/Type1:/usr/share/cups/fonts/:/usr/share/fonts/ \
	--with-cups-serverbin="/usr/lib/cups" \
	--with-cups-serverroot="/etc/cups" \
	--with-cups-datadir="/usr/share/cups")
endef

define Build/Compile
	$(SED) 's,OPENWRT_BASE_BUILD_PATH,$(HOST_BUILD_DIR),g' $(PKG_BUILD_DIR)/base/unix-aux.mak
	$(SED) 's,OPENWRT_PGK_BUILD_PATH,$(PKG_BUILD_DIR),g' $(PKG_BUILD_DIR)/base/unix-aux.mak
	# The target build still compiles its own build-time tools (echogs,
	# genconf, genarch) with the BUILD host compiler, and hardcodes their
	# flags as "-O2 -DNDEBUG" -- the C17 pin above does not reach them.  On a
	# host whose gcc defaults to C23 (gcc 15) they then fail on
	# "typedef int bool" in base/stdpre.h.  Point CCAUX at the host compiler
	# with the same pin.
	$(call Build/Compile/Default, CCAUX="$(HOSTCC) -std=gnu17")
endef

# The host build only provides the tools Ghostscript runs while building
# itself.  It does not need a PDF interpreter and it must not need CUPS:
# the only cups-config on the system describes the target, so asking for
# --enable-cups here makes configure hard-fail with "libcups not found".
# Cups is left on auto and quietly disabled for the host.
define Host/Configure
	(cd $(HOST_BUILD_DIR) && $(RM) -r zlib)
	$(call Host/Configure/Default, \
	--without-x \
	--without-pdftoraster \
	--without-libpaper \
	--with-libiconv=no \
	--disable-gtk \
	--without-tesseract \
	--without-ijs \
	--without-libidn)
endef

define Host/Install
endef

define Package/ghostscript/install
	$(INSTALL_DIR) $(1)/usr/bin
	$(INSTALL_BIN) $(PKG_INSTALL_DIR)/usr/bin/* $(1)/usr/bin/
	$(INSTALL_DIR) $(1)/usr/share/ghostscript/$(PKG_VERSION_LIBDIR)/lib
	$(INSTALL_DATA) $(PKG_INSTALL_DIR)/usr/share/ghostscript/$(PKG_VERSION_LIBDIR)/lib/* \
		$(1)/usr/share/ghostscript/$(PKG_VERSION_LIBDIR)/lib
	$(CP) -r $(PKG_BUILD_DIR)/Resource \
		$(1)/usr/share/ghostscript/$(PKG_VERSION)/
	$(CP) -r $(PKG_BUILD_DIR)/iccprofiles \
		$(1)/usr/share/ghostscript/$(PKG_VERSION)/
	$(INSTALL_DIR) $(1)/etc/cups
	$(INSTALL_DIR) $(1)/usr/lib/cups/filter
	$(INSTALL_BIN) ./files/pdftoraster $(1)/usr/lib/cups/filter/pdftoraster
	$(INSTALL_DIR) $(1)/usr/share/cups/mime
	# This package owns the PDF -> CUPS raster rule; km1590mf depends on
	# ghostscript and must not install a second copy (apk overwrite conflict).
	$(INSTALL_DATA) ./files/km1590mf.convs $(1)/usr/share/cups/mime/km1590mf.convs
endef

$(eval $(call HostBuild))
$(eval $(call BuildPackage,ghostscript))
