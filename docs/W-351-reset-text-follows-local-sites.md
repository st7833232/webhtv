# W-351 「初始化 WebHTV」說明補上追更清單與本機加入的站

> herdr 工單 W-351（claude-dev-2），來自 W-348 審查的非阻擋項。分支 `task/W-351`，底稿 `origin/ios-poc` `fbe09ab7`。只改文字，不改初始化行為。

## 先查 reset() 實際刪除的內容

`StorageMaintenanceView.reset()`（`ios/WebHTVApp/Sources/WebHTVApp.swift`）依序：刪除所有離線下載、網頁資料與 cookie、URL 快取、線上字幕金鑰（Keychain），接著 `StorageMaintenance.clearAll(.standard())`，然後移除 UserDefaults，最後 `exit(0)`。

`clearAll`（`ios/Sources/WebHTVCore/StorageMaintenance.swift`）會把 Application Support、Caches、tmp、Documents 四個資料夾裡的每一項（包含隱藏檔）全部刪掉。

| 項目 | 存放位置 | 初始化會不會刪 |
| --- | --- | --- |
| 追更清單 | Application Support `Follows/follows.json`（`FollowStore.defaultDirectory`）| 會 |
| 本機加入的站 | Application Support `local-sites.json`（`ConfigView.localSitesURL`）| 會 |

兩項確實都會刪，但原本的說明與確認框都沒寫。

## 修改

- 說明（footer）與確認框訊息，在「收藏」之後加上「追更清單、本機加入的站」。順序與用詞比照同頁「清除無效檔案」說明裡的「收藏、追更、本機加入的站」。
- 第二次確認（「此動作無法復原」）不需要改。

## 驗證

- `swift test`：1,643 tests／70 suites 全過。第一次跑時同時在建置 Simulator App，機器忙碌，下載測試的 10 秒等待逾時失敗；機器閒下來後重跑全過。只改字串，與這些測試無關。
- Simulator（webhtv-w308，2026-12-03 13:52–13:54，`task/W-351` Debug 建置）：設定 › 儲存空間。
  - 說明文字列出「追更清單、本機加入的站」（`artifacts/w351/sim/01-storage-footer.png`）。
  - 按「初始化 WebHTV」後的確認框也列出這兩項（`02-reset-dialog.png`）。點框外關閉，沒有按「繼續」，沒有真的初始化。
- 收尾：模擬器已關機。

## Ponytail

已跑，Ship，沒有要修改的項目。核對了 `reset()` → `clearAll` 會清空整個 Application Support；repo 裡沒有其他地方重複這段文字，也沒有測試檢查這兩段字串。
