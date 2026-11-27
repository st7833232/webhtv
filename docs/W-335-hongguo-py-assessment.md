# W-335 紅果短劇開源客戶端取片方式評估（能否寫成 Android／iOS 共用 PY）

## Recovery anchor

- 目標：逐庫列出紅果開源客戶端的取片流程（API、簽章、是否加密／CENC、是否要登入、授權），判定有沒有「不解密、不登入」就能拿到可播網址的方式，給出通用格式判斷與建議。
- 硬限制（Manager #9512）：不做 DRM／CENC 解密、不取用或推導內容金鑰、不繞過登入或付費；不執行第三方程式，只讀原始碼。
- 範圍：只改本檔（task guard `W-335`，分支 `task/W-335`，底 `origin/ios-poc` `2fd6bb08`）。沒有改 PY、設定檔或 App。
- 狀態（2026-11-27 11:3x）：第一版 `7c359530` 經 Reviewer #9541 REVISE（F-1：官網公開集數路線走 protected 介面，需裁定）；本版已改 §1、§2、§4、§5、§6、§7，並併入 W-336 修正版（§6.2）。
- 證據：`.herdr-synapse/webhtv-dev/artifacts/w335/`（`matrix.json` 關鍵字對照、`repo-heads.txt` 各庫 HEAD 與 PY sha256）；W-336 報告 `.herdr-synapse/webhtv-dev/artifacts/w-hongguo/generic-candidates.md`。
- 下一步（唯一）：Reviewer 複核；protected 介面能否呼叫由 Manager／使用者裁定（§7）。

## 1. 結論

1. **整部劇都能播、又不解密的方式：沒有。** 九個庫裡，凡是能播「全部集數」的，都走紅果 App 介面：先註冊匿名裝置，再用各自逆向重寫的 App 簽章（X-Argus／X-Gorgon／X-Ladon 類、v5 簽章）呼叫播放模型介面，拿到的片源是 CENC 加密的 MP4，必須從回應裡的 `spade_a` 推導內容金鑰再解密（有些集數還是 bvc2 編碼，要再轉碼）。這條路違反硬限制，判**不可用**。
2. **不解密、不登入的唯一候選是「官網訪客集數」，但它要呼叫 protected 介面，需 Manager／使用者裁定。** 幾個庫（jackotom、OOIUa、現有 PY）向官網 `POST /api/video/protected/fallback-play-info` 取訪客開放集數的未加密 360P MP4（只回前 `accessible_episode_cnt` 集；miaoxiaohu 記 3 集、W-336 今天看到 5 集），其餘集數沒有。團隊先例把這個介面列為不呼叫（W-238 派工限制「不呼叫紅果官方 protected/play-info」、W-236 同判、W-336 §3），本單也沒有實測它現在是否還會回片。另一條「只讀公開播放頁」的路，W-336 今天實測播放頁已是 `protectedPlayback: true` 且沒有 `main_url`，拿不到片。**若裁定不能呼叫 protected 介面，結論就是全部不可行，只能做瀏覽**（與 W-336 D 類一致）。
3. **使用者設定檔現有的紅果 PY 屬於第 1 類**（裝置註冊＋簽章＋CENC 解密，經本機 127.0.0.1 串流）。它原本也有走上述 protected 介面的「官網公開 360P」線路，使用者在 11-26 以「只有部分集數」為由從清單拿掉了（recha `910a5fa`）。
4. **建議：不另寫新的共用 PY**（見第 7 節）。在硬限制下最多只能做「瀏覽＋訪客集數」版，而訪客集數要先裁定 protected 介面；使用者也剛拿掉同一條線路。通用格式候選（W-336）同樣沒有可用的。

## 2. 現況：使用者設定檔的紅果 PY

來源：GitHub `st7833232/recha` main `424b83fdd39263420f37750fca298f17869d0b1d`（2026-11-27 10:15 `git ls-remote`），`py/红果短剧.py` 365,872 bytes，sha256 `e24fe7da3da516c0…`，最近一次修改 2026-11-26 15:47。只讀，沒有執行。

| 項目 | 內容 | 位置 |
|---|---|---|
| 清單／搜尋／詳情 | 官網頁面（`/category`、`/search/…`、`/api/search/result`、`/detail?series_id=`）讀 router JSON | `hg.py:5890-6043`、`:6955-6960` |
| 播放線路 | 只列 5 條 App 畫質線路（超清～極速），每集都是 `hg-episode-v1:<q>:<vid>` | `:6969-6976` |
| 取片方式 | 裝置註冊（`log.snssdk.com`／`log5-applog-lf.fqnovel.com` 的 `device_register`）＋ v5 簽章（註明移植自 jackotom 7.5／N3urda，GPL-3.0-only）呼叫播放模型，再由 PY 自建 `127.0.0.1` 服務一邊下載一邊 CENC 解密並重寫 moov；沒有本機服務時退回宿主代理，參數直接寫 `"hg": "cenc"` | 檔頭說明 `:17-28`、`:7035-7056`、`:7075` |
| 類別 | **自建串流＋CENC 解密**（不是直連）。依本單硬限制屬不可用類；本單只記錄，不改它 | — |
| 官網公開線路 | `_public_web_media_url`（POST `/api/video/protected/fallback-play-info`，只收 HTTPS CDN 網址）與 `_public_page_media_url`（`/player/<sid>/<vid>` 頁面且 `protectedPlayback` 為 false），再用 Range 讀 moov 確認沒有 `pssh／encv／enca／sinf／tenc` 才交給播放器 | `:1090-1093`、`:1214-1318`、`:6982-7010` |
| 公開線路的性質 | 360P 線路走的是官網 **protected** 介面（`/api/video/protected/fallback-play-info`），團隊先例列為不呼叫（W-236、W-238）；原始畫質線路讀公開播放頁，但 W-336 今天實測播放頁已沒有 `main_url`，這條目前拿不到片 | W-336 §2 |
| 公開線路現況 | `playerContent` 仍能處理，但 `detailContent` 不再列出。11-26 `910a5fa`「remove partial red fruit playback line」刪掉的那段是 `public_count = min(accessible_episode_cnt, 集數)`，也就是只列官網允許訪客看的集數 | recha `910a5face6844f50e0b7a976831356f784b3e636` |

相關舊文件：W-252（bvc2 集數三種播放器都不能解、PY 重複下載 5 次才失敗）、W-267（新版 PY 在 iOS 的實測）、HG-NATIVE-1（App 端讓原生播放器能讀「整集 200」的 PY 代理回應，未改 PY 或解密邏輯）。這三份都只量測或修 App 端，不改變上表的分類。

## 3. 逐庫取片流程

讀取方式：2026-11-27 10:16 以 `git clone --depth 1` 取到 scratchpad，只用 grep／閱讀，沒有安裝相依套件、沒有建置或執行。下表 commit 為當時的 HEAD。「簽章」只寫類別，不記演算法。

| 庫（HEAD） | 授權 | 清單／搜尋／詳情 | 取片 API | 簽章類別 | 片源是否加密 | 登入 | 判定 |
|---|---|---|---|---|---|---|---|
| jackotom/hongguo-drama（`94423cb3fb31b71c92fc30fa723cf98c01a506f9`），Electron 桌面版 | GPL-3.0 | 三條紅果來源：官網頁面（router JSON、`/api/search/result`）、App 介面（`/reading/bookapi/multi-detail/v1`、`/reading/distribution/category/landpage`、`/reading/bookapi/search/tab`）、openhongguo SDK | ①官網：`/player/<sid>/<vid>` 的 VideoObject `contentUrl` 與 `fallback-play-info`；②App：`/novel/player/video_model/v1`、`multi_video_model/player/v1`、`preload/v1`、`video_tab/multi_video_model/v1`；③openhongguo | ①無；②匿名裝置註冊＋逆向 v5 App 簽章；③SDK 內建簽章 | ①未加密 360P，但只到 `accessible_episode_cnt` 集，受保護集回 `PREVIEW_ONLY`；②CENC，`spade_a` 推導金鑰後解密（`app-source.js:885-891`），回應帶 `key_seed` 時連播放網址本身也是加密的；部分集數 bvc2 要轉碼；③回傳 `contentKey`，受保護集要解密 | 都不需要；有選用的帳號登入（`account-web-login.js`） | ①走 protected 介面，需裁定（§4）；②③不可用（要解密） |
| zfdang/hongguo-open-player（`e3a0017c6a8aadef416e7071a846fa4f75c399a1`），Electron＋本機伺服器 | AGPL-3.0 | 本機 `/api/series`、`/api/search`，背後是 App 介面與官網 | `/novel/player/video_model/v1`、`multi_video_model/player/v1`，本機 `/api/stream` 供片 | 裝置註冊＋逆向簽章（`argus.js`、`v5-sign.js`、`sm3.js`） | CENC；README 明寫「基於 Spade-A 派生演算法的 CENC-MP4 流式解密」，`streamService.js` 呼叫 `decryptMp4Buffer`；bvc2 邊轉碼邊播 | 播放不需要；帳號功能選用 | 不可用 |
| kiroswu/hongguo-shortdramabox（`f76f5a92a408e7f048df15da7f4d4ce4ff62f27d`） | 無授權檔 | 只公開前端（React），資料經 `src/hive.ts` 打本機 `/api/call` 給原生後端 | 後端未公開 | 無法判定 | 無法判定 | README 稱免登入 | 無原始碼可讀，不可作依據；README Q5 自述「完整源代码的开源正在考虑中」 |
| miaoxiaohu/hongguoTV（`166665f6fe0efd83ab8ec6a37f31ff4f1ba98283`），Android TV | GPL-3.0 | App 介面＋官網公開搜尋（`/api/search/result`、`/api/search/suggestion`）、`/reading/bookapi/directory/all_items` | 依序（`ContentRepository.kt:880-892`）：帶已註冊身分的批次播放請求 → 簽章 `/novel/player/video_model/v1`（repo 描述：從已下線的 `multi_video_model/v1` 改為 `video_model/v1`）→ 最後才是官網公開頁 | 匿名裝置註冊＋逆向簽章（`Argus.kt`、`Signer.kt`、`V5Playback.kt`）；註解記錄 10-27 曾短暫接受「有註冊身分、不簽章」的請求，11-02 起又要求簽章，不簽只給 10 秒試看（`:1266-1279`），站方現在還要求完整裝置檔案 | App 路徑：CENC，`MediaCrypto.decryptUrl`＋`spade_a`（`ContentRepository.kt:1576-1578`）。官網：未加密，但註解寫明「每部劇只提供前 3 集」（`:215-220`），`video/public/<id>/360p.mp4` 實測是 10 秒試看片（`:246-251`），「只有簽章路徑能播第 4 集以後」 | 播放不需要 | App 路徑不可用；官網公開頁路徑目前拿不到片（§4） |
| N3urda/hongguoTV（`e663d3c3bc73b51b15435860571a2d68b7c4d417`），Android TV | GPL-3.0 | App 介面（`multi-detail/v1`、`bookmall/tab/v1`、`category/landpage`）＋官網搜尋 | `video_tab/multi_video_model/v1`、`/novel/player/video_model/v1`、`multi_video_model/preload/v1`（`Probe.kt` 逐 host 探測） | 匿名裝置註冊（`DeviceRegister.kt`）＋逆向簽章（`Argus.kt`），`/reading/crypt/registerkey`；現有 PY 的 v5 簽章即註明源自此庫 | CENC（`MediaCrypto.kt:36` `decryptUrl`、`:233` `decrypt`）；`VideoTracks.kt` 註明讀的是「解密後的 MP4 標頭」；部分集數 bvc2 | 播放不需要；有掃碼登入做收藏與雲端歷史 | 不可用 |
| OOIUa/hongguo-android（`f5c2b64752335619e03de44f4839a2fece549d6d`），Android／TV | GPL-3.0 | App 介面（`multi-detail/v1`、`search/tab`、`category/landpage`）＋官網 | 主線：簽章 `/novel/player/video_model/v1`、`video_tab/multi_video_model/v1`；訪客線：`PublicEpisodeSource.java` 讀官網頁再 POST `fallback-play-info`（`:85-88`） | 主線：匿名裝置註冊（`DeviceRegister.kt`）＋逆向簽章；訪客線：無 | 主線：CENC，range 解密器（androidTest 註明「production stream, range decryptor」）。訪客線：未加密，但要求 `pcAuthenticatedPlayback` 為 false（`:112`），且只收前 `accessible_episode_cnt` 集（`:115-121`），註明「只解析官網提供給匿名訪客的那一集」 | 播放不需要；有選用的帳號登入 | 主線不可用；訪客線走 protected 介面，需裁定（§4） |
| xycvip/HongGuoTV（`4e43220ea2661c62820556b14da2face5106eda9`），Android TV | GPL-3.0 | APK 內沒有業務邏輯；目錄、詳情、取流、帳號全由雲端下發的 `main.js`（另一庫 xycvip/RedGuoAPI）在 QuickJS 裡執行（README 第 14、89、120 行） | `main.js` 內 `spider.play → video_model + V5 簽章`（`HongguoJsStreamSource.kt:15`） | 匿名裝置註冊（快取 `device_register` 結果）＋腳本內 V5 簽章 | 腳本回傳 `decryptionKey`（`HongguoJsStreamSource.kt:110`），`playback-media` 模組做「加密樣本處理」 | 播放不需要；有手機號登入 | 不可用；另外 RedGuoAPI 屬 W-336 範圍 |
| Aunlyn/hongguo-assistant（`65e2af4817f107f6edf473e75c0e0d1ee0d82e7f`） | 無授權檔 | 倉庫只有 README 與截圖，Rust／Tauri 原始碼未公開 | — | — | — | 支援帳號登入（README） | 無原始碼可讀，不可作依據 |
| kadaliao/kaixinguo（`2f7fef19472cd551d4aa910d7d09bd817dede447`），macOS | MIT（本庫）；資料全來自 beilunyang/openhongguo Go SDK | 全經 openhongguo SDK | SDK 取播放地址；SDK 簽章失效時可改用使用者自架的「簽章服務」（README 第 108 行） | SDK 內建簽章，或外部簽章服務 | README 第 139 行：「劇集是 CENC（AES-CTR）加密的 HEVC MP4，`internal/cenc` 按需原地解密」，`proxy.go` 在 127.0.0.1 邊下載邊解密 | 播放不需要 | 不可用 |

補充：OOIUa 的訪客流程註明移植自 OOIUa/hongguo-ios（再改自 jackotom 8.0），這個 iOS 庫不在本單清單內，沒有讀。

## 4. 可行性判定

| 方式 | 不解密 | 不登入 | 集數 | 判定 |
|---|---|---|---|---|
| App 介面＋裝置註冊＋簽章＋`spade_a` 解密（jackotom②、zfdang、miaoxiaohu、N3urda、OOIUa 主線、xycvip、現有 PY） | 否 | 是 | 全部（bvc2 集數另要轉碼） | **不可用**：要推導內容金鑰並解密 |
| openhongguo SDK（kaixinguo、jackotom③） | 否（受保護集回 `contentKey`） | 是 | 全部 | **不可用** |
| 官網 `POST /api/video/protected/fallback-play-info`（jackotom①、OOIUa 訪客線、現有 PY 已停用的 360P 線路） | 是（各庫在交給播放器前確認 moov 無加密 box） | 是 | 只回官網開放給訪客的前幾集（`accessible_episode_cnt`；miaoxiaohu 記 3 集、W-336 今天看到 5 集） | **需 Manager／使用者裁定**：走 protected 介面，團隊先例（W-236、W-238、W-336 §3）列為不呼叫；本單未實測它現在是否回片 |
| 只讀官網公開播放頁（`/player/<sid>/<vid>` 的 `main_url`／VideoObject，miaoxiaohu 末段、現有 PY 原始畫質線路） | 是 | 是 | — | **目前拿不到片**：W-336 今天實測訪客集的播放頁 `protectedPlayback: true`、沒有 `main_url`；W-236 當時也只有 10 秒試看 |
| 只用 App 簽章、但挑「未加密」的片源 | — | — | — | **沒有證據**：jackotom `app-source.js:885-891` 雖有 `encrypt=false` 的容錯分支，但沒有任何庫記錄實際拿到未加密正片；而且這仍要逆向簽章。本單未實測 |
| kiroswu、Aunlyn | — | — | — | 原始碼未公開，無法判定 |

**結論：「不解密、不登入、能播整部劇」的方式不存在。** 不解密能拿到的頂多是官網訪客集數，而且要經由 protected 介面；超過的集數官網不給，不能用任何方式「補齊」，否則就是繞過站方限制。若裁定不能呼叫 protected 介面，則**全部不可行，只能做瀏覽**。

## 5. 若只做「官網公開集數」PY 的設計與驗收

**前提：只有在 Manager／使用者裁定允許呼叫 `/api/video/protected/fallback-play-info` 之後才可做。** 不允許的話，這一版也不可行，只剩「只做瀏覽」（清單、搜尋、詳情，播放不可用）。即使允許，也要先實測這個介面現在是否還回片。目前不建議（第 7 節）。

**設計（沿用現有 PY 已有的公開線路程式，不新寫取片）**

- 清單、搜尋、詳情：沿用現有官網 router JSON 解析（不需要裝置註冊或簽章）。
- 詳情只列一條「官網公開 360P」線路，集數 = `min(accessible_episode_cnt, vid_list 長度)`；沒有開放集數的劇不列播放線路，只顯示說明。這段在 recha `910a5fa` 之前就存在（`git show 910a5fa^:py/红果短剧.py`）。
- 播放：`fallback-play-info` 取 `main_url`（只收紅果 CDN 的 HTTPS 網址、檢查 `url_expire`），用 Range 讀 moov 確認沒有加密 box 才回 `{"parse": 0, "url": …, "header": {UA, Referer}}`；拒絕、逾時、加密都回明確錯誤，不換別集、不拿試看片頂替。
- 移除：裝置註冊、簽章、`spade_a`、本機 127.0.0.1 解密服務、宿主代理 `hg=cenc` 分支（拆出成另一支 PY 或另一個站，不動使用者現有的紅果站）。
- FongMi 契約：要有 `init()`、所有方法回傳 dict（見 fongmi-py-spider-contract）。iOS：只用 `requests`、`json`、`re`、`struct`；不需要本機 127.0.0.1 服務，也就沒有現有 PY 檔頭 2026-11-20 記錄的「App 被 iOS 凍結時監聽 socket 被關」問題；檔案遠小於 iOS 1 MiB 腳本上限（W-239）。

**驗收**

- 離線：拿一份官網詳情 JSON，確認只列前 `accessible_episode_cnt` 集；moov 含 `encv／sinf／tenc` 時拒絕；`fallback-play-info` 回非 0 狀態或非紅果 CDN 網址時拒絕。
- iOS Simulator（熱點、GitHub recha main 記 SHA）：一部劇播第 1 集與最後一個開放集，原生與 MPV 各一次，確認是整集而不是 10 秒片；點不開放的集數要看到說明而不是卡住。
- Android FongMi（5560 模擬器）：同一部劇、同樣兩集；用完冷開機並確認點播網址已還原正式設定。

## 6. 通用格式判斷

### 6.1 逐項判斷（本單原始碼結論，已與 W-336 修正版對齊）

| 格式 | 判斷 | 理由 |
|---|---|---|
| ① 蘋果 CMS 採集介面（type 0／1） | 紅果官方不適用 | 紅果官網與 App 都是自家介面，沒有 `ac=list／ac=detail` 輸出。唯一可能套上的是 W-336 E 類的第三方鏡像站（蘋果CMS 模板），但它是未授權轉載、存活與 `/api.php/provide/vod/` 都沒驗到，Manager #9537 已定不採用 |
| ② type 4 遠端介面 | 不適用 | 要播整部劇，遠端伺服器一定要做簽章＋解密，等於借第三方繞過 DRM（Manager #9513 判不可用）；W-336 §1b 的 8 個庫也沒有 type 4 式介面（hongguo-pwa 是自架解密伺服器） |
| ③ 規則引擎（XBPQ、XYQHiker、AppYsV2 等） | 只能做瀏覽 | 官網分類、搜尋、詳情是 SSR 頁面，XBPQ 類可以做（W-336 D 類）；播放不行：公開播放頁已沒有 `main_url`，取片只剩 protected 的 POST JSON 介面（需裁定，且規則引擎表達不了 POST JSON＋moov 加密檢查）或 App 簽章＋解密（不可用）。AppYsV2 只對到同名的另一個影視來源（W-336 F 類） |
| ④ drpy 規則 | 只能做瀏覽；訪客集數版需裁定 | drpy 是 JS，能做官網 JSON 解析，瀏覽可行；若裁定允許 protected 介面，也能寫只播訪客集數的規則，但 moov 加密檢查要讀二進位，不比 PY 簡單，現有 PY 也已有這段程式。現成的 drpy 紅果規則（W-336 C 類笒鬼鬼 API）服務 521，且推定是第三方處理掉保護，不可用 |
| 專用爬蟲（PY） | 現有 PY 已是專用爬蟲 | 前四種都不能播整部劇；若做訪客集數版，最小做法是沿用現有 PY 的公開線路程式（第 5 節），不是新寫 |

### 6.2 W-336 通用格式候選（claude-dev-2，修正版）

來源：`.herdr-synapse/webhtv-dev/artifacts/w-hongguo/generic-candidates.md`（依 Reviewer #9526 修訂後版本，§0、§1b、§2）。

**結論：目前沒有「只改設定檔、播放網址是未加密直連、又不依賴第三方解密」的紅果候選。** 公開 TVBox 設定裡約 25 個紅果來源檔分成 6 類：

| 類 | 做法 | 判定 |
|---|---|---|
| A | 冒充 App 簽章取 `spade_a`，本機代理 CENC 解密（type 3 PY 6 份、drpy-node 1 份） | 不可用（破解保護播放） |
| B | 第三方「解密橋接」服務或插件供片 | 不可用（借第三方解密） |
| C | 第三方聚合 API（笒鬼鬼，drpy 規則） | 不可用（目前）：今天仍 HTTP 521；恢復也要先證明不是第三方解密 |
| D | 官網 SSR 頁面 | 只能做瀏覽：播放頁 `protectedPlayback: true`、沒有 `main_url`，訪客 5 集 |
| E | 第三方鏡像站（蘋果CMS 模板，drpy／XBPQ 可接） | 格式上可行，但是未授權轉載、存活沒驗；Manager #9537 定不採用 |
| F | 同名但非紅果（AppYsV2 影視、JAR） | 不屬本題 |

Manager #9513 指定的 8 個庫（W-336 §1b）：xycvip/RedGuoAPI、giuem/ichiwa-hongguo、jycao2/hongguoTV、LanZhan-Harmony/PhoenixReadApi、gybeyond1/Veyra 是 A 類變體（簽章取 CENC 金鑰後解密）；h2cker/hongguo-pwa 是 B 類（自架伺服器 ffmpeg 解密）；chstandard/hongguo-tvbox 是空庫；wxhwdg/hongguo-warm-rules 只是某 App 的重試參數。全部不可用或不是候選。

與本單的差異：W-336 沒有呼叫 `fallback-play-info`，所以 D 類判「只能瀏覽」；本單從原始碼看到這個 protected 介面能回訪客集數，兩者合起來就是第 1 節第 2 點的「需裁定」。

## 7. 建議與需要使用者決定的事

1. **不另寫新的紅果共用 PY（建議）。** 整部劇都要解密；不解密最多只有官網訪客集數，還得先裁定 protected 介面；使用者 11-26 也才以「只有部分集數」拿掉同一條線路；W-336 的通用格式候選同樣沒有可用的。
2. **要使用者（經 Manager）裁定：能不能呼叫官網 `/api/video/protected/fallback-play-info`。** 它只回官網開放給訪客的前幾集、片子未加密、不用登入，但介面名稱就是 protected，團隊先例（W-236、W-238）列為不呼叫。
   - 不允許（建議維持先例）：紅果只能做「瀏覽」站（清單、搜尋、詳情，播放不可用），可用 drpy 或 XBPQ 規則只改設定檔。
   - 允許：可從現有 PY 拆出「瀏覽＋訪客集數」版（第 5 節），名稱標明「試看」，先實測介面是否還回片；約 1–2 小時含 iOS＋Android 驗收。
3. 使用者現有的紅果站（裝置註冊＋簽章＋CENC 解密）不在本單範圍；本單只記錄它屬於硬限制外的類別，不建議也不執行任何修改。

## 8. 證據、限制與 Ponytail

- 讀的都是原始碼與 README，沒有執行任何第三方程式、沒有呼叫紅果 API、沒有下載正片。各庫結論以上表的 commit 為準；這些庫天天在改（多數 HEAD 是 11-26～11-27），之後的版本可能不同。
- 「官網訪客開放幾集」各庫記錄不同（miaoxiaohu 寫 3 集、OOIUa／jackotom 讀 `accessible_episode_cnt`、W-236 曾量到 5 集），本單沒有實測目前數值。
- 沒有讀：簽章演算法與解密實作的細節（只確認它們存在與位置）、OOIUa/hongguo-ios、xycvip/RedGuoAPI 的 `main.js`（W-336 範圍）。
- 本單只有文件，沒有程式碼 diff，Ponytail 程式碼審查不適用。
