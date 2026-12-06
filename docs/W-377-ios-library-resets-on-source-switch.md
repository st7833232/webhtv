# W-377 切換設定來源時，片庫從頭重新載入

- 分支 `claude/kind-dirac-ojjljm`，從 ios-poc `c012f238` 開。
- Lane：quick-fix。

## 1. 問題

使用者回報（2026-12-06）：切換設定的來源後，片庫停留在上次的狀態，沒有重新載入。

## 2. 原因

- 只有 `HistoryView` 會因來源改變而重新讀取：它的 `.task(id: HistoryLoad(source:selected:))` 是 W-331 加的。
- `FavoritesView` 只在重新進入分頁時重新讀取（`.task(id: isSelectedTab)`），來源改變不會觸發。
- 片庫分頁的 `NavigationStack` 沒有隨來源重置。在 iOS 26 的保留分頁、以及舊版的原生 `TabView` 中，分頁的導覽狀態都會保留，所以切換前停在舊來源的詳情頁時，切換後仍然停在那裡。區段選擇與捲動位置也都維持原狀。

## 3. 做法

- `appTab(1)` 的 `NavigationStack` 加上 `.id(source.identity)`。來源改變時，整個片庫分頁從根頁重建，`LibraryView`、`FavoritesView`、`HistoryView` 的 `.task` 都會以新來源重新執行。
- 舊頁面消失時，`TabReturnTarget` 會在 `onDisappear` 解除註冊，所以「點分頁返回上一層」不會指向舊頁面。
- 同一個來源重新整理時 `identity` 不變，不會重置；只有切換到另一個來源才會。
- 其他分頁（首頁、搜尋、下載、設定）不變。

## 4. 驗證

- 本機沒有 Swift，**尚未編譯**，只做了 diff 靜態審查。`.id(_:)` 是 SwiftUI 的標準用法，`source.identity` 是 `String`。
- 實機待確認：
  1. 在片庫打開某部作品的詳情頁，到設定切換到另一個來源，再回到片庫：應該回到片庫首頁，收藏與觀看記錄都是新來源的。
  2. 切回原本的來源時，同樣重新載入。
  3. 同一個來源下拉重新整理設定，片庫不會被重置。
- Ponytail：unavailable / skipped（此環境沒有提供）。

## 5. 風險

- 切換來源時，片庫原本選的區段（收藏或觀看記錄）會回到預設。這符合「重新載入、不停留在上次狀態」的要求。

## 6. 回復

`git revert <W-377 commit>`。

## Recovery anchor

- 狀態：程式碼與文件已完成，尚未編譯。
- 下一步：取得授權後推送並發佈，實機確認切換來源後片庫回到根頁並重新載入。
