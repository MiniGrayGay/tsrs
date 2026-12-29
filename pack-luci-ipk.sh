#!/bin/sh
# Build luci-app-tsrsd as an OpenWrt 24.10 ipk (all architectures). Same argument as pack-luci-apk.sh.
# Output: dist/24.10/.
set -eu
. "$(dirname "$0")/pack-common.sh"
stage_luci "${1:-}"
VERSION=$(pkg_version "$PKG")
echo "$LUCI_POSTINST" > "$A/postinst-pkg"
make_ipk luci-app-tsrsd all "luci-app-tsrsd_${VERSION}${suffix}_all.ipk" \
	'libc, tsrsd (>= 0.1.0-r9), luci-base' luci \
	'LuCI support for tsrsd (Tailscale-compatible subnet router)'
