# W-365 公開版加回 Java 執行環境（反轉 W-362）＋授權補件 W-361

> herdr 工單 W-365（claude-dev-2）。準備 0.1.126。合併候選分支 `merge/0.1.126`，底稿 `origin/ios-poc` `8d686583`。未推送、未發佈。

## 使用者決定（2026-12-04，經 Manager #10343）

- 公開版加回 JVM，授權風險由使用者自行承擔，下一版照此發佈。
- JVM 沿用既有 prerelease `jvm-ios-zero-c1ed06aa-webhtv.1`，`third_party/jvm-ios-lock.json` 不變。
- 發佈流程回到 W-346 的樣子：必含 JVM，並檢查授權檔。

## 合併候選內容（依序）

1. fast-forward W-364 `ec898642`（兩支編譯空窗測試不再依賴恢復時機）。
2. `3a72dc61`：反轉 W-362 `1fbeb05f`。
   - W-362 動過的每條程式路徑都回到倒回前的 `3708fcda`，0 行差異：`ios/JarRuntime`、`ios-jvm-build.yml`、lock、JAR 路徑與開關、要求 JVM 的 release workflow、Xcode 專案。
   - W-362 文件保留，加上「已反轉」說明；W-337／W-338／W-346 文件的「已倒回」說明隨反轉拿掉。
   - 設定排序（W-352）：`jarRuntime` 區塊回來。0.1.125 存下、沒有這個 id 的順序，會把它插回預設位置（「YouTube 直接播放」之後），其他順序不變。新測試 `anOrderSavedWithoutTheJarRuntimeSectionGetsItBackAfterYouTube`。
3. `c8282c33`：合入 W-361 `4489ed10`，乾淨合併。
   - 19 份授權全文與通知，`THIRD_PARTY_NOTICES` 逐檔列出授權（HotSpot 標為 GPL-2.0-only）。
   - `org.json` 改過的檔案加上修改註記。
   - release workflow 解開固定版 JVM 後覆蓋授權檔，並在 App 裡檢查 6 份。
   - `package-runtime.sh` 與 `ios-jvm-build.yml` 讓之後重建的 ZIP 也帶授權檔。
4. 本 commit：調整 W-363。
   - `StorageMaintenance.cachesKeep` 加入 `jar-runtime`：那是 JAR 爬蟲的快取（JAR、轉換後的類別、爬蟲的檔案與偏好），「清除無效檔案」不再列它。
   - JVM 在 tmp 留下、超過一小時且下載閒置時的過期檔，照原本的 tmp 規則清除。
   - W-363 的測試改為「保留 jar-runtime、清掉 tmp 過期檔、不認得的 Application Support 照舊保留」。

## 授權

W-361 文件列的不相容兩項（HotSpot 的 GPL-2.0-only 檔案靜態連進 GPLv3 App；Yingxia 的 GPL-3.0-only 修補改了 GPL-2.0 檔案）仍然存在。使用者已決定自行承擔。

## 驗證

（見下方）
