# W-374 「下一集」等待進行中預解析的上限

看板工單是 W-373，分支、task guard 與文件用 W-374，因為 W-373 這個編號在看板上已有其他用途。基準是 `origin/ios-poc` `42047c18`（0.1.128 發布）。

## 問題

W-372（`2c8660dd`）在 `PlaybackSession.stepEpisode` 加了 `if forward { await prefetchTask?.value }`：按「下一集」時，如果下一集的預解析還在進行，就等它完成，避免同一集被解析兩次。reviewer-2 補審指出這個等待沒有上限：

- 預解析卡住時，「下一集」要等到來源自己逾時。
- 預解析最後失敗時，還要再做一次即時解析，等待時間會疊加。這比 W-372 之前直接做即時解析更慢。

## 修正

- `PlaybackPrefetchGate.handoffWait = 3 秒`、`PlaybackPrefetchGate.awaitPrefetch(_:limit:)`（`ios/Sources/WebHTVCore/PlaybackNetworkPolicy.swift`）。行為如下：
  - 預解析在上限內完成（成功或失敗），就立刻結束等待。
  - 超過上限就取消預解析，回答「沒完成」。
  - 不等被取消的工作真的停下來，因為爬蟲不一定會響應取消。這和 `AggregateSearch.race` 不用 task group 的理由相同。
- `stepEpisode` 改呼叫 `awaitPrefetch(prefetchTask)`。超過上限時，`start(_:flag:usingPrefetch:)` 的 `take` 拿不到東西，就照原本流程立即做即時解析。所以「下一集」本身最多等 3 秒，之後就開始即時解析。但爬蟲站例外，見文末第三個提交的「限制」。
- `prefetchNextEpisode`：解析回來後、以及 `catch` 裡，先檢查 `Task.isCancelled`。被取消的預解析不寫 `store`，也不寫 `failed()`。這樣晚到的結果不會被當成命中，也不會把下一集剛開始的預解析標成失敗（`failed()` 會清掉目前的 `resolving`）。

**為什麼是 3 秒：**
- 預解析最早在當集播到 10 秒才開始，所以按「下一集」時，正常的預解析通常已經跑了好幾秒。
- 還沒完成的，多半是慢或卡住的來源。繼續等只會疊在之後的即時解析上。
- 3 秒是使用者按鍵後還能接受的停頓，也是 Manager 派工時建議的值。
- 代價：剛好需要 3～4 秒的預解析會被切掉並重做一次。但即使重做，總時間也有上限，不會像原本那樣沒有上限。

範圍：只改「下一集」按鈕的等待。下列都不動：
- 預載條件（20／10 秒門檻、90 秒窗口、直連與健康短集條件）。
- 任何站點或解密線。
- 片尾自動下一集（`finished()`）在第一個提交時沒動，後來依 Manager #10591 由第二個提交處理，見文末。

## 驗證

- 單元測試（`PlaybackNetworkPolicyTests`），三項：
  - `aPrefetchThatFinishesInTimeIsWaitedFor`：預解析很快完成，會被沿用，不會等到上限。
  - `aFailedPrefetchEndsTheWaitAtOnce`：預解析立刻失敗，等待立刻結束，接著即時解析；`nil` 也一樣。
  - `aStuckPrefetchIsCutOffAtTheLimitAndCancelled`：預解析不理會取消、要跑 8 秒時，等待在上限（200 毫秒）結束，而且預解析已被取消。
  - 時間上下界刻意放寬：第一版用 1 秒上界，在全套平行測試下等待被延遲到約 1.5 秒而失敗，所以改成 5 秒內。這仍能區分「等到上限」和「沒等」。
- L3：`swift test --package-path ios --jobs 5` 共 1,656 項、69 個套件通過。
- L3：ARM64 Debug Simulator `xcodebuild` BUILD SUCCEEDED。
- L5（實際按「下一集」量切集時間）未驗證。

## 回復

revert 本單一提交，就會回到 W-372 沒有上限的等待。

## Ponytail 審查

沒有必修項目。已核對下列四點：
- 繼續等待的接續點（continuation）在兩個競賽工作開始前就先放好，所以不會有結果比它早到而遺失。
- 預解析已存好位址才遇到上限時，`take` 仍然拿得到，照樣算命中。之後被取消的工作因為 `miss` 不再是 nil，不會再去預抓影片開頭。
- 晚到的結果不寫 `store`，也不寫 `failed()`。
- 測試的時間上下界放寬後，在全套平行測試下也穩定通過。

記錄但不處理：
- `awaitPrefetch` 和 `AggregateSearch.race`／`FirstRace` 是相似的寫法，但回傳型別不同。合併需要改到聚合搜尋，超出本單範圍。
- 等待的計時器在預解析提早完成後，仍會睡滿 3 秒才結束，無害。
- App 端的 `Task.isCancelled` 防護沒有單元測試，因為 App 沒有測試目標，只用編譯驗證。

## 第二個提交：片尾自動下一集也套用上限（Manager #10591）

`PlaybackSession.finished()` 的 `await prefetchTask?.value` 是 IOS-POC-15D 就有的等待，同樣沒有上限：片尾預解析卡住時，自動下一集會停在當集結尾，等到來源自己逾時。改成同一個 `awaitPrefetch(prefetchTask)`，超過 3 秒就取消預解析，接著照原流程（`advance` → `step(forward:)` → `start`）即時解析。

- 原本等待的用意是避免同一集的兩個解析互相取消對方的嗅探。超過上限時預解析已被取消，即時解析開始新的嗅探頁面時會取代舊的，不會反過來被舊的取消。
- WebHome 內嵌播放清單（`items`）的路徑也會經過這個等待。這條路徑不會建立預解析，`prefetchTask` 是 nil，會立刻結束，行為不變。
- 測試：`afterACutOffTheHandoffResolvesLiveAndTheLateAnswerIsDropped`。等待逾時後，`take` 拿不到東西，所以會改走即時解析，同時清掉 `resolving`。被取消的預解析晚到的 `store` 不會留下任何東西，也不會變成命中。這是「下一集」和片尾自動下一集共同依賴的狀態約定。
- L3：`swift test --package-path ios --jobs 5` 共 1,657 項、69 個套件通過。
- L3：ARM64 Debug Simulator `xcodebuild` BUILD SUCCEEDED。
- L5 未實測。
- Ponytail 審查（第二個提交）：沒有必修項目。已核對兩條路徑：
  - `advance` 走 `step(forward: true)`，再到 `start(usingPrefetch: true)`；逾時後 `take` 拿不到東西，改走即時解析。
  - 內嵌播放清單路徑不會建立預解析，所以等待立即結束。

## 第三個提交：已取消的預解析不得搶走即時解析的嗅探（reviewer-2 #10605 退回）

reviewer-2 指出：3 秒上限到時呼叫的 `prefetch.cancel()` 並不會讓工作停下。`MediaSniffer.sniffResult` 一進來就先 `newest += 1`，接著 `collector?.cancel()`，到很後面才檢查是否已取消。如果被取消的預解析在即時解析開始之後才進入嗅探，會發生：
- 它會被算成「最新的嗅探」，取消即時解析正在跑的嗅探。
- 按「下一集」時會顯示「下一集無法播放」。
- 片尾自動下一集時 `advance` 失敗，直接關閉播放器。
- W-374 之前兩條路徑都會等預解析跑完，所以這是本單造成的回歸。

修正（`ios/Sources/WebHTVCore/MediaSniffer.swift`）：`sniffResult` 在 `newest += 1` 之前、以及 `contentRules()` 編譯完之後，各檢查一次 `Task.isCancelled`，已取消就回 nil，不佔位、不取消別人。已放棄的呼叫者（IOS-POC-56 的語意）本來就不需要結果，所以其他呼叫端不受影響。程式內其他「新的取代舊的」機制只有離線下載的 generation，不在解析路徑上。

測試：`MediaSnifferTests.aCancelledSniffNeverReplacesTheOneRunning`（`.oneWebViewAtATime`）。
- 情境：一個嗅探正在跑，另一個在進入嗅探前已被取消。
- 預期：被取消的那個回 nil，正在跑的那個仍拿到自己的串流。
- 把 `MediaSniffer.swift` 暫時還原成修正前，這個測試會失敗（正在跑的嗅探被取消）；套用修正後通過。

驗證：
- L3：`swift test --package-path ios --jobs 5` 共 1,658 項、69 個套件通過。
- L3：ARM64 Debug Simulator `xcodebuild` BUILD SUCCEEDED。
- L5 未實測。

**限制（Ponytail 審查發現，更正上文）：**
- PY 和 JS 爬蟲每個站各有一條串行佇列（`PythonSpiderRuntime` 的 `webhtv.python.<siteKey>`、`JavaScriptSpiderRuntime` 的 `webhtv.spider.<name>`），Python 的呼叫無法從外部中止。
- 所以爬蟲站的預解析如果卡在 `playerContent` 裡，取消之後，同站的即時解析仍要排在它後面。總時間會是：3 秒，加上卡住的呼叫剩下的時間，再加上即時解析。
- 這和 W-374 之前「等它跑完、失敗再即時解析」相同，沒有更慢。原生 CMS、直連等不經爬蟲佇列的來源，才有「3 秒後立即即時解析」的效果。
- 要真正縮短，需要讓爬蟲呼叫可以逾時或中止，屬於另一個範圍，本單不處理。

Ponytail 審查（第三個提交）：程式沒有必修項目。上面這項文件說法過頭的問題已更正。
