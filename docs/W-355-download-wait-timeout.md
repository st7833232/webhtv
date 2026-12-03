# W-355 下載測試等待 `.downloading` 偶發逾時：重現紀錄

> herdr 工單 W-355（claude-dev-2），來自 W-354 的附帶觀察。以 W-354 的 `224ab255`（WebView 測試已排隊）為底。結論：**重現不到，沒有修改程式。**

## 原本看到的失敗

| 時間 | 失敗的測試 | 狀態 | 當時機器上還在跑什麼 |
| --- | --- | --- | --- |
| W-351 驗證時 | 8 個下載相關（`FavoriteOwnershipTests` 5 個、`pausingATitleNeverStartsOneOfItsQueuedEpisodes`、`resetDeletesEveryDownloadThroughTheDeletePath`、`offlineLeftoversNeverIncludeADownload`），另外 5 個大小估算測試和 10 個 WebView 測試也失敗，共 43 項 | 等 `.downloading` 逾時 | **同時在建置整個 Simulator App（xcodebuild）** |
| W-354 修正前的全套第 1 次 | `FavoriteOwnershipTests` 3 個 | 卡在 `preparing` 5 秒，約 6.8 秒時失敗 | 沒有額外負載，但這次全套跑了 17 秒，比平常的 7～10 秒慢很多 |

`waitFor`（`ios/Tests/WebHTVCoreTests/Offline/OfflineTestSupport.swift`）每 5 毫秒問一次狀態，5 秒內沒變成 `.downloading` 就算失敗。`preparing` 階段（`OfflineDownloadManager.prepare`）會用測試的假網路讀播放清單、抽樣估算大小、寫計畫檔（`OfflineStorage.writeAtomically`：一般 write＋rename，沒有 fsync）、下載字幕檔。平常這些都在幾毫秒內完成。

## 重現嘗試（全部以 `224ab255` 為底）

| 條件 | 全套次數 | 下載測試失敗 | 其他失敗 |
| --- | --- | --- | --- |
| 10 核心全部用 `yes` 佔滿 | 10 | 0 | 0 |
| 同上，但暫時讓 WebView 測試不排隊（還原成 W-354 之前的行為，跑完已還原）| 10 | 0 | 1 次：4 個 WebView 測試（就是 W-354 修的問題）|
| 同時做 Simulator App 的 clean build（xcodebuild）| 5（只有第 1 次和建置重疊；建置很快就完成了）| 0 | 1 次：`overlappingSniffsCancelUnlessTheyWaitTheirTurn`，見下方「另一個發現」|
| W-354 驗證時（閒置 3 次＋滿載 3 次＋最後 1 次）| 7 | 0 | 0 |

合計 32 次全套，下載測試 0 次失敗。

## 判斷

- **重現不到，所以沒有修改程式**（依工單「不要盲改」）。
- 兩次失敗都發生在機器很忙的時候（同時在建置 App，或全套跑得異常慢），而且同一時間很多不相關的測試也一起逾時。所以比較像是整台機器被拖慢，而不是下載流程本身有競態。
- 未證實的可能原因：測試裡有幾個會「卡住執行緒」的呼叫，例如 `IkanbotSpiderTests.onlyTheOfficialPackCarriesIkanbot`（同步測試，用 `waitUntilExit()` 等整個 Python 腳本跑完），以及 spider 的 `HTTPHost` 用 semaphore 同步等回應。Swift 共用執行緒只有 10 條，同時被幾個佔住時，下載的 actor 會排不到，`preparing` 就超過 5 秒。CPU 滿載重現不出來，所以這只是候選原因，沒有證據。
- 之後再看到同樣失敗，先記下當時機器上還在跑什麼，以及全套跑了多久，再決定要不要往這個方向查。

## 另一個發現（不在本單範圍，已回報 Manager）

和 xcodebuild 一起跑的第 3 次，`MediaSnifferTests.overlappingSniffsCancelUnlessTheyWaitTheirTurn` 失敗：先開始的偵測照理要被後開始的取消（應該回 nil），結果它找到了自己的串流。

原因從程式碼可以直接看出（`MediaSniffer.sniffResult`）：
- 先檢查「有沒有進行中的偵測」，有就取消。
- 接著 `await contentRules()`。
- await 之後才把自己登記為進行中的偵測（`self.collector = collector`）。

兩個偵測如果都在對方的 await 期間進來，彼此都看不到，就會兩個都跑，沒有誰被取消。這是產品程式的競態：App 裡兩次播放幾乎同時開始時，「最新的優先」可能失效，而且會同時開兩個 WebView。依工單規定，產品競態先回報 Manager，本單沒有修改。

## 其他

- 刪除了自己不再需要的 W-350 修正前建置快取（`~/.cache/w350/dd-before`，2.5 GB）。磁碟原本 99% 滿、只剩 7.8 GB，刪後剩 10 GB。磁碟快滿本身也可能拖慢寫檔。
