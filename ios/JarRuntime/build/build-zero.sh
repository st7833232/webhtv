#!/bin/bash
# OpenJDK Zero (interpreter only, no JIT) as static libraries for iOS (W-338).
# Usage: build-zero.sh ios|ios-simulator
# Needs: Xcode, autoconf, a JDK 26 boot JDK at $WORK/boot-jdk (Temurin 26.0.2.1+1, sha256 checked).
# Output: $WORK/src/openjdk-mobile/build/<conf>/images/static-libs/lib and .../jdk/modules
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
WORK="${W338_WORK:-$HOME/.cache/w338}"
SOURCE="$WORK/src/openjdk-mobile"
REVISION=c1ed06aaef34c8dccf71e236d1ffa20918a77cfb
BOOT="$WORK/boot-jdk/jdk-26.0.2.1+1/Contents/Home"
TARGET="${1:?ios|ios-simulator}"
case "$TARGET" in
  ios) SDK=iphoneos; CONF=ios-aarch64-zero-release; MINIMUM=-miphoneos-version-min=16.0 ;;
  ios-simulator) SDK=iphonesimulator; CONF=ios-aarch64-zero-simulator; MINIMUM=-mios-simulator-version-min=16.0 ;;
  *) echo "usage: $0 ios|ios-simulator" >&2; exit 2 ;;
esac
if [ ! -x "$BOOT/bin/java" ]; then
  curl -fL --retry 2 -o "$WORK/boot-jdk.tar.gz" 'https://github.com/adoptium/temurin26-binaries/releases/download/jdk-26.0.2.1%2B1/OpenJDK26U-jdk_aarch64_mac_hotspot_26.0.2.1_1.tar.gz'
  echo "8c77a069a150c5b1c80280269ba062463053ebb7619ddef38dcfe3921fc60bdd  $WORK/boot-jdk.tar.gz" | shasum -a 256 -c -
  mkdir -p "$WORK/boot-jdk" && tar -xzf "$WORK/boot-jdk.tar.gz" -C "$WORK/boot-jdk"
fi
if [ ! -d "$SOURCE/.git" ]; then
  git init -q "$SOURCE" && git -C "$SOURCE" remote add origin https://github.com/openjdk/mobile.git
fi
if [ "$(git -C "$SOURCE" rev-parse HEAD 2>/dev/null)" != "$REVISION" ]; then
  git -C "$SOURCE" fetch -q --depth 1 origin "$REVISION" && git -C "$SOURCE" checkout -q --detach FETCH_HEAD
fi
PATCH="$HERE/patches/openjdk-ios-zero.patch"
git -C "$SOURCE" apply --check "$PATCH" 2>/dev/null && git -C "$SOURCE" apply "$PATCH" || git -C "$SOURCE" apply --reverse --check "$PATCH"
"$HERE/build-libffi.sh" "$TARGET"
FFI="$WORK/libffi-$TARGET/install"
SYSROOT="$(xcrun --sdk "$SDK" --show-sdk-path)"
# CUPS is only read by java.desktop, which is never built; the macOS SDK headers satisfy configure.
CUPS="$(xcrun --sdk macosx --show-sdk-path)/usr/include"
cd "$SOURCE"
[ -f "build/$CONF/spec.gmk" ] || sh configure --with-conf-name="$CONF" --disable-warnings-as-errors \
  --openjdk-target=aarch64-macos-ios --with-jvm-variants=zero --with-boot-jdk="$BOOT" \
  --with-libffi-include="$FFI/include" --with-libffi-lib="$FFI/lib" --with-cups-include="$CUPS" \
  --with-sysroot="$SYSROOT" --with-extra-cflags="$MINIMUM" --with-extra-cxxflags="$MINIMUM" --with-extra-ldflags="$MINIMUM"
# java-only targets stay in a separate make call: OpenJDK otherwise skips native prerequisites.
make CONF="$CONF" JOBS="${JOBS:-4}" hotspot-static-libs java.base-static-libs
make CONF="$CONF" JOBS="${JOBS:-4}" java.logging-java jdk.unsupported-java jdk.charsets-java
make CONF="$CONF" static-libs-image-only
test -f "build/$CONF/images/static-libs/lib/zero/libjvm.a"
echo "OK $CONF"
