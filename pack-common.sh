# Shared by the pack-*.sh scripts: what goes into the packages and their install scripts, so the
# apk (OpenWrt 25.12) and the ipk (24.10) can't drift apart. Mirrors include/package-pack.mk.
umask 022
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=${OUT:-$HERE/dist}   # apk files go here, ipk files to 24.10/ below it
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
I=$T/idir; A=$T/adir; mkdir -p "$I" "$A"

pkg_version() { # <package directory>
	echo "$(sed -n 's/^PKG_VERSION:=//p' "$1/Makefile")-r$(sed -n 's/^PKG_RELEASE:=//p' "$1/Makefile")"
}

# OpenWrt's name for the package architecture when none is given.
default_pkgarch() { # <arch>
	case $1 in
		aarch64) echo aarch64_cortex-a53 ;;   # all of mediatek/filogic: MT7981, MT7986, MT7988
		x86_64)  echo x86_64 ;;
		*) echo "unknown arch $1 (aarch64 or x86_64)" >&2; return 1 ;;
	esac
}

# Replace the running process on an upgrade; see Package/tsrsd/postinst in openwrt/tsrsd/Makefile.
TSRSD_POSTINST='[ -n "${IPKG_INSTROOT}" ] || [ "${PKG_UPGRADE}" != 1 ] || /etc/init.d/tsrsd restart'

stage_tsrsd() { # <arch>: fill $I and $A
	PKG=$HERE/openwrt/tsrsd
	[ -f "$PKG/prebuilt/tsrsd-$1" ] || { echo "no prebuilt/tsrsd-$1, run ./build.sh $1 first" >&2; exit 1; }
	install -Dm755 "$PKG/prebuilt/tsrsd-$1"           "$I/usr/sbin/tsrsd"
	# The binary must be the build for this release (build.sh marks it), not one left over.
	rel=$(pkg_version "$PKG")
	grep -qF -e "tsrsd-release:$rel" "$I/usr/sbin/tsrsd" || {
		echo "prebuilt/tsrsd-$1 isn't the $rel build (tsrsd --version tells which), run ./build.sh $1" >&2; exit 1; }
	install -Dm755 "$PKG/files/tsrsd.init"            "$I/etc/init.d/tsrsd"
	install -Dm755 "$PKG/files/tsrsd-login"           "$I/usr/libexec/tsrsd-login"
	install -Dm755 "$PKG/files/tsrsd-relogin"         "$I/usr/libexec/tsrsd-relogin"
	install -Dm600 "$PKG/files/tsrsd.config"          "$I/etc/config/tsrsd"
	install -Dm755 "$PKG/files/tsrsd.uci-defaults"    "$I/etc/uci-defaults/90-tsrsd-firewall"
	# The node's identity lives in /etc/tsrsd: keep it across a firmware upgrade (sysupgrade).
	mkdir -p "$I/lib/upgrade/keep.d"
	echo /etc/tsrsd/ > "$I/lib/upgrade/keep.d/tsrsd"
	echo /etc/config/tsrsd > "$A/conffiles"
	echo "$TSRSD_POSTINST" > "$A/postinst-pkg"
}

stage_luci() { # [authkey-file]: fill $I; sets $suffix
	PKG=$HERE/openwrt/luci-app-tsrsd
	mkdir -p "$I/www"
	cp -r "$PKG/htdocs/." "$I/www/"
	cp -r "$PKG/root/." "$I/"
	# Explicit modes: don't inherit the caller's umask (uhttpd/rpcd must read these files).
	find "$I" -type d -exec chmod 0755 {} +
	find "$I" -type f -exec chmod 0644 {} +
	chmod 0755 "$I"/usr/libexec/tsrsd-*
	suffix=
	[ -n "${1:-}" ] || return 0
	key=$(tr -d ' \n\r' < "$1")
	case "$key" in tskey-*) ;; *) echo "not a tskey: $1" >&2; exit 1;; esac
	sed -i "s|@DEFAULT_AUTH_KEY@|$key|" "$I/www/luci-static/resources/view/tsrsd/overview.js"
	suffix=-TESTKEY
}

LUCI_POSTINST='[ -n "${IPKG_INSTROOT}" ] || { rm -f /tmp/luci-indexcache.*; rm -rf /tmp/luci-modulecache/; killall -HUP rpcd 2>/dev/null; }'

# make_apk NAME PKGARCH OUTFILE APK-INFO... : $I and $A -> $OUT/OUTFILE (adb v3). Needs docker.
make_apk() {
	name=$1 out=$3 arch=$2; shift 3
	mkdir -p "$I/lib/apk/packages" "$OUT"
	(cd "$I" && find . -type f,l -printf "/%P\n" | sort) > "$T/list"
	mv "$T/list" "$I/lib/apk/packages/$name.list"
	if [ -f "$A/conffiles" ]; then
		mv "$A/conffiles" "$I/lib/apk/packages/$name.conffiles"
		for f in $(cat "$I/lib/apk/packages/$name.conffiles"); do
			[ -f "$I$f" ] && echo "$f $(sha256sum "$I$f" | cut -d' ' -f1)"
		done > "$I/lib/apk/packages/$name.conffiles_static"
	fi
	{
		cat <<-EOT
			#!/bin/sh
			[ "\${IPKG_NO_SCRIPT}" = "1" ] && exit 0
			[ -s \${IPKG_INSTROOT}/lib/functions.sh ] || exit 0
			. \${IPKG_INSTROOT}/lib/functions.sh
			export root="\${IPKG_INSTROOT}"
			export pkgname="$name"
			add_group_and_user
			default_postinst
		EOT
		[ ! -f "$A/postinst-pkg" ] || { cat "$A/postinst-pkg"; echo 'exit 0'; }
	} > "$A/post-install"
	{ echo '#!/bin/sh'; echo 'export PKG_UPGRADE=1'; sed '/^#!/d' "$A/post-install"; } > "$A/post-upgrade"
	cat > "$A/pre-deinstall" <<-EOT
		#!/bin/sh
		[ -s \${IPKG_INSTROOT}/lib/functions.sh ] || exit 0
		. \${IPKG_INSTROOT}/lib/functions.sh
		export root="\${IPKG_INSTROOT}"
		export pkgname="$name"
		default_prerm
	EOT
	chmod 755 "$A"/post-* "$A"/pre-*
	docker run --rm -v "$T:/w" -v "$OUT:/out" alpine:edge sh -ec '
		out=$1 owner=$2; shift 2
		apk mkpkg --help 2>&1 | grep -q "creates a package" || apk add -q apk-tools >/dev/null
		apk mkpkg --no-network "$@" --script post-install:/w/adir/post-install --script post-upgrade:/w/adir/post-upgrade \
			--script pre-deinstall:/w/adir/pre-deinstall --files /w/idir --output "/out/$out"
		chown "$owner" "/out/$out"' sh "$out" "$(id -u):$(id -g)" \
		--info "name:$name" --info "version:$VERSION" --info "arch:$arch" --info "origin:$name" \
		--info 'license:BSD-3-Clause' --info 'maintainer:local' "$@"
	ls -l "$OUT/$out"
}

# make_ipk NAME PKGARCH OUTFILE DEPENDS SECTION DESCRIPTION: $I and $A -> $OUT/24.10/OUTFILE.
# Same layout as scripts/ipkg-build: a gzipped tar of debian-binary, data.tar.gz and control.tar.gz.
make_ipk() {
	name=$1 out=$3; C=$T/control P=$T/ipk; mkdir -p "$C" "$P" "$OUT/24.10"
	[ ! -f "$A/conffiles" ] || install -m644 "$A/conffiles" "$C/conffiles"
	[ ! -f "$A/postinst-pkg" ] || install -m755 "$A/postinst-pkg" "$C/postinst-pkg"
	cat > "$C/postinst" <<-'EOT'
		#!/bin/sh
		[ "${IPKG_NO_SCRIPT}" = "1" ] && exit 0
		[ -s ${IPKG_INSTROOT}/lib/functions.sh ] || exit 0
		. ${IPKG_INSTROOT}/lib/functions.sh
		default_postinst $0 $@
	EOT
	cat > "$C/prerm" <<-'EOT'
		#!/bin/sh
		[ -s ${IPKG_INSTROOT}/lib/functions.sh ] || exit 0
		. ${IPKG_INSTROOT}/lib/functions.sh
		default_prerm $0 $@
	EOT
	chmod 755 "$C/postinst" "$C/prerm"
	pack() { tar --format=gnu --numeric-owner --owner=0 --group=0 --sort=name -cf - "$@" | gzip -n; }
	(cd "$I" && pack .) > "$P/data.tar.gz"
	cat > "$C/control" <<-EOT
		Package: $name
		Version: $VERSION
		Depends: $4
		Source: $name
		SourceName: $name
		License: BSD-3-Clause
		Section: $5
		Maintainer: local
		Architecture: $2
		Installed-Size: $(gzip -dc "$P/data.tar.gz" | wc -c)
		Description:  $6
	EOT
	(cd "$C" && pack .) > "$P/control.tar.gz"
	echo 2.0 > "$P/debian-binary"
	(cd "$P" && pack ./debian-binary ./data.tar.gz ./control.tar.gz) > "$OUT/24.10/$out"
	ls -l "$OUT/24.10/$out"
}
