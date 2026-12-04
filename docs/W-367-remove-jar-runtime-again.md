# W-367 再次移除 Java 執行環境與 JAR 開關

> herdr 工單 W-367（claude-dev-2）。分支 `task/W-367`，底稿 `origin/ios-poc` `971343b3`（0.1.126）。未推送、未發佈。

## 使用者決定（2026-12-04，經 Manager #10412）

JAR 通用化開發取消；現行開關對真實站沒有作用。App 與 CI 回到 0.1.125 的狀態，保留 W-364。

## 做法

- 用 `git restore --source=81aed600` 把 `ios/`、`.github/`、`.gitignore`、`third_party/jvm-ios-lock.json` 整個換回 `81aed600`（W-362 倒回＋W-363，即 0.1.125 的 App 與 CI）。`81aed600` 裡沒有的檔案一併刪除。
- 再用 `ec898642` 的版本放回 W-364 的兩支測試（`MediaSnifferTests.swift`、`AdBlockListTests.swift`）。
- 結果：
  - 刪除 `ios/JarRuntime`（含 W-361 的授權全文）、`ios-jvm-build.yml`、JVM lock、JAR 路徑與開關。
  - release workflow 與 W-346 前的 `2bdcd681` 完全相同，不下載、不檢查 JVM。
  - `Caches/jar-runtime` 回到「清除無效檔案」可清除（W-363 測試）。
  - 設定排序移除 `jarRuntime`；0.1.126 存下、含這個 id 的順序照常載入（W-362 的測試 `anOrderSavedWithTheJarRuntimeSectionStillHolds`）。
- 文件全部保留（W-337、W-338、W-346、W-361、W-362、W-365 等）。本機分支 W-366 與備份 `ios-poc-jar-runtime` 沒動。

## 驗證

- 與 `81aed600` 逐檔比對（`ios .github .gitignore third_party`）：只差 W-364 的兩支測試，兩支都與 `ec898642` 逐位元相同（0 行差異）。
- `ios-sidestore-release.yml` 與 `2bdcd681` 0 行差異：就是建出 0.1.125（無 JVM）的流程。
- `swift test`：1,647 tests／69 suites 全過。
