# LuCI app for tsrsd. Build inside a LuCI feed (feeds/luci/applications/luci-app-tsrsd)
# or with ../../pack-apk.sh-style packing (see ../../pack-luci-apk.sh).
include $(TOPDIR)/rules.mk

LUCI_TITLE:=LuCI support for tsrsd (Tailscale-compatible subnet router)
LUCI_DEPENDS:=+tsrsd +luci-base
LUCI_PKGARCH:=all

PKG_LICENSE:=BSD-3-Clause
PKG_VERSION:=0.1.0
PKG_RELEASE:=5

include $(TOPDIR)/feeds/luci/luci.mk

# call BuildPackage - OpenWrt buildroot signature
