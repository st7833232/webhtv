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

## 6. 使用者決定與第三階段詳細計畫（2026-12-06）

使用者選「跳過測試直接做第三階段」，不做第一、二階段。這代表第二階段的 GPU 探針，改由第三階段第一個可在實機執行的版本來回答。

### 6.1 上游盤點（Soupy-dev/MPVKit，子代理以 `git clone` 讀原始碼，並在本機 `git apply` 驗證）

- Repo：`https://github.com/Soupy-dev/MPVKit`。預設分支 `eclipse-mpv-metal`，HEAD `4410f4665eb137e72fb96a09f9d1542809842c4a`。`origin/main`（`7f44364bd24eed90e72887fc846482fbf3f791a9`）沒有 PiP 功能。
- 建置目標 mpv `v0.41.0`，與本 repo 鎖定的 `41f6a645068483470267271e1d09966ca3b9f413` 相同；以 meson `-Dapple-gpu-pip=enabled` 開啟。

| Patch（`Sources/BuildScripts/patch/libmpv/`） | 行數 | 內容 | 引入 commit | 處置 |
|---|---|---|---|---|
| `0003-player-add-ios-sample-buffer-option.patch` | 12 | 新增 `ios-sample-buffer` meson option；0005 的 `meson.options` hunk 以它為 context | （fork 內） | 採用（前置） |
| `0005-player-add-apple-gpu-pip` | 1258 | 新公開標頭 `include/mpv/apple_pip.h`、`video/out/apple_pip.h`、`player/client.c`、`video/out/vo.h`、`video/out/vo_gpu_next.c`、`meson.build`／`meson.options` | `29d74a1f022bd68f834e27be299763d01cd95c09` | 採用 |
| `0006-apple-pip-async-metal-blit` | 807 | `video/out/apple_pip_metal.{h,m}`：IOSurface 匯入失敗時改用 Metal blit | `29d74a1f022bd68f834e27be299763d01cd95c09` | 採用 |
| `0007-harden-apple-pip-readiness` | 143 | `vo_gpu_next.c` | `29d74a1f022bd68f834e27be299763d01cd95c09` | 採用 |
| `0008-serialize-apple-pip-restore-callback` | 194 | `vo_gpu_next.c` | `29d74a1f022bd68f834e27be299763d01cd95c09` | 採用 |
| `0009-cache-apple-pip-targets` | 428 | `vo_gpu_next.c` | `075b8eda411219ada4025541615a58ad65f6ef0a` | 採用 |
| `0010-causal-apple-pip-inline-frame-probe` | 260 | `apple_pip.h`、`client.c`、`vo_gpu_next.c` | `075b8eda411219ada4025541615a58ad65f6ef0a` | 採用 |
| `0011`、`0012` | — | 只有 log／telemetry | — | 不採用 |
| fork 的 `0001` MoltenVK context（比上游多 89 行，drawable ≤1px 時延後 resize） | — | 與本 repo 自己的 0001（IOS-POC-17I resize）重疊 | — | 不採用，保留本 repo 的 0001；若實機出現 inline layer 0 尺寸問題再評估 |
| fork 的 libplacebo patch | — | 只在 `PL_VK_DEFER_SUBMITS=1` 時生效，fork 的 Swift 設為 `"0"` | — | 不採用 |

- 子代理驗證：0005–0010 加上 0003 這個 option patch，可以乾淨套用在 MPVKit 1.0.0 的 0001–0003 之上。**尚未編譯**。
- 公開 C API（`MPV_APPLE_PIP_API_VERSION 1`）：
  - `mpv_apple_pip_api_version`、`_get_capabilities`、`_set_callback`、`_set_mode`、`_submit_target`、`_disable_and_drain`。
  - 模式：`INLINE_ONLY`、`DUAL_OUTPUT_WARMUP`、`OFFSCREEN_ONLY`、`DUAL_OUTPUT_RESTORE`、`INLINE_FRESH_FRAME`。
  - 只在 `vo=gpu-next` 時有效。影像經 libplacebo `PL_HANDLE_IOSURFACE` 匯入（本 repo 的 libplacebo v7.360.1 已支援），失敗時改用 `PL_HANDLE_MTL_TEX` 加 Metal blit。另有 `mpv/apple-pip` 執行緒以 `pl_tex_poll` 等候 GPU 完成後回呼，回呼帶精確的 PTS。
- 授權：新增的 C 檔為 LGPL 2.1+；`apple-gpu-pip` 不依賴 `-Dgpl`，與本 repo 的 LGPL libmpv 產品相容。Swift 原始碼沒有檔頭，repo 授權為 LGPL v3。本計畫**不搬它的 Swift 程式**，Swift 端自行實作。
- MoltenVK：fork 鎖 1.4.1，另行 backport residency 修正（KhronosGroup `a17d4d53359d8c029406cbe2c50d9a0089964035`，PR #2710，merge `32dceb35e2c95b46cec501033cbc3a1ddf32d6e8`）。子代理確認這兩個 commit 都已包含在本 repo 使用的 **1.4.2**。fork 另記錄 A12 級 iPad 在 1.4.1 有 device-loss 回歸，1.4.2 的狀況未知。
- **背景 GPU 是否可用**：fork 的程式與文件中**沒有任何實機結果**，也沒有處理 background execution 錯誤。最接近的說法是 `OFFSCREEN_ONLY` 不向 `CAMetalLayer` 要 drawable，以及「PiP … acceptance require physical devices」。與 E3 的衝突仍未解決，第三階段的第一個實機版本必須先回答這一點。

### 6.2 WebHTV 實作步驟（每一步各自一個 guard session 與 commit，可單獨 revert）

| 步驟 | 內容 | 路徑 | 需要的授權 |
|---|---|---|---|
| c1 libmpv | 把上表「採用」的 7 個 patch 放進 `third_party/mpv-ios/patches/libmpv/`（保留檔頭來源與授權註記）；`ios-libmpv-build.yml` 加上 `-Dapple-gpu-pip=enabled`；更新 `mpv-ios-lock.json` 的 patches 雜湊；CI 的「與參考產物一致」檢查，把新增的 `mpv_apple_pip_*` 符號與 `apple_pip*` 成員列為具名例外 | `third_party/mpv-ios/**`、`.github/workflows/ios-libmpv-build.yml` | 推送並在分支上跑 libmpv build workflow；**發佈新 artifact release（例如 `mpvkit-1.0.0-webhtv.3`）需另外授權** |
| c2 App 換用新 libmpv | `mpv-ios-lock.json` 的 artifact 指向新 release；App 確認 `mpv_apple_pip_api_version() == 1` 與 capabilities；行為不變，仍用舊的 SW PiP | lock、App 連結設定 | 推送 |
| c3 App 新 PiP 路徑 | `MPVEngine` 新增約 600–1000 行的 Swift sink：IOSurface BGRA `CVPixelBufferPool`（3 個）→ `submit_target` → 回呼 → `CMSampleBuffer`（精確 PTS）→ 既有 `AVSampleBufferDisplayLayer`。PiP 開始時 `set_mode(OFFSCREEN_ONLY)`，結束時 `DUAL_OUTPUT_RESTORE` → `INLINE_ONLY`。**不切 `vo`**。舊的 SW 切換路徑保留為「capabilities 不支援或連續失敗」時的自動退回。另記錄背景期間 GPU 失敗次數，作為第二階段探針的替代 | `ios/WebHTVApp/Sources/MPVEngine.swift` 及其測試 | 推送、發佈 |

### 6.3 驗收標準（依 AGENTS.md §3 的 L1–L5）

- L1 原始碼分析：已完成（本節）。
- L3：libmpv workflow 編譯通過，符號檢查只多出具名例外；App 編譯通過。
- L5（實機，iOS 26，iPhone）：
  1. MPV 播放中退到背景，自動出現 PiP，畫面持續更新，聲音不中斷。
  2. 前景與背景來回切換 20 次，**沒有黑畫面與停頓**，進度不倒退，**不閃退**。
  3. PiP 中暫停、快轉、關閉都正常；回前景後 inline 畫面正確、尺寸正確，旋轉正常。
  4. HDR 影片在 PiP 為 SDR（已知限制），inline 不受影響。
  5. 播放 10 分鐘以上，溫度與耗電不明顯高於 0.1.135。
  6. AVPlayer 的 PiP 不受影響。
- 若 L5 第 1 項顯示背景 GPU 被系統拒絕：自動退回舊的 SW 切換路徑，閃退與停頓仍存在。屆時回報為「平台不允許」，並改評估縮短停頓的替代方案（第 4 節第三階段末段）。

### 6.4 回復

- c1：revert lock、patch 與 workflow；舊的 artifact `mpvkit-1.0.0-webhtv.2` 保留不動。
- c2、c3：各自 `git revert`。c3 失敗時自動退回舊路徑，不需要發佈新版即可降級。

## 7. c1 實作紀錄（2026-12-06，使用者核准「開始實作」）

- 加入（不改內容）：`third_party/mpv-ios/patches/libmpv/0003-player-add-ios-sample-buffer-option.patch`、`0005`…`0010`，各檔的上游 commit 與 sha256 記在 `third_party/mpv-ios-lock.json` 的 `patches.apple_pip`。
- 新增 `third_party/mpv-ios/patches/buildscripts/0004-enable-apple-gpu-pip.patch`：recipe 的 libmpv meson 參數加上 `-Dapple-gpu-pip=enabled`。0005 預設為 `auto`，相依缺少時會默默關閉；改成 `enabled` 讓缺少時建置失敗。
- `ios-libmpv-build.yml`：
  - 驗證 apple_pip patch 的雜湊並複製到 recipe 的 patch 目錄，套用 buildscripts 0004。
  - 建置後確認原始碼含 `include/mpv/apple_pip.h`、`mpv_apple_pip_submit_target`、`apple_pip_metal.m`。
  - 與上游產物比對時新增具名例外：
    - 設定字串中的 `-Dapple-gpu-pip=enabled`、功能清單中的 `apple-gpu-pip`。
    - 名稱含 `apple_pip` 的 archive 成員與定義符號（`mpv_apple_pip_*`、`apple_pip_metal_*`）。
    - 經 `*apple_pip*`、`vo_gpu_next.c.o`、`player_client.c.o` 引入的未定義符號，列在 compare 報告中。
  - 每個例外都有對應的「確實存在」正向檢查；其餘部分仍須與上游完全一致。
  - 發佈步驟只在 `ios-poc` 執行，在開發分支執行不會發佈。
- 本機驗證（L1）：
  - mpv `41f6a645068483470267271e1d09966ca3b9f413` 依 recipe 的檔名排序（`base.swift` 第 125–134 行，`contentsOfDirectory(...).sorted()` 後逐一 `git apply`），依序套用 recipe 的 0002、0003，WebHTV 的 0001、0004，以及本次 7 個 patch，全部成功。
  - recipe（`9d057f9c19fa704e242b199d26bc6c5cf23dd5d6`）套用 buildscripts 0001 後，0004 也能乾淨套用。
  - workflow YAML 可正常解析。
- L3 第一次（run `47652050721`，開發分支 `8ee850de`）：
  - patch 套用、**libmpv 編譯成功**，「Check what the build used」也通過。
  - compare 報告中，PiP 的正向檢查全部為 same：設定、功能、`video_out_apple_pip_metal.m.o` 成員、`_mpv_apple_pip_api_version`。設定字串、功能清單、archive 成員、moltenvk 以外的未定義符號，在扣除例外後都與上游相同。
  - 有三項 DIFFERENT，已在 W-378c1-compare 修正：
    1. 定義符號多了一個由 `apple_pip_metal.m` 的 Objective-C block 產生的 `___block_descriptor_48_e28_v16?0"<MTLCommandBuffer>"8l`。改為把 `apple_pip` 成員定義的所有符號列為例外。
    2. framework 多了 `Headers/mpv/apple_pip.h`。上游的 module map 是 `umbrella "."`，這個標頭會進入 `Libmpv` 模組，App 可以直接 `import Libmpv` 使用。改為具名例外，並加上存在檢查。
    3. 「WebHTV audio session option」誤判為 no。`strings | grep -qx` 在 `pipefail` 下，grep 提早結束會讓 producer 收到 SIGPIPE；本機以 `seq 1 200000 | grep -qx 5` 重現同樣的 no。改用不加 `-q` 的 `grep -x … >/dev/null`。同類的 API 檢查也一併改掉。
  - 經 PiP 成員改變的未定義符號（CoreFoundation、IOSurface、Metal、libplacebo 等）已列在報告中，並且都落在具名例外內。
- L3 第二次（run `47652590734`，開發分支 `59ac242a`）：**全部通過**。
  - compare 報告中所有項目都是 same。
  - 產物 `Libmpv.xcframework.zip` 為 3,590,630 bytes，sha256 `061db547d0308086a21a259a79cfe715df7aff0068dcad0acb006e896aa0f0e3`。這只是 Actions 產物，沒有發佈 release。
  - c1 的 L3 完成。
- `third_party/mpv-ios/MANIFEST.sha256` 不在本 guard 的範圍內，另以一個 commit 重新產生。原本就漏了 W-262 的 `buildscripts/0003-enable-vvc-decoder.patch` 與 `ffmpeg/0007-…bvc2…patch`，重新產生時一併補上。

## 8. c2 紀錄（2026-12-06，使用者授權「推送 ios-poc 並發佈 libmpv webhtv.3」）

- c2a：lock 的 `artifact.release_tag` 改為 `mpvkit-1.0.0-webhtv.3`（`3138a779`），連同 c1 一起 fast-forward 推到 `ios-poc`（`8adbe78a..3138a779`）。
- push 觸發 `ios-libmpv-build` run `47653633740`，成功並發佈 prerelease `mpvkit-1.0.0-webhtv.3`（target `3138a7793ef2d0b7a975718c8c2880b671247ee0`）。
  - 資產：`Libmpv.xcframework.zip` 3,590,733 bytes，sha256 `76f337841e288c444247935766046a2ed241d8cc7879777d50981695f403745b`。下載後重算的 sha256 與 build manifest 一致。
  - 兩個 slice 都含 `Headers/mpv/apple_pip.h`。
- c2b：`ios/Vendor/MPVKit/Package.swift` 的 `Libmpv` binaryTarget，與 lock 的 `artifact`（url、bytes、sha256、release_commit），改為指向 webhtv.3。App 程式未改，PiP 仍走舊的 SW 切換路徑，直到 c3。
- 驗證：L3 為 libmpv 本身的 CI（run `47653633740`）。App 使用新 libmpv 的編譯，要等下一次 App 建置才會驗證。
- 回復：把 Package.swift 與 lock 的 artifact 改回 webhtv.2（url `…/mpvkit-1.0.0-webhtv.2/…`，checksum `0125a94291320b6ee0c7d5730809c3871db7edc372dc8eb409979e63e28be1e8`）。webhtv.2 的 release 保留不動。

## 9. c3 實作紀錄（2026-12-06，使用者「繼續」）

### 9.1 流程（`ios/WebHTVApp/Sources/MPVEngine.swift`）

1. 開啟 PiP（`willStart`）：
   - 核對 `mpv_apple_pip_api_version() == 1`，以及 capabilities 含 `OFFSCREEN_WITHOUT_DRAWABLE`、`INLINE_RESTORE_NOTIFICATION`、`DIRECT_IOSURFACE` 或 `ASYNC_METAL_BLIT` 其一、像素格式 BGRA。
   - 註冊回呼，generation 加 1，`set_mode(DUAL_OUTPUT_WARMUP)`，再送出 `min(3, max_queued_targets)` 個 IOSurface target。
   - 每個 target 都是 pool 新取的 BGRA IOSurface（加上 `kCVPixelBufferMetalCompatibilityKey`）。回呼前一直由 App 持有。
2. 回呼（mpv 的 completion worker）：只複製 token、generation、status，轉到 renderer 自己的 queue。
   - READY：沿用既有的 `show()` 送進 `AVSampleBufferDisplayLayer`，再補送一個 target。
   - CANCELED：不補。
   - 其他狀態：記為失敗並補送。
3. 第一張畫面出現：蓋住 Metal（沿用 17H-3），再 `set_mode(OFFSCREEN_ONLY)`，讓 inline 不再要 drawable。
4. 關閉 PiP：
   - 前景：`set_mode(INLINE_ONLY)`。mpv 強制重畫 inline，並送一個 token 0 的 READY，收到後顯示 Metal，再 `disable_and_drain`。最多等 2 秒；顯示 Metal 另有原本「回到 active 後 1 秒」的保底。
   - 背景（從外部關掉視窗）：`vid=no` 後立即 drain，與舊路徑相同，由回前景的 observer 取回軌道。
5. 不切 `vo`。回前景時的 `vid=auto` 不會重建輸出：mpv `update_track_switch` 選到同一軌，`mp_switch_track_n` 在 `track == current` 時直接返回（`player/loadfile.c`，v0.41.0）。

### 9.2 退回舊的 SW 路徑（同一個 engine 內不再嘗試 GPU）

- API 或 capabilities 不符，或 `set_callback`／`set_mode` 失敗。
- 1.5 秒內沒有第一張畫面。
- 連續 8 個 target 沒有成功（READY 會歸零重算）。這涵蓋系統拒絕背景 GPU 工作的情況（E3）。

### 9.3 記錄（第二階段探針的替代）

- `[pip] mpv will start (gpu output first|refused)`
- `[pip] mpv gpu output, N targets` 或 `… unavailable (status, flags) diagnostic`
- `[pip] mpv gpu frame failed (status N)`，每段只記第一次。
- `[pip] mpv gpu output ended: N frames, M failed`
- `[pip] mpv gpu output … — software output from now on`

### 9.4 生命週期

- 回呼的 context 是 renderer（unretained）。core 在 `disable_and_drain` 回傳前一直強持有它。`shutdown()` 在 `mpv_terminate_destroy` 之前也會 drain。
- 快速來回切換時，新的視窗開啟前先 drain 上一個視窗殘留的 GPU 狀態。inline 恢復的通知只結束自己那個 generation。

### 9.5 驗證

- L3：通過。本環境沒有 Swift，以不發佈的 `ios16-compat-check.yml` 在開發分支編譯：run `47655271230`，commit `b60dbb62`，Xcode 26.6，Release／iphoneos，`BUILD SUCCEEDED`。`MPVEngine.swift` 沒有警告，12 個既有警告都在 `WebHTVApp.swift` 與 `PythonBoot.swift`。
- L5：需實機依 §6.3 驗收。

## 10. c3 實機結果與退回（2026-12-06）

- 0.1.136（137，`e42be309`）由使用者在 iPhone（iOS 26）實機錄影兩段（直向、點 App 圖示回來）。以 30 fps 逐格比對分析（每格與前 4 秒內的畫面比對相似度、亮度與畫面範圍），不是只看單張截圖：
  - 退背景前的一般播放：42 格全部前進。
  - 子母畫面（剛進背景）：前 0.4 秒每格前進，之後間隔拉長，約 1.5 秒後停住。
  - 子母畫面（背景較久）：影片完全不前進，只有 3 張舊畫面加黑畫面以約 30 Hz 輪替，且不斷跳回 0.1–1.2 秒前的畫面。
  - 回到 App：一段全黑 1.5 秒後，畫面靜止 4 秒以上（亮度變化 <0.1），聲音照常播放；另一段 0.4 秒後恢復。結束子母畫面的過程中，畫面先延伸到螢幕底部 0.4–1.4 秒才縮回。
- 判斷：E3 成立，iOS 在 App 進入背景約 1 秒後不再執行它的 GPU 工作。libmpv 仍回報 READY，緩衝區保留舊內容（畫過的是舊畫面、沒畫過的是黑畫面）。若只是解碼停住，畫面應停在同一張，不會輪替。§9.2 的退回條件依賴 RENDER_FAILED，因此從未觸發。
- 使用者決定（方案 A）：退回 c3 的 App 程式。`MPVEngine.swift` 還原為 `b61553cc` 的內容，回到 0.1.135 的 SW 切換路徑。c1、c2（webhtv.3 libmpv）保留，未使用 PiP API 時行為不變。
- 結論：在 iOS 上以背景 GPU 餵子母畫面不可行，第三階段終止。閃退改回第一階段（W-378a）處理；切換時的停頓源自背景不能使用 GPU，只能評估縮短。

## 11. W-378a 修正開啟子母畫面時的閃退（2026-12-06，使用者「A 然後修正閃退問題」）

- 依第 4 節第一階段實作，只改 `MPVMetalLayer`（`ios/WebHTVApp/Sources/MPVEngine.swift`）。
- 覆寫的屬性：依 MoltenVK v1.4.2 `MVKSwapchain::initCAMetalLayer` 與 `CAMetalLayer+MoltenVK.m` 在 iOS 上實際寫入的 10 個屬性：`drawableSize`、`device`、`pixelFormat`、`maximumDrawableCount`、`minificationFilter`、`magnificationFilter`、`contentsGravity`、`framebufferOnly`、`opaque`、`colorspace`。
  - `displaySyncEnabledMVK`、`wantsExtendedDynamicRangeContentMVK` 在 iOS 是空操作；`setHDRMetadataEXT` 的 `EDRMetadata` 只在 macOS（`#if MVK_MACOS`）。
- 行為：
  1. 在主執行緒：照常寫入。
  2. 在背景執行緒、值與目前相同：略過，不開 transaction。
  3. 在背景執行緒、值不同：派到主執行緒寫入並等待，最多 100 ms。逾時則在原執行緒寫入（與修正前相同），並記 `[playback] mpv layer write made off the main thread (main busy)`。同一筆寫入以 claim 保證只做一次，避免逾時後主執行緒再寫入舊值。
  4. `drawableSize` ≤1 照舊丟棄（mpv PR 13651）。
- 死結評估：主執行緒不會同步等待 mpv。`MPVEngine.swift` 內的 `.sync` 只用在 renderer 自己的 queue，而且是由 core queue 呼叫。`vo` 的設定都在 core queue 以 async 發出。逾時退回確保 mpv 不會卡住。
- 驗證：
  - L3：通過。不發佈的 `ios16-compat-check` run `47660009924`（commit `3f705f73`），`BUILD SUCCEEDED`，`MPVEngine.swift` 沒有警告。
  - L5（實機）：MPV 播放中退到背景開子母畫面 20 次以上不閃退；前景與背景來回切換 20 次不閃退；旋轉與結束子母畫面後畫面正常；log 中沒有或很少出現 `main busy`。
- 回復：`git revert`。

## 12. W-378a2：0.1.138 仍閃退（2026-12-06，使用者回報同一個堆疊）

- 問題：0.1.138（139）開啟子母畫面仍閃退，堆疊與修正前相同（`_pthread_start` 執行緒結束 → QuartzCore commit → `UIView layoutSublayersOfLayer` → CoreAutoLayout 例外）。
- 原因（L1，MoltenVK v1.4.2 原始碼）：
  1. `MVKQueuePresentSurfaceSubmission`（`MVKQueue.mm:846`）每次 present 都呼叫 `MVKSwapchain::setLayerNeedsDisplay`，對 layer 執行 `setNeedsDisplay`（或 `setNeedsDisplayInRect:`）。它在呼叫 `vkQueuePresentKHR` 的執行緒上，也就是 mpv 的 VO 執行緒。
  2. W-378a 只攔截 `initCAMetalLayer` 的 10 個屬性，沒有攔截這個呼叫。VO 執行緒從第一幀起就帶著未提交的隱含 transaction，在切換 `vo` 時結束並提交，與 W-378a 之前相同。
  3. 次要缺口：100 ms 逾時後在原執行緒寫入，會重新打開同一種 transaction。
- 修正（`MPVMetalLayer`）：
  1. 覆寫 `setNeedsDisplay()` 與 `setNeedsDisplay(_:)`：只在主執行緒呼叫 `super`，背景執行緒直接略過。Metal layer 的畫面來自 present 的 drawable，不經 `display`；修正前這個標記在 VO 結束前也從未提交，略過不改變播放中的畫面。
  2. 屬性寫入改為 `DispatchQueue.main.sync`，移除逾時與原地寫入，刪除 `MainThreadLayerWrite`。
- 死結評估：主執行緒不同步等待 mpv。所有 `mpv_*` 呼叫都在 `mpv.engine` queue 以 async 發出；`mpv_initialize` 在主執行緒，但沒有 `force-window`，此時不建立 VO。主執行緒繁忙只會延後 VO 初始化，不會卡死。
- 不採用：將 mpv 改畫在獨立子 layer（網路上另一個 iOS mpv 專案的做法）。背景執行緒的隱含 transaction 提交時仍會走整個視窗的 layer tree，無法排除 UIKit 版面在背景執行緒執行；從源頭不開 transaction 才能完整阻斷。
- 驗證：
  - L3：通過。不發佈的 `ios16-compat-check` run `47663967370`（commit `93817c3f`），`BUILD SUCCEEDED`，`MPVEngine.swift` 沒有警告。
  - L5（實機）：同第 11 節。
- 回復：`git revert`。

## Recovery anchor

- 狀態：c1、c2 保留；c3 已退回並發佈 0.1.137（138）；W-378a 已發佈 0.1.138（139），實機仍閃退；W-378a2 L3 通過，使用者授權「推送發佈」0.1.139（140）。
- 下一步：使用者實機驗收（L5，標準見第 11 節）。
