# SPDX-License-Identifier: BSD-3-Clause

include $(TOPDIR)/rules.mk

PKG_NAME:=rmtfs
PKG_VERSION:=1.0
PKG_RELEASE:=1

PKG_SOURCE_PROTO:=git
PKG_SOURCE_URL:=https://github.com/linux-msm/rmtfs
PKG_SOURCE_VERSION:=586372e575f5cc1a7cbb170219ab6df98f394cae
# sha256 of the generated git tarball; without it download.mk force-refetches
# the source on every build (a github hiccup then kills the whole build).
PKG_MIRROR_HASH:=c18b710165bcf6b62b101126ee9db2e63655bb83461eafec65e8fd6d771d961e

PKG_LICENSE:=BSD-3-Clause
PKG_LICENSE_FILES:=LICENSE
PKG_MAINTAINER:=Miguel Fuertes <hkfuertes@gmail.com>

PKG_BUILD_PARALLEL:=1
PKG_BUILD_DEPENDS:=libudev-zero qrtr

include $(INCLUDE_DIR)/package.mk

TARGET_CFLAGS += -I$(STAGING_DIR)/usr/include
TARGET_LDFLAGS += -L$(STAGING_DIR)/usr/lib -lqrtr -ludev -lpthread

MAKE_FLAGS += \
	CC="$(TARGET_CC)" \
	CFLAGS="$(TARGET_CFLAGS)" \
	LDFLAGS="$(TARGET_LDFLAGS)"

define Package/rmtfs
	SECTION:=utils
	CATEGORY:=Utilities
	TITLE:=Qualcomm Remote Filesystem service daemon
	DEPENDS:=+libudev-zero +libqrtr +qrtr-utils
endef

define Build/Compile
	$(call Build/Compile/Default,rmtfs)
endef

define Package/rmtfs/install
	$(INSTALL_DIR) $(1)/usr/sbin
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/rmtfs $(1)/usr/sbin/
	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_BIN) ./files/rmtfs.init $(1)/etc/init.d/rmtfs
endef

$(eval $(call BuildPackage,rmtfs))
