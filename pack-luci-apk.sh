#!/bin/sh
# Build luci-app-tsrsd (noarch) as an OpenWrt 25.12 apk. Needs docker.
#   ./pack-luci-apk.sh                 # release: empty auth key field
#   ./pack-luci-apk.sh <authkey-file>  # TEST build: field pre-filled with that key (do not share!)
set -eu
. "$(dirname "$0")/pack-common.sh"
stage_luci "${1:-}"
VERSION=$(pkg_version "$PKG")
echo "$LUCI_POSTINST" > "$A/postinst-pkg"
make_apk luci-app-tsrsd noarch "luci-app-tsrsd-$VERSION$suffix-noarch.apk" \
	--info 'description:LuCI support for tsrsd (Tailscale-compatible subnet router)' \
	--info 'depends:libc tsrsd>=0.1.0-r9 luci-base'
