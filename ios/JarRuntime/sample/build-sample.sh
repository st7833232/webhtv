#!/bin/bash
# Builds the stage-0 sample spider the way real CatVod JARs ship: javac -> d8 -> a JAR holding
# only classes.dex. Output: ios/JarRuntime/sample/w338-sample.jar (committed; its SHA-256 is on
# JarSpiderSupport.allowedJarSHA256). Also writes w338-sample-classes.jar (plain classes) for
# testing the host before the DEX converter (W-339) is in.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
WORK="${W338_WORK:-$HOME/.cache/w338}"
BOOT="$WORK/boot-jdk/jdk-26.0.2.1+1/Contents/Home"
D8="$(ls -d "$HOME"/Library/Android/sdk/build-tools/*/d8 | sort -V | tail -1)"
OUT="$WORK/sample-build"; rm -rf "$OUT" && mkdir -p "$OUT/host" "$OUT/check" "$OUT/classes" "$OUT/dex"
"$BOOT/bin/javac" --release 8 -Xlint:-options -encoding UTF-8 -d "$OUT/host" $(find "$HERE/../host/src" -name '*.java')
"$BOOT/bin/javac" --release 8 -Xlint:-options -encoding UTF-8 -cp "$OUT/host" -d "$OUT/check" "$HERE/../host/selfcheck/HostSelfCheck.java"
"$BOOT/bin/java" -cp "$OUT/host:$OUT/check" HostSelfCheck
"$BOOT/bin/javac" --release 8 -Xlint:-options -encoding UTF-8 -cp "$OUT/host" -d "$OUT/classes" $(find "$HERE/src" -name '*.java')
"$D8" --release --min-api 21 --lib "$(ls -d "$HOME"/Library/Android/sdk/platforms/android-*/android.jar | sort -V | tail -1)" --classpath "$OUT/host" --output "$OUT/dex" $(find "$OUT/classes" -name '*.class')
(cd "$OUT/dex" && rm -f "$HERE/w338-sample.jar" && TZ=UTC touch -t 202601010000 classes.dex && zip -X -q "$HERE/w338-sample.jar" classes.dex)
(cd "$OUT/classes" && rm -f "$OUT/w338-sample-classes.jar" && zip -X -q -r "$OUT/w338-sample-classes.jar" .)
shasum -a 256 "$HERE/w338-sample.jar"
