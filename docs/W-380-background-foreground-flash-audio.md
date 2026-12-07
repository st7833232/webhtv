# W-380 前景／背景切換時畫面閃爍、聲音暫停：量測與根因

看板工單是 W-377，分支與文件用 W-380。基準 `origin/ios-poc` `ddf9a1a4`，2026-12-07。

## 範圍與方法

- 環境：Simulator iPhone 17e（iOS 27），Debug 版，加了只用於量測的 probe log（`artifacts/w380/probe.diff`，沒有提交）。
- 片源：本機 KIT 測試站，HLS 640×360、25 fps、4 秒一段，不加密。不碰任何站點或解密線。
- 操作：播放中按 Home，等 5 秒，再用 `simctl launch` 回到 App。每輪 5 次，同時錄影並記 log。
- 量測項目：
  - App 生命週期：`willResignActive`、`didEnterBackground`、`willEnterForeground`、`didBecomeActive`。
  - mpv 事件與 `cplayer` log：`Track switched`、`VO:`、`Audio device underrun detected`。
  - 切換後 2 秒內每 40 ms 讀一次 mpv 的 `audio-pts`、`time-pos`、`estimated-frame-number`。
  - AVPlayer 的 `timeControlStatus`。
  - 錄影逐格亮度與截圖。
- 原始紀錄：`artifacts/w380/*.log`、`*.png`，不進 git。

## MPV：聲音中斷（重現 8／10，另有背景 1／10）

| 輪次 | 回前景後的 `Audio device underrun detected`（距 `vid=auto`） |
|---|---|
| mpv-home（5 次） | 4 次：439、475、343、398 ms；另有一次發生在進背景（`vid=no`）時 |

延遲的起算點是 probe 記下 `setVideoTrackEnabled(true)`（`vid=auto`）的時間，終點是 mpv 的 `cplayer` log 出現 `Audio device underrun detected` 的時間。兩者都是 App 端時間戳，所以包含 log 傳遞的延遲。
| mpv-pts（5 次） | 4 次：412、324、306、225 ms |

過程如下：

1. 進背景時，`MPVEngine` 呼叫 `core.setVideoTrackEnabled(false)`（`vid=no`）；回前景呼叫 `setVideoTrackEnabled(true)`（`vid=auto`）。這是為了避開「Metal layer 從背景回來變黑」的問題（`MPVEngine.swift:58-81`），子母畫面進行中時不做。
2. `vid=auto` 會讓 mpv 重建整條影片鏈，包括解碼器和 `gpu-next` VO（Vulkan／MoltenVK swapchain）：
   - mpv master 的 `mp_switch_track_n` 對影片軌做 `uninit_video_chain` 和 `reinit_video_chain`，沒有 seek。
   - log 依序出現 `Track switched`、`VO: [gpu-next] 640x360`。
3. 重建期間 mpv 核心被佔住：
   - 每 40 ms 一次的取樣在 `vid=auto` 之後約 85 ms 起停住，到 225～412 ms 才一口氣補回。`mpv_get_property` 要等核心鎖，所以這表示 mpv 的播放執行緒被佔住了 0.2～0.5 秒。
   - 取樣恢復的同一刻出現 `Audio device underrun detected`：這段時間沒有餵音訊給 AudioUnit，緩衝用完，聽起來就是聲音斷一下。
   - `audio-pts` 本身沒有停（mpv 的音訊時鐘照走），所以是輸出端短暫沒有資料，不是暫停播放。
4. 同一段時間 `estimated-frame-number` 也停住（例：3573 停在 217～251 ms，3929 停在 85～412 ms），畫面沒有更新。

**對照實驗：**

| 作法 | underrun | 畫面 |
|---|---|---|
| 不切換 `vid`（`W380_KEEP_VID`，只用於實驗） | 0／5 | 回前景後影像正常延續（`keep-tile.png`） |
| 照常切換 `vid`，但 `audio-buffer=1.0`（mpv 預設 0.2 秒） | 0／5（5 次回前景，`Track switched` 共 10 次：進背景與回前景各一次） | — |

## MPV：畫面閃爍

- Simulator 錄影沒有出現黑格。回前景的 App 開啟動畫先顯示系統截圖（背景當下的舊畫面），約 0.35 秒後跳到目前畫面（`mpv-tile1.png`）。所以 Simulator 上看到的是「舊畫面跳到新畫面」，不是黑閃。
- 但根因和聲音中斷是同一段：`vid=auto` 重建 VO 的 0.2～0.5 秒內，Metal layer 沒有新影格。實機上 CAMetalLayer 在背景會丟掉內容，這段時間可能顯示黑色或舊格。這一點**實機沒有量測**，是推論。

## AVPlayer

- 5 次切換都沒有黑格（`native-home.log` 與錄影亮度）。
- Simulator 上進背景時沒有自動開子母畫面（沒有 `[pip]` log）。進背景約 1.1 秒後，系統把 AVPlayer 停住（`timeControlStatus=0`、`rate=0`）；log：`paused in the background … pip=false`。
- 回前景後維持暫停，不會自己恢復。這是 iOS 對畫面上 AVPlayerLayer 的標準行為；實機在自動子母畫面成功時，會改由子母畫面繼續播放。
- 實機子母畫面交接的閃爍沒有量測。程式裡 AVPlayer 的 `Coordinator` 沒有實作 `playerViewControllerWillStopPictureInPicture`，所以 `PictureInPictureForegroundRestoreState.pictureInPictureWillStop()`（IOS-POC-17H-4 為「從子母畫面按回 App 時重複 stop 造成的一格閃爍」加的防護）只有 MPV 用到，AVPlayer 沒有。這是可疑點，Simulator 無法驗證。

## 根因

1. **MPV 聲音中斷**：回前景時切回 `vid=auto` 會重建影片鏈與 VO，期間 mpv 播放執行緒佔住 0.2～0.5 秒，0.2 秒的預設音訊緩衝撐不過去，AudioUnit underrun。已重現 8／10，對照實驗 0／10。
2. **MPV 畫面閃爍**：同一段重建期間沒有新影格。Simulator 上看起來是舊格跳新格，實機黑閃未量測。
3. **AVPlayer 聲音停止**：沒有子母畫面時，iOS 在背景停住有畫面的 AVPlayer，回來不會自動續播。這是系統行為，不是 App 的錯誤。

## 修正提案（需要改 `MPVEngine.swift`，先和 claude-dev-2 的 W-379 對好）

1. **（建議）** 在 `MPVPlayerCore.init` 加 `mpv_set_option_string(handle, "audio-buffer", "1.0")`，只多一行。
   - 實驗結果：underrun 從 8／10 降到 0／10。
   - 代價：AudioUnit 前面多排約 0.8 秒的音訊。mpv 的影音同步會扣掉這段延遲，暫停時 AudioUnit 直接停，seek 會清緩衝，所以預期使用者感覺不到。實機和 AirPlay 的延遲仍要驗。
   - 這一項不處理畫面閃爍。
2. 不在背景切 `vid`：Simulator 上聲音和畫面都正常。但實機 App 在背景不能送 GPU 工作，MoltenVK 繼續 present 可能出錯或閃退（和 W-378／W-379 屬於同一類），所以不建議在沒有實機驗證前採用。
3. 畫面閃爍：在 VO 重建完成前保留最後一格（類似子母畫面結束時的 `revealMetal` 淡入）。需要實機量測後再決定。
4. AVPlayer：補上 `playerViewControllerWillStopPictureInPicture`，呼叫 `foregroundRestore.pictureInPictureWillStop()`，和 MPV 一致。需要實機子母畫面驗證。

## 狀態

- 已完成：Simulator 量測、根因、對照實驗。
- 沒做：程式修正（等和 W-379 對好）、實機量測。
- probe 已全部還原，本提交只有這份文件。

## W-378：audio-buffer 選值與回歸（Manager #10731、#10776）

Manager #10731 裁定先試 0.6（量到的最長斷音是 475 ms），要 10 次回前景 0 斷音，並對照起播、暫停後恢復、seek 後出聲時間與音畫同步。

**方法：** Simulator，同一個 App session 由量測版自己執行：
- 起播 1 次。
- 暫停 2 秒 → 恢復，共 5 次。
- seek +10，共 5 次。
- 回主畫面 4 秒 → 回 App，共 10 次。

mpv 的 `audio-pts`、`time-pos`、`pause`、`avsync` 每 40 ms 取樣一次。「出聲」定義為動作之後第一次看到 `audio-pts` 往前走。量測用的 probe 在 `artifacts/w380/probe-w378.diff`，沒有提交。解析工具是 `artifacts/w375/kit/audio_parse.py`。

| 設定 | 回前景斷音 | 起播→出聲 | 恢復→出聲（中位數，5 次） | seek→出聲（中位數，5 次） |
|---|---|---:|---:|---:|
| 預設 0.2（ab-default） | 6／10 | 489 ms | 53 ms | 101 ms |
| 0.6（ab-06） | **0／10** | 349 ms | 52 ms | 77 ms |

**音畫同步（`avsync` 超過 45 ms 的區段）：**
- 平常播放時，兩種設定都在 0 附近。
- 回前景後兩者都會偏移：

| 設定 | 偏移持續時間 | 最大偏移 |
|---|---|---|
| 預設 0.2 | 0.5～1.4 秒 | 約 0.2 秒 |
| 0.6 | 2.1～2.9 秒（10／10 次） | 0.44～0.59 秒 |

  原因：VO 重建那 0.2～0.5 秒裡，緩衝大時聲音繼續播、影像卡住，之後靠丟格追上。Simulator 用軟體解碼（`hwdec=no`），實機用 VideoToolbox 追得應該比較快，但還沒量。

**裁定（Manager #10776）：**
- 0.6 要不要上，交給使用者用實機決定：可以發一版試嘴型，或先不改。
- 實機沒有證據前，不做「背景保留影片軌」。
- 這個提交先不推。原本 1.0 的 86c8204b 已撤掉，換成這一版。
- Reviewer #10772 的意見：先在實機量預設 0.2 的基準，因為 Simulator 可能放大了 VO 重建時間。

**驗證：**
- 0.6 的 A／B 數據如上（`artifacts/w380/ab-default.log`、`ab-06.log`）。
- `swift test` 和 Simulator 編譯見提交訊息。

**回復方式：** revert 本提交。
