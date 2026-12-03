# W-357 MediaSniffer：編譯廣告規則期間換設定，A 的規則被存給 B

> herdr 工單 W-357（claude-dev），來自 W-356 文件的「另一個既有問題」。分支 `task/W-357`，以 `42c1ffe9` 為底（0.1.123 合併後的 ios-poc）。

## 問題

`MediaSniffer.contentRules()` 的流程：
1. 等 WebKit 編譯目前的廣告清單（`adBlockList`）。
2. 把結果存進 `compiled`。

存之前沒有確認這段期間清單有沒有換掉。

假設編譯 A 設定的清單時，使用者換到 B 設定：
- `adBlockList` 的 `didSet` 會先清掉 `compiled`；
- 但 A 的編譯回來後，又把 A 的規則寫進 `compiled`，也交給要求它的那次偵測；
- 之後 B 設定的偵測都直接用 `compiled` 裡 A 的廣告規則。

這違反 IOS-POC-5S-1「A 的規則不會留在 B 上」。

## 修正（`ios/Sources/WebHTVCore/MediaSniffer.swift`，一行）

編譯回來後，`self.adBlockList` 如果已經不是開始編譯時那份，就回 nil：不存進 `compiled`，也不交給這次偵測。

- 回 nil 時，那次偵測照常進行，只是不擋廣告，和沒有清單或編譯失敗時一樣。
- 下一次偵測會編譯 B 自己的規則。
- `MediaSniffer` 標了 `@MainActor`，比對和寫入之間沒有 await，不會被插隊。
- 編譯期間換成 B 再換回 A（A→B→A）時，比對相等，存進去的是 A 自己的規則，結果正確。

## 呼叫端

`contentRules()` 是 private，只有 `sniffResult`（281 行）和測試用的 `compiledRulesForTesting` 呼叫。

`sniffResult` 拿到 nil 時，就建立不帶廣告規則的 `Collector`。W-356 的編號、取消與排隊邏輯都在這個 await 之後，不受影響。

## 測試（`ios/Tests/WebHTVCoreTests/AdBlockListTests.swift`）

新增 `aListReplacedWhileItCompilesIsNeitherKeptNorUsed`（`@MainActor`、`.oneWebViewAtATime`）：
1. 設 A，開一個 Task 去編譯；`Task.yield()` 讓它跑到編譯的 await。
2. 換成 B。
3. 檢查三件事：
   - 編譯回傳 nil；
   - `compiled` 是 nil；
   - 下一次編譯出來的是 B 的規則（identifier 等於 B）。

結果：

- **修正前：連跑 10 次，10 次都失敗**，三個檢查全部不成立：回傳了 A、存了 A、下一次拿到的還是 A。
- 修正後，這個測試和原本的 `switchingConfigurationsNeverLeavesTheOtherOnesRulesBehind` 一起連跑 10 次，全部通過。
- 全部 `swift test`：1650 個測試、70 個 suite 通過（`~/.cache/w357-swifttest.txt`）。

## 其他

- Ponytail（ponytail-review，最終 diff）：沒有發現，Ship。
- 未驗證：實機與 App 內實際換設定的情境（依規定不裝實機）。這個流程由單元測試直接重現。
