# W-354 WebView 測試偶發失敗：根因與修正（一次只開一個 WebView）

> herdr 工單 W-354（claude-dev-2）。W-353 跑全套 `swift test` 時，`GlobalParseTests.severalWebServicesShareOnePageAndTheFirstStreamWins` 失敗一次，單獨重跑通過。分支 `task/W-354`，底稿 `origin/ios-poc` `17c73fab`。只改測試，產品程式不動。

## 結論

- **根因是測試環境，不是產品的競態。** App 只透過 `MediaSniffer.shared` 偵測串流，它一次只開一個 WebView：新的偵測會取消或排在現有的後面（`MediaSniffer.sniffResult` 的 `collector`／`waitsForTurn`）。但測試每個都自己 `MediaSniffer()`（或 `PageProbe`），Swift Testing 又平行執行，所以全套跑時約 20 個 WebView 同時啟動。每個測試寫死的 4～8 秒時限（從建立 WebView 起算），被 WebContent 程序啟動、以及其他 WebView 測試占住 main actor 吃掉，頁面還沒載完就逾時。這種「很多 WebView 同時開」的情況在 App 裡不會發生。
- **修正**：新增測試 trait `.oneWebViewAtATime`（`ios/Tests/WebHTVCoreTests/OneWebViewAtATime.swift`，Swift Testing 的 `TestScoping`＋一個 actor 排隊），讓會開 WebView 的測試一次只跑一個，和 App 的行為一致。沒有加長任何時限，也沒有跳過測試。

## 證據

| 情況 | 結果 |
| --- | --- |
| 修正前，單獨跑該測試 60 次 | 60/60 過，每次約 0.44 秒 |
| 修正前，全套 10 次（機器閒置）| 該測試 10/10 過，但耗時 3.6～13.2 秒（時限 6 秒，從建立 WebView 才開始算）|
| 修正前，全套 5 次＋10 核心全部用 `yes` 佔滿 | **2/5 失敗**：不只 iframe 這個，還有 `aWebServicesPageIsOpenedWithItsUserAgent`、`capturesASubtitleRequestedJustAfterTheMediaURL`、`catchesAStreamAssignedToAVideoElementSource`、`metadataTracksAreNotOfferedAsSubtitles`、`overlappingSniffsCancelUnlessTheyWaitTheirTurn` 等 WebView 測試 |
| 修正前，暫時加計時記錄 | 多個偵測在同一時間逾時（t=6.3～7.5 秒），逾時前沒有任何頁面載完、也沒有任何訊息；逾時晚了 0.3～1.5 秒才觸發，表示 main actor 被占住 |

會開 WebView 的測試共 20 個，全部加上 `.oneWebViewAtATime`：
- `MediaSnifferTests` 13 個。
- `GlobalParseTests` 3 個：iframe 這個、`aSniffEndsWhenItsCallerGivesUp`、`aWebServicesPageIsOpenedWithItsUserAgent`。
- `SnifferRulesTests` 3 個。
- `AdBlockListTests` 1 個：`blocksTheAdSubresourcesWithoutTouchingThePageOrOverMatching`。

其他沒有開 WebView：`GlobalParseServiceTests` 用 `web: []`；AdBlock 其他測試只編譯規則；`liveParseServices` 要設環境變數才跑，平常會被略過。

## 驗證（修正後）

- 暫時在 `MediaSniffer.Collector` 加計數器（commit 前已移除，產品檔與 HEAD 相同），全套 7 次都記錄到同時開著的 WebView 最多 1 個。
- 全套 `swift test`：機器閒置連跑 3 次全過（19.7～22.4 秒）；10 核心全部佔滿再跑 3 次也全過（23.5～28.8 秒）；移除計數器後，以要 commit 的內容再跑 1 次全過（19.0 秒，1,643 tests／70 suites）。
- 代價：全套從約 7～10 秒變成約 20 秒。原因是「等到時限才算過」的反向測試（例如 `aPageWhoseHostNoRuleNamesGetsNoScriptAtAll`、`ignoresAssetsThatAreNotTheStream`）現在一個接一個跑。

## 已知限制

- 之後新增會開 WebView 的測試，也要加 `.oneWebViewAtATime`，不然又會和其他 WebView 測試搶資源。
- W-351 和這次修正前的一次全套，還看到另一種偶發：`FavoriteOwnershipTests` 等下載測試等待 `.downloading` 逾時（10 秒）。修正後 7 次全套都沒有再出現；可能也是 main actor 被 WebView 測試占住造成的，但這次沒有證明，不在本單範圍。

## Ponytail

已跑，Ship。核對了：測試失敗（throw）時也會交還排隊；重複要求 scope 時不會自己卡住自己；20 個 WebView 測試都有標記。
