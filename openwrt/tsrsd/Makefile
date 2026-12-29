# OpenWrt / ImmortalWrt package for tsrsd (prebuilt static binary).
#
# Put this directory under package/ (or a local feed), run `make menuconfig`
# (Network -> VPN -> tsrsd) and build. The binary is a fully static musl build,
# produced by ../../build.sh, one per target ARCH:
#   prebuilt/tsrsd-aarch64   (filogic/MT798x: linked with --fix-cortex-a53-843419)
#   prebuilt/tsrsd-arm       (armv7 hard-float)

include $(TOPDIR)/rules.mk

PKG_NAME:=tsrsd
PKG_VERSION:=0.1.0
PKG_RELEASE:=10
PKG_LICENSE:=BSD-3-Clause
PKG_LICENSE_FILES:=LICENSE

include $(INCLUDE_DIR)/package.mk

define Package/tsrsd
  SECTION:=net
  CATEGORY:=Network
  SUBMENU:=VPN
  TITLE:=Tailscale-compatible kernel-TUN subnet router (tailscale-rs, prototype)
  DEPENDS:=@(aarch64||arm) +kmod-tun +ip-full
endef

define Package/tsrsd/description
  Small, garbage-collector-free Tailscale node for routers, built on tailscale-rs.
  Advertises and accepts subnet routes over a kernel TUN device; the kernel does
  the forwarding. Prototype: no MagicDNS, exit nodes, Tailscale SSH or Taildrop.
endef

define Package/tsrsd/conffiles
/etc/config/tsrsd
/etc/tsrsd/
endef

define Build/Compile
endef

define Package/tsrsd/install
	$(INSTALL_DIR) $(1)/usr/sbin $(1)/usr/libexec $(1)/etc/init.d $(1)/etc/config $(1)/etc/uci-defaults
	$(INSTALL_BIN) ./prebuilt/tsrsd-$(ARCH) $(1)/usr/sbin/tsrsd
	$(INSTALL_BIN) ./files/tsrsd.init $(1)/etc/init.d/tsrsd
	$(INSTALL_BIN) ./files/tsrsd-login $(1)/usr/libexec/tsrsd-login
	$(INSTALL_BIN) ./files/tsrsd-relogin $(1)/usr/libexec/tsrsd-relogin
	$(INSTALL_CONF) ./files/tsrsd.config $(1)/etc/config/tsrsd
	$(INSTALL_BIN) ./files/tsrsd.uci-defaults $(1)/etc/uci-defaults/90-tsrsd-firewall
endef

$(eval $(call BuildPackage,tsrsd))
