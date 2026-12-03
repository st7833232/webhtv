# W-337 iOS 裝置內執行原版 CatVod JAR：設計決策

> **已倒回（W-362，2026-12-03）**：使用者決定倒回今天的 JAR 執行環境（授權問題見 W-360、W-361）。本文件描述的程式、CI 與產物都已從 ios-poc 移除，文件保留作紀錄。倒回前的完整狀態在本機分支 `ios-poc-jar-runtime`（`3708fcda`），恢復方式見 `docs/W-362-revert-jar-runtime.md`。

> herdr 工單 W-337（CatVod JAR 設計），與 `docs/W-337-ios-offline-autodelete-mpv-end.md` 無關（另一條工作線同用 W-33x 編號）。

## Recovery anchor

- 目標：使用者 2026-12-01 約 15:53（台北）選「方案1」：iPhone 直接執行原版 CatVod JAR，不再逐支轉成 JS／PY（codex-dev 看板 #9596、#9603 轉述）。本輪只寫設計決策文件；範圍以「無 JIT、單一可信普通 DEX JAR 的真機試驗」為界。不改程式、不開實作。
- 允收：現況與成本、做法比較（含不做）、無 JIT 限制與效能、Android API 依賴面、授權與安全、真機試驗範圍與驗收、回滾；研究證據附網址、讀取日期、等級（AGENTS.md 第 7 節）；Reviewer 核准。
- 分支 `task/W-337`，底稿 `origin/ios-poc` `9e82d1cacb41544a1bb5d7877ef99eb9446b3927`（0.1.117）。只有本文件。
- 證據：`.herdr-synapse/webhtv-dev/artifacts/w337/`（`research.md` 外部來源、`surf.txt`／`ext.txt` DEX 依賴統計、`xbpq-closure.txt`、`appysv2-closure.txt`）。
- 修訂 1（Reviewer `artifacts/w337-review-reviewer2.md` F-1～F-3）：§6.2 改量 `XBPQ` 閉包；C2 的裝置端驗證、快取、冷啟動改寫（§7.1、§9.2）；§7.3／§11 補第三方衍生程式的散布風險與選項。
- 唯一下一步：Reviewer 審本文件；核准後由使用者決定是否開「試驗階段 0」實作單（第 9、11 節）。
- Ponytail：只有文件、沒有程式碼變更，不適用。

## 1. 使用者的選擇（原話與兩個方案）

codex-dev 在對話中只列了兩個方案（#9596、#9603）：

| 方案 | 內容 | 使用者 |
| --- | --- | --- |
| 一 | iPhone 內嵌無 JIT 的 Java 執行環境（OpenJDK Zero），收到原 JAR 自動把 DEX 轉成 JVM 位元碼，依原檔 SHA／宿主版本快取；CatVod 相容層只做一次 | **選這個**（原話「方案1」，2026-12-01 約 15:53 台北，精確送出秒數不可見） |
| 二 | Android／ART 宿主常駐載入原 JAR，iOS 用既有 type 4 HTTP API 取資料（內部集數 ID 要包成 HTTPS） | 未選 |

「繼續逐支移植」沒有列為選項，本文把它當比較基準（第 4 節 A）。使用者尚未核准任何實作階段。

## 2. 現況：JAR 站台在 iOS 怎麼跑

### 2.1 執行流程（本地程式，底稿 `9e82d1ca`）

- 設定檔 `api: csp_<類別>` → `CSPSourceResolver.canResolve`（`ios/Sources/WebHTVCore/Spider/CSPSourceResolver.swift:38-49`）→ `SpiderRegistry.canDrive`（`SpiderRegistry.swift:219`）或 IOS-POC-55 的類別對應（`:226`）→ `JavaScriptSpiderRuntime`（JavaScriptCore）＋`CatVodHost`（HTTP／加解密／HTML／儲存，`Spider/Host/`）→ CatVod JSON → 既有 UI。
- `SpiderRuntime` 協定（`SpiderRuntime.swift:9-23`）一對一對應 `Spider.java` 的 13 個方法，全部是「文字進、文字出」。這是任何新執行環境要接的唯一介面。
- JAR 在 iOS 目前**只被計算雜湊**：`JarFingerprints`（`SpiderPack.swift:351-399`）下載 JAR 算 SHA-256 判斷類別對應是否仍有效，「never unpacked, never executed」。
- 同層還有 Python（`PythonSpiderSource.swift`，內嵌 CPython，IOS-POC-7A，App 約 +24 MB 未壓縮）與 drpy（`DrpyEngine.swift`）。也就是說 App **已經在跑「設定檔同源下載、非 App 內建」的直譯程式碼**（`.py`、drpy JS），只是不跑 DEX。
- 規格 `docs/IOS_SPIDER_RUNTIME_SPEC.md` 開宗明義：「Do not execute Android DEX on iOS. Reimplement the CatVod Spider behaviour.」本設計若被核准，該原則要改寫（第 10 節）。

### 2.2 轉換流程與成本

- 每支類別：jadx 反編譯 → 讀懂協定 → 手寫 JS（`ios/Spiders/*.js`，目前 47 支）→ 假站單元測試 → 引擎層真站 → Simulator 起播 → 進官方爬蟲包。
- 實際工時（W-255 盤點、W-266 實作）：簡單類別 0.5–1 小時、中等 1–2 小時，含 iOS 實測；W-266 一次 7 支約一個工作天。
- 涵蓋率（`docs/CSP_MIGRATION_STATUS.md`，2026-09／10 當時設定的統計）：設定中 51 個不同類別，可移植 26（已移植 19），受 native 保護 24、缺檔 1。現行設定（recha `e790bb21` 的 `wang-movie.json`）有 21 組「類別＋JAR」、35 個 `csp_` 站，JAR 是 `river-fman.jar`、`xiaosa-0807.jar`、`xyqxbpq.jar`、`custom_spider.jar` 四支。
- 失敗／成本類型：
  1. **JAR 更新就失準**：移植版是某個 JAR 版本的快照，上游改協定要重讀重寫（IOS-POC-55 只能偵測「完全相同」）。
  2. **移植與原版行為差異**：W-266 第 2 節每支都有刻意差異或修上游 bug，差異本身要審。
  3. **規則引擎巨型類別**：`XYQHiker` 23,487 行、`XBPQ` 8,140 行（jadx），重寫成本高、容易漏分支。
  4. **native 保護（H 類）**：類別是空殼，邏輯加密後由 `.so` 解出（`CSP_MIGRATION_STATUS.md` §Blocked）。**任何 iOS 方案都救不了這類**（見第 6 節）。

## 3. 研究證據

完整紀錄：`artifacts/w337/research.md`（2026-12-01 讀取）。下表只列影響決策的部分。

等級：OD＝官方文件、SRC＝一手原始碼、MI＝維護者 issue、3P＝第三方；讀取日期都是 2026-12-01。

| # | 來源（版本） | 等級 | 支持的結論 | 對本設計的影響 |
| --- | --- | --- | --- | --- |
| R1 | [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/) 2.5.2、4.7／4.7.2（頁面無日期） | OD | 2.5.2：不得「download, install, or execute code which introduces or changes features or functionality of the app」；4.7 只開放 HTML5／JS 小程式 | 執行下載的 JAR 在 App Store／TestFlight 不會過審；WebHTV 走 SideStore 不經審核，但這個功能**永遠不能出現在送審版本** |
| R2 | WebKit `Source/JavaScriptCore/jit/ExecutableAllocator.cpp` @ `843b41a62e30f24d2ec8b4ad6c0fb174bfb3e66c` | SRC | iOS 上 JIT 只在程式具 `dynamic-codesigning` 或 `com.apple.developer.cs.allow-jit` 時開啟 | 第三方 App 沒有可寫可執行記憶體；任何方案都只能用直譯器。（「`dynamic-codesigning` 只給 Apple」的官方頁面未找到，UNVERIFIED）|
| R3 | [Alternative browser engines](https://developer.apple.com/support/alternative-browser-engines/) | OD | JIT 權限只給歐盟發行、具預設瀏覽器權限的瀏覽器引擎 | 播放器拿不到 JIT |
| R4 | [StikDebug](https://github.com/StephenDev0/StikDebug) README | 3P | 側載 App 可藉除錯器開 JIT（iOS 17.4+，需 pairing file＋VPN，每次手動）| 不能當產品前提；設計一律以無 JIT 為準 |
| R5 | [openjdk/mobile](https://github.com/openjdk/mobile) README，HEAD `c13417aa36f8f44755d0984b58aa735d0b41f233`（2026-11-04）；codex-dev 釘選 `c1ed06aaef34c8dccf71e236d1ffa20918a77cfb`（2026-07-30 自動合併）| SRC／OD | 「For iOS the default JVM used is Zero, since iOS has no writeable and executable sections」，產出靜態 `libjvm.a`（`ios-aarch64-zero-release`）；GPL-2.0＋Classpath Exception | 有官方孵化中的無 JIT JVM 可用；**尚無正式釋出、未標大小** |
| R6 | 影匣 Yingxia [jo32/tvbox-silicon](https://github.com/jo32/tvbox-silicon) @ `7cdb62091f2d1ae20920b4aa9924f1ed365e2e89`：`Docs/on-device-runtime-status.md`（2026-10-15）、`Scripts/build-apple-jvm.sh`、`THIRD_PARTY_NOTICES`；GPL-3.0-only | SRC | 已在 iPhone／iPad／Apple TV 程序內跑 CatVod JAR：Zero＋本地 patch（拿掉建立行程、不用可執行 code cache）、靜態 libffi 3.4.8、**裝置上**用 dex2jar（ThexXTURBOXx 分支）按需轉 class 並依 hash 快取、145 個自寫 `android.*` stub、okhttp 4.12.0／gson／bcprov／jsoup、堆積 384 MB～1 GB；native 保護庫用 unidbg＋Unicorn 模擬。build 腳本自註「Phase 1 build, not a claim of production readiness」 | 方案一的技術路線**已被證明可行**（模擬器＋一台實體 Apple TV 4K）；iPhone 實機首次耗時與舊機記憶體它自己也沒量 |
| R7 | 同上狀態文件的量測（2026-10-06，模擬器，最佳化前） | SRC | 冷啟動某站首頁 243.4 s，其中 **217.1 s 是轉換 178 個 class**；最高 RSS **778 MiB**；暖機後單次請求平均 1.10 s；有快取時重開 29.9 s（多數耗在模擬保護庫）；Zero 內整包轉 11.4 MB DEX 超過 180 s | 裝置上轉換是最大成本 → 本文建議改電腦端轉換（第 4 節 C2）；暖機每次 ~1 s 對「文字進出＋網路」的爬蟲可接受 |
| R8 | Yingxia [issue #563](https://github.com/jo32/tvbox-silicon/issues/563)（2026-11-05 開、11-06 關，維護者回覆）| MI | 3 GB 記憶體 iPad 載入受保護來源閃退：QEMU 預設保留 1 GB 位址空間失敗即 `exit(1)`；#614 降為 32 MB | 記憶體是真實風險；本設計不帶 unidbg／Unicorn（不跑保護庫），這個特定原因不適用，但堆積大小仍要設上限並量測 |
| R9 | Yingxia `Vendor/DexRuntime/UPSTREAM.md`（收錄 [DexLoom](https://github.com/speedyfriend433/DexLoom) `4a11089cb6a1377cbf437ebccd24468296357132`，MIT，2026-03）| SRC | 「executes parameterless static DEX methods returning int for runtime validation only … Do not report a loaded JAR as a working source」 | 直接直譯 DEX 沒有成熟實作；其他找到的（Rust／Python 小專案）都 10★ 以下 |
| R10 | [digitalgust/miniJVM](https://github.com/digitalgust/miniJVM) `76f904ea4008a8058db5155bf5ee2cfe94d19e60`（MIT）| SRC | iOS 上 `JIT_ENABLE 0`，純直譯；「Minimal bootstrap class library (not a full JDK 8 implementation)」；沒有 `javax.crypto`、`javax.net.ssl` | 比 Zero 輕，但 XBPQ 等用 `javax.crypto`，要自補 JDK 類別庫 |
| R11 | [ThexXTURBOXx/dex2jar](https://github.com/ThexXTURBOXx/dex2jar) `3ce04f742d84449725582958d9f7e608df490da1`（2026-11-10，Apache-2.0）；原版 pxb1988 最後 2023-10 | SRC | DEX → JVM `.class` 轉換器，仍在維護 | 方案 C 的轉換器；Apache-2.0 可在電腦端工具鏈使用 |
| R12 | TeaVM（`736bc31b`）、J2ObjC（`61c0bdc4`）、GraalVM Native Image 文件、RoboVM／MOE | SRC／OD | TeaVM 反射與 class loader 受限、封閉世界；J2ObjC「cannot convert Android binary applications」；GraalVM「no new elements can be added at run time … through class loading」；RoboVM／MOE 建置期 AOT（不能執行期載入，推論，UNVERIFIED）| 這些都不能執行「設定檔下載來的 JAR」；只有 TeaVM 在「電腦端逐 JAR 轉成 JS」時理論上可用，見第 4 節 D |
| R13 | OkHttp `docs/upgrading_to_okhttp_4.md`（GitHub 原始碼；官網憑證錯誤未取到）| SRC | 「OkHttp 4.x upgrades our implementation language from Java to Kotlin」 | 搬真 OkHttp 4 要帶 kotlin-stdlib；本文改用同名 API 薄殼接 `URLSession`（第 6.3 節）|
| R14 | [upchr/meow](https://github.com/upchr/meow) `60a8d954`；hgtuj5688／tengdechun 的 tvbox-desktop README | SRC | meow 在 PC／Web 用 JVM sidecar，「導入期 `Dex2Jvm` 自動把 dex 轉成 class」；兩個 desktop 專案明說 JAR spider 跑不了 | 「匯入時轉換一次」是另一個已實作過的模式，佐證 C2 |
| L1 | 本地：`app/.../api/loader/JarLoader.java:76`、`:127`、`:196-198`（FongMi 以 App 類別載入器當父載入器、先呼叫 `Init.init`、再 `newInstance`＋`init(context, ext)`）| SRC | Android 端載入契約 | iOS 相容層照這個順序呼叫 |
| L2 | 本地：四個 JAR 的 DEX 型別表解析（`artifacts/w337/surf.txt`、`ext.txt`、工具 `dexsurf.py`）與 `AppYsV2` 閉包（`appysv2-closure.txt`）| SRC | 第 6 節的依賴面數字 | 決定第一輪只做小依賴面 JAR |

不適用的證據類：論文與 benchmark（沒有針對「iOS 上 Zero 跑 CatVod」的公開量測，R7 是唯一的實測；第一輪真機量測就是要補這個缺口）。

## 4. 做法比較

評分以「單一可信、普通 DEX JAR」為界；「程式量」是本專案要新寫／維護的量。

| | 做法 | 可行性 | 效能 | 程式量與維護 | 相依與授權 | SideStore／App Store |
| --- | --- | --- | --- | --- | --- | --- |
| A | **不做**：續逐支轉 JS／PY | 已在用（47 支 JS）| 最好（JavaScriptCore 直譯，已實測）| 每類 0.5–2 小時，JAR 更新要重寫；巨型類別（XYQHiker 2.3 萬行）重寫風險高 | 無新增 | 不受影響 |
| B | **iOS 上直接直譯 DEX**（DexLoom 類）| **不可行**：沒有成熟實作（R9）；自寫等於重做 Dalvik＋整套 Java 類別庫 | — | 極大 | DexLoom MIT 但只能跑回傳 int 的靜態方法 | 同 C |
| C1 | **方案一原樣**（Yingxia 路線）：內嵌 Zero＋**裝置上** dex2jar 按需轉換＋android stub | **可行**，有實作先例（R6）| 首次轉換是分鐘級（R7：217 s／178 類，模擬器）；暖機 ~1 s／次；RSS 數百 MB | Zero 建置與 patch、stub、橋接；dex2jar 也要在 Zero 裡跑 | OpenJDK GPL-2.0＋CPE、dex2jar Apache-2.0；可參考 Yingxia（GPL-3.0，與 WebHTV GPL-3.0 相容）| 違反 2.5.2，只能 SideStore |
| **C2** | **建議：WebHTV 調整版**＝內嵌 Zero，但 **DEX→class 在電腦端做**：白名單 JAR 由現有工具鏈（`scripts/spider_pack.py` 一類）自動 dex2jar、驗證；官方爬蟲包只發「原 JAR SHA-256 → class 包 SHA-256」白名單，class 包本身放在哪裡見第 7.3 節（建議放在原 JAR 旁邊，不隨 WebHTV 公開發布）；App 只下載雜湊相符的 class 包來跑 | **可行**（R5、R6、R11、R14），轉換器不進 App | 去掉 R7 最大的 217 s；剩 JVM 啟動＋類別載入＋直譯，**真機數字未知，要階段 0 量** | 同 C1 減去裝置上轉換；多一個電腦端「轉換＋發包」步驟（自動，不是人工移植）| 同 C1；dex2jar 只在電腦端，不進 IPA | 同 C1 |
| D | **電腦端逐 JAR 轉成 JS**（TeaVM），在現有 JavaScriptCore＋`CatVodHost` 跑 | 理論上可（封閉世界在電腦端可接受）；但 TeaVM 反射受限（R12），XBPQ 用 Gson（反射）與 `javax.crypto`，類別庫涵蓋**未驗證** | 可能比 Zero 快（JSC 直譯器＋無 JVM 啟動），未驗證 | 每個 JAR 都要能整包編譯通過，失敗要逐類修 | TeaVM Apache-2.0；無 GPL 原生碼進 App | 和現有 JS 爬蟲同一性質 |
| E | **方案二**：Android 宿主＋type 4 | 可行但要常駐宿主 | 依網路 | 宿主服務維運 | — | 不影響 App；使用者未選 |
| F | 除錯器 JIT（StikDebug）| 每次手動，不是產品 | 好 | — | — | 不能當前提（R4）|

**判斷**：

- B、F 淘汰；E 使用者未選。
- C1 與 C2 都實現「不再逐支人工移植」。差別在轉換發生在哪裡：C1 任何設定裡的 JAR 都會在手機上自動轉；C2 只有我們工具鏈轉過、列入白名單的 JAR 會跑。C2 同時解決兩件事：最大的效能成本（R7），以及「只跑可信 JAR」的界線（第 7 節）。代價是新的上游 JAR 要等工具鏈跑過才可用（自動化，分鐘級，不是人工移植）。
- codex-dev 的第一階段建議（#9598：簽署＋opt-in＋SHA 固定、先自有樣本、排除 `.so`／UI、走同一 `SpiderRuntime`、核實實際 bytes）已納入 C2 與第 7、9 節。
- D 留作備選：若階段 0 量到 Zero 在 iPhone 太慢或太吃記憶體，再用同一支 XBPQ 試 TeaVM。
- A 不廢：已移植、已驗證的 JS／PY 繼續優先（第 10 節）。

## 5. 無 JIT 的限制與效能

- **沒有 JIT 是硬限制**（R2、R3、R5）：iOS 第三方程式不能有可寫又可執行的記憶體，HotSpot 的 C1／C2、template interpreter 都不能用，只剩純 C++ 的 Zero 直譯器（R5）。Zero 也是 HotSpot 各種模式中最慢的。WebHTV 現有的 JavaScriptCore 同樣只用直譯（R2），所以「沒有 JIT」對 JS 爬蟲也成立，差別只在直譯器本身的速度與啟動成本。
- **已知數字只有 R7（模擬器、最佳化前）**，而且模擬器跑在 Mac CPU 上，不能代表 iPhone：
  - 裝置上轉換：每類約 1.2 秒（217 s／178 類），整包 11.4 MB DEX 超過 180 秒。C2 把這段移到電腦端。
  - 暖機後單次呼叫約 1.1 秒。爬蟲每個方法本來就要打 1～數個網路請求（數百毫秒到數秒），多 1 秒可接受但會被感覺到。
  - 記憶體：RSS 778 MiB、堆積 384 MB～1 GB。iPhone 上 App 被系統終止（jetsam）的門檻依機型而異；這是最大風險。C2 不跑保護庫模擬、只載一個 JAR，堆積上限預計可壓到 128～256 MB，**未驗證**，由階段 0 量。
- **iOS 特有的無 JIT 陷阱**：Zero 經 libffi 呼叫 native 方法。libffi 的 closure 傳統上要動態產生可執行 trampoline；Yingxia 用靜態連結 libffi 3.4.8 並已在 iPhone／Apple TV 跑過（R6），但我們沒有逐行核對它怎麼處理，**未驗證**，列為階段 0 的第一個真機檢查點（第 9.2 節「無 JIT」列）。
- **IPA 體積**：上游沒有標大小（R5）；Yingxia 整包 IPA 約 181 MiB，但含 FFmpeg、Node 等，無法拆出 JVM 份量（R6）。Python 執行環境的前例是 +24 MB 未壓縮（IOS-POC-7A）。JVM＋`java.base` 的實際增量在階段 0 量，不先估。
- **執行緒與逾時**：爬蟲是阻塞式 Java。每個 JAR 在自己的執行緒上跑，呼叫端用 Swift async 等結果；逾時後不能強殺 Java 執行緒，只能丟棄整個 JAR 的類別載入器並重建（第 7.1 節第 5 點）。

## 6. Android／CatVod API 依賴面

### 6.1 實測：四個 JAR 的外部型別（本地 DEX 解析，`artifacts/w337/surf.txt`、`ext.txt`）

| JAR | DEX | 類別 | 方法 | 外部型別 | 主要外部套件（型別數） | 其他 |
| --- | ---: | ---: | ---: | ---: | --- | --- |
| `xyqxbpq.jar` | 1.58 MB | 990 | 6,973 | 412 | java.* 約 170、okhttp3 17、android.* 約 50、gson 7、org.json 3、宿主 `com.github.catvod.crawler.*` 3 | 無 `.so`、無 protobuf |
| `fm.jar` | 0.68 MB | 668 | 4,236 | 379 | okhttp3 internal、smbj、sardine（WebDAV）、quickjs、android.media | 多為本機／檔案類站 |
| `spider.jar`（recha `c953e7c`） | 4.98 MB | 4,015 | 37,335 | 725 | 上述＋rxhttp 18、quickjs（whl／fongmi）12、zxing、protobuf（內含 756 類） | 依賴 FongMi 內建 QuickJS |
| `xiaosa-0807.jar` | 6.19 MB | 3,977 | 37,532 | 742 | 同 spider.jar，另有 `np.protect` 27 類 | 有保護層 |

結論：外部依賴分三層——JDK（`java.*`、`javax.crypto`、`javax.net.ssl`）、第三方函式庫（OkHttp、Gson、org.json、Jsoup，FongMi 由宿主 `App.get().getClassLoader()` 當父載入器提供，`app/.../JarLoader.java:76`）、Android 框架與 CatVod 宿主類別。大 JAR 還依賴 FongMi 宿主的 QuickJS、RxHttp、SMB、zxing。

### 6.2 試驗類別的閉包：`xyqxbpq.jar` 的 `XBPQ`（與對照用的 `AppYsV2`）

方法：同一支 `xyqxbpq.jar`（sha256 `7b732f22…9e16`）用 jadx 反編譯，從 `XBPQ`＋`Init`（FongMi 載入時一定先呼叫 `Init.init`，`JarLoader.java:127`）出發，追 import 與同套件引用。證據 `artifacts/w337/xbpq-closure.txt`（對照：`appysv2-closure.txt`）。同套件比對短類名（混淆後的 `A`、`B`…）會多算，所以這是**上界**，不是精確呼叫圖。

| | `XBPQ`＋`Init` | `AppYsV2`＋`Init` |
| --- | ---: | ---: |
| JAR 內類別（上界）| 232 | 8 |
| 外部非 `java.*` 型別 | 60 | 27 |
| `java.*` 型別 | 48 | 21 |

`XBPQ` 比 `AppYsV2` 多出的外部依賴：

- **UI**：`android.app.Activity`、`AlertDialog`、`DialogInterface`、`view.View`／`WindowManager`／`Display`／`InputMethodManager`、`widget.Button`／`EditText`／`FrameLayout`／`ImageView`／`LinearLayout`／`TextView`、`graphics.drawable.ColorDrawable`、`util.TypedValue`、`android.R`。
- **WebView**：`android.webkit.WebView`／`WebSettings`／`CookieManager`／`CookieSyncManager`。
- **其他**：`SharedPreferences`、`android.util.Base64`、`os.SystemClock`、Gson（含 `@SerializedName`）、`javax.crypto`（`Cipher`、`IvParameterSpec`、`SecretKeySpec`）、`com.google.net.cronet.okhttptransport.CronetInterceptor`、`java.io.File*`、`java.net.Socket`、`java.util.concurrent.Executors`。

閉包內的高風險呼叫點，逐一讀過原始碼（字串以 JAR 內 `HaB.d` 的 XOR 規則在電腦端解碼，只讀不執行）：

| 位置（jadx）| 內容 | 何時走到 | 試驗中的處理 |
| --- | --- | --- | --- |
| `XBPQ.java:1836`、`:6057` → `merge/xbpq/j/k.java:188` | `k.A("内置网页浏览器"／"本站需要验证", …)` 開一個 `WebView` 對話框讓使用者過驗證 | 站方要求驗證時才走 | **這是驗證碼／人機驗證流程，本來就在禁止範圍**。WebView stub 丟例外，該次呼叫失敗；試驗站要挑不觸發驗證的站 |
| `merge/xbpq/j/l.java:98` | `Runtime.getRuntime().exec("chmod 777 " + file)`（寫設定快取檔後）| 由 `merge/xbpq/d/f.java:46`、`d/g.java:60` 存檔時呼叫；能否從 `XBPQ` 的一般流程走到，靜態搜尋**無法確定** | `exec` 一律擋；該呼叫外層已 `try/catch(Exception)`（`l.java:97-101`），檔案照樣寫入，不影響結果 |
| `XBPQ.java:6355` 等 5 處 | `InetAddress.getLocalHost()` | 取本機位址組字串 | stub 回固定回送位址 |
| `merge/xbpq/k/i.java:83-101`、`merge/xyq0208/C0296.java:131-149` | 自訂 `SSLSocketFactory.createSocket` | OkHttp 設「信任全部憑證」時 | OkHttp 殼不走 Java socket，這些類別會載入但不會被呼叫 |
| `merge/xbpq/b/p.java:690` | `CronetInterceptor` | `switch` 的預設分支 | 類別缺少就讓該分支失敗；要在階段 1 確認試驗站不走這個分支 |

結論：`XBPQ` **不是**原文說的「依賴面都在前五層內」：它多了 UI、WebView、`exec`、Cronet 這幾條，但都能用 stub 擋下，而且都不在一般「首頁／分類／搜尋／詳情／播放」路徑上（WebView 只在驗證時出現；`exec` 已被 try/catch 包住）。階段 1 仍選 `XBPQ`，理由是設定中有 9 站、iOS 有 `XBPQ.js` 可對照；但試驗站有兩個條件：①FongMi 與 `XBPQ.js` 都能正常播放，②沒有出現「本站需要验证」。如果 9 站都會觸發驗證或 Cronet 分支，就改用依賴最小的 `AppYsV2`（同一支 JAR，閉包 8 類）當階段 1。

### 6.3 相容層要提供什麼（只做一次，跨 JAR 共用）

| 層 | 要提供的 | 做法 | 試驗階段 0／1 需要 |
| --- | --- | --- | --- |
| CatVod 宿主 | `com.github.catvod.crawler.Spider`（13 方法空實作）、`SpiderDebug`、`SpiderApi`；`Init`／`Proxy` 的靜態呼叫慣例（`JarLoader.java:127`、`:141`）；`siteKey` 欄位 | 照 `catvod/src/main/java/com/github/catvod/crawler/Spider.java` 寫 Java 版宿主類別，橋接到 `SpiderRuntime` | 要 |
| Android 框架 | `Context`（只給 `getSharedPreferences`、`getCacheDir`／`getFilesDir` 指向 App 沙盒內專用資料夾）、`SharedPreferences`（接 `StorageHost`）、`TextUtils`、`android.util.Base64`、`Uri`、`Build`（固定值）、`Handler`／`Looper`（單執行緒佇列）、`Toast`／`Log`（轉 log）| 自寫最小 stub，**只補 JAR 實際引用到的方法**，沒實作的方法丟 `UnsupportedOperationException` 並記錄類別＋方法名 | 要（`XBPQ` 用 `Context`、`SharedPreferences`、`Base64`、`TextUtils`、`SystemClock`；UI／WebView 類只要能載入、呼叫就丟例外，見第 6.2 節）|
| 網路 | `okhttp3` 的 `OkHttpClient`／`Request`／`Response`／`Call`／`FormBody`／`MediaType`／`Cookie(Jar)`／`HttpUrl`；`javax.net.ssl` 只到「信任全部」這類設定 API 的空殼 | **不搬真 OkHttp**（4.x 是 Kotlin，要 kotlin-stdlib；3.x 的 socket／TLS 依賴 JDK 網路堆疊），寫同名 API 的薄殼，送出走既有 `HTTPHost`（`URLSession`，沿用 App 的代理、DNS、標頭、逾時與 Cookie 規則）| 要 |
| JSON／HTML | `org.json`（Android 內建，JDK 沒有）、Gson、Jsoup | `org.json`、Gson、Jsoup 都是純 Java，可原樣打包進執行環境（授權見第 7 節）| `org.json`＋Gson 要 |
| JDK | `java.util`、`regex`、`text`、`nio.charset`、`security.MessageDigest`、`javax.crypto`（AES／DES／RSA）、`java.net.URLEncoder`、`InetAddress` | 由所選 JVM 的類別庫提供；`InetAddress`、`Socket`、`Runtime.exec`、`System.load*`、`DexClassLoader` 一律擋（第 7 節）| 要（不含被擋的）|
| 本輪不提供 | `WebView`、`View`／`widget`／`AlertDialog`（UI；只給「呼叫就丟例外」的空類別，讓含這些參照的類別能載入）、Cronet、`android.media`、QuickJS（FongMi 宿主）、RxHttp、SMB／WebDAV、zxing、protobuf 依賴的大 JAR、任何 `.so` | 用到就讓該站載入失敗並報出缺哪個類別 | 不要 |

做一次就能跨 JAR 共用的是前五層；`XBPQ` 另需第六層的「能載入、不能用」空類別（第 6.2 節）。「本輪不提供」那層決定了大 JAR（`spider.jar`、`xiaosa-0807.jar`、`river-fman.jar`）的多數類別仍跑不動，第一輪只鎖定 `xyqxbpq.jar` 這種小依賴面的 JAR。

## 7. 授權與安全

### 7.1 只跑可信 JAR（信任界線）

1. **白名單以實際 bytes 為準**：白名單隨官方爬蟲包（`SpiderPack` manifest，既有雜湊驗證機制）發布，由我們在電腦端審過、轉換過才加入，每筆是「原 JAR SHA-256、class 包 SHA-256、轉換器版本、相容層最低版本」。C2 下裝置端驗兩件事：
   - 設定檔這一站引用的原 JAR：這次實際下載的 bytes 算 SHA-256，必須在白名單上（只算雜湊，不解開、不執行原 JAR）。
   - 要執行的 class 包：這次實際下載的 bytes 算 SHA-256，必須等於白名單上對應的值。

   **不能沿用 `JarFingerprints`**：它只記「上次看到的雜湊」、連不上時沿用舊值（`SpiderPack.swift:394-396`），是給類別對應判斷失效用的，不是授權執行用的。
2. **來源**：JAR 只從設定檔同源的 HTTPS 位址取得（沿用 drpy／Python 的同源＋HTTPS 規則，IOS-POC-6B、7A）；匯入檔案（無來源）不執行。
3. **明確 opt-in**：設定頁開關，預設關；開啟時說明「會執行設定檔提供的 Java 程式」。
4. **不支援動態載入與 native**：`DexClassLoader`／`PathClassLoader`、`System.load`／`loadLibrary`、`Runtime.exec`／`ProcessBuilder`、反射存取相容層以外的宿主類別，一律丟例外並使該站載入失敗。JAR 內有 `.so` 或加密 payload（H 類）直接拒絕，不嘗試。
5. **資源邊界**：檔案只能寫 App 沙盒內每個 JAR 一個專用資料夾；網路只能經 OkHttp 殼 → `HTTPHost`（沒有原生 socket）；每次呼叫有逾時（比照 `JavaScriptSpiderRuntime` 預設 30 秒，`JavaScriptSpiderRuntime.swift:24`；逾時後該 JAR 的執行緒要能被中止或整個執行環境丟棄重建）；一個 JAR 一個隔離的類別載入器，站與站之間不共享靜態狀態（對應 FongMi 的 `md5(jar)+siteKey`）。
6. **快取**：
   - C2：裝置端沒有轉換，只快取下載來的 class 包。key＝class 包 SHA-256；每次載入前重算雜湊，不符就刪掉重新下載。白名單改版或相容層版本低於白名單要求時，該筆失效。
   - C1（只在使用者選手機端轉換時適用）：key＝原 JAR SHA-256＋轉換器版本＋相容層版本，任一變動就重轉；轉出的 class 也記雜湊，被改動就丟棄。

### 7.2 既有限制不變

不做 DRM／CENC 解密、不取用或推導內容金鑰、不繞過登入或付費、不解驗證碼。執行原 JAR **不改變**這些界線：若某 JAR 的邏輯本身就是在做上述事情，該 JAR 不進白名單。H 類 JAR 的「`.so` 解密出 Spider」屬於執行受保護的程式，本設計不支援，也不研究繞過方法。

### 7.3 散布規則

- WebHTV 本身是 GPL-3.0（`LICENSE.md`）。
- OpenJDK（openjdk/mobile）是 GPL-2.0＋Classpath Exception（R5）。CPE 允許與其他授權的獨立模組連結；但我們若修改 JVM（Yingxia 就有本地 patch），修改後的 JVM 原始碼要一起公開。**實作前要確認 GPL-2.0＋CPE 靜態連結進 GPL-3.0 App 的相容性**，本文不下法律結論。
- 參考或引入 Yingxia 的 stub／patch：GPL-3.0-only，與 WebHTV 相容，要保留著作權與出處。它的 Unicorn／Keystone 授權疑問（R6 自述「still an open question」）只跟保護庫模擬有關，本設計不引入。
- **第三方 JAR 衍生程式碼的散布（C2 特有）**：class 包是第三方 JAR 轉出來的程式，原作者與授權都不明。如果隨 WebHTV 官方爬蟲包公開發布，等於 WebHTV 的公開 repo／release 再散布第三方程式，這是 C1 沒有的風險（C1 只在使用者自己的手機上轉）。界線比照 W-333／W-334：WebHTV 公開的東西不帶站台內容與第三方程式。可選的放法：
  1. **class 包放在原 JAR 旁邊**（使用者的設定庫，例如 `jar/xyqxbpq.classes.jar`），WebHTV 官方包只發雜湊白名單。可見度與原 JAR 相同：原 JAR 現在就在使用者的公開 repo（`st7833232/recha` 為 public，2026-12-01 以 `gh api` 確認）。WebHTV 本身不新增散布。**建議**。
  2. class 包隨 WebHTV 官方爬蟲包公開發布：最省事，但就是上面的再散布風險。**不建議**。
  3. 只發雜湊白名單，由手機自己轉並快取（C1 的轉換＋C2 的白名單）：不散布任何衍生程式，代價是首次使用的轉換時間（R7 的分鐘級）回來了。
- dex2jar（Apache-2.0）在 C2 只用在電腦端，不進 IPA。Gson（Apache-2.0）、Jsoup（MIT）可打包。`org.json` 要選授權乾淨的實作（例如 AOSP libcore 的 Apache-2.0 版本），實作時確認。
- **App Store**：2.5.2 明文禁止（R1）。這個功能只能存在於 SideStore 散布的版本，送審版本（若將來有）必須在編譯期整個拿掉，不只是關開關。

## 8. 方案二（Android 宿主＋type 4）為何不列入本輪

使用者沒選；它要一台常駐的 Android 宿主與對外 HTTPS 服務，超出 App 本身。保留為退路，不展開。

## 9. 真機試驗範圍與驗收

### 9.1 樣本

- **階段 0（自有樣本）**：自己寫一支最小 Spider（Java 原始碼進 repo，用 `d8` 編成 DEX 再包 JAR）：`homeContent` 回固定 JSON、`categoryContent` 透過 OkHttp 殼打一個本機假站、`playerContent` 回 m3u8。只驗證「DEX →（電腦端）轉換 → 無 JIT 執行 → `SpiderRuntime` → UI」整條路通，與任何第三方 JAR 無關。
- **階段 1（一支合法原 JAR、一個類別）**：使用者目前設定（recha `e790bb21` 的 `wang-movie.json`）已引用的 `./jar/xyqxbpq.jar`（sha256 `7b732f2289236619b791d9c5a0d862d42c9bf3e5bb6123a6982736329bbe9e16`，DEX 1.58 MB、990 類、無 `.so`、無保護層、無 protobuf），類別 `csp_XBPQ`（設定中 9 站），挑 1 站。理由：一般流程的依賴在第 6.3 節前五層內，UI／WebView／`exec` 只在驗證或存檔分支出現且可擋（第 6.2 節的實測與試驗站條件）；iOS 已有 `ios/Spiders/XBPQ.js` 移植版，可對同一站同一輸入逐方法比對輸出（黃金對照）。
- 不選：`river-fman.jar`（sha256 `3133519d…`，3,927 類，含 `np.protect` 27 類保護層與 protobuf）、`spider.jar`／`xiaosa-0807.jar`（依賴 QuickJS、RxHttp）、任何 H 類 JAR。

### 9.2 驗收（階段 1）

| 項目 | 標準 |
| --- | --- |
| 功能 | `init`、首頁、分類第 1／2 頁、搜尋、詳情、播放 6 個方法對同一站的輸出，與 `XBPQ.js` 正規化後（排序、空白）的片單 ID、片名、集數、播放網址一致；不一致要逐項列原因 |
| 播放 | iPhone 上起播、持續播放 2 分鐘以上、拖動（seek）一次成功 |
| 無 JIT | 「不呼叫 `mmap(PROT_EXEC)`／`MAP_JIT`」由 Claude 在 Simulator 用 Instruments／符號檢查（`nm` 看 JVM 靜態庫有沒有參照 `MAP_JIT`、`pthread_jit_write_protect_np`）確認；真機只看實跑時有沒有被系統終止，Simulator 不能代表這點 |
| 冷啟動 | C2 下裝置端沒有轉換。分段量：①第一次（下載原 JAR 算雜湊＋下載 class 包＋驗雜湊）②JVM 啟動 ③類別載入＋`Init`／`init` ④首頁。第二次（class 包已快取）再量 ②～④。門檻：已快取時 ②～④ 合計 ≤ 3 秒（同網路下 `XBPQ.js` 的值一併記錄）|
| 熱路徑 | 每個方法的耗時，與 `XBPQ.js` 比；超過 3 倍要列為風險 |
| 記憶體 | 峰值常駐記憶體（Xcode Instruments 或 `os_proc_available_memory`），堆積上限先設 256 MB；峰值超過 300 MB 或被系統終止列為風險 |
| 體積 | IPA 增加量（JVM＋類別庫＋相容層）|
| 開關 | 設定頁的開關關閉後，同一站回到 `XBPQ.js`，不需重開 App |
| 安全 | 非白名單 JAR、雜湊不符的 JAR、引用被擋 API 的 JAR，都拒絕執行並顯示原因（各 1 個負面測試）|

### 9.3 交付與無實機的替代

- 交付：Claude 用 Simulator 跑完功能與開關驗收（AGENTS 慣例，證據截圖＋log），再 build 真機版證明能編譯，交 IPA 給使用者用 SideStore 安裝；**不直接裝到 iPhone**。
- 真機項目（無 JIT、冷啟動、記憶體、播放）只能由使用者裝 IPA 後回報；沒有實機結果前，「無 JIT 可行」只能寫「Simulator 功能通過、真機未驗證」，不能寫成通過。
- 階段 0 若在 Simulator 就失敗，不進階段 1。

## 10. 回滾

- 新執行環境放在獨立 Swift target／framework，App 只透過 `SpiderRuntime` 接；功能開關預設關。
- 解析順序維持：已移植的 JS／PY（registry）優先 → IOS-POC-55 類別對應 → 最後才是 JAR 執行環境，所以開關關閉或移除時，現有可用站台行為完全不變。
- 回滾＝關開關（使用者端立即生效）；程式層回滾＝revert 該實作 commit（只有新 target＋註冊一行）。class 包快取（C2）或轉換快取（C1）放在 App 沙盒專用資料夾，關閉時一併清除。
- `docs/IOS_SPIDER_RUNTIME_SPEC.md` 的「不執行 DEX」原則只在階段 1 驗收通過、使用者核准上線後才改寫；試驗期間在該文件加一行註記指向本文件。

## 11. 建議與待使用者決定

**建議：採 C2（內嵌 Zero＋電腦端轉換＋白名單，class 包放在原 JAR 旁邊、不隨 WebHTV 公開發布），先做階段 0（自有樣本），通過後再做階段 1（`xyqxbpq.jar` 的 `XBPQ`，一站）。現有 JS／PY 爬蟲維持優先，不移除。**

估時（Claude 實際作業時間，網路與建置等待另計）：

- 階段 0：Zero 交叉編譯與 patch 0.5～1 天（建置問題未知，最大不確定）＋Java 宿主／橋接／最小 stub 1 天＋Simulator 驗證與 IPA 0.5 天。
- 階段 1：stub 補到 XBPQ 需要的範圍、電腦端轉換工具、黃金對照 1～1.5 天。
- 真機數字要等使用者裝 IPA 回報。

需要使用者決定的（Manager 彙整後再問）：

1. **核准階段 0 實作（建議）**。這是新範圍，也是二進位層級的變動：App 會多出 JVM，體積增加量未知，還有 GPL 原始碼公開義務。核准後依 AGENTS.md 第 7 節另開實作單。
2. **轉換放在哪裡、轉好的檔案放在哪裡**（第 7.3 節）：
   - 電腦端轉換，轉好的檔案放在你設定庫裡原 JAR 旁邊（建議）：只有白名單上的 JAR 會跑，首次使用不必等數分鐘；WebHTV 公開的爬蟲包不帶第三方程式。代價：轉好的檔案會跟原 JAR 一樣出現在你的公開設定庫。
   - 電腦端轉換，轉好的檔案隨 WebHTV 官方爬蟲包公開發布：最省事，但 WebHTV 會公開再散布來源與授權不明的第三方程式。不建議。
   - 手機端轉換（最接近你選的方案一原文）：不散布任何轉換後的程式；但第一次開站要等很久（他人實測模擬器上分鐘級）。若同時保留白名單，安全界線不變；不保留白名單，就是任何 JAR 都會跑。
3. 不做：維持逐支移植（A）。

本輪**未驗證**：所有效能、記憶體、體積數字都只來自 Yingxia 的模擬器量測（R7）；Zero 在 iPhone 上的實際表現、libffi 行為、我們這邊的 IPA 增量，都沒有實測。

## 12. 使用者決定（2026-12-01）

- 來源：Manager 看板 #9635、#9642 轉述。使用者原話（2026-12-01 約 16:10 台北）：「1-1、2-3，我要照方案一原文在手機上轉換 第一次開站要等好幾分鐘 要重構相關函式提高效率」。
- 白名單是否取消使用者沒選，Manager 決定先保留（#9642）。
- 第 1 題選 1：**核准試驗階段 0**，由 W-338 實作（`task/W-338`，底稿 `origin/ios-poc` `9e82d1ca`）。
- 第 2 題選 3：**轉換在手機上做（C1，方案一原文）**，不發布轉換後的 class 包，所以第 7.3 節的再散布風險不發生。使用者接受第一次開站要等，並要求重構相關函式提高轉換效率；轉換效率由 W-339（claude-dev-2）負責。
- 因此本文的建議（C2）**不採用**。以下改依 C1：
  - 第 7.1 節第 6 點的 C1 快取規則生效；C2 的 class 包驗證不實作。
  - 第 9.2 節冷啟動改量：①下載原 JAR、驗雜湊 ②JVM 啟動 ③裝置上轉換（第一次）④類別載入＋`init` ⑤首頁；第二次（轉換快取命中）量 ②、④、⑤。
- **白名單暫時保留**：階段 0／1 只執行自有樣本與指定的 JAR（以原 JAR 實際 bytes 的 SHA-256 比對）。是否取消白名單，等階段 1 結果出來再問使用者。

## W-339 手機端 DEX→class 轉換元件（Mac JVM 量測，2026-12-01）

> herdr 工單 W-339（claude-dev-2），分支 `task/W-339`，底稿 `task/W-337` `13b12c5c`（派工寫 `origin/ios-poc` `9e82d1ca`，但本文件只在 `task/W-337` 上，要寫入本文件只能以它為底；新程式在獨立目錄，合併時不衝突）。依第 12 節使用者選的 C1（手機上轉換）。只在 Mac JVM 量測，**沒有在 Zero／iPhone 上跑過**。

### 程式與介面

- 位置：`ios/JarRuntime/dex2class/`，獨立 Gradle 專案（不併入 Android 建置）。建置與測試：`bash ./gradlew -p ios/JarRuntime/dex2class test runtimeJars`，輸出 `build/runtime/`（`dex2class.jar` 21 KB＋dex2jar 2.4.39／ASM 9.11.1 共 11 個 jar，合計約 1.2 MB），全部是 Java 8 位元碼，給 W-338 的 Zero classpath 用。
- 依賴：dex2jar 用 ThexXTURBOXx 分支在 Maven Central 的 `de.femtopedia.dex2jar:dex-translator:2.4.39`（Apache-2.0，R11）；排除只供 jar→dex 用的 `d2j-external`（打包的 dx）。
- 介面（W-338 接這兩個）：
  - `DexClassStore.open(jar, jarSha256, cacheRoot, compatVersion)`：`jarSha256` 由 Swift 端算好傳入（白名單本來就要算；Java 在直譯器上算 SHA-256 慢），傳 null 才在 Java 算。
  - `new DexJarClassLoader(store, parent)`：每個 JAR 一個載入器，parent-first（與 FongMi 的 DexClassLoader 一致，相容層的 `Spider`／`android.*` 優先於 JAR 自帶的同名類別）。

### 效率改寫（相對「整包 dex2jar」）

1. **按需逐類轉換**：類別載入器要哪個類別才轉哪個（dex2jar `DexFileReader.accept(visitor, classIdx, flags)`＋`Dex2Asm.convertClass`），沒用到的類別不轉。
2. **依 JAR SHA 持久快取**：目錄＝`<JAR SHA-256>-<轉換器版本>-<相容層版本>`（第 7.1 節第 6 點 C1 規則），任一變動換新目錄，並刪掉同一 JAR 的舊目錄。`classes.idx` 存類別名單；每個類別存成 `<序號>.class`，前 4 bytes 是 CRC32，不符就刪掉重轉。用序號不用類別名當檔名，因為混淆 JAR 有只差大小寫的類別（`a`／`A`），在不分大小寫的檔案系統會撞名。寫檔一律先寫暫存檔再 rename，當機不會留下半個檔。
3. **快取命中時完全不載入 dex2jar／ASM**：轉換器只在第一次未命中時建立；暖啟動用 `-verbose:class` 檢查，載入的 `com.googlecode`／`org.objectweb.asm.tree` 類別數＝0。
4. **重寫 dex2jar 的 `RemoveLocalFromSSA.removeLoopFromPhi`**（`FastRemoveLocalFromSSA.java`，衍生自 Apache-2.0 原檔並註明出處）：原版把每個 phi 的全部祖先集合複製到每個後代直到不動點，大方法上是平方級時間與記憶體；改為只傳「沒有／唯一一個／多個」來源，結果相同，每個節點最多變兩次。另把 `simpleAssign` 的逐筆 `Iterator.remove`（每次 O(n)）改為一次 `removeIf`。
   - 等價證據：xyqxbpq.jar 全部 2,128 個有 phi 的方法，原版與新版的替換結果逐一相同（以 locals 序號比對）；`FastRemoveLocalFromSSATest` 對自有樣本做同樣比對，故意改壞新版時測試會失敗（已實測）。
   - 原版 dex2jar 本身輸出不固定：同一 JAR 轉兩次，990 類中有 263 類 bytes 不同（以物件 identity hash 排序造成），所以不能用 bytes 相同當等價判準。
5. **跳過用不到的套件**：由第 1 點涵蓋，沒有被載入的類別（含整個用不到的套件）不轉、不解析程式碼；只有第一次未命中時對全部類別讀一次類別層標註（不讀程式碼，`-Xint` 0.4～1.0 s），用來還原內部類別關係。
6. **平行**：不做。dex2jar 的轉換步驟是共用的靜態物件（`Dex2Asm.T_*`），多執行緒同時轉換不安全，轉換一律序列化；類別載入本身也是一個接一個要。可行的平行是「背景預先轉換」：宿主在使用者點站前，於背景執行緒呼叫 `classBytes(主類別)`（見下方給 W-338 的建議）。
7. **其他**：沿用 dex2jar CLI 預設跳過除錯資訊；DEX 035 輸出 class 版本 50、只算 max stack／locals（不算 stack map frame，HotSpot 對版本 50 會退回舊驗證器）；DEX 037 以上輸出版本 52，必須算 frame，否則驗證失敗（以 min-api 26 的樣本測過）。不套 dex2jar 的 `LambadaNameSafeClassAdapter`：JVM 類別名允許 `-`，改名反而會讓按 DEX 名稱找類別失敗（樣本的 `Named$-CC` 已驗證可載入）。

### 量測（Mac，arm64，JBR 17.0.14；`-Xint`＝只用直譯器，最接近 Zero，但 Zero 是 C++ 直譯器、比它慢，倍數未量）

`xyqxbpq.jar`（sha256 `7b732f22…9e16`，990 類）。「閉包」＝從 `XBPQ`＋`Init` 出發，沿常數池類別參考與描述子能走到的 JAR 內類別＝**323 類，是按需載入的上界**；實際某站首頁只會載入其中一部分（R7 的基準是 178 類）。

| 情境 | 轉換類數 | 時間 | 堆積峰值 | 最大 RSS |
| --- | --- | --- | --- | --- |
| 改寫前，閉包，`-Xint`，冷 | 323 | 70.7 s | 984 MiB | 438 MiB |
| **改寫後，閉包，`-Xint`，冷** | 323 | **53.9 s** | 661 MiB | 501 MiB |
| 改寫後，閉包，`-Xint -Xmx256m`，冷 | 323 | 63.0 s | 373 MiB* | 291 MiB |
| 改寫後，閉包，`-Xmx192m`，冷 | — | OOM | — | — |
| **改寫後，閉包，`-Xint`，暖（快取命中）** | 0 | **0.70 s**（開啟 0.29 s＋讀 323 檔 0.40 s）| 7.9 MiB | 53 MiB |
| 改寫後，閉包，JIT，冷／暖 | 323／0 | 7.2 s／0.37 s | 1,310／9.9 MiB | 1,109／66 MiB |
| 整包 990 類，JIT，冷（比較用）| 990 | 8.7 s | 1,172 MiB | 1,464 MiB |
| 整包 990 類，`-Xint`，冷（比較用）| 990 | 80.4 s | 695 MiB | — |
| 自有樣本（`sample.DemoSpider`），`-Xint`，冷／暖 | 7／0（共 9 類）| 0.31 s／0.09 s | 11.9／3.9 MiB | 58／47 MiB |

\* 各記憶體池峰值相加，會高於 `-Xmx`。

- 單一 `XBPQ` 類別（182 KB，`detailContent` 等 3 個方法各約 7,000～10,000 條指令）就占冷啟動的大部分：`-Xint`、固定 1 GB 堆積下 **原版 74.0 s → 改寫後 38.3 s**（`RemoveLocalFromSSA` 41.4 s → 9.3 s）。其餘 322 類合計約 6 s（每類約 19 ms）。
- 演算法層級（與直譯器速度無關的量）：
  - 轉換類數／產出位元組：按需閉包 323 類、0.89 MB，整包 990 類、2.56 MB；實際按需載入只會更少。
  - 配置量（執行緒配置的位元組，`-Xint`）：閉包冷 2,157 MiB、暖 7 MiB、整包 3,189 MiB。單一 `XBPQ` 類別：原版 2,126 MiB → 改寫後 1,907 MiB（−10%）。phi 改寫主要省的是**同時存活**的記憶體與時間，總配置量只少一成；剩下的配置大多來自 UnSSA 的每指令活躍陣列。
  - 同一 `-Xint` 冷閉包重跑一次為 48.3 s（上表 53.9 s），單次量測有約 10% 的起伏。
- 記憶體：轉換 `XBPQ` 時堆積需要 192～256 MB 之間；**W-338 的 Zero 在轉換期間堆積上限至少給 256 MB**。暖啟動只要個位數 MiB。
- 對照 R7（Yingxia，Zero，模擬器）：178 類 217 s。我們在 `-Xint` 上 323 類 53.9 s；換到 Zero 會再慢一個未知倍數，**iPhone 上 `XBPQ` 首次轉換仍可能是分鐘級**，要 W-338 實測。

### 剩下的熱點與建議

- 改寫後 `XBPQ` 的時間主要在 dex2jar 的 `UnSSATransformer`（活躍變數分析，每條指令一個「全部 locals」大小的陣列，`-Xint` 約 18 s）與 `Ir2JRegAssignTransformer`（約 7 s）。要再快，得重寫成稀疏／bitset 的活躍分析；改動大、驗證難（原版輸出本來就不固定），本單不做，列為後續候選。
- 給 W-338 的接法：①Swift 算 JAR SHA-256 後傳入；②設定檔載入後就在背景執行緒呼叫 `store.classBytes("<spider 類別>")` 預先轉主類別（例如 `com.github.catvod.spider.XBPQ`），使用者點站前多半已轉好；③轉換期間堆積上限 ≥256 MB；④DEX 035 的 JAR 不需要關閉驗證器。

### 驗證與未驗證

- 已驗證（Mac JVM）：`test` 5/5（035／038 兩種 DEX 版本：轉換結果與 javac 編譯版逐方法輸出相同、未用到的類別沒轉、暖啟動 0 次轉換且不建立轉換器、CRC 損壞重轉、相容層版本變更換目錄並刪舊目錄；`removeLoopFromPhi` 與原版決策相同）；上表量測。
- 未驗證：Zero 與 iPhone 上的時間與記憶體（W-338）；`XBPQ` 實際按需載入的類數（需要相容層 stub，Mac 上只能量閉包上界）；DEX 037 以上的 frame 計算在「兩個 android 型別、DEX 內找不到共同父類」時退回 `java/lang/Object`（與原版 dex2jar 相同），真實 JAR 未遇過。
- Ponytail：已跑（W-339 diff）。採納 2 項：補 `FastRemoveLocalFromSSATest`（並以故意改壞驗證會失敗）、刪除只供比對用的 `stock` 開關與 Bench `compare` 模式；1 項不改（測試用 JDK 提供者未關閉，只在測試 JVM 內，已加註）。
- 量測重現：`build/runtime/*.jar`＋`build/classes/java/test` 為 classpath，`java [-Xint] webhtv.dex2class.Bench closure <jar> <cacheDir> <根類別>...`（同一 cacheDir 跑第二次＝暖）；`full <jar> <cacheDir>` 轉整包；`sample <out.jar>` 產生自有樣本。xyqxbpq.jar 是第三方檔，不進 repo。

## W-340 轉換效率第二輪：UnSSA（2026-12-01）

> herdr 工單 W-340（claude-dev-2），分支 `task/W-340`，底稿 `task/W-339` `b66cbde3`（含 `2a538eb7`）。只動 `ios/JarRuntime/dex2class/` 與本文件；W-338 用的介面不變。

### 改了什麼

- `FastUnSSATransformer.java`：dex2jar 2.4.39 `UnSSATransformer`（Apache-2.0）的複本，只改三處，決策不變：
  1. `LiveA.merge` 每次都對每個 local 格子呼叫 `HashMap<Integer>.containsKey(i)`；格子編號超過 127 時，每次都會新配置一個 `Integer`。改成重複使用的 `boolean[]` 標記。
  2. `genRegGraph` 的 `HashSet<Integer> excludeIdx` 同樣改成 `boolean[]`。
  3. `markUsed` 的 `UniqueQueue`（LinkedList＋HashSet）改成 `ArrayDeque`；原有的 `used` 集合仍擋重複處理，結果相同。
- 依據：JFR 配置取樣顯示 UnSSA 約 950 MB 配置中，`Integer` 裝箱 486 MB、LinkedList 節點 235 MB。
- `DexConverter` 的 optimize 改用此類別；其餘步驟不變。

### 等價證據

- xyqxbpq.jar 全部 1,282 個在 UnSSA 時仍有 phi 的方法：原版與新版轉出的 IR 逐字相同（標籤名是 identity hash，依出現順序重新編號後比對）；原版跑兩次也逐字相同。
- `StockEquivalenceTest.unSsaSameAsStock` 對自有樣本做同樣比對。樣本新增 `mix()`（互換與 lost-copy 迴圈，phi 會互相干擾）。故意拿掉「跳過 phi 格子」時測試會失敗（已實測）。另一個故意改壞的版本只會多出自己排斥自己的一條邊，UnSSA 結束後不再被讀取，所以不影響輸出，測試也測不出來。

### 量測（Mac，`-Xint`；量測時這台機器負載平均約 25～60，時間有雜訊，同一批次內的比例才可比；配置量不受負載影響）

| 項目 | 原版 dex2jar | W-339 | **W-340** |
| --- | --- | --- | --- |
| `XBPQ` 單類，固定 1 GB 堆積（同一批次）| 94.4 s | 50.5 s | **27.3 s** |
| 其中 UnSSA | 21.4 s | 25.1 s | **6.0 s** |
| `XBPQ` 單類配置量 | 2,132 MiB | 1,911 MiB | **1,212 MiB** |
| 閉包 323 類，冷 | 70.7 s | 53.9／48.3 s | **30.7 s** |
| 閉包配置量 | — | 2,157 MiB | **1,436 MiB** |
| 閉包，暖（快取命中）| — | 0.70／0.56 s | 0.54 s |
| 轉換期最低堆積 | — | 192～256 MB（192 MB OOM）| **128～160 MB**（160 MB 通過，`-Xint` 25.9 s；128 MB OOM）|

- 閉包冷轉換比 W-339 少 36～43%，配置量少 33%，堆積下限從 >192 MB 降到 ≤160 MB。
- 剩下的熱點（同一批次 `XBPQ`）：`RemoveLocalFromSSA` 其餘部分約 9.5 s、`Ir2JRegAssignTransformer` 約 8 s（其中約四成在 `SimpleLiveAnalyze.markUsed`，同樣是 UniqueQueue／HashSet 模式）。再做一輪估計只能再少約一成，本單不做，列為候選。

### 驗證

- `test` 6/6（含兩個與原版等價的比對）；Ponytail 已跑：無須修正（先前自查刪掉 `clearSlots` 一個沒用到的參數）。
- 未驗證：Zero／iPhone 上的實際時間與記憶體（W-338）。

## W-341 轉換鎖改全域（2026-12-01）

- 原因：dex2jar 的轉換步驟（`Dex2Asm.T_*`）是所有轉換器共用的靜態物件；原本的鎖只在單一 `DexClassStore` 內，背景預轉與前景開站若各開一個 store，可能同時使用這些物件。改為 `DexConverter` 內一把全程序共用的鎖，轉換（含標註掃描）一次只跑一個。鎖的順序固定是「類別載入器 → store → 全域鎖」，不會死結。
- 測試：`twoStoresConvertConcurrently`，兩個 store 同時轉換，輸出都與 javac 編譯版相同。
- 輸出不變、不升 `CONVERTER_VERSION`：新的 JVM 依同樣順序整包轉換 xyqxbpq.jar，990 個 class 檔與 `7d6ac2fe` 逐 byte 相同。
- 已知性質（原版 dex2jar 就是這樣）：同一個 JVM 內，第二次轉同一類別的 bytes 可能不同。依序轉兩次 990 類就有 251 類不同，原因是內部依物件 identity hash 排序。語意相同，所以快取與測試都不以 bytes 判斷等價。
- 驗收規則（Manager #9701）：轉換是否成功，以**冷跑（空快取）`failedMethods=0`** 為準。暖跑命中快取時計數一律是 0，不能拿來當證據。xyqxbpq.jar 冷跑目前為 0。

## W-342 轉換效率第三輪：RemoveLocal 與 RegAssign（2026-12-01）

> herdr 工單 W-342（claude-dev-2），分支 `task/W-342`，底稿 `task/W-341` `bf270785`。只動 `ios/JarRuntime/dex2class/` 與本文件；W-338 介面不變。參考 codex-dev 的 `artifacts/w340-codex-ideas.md`，以自己的剖析為準。

### 改了什麼（決策都不變）

1. `FastRemoveLocalFromSSA`：
   - 從 `method.locals` 刪掉被取代的 local：原版每個都呼叫一次 `ArrayList.remove(Object)`，每次都掃整個清單；剖析時占這一步 95%。改成一次掃過，每個 key 只刪第一個出現的，結果與順序都相同。
   - `fixReplace`：原版每次呼叫都把整張取代表排序，再反覆掃到不再變動，而且在迴圈裡被呼叫很多次；改完上一項後它占剩下的 70%。沒有環時，原版的結果就是「沿取代鏈走到底的那個 local」，改成每個 local 只走一次並記住結果。有兩個以上 local 成環時，原版結果會受掃描順序影響，所以仍跑原版迴圈（原版程式保留為 `fixReplaceStock`）。
2. `FastIr2JRegAssignTransformer`（dex2jar 2.4.39 `Ir2JRegAssignTransformer` 複本，Apache-2.0）：
   - 原版先在所有不同型別的暫存器之間加上「不可同格／偏好同格」的邊，分組時再全部刪掉；改成一開始就不加（三個加邊處都檢查型別），分組時就沒有東西要刪。
   - 活躍分析的 `markUsed` 改用 `ArrayDeque`，不用 `UniqueQueue`＋`HashSet`。標記結果是同一個閉包；同一個值處理兩次只會重讀已設好的旗標。

### 等價證據

- xyqxbpq.jar 全部 5,540 個有程式碼的方法，在同一份複製的輸入上比對：
  - RemoveLocal 整個步驟（IR、剩下的 locals 與順序、回傳值）5,540／5,540 相同。
  - RegAssign（IR＋每個 local 分到的暫存器編號）5,540／5,540 相同。
  - 比對前把 phi 運算元排序，因為原版用 `HashSet` 填運算元；不排序時，原版跑兩次就有 878 個方法不同。
- 單元測試：
  - `StockEquivalenceTest.removeLocalPassSameAsStock`、`regAssignSameAsStock`。
  - `FixReplaceTest`：3,000 個隨機取代表，其中 100 個以上有環，結果與原版相同；拿掉「有環就用原版」時會失敗。
- 故意改壞的驗證：
  - 拿掉 locals 刪除、`markUsed` 不走 `otherParents`：樣本測試都會失敗。
  - 加回跨型別邊：樣本測不出來（樣本裡同型別的度數沒有平手），但 xyqxbpq 比對只剩 5,306／5,540 相同，抓得到。
- **輸出 bytes 會變**：改寫後雜湊物件的先後不同，phi 運算元順序跟著不同，結果是語意相同、bytes 不同（原版在同一 JVM 內本來就會這樣，見 W-341 節）。依規則把 `CONVERTER_VERSION` 升為 `d2j2.4.39-w342.1`；`open` 會自動刪掉同一 JAR 的舊版快取。

### 量測（Mac，`-Xint`，同批次與 `bf270785` 交錯跑；機器負載 25～300，牆鐘時間不可靠，改看 CPU 時間）

| 項目 | W-341 `bf270785` | **W-342** |
| --- | --- | --- |
| `XBPQ` 單類 CPU 時間（3 次，中位數）| 24.2 s | **14.7 s（−39%）** |
| 其中 RemoveLocal | 9.3 s | **2.8 s（−70%）** |
| 其中 RegAssign | 6.6 s | **4.0 s（−39%）** |
| 其中 UnSSA | 4.7 s | 4.8 s（未改）|
| `XBPQ` 單類配置量 | 1,213 MiB | 1,123 MiB（−7%）|
| 閉包 323 類，冷，CPU 時間（2 次）| 19.5／17.8 s | **13.4／15.6 s（約 −22%）** |
| 閉包配置量 | 1,436 MiB | 1,333 MiB |
| 閉包，暖 | — | 0.29 s，不載入 dex2jar |
| 冷跑 `failedMethods` | 0 | 0 |
| 轉換期最低堆積 | 128～160 MB | 128～160 MB（不變；峰值來自 UnSSA 的每指令陣列）|

- 三輪合計（`XBPQ` 單類 `-Xint`）：原版 dex2jar 約 74～94 s → W-342 約 15 s（不同批次、負載不同，只看量級）。
- 剩下的成本大致平均分在 UnSSA（約 4.8 s）、RegAssign（約 4.0 s，主要是活躍分析逐指令的 frame）、RemoveLocal（約 2.8 s）與其他步驟。再往下要把 frame 換成稀疏表示，屬於演算法重寫，本單不做。
- `Bench` 新增 `cpuMs`（執行緒 CPU 時間），機器負載高時改看這個數字。
- 未驗證：iPhone／Zero 上的時間（W-338）。

### 驗證

- `test` 10/10；Ponytail 已跑：Ship。

## W-343 減輕「第一次開站慢」的方式評估（2026-12-01，只寫文件）

> herdr 工單 W-343（claude-dev-2），分支 `task/W-343`，底稿 `task/W-342` `a51684b6`。只有本節，沒有改程式。**以下數字都來自 Mac `-Xint`（W-339～W-342）與 W-338 在 Simulator 的自有樣本；iPhone 上都還沒量。**

### 估算基準

| 量 | 數字 | 來源 |
| --- | --- | --- |
| xyqxbpq 閉包上界 323 類冷轉換 | 約 14.5 s CPU | W-342，Mac `-Xint` |
| 其中單一 `XBPQ` 主類別 | 約 11～15 s CPU（占閉包約 75%）| W-342 |
| 其他類別 | 每類約 10～20 ms | W-339／W-342 |
| 暖啟動（323 類全命中）| 0.29～0.54 s，不載入 dex2jar | W-339～W-342 |
| 轉換期間堆積 | 128～160 MB 之間（128 MB OOM，160 MB 可跑）| W-340 |
| Zero JVM 啟動 | 514 ms；App footprint 69→79→92 MB | W-338 #4/6，Simulator 自有樣本 |
| Zero 與 Mac `-Xint` 速度比 | **未知** | iPhone 實測前不能換算；Yingxia 舊版 dex2jar 在 Zero 模擬器為 178 類 217 s（R7）|

- XBPQ 這類站在現行設定裡**已有 JS 版（`ios/Spiders/XBPQ.js`）**。解析順序是 JS／PY 優先，JAR 執行環境排在最後（第 10 節），所以「第一次開站慢」只會發生在**沒有 JS／PY 移植的 JAR 站**。這也是第一個、成本為零的減輕方式。

### 逐項評估

**1. 持久快取（W-339 已做）**
- 效果：同一 JAR 第二次起不再轉換，323 類 0.3～0.5 s（Mac），即從「十幾秒級」降到「JVM 啟動＋讀檔」。
- 成本：已完成。剩下宿主的放置位置要定。
- 風險：`Library/Caches` 在磁碟空間不足時會被 iOS 清掉，清掉就要整個重轉。磁碟用量：每個 JAR 按需約 0.9 MB、整包約 2.6 MB（xyqxbpq）。
- 記憶體／電量：暖路徑只配置約 7 MiB，可以忽略。
- 宿主介面：`cacheRoot` 放 `Application Support` 並設 `isExcludedFromBackup`，比照 `RuntimePackStore.swift:56,192`；把該資料夾納入 `StorageMaintenance.swift` 的用量統計與清除；關閉 JAR 功能時整個刪除（第 10 節）。

**2. 按需轉換（W-339 已做）**
- 效果：只轉 JVM 真的載入的類別。xyqxbpq 整包 990 類、閉包上界 323 類，實際首頁更少（R7 為 178 類）。
- 成本：已完成。
- 風險：無新增。
- 宿主介面：無。

**3. 設定載入後先在背景轉（預轉）**
- 效果：大頭是主類別（XBPQ 約占 75%）。若使用者在預轉完成後才點站，第一次開站就和暖啟動一樣。iPhone 上預轉要多久未知；以 Mac 的十幾秒乘上 Zero 的未知倍數，可能是數十秒到分鐘級，所以「設定載入後馬上點站」的情況仍會撞到正在轉的那一類（共用同一把全域鎖，不會重轉）。
- 成本：宿主排程約 0.5 天，dex2class 本身不用改（`store.classBytes(name)` 就是預轉）。
- 風險與限制：
  - **iOS 背景執行**：App 退到背景後，只有 `beginBackgroundTask` 約 30 秒寬限（`WebHTVApp.swift:5586` 已有用法）；`BGProcessingTask` 何時執行由系統決定（常在充電、閒置時），也要另加 `BGTaskSchedulerPermittedIdentifiers`。**建議首版只在 App 前景、閒置時預轉**，退到背景就在兩個類別之間停下。
  - **記憶體**：轉換期間堆積要 128～160 MB，加上 JVM 本身。若同時在播影片，被系統終止（jetsam）的風險最高，所以播放中不預轉。
  - **電量／熱**：單執行緒 CPU 十幾秒（Mac）× Zero 倍數。低電量模式（`ProcessInfo.isLowPowerModeEnabled`）或 `thermalState` ≥ `.serious` 時不預轉。
  - 只預轉「在白名單、而且沒有 JS／PY 版本」的 JAR，一次一個 JAR。
- 宿主介面：一個預轉佇列，每個 JAR SHA 只開一個 `DexClassStore`（W-341 後並行也安全，但會重轉），可在類別之間取消；觸發條件為前景、未播放、非低電量、熱狀態正常；目標類別＝設定檔 `api` 的 spider 類別（例：`csp_XBPQ` → `com.github.catvod.spider.XBPQ`）加上第 4 項的軌跡。

**4. 轉換順序：先轉首頁會用到的**
- 效果：前景開站本來就是 JVM 要哪個才轉哪個，順序已經最佳，前景沒有可改的地方。順序只在**預轉**時有意義：先轉主類別，再轉「上次首頁實際載入的類別」，最後才轉搜尋、詳情、播放會用到的。若預轉只來得及做一部分，首頁仍能先受益。
- 成本：dex2class 加「載入軌跡」約 0.5 小時：`DexJarClassLoader.findClass` 時把類別名依序記到快取資料夾的軌跡檔，宿主記錄每個 spider 方法開始時的位置，這樣就分得出首頁、搜尋、詳情、播放各用到哪些類別。
- 風險：軌跡會因站台的 `ext` 設定而不同；它只是預轉提示，不影響正確性。
- 宿主介面：讀軌跡、標記方法邊界。
- 延伸（之後再評估）：首頁顯示後，在使用者瀏覽時預轉詳情、播放用的類別（預測式），同樣受第 3 項的前景、記憶體、電量條件限制。

**5. 第一次開站顯示「準備中」與進度**
- 效果：不縮短時間，但讓等待可以理解、可以取消。依現有量測，沒有 JS／PY 版本的大型 JAR 第一次開站可能要等數十秒以上（iPhone 未量），沒有提示會像當機。
- 成本：約 0.5 天（UI＋Java→Swift 進度回報）。
- 風險：總共要轉幾類事前不知道。有軌跡（第 4 項）時用軌跡長度當分母；沒有時只顯示「已準備 N 個元件」與經過時間，不顯示百分比。
- 記憶體／電量：無。
- 宿主介面：查詢 `store.conversions()`（已有）或加一個進度回呼；UI 有「取消」（在類別之間停）與「先看其他站」（不擋其他來源）。文字例：「第一次開啟此來源，需要先準備（只需一次）」。

**6. App 更新後沿用快取**
- 效果：快取目錄名＝JAR SHA＋`CONVERTER_VERSION`＋相容層版本。App 更新只要這兩個版本沒變，就完全沿用。
- 成本：只要守規則：`CONVERTER_VERSION` 只在轉換輸出改變時升（W-340／W-341 沒升，W-342 因 bytes 不同升到 `w342.1`）；相容層版本只在相容層對外介面（Spider 基底、android stub 的類別與方法簽章）改變時升，不跟著 App 版本號走。
- 風險：相容層改了卻沒升版時，舊 class 會連結到新相容層，可能在執行時出現 `NoSuchMethodError`。緩解：相容層版本由一份「對外類別與方法簽章清單」算雜湊，加一個測試在清單變動時提醒升版。
- 記憶體／電量：升版後要重轉，可由第 3 項的預轉依軌跡在背景補做。
- 宿主介面：相容層版本常數（W-338 目前傳 `"1"`）。

**7. 其他**
- 7a. **JVM 常駐**：Zero 啟動 514 ms（Simulator）。第一次用到 JAR 站時才啟動，之後留在程序內，直到 App 進背景且收到記憶體警告才關。成本小，屬於 W-338 宿主的設計。
- 7b. **轉換後讓堆積還回記憶體**：轉換完 JVM 不一定歸還 128～160 MB。建議 Zero 用 Serial GC 搭配 `MinHeapFreeRatio`／`MaxHeapFreeRatio`，讓堆積在轉換後縮回。**未驗證**，列入 W-338 真機記憶體量測。
- 7c. **再優化轉換器**：剩下的成本分散在 UnSSA（約 4.8 s）、RegAssign（約 4.0 s）、RemoveLocal（約 2.8 s）與其他步驟。下一步要把每指令一份的 frame 改成稀疏表示，屬於演算法重寫，預估能再省數成但驗證成本高。建議等真機量到「轉換確實是等待的主因」再做。
- 7d. **不建議**：
  - 電腦端預先轉好再發布（C2）：違反使用者 12-01 的選擇與散布界線（第 12 節）。
  - 只轉大方法的一部分、方法延後轉換：會改變類別定義後的行為（反射、存取權限、例外表），風險高。
  - 不同 JAR 之間共用 class：同名類別不代表程式相同。
  - 首版就用 `BGProcessingTask`：系統何時執行不可預期，首版不做。

### 建議組合

1. **維持 JS／PY 優先**（現狀）：有移植的站完全不受影響。
2. **持久快取＋按需轉換**（已做）。宿主把快取放 `Application Support`、排除備份、納入儲存空間管理。
3. **前景閒置時預轉**：設定載入後，對白名單內、沒有 JS／PY 版本的 JAR，先轉 spider 主類別，再依軌跡轉首頁類別。條件為未播放、非低電量模式、熱狀態正常；一次一個；可在類別之間取消；退到背景就停。
4. **載入軌跡**（dex2class 小改，約 0.5 小時）：給預轉排順序，也給進度顯示當分母。
5. **第一次開站顯示準備中與進度**：可取消，不擋其他站。
6. **版本規則**：轉換器版本只在輸出改變時升；相容層版本依對外簽章清單升，並加測試；升版後由預轉補轉。
7. **JVM 常駐**，並在 W-338 真機量測中加入「轉換後堆積是否縮回」。

建議的實作順序：2（宿主放置位置）→ 5 → 4 → 3。等 W-338 的 iPhone 冷啟動分段數字出來，再決定要不要做 7c。

### 未驗證

- 所有時間都是 Mac `-Xint` 或 Simulator；Zero 與 iPhone 的實際倍數、預轉一個大 JAR 在 iPhone 上要多久、轉換期間的 footprint 與發熱，都要 W-338 真機量測。
- 預轉的電量影響沒有量化；以上條件是保守的預設。

## W-338 試驗階段 0 結果（2026-12-01）

- 實作：`task/W-338` `d6e6e488`；詳細紀錄在 `docs/W-338-ios-jar-runtime-stage0.md`。DEX→class 轉換由 W-339／W-340（`task/W-340` `7d6ac2fe`）提供。
- **Simulator 已驗證**（iPhone 17e、iOS 27）：自有樣本 DEX JAR 在手機端轉換後，由 OpenJDK Zero（無 JIT）執行。
  - 首頁、分類、搜尋、詳情、播放網址全部通過，播放能起播。
  - `vmmap` 顯示沒有任何可寫又可執行的記憶體。
  - 開關關閉後，JAR 站從清單消失，JVM 不啟動。
  - `swift test` 1631 個全過。
- 量測（Simulator，Mac CPU，不代表 iPhone）：
  - JVM 啟動 0.5～1.0 s；樣本載入（含轉換）0.15～0.37 s；各方法 0～0.35 s。
  - footprint 增加約 20～35 MB。
- **IPA**：40.72 MB → 55.07 MB（+14.35 MB）；App 包 +42.5 MB，其中 JDK jimage 29.7 MB。
- **未驗證**：iPhone 實機。IPA 已交使用者，用設定頁的「Java 執行環境自我檢查」回報結果。
- 實作時發現與本文第 6 節的差異：
  - 靜態 iOS JVM 的 java.home 固定是 `<bundle>/lib`。
  - Xcode 的 debug dylib 模式要關閉。
  - Java 堆積依 W-340 的量測設為 192 MB。
