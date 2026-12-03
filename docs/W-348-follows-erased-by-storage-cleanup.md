# W-348 更新到 0.1.119 後追蹤（追更）消失

## 結論

- **根因**：設定 → 儲存空間 →「清除無效檔案」的 Application Support 保留清單 `StorageMaintenance.supportKeep`（`ios/Sources/WebHTVCore/StorageMaintenance.swift`）有 `WatchHistory`、`Favorites`，卻沒有 W-313 新增的 `Follows` 資料夾（也沒有 W-277 的 `local-sites.json`）。舊邏輯是「不在保留清單的一律列為『舊版本留下的檔案』」，所以掃描會列出 `Follows`，按刪除就 `removeItem` 永久刪掉。
- **為什麼是 0.1.119 才發生**：追蹤程式在 0.1.117→0.1.119 之間沒有改動，覆蓋安裝也不會刪檔。0.1.119（W-345）拿掉 Openhongguo SDK 後，它留下的 `Application Support/openhongguo` 變成無主檔，掃描第一次有東西可清；使用者更新後按了清除（Manager #9903 已向使用者確認），`Follows` 跟著被刪。
- **受影響範圍**：只有追蹤（`Follows/follows.json`）與本機加入的站（`local-sites.json`，W-277）。觀看紀錄、收藏、已存來源、離線下載、站點健康、爬蟲包、直播狀態都在保留清單內，不受影響（與使用者回報「紀錄與收藏都在」一致）。
- **資料是否仍在磁碟**：不在。`StorageMaintenance.remove` 用 `FileManager.removeItem` 直接刪除，App 沒有備份或垃圾桶，已刪的追蹤無法救回，只能重新追更。修正後不會再發生。

## 重現（Simulator，2026-12-03）

環境：新建 iPhone 17 Simulator `42BBF170-…`（iOS 27），測試設定 `https://127.0.0.1:18448/w233-test.json`（artifacts/w243/work/srv），兩版都是 Debug 建置：0.1.118 = `3f3162c7`、0.1.119 = `2bdcd681`。

| 步驟 | 結果 | 截圖（artifacts/w348/shots/） |
| --- | --- | --- |
| 1. 裝 0.1.118，紅果 • 短劇「初見玫瑰」按追更與收藏 | `Follows/follows.json` 有 1 筆 | 01-118-followed-hongguo.png |
| 2. 片庫 | 追更列出「初見玫瑰」 | 02-118-library-follow.png |
| 3. 覆蓋安裝 2bdcd681 建置，開片庫 | 追更仍在（覆蓋安裝不會刪） | 03-119-after-upgrade-library.png |
| 4. 設定 → 儲存空間 → 掃描無效檔案 | 列出 `Follows`、`openhongguo`（舊版本留下的檔案）、`python-selfcheck-cache`，「刪除這 3 項」 | 04-119-scan-lists-follows.png |
| 5. 刪除後重開，片庫 | `Application Support` 剩 Favorites、OfflineMedia、saved-sources.json、site-health.json、設定快取；`Follows` 消失，追更不見，收藏還在 | 05-119-after-cleanup-follow-gone.png |

一般站只做了紅果一筆：測試設定裡的一般站「可可影視」當時首頁回傳空清單，建不了第二筆。刪除對象是整個 `Follows` 資料夾，與站台無關，所以一筆就足以證明。

## 修正（task/W-348，單一 commit）

1. `supportKeep` 加入 `Follows`、`local-sites.json`。
2. **防呆（Manager #9903 要求評估，採用）**：Application Support 裡不認得的項目改為一律保留，只刪明確知道是舊版產物的：
   - 中斷的寫入（`.xxx.tmp-…`、`.dat.nosync…`、`SpiderPack-staging-…`），照舊；
   - 已移除來源的設定快取：`isConfigCacheName` 改成檔名去掉 `.json` 後必須能 base64url 解回 http(s) 網址才算，避免 `future-store.json` 這種 store 自己的檔案被誤認；
   - 新增 `supportLeftovers = ["openhongguo"]`，明列已知的舊版殘留。
3. 儲存空間頁的說明文字補上「追更、本機加入的站」與「不認得的檔案也一律保留」。

取捨：

- 不採用「只加兩個名字」：下一個新 store 漏列時會重演同一事故（Reviewer #9901 ②）。
- 不採用「刪除前另跳確認或備份到垃圾桶」：已經會列出每一項再確認，使用者看到的是「舊版本留下的檔案」這種 App 自己給的判斷，再確認一次也擋不住；問題在判斷本身。
- 代價：真正的舊版殘留若沒列進 `supportLeftovers`，會一直留在 Application Support 占一點空間。占空間可接受，刪掉使用者資料不可接受。Caches、tmp、Documents 的規則不變（Caches 依定義可重建；Documents 本版不寫任何東西）。

## 驗證

- `swift test --filter StorageMaintenanceTests`：修正前 2 個測試失敗（舊實作會列出並刪除 `Follows/`、`local-sites.json`、`SomeFutureStore/`、`future-store.json`、`old-feature.plist`），修正後 5/5 通過。測試用任意未知資料夾與檔名，以後新增 store 漏列也會被保留。
- `swift test` 全部：1639 tests／70 suites 通過。
- Simulator（同一台，修正版覆蓋安裝在步驟 5 之後）：重新追更「初見玫瑰」→ 掃描只列 `python-selfcheck-cache` 等 2 項、不列 `Follows`（06-fix-scan-keeps-follows.png）→ 刪除後 `Application Support/Follows` 仍在，片庫追更仍列出（07-fix-after-cleanup-follow-kept.png）。
- App 建置：Debug Simulator BUILD SUCCEEDED。
- Ponytail（ponytail-review，修正 diff）：無發現，Ship。唯一記下的代價即上方取捨：未列名的舊版殘留會留在磁碟。
- 未驗證：實機（依規定不裝實機）；`local-sites.json` 只由單元測試覆蓋，沒在 Simulator 另做本機站。
