#!/bin/sh
# Reproducible build of tsrsd static binaries for the OpenWrt package.
#
#   ./build.sh [aarch64] [x86_64] [arm]        (default: aarch64)
#
#   aarch64  routers (kernel 6.x, little memory): patches/common + patches/router, opt-level z
#   x86_64   OpenWrt x86/64, any 64-bit CPU: same source and options as aarch64
#   arm      i.MX6 head unit (Android 4.4, kernel 3.0): patches/common + patches/car, opt-level 3
#
# Needs: git, cargo/rustup (toolchain from rust-toolchain.toml), zig (C compiler for aws-lc),
# clang + ld.lld (linker; lld applies --fix-cortex-a53-843419, which rustc requests for aarch64).
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
WORK=${WORK:-/var/tmp/tsrs-src}
TARGET_DIR=${CARGO_TARGET_DIR:-/var/tmp/tsrs-build-pkg}
BASE=ba4cd06       # tailscale-rs main, 2026-12-03
ARCHES=${*:-aarch64}
# The package release the binary is built for. It ends up in the binary as "tsrsd-release:<release>"
# (tsrsd --version), and pack-common.sh and openwrt/tsrsd/Makefile refuse a binary of another one.
mk=$HERE/openwrt/tsrsd/Makefile
TSRSD_RELEASE=$(sed -n 's/^PKG_VERSION:=//p' "$mk")-r$(sed -n 's/^PKG_RELEASE:=//p' "$mk")
export TSRSD_RELEASE

# prepare_tree VARIANT: source tree $WORK/VARIANT with patches/common + patches/VARIANT applied.
prepare_tree() {
  src=$WORK/$1
  want=$(cat "$HERE"/patches/common/0*.patch "$HERE/patches/$1"/0*.patch | sha256sum | cut -d' ' -f1)
  if [ ! -d "$src/.git" ]; then
    mkdir -p "$WORK"
    git clone -q https://github.com/tailscale/tailscale-rs.git "$src"
    git -C "$src" checkout -q -b "tsrsd-$1" "$BASE"
    git -C "$src" -c user.name=tsrsd -c user.email=tsrsd@localhost am -q \
      "$HERE"/patches/common/0*.patch "$HERE/patches/$1"/0*.patch
    echo "$want" > "$src/.git/tsrsd-patches"
  elif [ "$(cat "$src/.git/tsrsd-patches" 2>/dev/null)" != "$want" ]; then
    echo "$src was made from other patches; move it away (or finish git am) and retry" >&2
    exit 1
  fi
}

# kameo 0.21.1 with the forward/try_forward fix, referenced by [patch.crates-io] as ../vendor/kameo
for arch in $ARCHES; do
  case $arch in
    aarch64|x86_64) prepare_tree router; any=router ;;
    arm)     prepare_tree car; any=car ;;
    *) echo "unknown arch $arch" >&2; exit 1 ;;
  esac
done
KAMEO_SHA256=$(git -C "$WORK/$any" show "$BASE:Cargo.lock" | grep -A3 '^name = "kameo"$' | sed -n 's/^checksum = "\(.*\)"$/\1/p')
[ -n "$KAMEO_SHA256" ] || { echo "no kameo checksum" >&2; exit 1; }
if [ ! -d "$WORK/vendor/kameo" ]; then
  mkdir -p "$WORK/vendor"
  curl -fsSL -o "$WORK/vendor/kameo.crate" https://static.crates.io/crates/kameo/kameo-0.21.1.crate
  echo "$KAMEO_SHA256  $WORK/vendor/kameo.crate" | sha256sum -c - >/dev/null
  tar -xzf "$WORK/vendor/kameo.crate" -C "$WORK/vendor" && mv "$WORK/vendor/kameo-0.21.1" "$WORK/vendor/kameo"
  (cd "$WORK" && patch -s -p1 < "$HERE/patches/kameo-0.21.1-forward-fix.diff")
fi

# zig as the C compiler for aws-lc (musl headers for any target). It must not add UBSan.
ZW="$WORK/zigcc"; mkdir -p "$ZW"
for t in aarch64-linux-musl x86_64-linux-musl arm-linux-musleabihf; do
  cat > "$ZW/cc-$t" <<EOF
#!/bin/sh
n=\$#; i=0
while [ \$i -lt \$n ]; do a=\$1; shift; i=\$((i+1)); case "\$a" in --target=*|-Wl,--fix-cortex-a53-843419) ;; *) set -- "\$@" "\$a";; esac; done
exec zig cc -target $t \$( [ $t = arm-linux-musleabihf ] && echo -mcpu=cortex_a9 ) -fno-sanitize=all "\$@"
EOF
  chmod +x "$ZW/cc-$t"
done
printf '#!/bin/sh\nexec zig ar "$@"\n' > "$ZW/ar"; chmod +x "$ZW/ar"

mkdir -p "$HERE/openwrt/tsrsd/prebuilt"
for arch in $ARCHES; do
  case $arch in
    aarch64) rt=aarch64-unknown-linux-musl;      zt=aarch64-linux-musl; extra=""; variant=router; opt=z ;;
    x86_64)  rt=x86_64-unknown-linux-musl;       zt=x86_64-linux-musl; extra=""; variant=router; opt=z ;;
    arm)     rt=armv7-unknown-linux-musleabihf;  zt=arm-linux-musleabihf; extra="-C target-cpu=cortex-a9"; variant=car; opt=3 ;;  # i.MX6 (Cortex-A9, VFPv3, NEON)
    *) echo "unknown arch $arch" >&2; exit 1 ;;
  esac
  cd "$WORK/$variant"
  rustup target add "$rt" >/dev/null 2>&1 || true
  RT_UP=$(echo "$rt" | tr 'a-z-' 'A-Z_')
  env "CC_$(echo $rt | tr - _)=$ZW/cc-$zt" "AR_$(echo $rt | tr - _)=$ZW/ar" \
      "CFLAGS_$(echo $rt | tr - _)=-fno-sanitize=all" \
      "CARGO_TARGET_${RT_UP}_LINKER=clang" \
      "CARGO_TARGET_${RT_UP}_RUSTFLAGS=-C link-arg=--target=$rt -C link-arg=-fuse-ld=lld -C link-arg=-Wno-unused-command-line-argument $extra" \
      CARGO_PROFILE_RELEASE_OPT_LEVEL=$opt CARGO_PROFILE_RELEASE_CODEGEN_UNITS=1 \
      CARGO_PROFILE_RELEASE_PANIC=unwind CARGO_TARGET_DIR="$TARGET_DIR" \
      cargo build -q --release --target "$rt" -p tsrsd
  grep -qF "tsrsd-release:$TSRSD_RELEASE" "$TARGET_DIR/$rt/release/tsrsd" || { echo "no release mark in the binary" >&2; exit 1; }
  install -m755 "$TARGET_DIR/$rt/release/tsrsd" "$HERE/openwrt/tsrsd/prebuilt/tsrsd-$arch"
  ls -l "$HERE/openwrt/tsrsd/prebuilt/tsrsd-$arch"
done
