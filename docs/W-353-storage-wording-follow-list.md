# W-353 儲存空間頁用詞統一：「追更」改為「追更清單」

> herdr 工單 W-353（claude-dev-2），來自 W-351 審查的小項。分支 `task/W-353`，底稿 `origin/ios-poc` `17c73fab`。只改文字。

## 修改

- `StorageMaintenanceView`「清除無效檔案」說明：「收藏、追更、本機加入的站」改為「收藏、追更清單、本機加入的站」，和同頁「初始化 WebHTV」的說明及確認框（W-351）用詞一致。
- 儲存空間頁其他地方沒有「追更」。SettingsView 由 W-352 在改，本單沒有動。

## 驗證

- `swift test`：1,643 個測試中 1,642 個通過。唯一失敗的是 `GlobalParseTests.severalWebServicesShareOnePageAndTheFirstStreamWins`：它用 WebView 載入 iframe 等串流網址，看時機，這次沒在時限內抓到。和這個字串修改無關。只重跑 `GlobalParseTests` 時 14／14 全過。
- 只改一段說明字串，沒有重跑 Simulator 截圖（驗收條件沒有要求）。

## Ponytail

已跑，Ship。只改一個字串，沒有測試檢查這段文字。
