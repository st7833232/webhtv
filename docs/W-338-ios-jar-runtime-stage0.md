# W-338 iOS 執行原版 CatVod JAR：試驗階段 0

> **已倒回（W-362，2026-12-03）**：使用者決定倒回今天的 JAR 執行環境（授權問題見 W-360、W-361）。本文件描述的程式、CI 與產物都已從 ios-poc 移除，文件保留作紀錄。倒回前的完整狀態在本機分支 `ios-poc-jar-runtime`（`3708fcda`），恢復方式見 `docs/W-362-revert-jar-runtime.md`。

> herdr 工單 W-338。設計與使用者決定見 `docs/W-337-ios-catvod-jar-runtime.md`（`task/W-337`，§12）。

## Recovery anchor

- 目標：App 內嵌 OpenJDK Zero（純直譯、無 JIT），用自有樣本 DEX JAR 在 Simulator 跑通首頁／分類／搜尋／詳情／播放網址；量測啟動、記憶體與 IPA 增量；開關預設關、JS／PY 路徑不變；做 device build 和 IPA。
- 使用者核准：2026-12-01 約 16:10，原話「1-1、2-3，我要照方案一原文在手機上轉換 第一次開站要等好幾分鐘 要重構相關函式提高效率」（Manager #9642）。1-1＝核准階段 0；2-3＝手機端轉換（C1）。白名單暫留（Manager 決定）。
- 分支 `task/W-338`，底稿 `origin/ios-poc` `9e82d1ca`，task guard `W-338`（standard）。
- DEX→class 轉換器由 W-339／W-340（claude-dev-2，`task/W-340` `7d6ac2fe`）提供，不在本分支。本分支只用反射呼叫它，打包時以 `DEX2CLASS_LIBS` 指向它的 `build/runtime/`。
- 證據：`.herdr-synapse/webhtv-dev/artifacts/w338/`。
- 修訂 1（Reviewer F-1／F-2）：根目錄 `.gitignore` 的 `build/` 原本把 `ios/JarRuntime/build/` 整個擋掉，建置腳本與 OpenJDK patch 沒有進 `d6e6e488`。已加例外並補提交。另在第 4 節列出階段 1 必做事項。
- 唯一下一步：Reviewer 審查 → 使用者以 SideStore 安裝 `artifacts/w338/WebHTV-0.1.117-1338-W338-jar-stage0.ipa`，在設定頁按「Java 執行環境自我檢查」回報（第 6 節）。

## 1. 做了什麼

```
設定檔 csp_X ＋ jar → CSPSourceResolver（排在 JS／PY 移植與類別對應之後，開關要開）
  → JarSpiderSupport.fetchJar：同源 HTTPS、16 MiB 上限、算這次 bytes 的 SHA-256、比白名單、存成 <sha>.jar（唯讀）
  → JarSpiderRuntime（SpiderRuntime，每個方法＝一個 JSON 請求）
  → App：JarBoot／JVMWorker（16 MB 堆疊的專用執行緒，第一次用才啟動 JVM）
  → libwebhtvjvm.a：jarhost.c（JNI）→ OpenJDK Zero
  → webhtv.jarhost.Host：每支 JAR 一個 class loader；含 classes.dex 時交給 W-339 DexClassStore／DexJarClassLoader
  → 原版 Spider（okhttp3 同名薄殼 → Native.http → JarSpiderSupport.http → HTTPHost／URLSession）
```

| 路徑 | 內容 |
| --- | --- |
| `ios/JarRuntime/build/build-zero.sh`、`build-libffi.sh` | 依 pin（openjdk/mobile `c1ed06aaef34c8dccf71e236d1ffa20918a77cfb`、libffi 3.4.8、Temurin 26.0.2.1+1 boot JDK，都驗 sha256）交叉編譯 Zero 靜態庫，裝置／模擬器各一組，最低 iOS 16.0 |
| `ios/JarRuntime/build/patches/openjdk-ios-zero.patch` | 取自影匣 Yingxia（GPL-3.0），原樣使用並註明出處：code cache 不給執行權限、拿掉 W^X 切換、不建立子行程 |
| `ios/JarRuntime/build/build-host-tools.sh` | 同版本的 jlink／jmod（Mac）；Xcode 26 起沒附 Metal，用 `METAL=/usr/bin/true` 跳過、只編 jlink 需要的部分 |
| `ios/JarRuntime/build/package-runtime.sh` | 產生 `third_party/jvm-ios/<platform>/`（靜態庫、JDK jimage、host.jar、轉換器 jar、授權聲明）與 `jvm.xcconfig`；不進 git |
| `ios/JarRuntime/native/jarhost.{c,h}` | JNI 橋：建立 JVM、`RegisterNatives` 註冊 HTTP 回呼、UTF-8 正確轉換 |
| `ios/JarRuntime/host/src/` | `com.github.catvod.crawler.Spider`／`SpiderDebug`、`android.content.Context`／`SharedPreferences`、`android.text.TextUtils`、`android.util.Base64`、`okhttp3` 薄殼（OkHttpClient、Request、Response、ResponseBody、Headers、HttpUrl、MediaType、RequestBody、Call）、AOSP `org.json`（Apache-2.0，只移除 Android 註記）、`webhtv.jarhost.Host`／`Http`／`AppContext`／`Prefs`／`Native` |
| `ios/JarRuntime/host/selfcheck/HostSelfCheck.java` | 不靠 JNI 的自我檢查（Base64 換行、標頭、HttpUrl、原始網址） |
| `ios/JarRuntime/sample/` | 自有樣本 `W338Sample`（OkHttp＋org.json 寫法）、`build-sample.sh`（javac→d8→只含 `classes.dex` 的 JAR，可重現，sha256 `d04061c6…ee12`）、`serve-sample.sh`（本機 HTTPS 假站＋測試 CA）、假站 JSON |
| `ios/JarRuntime/THIRD_PARTY_NOTICES.md` | OpenJDK、patch、libffi、org.json、dex2jar、ASM 的版本與授權；打包進 App 的 `jarhost/` |
| `ios/Sources/WebHTVCore/Spider/JarSpiderRuntime.swift` | `JarSpiderSupport`（開關 `webhtv.jarRuntime.enabled` 預設關、白名單、fetchJar、HTTP 橋、站點清單判斷）、`JarSpiderRuntime` |
| `ios/Sources/WebHTVCore/Spider/CSPSourceResolver.swift` | `canResolve`／`session` 最後才走 JAR 路線 |
| `ios/WebHTVApp/Sources/JarBoot.swift` | `#if WEBHTV_JVM`：JVM 工作執行緒、啟動、量測輸出 `[jar] …`、`selfCheck()`（用內附樣本 JAR 跑 JVM 啟動→手機端 DEX 轉換→載入→呼叫，不需網路）；沒有 JVM 的 build 是空殼 |
| `ios/WebHTVApp/JarRuntime.xcconfig`、`project.pbxproj` | `#include?` 可選載入 `jvm.xcconfig`；新增「Install JVM」複製階段（沒打包就略過） |
| `ios/WebHTVApp/Sources/WebHTVApp.swift` | 啟動時 `JarBoot.install()`；設定頁「執行原版 JAR 爬蟲（試驗）」開關與「Java 執行環境自我檢查」按鈕（只在含 JVM 的 build 顯示） |
| `ios/Tests/WebHTVCoreTests/W338JarRuntimeTests.swift` | 5 個測試：開關關或沒 JVM 不列出、匯入檔不列出、白名單判定為否後不列出、請求格式、Java 例外變成錯誤 |
| `.gitignore` | `third_party/jvm-ios/` |

## 2. 踩到的坑（都已處理）

1. **java.home 不能指定**：靜態連結的 iOS JVM 把 java.home 固定成 `<bundle>/lib`（`os_bsd.cpp` 的 `__IOS__` 分支），`-Djava.home` 沒用，JDK 檔案放錯位置會出現「Failed setting boot class path」。所以 jimage 放在 `<bundle>/lib/lib/modules`。
2. **Xcode debug dylib 模式會崩潰**：Debug build 預設把程式放進 `WebHTVApp.debug.dylib`，JVM 執行到第一個原生方法（`ClassLoader.<clinit>`）就當掉（`os_bsd_zero.cpp:91 ShouldNotCall`）。`jvm.xcconfig` 設 `ENABLE_DEBUG_DYLIB = NO`。Yingxia 的狀態文件也有同樣的警告。
3. **只有爬蟲站的設定檔會被拒絕**：這是既有行為（`ConfigLoader.validate`）。測試設定另加一個空的一般採集站即可，不改程式；使用者的真實設定一定有一般採集站，不受影響。
4. **Simulator 直接改偏好設定檔無效**：系統偏好快取會蓋過去，所以開關一律在設定頁操作（axe）。
5. **編譯 JVM 只能用 arm64**：模擬器版排除 x86_64（`EXCLUDED_ARCHS[sdk=iphonesimulator*]`，也寫在 `jvm.xcconfig` 裡）。

## 3. 驗證（已驗證）

Simulator：iPhone 17e、iOS 27.0，Debug build，本機 HTTPS 假站，2026-12-01 16:56～17:29。截圖與 log 都在 `artifacts/w338/`。

| 項目 | 結果 | 證據 |
| --- | --- | --- |
| 首頁（分類＋片單） | 通過：電影／劇集兩個分類、2 部 | `sim-1-home.png` |
| 分類（含第 2 頁） | 通過：劇集 3 部 | `sim-2-category.png` |
| 詳情 | 通過：簡介、線路「測試線路」1 集 | `sim-3-detail.png` |
| 播放網址 | 通過：回傳的公開測試 HLS 起播（00:04／10:00） | `sim-4-play.png` |
| 搜尋 | 通過：「劇集」2 部；Ponytail 修正後重測「電影」也通過 | `sim-5-search.png`、`sim-8-after-review-search.png` |
| DEX 路徑 | 樣本是只含 `classes.dex` 的 JAR，經 W-339 轉換後由 Zero 執行 | `sim-console-first-run.log` |
| 無 JIT | 跑完全部方法後，用 `vmmap` 看執行中的 App：0 個可寫又可執行的區塊，也沒有映像檔以外的可執行區塊；靜態庫不參照 `pthread_jit_write_protect_np`；`MAP_JIT` 只在 exec 為真時使用，patch 後 code cache 不帶 exec | `no-jit-check.txt` |
| 開關關閉 | 在設定頁關掉並重開 App：站台清單只剩一般採集站，JVM 完全沒啟動（log 沒有 `[jar]`） | `sim-6-switch-off.png`、`sim-7-off-picker.png`、`sim-console-switch-off.log` |
| 沒有 JVM 的 build | 移走 `third_party/jvm-ios` 後 Release 裝置版照常編過，App 包裡沒有 `lib/`、`jarhost/` | `ipa-size.txt` |
| 單元測試 | `swift test`：1631 個全部通過（含新增 5 個） | — |
| Java 自我檢查 | `HostSelfCheck OK` | `build-sample.sh` 輸出 |
| 自我檢查按鈕 | 新安裝後按下：「通過｜JVM 啟動＋轉換＋載入 1178 ms，呼叫 0 ms｜記憶體 94 → 114 MB｜其中 JVM 啟動 802 ms」 | `sim-9-selfcheck.png` |
| 裝置版編譯 | Release iphoneos，用正式發布流程同樣的未簽章參數，BUILD SUCCEEDED | `artifacts/w338/WebHTV-0.1.117-1338-W338-jar-stage0.ipa`（55,078,614 bytes，sha256 `3c4096a8…a679`） |

### 量測（Simulator，Mac CPU，不代表 iPhone）

| 指標 | 第一次 | 再次啟動（轉換快取命中） |
| --- | --- | --- |
| JVM 啟動 | 514 ms（另一次 1007 ms，當時主機負載高） | 763 ms |
| 載入 JAR（含 DEX 轉換） | 240 ms（樣本只有 1 個類別） | 154 ms |
| 首頁／分類／詳情／搜尋／播放 | 21／11～295／351／10～174／2 ms | 31 ms（首頁） |
| footprint（JVM 啟動前→後→跑完） | 69→79→約 105 MB（播放後 130 MB，含播放器） | 75→82→89 MB |

### IPA（Release iphoneos，未簽章）

| | IPA | App 包 | 執行檔 |
| --- | ---: | ---: | ---: |
| 不含 JVM | 40.72 MB | 112.5 MB | 59.5 MB |
| 含 JVM | 55.07 MB | 155.0 MB | 72.0 MB |
| 增加 | **+14.35 MB** | +42.5 MB | +12.5 MB |

（量測時的版本還沒有自我檢查用的樣本 JAR。最終 IPA 是 55,078,614 bytes，多了 4.8 KB 的樣本。）

App 包增加的部分：JDK jimage 29.7 MB、執行檔 +12.5 MB、host＋轉換器 jar 1 MB。

## 4. 未驗證

- **iPhone 實機一項都沒測**：無 JIT 下實際跑起來會不會被系統終止、冷熱啟動時間、記憶體、播放。要等使用者用 SideStore 安裝 IPA 回報。Simulator 跑在 Mac CPU 上，數字不能當實機數字。
- 真實第三方 JAR（XBPQ）是階段 1 的範圍。W-339／W-340 在 Mac 上量過：冷轉換約 30.7 s、轉換時需要堆積 ≥160 MB。本版 JVM 堆積上限設 192 MB。
- `proxy()` 沒有橋接（樣本用不到；`shortcut:` 已註記，階段 1 補）。
- 所有 JAR 站共用一條 JVM 工作執行緒（`shortcut:` 已註記），多站同時搜尋會排隊。

### 階段 1 必做（Reviewer W-338 F-2；跑第三方 JAR 之前）

1. **每次呼叫的期限**：`JVMWorker.run` 現在沒有逾時。一支卡住的爬蟲會佔住工作執行緒，之後所有 JAR 呼叫都得等。要加期限，逾時就讓該次呼叫失敗，並丟棄那支 JAR 的 class loader（`JarBoot.swift` 的 `shortcut:`）。
2. **明確擋下危險 API**（W-337 §7.1 ④）：`Runtime.exec`／`ProcessBuilder`、`System.load`／`loadLibrary`、動態 class loader、反射存取宿主類別，都要由宿主依名稱拒絕（`Host.java` 的 `shortcut:`）。

   現況靠建置特性擋住，但沒有逐項測試：
   - 建立子行程：patch 讓 `ProcessImpl` 直接丟例外。
   - Android 的 `DexClassLoader`：這裡沒有這個類別。
   - `System.load`：靜態 JVM 找不到外部函式庫，呼叫原生方法時會失敗。
3. **轉換器換成 W-342 版**（`CONVERTER_VERSION` w342.1）：這次的 IPA 打包的是 W-340 版。

## 5. Ponytail 審查

已執行。共 2 項，都已修：

1. 薄殼原本用 `java.net.URI` 嚴格解析網址，含空白的網址會失敗。改為把原始網址交給 URLSession，並讓 `HttpUrl.parse` 能容忍空白。
2. Java 宿主端沒有自動測試。新增 `HostSelfCheck`，由 `build-sample.sh` 執行。

修正後重新打包，在 Simulator 重測首頁與搜尋，並重做 IPA。

寫第 6 節時發現真機原本測不到 JVM（白名單只有樣本，而樣本要連本機假站）。所以加了不需網路的自我檢查按鈕；在 Simulator 上新安裝後測試通過。

W-339 Reviewer 給本單的三點（#9660）也已處理：

- JAR 依 SHA 存成唯讀檔，已存在時重算雜湊。
- 授權聲明已隨 App 打包。
- 白名單由 Swift 端在下載後、交給 JVM 前檢查。

## 6. 給使用者的真機驗收（SideStore）

1. 安裝 `WebHTV-0.1.117-1338-W338-jar-stage0.ipa`。build 號 1338 只供測試，不是正式版。
2. 設定 → 「Java 執行環境自我檢查」：按一次，回報整行文字。看到「通過」，代表無 JIT 的 JVM 在 iPhone 上能啟動、在手機上完成 DEX 轉換並執行原版 JAR；同時回報裡面的時間和記憶體數字。如果 App 閃退，也要回報。
3. 可再按第二次，看看熱啟動的數字（JVM 已經在執行）。
4. 「執行原版 JAR 爬蟲（試驗）」開關這一版不用開：白名單只有自有樣本，你設定裡的 JAR 站打開時會顯示「不在白名單」，這是預期行為。

## 7. 回滾

- 使用者端：關掉開關即回到原狀（已驗證）。
- 建置端：不跑 `package-runtime.sh`（或刪除 `third_party/jvm-ios/`），App 就和以前一樣編譯，JarBoot 是空殼（已驗證）。
- 程式：revert 本 commit。
