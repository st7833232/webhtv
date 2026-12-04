# W-363 清除無效檔案：JAR 執行環境留下的檔案

> **已調整（W-365，2026-12-04）**：JVM 從 0.1.126 起回到公開版，`Caches/jar-runtime` 又是使用中的 JAR 快取，改列入 `cachesKeep`，「清除無效檔案」不再列它。JVM 在 tmp 留下的過期檔照舊清除。測試改名為 `theJarRuntimesCacheStaysAndItsStaleTempFilesGo`。

> herdr 工單 W-363（claude-dev），來自 W-362 審查的 nit。分支 `task/W-363`，以 `task/W-362` 的 `1fbeb05f` 為底，未推送。

## 結論：目前的規則已經會清，不必改產品程式

0.1.120～0.1.124 打開「執行原版 JAR 爬蟲（試驗）」的手機，寫過的位置查程式確認如下：

| 位置 | 寫入的程式 | 內容 |
| --- | --- | --- |
| `Caches/jar-runtime/jars/<sha>.jar` | `CSPSourceResolver`（158–164 行）、`JarBoot`（34–39 行） | 下載的 JAR |
| `Caches/jar-runtime/data/classes/…` | `Host.java` 109 行（`DexClassStore`） | DEX 轉成的 class 快取 |
| `Caches/jar-runtime/data/files`、`data/cache`、`data/prefs-*.json` | `AppContext.java` 18–34 行 | 爬蟲自己的檔案與 SharedPreferences |
| App 的 tmp（`NSTemporaryDirectory()`） | `JarBoot.swift` 130 行 → `jarhost.c` 的 `-Djava.io.tmpdir` | JVM 的暫存檔，例如 `hsperfdata_*` |

以上程式取自撤除前的 `3708fcda`，`ios-poc-jar-runtime` 分支是同一份。Application Support 和 Documents 都沒有寫過。

`StorageMaintenance.invalidItems` 在 `1fbeb05f` 的規則：
- **Caches**：不在保留清單上的項目一律列出，原因是「舊版本留下的檔案」（`.unknown`）。`jar-runtime` 不在保留清單上，所以整個資料夾會被列出並刪除。
- **tmp**：超過 10 分鐘的項目列為「過期的暫存檔」。JVM 的暫存檔是上一次執行留下的，會被列出。
- **Application Support**：不認得的照樣保留（W-348），不受影響。

所以 W-362 審查擔心的殘檔，現行規則已經會清。這張單只補測試把這個行為固定下來，產品程式不改。

不另外把 `jar-runtime` 列進 `cachesLeftovers` 的原因：那個清單的原因標的是「過期的暫存檔」。對 JAR 留下的資料夾來說，「舊版本留下的檔案」反而更準確，而這正是現在的行為。

## 測試（`ios/Tests/WebHTVCoreTests/StorageMaintenanceTests.swift`）

新增 `theJarRuntimesLeftoversGoAndUnknownStoresStay`：
1. 在 Caches 建立 `jar-runtime`，底下放 jars、classes、files、cache、prefs。
2. 在 tmp 建立一小時前的 `hsperfdata_mobile/123`。
3. 在 Application Support 建立不認得的 `SomeFutureStore/data.json`。
4. 檢查三件事：
   - 清除清單剛好是 `jar-runtime` 和 `hsperfdata_mobile` 兩項，`jar-runtime` 的原因是 `.unknown`；
   - 刪除後這兩項都不在了；
   - `SomeFutureStore` 仍在。

以後如果有人把 Caches 的規則改成「不認得的一律保留」，這個測試會失敗，提醒要把 `jar-runtime` 明列進去。

## 驗證

- `StorageMaintenanceTests`：6 個測試全部通過。
- 全部 `swift test`：第一次 1646 個測試中有 1 個失敗，失敗的是 `MediaSnifferTests.theNewestSniffWinsWhileTheAdRulesCompile` 的 `queued.value == nil`（W-356 的測試，和本單的檔案無關）。
  - 這個測試單獨連跑 10 次都通過；
  - 全套再跑一次，1647 個測試、69 個 suite 全部通過（`~/.cache/w363-swifttest2.txt`）。
  - 判斷是全套負載下的偶發失敗，已在看板回報。
- 未驗證：實機上曾開過 JAR 開關的手機（依規定不裝實機）。
