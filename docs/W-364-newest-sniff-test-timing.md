# W-364 `theNewestSniffWinsWhileTheAdRulesCompile` 負載下偶發失敗：根因與修正

> herdr 工單 W-364（claude-dev-2）。W-363 跑全套時，W-356 新增的這個測試失敗一次：`MediaSnifferTests.swift:229`，`queued.value == nil`。分支 `task/W-364`，底稿 `origin/ios-poc` `81aed600`。只改測試。

## 結論

**是測試的時序問題，不是產品競態。** 產品在這個情況下的行為是正確的。

測試第二段原本的步驟：
1. 開始播放的偵測（設了廣告清單，會停在編譯規則）。
2. `await Task.yield()`。
3. 在測試裡拿掉清單，再開始排隊的偵測。
4. 預期排隊的偵測被播放的偵測取消（回 nil）。

`yield()` 只保證播放的偵測先跑到編譯那一步，不保證測試恢復時編譯還沒回來。main actor 很忙時（全套平行跑），測試可能在編譯回來之後才恢復。這時播放的偵測先登記、先跑；排隊的偵測照設計等它跑完才跑，最後找到自己的串流。這正是 `waitsForTurn` 該有的行為，測試卻判成失敗。

## 重現

- CPU 10 核心全部用 `yes` 佔滿，全套跑 10 次（底 `81aed600`）：這個測試 0 次失敗，偶發機率低。
  - 第 3 次另有 W-357 的 `AdBlockListTests.aListReplacedWhileItCompilesIsNeitherKeptNorUsed` 失敗一次（`:196`）。它也是「`Task`＋`yield()` 後才改清單」，同一類問題。那是 claude-dev 的測試，已回報 Manager，看板 #10309。
- 確定性重現：暫時在 `yield()` 後加 300 毫秒等待，讓編譯一定先回來 → 連跑 10 次，10 次都在同一行失敗（`queued.value == nil`）。證明就是這個空窗。

## 同一根因的另一支：W-357 `AdBlockListTests.aListReplacedWhileItCompilesIsNeitherKeptNorUsed`

- 依 Manager #10311，放在同一個 commit 一起修。
- 原本的步驟：`compiling` 任務開始編譯 A → `await Task.yield()` → 在測試裡把清單換成 B → 預期 `compiling` 回 nil。
- 測試若在 A 編譯回來之後才恢復，A 編完時清單還是 A，照 W-357 的設計就該回 A 的規則，測試卻判成失敗。
- 修法相同：拿掉 `yield()`，換清單改成緊接在 `compiling` 後建立的 `switching` 任務。main actor 依序執行，A 的編譯回覆一定排在換清單之後。

## 修正（`ios/Tests/WebHTVCoreTests/MediaSnifferTests.swift`）

- 拿掉 `yield()`。拿掉清單改成排隊的 `Task` 自己的第一步，並緊接在播放的 `Task` 後面建立。
- main actor 依建立順序執行：播放的偵測先跑到編譯那一步，緊接著就是排隊的偵測。排隊的偵測拿掉清單後不用編譯，直接登記；編譯的回覆一定排在它後面。中間沒有空窗。
- 產品程式、預期結果、時限都沒改。

## 驗證

- 修正後，在測試兩個 `Task` 建立之後加 300 毫秒等待（就是會讓舊寫法失敗的那種延遲）→ 10 次全過。測試已經不受恢復時機影響。
- 仍然鎖得住 W-356 的修正：暫時拿掉 `MediaSniffer.sniffResult` 裡 await 之後的 `collector?.cancel()` → 10 次都在同一行失敗。
- CPU 滿載（10 核心 `yes`）下，`theNewestSniffWins…` 連跑 60 次全過；全套 3 次中 2 次全過（1,647 tests）。
  - 第 3 次跑了 139 秒，所有 WebView 測試與一個下載測試都逾時。當時整台機器 load average 272，遠超過我加的 10 個 `yes`，有其他程式在跑。
  - 我的測試那次失敗在「找到串流」的預期（WebView 整個卡住），本單修的「排隊的偵測被取消」那一行有通過。判斷為環境問題。
- W-357 那支：
  - 舊寫法在 `yield()` 後加 300 毫秒等待：10 次都在 `:197` 失敗（`compiling.value == nil`），證實同一個空窗。
  - 新寫法在換清單後加同樣等待：10 次全過。
  - 暫時拿掉 `contentRules()` 裡 W-357 的 `guard self.adBlockList == adBlockList`：10 次都失敗（三個預期都失敗），仍然鎖得住 W-357 的修正。
- 最終（兩支測試都改好之後），2026-12-03 晚上，機器 load average 108～318：
  - 原因：同時有大量短命的 Xcode Python 程序（每秒好幾個）在跑，不是本單或我的負載。
  - 兩支測試各連跑 60 次：在第 1 次跑滿前就失敗 1 次。失敗的是 `theNewestSniffWins…` 第一段「newer 找到串流」的預期（`:216`），WebView 根本沒載完；本單修的兩行（排隊的偵測被取消、A 的規則不被使用）沒有失敗。
  - 全套：169 項失敗，遍及站台、下載、網路等無關測試，都是 5 秒左右逾時。
- **未完成**：機器恢復正常負載後，要再跑一次「兩支測試各 60 次」與全套 `swift test`。目前能證明修正的是上面的確定性對照（加延遲／拿掉產品修正），它們不受負載影響。
