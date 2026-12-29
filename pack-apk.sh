#!/bin/sh
# Build an OpenWrt 25.12 apk (adb v3) for tsrsd outside the OpenWrt build system. Needs docker.
#
#   ./pack-apk.sh <arch> [pkgarch]
#     arch:    aarch64 | x86_64   (selects openwrt/tsrsd/prebuilt/tsrsd-<arch>)
#     pkgarch: OpenWrt package arch (DISTRIB_ARCH in the router's /etc/openwrt_release).
#              Default: aarch64_cortex-a53 (MT7986A, MT7988DV) or x86_64; e.g. aarch64_generic
# Unsigned: install with `apk add --allow-untrusted`. For OpenWrt 24.10 see pack-ipk.sh.
set -eu
ARCH=${1:?arch: aarch64 or x86_64}
. "$(dirname "$0")/pack-common.sh"
PKGARCH=${2:-$(default_pkgarch "$ARCH")}
stage_tsrsd "$ARCH"
VERSION=$(pkg_version "$PKG")
make_apk tsrsd "$PKGARCH" "tsrsd-$VERSION-$PKGARCH.apk" \
	--info 'description:Tailscale-compatible kernel-TUN subnet router (tailscale-rs prototype)' \
	--info 'url:https://github.com/tailscale/tailscale-rs' \
	--info 'depends:libc kmod-tun ip-full'
