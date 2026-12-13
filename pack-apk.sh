#!/bin/sh
# Build an OpenWrt 25.12 apk (adb v3) for tsrsd outside the OpenWrt build system,
# mirroring include/package-pack.mk (default_postinst/default_prerm, .list, .conffiles).
#
#   ./pack-apk.sh <arch> [pkgarch]
#     arch:    aarch64 | arm               (selects openwrt/tsrsd/prebuilt/tsrsd-<arch>)
#     pkgarch: OpenWrt package arch, e.g. aarch64_cortex-a53 (default), aarch64_generic,
#              arm_cortex-a9_vfpv3-d16
# Unsigned: install with `apk add --allow-untrusted`.
set -eu
umask 022
HERE=$(cd "$(dirname "$0")" && pwd)
ARCH=${1:?arch}
PKGARCH=${2:-aarch64_cortex-a53}
PKG=$HERE/openwrt/tsrsd
VERSION=$(sed -n 's/^PKG_VERSION:=//p' "$PKG/Makefile")-r$(sed -n 's/^PKG_RELEASE:=//p' "$PKG/Makefile")
OUT=$HERE/dist; mkdir -p "$OUT"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
I=$T/idir; A=$T/adir; mkdir -p "$I" "$A"

install -Dm755 "$PKG/prebuilt/tsrsd-$ARCH"        "$I/usr/sbin/tsrsd"
install -Dm755 "$PKG/files/tsrsd.init"            "$I/etc/init.d/tsrsd"
install -Dm755 "$PKG/files/tsrsd-login"           "$I/usr/libexec/tsrsd-login"
install -Dm755 "$PKG/files/tsrsd-relogin"         "$I/usr/libexec/tsrsd-relogin"
install -Dm600 "$PKG/files/tsrsd.config"          "$I/etc/config/tsrsd"
install -Dm755 "$PKG/files/tsrsd.uci-defaults"    "$I/etc/uci-defaults/90-tsrsd-firewall"

mkdir -p "$I/lib/apk/packages"
(cd "$I" && find . -type f,l -printf "/%P\n" | sort) > "$I/lib/apk/packages/tsrsd.list"
printf '/etc/config/tsrsd\n' > "$I/lib/apk/packages/tsrsd.conffiles"
for f in $(cat "$I/lib/apk/packages/tsrsd.conffiles"); do
  [ -f "$I$f" ] && echo "$f $(sha256sum "$I$f" | cut -d' ' -f1)"
done > "$I/lib/apk/packages/tsrsd.conffiles_static"

cat > "$A/post-install" <<'EOF'
#!/bin/sh
[ "${IPKG_NO_SCRIPT}" = "1" ] && exit 0
[ -s ${IPKG_INSTROOT}/lib/functions.sh ] || exit 0
. ${IPKG_INSTROOT}/lib/functions.sh
export root="${IPKG_INSTROOT}"
export pkgname="tsrsd"
add_group_and_user
default_postinst
EOF
{ echo '#!/bin/sh'; echo 'export PKG_UPGRADE=1'; sed '/^#!/d' "$A/post-install"; } > "$A/post-upgrade"
cat > "$A/pre-deinstall" <<'EOF'
#!/bin/sh
[ -s ${IPKG_INSTROOT}/lib/functions.sh ] || exit 0
. ${IPKG_INSTROOT}/lib/functions.sh
export root="${IPKG_INSTROOT}"
export pkgname="tsrsd"
default_prerm
EOF
chmod 755 "$A"/*

out=tsrsd-$VERSION-$PKGARCH.apk
docker run --rm -v "$T:/w" -v "$OUT:/out" alpine:edge sh -ec "
  apk add -q apk-tools >/dev/null
  apk mkpkg \
    --info 'name:tsrsd' --info 'version:$VERSION' --info 'arch:$PKGARCH' \
    --info 'description:Tailscale-compatible kernel-TUN subnet router (tailscale-rs prototype)' \
    --info 'license:BSD-3-Clause' --info 'origin:tsrsd' --info 'url:https://github.com/tailscale/tailscale-rs' \
    --info 'maintainer:local' \
    --info 'depends:libc kmod-tun ip-full' \
    --script post-install:/w/adir/post-install --script post-upgrade:/w/adir/post-upgrade \
    --script pre-deinstall:/w/adir/pre-deinstall \
    --files /w/idir --output /out/$out
  chown $(id -u):$(id -g) /out/$out"
ls -l "$OUT/$out"
