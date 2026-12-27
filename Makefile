include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-lte-stick
# "?=" so the release workflow / CI can override via environment (git tag);
# plain buildroot builds keep the defaults below.
PKG_VERSION?=1.0.1
PKG_RELEASE?=1

PKG_LICENSE:=GPL-3.0-or-later
PKG_MAINTAINER:=Christian Kühnel <christian.kuehnel@gmail.com>

PKG_BUILD_DIR:=$(BUILD_DIR)/$(PKG_NAME)

include $(INCLUDE_DIR)/package.mk

define Package/$(PKG_NAME)
  PKGARCH:=all
  SECTION:= luci
  CATEGORY:= LuCI
  TITLE:= ZTE LTE/USB stick status monitor (RSRP, PPP status)
  DEPENDS:= +luci-base +luci-lib-jsonc +curl +lua
endef

define Package/$(PKG_NAME)/description
  LuCI app that shows the cellular status of a ZTE USB LTE stick
  (ZTE "goform" web API): LTE registration, RSRP signal quality,
  PPP status and an end-to-end ping. Provides a collectd exec
  script so values can be graphed with luci-app-statistics.
endef

define Build/Prepare
	mkdir -p $(PKG_BUILD_DIR)
endef

define Build/Compile
endef

define Package/$(PKG_NAME)/install
	$(INSTALL_DIR) $(1)/usr/lib/lua/luci
	$(CP) ./luasrc/* $(1)/usr/lib/lua/luci/
	$(CP) ./root/*  $(1)/
endef

$(eval $(call BuildPackage,$(PKG_NAME)))
