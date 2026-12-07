# W-381 AVPlayer 子母畫面補上 willStop 防護（工單 W-379）

> herdr 工單 W-379（claude-dev-2），分支 `task/W-381`，底稿 `origin/ios-poc` `ddf9a1a4`（0.1.139）。未推送。

## 問題與實際影響

- 來源：W-380 文件 §「修正提案」第 4 點。
- AVPlayer 子母畫面的 `Coordinator`（`ios/WebHTVApp/Sources/WebHTVApp.swift`）回到前景時，會在 `appDidBecomeActive()` 裡把 `allowsPictureInPicturePlayback` 關掉再打開，用來結束還開著的小視窗。它用 `PictureInPictureForegroundRestoreState` 確保每個子母畫面只結束一次。
- 但這個 `Coordinator` 沒有實作 `playerViewControllerWillStopPictureInPicture`，`restoreUserInterface…` 也沒有標記，所以 `pictureInPictureWillStop()` 從來沒被呼叫。
- 可見的影響：觀眾按小視窗的「回到 App」時，系統已經在結束子母畫面、播放放大回 App 的動畫。這時 App 一回前景又關一次，等於在動畫中途第二次結束子母畫面。
  - MPV 也有同一個時序競爭：IOS-POC-17H-4 從實機錄影逐格看到，放回動畫之前整個 App 畫面先閃 1 格（約 17 ms），之後 MPV 加了 willStop 防護（`35eeebad`）。
  - AVPlayer 走的是同一個系統元件，也用同一個「回前景再關一次」的做法，差別只是關法：MPV 呼叫 `stopPictureInPicture()`，AVPlayer 切換 `allowsPictureInPicturePlayback`。
  - **AVPlayer 這邊的閃爍沒有實機錄影**，屬於依同一機制推定的影響。
- 不受影響的路徑：
  - 點 App 圖示回來：系統不會先結束子母畫面，`willStop` 在 App 自己關掉之後才來，標記只是多設一次，`didStop` 會清掉。
  - 在背景按小視窗的 ✕：同上，`didStop` 清掉。

## 修正

比照 `MPVEngine.swift` 的 `MPVPictureInPicture`（`pictureInPictureControllerWillStopPictureInPicture` 與 `restoreUserInterface…` 都呼叫 `pictureInPictureWillStop()`）：

1. 新增 `playerViewControllerWillStopPictureInPicture`：記 `[pip] native will stop`，呼叫 `foregroundRestore.pictureInPictureWillStop()`。
2. `restoreUserInterfaceForPictureInPictureStopWithCompletionHandler` 先呼叫 `pictureInPictureWillStop()` 再 `completion(true)`。IOS-POC-36 記錄過 `willStop`／`restore…`／`didStop` 與 `didBecomeActive` 的先後不固定，兩處都標記才能涵蓋。

沒有改 `MPVEngine.swift`，也沒有改共用的狀態型別。

## 驗證

- 狀態規則的單元測試早已存在：`PictureInPictureForegroundRestoreStateTests.aSystemInitiatedStopLeavesNoForegroundRequest` 驗證「willStop 之後，回前景不再要求結束；下一次子母畫面重新計算」。這次讓 AVPlayer 也走到同一條規則，所以沒有另寫重複的測試。
- L3：
  - Debug／Simulator 建置：`BUILD SUCCEEDED`，改動的這幾行沒有新警告。
  - `swift test`：1,670 tests／69 suites，1 項失敗，與本次無關：`TaiwanDisplayWiringTests.everyViewThatCallsZhTWRedrawsWhenTheConverterArrives` 指出 `PythonVersionsView` 呼叫 `zhTW` 卻沒有訂閱 `TaiwanDisplay`。這個畫面是 `1e8c09e5` 新增的，底稿 `ddf9a1a4` 就已失敗；本次沒有動到它，已另外回報 Manager。
- Simulator：iOS 27 模擬器 `isPictureInPictureSupported() == false`（W-379 第 13 節記錄的 `[pip] supported false`），子母畫面無法在模擬器開啟，**沒有 Simulator 的子母畫面證據**。
- L5（實機，未驗）：AVPlayer 播放中退背景開子母畫面，按小視窗「回到 App」10 次。驗收條件：
  - 放大動畫前不閃 App 畫面；
  - log 依序出現 `[pip] native will stop`、`[pip] native did stop`；
  - 回來後畫面與播放正常。
- Ponytail（ponytail-review）：沒有發現問題，可以合入。它逐一核對了各種收掉小視窗的方式：按「回到 App」、點 App 圖示、在背景按 ✕，以及下一次再開子母畫面。沒有驗的是實機上閃不閃。

## 回復

`git revert`。
