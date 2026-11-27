# W-335 紅果短劇開源客戶端取片方式評估（能否寫成 Android／iOS 共用 PY）

## Recovery anchor

- 目標：逐庫列出紅果開源客戶端的取片流程（API、簽章、是否加密／CENC、是否要登入、授權），判定有沒有「不解密、不登入」就能拿到可播網址的方式，給出通用格式判斷與建議。
- 硬限制（Manager #9512）：不做 DRM／CENC 解密、不取用或推導內容金鑰、不繞過登入或付費；不執行第三方程式，只讀原始碼。
- 範圍：只改本檔（task guard `W-335`，分支 `task/W-335`，底 `origin/ios-poc` `2fd6bb08`）。沒有改 PY、設定檔或 App。
- 狀態（2026-11-27 10:4x）：九個庫已讀完，結論已寫；第 6 節的 W-336 結果待 claude-dev-2 交付後併入。
- 證據：`.herdr-synapse/webhtv-dev/artifacts/w335/`（`matrix.json` 關鍵字對照、`repo-heads.txt` 各庫 HEAD 與 PY sha256）。
- 下一步（唯一）：Reviewer 審查；W-336 交付後補第 6.2 節。

## 1. 結論

1. **整部劇都能播、又不解密的方式：沒有。** 九個庫裡，凡是能播「全部集數」的，都走紅果 App 介面：先註冊匿名裝置，再用各自逆向重寫的 App 簽章（X-Argus／X-Gorgon／X-Ladon 類、v5 簽章）呼叫播放模型介面，拿到的片源是 CENC 加密的 MP4，必須從回應裡的 `spade_a` 推導內容金鑰再解密（有些集數還是 bvc2 編碼，要再轉碼）。這條路違反硬限制，判**不可用**。
2. **不解密、不登入能拿到的只有「官網公開集數」。** 官網 `hongguoduanju.com` 對訪客提供每部劇前幾集的未加密 360P MP4（各庫記錄為前 3 集，或官網回傳的 `accessible_episode_cnt` 集；W-236 曾量到訪客 5 集），其餘集數官網標成受保護（`protectedPlayback`），只給 10 秒試看。這條路合規但**只能播部分集數**。
3. **使用者設定檔現有的紅果 PY 屬於第 1 類**（裝置註冊＋簽章＋CENC 解密，經本機 127.0.0.1 串流）。它原本也有「官網公開 360P」線路，使用者在 11-26 以「只有部分集數」為由從清單拿掉了（recha `910a5fa`）。
4. **建議：不另寫新的共用 PY**（見第 7 節）。在硬限制下能寫的只有「官網公開集數」版，而使用者剛拿掉的正是這一條；它的程式還留在現有 PY 裡，要恢復也不必新寫。

## 2. 現況：使用者設定檔的紅果 PY

來源：GitHub `st7833232/recha` main `424b83fdd39263420f37750fca298f17869d0b1d`（2026-11-27 10:15 `git ls-remote`），`py/红果短剧.py` 365,872 bytes，sha256 `e24fe7da3da516c0…`，最近一次修改 2026-11-26 15:47。只讀，沒有執行。

| 項目 | 內容 | 位置 |
|---|---|---|
| 清單／搜尋／詳情 | 官網頁面（`/category`、`/search/…`、`/api/search/result`、`/detail?series_id=`）讀 router JSON | `hg.py:5890-6043`、`:6955-6960` |
| 播放線路 | 只列 5 條 App 畫質線路（超清～極速），每集都是 `hg-episode-v1:<q>:<vid>` | `:6969-6976` |
| 取片方式 | 裝置註冊（`log.snssdk.com`／`log5-applog-lf.fqnovel.com` 的 `device_register`）＋ v5 簽章（註明移植自 jackotom 7.5／N3urda，GPL-3.0-only）呼叫播放模型，再由 PY 自建 `127.0.0.1` 服務一邊下載一邊 CENC 解密並重寫 moov；沒有本機服務時退回宿主代理，參數直接寫 `"hg": "cenc"` | 檔頭說明 `:17-28`、`:7035-7056`、`:7075` |
| 類別 | **自建串流＋CENC 解密**（不是直連）。依本單硬限制屬不可用類；本單只記錄，不改它 | — |
| 官網公開線路 | `_public_web_media_url`（POST `/api/video/protected/fallback-play-info`，只收 HTTPS CDN 網址）與 `_public_page_media_url`（`/player/<sid>/<vid>` 頁面且 `protectedPlayback` 為 false），再用 Range 讀 moov 確認沒有 `pssh／encv／enca／sinf／tenc` 才交給播放器 | `:1090-1093`、`:1214-1318`、`:6982-7010` |
| 公開線路現況 | `playerContent` 仍能處理，但 `detailContent` 不再列出。11-26 `910a5fa`「remove partial red fruit playback line」刪掉的那段是 `public_count = min(accessible_episode_cnt, 集數)`，也就是只列官網允許訪客看的集數 | recha `910a5face6844f50e0b7a976831356f784b3e636` |

相關舊文件：W-252（bvc2 集數三種播放器都不能解、PY 重複下載 5 次才失敗）、W-267（新版 PY 在 iOS 的實測）、HG-NATIVE-1（App 端讓原生播放器能讀「整集 200」的 PY 代理回應，未改 PY 或解密邏輯）。這三份都只量測或修 App 端，不改變上表的分類。

## 3. 逐庫取片流程

讀取方式：2026-11-27 10:16 以 `git clone --depth 1` 取到 scratchpad，只用 grep／閱讀，沒有安裝相依套件、沒有建置或執行。下表 commit 為當時的 HEAD。「簽章」只寫類別，不記演算法。

| 庫（HEAD） | 授權 | 清單／搜尋／詳情 | 取片 API | 簽章類別 | 片源是否加密 | 登入 | 判定 |
|---|---|---|---|---|---|---|---|
| jackotom/hongguo-drama（`94423cb3fb31b71c92fc30fa723cf98c01a506f9`），Electron 桌面版 | GPL-3.0 | 三條紅果來源：官網頁面（router JSON、`/api/search/result`）、App 介面（`/reading/bookapi/multi-detail/v1`、`/reading/distribution/category/landpage`、`/reading/bookapi/search/tab`）、openhongguo SDK | ①官網：`/player/<sid>/<vid>` 的 VideoObject `contentUrl` 與 `fallback-play-info`；②App：`/novel/player/video_model/v1`、`multi_video_model/player/v1`、`preload/v1`、`video_tab/multi_video_model/v1`；③openhongguo | ①無；②匿名裝置註冊＋逆向 v5 App 簽章；③SDK 內建簽章 | ①未加密 360P，但只到 `accessible_episode_cnt` 集，受保護集回 `PREVIEW_ONLY`；②CENC，`spade_a` 推導金鑰後解密（`app-source.js:885-891`），回應帶 `key_seed` 時連播放網址本身也是加密的；部分集數 bvc2 要轉碼；③回傳 `contentKey`，受保護集要解密 | 都不需要；有選用的帳號登入（`account-web-login.js`） | ①可用但只限部分集數；②③不可用（要解密） |
| zfdang/hongguo-open-player（`e3a0017c6a8aadef416e7071a846fa4f75c399a1`），Electron＋本機伺服器 | AGPL-3.0 | 本機 `/api/series`、`/api/search`，背後是 App 介面與官網 | `/novel/player/video_model/v1`、`multi_video_model/player/v1`，本機 `/api/stream` 供片 | 裝置註冊＋逆向簽章（`argus.js`、`v5-sign.js`、`sm3.js`） | CENC；README 明寫「基於 Spade-A 派生演算法的 CENC-MP4 流式解密」，`streamService.js` 呼叫 `decryptMp4Buffer`；bvc2 邊轉碼邊播 | 播放不需要；帳號功能選用 | 不可用 |
| kiroswu/hongguo-shortdramabox（`f76f5a92a408e7f048df15da7f4d4ce4ff62f27d`） | 無授權檔 | 只公開前端（React），資料經 `src/hive.ts` 打本機 `/api/call` 給原生後端 | 後端未公開 | 無法判定 | 無法判定 | README 稱免登入 | 無原始碼可讀，不可作依據；README Q5 自述「完整源代码的开源正在考虑中」 |
| miaoxiaohu/hongguoTV（`166665f6fe0efd83ab8ec6a37f31ff4f1ba98283`），Android TV | GPL-3.0 | App 介面＋官網公開搜尋（`/api/search/result`、`/api/search/suggestion`）、`/reading/bookapi/directory/all_items` | 依序（`ContentRepository.kt:880-892`）：帶已註冊身分的批次播放請求 → 簽章 `/novel/player/video_model/v1`（repo 描述：從已下線的 `multi_video_model/v1` 改為 `video_model/v1`）→ 最後才是官網公開頁 | 匿名裝置註冊＋逆向簽章（`Argus.kt`、`Signer.kt`、`V5Playback.kt`）；註解記錄 10-27 曾短暫接受「有註冊身分、不簽章」的請求，11-02 起又要求簽章，不簽只給 10 秒試看（`:1266-1279`），站方現在還要求完整裝置檔案 | App 路徑：CENC，`MediaCrypto.decryptUrl`＋`spade_a`（`ContentRepository.kt:1576-1578`）。官網：未加密，但註解寫明「每部劇只提供前 3 集」（`:215-220`），`video/public/<id>/360p.mp4` 實測是 10 秒試看片（`:246-251`），「只有簽章路徑能播第 4 集以後」 | 播放不需要 | App 路徑不可用；官網路徑只限前幾集 |
| N3urda/hongguoTV（`e663d3c3bc73b51b15435860571a2d68b7c4d417`），Android TV | GPL-3.0 | App 介面（`multi-detail/v1`、`bookmall/tab/v1`、`category/landpage`）＋官網搜尋 | `video_tab/multi_video_model/v1`、`/novel/player/video_model/v1`、`multi_video_model/preload/v1`（`Probe.kt` 逐 host 探測） | 匿名裝置註冊（`DeviceRegister.kt`）＋逆向簽章（`Argus.kt`），`/reading/crypt/registerkey`；現有 PY 的 v5 簽章即註明源自此庫 | CENC（`MediaCrypto.kt:36` `decryptUrl`、`:233` `decrypt`）；`VideoTracks.kt` 註明讀的是「解密後的 MP4 標頭」；部分集數 bvc2 | 播放不需要；有掃碼登入做收藏與雲端歷史 | 不可用 |
| OOIUa/hongguo-android（`f5c2b64752335619e03de44f4839a2fece549d6d`），Android／TV | GPL-3.0 | App 介面（`multi-detail/v1`、`search/tab`、`category/landpage`）＋官網 | 主線：簽章 `/novel/player/video_model/v1`、`video_tab/multi_video_model/v1`；訪客線：`PublicEpisodeSource.java` 讀官網頁再 POST `fallback-play-info`（`:85-88`） | 主線：匿名裝置註冊（`DeviceRegister.kt`）＋逆向簽章；訪客線：無 | 主線：CENC，range 解密器（androidTest 註明「production stream, range decryptor」）。訪客線：未加密，但要求 `pcAuthenticatedPlayback` 為 false（`:112`），且只收前 `accessible_episode_cnt` 集（`:115-121`），註明「只解析官網提供給匿名訪客的那一集」 | 播放不需要；有選用的帳號登入 | 主線不可用；訪客線只限部分集數 |
| xycvip/HongGuoTV（`4e43220ea2661c62820556b14da2face5106eda9`），Android TV | GPL-3.0 | APK 內沒有業務邏輯；目錄、詳情、取流、帳號全由雲端下發的 `main.js`（另一庫 xycvip/RedGuoAPI）在 QuickJS 裡執行（README 第 14、89、120 行） | `main.js` 內 `spider.play → video_model + V5 簽章`（`HongguoJsStreamSource.kt:15`） | 匿名裝置註冊（快取 `device_register` 結果）＋腳本內 V5 簽章 | 腳本回傳 `decryptionKey`（`HongguoJsStreamSource.kt:110`），`playback-media` 模組做「加密樣本處理」 | 播放不需要；有手機號登入 | 不可用；另外 RedGuoAPI 屬 W-336 範圍 |
| Aunlyn/hongguo-assistant（`65e2af4817f107f6edf473e75c0e0d1ee0d82e7f`） | 無授權檔 | 倉庫只有 README 與截圖，Rust／Tauri 原始碼未公開 | — | — | — | 支援帳號登入（README） | 無原始碼可讀，不可作依據 |
| kadaliao/kaixinguo（`2f7fef19472cd551d4aa910d7d09bd817dede447`），macOS | MIT（本庫）；資料全來自 beilunyang/openhongguo Go SDK | 全經 openhongguo SDK | SDK 取播放地址；SDK 簽章失效時可改用使用者自架的「簽章服務」（README 第 108 行） | SDK 內建簽章，或外部簽章服務 | README 第 139 行：「劇集是 CENC（AES-CTR）加密的 HEVC MP4，`internal/cenc` 按需原地解密」，`proxy.go` 在 127.0.0.1 邊下載邊解密 | 播放不需要 | 不可用 |

補充：OOIUa 的訪客流程註明移植自 OOIUa/hongguo-ios（再改自 jackotom 8.0），這個 iOS 庫不在本單清單內，沒有讀。

## 4. 可行性判定

| 方式 | 不解密 | 不登入 | 集數 | 判定 |
|---|---|---|---|---|
| App 介面＋裝置註冊＋簽章＋`spade_a` 解密（jackotom②、zfdang、miaoxiaohu、N3urda、OOIUa 主線、xycvip、現有 PY） | 否 | 是 | 全部（bvc2 集數另要轉碼） | **不可用**：要推導內容金鑰並解密 |
| openhongguo SDK（kaixinguo、jackotom③） | 否（受保護集回 `contentKey`） | 是 | 全部 | **不可用** |
| 官網公開頁／`fallback-play-info`（jackotom①、OOIUa 訪客線、miaoxiaohu 末段、現有 PY 已停用的公開線路） | 是（moov 無加密 box） | 是 | 只有官網開放給訪客的前幾集（各庫記錄 3 集或 `accessible_episode_cnt`），其餘只有 10 秒試看 | **可用，但只限部分集數** |
| 只用 App 簽章、但挑「未加密」的片源 | — | — | — | **沒有證據**：jackotom `app-source.js:885-891` 雖有 `encrypt=false` 的容錯分支，但沒有任何庫記錄實際拿到未加密正片；而且這仍要逆向簽章。本單未實測 |
| kiroswu、Aunlyn | — | — | — | 原始碼未公開，無法判定 |

**結論：「不解密、不登入、能播整部劇」的方式不存在。** 不解密能拿到的只有官網訪客集數，這是官網自己對訪客開放的範圍；超過的集數官網只給試看，不能用任何方式「補齊」，否則就是繞過站方限制。

## 5. 若只做「官網公開集數」PY 的設計與驗收

只有在使用者明確要「只播官網免費集數」時才做；目前不建議（第 7 節）。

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

### 6.1 逐項判斷（本單依原始碼結論）

| 格式 | 判斷 | 理由 |
|---|---|---|
| ① 蘋果 CMS 採集介面（type 0／1） | 不適用 | 紅果沒有 CMS 採集介面；官網與 App 都是自家介面，沒有 `ac=list／ac=detail` 這種輸出 |
| ② type 4 遠端介面 | 只適用於「別人架的伺服器」，本單不採用 | 要播整部劇，遠端伺服器一定要做簽章＋解密，等於借第三方繞過 DRM（Manager #9513 已判不可用）；只播公開集數的話，用 PY 或 drpy 在本機做就夠，不必架伺服器。第三方 type 4 候選由 W-336 逐一查 |
| ③ 規則引擎（XBPQ、XYQHiker、AppYsV2 等） | 不適用 | 官網列表／詳情資料在 `<script>` 內的 router JSON（`loaderData`），播放要 POST JSON 到 `fallback-play-info`，再檢查 MP4 有沒有加密；這些引擎的 ext 規則是 HTML 選擇器／固定 GET 為主，無法表達「讀 router JSON＋POST JSON＋moov 檢查」；App 介面則要簽章與解密，更不可能 |
| ④ drpy 規則 | 僅「公開集數」版可行 | drpy 是 JS，能做 POST JSON 與 JSON 解析，可以寫成只播官網公開集數的規則；但 moov 加密檢查要用 Range 讀二進位，drpy 寫起來不比 PY 簡單，而且現有 PY 已有這段程式。整部劇版本同樣要解密，不可用 |
| 專用爬蟲（PY） | 現有 PY 已是專用爬蟲 | 前四種都不能播整部劇；若只做公開集數，最小做法是沿用現有 PY 的公開線路程式（第 5 節），不是新寫 |

### 6.2 W-336 通用格式候選（claude-dev-2）

（待 W-336 交付 `.herdr-synapse/webhtv-dev/artifacts/w-hongguo/generic-candidates.md` 後併入：TVBox 片源、type 4、規則包、插件候選的逐項結果。）

## 7. 建議與需要使用者決定的事

1. **不另寫新的紅果共用 PY（建議）。** 在「不解密、不登入」下能拿到的只有官網訪客集數，而使用者 11-26 才因為「只有部分集數」把那條線路拿掉；為同一個結果新寫一支 PY 沒有新價值。
2. 若使用者仍想要一個合規的紅果站：從現有 PY 拆出「官網公開集數」版（第 5 節），清單與搜尋完整、只播前幾集 360P，名稱標明「試看」。約 1–2 小時含 iOS＋Android 驗收。
3. 使用者現有的紅果站（裝置註冊＋簽章＋CENC 解密）不在本單範圍；本單只記錄它屬於硬限制外的類別，不建議也不執行任何修改。

## 8. 證據、限制與 Ponytail

- 讀的都是原始碼與 README，沒有執行任何第三方程式、沒有呼叫紅果 API、沒有下載正片。各庫結論以上表的 commit 為準；這些庫天天在改（多數 HEAD 是 11-26～11-27），之後的版本可能不同。
- 「官網訪客開放幾集」各庫記錄不同（miaoxiaohu 寫 3 集、OOIUa／jackotom 讀 `accessible_episode_cnt`、W-236 曾量到 5 集），本單沒有實測目前數值。
- 沒有讀：簽章演算法與解密實作的細節（只確認它們存在與位置）、OOIUa/hongguo-ios、xycvip/RedGuoAPI 的 `main.js`（W-336 範圍）。
- 本單只有文件，沒有程式碼 diff，Ponytail 程式碼審查不適用。
