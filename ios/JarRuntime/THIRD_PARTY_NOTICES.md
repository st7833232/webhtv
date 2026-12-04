# Third-party components in the embedded JAR runtime (W-338)

Shipped inside the app only when the JVM is packaged (`third_party/jvm-ios`, see `build/`). This
file is copied into the app bundle as `jarhost/THIRD_PARTY_NOTICES.md`.

| Component | Version | License | Where |
| --- | --- | --- | --- |
| OpenJDK (`openjdk/mobile`, Zero interpreter, java.base/java.logging/jdk.unsupported/jdk.charsets) | `c1ed06aaef34c8dccf71e236d1ffa20918a77cfb` | GPL-2.0 with the Classpath Exception | statically linked `libjvm.a` + JDK natives; `jvm/lib/modules` |
| Local OpenJDK patch `build/patches/openjdk-ios-zero.patch` | from 影匣 Yingxia `jo32/tvbox-silicon` `7cdb62091f2d1ae20920b4aa9924f1ed365e2e89` | GPL-3.0-only (patch) on GPL-2.0+CPE code | compiled into `libjvm.a` / `libjava.a` |
| libffi | 3.4.8 | MIT | statically linked |
| Android `org.json` (AOSP `platform/libcore` `json/`) | main, fetched 2026-12-01, Android-only annotations removed | Apache-2.0 | `host/src/org/json` → `jarhost/host.jar` |
| dex2jar (`de.femtopedia.dex2jar`: dex-translator, dex-reader, dex-reader-api, dex-ir, d2j-base-cmd) | 2.4.39 | Apache-2.0 | `jarhost/*.jar` (via W-339 `dex2class`) |
| ASM (asm, asm-tree, asm-commons, asm-util, asm-analysis) | 9.11.1 | BSD-3-Clause | `jarhost/*.jar` (via W-339 `dex2class`) |

The modified OpenJDK source is the pinned revision plus the patch above; `build/build-zero.sh`
reproduces it. WebHTV itself is GPL-3.0 (`LICENSE.md`).

Corresponding source for a released app (W-346): the public repository
<https://github.com/st7833232/webhtv> at the commit the release was built from holds the scripts,
the patch and `third_party/jvm-ios-lock.json`, which pins every input (openjdk/mobile commit,
libffi and boot JDK archives with SHA-256) and names the prerelease that holds the exact runtime
build (`jvm-ios-iphoneos.zip` with its `build-manifest.txt`).
