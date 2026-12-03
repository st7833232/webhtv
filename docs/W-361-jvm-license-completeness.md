# W-361 已發佈 Java 執行環境（0.1.120 起）授權補件

> herdr 工單 W-361（claude-dev-2），使用者決定。依據 codex-dev 的 W-360 評估（`docs/W-360-ios-jar-runtime-licensing.md`，codex-dev 本機 `f61e0fb9`）。分支 `task/W-361`，底稿 `origin/ios-poc` `3708fcda`。不改 JVM 程式與連結方式；不推送、不發佈。

## 結論

- 0.1.120～0.1.124 五個已發佈 IPA，以及 JVM prerelease `jvm-ios-zero-c1ed06aa-webhtv.1` 的 ZIP，JVM 部分逐位元相同。都只附一份 1.8 KB 的元件表（`jarhost/THIRD_PARTY_NOTICES.md`）。**沒有任何一份授權全文**，沒有 JDK `legal/`，13 個 JAR 也都沒有 LICENSE／NOTICE。
- **能補的已補**（授權全文、NOTICE、著作權與修改說明、對應原始碼位置），從下一次 App 建置起就會進 IPA，不必重建 JVM。
- **補不了的有兩項**，要使用者決定（見最後「給使用者的選項」）：
  - HotSpot 的 GPL-2.0-only 檔案靜態連進 GPLv3 的 App。
  - Yingxia 的 GPL-3.0-only 修補改的是 GPL-2.0 的 OpenJDK 檔案。
  - 授權文字補得再完整，也解決不了這兩個不相容。

## ① 盤點表（已發佈的實際內容）

**出處**：
- 2026-12-03 17:05 以 `gh release download` 下載 `ios-v0.1.120-b121`～`ios-v0.1.124-b125` 的 IPA，與 `jvm-ios-zero-c1ed06aa-webhtv.1` 的 `jvm-ios-iphoneos.zip`、`build-manifest.txt`，用 `unzip -l` 列出內容。
- ZIP 的 SHA-256 `720bfd3c…3b88` 與 `third_party/jvm-ios-lock.json` 相同。
- 五個 IPA 的 `jarhost/`（15 項）與 `lib/`（9 項）大小一致，也和 ZIP 一致。
- 每個 Release 只有 IPA 一個附件，沒有另外附授權或原始碼。

| 已發佈的內容（IPA 位置） | 元件與版本 | 授權（出處） | 原本附了什麼 | 缺什麼 |
| --- | --- | --- | --- | --- |
| App 主程式內的 `libwebhtvjvm.a`（HotSpot Zero＋JDK 原生程式庫，靜態連結） | OpenJDK `openjdk/mobile` `c1ed06aa`，加上 Yingxia 修補 | 有 CPE 註記的檔案是 GPL-2.0＋Classpath Exception；HotSpot 的 `os_posix.cpp`、`jni.cpp` 等是 GPL-2.0-only（W-360 引用的檔頭） | 元件表一行 | GPLv2 全文、Classpath／Assembly Exception、`ADDITIONAL_LICENSE_INFO`；修改說明；原始碼只給 upstream 連結 |
| 同上（修補） | Yingxia `jo32/tvbox-silicon` `7cdb6209` 的 `openjdk-ios-zero.patch`，逐位元相同 | GPL-3.0-only（Yingxia README；修補檔本身沒有授權註記） | 元件表一行 | GPLv3 全文；**與 GPL-2.0-only 檔案不相容** |
| `libwebhtvjvm.a` | libffi 3.4.8 | MIT（`libffi/LICENSE` v3.4.8） | 元件表一行 | MIT 全文（著作權、許可、免責） |
| `lib/lib/modules`（java.base、java.logging、jdk.unsupported、jdk.charsets） | 同 OpenJDK 建置 | 同上；java.base 內含第三方程式（`src/java.base/share/legal/` 8 份） | 元件表一行 | 全部 `legal/`：Unicode、ICU、CLDR、zlib、SipHash、Public Suffix、c-libutl、gcc |
| `lib/conf/security/java.security` | Temurin 26.0.2.1+1 的 OpenJDK 檔案 | GPL-2.0＋CPE | 沒有 | 未列出、無全文 |
| `lib/lib/security/cacerts` | Temurin 26.0.2.1+1 內的 Mozilla CA 憑證；本機 boot JDK `release` 寫明 `BUILD_SOURCE="git:e6ba7dec…"` | MPL-2.0 | 沒有 | MPL 全文、§3.2 原始碼取得方式 |
| `lib/lib/tzdb.dat` | IANA tzdata 2026b（Temurin 編譯） | 公有領域（`tzdb-2026b/LICENSE`） | 沒有 | 說明 |
| `jarhost/host.jar` | WebHTV＋AOSP `org.json`（2026-12-01 擷取） | GPL-3.0；`org.json` Apache-2.0 | 元件表一行 | Apache 全文、AOSP NOTICE；**4 個改過的檔案沒有修改註記**（Apache §4(b)） |
| `jarhost/dex-*.jar`、`d2j-base-cmd` 2.4.39 | dex2jar，未修改 | Apache-2.0；上游有 `NOTICE.txt` | 元件表一行 | Apache 全文、NOTICE |
| `jarhost/asm-*.jar` 9.11.1 | ASM，未修改 | BSD-3-Clause（`ASM_9_11_1/LICENSE.txt`） | 元件表一行 | BSD 全文 |
| `jarhost/dex2class.jar` | WebHTV；3 個類別改自 dex2jar（檔頭已寫「Derived from」） | GPL-3.0／Apache-2.0 | 沒有列出 | 未列出 |
| `jarhost/w338-sample.jar` | WebHTV 測試樣本 | GPL-3.0 | 沒有 | — |
| App 整體 | WebHTV | GPL-3.0（`LICENSE.md`） | **IPA 內沒有 GPLv3 全文** | GPLv3 全文（§4、§6） |

逐項核對：
- 13 個 JAR 用 `unzip -l` 看 `META-INF/`，都沒有 `LICENSE` 或 `NOTICE`。
- 4 個 `org.json` 檔與 AOSP main 比對：只差 Android 專用 annotation 與它們的 import（腳本逐檔驗證，其他完全相同），但檔案裡沒有註明改過。
- `package-runtime.sh` 用 jlink 產生映像後，只複製 `lib/modules`。而且 `java.base.jmod` 是用 `jmod create --class-path` 建的，沒加 `--legal-notices`，所以映像本來就沒有 `legal/`。

## ② 補件做法（本單已做）

- 新增 `ios/JarRuntime/licenses/`，每一份都從固定版本的 upstream 取得：
  - `openjdk/LICENSE`、`ASSEMBLY_EXCEPTION`、`ADDITIONAL_LICENSE_INFO`，與 `openjdk/java.base/*.md` 8 份。出處 `openjdk/mobile` `c1ed06aa`；java.logging、jdk.unsupported、jdk.charsets 沒有 `legal/`。
  - `GPL-3.0.txt`（repo 的 `LICENSE.md`）：涵蓋 WebHTV 自有部分與 Yingxia 修補。
  - `libffi/LICENSE`（v3.4.8）。
  - `dex2jar/LICENSE.txt`、`dex2jar/NOTICE.txt`（2.4.39）。
  - `asm/LICENSE.txt`（`ASM_9_11_1`）。
  - `aosp-org.json/NOTICE`（AOSP libcore main）。
  - `cacerts/MPL-2.0.txt`。
  - `tzdb/LICENSE`（2026b）。
  - 唯一改動：`openjdk/ADDITIONAL_LICENSE_INFO`、`java.base/gcc.md`、`icu.md`、`unicode.md` 去掉行尾空白與檔尾多餘空行，因為 repo 的空白檢查不接受。非空白內容逐字相同（已比對）。
- 改寫 `ios/JarRuntime/THIRD_PARTY_NOTICES.md`：
  - 逐一列出 App 裡的每個檔案，對應的元件、版本、授權、`jarhost/licenses/` 裡哪份全文。
  - 寫明修改：OpenJDK 修補、`org.json` 拿掉 annotation、dex2class 的 3 個衍生類別。
  - 寫明對應原始碼：本 repo 對應 commit 的修補、建置腳本、host 與 dex2class 原始碼、lock 檔；各 upstream 的固定版本連結，含 MPL 要求的 CA 憑證原始資料位置。
- `org.json` 4 個改過的檔案，檔頭加上修改註記（Apache-2.0 §4(b)）。只加註解，不影響編譯結果。
- 打包流程：
  - **App（不必重建 JVM）**：`ios-sidestore-release.yml` 的「Fetch the JVM runtime」在解開固定版 ZIP 後，用本 commit 的 `THIRD_PARTY_NOTICES.md` 與 `licenses/` 覆蓋 `jarhost/`。Xcode 的複製步驟會把整個 `jarhost/` 放進 App。「Check the JVM runtime is in the app」另外檢查 6 份授權檔都在。
  - **JVM ZIP（之後重建時）**：`package-runtime.sh` 一併複製 `licenses/`；`ios-jvm-build.yml` 打包檢查也加上 4 份授權檔。
  - **目前的 prerelease ZIP 不會自己變完整。** 要讓 ZIP 本身也帶授權，要重建並發一個新 tag（例如 `jvm-ios-zero-c1ed06aa-webhtv.2`），再更新 lock 的 URL／SHA。這需要使用者核准發佈，本單沒做；App 不需要這一步。

## ③ 驗證

本機模擬發佈流程，2026-12-03 17:10～17:30。
- 做法：用小腳本從 `ios-sidestore-release.yml` 原樣取出步驟的 `run:` 內容執行。
  - 執行「Fetch the JVM runtime」：下載固定版 ZIP、SHA 相符、覆蓋授權檔。
  - 執行「Build unsigned device app」：Release、iphoneos、不簽名，版號以 0.0.0／0 代入。
  - 執行「Check the JVM runtime is in the app」：通過，java.home 29 MB、jarhost 1.3 MB。
- 把 `Payload/` 打成 IPA（51,477,482 bytes）後解開核對：
  - `jarhost/licenses/` 19 個檔案與 repo 的 `ios/JarRuntime/licenses/` 逐位元相同（`diff -r`）。
  - `jarhost/THIRD_PARTY_NOTICES.md` 與 repo 相同（`cmp`）。
- 本機執行 `package-runtime.sh ios`（用 `~/.cache/w338` 已建好的 JDK；`org.json` 加註後的 host.jar 也一起編譯），再照 `ios-jvm-build.yml` 的方式打 ZIP：ZIP 內有 19 個授權檔與 `THIRD_PARTY_NOTICES.md`；`ios-jvm-build.yml` 新增檢查的 4 個檔案都在。
- 兩個 workflow YAML 可正常解析；`package-runtime.sh` 語法檢查通過。
- `swift test`：1,650 tests／70 suites 全過。
- 沒有在 GitHub runner 上乾跑：要先推送分支，推送由 Manager 決定。乾跑方式是對推送後的分支 dispatch `ios-sidestore-release.yml`，`dry_run=true`。
- Ponytail：已跑，Ship，沒有要修改的項目。

## 給使用者的選項（不相容的部分）

授權文字補齊之後，仍有兩個問題靠補件解決不了：
- **(A) HotSpot 與 App 授權不相容**：HotSpot 的部分檔案只授權 GPL-2.0（沒有「或更新版本」，也沒有 Classpath Exception），被靜態連進 GPLv3 的 App。依 GNU FAQ，GPLv2-only 與 GPLv3 的程式不能合成一個作品散布。
- **(B) 修補與原始檔授權不相容**：Yingxia 的修補是 GPL-3.0-only，直接改了 GPL-2.0 的 HotSpot／libjava 檔案。修補後的檔案同時受兩個不相容的條款約束。這一點連單獨散布 JVM ZIP 都有問題。

改用動態連結或 Framework 都還在同一個程序裡，不算「單純並列」，解決不了 (A)。把 App 改成 GPLv2 也不行：App 用了 Apache-2.0 的元件（dex2jar、org.json、OpenCC 等），Apache-2.0 和 GPLv2 也不相容。

1. **授權釐清前，發佈流程改回不強制內含 JVM，試驗功能暫時拿掉（建議）**
   - 做法：release workflow 的「Fetch the JVM runtime」與「Check the JVM runtime is in the app」改回不執行（W-346 之前的樣子），或加一個預設關的開關；repo 保留 JVM 建置，供自行建置的人用。
   - 已發佈的 0.1.120～0.1.124 與 JVM prerelease `jvm-ios-zero-c1ed06aa-webhtv.1`，處置方式（擇一，需使用者核准發佈動作）：
     - (a)（建議）用同版號的「無 JVM」IPA 重發這五版，取代原附件；Release 說明加註原因與對應原始碼位置。SideStore 使用者照常更新即可，不會留下有衝突的檔案。
     - (b) 直接下架這五版的 IPA 與 JVM prerelease，`source.json` 只保留下一個無 JVM 的版本。
     - (c) 保留原附件，只在 Release 說明加註授權問題與對應原始碼位置。風險最高，等於繼續散布有衝突的版本。
   - 義務：已散布的二進位，仍要提供對應原始碼（GPLv2 §3、GPLv3 §6）。本 repo 對應 commit 加上 upstream 固定版本可以滿足；若要「同一地點」提供，可再把 OpenJDK 原始碼壓縮檔附到 prerelease，這也需要核准。
   - 風險：最低，之後的版本不再有衝突。
   - 工作量：小，workflow 一處。
   - 對試驗功能的影響：JAR 開關原本就預設關，一般使用者沒有影響；但發佈版不再能試 JAR／DEX。
2. **繼續內含 JVM，向權利人取得許可**
   - 做法：請 Yingxia 把修補改以 GPL-2.0＋Classpath Exception（或「GPL-2.0-or-later」）授權，解決 (B)；或我們自己重寫一份等效修補，作為備案。
   - (A) 需要 Oracle 等 HotSpot 權利人給連結例外，實際上很難取得。
   - 義務：照本單補件提供通知與原始碼。
   - 風險：高。(A) 解決前持續散布，權利人可以主張違反授權。
   - 工作量：中，結果與時間難預估。
   - 影響：JAR 功能保留。
3. **改走不需要 HotSpot 的 JAR 路徑，完成後再拿掉 JVM**
   - 做法：例如擴大 W-359 的 adapter 方式，或評估授權相容的 Java 直譯器。
   - 完成前，發佈版照選項 1 處理。
   - 風險：低（完成後）。
   - 工作量：大，要重新驗證相容性與效能。
   - 影響：可能支援的 JAR 比完整 JVM 少。
