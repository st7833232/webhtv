# W-382 「Python 版本」畫面跟著繁體轉換器更新（工單 W-380）

> herdr 工單 W-380（claude-dev-2），分支 `task/W-382`，底稿 `origin/ios-poc` `ddf9a1a4`（0.1.139）。未推送。

## 問題

`swift test` 在底稿就有 1 項失敗：`TaiwanDisplayWiringTests.everyViewThatCallsZhTWRedrawsWhenTheConverterArrives`。

- `PythonVersionsView` 是 `1e8c09e5` 新增的畫面，它用 `zhTW` 顯示文字，卻沒有持有 `TaiwanDisplay.shared`。
- 繁體轉換器晚一點才載入時，這個畫面不會重畫，可能停在轉換前的簡體字，直到別的原因讓它重畫（W-251 的規則）。

## 修正

在 `PythonVersionsView` 加上一行 `@ObservedObject private var displayModel = TaiwanDisplay.shared`，和其他 20 多個畫面一樣。

## 驗證

- `swift test`：1,670 tests／69 suites 全部通過，`TaiwanDisplayWiringTests` 恢復通過。
- App（Debug／Simulator）建置：`BUILD SUCCEEDED`。
- Ponytail（ponytail-review，已執行）：沒有發現問題，可以合入。只多一行，寫法和 `HomeView` 等訂閱 `TaiwanDisplay` 的畫面相同。

## 回復

`git revert`。
