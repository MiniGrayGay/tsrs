# OpenWrt / ImmortalWrt package for tsrsd (prebuilt static binary).
#
# Run ../../build.sh for the target first, then put this directory under package/ (or a local
# feed), run `make menuconfig` (Network -> VPN -> tsrsd) and build. The binary is a fully static
# musl build, one per target ARCH (not kept in git):
#   prebuilt/tsrsd-aarch64   (filogic: MT7986, MT7988, ...; linked with --fix-cortex-a53-843419)
#   prebuilt/tsrsd-x86_64    (x86/64)
# build.sh marks the binary with this Makefile's release ("tsrsd-release:0.1.0-rN", see
# tsrsd --version); the build stops if prebuilt/ holds a binary of another release. So after
# changing PKG_RELEASE, run build.sh again.
# prebuilt/tsrsd-arm is the build for the Android head unit: it needs a Cortex-A9 with NEON and
# doesn't know the options this package's init script passes, so there is no arm package.

include $(TOPDIR)/rules.mk

PKG_NAME:=tsrsd
PKG_VERSION:=0.1.0
PKG_RELEASE:=12
PKG_LICENSE:=BSD-3-Clause
PKG_LICENSE_FILES:=LICENSE

include $(INCLUDE_DIR)/package.mk

define Package/tsrsd
  SECTION:=net
  CATEGORY:=Network
  SUBMENU:=VPN
  TITLE:=Tailscale-compatible kernel-TUN subnet router (tailscale-rs, prototype)
  DEPENDS:=@(aarch64||x86_64) +kmod-tun +ip-full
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

# opkg stops the service before an upgrade, apk (OpenWrt 25.12) doesn't: "start" would then leave the
# old process running if no option changed, and LuCI wouldn't find it, as its program file is gone.
# Same text as TSRSD_POSTINST in ../../pack-common.sh.
define Package/tsrsd/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || [ "$${PKG_UPGRADE}" != 1 ] || /etc/init.d/tsrsd restart
endef

define Build/Compile
	@grep -qF "tsrsd-release:$(PKG_VERSION)-r$(PKG_RELEASE)" ./prebuilt/tsrsd-$(ARCH) 2>/dev/null || { \
		echo "prebuilt/tsrsd-$(ARCH) is missing or isn't the $(PKG_VERSION)-r$(PKG_RELEASE) build: run build.sh $(ARCH) in the tsrs repository" >&2; \
		exit 1; }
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
