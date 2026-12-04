# W-375 縮短 `AVPlayer` 於本機爬蟲代理切集起播延遲

## Recovery anchor

* 目標：解決 `AVPlayer` 播放本機爬蟲代理（`SpiderProxyServer` / `127.0.0.1` `206` MP4）切換下一集時比 `MPV` 慢的問題。
* 根因實證（以合成 `1080P` MP4 與真 `AVPlayer` 量測）：
  1. **舊集數串流殘留排隊**：`AVPlayer` 向前緩衝目標為 `60 秒`（`MPV` 代理設為 `10 秒`），切集瞬間上一集的 `SpiderProxyServer.handle` 分段迴圈仍在向半關閉的回送連線寫入並持續送出下一段 `512 KB` 請求，排在下一集之前佔用單一 Python 佇列。
  2. **`bytes=0-1` 兩位元組探測重複取流**：`AVPlayer` 開啟無副檔名的 `/proxy` 網址必先送 `Range: bytes=0-1`，原本只向爬蟲取 `2 B`，幾毫秒後開啟串流 `bytes=0-N` 又重取一次首段 `512 KB`（`MPV` 直接送 `bytes=0-`，僅呼叫一次）。
  3. **`automaticallyWaitsToMinimizeStalling` 過度預緩衝**：即使 `AVPlayerItem` 已達 `.readyToPlay`，`AVPlayer` 對代理漸進式 MP4 仍等待載入 `5` 個連續分段（約 `2.5 MB`）才開始播放；基準實測起播推進需 `1,652 ms`（`6` 至 `8` 次代理呼叫）。
* 修改內容：
  1. `SpiderProxyServer.beginPlaybackItem()`：於 `PlaybackSession.load` 切換新項目時推進世代並清空舊探測快取，使上一集的分段迴圈在當下分段結束後立即停止，不再排入新請求（背景離線下載 `Self.downloading` 不受影響）。
  2. `SpiderProxyServer` `bytes=0-1` 首段合併：將 `bytes=0-1` 探測擴展為讀取首個 `512 KB` 分段（同時提前完成 VVC 編碼檢查），回傳前 `2 B` 給探測請求並暫存首段 `5 秒`，供緊接而來的 `bytes=0-N` 零延遲取用。
  3. `AVPlayerEngine` 即時起播：當本機爬蟲代理串流達 `.readyToPlay`、處於等待起播狀態（`.waitingToPlayAtSpecifiedRate`）、`!PlayerRouter.needsMPV(asset.url)` 且倍速受原生支援時，呼叫 `player.playImmediately(atRate: player.defaultRate)` 立即解碼起播，同時保留播放途中的 `automaticallyWaitsToMinimizeStalling = true` 防卡頓保護。
* 受控基準對照（合成 `1080P` MP4 + 模擬佇列延遲，切集至第 2 集）：
  * 修改前：`ready = 874 ms`、`firstAdvance = 1,652 ms`（切集後觸發 `8` 次代理呼叫，含 `2` 次舊集殘留呼叫）。
  * 修改後：`ready = 722 ms`、`firstAdvance = 801 ms`（切集後僅 `2` 次新集代理呼叫，與 `MPV` 相當）。
* 目前狀態：實作、單元測試、ARM64 Simulator 編譯與 Ponytail 審查皆已完成。
* 回滾方式：`git revert` 本次 `W-375` 單一提交（基準 `8aa4f05dc49cdc3186fe5592d64e6849725fe4fd`）。
* 下一步：交由使用者實機測試 `AVPlayer` 切集速度。

## 驗證與證據等級

* **L1 原始碼與協定分析**：通過（追蹤 `AVPlayer` HTTP Range 請求序列、`SpiderProxyServer` 分段迴圈與 `AVPlayerEngine` 狀態機）。
* **L2 實作**：通過（僅修改 `SpiderProxyServer.swift` 與 `WebHTVApp.swift`，零站點硬編碼）。
* **L3 編譯與單元測試**：通過（`SpiderProxyServerTests`、`PlaybackEngineTests`、`MP4SampleEntryTests` 全數通過；ARM64 Debug Simulator `xcodebuild` `BUILD SUCCEEDED`）。
* **L4 整合與回歸檢查**：通過（本機真 `AVPlayer` 連續切集與 `12 秒` `1.5x` 續播量測通過；既有 `200` 整檔 MP4、單次探測不重用錯誤、`HEAD` 與 `DASH` 測試全數通過）。
* **L5 真機線上站點播放驗收**：未驗證（待使用者於真機測試線上 `1080P` 切集體感）。

## Ponytail 審查紀錄

依 `ponytail-review` 規則審查差異：

1. `ios/Sources/WebHTVCore/Spider/SpiderProxyServer.swift:L338-343,L483-493`: `delete:` 移除預想的 `freshPrefix` 子區間輔助函式（實測 `AVPlayer` 於 `bytes=0-1` 後直接請求 `bytes=0-N` 走 `takePrefix`，無中間小區間請求，`net: -18 lines`）。
2. `ios/WebHTVApp/Sources/WebHTVApp.swift:L8996-8997`: `reuse:` 以既有的 `!PlayerRouter.needsMPV(asset.url)` 取代重複的 `!SpiderProxyServer.prefersMPV(asset.url)` 與 `!LoopbackMP4Probe.isVVC(asset.url)`（`net: -1 line`）。
3. 收斂後複查：`Lean already. Ship.`
