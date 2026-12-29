#!/bin/sh
# Build an OpenWrt 24.10 ipk for tsrsd outside the OpenWrt build system. Needs only tar and gzip.
#
#   ./pack-ipk.sh <arch> [pkgarch]     (see pack-apk.sh)
# Output: dist/24.10/. Install with `opkg install`.
set -eu
ARCH=${1:?arch: aarch64 or x86_64}
. "$(dirname "$0")/pack-common.sh"
PKGARCH=${2:-$(default_pkgarch "$ARCH")}
stage_tsrsd "$ARCH"
VERSION=$(pkg_version "$PKG")
make_ipk tsrsd "$PKGARCH" "tsrsd_${VERSION}_$PKGARCH.ipk" 'libc, kmod-tun, ip-full' net \
	'Tailscale-compatible kernel-TUN subnet router (tailscale-rs prototype)'
