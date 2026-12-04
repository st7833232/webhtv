# W-372 短片預解析門檻、選集沿用預載與 `206` MP4 代理 VVC 分流

## Recovery anchor

* 目標：在不新增站點硬編碼、不修改任何 PY 腳本、也不對本機代理做內容預抓的前提下，改善 WebHTV iOS 短片切集預解析命中率與 `206` 分段 MP4 代理遇到 VVC（`bvc2`）時的起播逾時等待。
* 驗收條件：
  1. `PlaybackPrefetchGate.shouldPrefetch` 在短片長（`<= 180 秒`）、正在播放且前景緩衝健康（`>= 5 秒` 或已緩衝至片尾交接點）時，允許於 `10 秒` 啟動預解析；暫停、緩衝不足（`< 5 秒`）、網路狀態低於 `.normal` 或長片仍維持既有 `20 秒` 門檻與 `90 秒` 片尾窗口。
  2. 關閉播放器返回詳情頁時保留已完成預解析的 `NextPlaybackTarget`（僅取消未完成的預解析），從選集清單手動點選相符的下一集時直接消費預載位址（`prefetched`），並在離開詳情頁或點選不符集數時立即清除；控制列按「下一集」若預解析已在進行中則先等待完成，避免重複送出 `playerContent`。
  3. `SpiderProxyServer` 對回傳 `206 video/mp4` 且起始位元組為 `0`（含小區間與 `>= 512 KB` 開放區間）的首段回應檢查 `MP4SampleEntry.videoFourCC`，偵測到 VVC / ByteVC2 時標記由 MPV 接手，省去原生播放器約 `10 秒` 起播逾時等待。
* 目前狀態：實作、單元測試、ARM64 Simulator 編譯與 Ponytail 審查皆已完成。
* 回滾方式：`git revert` 本次 `W-372` 單一提交（基準 `e013b79892c31b3b32bce22c8ceff7ae112f3085`）。
* 下一步：無（待使用者於真機或 Simulator 實測可觀測切集體驗）。

## 設計對照與取捨

1. **維持不變**：短片在非 CMS 來源需等 `20 秒` 才預解析，手動在詳情頁點下一集會作廢已預載結果，且 `206` 代理遇到 VVC 會卡到原生逾時才切 MPV。
2. **全面無條件提早預載**：所有來源一律改為 `10 秒` 會在弱網或緩衝不足時與當前串流爭用連線與單一執行佇列。
3. **本案收窄設計（採用）**：
   * 以實際播放狀態（`playing`）、片長（`<= 180 秒`）與前景緩衝秒數（`>= 5 秒`，相容 MPV 代理 `cache-secs=10` 上限與倍速換算）作為提早預解析條件，不讀站點鍵或特定網域。
   * 複用既有 `PlaybackTargetPrefetch.take(matching:now:)` 的 6 欄位身分檢查與 `start(_:flag:usingPrefetch:)` 失敗重試閉包，不新增第二套快取結構。
   * 複用既有 `MP4SampleEntry.videoFourCC` 與 `SpiderProxyServer` 的 `vvc` 集合，僅補齊 `206` 首段起始位元組為 `0` 的檢查分支。

## 驗證與證據等級

* **L1 原始碼分析**：通過（核對 `PlaybackNetworkMonitor` 6 次取樣遲滯、`MPVEngine` `cache-secs=10` 限制、`VodView` 關閉與選集生命週期、`SpiderProxyServer` `206` 兩條處理路徑）。
* **L2 實作**：通過（僅修改宣告範圍內檔案，零站點硬編碼，未觸碰任何 PY 腳本與內容預抓限制）。
* **L3 編譯與單元測試**：通過（`SpiderProxyServerTests`、`NextPlaybackTargetTests`、`PlaybackNetworkPolicyTests`、`NextEpisodeContentTests`、`PublicMP4PrefetchTests` 共 `118 項` 測試全數通過；ARM64 Debug Simulator `xcodebuild` `BUILD SUCCEEDED`）。
* **L4 整合與回歸檢查**：通過（既有 `200` 整檔 MP4 VVC 標記、第 16 集跨區間保留、直連媒體 10 秒預解析、過期位址拒絕與身分變更清除等回歸測試全數通過）。
* **L5 執行期端到端播放驗收**：未驗證（本次未於真機或連線線上站點播放量測首幀毫秒數，交由使用者實機確認）。

## Ponytail 審查紀錄

依 `ponytail-review` 規則審查最終差異：

1. `ios/WebHTVApp/Sources/WebHTVApp.swift:L4298`: `yagni:` `play(_:flag:switching:)` 新增的 `usingPrefetch: Bool = true` 參數無任何呼叫端傳入 `false`（預載失敗重試走 `start(..., usingPrefetch: false)`）。已移除該參數與多餘條件分支（`net: -3 lines`）。
2. 收斂後複查：`Lean already. Ship.`

## 推送後補審 F1 修正（畫質沿用上一部片，2026-12-04）

reviewer-2 推送後補審（`artifacts/w372-postpush-review-reviewer2.md` F1）指出：`start()` 選畫質時用 `PlaybackSession.shared.record?.quality ?? watched?.quality`。`PlaybackSession.record` 關閉播放器後不會清掉，而 `WatchHistory.quality` 是非 optional 的 `String`，`??` 永遠不會退回本片紀錄。所以在任何一部片的詳情頁手動點集，都會沿用 App 這次啟動後最後播放那部片的畫質；如果那部片沒有畫質選單，本片記住的畫質還會完全失效。

- 修法：新增 `WatchHistory.preferredQuality(forKey:playing:stored:)`（`ios/Sources/WebHTVCore/WatchHistory.swift`）。只有播放器目前的紀錄就是本片（`key == historyKey`）時才用它的畫質，因為它可能帶著還沒存檔的畫質選擇，這也保留了 W-372 讀即時紀錄的用意。否則改讀 `WatchHistoryStore.shared.record(forKey: historyKey)`，和 `step()` 下一集的做法一致。`start()` 改呼叫這個函式。
- 測試：`WatchHistoryTests.anEpisodeOpensAtItsOwnTitlesQualityNotTheLastPlayedOnes` 涵蓋四種情況：
  - 上一部片是 1080P、本片記住 720P：用 720P。
  - 本片沒有紀錄：用來源預設 `""`。
  - 上一部片沒有畫質：本片的 720P 仍然生效。
  - 本片正在播放器裡、剛選 480P：用 480P。
- 驗證：
  - L3：`swift test --package-path ios --jobs 5` 共 1,653 項、69 個套件通過。
  - L3：ARM64 Debug Simulator `xcodebuild` BUILD SUCCEEDED。
  - L5（實機或 Simulator 手動點集）未驗證。
- 回復方式：revert 這個修正提交。F2（短集 10 秒預解析作用在紅果解密代理路徑）等 Manager／使用者裁定，本次不動。
- Ponytail 審查：
  - 找到 1 項並已修正：新 extension 原本插在 `WatchHistoryStore` 的文件註解中間，已移到註解之前；`WatchHistoryTests` 49 項重跑通過。
  - 核對 `identity(for:)`（`WebHTVApp.swift:4293`）同樣用 `PlaybackSession.shared.record?.quality`，但沒有改。理由：預載只在本片於這個詳情頁播放時建立，離開詳情頁就清除，所以建立和比對時看到的都是本片的紀錄，兩邊一致。如果是別片的紀錄，比對只會失敗並改走即時解析，不會播錯畫質。
