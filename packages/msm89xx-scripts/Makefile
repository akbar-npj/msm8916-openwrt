# SPDX-License-Identifier: GPL-2.0-only

include $(TOPDIR)/rules.mk

PKG_NAME:=msm89xx-scripts
PKG_VERSION:=1.0
PKG_RELEASE:=34

PKG_LICENSE:=GPL-2.0-only
PKG_MAINTAINER:=akbar-npj

include $(INCLUDE_DIR)/package.mk

# tc-tiny is named explicitly rather than the virtual "tc": tc-full needs
# libxtables12, which this nftables-only feed does not carry, so the virtual
# name resolves to a package that cannot be installed.  tc-tiny drives cake
# (a kernel module) just as well.
define Package/$(PKG_NAME)
	SECTION:=utils
	CATEGORY:=Utilities
	TITLE:=LED monitors, clock/timezone and station-mode helpers for the msm89xx boards
	DEPENDS:=+procd +dbus-utils +tc-tiny +kmod-ifb +kmod-sched-cake
	PKGARCH:=all
endef

define Package/$(PKG_NAME)/description
	The userspace half of the msm89xx board support: the modem and Wi-Fi LED
	monitors with their procd services, the boot blink, time-sync (clock
	restore from the last saved time plus NITZ/geo timezone detection, since
	these boards have no usable RTC), the Wi-Fi station (repeater)
	helpers that luci-app-wifi-sta drives, and the optional cake shaper for
	the LTE WAN.

	These used to be shipped inside the target's base-files, which made them
	unreachable without a full firmware flash.  As a package they can be
	rebuilt and pushed through the signed package feed (PKG_RELEASE bump), so
	an LED or station fix no longer costs a sysupgrade.

	voip-qos keeps cake + outer DSCP marks on the live uplink so a call keeps
	the Voice tin while bulk traffic shares the Tailscale tunnel; it is
	opt-in (voip-qos.general.enabled).  tailscale-guard restarts tailscaled
	when its data plane desyncs while the control plane still looks healthy;
	tailscale-service-sync keeps the feed tailscale service enablement in
	step with restored config and preserves it across sysupgrade.

	Boot-critical pieces deliberately stay in base-files: /etc/diag.sh, the
	/lib/preinit hooks and /lib/batteryless.sh, because they must exist before
	any package could be installed and are owned by the stock base-files.
endef

# Files-only package: nothing to configure or compile.  Build/Compile must be
# stubbed or the build system falls through to a default `make -C
# $(PKG_BUILD_DIR)`, which fails with "No targets specified and no makefile
# found" on a clean build.  (Build/Prepare is left at its default, which only
# creates the build directory.)
define Build/Compile
endef

define Package/$(PKG_NAME)/conffiles
/etc/config/leds
/etc/config/modem-led-monitor
/etc/config/uplink
/etc/config/voip-qos
/etc/config/tailscale-guard
/etc/config/sqm-cake
endef

define Package/$(PKG_NAME)/install
	$(INSTALL_DIR) $(1)
	$(CP) ./root/* $(1)/
	$(INSTALL_DIR) $(1)/etc/rc.d
	$(LN) ../init.d/tailscale-service-sync $(1)/etc/rc.d/S79tailscale-service-sync
endef

$(eval $(call BuildPackage,$(PKG_NAME)))
