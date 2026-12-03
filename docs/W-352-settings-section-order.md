# W-352 設定頁區塊自訂順序（拖曳調整）

## 計畫

- **做法**：設定頁的每個區塊對應一個穩定 id（`SettingsSection`，`ios/Sources/WebHTVCore/SettingsSectionOrder.swift`）。`SettingsView` 照存好的順序 `ForEach` 出各區塊，每個區塊的內容與行為原封不動地搬進 `settingsSection(_:)` 的 `switch`。
- **入口**：設定頁右上角「調整順序」，打開 `SettingsOrderView`。這一頁用 SwiftUI `List` 的 `onMove`，固定在 EditMode，每列右側有拖曳把手；頁底有「恢復預設順序」。入口放在導覽列而不是新增一個區塊，所以沒調整過的人看到的頁面除了這顆按鈕之外完全不變。
- **預設順序**：就是 0.1.122 的順序：外觀、預設播放器、預設播放速度、內容來源、已存來源、設定來源、智慧去廣、YouTube 直接播放、原版 JAR 爬蟲（試驗，只有 JVM 建置）、日文翻譯（iOS 18 起）、離線下載、儲存空間、線上字幕來源、開發者、爬蟲工具。
- **儲存位置**：`UserDefaults.standard` 的 `webhtv.settings.sectionOrder`，存 id 字串陣列，不存索引。
- **合併規則**（`SettingsSection.merge`）：
  - 不認得的 id 略過（以後移除的區塊）；
  - 重複的 id 只取第一個；
  - 存的順序裡沒有的區塊（以後新增的區塊，或這台機器上不顯示的區塊），插在預設順序中它前面最近的那個區塊後面；前面沒有區塊的就放第一個。
- **條件顯示**：開發者（有站才顯示）、已存來源（有存才顯示）、JAR（只有 JVM 建置）、日文翻譯（iOS 18 起）照原條件顯示。拖曳頁不列這個建置或 iOS 版本根本不會顯示的區塊（JAR、iOS 17 的日文翻譯）；它們拖曳後由 `merge` 放回預設位置。
- **舊版升級**：舊版沒有這個 key，升級後看到的就是預設順序。
- **回復方式**：
  - 「恢復預設順序」會刪掉這個 key；
  - 「初始化 WebHTV」用 `removePersistentDomain` 清掉整個 UserDefaults，排序也一起回到預設；
  - 程式回退只要還原這個 commit；殘留的 key 不會被讀取。

## 驗證（2026-12-03，底 `17c73fab`）

- 單元測試 `SettingsSectionOrderTests`（5 個）：
  - 沒存過就是現行順序；
  - 存的順序重開後保留；
  - 缺少的區塊插回預設位置；
  - 移除與重複的 id 被略過；
  - 恢復預設後 key 被刪除，順序回到預設。
- `swift test` 全部：1648 個測試、70 個 suite 通過（`~/.cache/w352-swifttest.txt`）。
- App 建置：Debug Simulator 建置成功。
- Simulator（iPhone 17、iOS 27，Debug 建置，截圖在 `.herdr-synapse/webhtv-dev/artifacts/w352/`）：
  - 01 調整前：與 W-349 的截圖相同，右上多了「調整順序」，plist 裡沒有這個 key；
  - 02 拖曳中：從錄影取出的畫面，「日文翻譯」被拖起；
  - 03 拖曳後：拖曳頁順序為日文翻譯、離線下載、外觀…；
  - 04 立即生效：回到設定頁，日文翻譯、離線下載排在最前面；
  - 05 重開後保留：terminate 再 launch（pid 80897 → 90474），順序不變，plist 存的是 `translation, offline, appearance, …`；
  - 06 恢復預設：按下後按鈕變灰，順序回到預設；
  - 07 恢復預設後的設定頁：從外觀開始，與 01 相同，plist 的 key 已刪除。
- Ponytail（ponytail-review，最終 diff）：
  - 發現 1 項：拖曳頁的列底色是系統灰，和設定頁不一致；已改成和設定頁一樣用 `Group` 套 `appSurface`，並重新建置、重拍 02–07；
  - 其餘沒有發現，Ship。
- 未驗證：
  - 實機（依規定不裝實機）；
  - JVM 建置裡 JAR 區塊的拖曳（Simulator 用的是不含 JVM 的 Debug 建置），這部分由 `merge` 與單元測試涵蓋；
  - iOS 17 上隱藏日文翻譯的情況，同樣只由 `merge` 涵蓋。
