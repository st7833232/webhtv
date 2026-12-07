# W-383 MPV 退背景／回前景短暫黑一下：用最後一格畫面遮住重建空檔（工單 W-381）

> herdr 工單 W-381（claude-dev-2），分支 `task/W-383`，底稿 `origin/ios-poc` `ddf9a1a4`（0.1.139）。未推送。

## 問題

使用者在實機回報：MPV 播放時退到背景、再回到前景，畫面會短暫黑一下。

W-380 找到的原因：
- 進背景時 App 會設 `vid=no`，放掉影像軌；回前景設 `vid=auto`，mpv 要重建整條影片鏈和 `gpu-next` 畫面輸出，重建要 0.2～0.5 秒。
- 這段時間 Metal 畫面沒有新影格。實機的 Metal layer 在背景會丟掉內容，所以露出黑色。

## 做法（`ios/WebHTVApp/Sources/MPVEngine.swift`）

1. **App 將離開畫面時截圖**（`willResignActive`）：這時 GPU 還能用（W-378 §10：背景不能送 GPU 工作）。
   - 用 mpv 的 `screenshot-raw` 取目前畫面，含字幕，做成 `CGImage`。
   - 新的 `MPVPlayerCore.currentFrameImage` 和既有的 `showCurrentFrame`（子母畫面用）共用同一個截圖步驟 `withCurrentFrame`。
   - 子母畫面已接手影片，或 Metal 已被隱藏時，不截圖。
2. **進背景時蓋上**（`didEnterBackground`，沒有子母畫面時）：
   - 在 `vid=no` 之前，把截圖放到 Metal 畫面上方的 `UIImageView`（`MPVVideoView.still`）。
   - 這個 view 的位置和比例跟子母畫面用的 layer 一樣，依 mpv 的顯示尺寸（`dwidth`／`dheight`）在 `layoutSubviews` 計算，所以旋轉後也正確。
   - 截圖若在 App 已進背景後才完成，完成時才蓋上。
3. **回前景後移除**：
   - mpv 切換影像軌後不會發「播放重新開始」事件，只會在畫面輸出設定好時發 `VIDEO_RECONFIG`（Simulator 實測）。
   - 收到 `VIDEO_RECONFIG` 後，每 50 ms 看一次播放位置，一開始前進就移除（有影片時 mpv 的播放位置隨顯示的影格前進）。程式內以 `shortcut:` 標明：這是「新影格已畫出」的近似訊號。
   - 保底：App 回到 active 後 2 秒一定移除（暫停時位置不動就走這條，蓋著的本來就是同一格）。
   - 換集（`load`）、關閉播放器（`teardown`）時立即移除。
4. **記憶體**：截圖用完即放掉，4K 一張約 33 MB（Ponytail 意見）。
   - 蓋上後只留在 view 上。
   - 移除覆蓋時，或沒有進背景就回來（控制中心、通知）時，清掉保存的那張。
5. **執行緒**：所有畫面操作都在主執行緒。core queue 只執行 mpv 指令和建 `CGImage`，不碰任何 layer。
6. **沒有改的部分**：
   - `vid` 切換本身、`audio-buffer`（W-380／W-378 範圍）。
   - `MPVMetalLayer` 的閃退修正。
   - 子母畫面流程：有子母畫面時不截、不蓋，子母畫面自己的截圖照舊。

## 驗證

證據：`.herdr-synapse/webhtv-dev/artifacts/w383/sim/`。

- 環境：Simulator webhtv-w308（iOS 27），Debug 版，MPV。本機測試片源是 W-243 的 HLS 測試片，640×360，畫面上有時間碼。
- 每次執行前先清除觀看紀錄，從第 1 集開頭播放，再退背景／回前景 10 次（各 3 秒／4 秒），全程錄影。
- 逐格分析：取錄影中影片所在的帶狀區域，計算每格平均亮度（`*-luma.txt`）。平均亮度低於 30 算暗格。

| | 修正前（`ddf9a1a4`） | 修正後 |
|---|---|---|
| 操作成功 | 21／21 | 21／21 |
| 開始播放後的暗格 | 0 | 0 |
| 覆蓋蓋上／移除 | — | 10／10，全部因播放位置前進而移除，回前景後 236～291 ms |
| 最後畫面 | — | 影片照常播到第 1 分多鐘，沒有卡在舊畫面（`after-last.png`） |

- 錄影開頭的暗段（約 1～23 秒）是開始播放前的 App 介面，深色背景，兩邊都有。
- **Simulator 修正前也沒有黑格**：Simulator 的 Metal layer 在背景會保留舊內容（W-380 同樣觀察），所以 Simulator 只能證明「覆蓋一定會蓋上、也一定會移除，且不產生暗格或卡住舊畫面」。實機黑閃有沒有消失，要由使用者驗收。
- **暫停時**：先確認退背景前後都在暫停（按鈕為「播放」），覆蓋在回前景 2,270 ms 後由保底時間移除。
- **CATransaction**：帶 `CA_DEBUG_TRANSACTIONS=1` 跑 3 次切換，系統記錄 `uncommitted` 0 筆，3 次覆蓋都移除。這個工具在 Simulator 抓得到警告，W-379 的對照組已證實。
- **子母畫面**：Simulator 不支援，無法實測。程式上有子母畫面時不截、不蓋，子母畫面原有的程式沒有修改。
- **HDR**：沒有 HDR 測試片，未測。`screenshot-raw` 輸出 8-bit bgr0，HDR 影片的覆蓋色彩會與實際畫面略有不同，只顯示約 0.3 秒。
- `swift test`：1,670 tests，1 項失敗，是底稿既有的 `TaiwanDisplayWiringTests`（`PythonVersionsView`）。已由 W-380（`task/W-382` `285a0282`）修正並核准，尚未進入本件的底稿，與本件無關。
- App（Debug／Simulator）建置：`BUILD SUCCEEDED`。`MPVEngine.swift` 只有 3 個既有的 iOS 16 路徑警告。
- Ponytail（ponytail-review，已執行）：
  - 1 項 Should fix：截圖一直留在記憶體，4K 約 33 MB。已修正（做法第 4 點），修正後重跑上表的 10 次切換，結果相同。
  - 其餘沒有意見。

## 實機驗收（使用者）

MPV 播放中退到背景、再回前景，各 10 次。驗收條件：
- 回來時不閃黑；
- 覆蓋約 0.3 秒內換成會動的畫面；
- 暫停時回來畫面正確；
- 旋轉後覆蓋比例正確；
- 子母畫面照常。

log 依序出現：
- `[playback] mpv still cover on (W×H)`
- `[playback] mpv still cover off (playhead moved|timeout) N ms after the foreground`

## 回復

`git revert`。
