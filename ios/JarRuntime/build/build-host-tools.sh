#!/bin/bash
# jlink/jmod of the same JDK version as the iOS build (W-338), needed by package-runtime.sh to
# link java.base and friends into one jimage. Only the jlink pieces are built: a full macOS JDK
# needs Xcode's Metal toolchain (not bundled since Xcode 26), so metal/metallib are stubbed out —
# nothing built here compiles a shader.
set -euo pipefail
WORK="${W338_WORK:-$HOME/.cache/w338}"
SOURCE="$WORK/src/openjdk-mobile"
BOOT="$WORK/boot-jdk/jdk-26.0.2.1+1/Contents/Home"
test -d "$SOURCE/.git" || { echo "run build-zero.sh first (it fetches the source)" >&2; exit 1; }
cd "$SOURCE"
[ -f build/macosx-host/spec.gmk ] || sh configure --with-conf-name=macosx-host --disable-warnings-as-errors \
  --with-boot-jdk="$BOOT" --with-jvm-variants=server METAL=/usr/bin/true METALLIB=/usr/bin/true
make CONF=macosx-host JOBS="${JOBS:-4}" java.base-libs hotspot-server-libs jdk.jlink-java jdk.jlink-launchers
build/macosx-host/jdk/bin/jlink --version
# The exploded image has no tzdb.dat (gendata was not built); jlink/jmod read it for timestamps.
[ -f build/macosx-host/jdk/lib/tzdb.dat ] || cp "$BOOT/lib/tzdb.dat" build/macosx-host/jdk/lib/
