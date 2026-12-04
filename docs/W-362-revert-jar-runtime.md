# W-362 倒回今天的 JAR 執行環境

> **已反轉（W-365，2026-12-04）**：使用者決定公開版加回 Java 執行環境，授權風險自行承擔。本單的倒回由 W-365 反轉，JVM 從 0.1.126 起回到公開版。見 `docs/W-365-restore-jar-runtime.md`。

> herdr 工單 W-362（claude-dev-2）。使用者 2026-12-03 指示倒回今天做的 JAR 執行環境（授權問題見 W-360、W-361）。分支 `task/W-362`，底稿 `origin/ios-poc` `3708fcda`。不推送、不發佈。

## 倒回清單

依序 `git revert -m 1`（新到舊），合成一個 commit：

| 合併 | 內容 | 倒回後 |
| --- | --- | --- |
| `733288c6` | W-346：CI 建置 JVM、發佈時必須內含 JVM | 刪除 `.github/workflows/ios-jvm-build.yml`、`third_party/jvm-ios-lock.json`。`ios-sidestore-release.yml` 與 W-346 前的 `2bdcd681` 完全相同（0 行差異），不下載、不檢查 JVM，也沒有 `dry_run` 輸入 |
| `8c7fb53c` | W-338：內嵌 JVM、JAR 試驗階段 0 | 刪除 `ios/JarRuntime/`（建置腳本、OpenJDK 修補、原生橋接、host、樣本）、`JarSpiderRuntime.swift`、`JarBoot.swift`、`JarRuntime.xcconfig`、`W338JarRuntimeTests.swift`。Xcode 專案移除 JarBoot、xcconfig 與複製 jarhost／java.home 的步驟。`CSPSourceResolver.swift` 與 `.gitignore` 回到 W-338 前（0 行差異）。`WebHTVApp.swift` 移除 `JarBoot.install()` 與 JAR 開關 |
| `190ce5c0` | W-337／W-339～W-343：設計與 DEX 轉換器 | 刪除 `ios/JarRuntime/dex2class/`（Gradle 專案、轉換器、測試） |

共刪除約 8,100 行，80 個檔案。

衝突與處理：
- `WebHTVApp.swift`：設定頁已被 W-352 改成依順序排列的區塊。保留目前版本，只拿掉 `jarRuntime` 區塊、標題與可用條件。
- `project.pbxproj`：W-345 已移除 Openhongguo SDK。兩邊衝突的行都不保留：JarBoot 要刪；Openhongguo 不能被帶回來。
- `docs/W-337`：倒回會刪，但後來的 docs 合併 `80a8c691` 改過它。照工單保留。

## 設定排序（W-352）

- `SettingsSection` 移除 `jarRuntime`。0.1.123、0.1.124 存下的順序若含 `jarRuntime`，`merge` 會照「不認得的 id」略過，其他區塊的順序不變。
- 新增測試 `anOrderSavedWithTheJarRuntimeSectionStillHolds`，並更新預設順序的測試。
- 程式註解寫明 `jarRuntime` 這個 id 不再使用，以免之後重複使用。

## 保留清單

- W-359（IOS-POC-55 電腦端 JAR 對應工具，`scripts/` 與 `docs/IOS-POC-55-…`）：沒有用到 JVM，不動。
- W-347～W-357 所有功能：設定排序、最近觀看刪除不再出現、追更清單與初始化說明、WebView 測試排隊、偵測競態修正等。`git diff` 只動上表的檔案與設定排序。
- 設計與紀錄文件保留，開頭加上「已倒回」說明：`docs/W-337-ios-catvod-jar-runtime.md`、`docs/W-338-ios-jar-runtime-stage0.md`、`docs/W-346-ios-jvm-ci.md`（`80a8c691` 的內容也在其中）。
- 本機分支都沒合併、沒刪除：`task/W-358`、W-360、W-361。JVM prerelease `jvm-ios-zero-c1ed06aa-webhtv.1` 與已發佈的 0.1.120～0.1.124 沒有動，處置依 W-361 的選項由使用者決定。

## 對已安裝 App 的影響

- 曾打開 JAR 開關的使用者，留下一個沒人讀的偏好設定 key，以及快取裡的 `jar-runtime/` 資料夾。都不影響功能；「初始化 WebHTV」會一併清除。
- JAR 開關原本只在內含 JVM 的版本顯示、預設關閉，所以一般使用者看不到差別。

## 如何恢復

- 倒回前的完整狀態在本機分支 `ios-poc-jar-runtime`（`3708fcda`）。推遠端備份被權限擋下，未推。
- 要恢復，對本單的 commit 做 `git revert`，會把三個合併帶回來。
- 之後設定排序要再加 JAR 區塊時，用新的 id，不要重用 `jarRuntime`。

## 驗證

- `swift test`：1,646 tests／69 suites 全過。比倒回前少 W-338 的測試 suite，多了上面那個設定排序的新測試。
- 發佈流程本機模擬（不需 JVM）：本機沒有 `third_party/jvm-ios`，原樣執行 `ios-sidestore-release.yml` 的「Build unsigned device app」，建置成功。
  - App 裡沒有 `jarhost/`，也沒有 java.home（`lib/lib/modules`）。
  - 主程式沒有 `_webhtv_jvm_start` 符號（`nm` 0 筆）。
  - 建置記錄沒有 W-338／jvm 字樣。
  - 倒回後的 workflow 沒有 `dry_run` 輸入（那是 W-346 加的），所以改用本機模擬；workflow 內容和實際發過 0.1.119 的版本完全相同。
- Debug Simulator 建置成功（webhtv-w308，2026-12-03 17:29～17:34），App 裡沒有 `jarhost`／`lib`。證據在 `artifacts/w362/sim/`：
  - 設定頁「YouTube 直接播放」下一個區塊就是「日文翻譯」，中間沒有 JAR 開關（`01-settings-youtube-then-translation.png`）。
  - 「調整順序」清單沒有「原版 JAR 爬蟲（試驗）」（`02-section-order-no-jar.png`）。
  - 兩頁的畫面文字都沒有 JAR／Java 字樣。
- 收尾：模擬器已關機；本機 dex2class 建置暫存已刪除。
