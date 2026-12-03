# W-332 評估：iOS 把影片投到 Android TV

工單 W-332（Manager #9421）。分支 `task/W-332`，自 `ios-poc` `dc78a15b`（0.1.108 (109)）。只做研究與設計，**不改程式**。

## Recovery anchor

- 目標：說清楚 iOS 現在能怎麼投、投到 Android TV 有哪些做法、各自在「需要 header 的站台、MPV、離線」三種情況下會不會壞，給出建議與分階段計畫、驗收、回滾。
- 狀態：e83be970 第一次送審，Reviewer #9434 退回 F-1（多兩種不可投）、F-2（OK 只代表電視已收到）；已照改，送短 diff 複核。
- 下一步：Reviewer 核准後，由 Manager 向使用者確認第六節三件事（電視上跑的 App、是否核准階段 1、接受電視切換設定檔），再開實作單。

## 一、結論先講

- **建議做「TVBox／FongMi 推送」**：手機不把影片網址丟給電視，而是把「哪個設定檔、哪個站、哪部片、第幾集、看到幾秒」送給電視上的 FongMi／TVBox 類 App，由電視自己用同一份設定檔重新解析播放。
  - 需要 header 的站台、只有 MPV 能播的格式、解析／嗅探都由電視端自己處理，手機投完就可以關。
  - Android 端（FongMi 系）早就有這個接收口：`/action?do=cast`，本 repo 的 Android 程式碼也有（第二節）。
  - iOS 端只要：找電視（同網段 HTTP 掃描＋手動輸入 IP）、送一個表單 POST。不需要任何 SDK，也不需要 Apple 管制的 multicast 權限。
- **不建議 Google Cast**：要加 Google 的閉源 SDK、自架接收頁並付註冊費；瀏覽器不能自訂 Referer／User-Agent，需要 header 的站台照樣播不了，還要來源伺服器有 CORS。
- **不建議以 AirPlay 接收 App 當產品路線**：沒有官方授權、只對原生播放器有用；需要 header 的站台、MPV 影片、離線影片都投不過去。使用者可以自行裝來投一般站台，App 不必改。
- **DLNA 列為階段 2（選做）**：通用但沒有標準方式帶 header；iOS 搜尋裝置要用 SSDP 群播，需要 Apple 核發的 multicast 權限，SideStore 免費帳號拿不到，只能手動輸入 IP。

## 二、現況（`ios-poc` `dc78a15b`）

### 2.1 iOS 現在怎麼投

| 項目 | 現況 | 程式位置 |
|---|---|---|
| 投放入口 | 播放控制列的 AirPlay 按鈕，就是系統的 `AVRoutePickerView`，沒有其他投放協定 | `ios/WebHTVApp/Sources/WebHTVApp.swift:9345-9351`、`:10105` `RoutePickerButton` |
| 原生播放器（AVPlayer） | AirPlay 到 Apple TV／支援 AirPlay 的電視時，影片由 AVPlayer 交給接收端播放（`isExternalPlaybackActive`） | `WebHTVApp.swift:8258`、`:8452` |
| MPV | W-272：MPV 播放時 AirPlay 只送聲音，畫面留在手機；不做 MPV 影片投放 | `ios/Sources/WebHTVCore/PlaybackEngine.swift:28`（兩種引擎都 `supportsAirPlay`）、`docs/W-272-mpv-airplay-audio.md` |
| 需要 header 的站台 | 原生：`AVURLAssetHTTPHeaderFieldsKey` 帶 Referer／User-Agent／Cookie；MPV：每次載入前重設 `http-header-fields` | `WebHTVApp.swift:8663` `asset(for:headers:)`；`ios/WebHTVApp/Sources/MPVEngine.swift:604-605` |
| 本機代理（Python 爬蟲的 `127.0.0.1` 網址） | `SpiderProxyServer` 只綁 loopback | `ios/Sources/WebHTVCore/Spider/SpiderProxyServer.swift:175` |
| 離線影片 | `OfflineMediaServer` 在 `127.0.0.1` 提供下載好的 HLS，只綁 loopback，網址帶每次啟動隨機的 token | `ios/Sources/WebHTVCore/Offline/OfflineMediaServer.swift:5-16`、`:80` |
| 下一集預抓 | AirPlay 中不用本機副本，因為「交給電視的 127.0.0.1 會讓電視去找它自己」 | `WebHTVApp.swift:6656`（W-242 §11.3） |
| 區網權限 | `Info.plist` 沒有 `NSLocalNetworkUsageDescription`、沒有 `NSBonjourServices`；背景模式只有 `audio` | `ios/WebHTVApp/Info.plist:5-13` |
| 觀看紀錄格式 | `WatchHistory` 欄位本來就照 Android `History` 設計：`siteKey`、`vodId`、`vodFlag`、`vodRemarks`、`episodeUrl`、`position`、`duration`、`opening`、`ending`；`androidKey` = `siteKey@@@vodId` 是「唯一離開 App 的形式」 | `ios/Sources/WebHTVCore/WatchHistory.swift:9-84`、`:129-132` |

### 2.2 交出「網址」給別的裝置播時，會卡的播放類型

AirPlay（原生播放器）、DLNA、Google Cast 都是把網址交給接收端，由接收端自己去抓。下表是這種「交網址」的做法會卡住的地方；第四節再逐方案對照。

| 類型 | 為什麼會卡 | 依據 |
|---|---|---|
| 站台需要 Referer／User-Agent／Cookie | header 是手機播放器在請求時加的（`asset(for:headers:)`、mpv `http-header-fields`），接收端自己抓網址時不會帶 | 2.1 表；第三節 R5、R8 |
| Python 爬蟲的本機代理網址（`127.0.0.1`，例如去廣告的 HLS、DASH 轉換） | 位址是手機自己的 loopback，電視拿到會去找電視自己 | `WebHTVApp.swift:6656` 的註解；`SpiderProxyServer.swift:175` 只綁 loopback |
| 離線影片 | 同上：`OfflineMediaServer` 只綁 loopback，網址的 token 每次啟動都不同 | `OfflineMediaServer.swift:5-16`、`:80` |
| 只有 MPV 能播的格式（例如 VVC、AVPlayer 不收的容器） | 接收端用它自己的播放器；AirPlay 接收端是 Apple 的播放器，MPV 本身不投影片（W-272） | `WebHTVApp.swift:8440-8444`（VVC 改走 MPV）；W-272 |
| 線上字幕（手機下載的外掛字幕） | 原生播放器時由手機畫面的 `OnlineSubtitleOverlay` 畫，不在影片串流裡；MPV 時由 mpv `sub-add` 畫在手機上 | `WebHTVApp.swift:8689-8692`；`MPVEngine.swift:170`、`:1009` |
| 片源內嵌字幕 | AirPlay 由 AVPlayer 處理（會跟著走）；其他交網址方案取決於接收端播放器 | — |
| 彈幕 | iOS 目前沒有彈幕播放，沒有東西可投 | `grep` 彈幕／danmaku：只出現在 `Spider/SpiderRegistry.swift` |

### 2.3 Android 端（FongMi 系）已經有的接收能力

本 repo 的 Android 程式碼是 FongMi 的分支；以下三個接收口在本 repo 都看得到（上游是否相同見第三節 R7）。

| 接收口 | 內容 | 電視端怎麼播 | 程式位置 |
|---|---|---|---|
| 內建 HTTP 伺服器 | NanoHTTPD，從 9978 起找可用埠（到 9998） | — | `app/src/main/java/com/fongmi/android/tv/server/Server.java:64` |
| `/action?do=cast` | 表單欄位 `config`（設定檔 JSON：`url`、`name`、`type`…）、`device`（發送端）、`history`（觀看紀錄 JSON：`key`=`站key@@@片id`、`vodFlag`、`vodRemarks`、`position`…） | 電視若目前的設定檔不同，先載入送來的設定檔，再以那筆紀錄開詳情並續播。**由電視自己解析**，header、MPV、解析／嗅探都走電視端 | `server/process/Action.java:178-183` `onCast`；`app/src/leanback/.../ui/activity/HomeActivity.java:565-585` `onCastEvent` |
| `/action?do=push&url=` | 只送一個網址 | 電視直接播該網址（或交給推送站解析），**沒有 header** | `Action.java:120-124` `onPush` |
| `/device` | 回傳電視的 `Device` JSON，供發送端掃描 | — | `app/src/main/java/com/fongmi/android/tv/utils/ScanTask.java:138` |
| DLNA 接收（jupnp） | 標準 `SetAVTransportURI`；另外從 DIDL 的 `dc:description` 讀 JSON 當 headers（**非標準**，只有 FongMi 發送端會這樣送） | 電視直接抓網址 | `app/src/leanback/.../dlna/DLNAAvTransportImpl.java:96-113`；`HomeActivity.java:160` 啟動 |

Android 發送端（`app/src/leanback/.../ui/dialog/CastDialog.java`）的做法可以照抄：

- 找裝置：對本機各網段 `/24` 的每個 IP 打 `http://IP:9978/device`，再掃 9979-9998；另有掃 QR code 取得位址（`ScanTask.java:28-56`、`CastDialog.java:113`）。
- 送出：`POST http://IP:PORT/action?do=cast`，表單 `device`、`config`、`history`；回應本文是 `OK` 才算成功（`CastDialog.java:60-62`、`:176-181`、`:196`）。
- 本機檔案或 `127.0.0.1` 的片 id 會先換成發送端的區網位址（`CastDialog.java:70-78`）。

## 三、研究證據

全部在 2026-11-20 讀取。等級：A＝官方規格、廠商文件、上游原始碼；B＝廠商工程師在論壇／issue 的說法；C＝社群、第三方。R7 的上游原始碼我另外用 `raw.githubusercontent.com` 親自核對過 `do=cast`／`do=push` 兩個分支。

| # | 結論 | 來源（等級） | 對我們的意義 |
|---|---|---|---|
| R1 | Google Cast iOS 發送端要在 `Info.plist` 寫 `NSBonjourServices`（`_googlecast._tcp`、`_<APP_ID>._googlecast._tcp`），並強烈建議寫 `NSLocalNetworkUsageDescription`；第一次掃描時跳出區網權限詢問。Google 明寫「Apple will not be granting multicast entitlements solely for the purpose of supporting Cast」，新版 SDK 不需要 multicast 權限 | https://developers.google.com/cast/docs/ios_sender/permissions_and_discovery （A） | Cast 走 Bonjour，SideStore 簽得了；但要多一個區網權限詢問 |
| R2 | Cast iOS SDK 4.8.6，「supports iOS 16 and later」；建議用 Swift Package Manager（`google-cast-ios-sdk`），CocoaPods 已停止支援，另有手動 XCFramework | https://developers.google.com/cast/docs/ios_sender （A） | 能接進專案，但是 Google 的閉源二進位套件，App 會變大、要跟著它的授權條款 |
| R3 | 發送端 `GCKMediaInformationBuilder` 的 16 個屬性（contentURL、contentType、customData…）沒有任何 HTTP header 欄位；**沒有找到官方明文**說預設接收器不能帶 header，這是從 API 推論 | https://developers.google.com/cast/docs/reference/ios/interface_g_c_k_media_information_builder （A，推論） | 預設接收器播不了需要 header 的站台 |
| R4 | 自訂接收器（Custom Web Receiver）要在 Cast 開發者主控台註冊，「$5 developer account registration fee is non-refundable」；`PlaybackConfig` 的 manifest／segment／license request handler 可以改請求、`NetworkRequestInfo.headers` 可放 header | https://developers.google.com/cast/docs/registration 、 https://developers.google.com/cast/docs/reference/web_receiver/cast.framework.PlaybackConfig 、 https://developers.google.com/cast/docs/reference/web_receiver/cast.framework.NetworkRequestInfo （A） | 要付費註冊、自架一個網頁接收器 |
| R5 | 「With adaptive bitrate streaming protocols, you must implement CORS」；字幕也要 CORS | https://developers.google.com/cast/docs/media （A） | 來源伺服器沒開 CORS 的 HLS 在 Cast 上播不了，這是來源端的事，App 改不了 |
| R6 | Fetch 規格的 forbidden request-header 包含 `Cookie`、`Origin`、`Referer`；MDN：User-Agent 雖已不在名單，但「Chrome still silently drops the header from Fetch requests」 | https://fetch.spec.whatwg.org/#forbidden-request-header （A）、 https://developer.mozilla.org/en-US/docs/Glossary/Forbidden_request_header （A-／B） | 就算自訂接收器，也帶不了 Referer／Cookie，實際上 UA 也不行：需要 header 的站台在 Cast 上無解 |
| R7 | FongMi 上游（`FongMi/TV` 分支 `fongmi`，commit `5bf18d6ae8b0ccd9b753ef98f932838de2eb7254`，2026-11-18）：`Server.java` 從 9978 到 9998 找埠；`Nano.java` 的 `/device` 回 `Device` JSON；`server/process/Action.java` 有 `do=push`（`url`）與 `do=cast`（`config`、`device`、`history` 三個 JSON）；`DLNAAvTransportImpl.parseHeaders` 從 DIDL-Lite 的 `dc:description` 讀 JSON 當 headers | https://github.com/FongMi/TV/blob/5bf18d6ae8b0ccd9b753ef98f932838de2eb7254/app/src/main/java/com/fongmi/android/tv/server/process/Action.java （A，已親自核對） | 推薦方案依賴的接收口在上游就有，不必改 Android 程式；與本 repo 的 Android 分支一致（2.3） |
| R8 | UPnP AVTransport:3 的 `SetAVTransportURI` 只有 `InstanceID`、`CurrentURI`、`CurrentURIMetaData`（DIDL-Lite），規格全文沒有 header | https://openconnectivity.org/wp-content/uploads/2015/11/UPnP-av-AVTransport-v3-Service.pdf （A） | DLNA 沒有標準方式帶 header；FongMi 的 `dc:description` 是它自己的約定 |
| R9 | TN3179：「To send or receive multicast or broadcast traffic, sign your app with the com.apple.developer.networking.multicast entitlement」；單播 TCP／UDP、Bonjour 只需區網權限；AirPlay 不需要。該權限「requires permission from Apple」，要填申請表 | https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy 、 https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.networking.multicast （A） | DLNA 的 SSDP 搜尋（群播 239.255.255.250:1900）SideStore 免費帳號做不到；對固定 IP 打 HTTP 可以 |
| R10 | 成熟的 Swift UPnP 套件 `katoemba/SwiftUPnP`（v1.0.0 2023-08-08、v1.1.0，最近推送 2026-10-21，支援 AVTransport）README 寫明：iOS 上要做裝置搜尋「you need to request permission from Apple to make multicast requests」 | https://github.com/katoemba/SwiftUPnP （A） | 與 R9 一致：用套件也一樣卡在搜尋 |
| R11 | Apple 工程師（2024-10）：AirPlay 時「Media file interception is not currently supported with AVAssetResourceLoader… `AVURLAssetHTTPHeaderFieldsKey` is not a supported API」；另一串：沒有每個 AirPlay 接收端都保證會送的 header，建議把 token 放進網址參數 | https://developer.apple.com/forums/thread/83560 、 https://developer.apple.com/forums/thread/705408 （B）；Apple 的 AirPlay 文件與 `allowsExternalPlayback` 都沒提 header（A，未載明） | 現在的原生 AirPlay 對需要 header 的站台本來就不保證能播 |
| R12 | Apple AirPlay 頁只列電視品牌整合（Samsung、LG、Sony、Vizio），MFi 只有 AirPlay audio；**找不到** Android TV 盒子取得 AirPlay 影片授權的公開途徑 | https://www.apple.com/airplay/ 、 https://mfi.apple.com/ （A） | Android TV 上的 AirPlay 接收都是第三方非官方實作 |
| R13 | 第三方接收 App 範例「AirScreen - AirPlay & Cast」（2026-11-12 更新）自稱支援 AirPlay、Cast、DLNA，並寫「Some… Android TV models might not be fully supported」 | https://play.google.com/store/apps/details?id=com.ionitech.airscreen （C） | 零開發可用，但相容性由第三方決定 |
| R14 | Google TV 說明：可從手機投到 Google TV，要同一 Wi-Fi、要開「Google Cast」；沒找到涵蓋未認證 Android TV 盒子的官方頁 | https://support.google.com/googletv/answer/10049912 （A） | 有認證的 Google TV／Android TV 才確定能收 Cast；便宜的 AOSP 盒子未確認 |
| R15 | Apple DTS（2026-08）：進入可被暫停的狀態時應關掉 listener；「If you're in the background but not suspended — for example, an audio streaming app that's currently playing audio — then none of this is a concern」 | https://developer.apple.com/forums/thread/840808 （B） | 手機當轉送代理時，只有手機 App 仍在播放聲音才不會被暫停；投到電視後手機通常不再出聲，代理會停 |

沒查到的：Cast SDK 4.8.6 的發布日期與實際增加的 App 大小；Android TV 沒裝 Cast 時是否能退回網頁接收器；Apple 完整的 AirPlay 電視清單。

## 四、方案比較

「能投」一欄依 2.2 的類型：H＝需要 header 的站台、P＝本機代理網址、O＝離線、M＝只有 MPV 能播的格式、S＝線上字幕。

| 方案 | 能投哪些內容 | 使用者操作 | iOS 程式量 | 相依套件與授權 | SideStore 散布 | 隱私權限 | 主要風險 |
|---|---|---|---|---|---|---|---|
| A 不做 | 只能 AirPlay 到 Apple TV 或內建 AirPlay 的電視；H 不保證（R11）、P／O／M 不行、S 不跟過去 | 無 | 0 | 無 | 無影響 | 無 | Android TV 使用者沒有路 |
| B 電視裝 AirPlay 接收 App（第三方） | 只有原生播放器、一般網址；H 不保證（R11）、P／O／M 不行，MPV 只會送聲音（W-272）、S 不跟過去 | 電視裝第三方 App；手機按 AirPlay | 0 | 第三方 App，常有廣告或付費；AirPlay 非官方實作（R12、R13） | 無影響 | 無新增（AirPlay 不需區網權限，R9） | 相容性不可控，壞了我們也修不了 |
| C1 Google Cast＋預設接收器 | 一般 HLS／MP4，**來源要開 CORS**（R5）；H 不行（R3）、P／O／M 不行、S 要 CORS | 手機按 Cast 按鈕選電視 | 中（SDK 整合、按鈕、媒體資訊、播放狀態同步） | Google 閉源 SDK（SPM，R2），要接受 Google 條款 | 可簽（Bonjour，不需 multicast，R1）；App 變大 | 新增區網權限＋Bonjour 宣告（R1） | 很多來源沒有 CORS 會直接失敗；只對有 Google Cast 的電視有效（R14） |
| C2 Google Cast＋自訂接收器 | 同 C1，加上可改請求；但 Referer／Cookie／UA 仍帶不了（R6），H 仍不行 | 同 C1 | 大（C1＋自架網頁接收器） | 同 C1，另要付 5 美元註冊、自己架站託管接收頁（R4） | 同 C1 | 同 C1 | 多一個要長期維護的網站，換來的能力有限 |
| D DLNA（自寫 SOAP 或用 SwiftUPnP） | 一般網址；H 只在 FongMi 的接收器靠非標準 `dc:description` 才行（R7、R8），其他接收器不行；P／O／M 不行 | 手機選裝置；**因為不能群播搜尋，要手動輸入電視 IP**（R9、R10） | 中（SOAP 呼叫、DIDL-Lite、狀態查詢） | 自寫無相依；SwiftUPnP 為開源套件 | 群播搜尋需 Apple 核發的權限，SideStore 免費帳號拿不到（R9） | 新增區網權限 | 每台電視的 DLNA 實作差異大；手動 IP 對一般使用者不友善 |
| E 手機當轉送代理（搭配 C 或 D） | 理論上 H、P、O 都能投：手機在區網位址開伺服器，代抓並補 header | 同 C 或 D；**手機要醒著、同網段** | 大（區網位址的代理、HLS 改寫、存取控制） | 無 | 無影響 | 新增區網權限；在區網開對外的伺服器 | 手機不出聲時 App 會被暫停、代理就停（R15）；耗電；開在區網的伺服器要做存取控制 |
| **F TVBox／FongMi 推送（`do=cast`）** | **H、P、M 都可以**：電視用同一份設定檔自己解析、自己帶 header、用自己的播放器（R7、2.3）；O 不行（片在手機）；S 不跟過去（電視端可自己找字幕） | 手機按「投到電視」→ 選掃到的電視（或輸入 IP）；電視端要開著 FongMi 類 App | 小（找裝置：對 `/24` 單播 HTTP 掃描；送一個表單 POST；觀看紀錄 JSON 已有 `WebHomeBridge.historyText` 可重用） | 無 | 無影響（單播 HTTP，R9） | 新增區網權限（`NSLocalNetworkUsageDescription`） | 只對 FongMi 類 App 有效；電視會切換成手機的設定檔；手機本機新增的站台、離線片、匯入的設定檔、網頁直接送進來的片投不了（5.2）；手機只知道電視「收到」，不知道播成功沒有 |

補充：`do=push`（只送網址）跟 D 一樣是交網址，H／P／O 都不行，只適合當 F 投不了時的退路，不列為獨立方案。

## 五、建議與分階段計畫

### 5.1 建議：方案 F（TVBox／FongMi 推送）

理由：

- 它是唯一不靠「交網址」的做法，2.2 列的卡點裡 H（header）、P（本機代理）、M（MPV 格式）三個一次解掉，因為解析與播放都在電視端重做。
- iOS 不加任何套件、不需 Apple 管制的權限，SideStore 散布不受影響；程式量最小。
- 不改 Android 程式（Manager 限制）：接收口在 FongMi 上游就有（R7）。
- 使用者已經在 Android 上用 FongMi 驗設定檔站台（新站台要 iOS／Android 都能用），電視端很可能本來就裝了，但**要使用者確認**（第六節）。

不建議 C（Cast）：H 在瀏覽器限制下無解（R6），還要來源開 CORS（R5）、要閉源 SDK 與付費註冊。不建議 E：手機被暫停時就斷（R15）。B 不用開發，可以在說明裡告訴使用者「一般站台也可以裝 AirPlay 接收 App」，但不是產品功能。

### 5.2 階段 1（最小可用）：投到 FongMi 類 App

範圍（只動 iOS）：

1. Core：
   - `CastTarget`（IP＋埠＋名稱）。
   - 組 `do=cast` 表單：`config`＝目前設定檔的網址與名稱、`type: 0`；多倉時用目前選的那一倉的網址。`history`＝目前這集，重用 `WebHomeBridge.historyText` 的欄位，position、duration 是毫秒。`device`＝本機名稱。
   - 判斷「可不可投」，以下四種不可投，按鈕停用並說明原因：
     - 手機本機新增的站台（`LocalSites`）：電視的設定檔裡沒有這個站。
     - 離線片：片在手機上。
     - 匯入的設定檔：`ConfigSource.imported(id:)` 沒有網址（`ios/Sources/WebHTVCore/ConfigSource.swift:15`），`do=cast` 的 `config` 只帶網址，電視會載入失敗（Reviewer F-1）。
     - 網頁直接送進來的片：站 key 是 `webhome_inline`（`WebHomeBridge.swift:460`），電視上沒有這個站（Reviewer F-1）。
2. Core：找電視。
   - 對手機所在 `/24` 網段單播 `GET http://IP:9978/device`，逾時短、並行有上限，照 `ScanTask` 的做法。
   - 另外可以手動輸入 IP:埠，並記住上次用的電視。
3. App：
   - 播放控制列與詳情頁加「投到電視」，跳出裝置清單。
   - 回應本文 `OK` 只代表「**電視已收到**」，不代表播得起來：FongMi 的 `do=cast` 分支收到就一律回 `Nano.ok()`，之後的 `CastEvent` 是非同步的，載入設定檔失敗只在電視上用 `Notify` 顯示（`Action.java` `doJob`／`onCast`、`HomeActivity.java:565-585`）。手機端因此這樣設計（Reviewer F-2）：
     - 收到 `OK`：提示「已送到〈電視名稱〉，請看電視畫面」，手機暫停但不關播放頁，使用者可以直接按繼續在手機上看。
     - 沒有回應、逾時、連線被拒、回應不是 `OK`：提示「沒有送到〈電視名稱〉」與原因（找不到電視、電視上的 App 沒開），手機繼續播放。
     - 電視端載入或播放失敗手機無從得知；提示文字寫明「電視上若顯示錯誤，請回手機繼續看」。不輪詢電視狀態，因為 `do=cast` 沒有回報播放結果的介面。
4. `Info.plist` 加 `NSLocalNetworkUsageDescription`，說明「搜尋同一網路上的電視」。

不做：

- 播放控制（暫停、下一集）：`do=control` 可以之後再做。
- 字幕同步、`do=push` 退路、離線片投放、Google Cast、DLNA。

### 5.3 之後的階段（各自另開單，需核准）

- 階段 2（選做）：
  - 遙控：`do=control` 的播放／暫停／上下一集。
  - 投不了時的退路：用 `do=push` 只送網址，標明「不帶 header，可能播不了」。
- 階段 3（選做）：DLNA 單播（手動 IP）給非 FongMi 的電視，header 只對 FongMi 接收器有效。
- 不排入：Google Cast、手機轉送代理。除非使用者明確要求，並接受第四節的限制。

## 六、需要決定的事（請 Manager 轉使用者）

1. 電視上跑的是哪個 App：FongMi 官方版、本 repo 的 Android 分支，還是其他 TVBox 衍生版？方案 F 只對有 `/action?do=cast` 的 App 有效，FongMi 上游與本 repo 都有（R7、2.3）；其他衍生版沒查。
2. 是否核准階段 1 實作。這是新功能，會新增區網權限詢問。
3. 接受「投放時電視會切到手機正在用的設定檔」：這是 FongMi 接收端的既有行為（`HomeActivity.onCastEvent`），不改 Android 就改不了。

## 七、驗收與回滾（階段 1）

### 7.1 驗收

| # | 項目 | 怎麼驗 | 設備 |
|---|---|---|---|
| V1 | 表單內容正確 | Core 單元測試：`config`／`history`／`device` JSON 欄位與 Android `History`／`Config` 欄位名稱一致；position 為毫秒；本機站台、離線片、匯入的設定檔、`webhome_inline` 的片都判為不可投 | `swift test` |
| V2 | 找裝置 | Core 單元測試：用假的探測函式驗證網段展開、逾時、並行上限、只收回應是 `Device` JSON 的位址 | `swift test` |
| V3 | 端對端投放 | Mac 上跑 Android 模擬器裝 FongMi 官方版，`adb forward tcp:9978 tcp:9978`。iOS 模擬器和 Mac 共用網路，手動輸入 `127.0.0.1:9978` 投一集需要 header 的站台與一集一般站台：模擬器上的 FongMi 開到同一集、從同一秒附近續播 | iOS 模擬器＋Android 模擬器（XCUITest probe 操作 iOS 端、截圖兩端） |
| V4 | 掃描在真實網段 | 模擬器在 NAT 後面掃不到，**這一項沒有實機驗不了**，由使用者驗收 | 使用者的 iPhone（SideStore）＋Android TV |
| V5 | 送出結果的提示 | 單元測試＋模擬器：回 `OK` 時提示「已送到…請看電視畫面」、手機暫停但留在播放頁；沒有電視、電視上的 App 沒開、逾時、回應不是 `OK` 時提示「沒有送到」與原因，手機繼續播放。另在 Android 模擬器上故意給一個載不到的設定檔：手機仍顯示「已送到」（只代表電視收到），錯誤只出現在電視上，與 5.2 第 3 點的設計一致 | `swift test`、iOS 模擬器＋Android 模擬器 |
| V6 | 既有 AirPlay 不變 | 控制列 AirPlay 按鈕仍在、原生投放與 MPV 投聲音行為不變（W-272 的檢查） | iOS 模擬器（按鈕存在）；實機投放由使用者驗 |

沒有 Android TV 實機時：V1～V3、V5、V6 的按鈕部分都能在 Mac 上驗完；V4 與實際電視畫面要使用者驗收，送審時會明列。

### 7.2 回滾

- 階段 1 是一個 task guard commit，只新增程式與 `Info.plist` 一個鍵，沒有改既有播放或資料格式。回滾就是 `git revert <commit>`，下一版發布。
- 不寫入電視、不改設定檔，不新增手機端存檔，只有「上次用的電視」一個偏好值。回滾後這個值留著也沒有作用。
- 本文件本身回滾：`git revert` 本文件的 commit。

## 八、Ponytail

本單只有文件、沒有程式碼改動；AGENTS.md 的 Ponytail 規則針對程式碼改動，本次不適用。階段 1 實作時照規則在最終 diff 上跑。
