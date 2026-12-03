# Third-party notices for the embedded Java runtime (W-338, W-346, W-361)

Shipped inside the app only when the JVM is packaged (`third_party/jvm-ios`, see `build/`), as
`jarhost/THIRD_PARTY_NOTICES.md`. The full license texts named below are in `jarhost/licenses/`
(from `ios/JarRuntime/licenses/` in the source repository, each taken from the pinned upstream).

## What is in the app, and under which terms

| In the app | Component and version | License | Full text in `jarhost/licenses/` |
| --- | --- | --- | --- |
| The app binary (`libwebhtvjvm.a`, linked statically): the HotSpot Zero interpreter (`libjvm`) | OpenJDK, `openjdk/mobile` `c1ed06aaef34c8dccf71e236d1ffa20918a77cfb`, **modified** by the patch below | GPL-2.0-only: the HotSpot files (for example `src/hotspot/os/posix/os_posix.cpp`, `src/hotspot/share/prims/jni.cpp`) carry no Classpath Exception | `openjdk/LICENSE` |
| The app binary (`libwebhtvjvm.a`): the JDK native libraries (`libjava` and the others from `java.base`) | The same OpenJDK revision, **modified** by the patch below | GPL-2.0 with the Classpath Exception where a file says so (for example `src/java.base/unix/native/libjava/ProcessImpl_md.c`); see each file's header | `openjdk/LICENSE`, `openjdk/ASSEMBLY_EXCEPTION`, `openjdk/ADDITIONAL_LICENSE_INFO` |
| The same, as changed by `build/patches/openjdk-ios-zero.patch` | Patch from 影匣 Yingxia `jo32/tvbox-silicon` `7cdb62091f2d1ae20920b4aa9924f1ed365e2e89`, byte-identical | GPL-3.0-only (the repository's terms; the patch carries no notice of its own) | `GPL-3.0.txt` |
| The app binary (`libwebhtvjvm.a`) | libffi 3.4.8, unmodified | MIT | `libffi/LICENSE` |
| `lib/lib/modules` (java.base, java.logging, jdk.unsupported, jdk.charsets) | The same OpenJDK build | As the OpenJDK row; third-party code inside java.base is listed with its terms | `openjdk/…`, `openjdk/java.base/*.md` |
| `lib/conf/security/java.security` | From Eclipse Temurin 26.0.2.1+1 (an OpenJDK file) | GPL-2.0 with the Classpath Exception | `openjdk/LICENSE` |
| `lib/lib/security/cacerts` | Mozilla CA certificates as built by Temurin 26.0.2.1+1 (`adoptium/temurin-build` `e6ba7dec3d07654074559310376a3ae89da5f4ac`) | MPL-2.0 | `cacerts/MPL-2.0.txt` |
| `lib/lib/tzdb.dat` | IANA time zone data 2026b, compiled by Temurin 26.0.2.1+1 | Public domain | `tzdb/LICENSE` |
| `jarhost/host.jar` | WebHTV host classes, and Android `org.json` from AOSP `platform/libcore` (main as of 2026-12-01), **modified**: Android-only annotations removed (each changed file says so) | GPL-3.0 (WebHTV); Apache-2.0 (`org.json`) | `GPL-3.0.txt`; `dex2jar/LICENSE.txt` (the Apache-2.0 text), `aosp-org.json/NOTICE` |
| `jarhost/dex-translator`, `dex-reader`, `dex-reader-api`, `dex-ir`, `d2j-base-cmd` 2.4.39 | dex2jar (`de.femtopedia.dex2jar`), unmodified | Apache-2.0 | `dex2jar/LICENSE.txt`, `dex2jar/NOTICE.txt` |
| `jarhost/asm`, `asm-tree`, `asm-commons`, `asm-util`, `asm-analysis` 9.11.1 | ASM (OW2), unmodified | BSD-3-Clause | `asm/LICENSE.txt` |
| `jarhost/dex2class.jar` | WebHTV; three classes are **modified** copies of dex2jar 2.4.39 classes (`FastRemoveLocalFromSSA`, `FastUnSSATransformer`, `FastIr2JRegAssignTransformer`, each saying which class it derives from) | GPL-3.0; the derived classes also Apache-2.0 | `GPL-3.0.txt`, `dex2jar/LICENSE.txt` |
| `jarhost/w338-sample.jar` | WebHTV test sample | GPL-3.0 | `GPL-3.0.txt` |

WebHTV itself is GPL-3.0 (`GPL-3.0.txt`, the repository's `LICENSE.md`).

## Corresponding source

The public repository <https://github.com/st7833232/webhtv>, at the commit an app release was built
from, holds:
- the OpenJDK patch: `ios/JarRuntime/build/patches/openjdk-ios-zero.patch`;
- the build scripts: `ios/JarRuntime/build/`;
- the WebHTV host and converter sources: `ios/JarRuntime/host/`, `ios/JarRuntime/dex2class/`;
- `third_party/jvm-ios-lock.json`, which pins every input. That covers the `openjdk/mobile` commit,
  the libffi and boot JDK archives with their SHA-256, and the dex2jar converter version. It also
  names the prerelease that holds the exact runtime build: `jvm-ios-iphoneos.zip`, with a
  `build-manifest.txt` listing every file and its SHA-256.

The upstream sources at those pins are:
- OpenJDK: <https://github.com/openjdk/mobile/tree/c1ed06aaef34c8dccf71e236d1ffa20918a77cfb>.
- libffi: <https://github.com/libffi/libffi/releases/tag/v3.4.8>.
- dex2jar: <https://github.com/ThexXTURBOXx/dex2jar/tree/2.4.39>.
- ASM: <https://gitlab.ow2.org/asm/asm/-/tree/ASM_9_11_1>.
- The Mozilla CA data (MPL-2.0 source for `cacerts`):
  <https://github.com/adoptium/temurin-build/blob/e6ba7dec3d07654074559310376a3ae89da5f4ac/security/certdata.txt>.
- Time zone data: <https://data.iana.org/time-zones/tzdb-2026b/>.
