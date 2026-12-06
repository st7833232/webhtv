# W-378 MPV 子母畫面：消除開啟時的閃退與切換時的黑畫面／停頓

- 分支 `claude/kind-dirac-ojjljm`，基準 ios-poc `8adbe78a`（0.1.135 發版 commit）。
- Lane：assessment（本文件只做研究與方案，尚未修改程式）。實作階段若動到 libmpv／MoltenVK patch 或 artifact，改依 `.codex/skills/upstream-integration-governor/SKILL.md` 的 `upstream` lane。
- 使用者決定（2026-12-06）：選「直接做架構改寫」，同時解決閃退與切換停頓。依 `AGENTS.md` §7，實作前需要使用者核准下方的方案與階段。

## 1. 問題

使用者回報（2026-12-06）：

1. 用 MPV 播放時，退到背景開啟子母畫面會閃退。錯誤訊息為「Modifications to the layout engine must not be performed from a background thread after it has been accessed from the main thread.」，呼叫堆疊全部是系統框架：`pthread_start → QuartzCore → UIKitCore → CoreAutoLayout`。
2. 前景、背景來回切換時，每次影片都會黑一下、聲音停頓一下。

## 2. 研究（實際讀過的來源，2026-12-06）

| # | 來源 | 版本／存取 | 等級 | 支撐的事實 | 對決策的影響 |
|---|---|---|---|---|---|
| E1 | MoltenVK `MoltenVK/MoltenVK/GPUObjects/MVKSwapchain.mm` `initCAMetalLayer`、`forceUnpresentedImageCompletion`、第 636 行附近註解 | tag `v1.4.2`（`third_party/mpv-ios-lock.json` 使用 mpvkit/moltenvk-build 1.4.2），raw GitHub | 上游原始碼 | 在呼叫者的執行緒（mpv 的 VO 執行緒）直接寫入 `CAMetalLayer` 的 12 個屬性：`drawableSize`、`device`、`pixelFormat`、`maximumDrawableCount`、`displaySyncEnabled`、min／mag filter、`contentsGravity`、`framebufferOnly`、`opaque`、colorspace、EDR。swapchain 銷毀時把 `drawableSize` 設成 1×1。上游註解刻意不派回主執行緒：「To prevent deadlocks, avoid dispatching … to the main thread」 | 背景執行緒會留下未提交的 CA 隱含 transaction，執行緒結束時才提交。若當下 UIKit 有待排版的 view，就在背景跑 Auto Layout 而閃退。不能單純改成同步派回主執行緒，否則有死結風險 |
| E2 | mpv `player/command.c` 第 7952–7959 行（`UPDATE_VO`） | tag `v0.41.0`，raw GitHub | 上游原始碼 | 設定 `vo` 時：`uninit_video_out` → `reinit_video_chain`（重建解碼器）→ `queue_seek(MPSEEK_RELATIVE, 0.0, MPSEEK_EXACT)` | 每次 PiP 開始與結束各切一次 `vo`（IOS-POC-17H R6），就會各做一次 exact seek，也就是使用者看到的黑畫面與停頓。不再切換 `vo` 才能根除 |
| E3 | Apple〈Preparing your Metal app to run in the background〉 | developer.apple.com 文件 JSON，2026-12-06 | 官方文件 | 「iOS and tvOS restrict a background app's access to the GPU … the system prevents those commands from executing」，文件未提及 PiP 例外 | IOS-POC-17H 因此在 PiP 期間改用 CPU（SW）渲染。若官方限制在 PiP 期間仍完全成立，「全程 GPU、不切 `vo`」不可行 |
| E4 | Soupy-dev/MPVKit `README.md` 第 19–66 行、第 146–153 行、第 224–228 行 | commit `aeabc06e7a55475a46793fb71b6b4103b26d1f0d`（IOS-POC-17H R10 同一版），raw GitHub；目前 HEAD 為 `4410f4665eb137e72fb96a09f9d1542809842c4a`，未讀 | 上游 fork 文件（同類實作最接近者） | 「Single-session GPU PiP」：修改 mpv 的 `gpu-next`，把 libplacebo 最終影像（含字幕、OSD）畫進三緩衝 IOSurface 池，供 `AVSampleBufferDisplayLayer` 使用；「It can render while a background `CAMetalLayer` has no drawable」；有 `.automatic`／`.singleSessionGPU`／`.compatibilityDualSession`（第二個靜音、只出影像的 mpv，會重開來源）。PiP 的黑畫面、時序、HDR、溫度、長時間播放須用實機驗收；MoltenVK 1.4.1 有 PiP 非同步 device-loss，需要 residency 修正，否則要關閉 Metal argument buffers | 存在一個不切 `vo` 的單一 session 實作，並宣稱背景 PiP 期間仍可用 GPU，與 E3 衝突，必須實機驗證。採用它代表要帶入修改過的 libmpv patch（需 rebuild，並查授權與來源），以及 MoltenVK 相關風險。原始碼與 patch 本體本輪未取得：GitHub API 未開放此 repo，只能讀 raw README |
| E5 | 本 repo `ios/WebHTVApp/Sources/MPVEngine.swift`：`MPVVideoView`（第 318–375 行）、`MPVMetalLayer`（第 384–391 行）、PiP 切換 `vo`（第 777、792 行） | `8adbe78a` | 本地程式 | Metal layer 是 `MPVMetalView`（UIView）的 backing layer；`MPVMetalLayer` 只濾掉 1×1 的 `drawableSize`；PiP 開始切 `vo=libmpv`，結束切回 `gpu-next` | 閃退的觸發點：PiP 開始時舊的 gpu-next VO 執行緒結束，它從初始化起就沒提交的 layer 修改，此時在背景提交 |
| E6 | `docs/IOS-POC-17H-mpv-picture-in-picture.md` R1–R15、方案比較 | 本地文件 | 先前研究 | 先前排除「全程 OpenGL→IOSurface」（背景不能用 GPU）與「全程 SW」（1080p／4K 與字幕太慢） | 這兩個結論仍成立，前提是 E3 在 PiP 期間也成立 |

未查的證據類別與理由：
- 論文、benchmark：決策取決於平台是否允許 PiP 期間用 GPU（E3 與 E4 衝突），效能文章無法回答，只能實機測。
- Apple 開發者論壇與 PiP GPU 的 issue：本輪未查。這是第二階段實機探針之前的下一個研究步驟，查完不改變第一階段。

## 3. 方案比較

| 方案 | 內容 | 閃退 | 切換停頓 | 代價與風險 | 結論 |
|---|---|---|---|---|---|
| no change | 維持現狀 | 會發生 | 會發生 | — | 不採用 |
| 上游原樣 | 改用 Soupy-dev/MPVKit eclipse 的 libmpv 與 Swift renderer | 根除（不切 `vo`） | 根除 | 整套 MPV 相依與 artifact 置換、授權與來源、與本 repo 的 libmpv patch（0001 MoltenVK resize、FFmpeg VVC／bvc2）合併、背景 GPU 未驗證、MoltenVK device-loss；Swift 端由它掌管時鐘與 PiP 狀態，和現有 `MPVEngine` 衝突 | 不建議直接整套採用 |
| 全程 SW render | inline 也用 CPU | 根除 | 根除 | 1080p／4K、字幕太慢，畫質與耗電退步（E6） | 不採用 |
| **WebHTV 調整版（建議，分三階段）** | 見第 4 節 | 第一階段就修正 | 第三階段根除，前提是第二階段證實可行 | 每個階段獨立、可回復；只有通過第二階段才動 libmpv | **建議** |

## 4. 建議的分階段計畫

### 第一階段：W-378a 修正閃退（只改 App，小）

- `MPVMetalLayer` 覆寫 E1 列出的 12 個屬性的 setter：
  - 在主執行緒：照常寫入。
  - 在背景執行緒、值與目前相同：直接略過，不產生 transaction。
  - 在背景執行緒、值不同：派到主執行緒寫入，等待最多約 100 ms。逾時（主執行緒忙，可能死結）就退回原本在背景寫入的行為，並記一行 log。用 generation 編號防止逾時後才執行的舊寫入覆蓋新值。
- 驗收：
  1. MPV 播放中退到背景、開子母畫面，連續 20 次以上不閃退。
  2. 前景與背景來回切換 20 次不閃退。
  3. 旋轉、HDR 影片、結束子母畫面後畫面正常。
  4. log 中沒有或很少出現逾時退回。
- 回復：`git revert`。不影響 AVPlayer。

### 第二階段：W-378b 實機探針，確認 PiP 期間能否用 GPU（只加 debug 記錄，不改行為）

- 在 MPV 進入 PiP、App 在背景時，每秒送一個極小的 Metal blit 到 IOSurface，記錄 command buffer 是否成功；失敗時記下錯誤碼，例如 background execution not permitted。
- 只在 debug 開關打開時執行，預設關閉。
- 使用者在實機開子母畫面約 1 分鐘，把 log 回傳。
- 這一階段決定第三階段能不能做。

### 第三階段：W-378c 單一 session、不切 `vo` 的 PiP（只有第二階段證實可行才做）

- 參考 E4 的 native sink 設計：讓 `gpu-next` 同時把影像畫進 IOSurface 池，PiP 期間由 `AVSampleBufferDisplayLayer` 顯示，全程不切 `vo`、不 seek。
- 需要修改並重建 libmpv，依 upstream-integration-governor 走 `upstream` lane：完整 commit ledger、授權與來源（IOS-POC-9A）、與現有 patch 的相依順序、MoltenVK residency／argument buffer 風險、rebuild（`ios-libmpv-build.yml`）。
- 實作前另外提交這一階段的計畫與驗收標準，經使用者核准。
- 若第二階段證實 PiP 期間 GPU 不可用：第三階段改評估「縮短停頓」的替代方案，例如讓 PiP 期間的 SW 渲染沿用解碼器以避免 exact seek，或改用雙 session 相容橋接（會重開來源，不適用紅果本機服務與單次簽章網址），並說明根除停頓在平台限制下不可行。

## 5. 風險

- 第一階段：派回主執行緒會讓 VO 初始化最多多等約 100 ms；逾時退回時仍保留原本的閃退可能，但機率低很多。這段程式只能在實機驗證，本機沒有 Swift 可以編譯。
- 第三階段：libmpv 重建、MoltenVK device-loss、HDR 色彩、溫度與耗電、長時間播放都需要實機驗收。這是本 repo 目前最大的原生變更之一。

## Recovery anchor

- 狀態：研究與方案完成（第 2–4 節），尚未修改程式。
- 下一步：取得使用者對第一、二階段的核准後，開 W-378a guard 實作第一階段。
