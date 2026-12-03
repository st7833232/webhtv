# W-350 最近觀看刪除後又出現：根因與修正

> herdr 工單 W-350（claude-dev-2）。使用者 12-03：「最近觀看如果刪除，有機會會再出現」。分支 `task/W-350`，底稿 `origin/ios-poc` `733288c6`。

## 結論

- **根因**：關閉播放器時，非下載的項目會留在播放器裡（已載入、暫停，`PlaybackSession.closePlayer()`，`WebHTVApp.swift` 約 7280 行起：「Any other item stays loaded and paused」），`record`、`started` 都還在。App 進背景時，`didEnterBackgroundNotification` 會呼叫 `PlaybackSession.persist()`，而且不帶 `onlyWhilePlaying`（約 6990 行）。所以「看完關掉 → 在片庫刪除／清除記錄 → 回桌面」就會把剛刪的項目照原位置寫回 `history.json`，下次清單重新讀取（切 tab、重開 App）就又出現了。
- **修正**：刪除要擋住刪除當下已開啟那次播放的晚到寫入，但重新播放要能正常記錄。
  - `WatchHistoryStore` 記住每個 key 在每個設定來源被刪除（或隱藏）的時間，只放記憶體：這類寫入只會來自同一個程序。
  - `save(_:openedAt:now:)`：若這筆記錄在 `openedAt` 之後被刪過，就不寫。不帶 `openedAt` 的呼叫照舊。
  - `PlaybackSession` 在每次開啟有標題的播放時記下時間（`recordOpenedAt`，在 `open(url:…history:)` 的 `record = history` 旁），`persist()` 存檔時帶上。所有有標題的播放（線上、`PlaybackTarget`、離線下載）都經過這個 `open`。
- 這個做法一次擋住所有晚到的寫入：進背景存檔、5 秒定時存檔、子母畫面持續播放、換集前存檔、片頭片尾設定、播完存檔、停止。不必逐一修改每個呼叫端。

## 寫入觀看紀錄的路徑（逐一檢查）

唯一寫入點：`WatchHistoryStore.save`，只由 `PlaybackSession.persist()` 呼叫（`WebHTVApp.swift` 約 7631 行）。`persist()` 的呼叫端：

| 呼叫端 | 位置（約） | 刪除後會不會寫回（修正前） |
| --- | --- | --- |
| 5 秒定時存檔 `startSampling` | 7660 | 只在播放中寫。子母畫面或背景播放時刪除，下一個 5 秒就寫回 |
| 進背景 `didEnterBackground` | 6990 | **會**：播放器關閉後項目仍載入，進背景就寫回（本次重現的路徑）|
| 關閉播放器 | 10640 | 先 `persist()` 再關，在刪除之前，不會 |
| 上一集／下一集 `stepEpisode` | 6804 | 播放中操作，會寫（之後開新集等於重新播放）|
| 片頭／片尾設定 `setOpening`／`setEnding` | 7503、7578 | 播放中操作 |
| 播完 `finished` | 8253 | 子母畫面播完會寫回 |
| `control("stop")` | 8134 | 停止時寫一次 |

其他項目也查過：
- 觀看紀錄的其他寫法：`migrateSiteIdentities`（只改既有記錄的站台 ID）、`remove`、`clear`。沒有下載、預抓、同步或合併舊資料會新增記錄的路徑；設定重新整理只讀不寫。
- 收藏（使用者要求一併檢查）：`FavoriteStore` 只在使用者操作時寫入（加入、切換、移除、復原）。`refresh` 只更新已存在的收藏，「loading a detail never favourites anything」。沒有背景寫入，所以不會有同樣問題。

## 驗證

- 單元測試（`ios/Tests/WebHTVCoreTests/WatchHistoryRemovalTests.swift`，4 個）：
  - 同一次播放在刪除後存檔不會寫回。
  - 重新開啟（刪除之後才開的播放）會正常寫入。
  - 清除記錄同時擋住自有記錄與舊版共用記錄（`sourceID` 為 nil、只被隱藏的那種）。
  - 在 A 設定刪除不影響 B 設定同一片的播放。
  - 故意拿掉 `save` 裡的檢查，3 個擋寫的測試失敗（已實測）。
- `swift test` 全部：1,643 tests／70 suites 通過。
- Simulator（webhtv-w308，2026-12-03 11:55–12:15）：本機 HTTP 測試站，一個 type 1 站、一部測試片（ffmpeg 產生的 10 分鐘測試畫面 HLS，`artifacts/w350/srv/`），兩個 Debug 建置在同一台模擬器上依序跑同樣步驟。證據在 `artifacts/w350/sim/`。

| 步驟 | 修正前（`733288c6`） | 修正後（`task/W-350`）|
| --- | --- | --- |
| 播放 20 秒後關閉 | 記錄在，0:50（`r3-list.png`）| 記錄在，0:45 |
| 片庫「清除記錄」| 檔案 `[]`，清單空（`r4-cleared.png`）| 檔案 `[]`（`a3-cleared.png`）|
| 回桌面→回 App→切 tab 再回片庫 | **檔案又有這筆、清單重新出現「看到 0:50」**（`r5-back.png`、`r6-reappeared.png`）| 檔案仍 `[]`、清單空（`a4-after-bg.png`）|
| 重開 App | — | 仍空（`a5-relaunched.png`）|
| 再播放一次 | — | 正常出現「看到 0:16」（`a6-replayed.png`）|
| 左滑「Delete」刪除單筆，再回桌面→回來→切 tab | — | 仍空（`a7-swiped.png`、`a9-after-bg.png`）|

- 收尾：模擬器偏好與觀看紀錄已換回測試前的備份（設定來源與 5 筆記錄），模擬器已關機，測試站已停。含成人站名的探索截圖已刪除。

## 已知限制

- 刪除當下若仍在子母畫面或背景播放，這次播放之後的進度都不會再記錄，直到再次開啟該片（含換集）。這是「刪了就不要再出現」的預期行為。
- 刪除時間只放記憶體。重開 App 後沒有舊的播放可以寫入，所以不需要保存。
- Ponytail：已跑，Ship，沒有要修改的項目。
