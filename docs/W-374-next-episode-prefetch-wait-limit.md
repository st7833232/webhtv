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
- `stepEpisode` 改呼叫 `awaitPrefetch(prefetchTask)`。超過上限時，`start(_:flag:usingPrefetch:)` 的 `take` 拿不到東西，就照原本流程立即做即時解析。所以總等待最多是 3 秒加上原本的即時解析時間。
- `prefetchNextEpisode`：解析回來後、以及 `catch` 裡，先檢查 `Task.isCancelled`。被取消的預解析不寫 `store`，也不寫 `failed()`。這樣晚到的結果不會被當成命中，也不會把下一集剛開始的預解析標成失敗（`failed()` 會清掉目前的 `resolving`）。

**為什麼是 3 秒：**
- 預解析最早在當集播到 10 秒才開始，所以按「下一集」時，正常的預解析通常已經跑了好幾秒。
- 還沒完成的，多半是慢或卡住的來源。繼續等只會疊在之後的即時解析上。
- 3 秒是使用者按鍵後還能接受的停頓，也是 Manager 派工時建議的值。
- 代價：剛好需要 3～4 秒的預解析會被切掉並重做一次。但即使重做，總時間也有上限，不會像原本那樣沒有上限。

範圍：只改「下一集」按鈕的等待。下列都不動：
- 預載條件（20／10 秒門檻、90 秒窗口、直連與健康短集條件）。
- 任何站點或解密線。
- 片尾自動下一集（`finished()` 的 `await prefetchTask?.value`）。這個等待早在 IOS-POC-15D 就有，不是 W-372 新增的，也不在本單範圍，另外回報給 Manager。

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
