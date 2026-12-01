#!/bin/bash
# Static libffi 3.4.8 for one Apple platform (W-338). Zero calls JNI natives through libffi.
# Usage: build-libffi.sh ios|ios-simulator   (output: $WORK/libffi-<target>/install)
set -euo pipefail
WORK="${W338_WORK:-$HOME/.cache/w338}"
TARGET="${1:?ios|ios-simulator}"
case "$TARGET" in
  ios) SDK=iphoneos; TRIPLE=arm64-apple-ios16.0 ;;
  ios-simulator) SDK=iphonesimulator; TRIPLE=arm64-apple-ios16.0-simulator ;;
  *) echo "usage: $0 ios|ios-simulator" >&2; exit 2 ;;
esac
ARCHIVE="$WORK/libffi-3.4.8.tar.gz"
mkdir -p "$WORK"
[ -f "$ARCHIVE" ] || curl -fL --retry 2 https://github.com/libffi/libffi/releases/download/v3.4.8/libffi-3.4.8.tar.gz -o "$ARCHIVE"
echo "bc9842a18898bfacb0ed1252c4febcc7e78fa139fd27fdc7a3e30d9d9356119b  $ARCHIVE" | shasum -a 256 -c -
[ -d "$WORK/libffi-3.4.8" ] || tar -xzf "$ARCHIVE" -C "$WORK"
BUILD="$WORK/libffi-$TARGET"
mkdir -p "$BUILD" && cd "$BUILD"
SYSROOT="$(xcrun --sdk "$SDK" --show-sdk-path)"
CC="$(xcrun --sdk "$SDK" --find clang) -target $TRIPLE" CFLAGS="-O2 -isysroot $SYSROOT" LDFLAGS="-isysroot $SYSROOT" \
  "$WORK/libffi-3.4.8/configure" --host=aarch64-apple-darwin --disable-shared --enable-static --disable-docs --prefix="$BUILD/install"
make -j "${JOBS:-4}" && make install
test -f "$BUILD/install/lib/libffi.a"
