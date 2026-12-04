# W-376 本機代理 `206` MP4 首段預暖機、`AVPlayer` 緩衝收斂與短片窗口放行

## Recovery anchor

* 目標：進一步消除切集後等待爬蟲下載首段 `512 KB`（`moov` 與開頭影格）的網路延遲、消除 `AVPlayer` 全程佔用單一 Python 佇列的排隊爭用，並讓 `105 秒` 至 `180 秒` 短片也能在 `10 秒` 啟動預解析。
* 變更內容：
  1. **`206 video/mp4` 首段 `512 KB` 記憶體預暖機**：`SpiderProxyServer` 記錄當前播放集數是否為 `206 video/mp4`（`servesRangedMP4`），使 `NextEpisodePrefetch` 在下一集位址預解析完成後發送一次 `bytes=0-1` 暖機請求，預先將首段 `512 KB` 存入記憶體 `probePrefix`（不寫磁碟）並提前標記 VVC。切集時 `beginPlaybackItem(keeping:)` 保留目標集快取，使 `AVPlayer` 的 `bytes=0-1` 探測與 `bytes=0-N` 首段皆以 `0 ms` 從記憶體回應（VVC 集數則於開啟前直接分流至 `MPV`）。
  2. **`AVPlayer` 本機代理緩衝上限對齊 `MPV`**：`PlaybackBufferPolicy` 對 `SpiderProxyServer` 串流將 `preferredForwardBufferDuration` 設為 `15 秒`（倍速上限 `30 秒`），高於 `riskBufferSeconds = 10 秒` 避免誤判弱網，同時在緩衝達標後讓出單一 Python 佇列供預載與切集使用。
  3. **`180 秒` 內健康短片免受 `90 秒` 片尾窗口限制**：`PlaybackPrefetchGate.shouldPrefetch` 在 `healthyShort` 成立時直接放行（`180 秒` 遠小於預載有效上限 `300 秒`），消除 `105 秒` 至 `180 秒` 短片在前段切集的 `notRequested` 未命中。
* 目前狀態：實作、單元測試、ARM64 Simulator 編譯與 Ponytail 審查皆已完成。
* 回滾方式：`git revert` 本次 `W-376` 單一提交（基準 `57ad65a2a04b743b11236514902a5870c5829665`）。
* 下一步：交由使用者實機測試切集體驗。

## 驗證與證據等級

* **L1 原始碼分析**：通過（確認 `NextEpisodePrefetch.take` 的 `defer { drop() }` 順序、`PlaybackNetworkThresholds.riskBufferSeconds = 10 秒` 遲滯邊界與 `105 秒` 至 `180 秒` 片尾窗口交互作用）。
* **L2 實作**：通過（僅修改宣告範圍內檔案，無站點硬編碼，未寫入暫存檔至磁碟）。
* **L3 編譯與單元測試**：通過（`SpiderProxyServerTests`、`PlaybackNetworkPolicyTests`、`NextEpisodeContentTests`、`NextPlaybackTargetTests` 等 5 個套件共 `125 項` 測試全數通過；`set -euo pipefail` 下 ARM64 Debug Simulator `xcodebuild` `BUILD SUCCEEDED`）。
* **L4 整合與回歸檢查**：通過（新增 `warmedRanged206EpisodeServesBothNativeProbeAndFirstSegmentFromRAM`、`spiderProxyForwardBufferStaysAboveRiskAndLeavesQueueIdle` 與 `150 秒` 短片 `10 秒` 預解析測試通過；既有 `200` 整檔 MP4、`DASH`、直播緩衝與錯誤重試測試全數通過）。
* **L5 真機線上站點播放驗收**：未驗證（待使用者實機測試線上 `1080P` 切集首幀時間）。

## Ponytail 審查紀錄

依 `ponytail-review` 規則審查最終差異：

* `twoByteSlice` 共用於 `stashProbePrefix` 與 `consumeProbeSlice`，`PlaybackBufferPolicy.policy(... spiderProxy: true)` 共用於起播與週期取樣，無重複邏輯或多餘抽象。
* 結論：`Lean already. Ship.`
