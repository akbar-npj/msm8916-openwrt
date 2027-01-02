# SPDX-License-Identifier: MIT
#
# ufi-lcd: the screen program (dashboards, call screen, SMS pop-ups) of boards
# with the ufi_lcd feature (mifid), in place of lcd-dashboard.  Installed
# everywhere by the shared rootfs, inert on boards without the feature.
#
# A small Go program with no module downloads (rsc.io/qr is vendored under
# src/third_party and wired in with a replace), built with the feed's Go like
# dongie-ims: go build straight from src/, no GOPATH layout.

include $(TOPDIR)/rules.mk

PKG_NAME:=ufi-lcd
PKG_VERSION:=1.2.0
PKG_RELEASE:=2

PKG_LICENSE:=MIT
PKG_LICENSE_FILES:=src/LICENSE.kstick-router src/third_party/qr/LICENSE
PKG_MAINTAINER:=naeternitas <naeternitas@gmail.com>

PKG_BUILD_DEPENDS:=golang/host
PKG_BUILD_PARALLEL:=1
PKG_BUILD_FLAGS:=no-mips16

GO_PKG:=ufi-lcd

include $(INCLUDE_DIR)/package.mk
include $(TOPDIR)/feeds/packages/lang/golang/golang-package.mk

define Package/ufi-lcd
  SECTION:=utils
  CATEGORY:=Utilities
  TITLE:=LCD screen program: dashboards, call screen and SMS pop-ups
  DEPENDS:=@aarch64 +uci +iw +modemmanager +qmi-utils +uclient-fetch
endef

define Package/ufi-lcd/description
  Draws ten dashboards on the 128x128 ST7735 panel (clock, mobile network,
  phone, addresses and power, system, Wi-Fi QR code, air quality, cell tower,
  LTE signal, GPS), a boot animation, the incoming and active call screen
  (from ufi-voiced) and a pop-up for a new SMS (from ufi-sms).  The power key
  pages through the dashboards.  It runs on boards with the ufi_lcd feature
  and switches off lcd-dashboard, lcd-control, pwrkey-monitor, lcd-logo and
  lcd-reader there; switching it off in LuCI brings back the ones it
  switched off.
endef

define Package/ufi-lcd/conffiles
/etc/config/ufi-lcd
endef

define Build/Prepare
	mkdir -p $(PKG_BUILD_DIR)
	$(CP) ./src/. $(PKG_BUILD_DIR)/
endef

define Build/Configure
	:
endef

# GOTOOLCHAIN=local keeps the feed's go (go.mod asks for 1.24 or newer);
# GOPROXY=off makes a missing module an error instead of a download.
define Build/Compile
	cd $(PKG_BUILD_DIR) && \
		$(GO_BIN_PATH) GOTOOLCHAIN=local GOENV=off GOPROXY=off GOFLAGS=-mod=mod \
		GOCACHE=$(GO_BUILD_CACHE_DIR) GOMODCACHE=$(GO_MOD_CACHE_DIR) \
		CGO_ENABLED=0 GOOS=$(GO_OS) GOARCH=$(GO_ARCH) GOARM64=$(GO_ARM64) \
		go build -trimpath -buildvcs=false -ldflags='-s -w' -o ufi-lcd .
endef

# golang-package.mk's InstallDev copies a GOPATH tree this package does not
# use, and nothing build-depends on it.
define Build/InstallDev
endef

define Package/ufi-lcd/install
	$(INSTALL_DIR) $(1)/usr/sbin
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/ufi-lcd $(1)/usr/sbin/ufi-lcd
	$(INSTALL_DIR) $(1)/etc/config
	$(INSTALL_CONF) ./files/etc/config/ufi-lcd $(1)/etc/config/ufi-lcd
	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_BIN) ./files/etc/init.d/ufi-lcd $(1)/etc/init.d/ufi-lcd
	$(INSTALL_BIN) ./files/etc/init.d/ufi-lcd-logo $(1)/etc/init.d/ufi-lcd-logo
	$(INSTALL_DIR) $(1)/lib/preinit
	$(INSTALL_DATA) ./files/lib/preinit/02_ufi_lcd_splash $(1)/lib/preinit/02_ufi_lcd_splash
	# Enabled in the image like lcd-dashboard; inert without the ufi_lcd
	# feature.
	$(INSTALL_DIR) $(1)/etc/rc.d
	$(LN) ../init.d/ufi-lcd-logo $(1)/etc/rc.d/S00ufi-lcd-logo
	$(LN) ../init.d/ufi-lcd $(1)/etc/rc.d/S97ufi-lcd
endef

$(eval $(call BuildPackage,ufi-lcd))
