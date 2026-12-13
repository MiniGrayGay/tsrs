#!/bin/sh
# Build luci-app-tsrsd (noarch) as an OpenWrt 25.12 apk, mirroring luci.mk/package-pack.mk.
#   ./pack-luci-apk.sh                 # release: empty auth key field
#   ./pack-luci-apk.sh <authkey-file>  # TEST build: field pre-filled with that key (do not share!)
set -eu
umask 022
HERE=$(cd "$(dirname "$0")" && pwd)
PKG=$HERE/openwrt/luci-app-tsrsd
VERSION=$(sed -n 's/^PKG_VERSION:=//p' "$PKG/Makefile")-r$(sed -n 's/^PKG_RELEASE:=//p' "$PKG/Makefile")
OUT=$HERE/dist; mkdir -p "$OUT"
KEYFILE=${1:-}
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
I=$T/idir; A=$T/adir; mkdir -p "$I" "$A"

mkdir -p "$I/www"
cp -r "$PKG/htdocs/." "$I/www/"
cp -r "$PKG/root/." "$I/"
# Explicit modes: don't inherit the caller's umask (uhttpd/rpcd must read these files).
find "$I" -type d -exec chmod 0755 {} +
find "$I" -type f -exec chmod 0644 {} +
chmod 0755 "$I"/usr/libexec/tsrsd-*
VIEW=$I/www/luci-static/resources/view/tsrsd/overview.js
if [ -n "$KEYFILE" ]; then
  key=$(tr -d ' \n\r' < "$KEYFILE")
  case "$key" in tskey-*) ;; *) echo "not a tskey: $KEYFILE" >&2; exit 1;; esac
  sed -i "s|@DEFAULT_AUTH_KEY@|$key|" "$VIEW"
  suffix=-TESTKEY
else
  suffix=
fi

mkdir -p "$I/lib/apk/packages"
(cd "$I" && find . -type f,l -printf "/%P\n" | sort) > "$I/lib/apk/packages/luci-app-tsrsd.list"

cat > "$A/post-install" <<'EOS'
#!/bin/sh
[ "${IPKG_NO_SCRIPT}" = "1" ] && exit 0
[ -s ${IPKG_INSTROOT}/lib/functions.sh ] || exit 0
. ${IPKG_INSTROOT}/lib/functions.sh
export root="${IPKG_INSTROOT}"
export pkgname="luci-app-tsrsd"
add_group_and_user
default_postinst
[ -n "${IPKG_INSTROOT}" ] || { rm -f /tmp/luci-indexcache.*; rm -rf /tmp/luci-modulecache/; killall -HUP rpcd 2>/dev/null; }
exit 0
EOS
{ echo '#!/bin/sh'; echo 'export PKG_UPGRADE=1'; sed '/^#!/d' "$A/post-install"; } > "$A/post-upgrade"
cat > "$A/pre-deinstall" <<'EOS'
#!/bin/sh
[ -s ${IPKG_INSTROOT}/lib/functions.sh ] || exit 0
. ${IPKG_INSTROOT}/lib/functions.sh
export root="${IPKG_INSTROOT}"
export pkgname="luci-app-tsrsd"
default_prerm
EOS
chmod 755 "$A"/*

out=luci-app-tsrsd-$VERSION$suffix-noarch.apk
docker run --rm -v "$T:/w" -v "$OUT:/out" alpine:edge sh -ec "
  apk add -q apk-tools >/dev/null
  apk mkpkg \
    --info 'name:luci-app-tsrsd' --info 'version:$VERSION' --info 'arch:noarch' \
    --info 'description:LuCI support for tsrsd (Tailscale-compatible subnet router)' \
    --info 'license:BSD-3-Clause' --info 'origin:luci-app-tsrsd' --info 'maintainer:local' \
    --info 'depends:libc tsrsd>=0.1.0-r6 luci-base' \
    --script post-install:/w/adir/post-install --script post-upgrade:/w/adir/post-upgrade \
    --script pre-deinstall:/w/adir/pre-deinstall \
    --files /w/idir --output /out/$out
  chown $(id -u):$(id -g) /out/$out"
ls -l "$OUT/$out"
