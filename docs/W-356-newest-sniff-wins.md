# W-356 MediaSniffer：編譯廣告規則期間，兩個偵測互相看不到

> herdr 工單 W-356（claude-dev-2），來自 W-355 的發現。分支 `task/W-356`，底稿 `224ab255`（W-354，已核准、尚未進 ios-poc；新測試要用它的 `.oneWebViewAtATime`，所以請在 W-354 之後合併）。

## 先更正 W-355 的說法

W-355 回報（看板 #10068）說 `overlappingSniffsCancelUnlessTheyWaitTheirTurn` 那次失敗是這個競態造成的。**這是錯的。** 那個測試沒有設廣告清單，而沒有清單時 `contentRules()` 直接回 nil、不會暫停，檢查和登記之間不會被插隊。

那次失敗的真正原因是測試的時間假設：
- 舊偵測的頁面約 300 毫秒就請求串流，測試只等 100 毫秒就開始新偵測。
- main actor 一忙，新偵測晚開始，舊偵測已經找到串流、結束了，自然取消不到。

已在看板 #10088 更正。

## 產品競態（確實存在，範圍較小）

`MediaSniffer.sniffResult` 原本的順序：
1. 不是排隊的偵測，就取消進行中的偵測（`collector`）。
2. `await contentRules()`：有廣告清單、而且這個 sniffer 還沒編譯過時，會真的暫停等 WebKit 編譯。
3. 登記自己為進行中的偵測。

兩個偵測如果都在第 2 步期間進來，第 1 步都看不到對方，結果兩個都跑、各開一個 WebView，舊的也會回傳自己的串流。「最新的優先」（IOS-POC-43）失效。

App 裡只會在換到有廣告清單的設定後、第一次偵測時，連續快速開兩次播放，才會碰到。

## 修正（`ios/Sources/WebHTVCore/MediaSniffer.swift`）

- 新增 `newest` 計數。不是排隊的偵測一進來（還沒 await 之前）就加一，並記下自己的號碼；同時照舊取消進行中的偵測。
- `await contentRules()` 之後，不是排隊的偵測如果號碼已經不是最新，就回 nil，和被取消的偵測一樣。
- 工單建議的「先 await 再檢查」不夠：兩個都在編譯時，誰的編譯先回來不一定，會變成「後恢復的贏」而不是「後呼叫的贏」。用呼叫時的號碼才能保證後呼叫的贏。
- 排隊的偵測（`waitsForTurn`，來源檢查用）不編號。偵測邏輯與所有時限都沒改。
- Ponytail 找到的同類缺口：播放的偵測在等編譯時，排隊的偵測可能搶先登記，原本播放之後不會取消它，結果兩個一起跑。修法：await 之後、確認自己仍是最新時，再取消一次進行中的偵測（`collector?.cancel()`）。這一步和登記之間沒有 await。await 前那次取消保留，讓舊的偵測早點停。

### 呼叫端

`sniffResult` 是 private，只被 `sniff`、`sniffWithSubtitles` 呼叫。產品裡透過 `MediaSniffer.shared` 呼叫的有：
- `SourceClient`（302、340 行，播放）。
- `GlobalParse`（254 行，全域解析）。
- `PythonLiveCheck`（App，208 行，在迴圈裡一次一頁，不會自己重疊）。
- `SourceCheck`（128 行）用 `waitsForTurn` 排隊，不受影響。

被取代的偵測回 nil，對呼叫端來說和原本被取消一樣。

## 測試（`ios/Tests/WebHTVCoreTests/MediaSnifferTests.swift`）

- 新增 `theNewestSniffWinsWhileTheAdRulesCompile`：設一個這個 sniffer 還沒編譯過的廣告清單，連續開兩個偵測。main actor 照順序執行，第二個一定在第一個的編譯回來前進來。
  - **修正前：連跑 10 次，10 次都失敗**（舊的回傳了自己的串流）。
  - 修正後通過。
  - 同一個測試的第二段：播放的偵測先跑到等編譯，再拿掉清單，讓排隊的偵測不用編譯、立刻登記；預期播放進行時排隊的被取消。
    - 暫時拿掉 await 後的 `collector?.cancel()`：連跑 10 次，10 次都失敗。
    - 加回後通過。
- `overlappingSniffsCancelUnlessTheyWaitTheirTurn`：舊偵測的頁面改成 2 秒後才請求串流（原本 300 毫秒），新偵測一定在它之前開始。如果取消沒作用，舊的仍會在 2 秒時找到串流，測試照樣失敗，所以沒有變弱。這不是時限：兩個偵測的 6 秒時限都沒改。

## 驗證

- 第一版修正（只有編號）：兩個測試閒置時連跑 60 次全過；CPU 滿載連跑 60 次全過；全套 3 次全過（1,644 tests）。
- 加上 Ponytail 那一行與第二段測試之後（最終內容），10 核心全部用 `yes` 佔滿：
  - `theNewestSniffWinsWhileTheAdRulesCompile` 與 `overlappingSniffsCancelUnlessTheyWaitTheirTurn` 各連跑 60 次，全過。
  - 全套 `swift test` 連跑 3 次全過（1,644 tests／70 suites，27～32 秒）。
- Ponytail：已跑，找到 1 項（排隊的偵測在編譯期間搶先登記，不會被取消），已修並補測試。

## 另一個既有問題（未修，已回報）

`contentRules()` 在 await 編譯之後，才把結果存進 `compiled`，而且沒有確認這段期間 `adBlockList` 有沒有換掉。

如果編譯 A 設定的清單時使用者換到 B 設定：`didSet` 會先清掉 `compiled`，但 A 的編譯回來後又把 A 的規則寫進 `compiled`。之後 B 設定的偵測就會用到 A 的廣告規則，違反 IOS-POC-5S-1「A 的規則不會留在 B 上」。

這個問題在本單之前就存在，不在本單範圍，沒有修改。修法建議：存入前確認 `self.adBlockList == 編譯時的清單`，不同就不存、也不用。
