# W-346 發布流程取得 Java 執行環境（CI 建置與釘選 JVM 產物）

> **已倒回（W-362，2026-12-03）**：使用者決定倒回今天的 JAR 執行環境（授權問題見 W-360、W-361）。本文件描述的程式、CI 與產物都已從 ios-poc 移除，文件保留作紀錄。倒回前的完整狀態在本機分支 `ios-poc-jar-runtime`（`3708fcda`），恢復方式見 `docs/W-362-revert-jar-runtime.md`。

> herdr 工單 W-346（claude-dev-2）。使用者 12-03：讓 GitHub 發布流程能取得 Java 執行環境，下一版發布要真的有 JAR 功能。

## Recovery anchor

- 目標：CI 建出 W-338 的 JVM 產物（Zero＋libffi＋jlink 映像＋宿主＋DEX 轉換器），以 SHA 釘選；發布流程下載、驗證後放進 IPA，缺少或不符就失敗。開關仍預設關。
- 分支 `task/W-346`，底稿 `origin/ios-poc` `fa164afc`。不動 `PythonSpiderRuntime` 與 pbxproj（W-345 在改）。
- 檔案：`third_party/jvm-ios-lock.json`、`.github/workflows/ios-jvm-build.yml`（新）、`.github/workflows/ios-sidestore-release.yml`、`ios/JarRuntime/build/package-runtime.sh`（轉換器 jar 改從 `build/runtime` 取）、`ios/JarRuntime/THIRD_PARTY_NOTICES.md`（對應原始碼說明）。
- 唯一下一步：見文末「進度」。

## 設計（照 libmpv 的既有模式：`ios-libmpv-build.yml`＋`third_party/mpv-ios-lock.json`）

1. `third_party/jvm-ios-lock.json` 釘選所有輸入：openjdk/mobile `c1ed06aa`＋patch SHA、libffi 3.4.8、Temurin 26.0.2.1+1 boot JDK、Xcode 26.6、DEX 轉換器版本 `d2j2.4.39-w342.1`。`artifact` 段記錄發布後的 URL、bytes、SHA-256、commit、run。
2. `ios-jvm-build.yml`（macos-26）：
   - 先確認建置腳本裡的版本與 SHA 和 lock 相同，不同就失敗。
   - 依序：Gradle 建置並測試 dex2class（`runtimeJars`）→ `build-zero.sh ios`（含 libffi）→ `build-host-tools.sh`（同版 jlink）→ `package-runtime.sh ios`。
   - 檢查產物必備檔案與 `_webhtv_jvm_start`；記錄 `pthread_jit_write_protect_np` 的參照數（無 JIT 檢查）。
   - 打包 `jvm-ios-iphoneos.zip`（只要裝置版）並寫 `build-manifest.txt`，發到 prerelease `jvm-ios-zero-c1ed06aa-webhtv.1`。tag 已存在就失敗，不覆蓋。
3. `ios-sidestore-release.yml`：
   - 建置前「Fetch the JVM runtime」：lock 沒有產物、下載失敗或 SHA 不符都會失敗，不會悄悄發出沒有 JVM 的版本。
   - 建置後「Check the JVM runtime is in the app」：app 內要有 `lib/lib/modules`、`jarhost/host.jar`、`jarhost/dex2class.jar`、`jarhost/THIRD_PARTY_NOTICES.md` 與 `_webhtv_jvm_start` 符號。
   - 新增 `dry_run` 輸入：乾跑時只建置、驗證並把 IPA 上傳為 workflow artifact，不建 Release、不改 `source.json`。push 觸發時 `inputs.dry_run` 為空，行為和原本相同。
4. GPL 對應原始碼：腳本與 patch 在 repo；`THIRD_PARTY_NOTICES.md`（會隨 IPA 放在 `jarhost/`）寫明對應原始碼＝發布 commit 的 repo＋lock 釘選的上游。
5. 第一次建置的限制：GitHub 只能 dispatch 預設分支（`ios-poc`）上已有的 workflow，所以 `ios-jvm-build.yml` 先帶一個只對 `task/W-346` 的暫時 push 觸發。拿到產物後第二個 commit 填入 lock 的 `artifact`，並拿掉這個觸發。

## 進度

- [x] commit 1 `e81d4cd7`＋Ponytail 修正 `5176bdca`（pipefail 下 `grep -q` 會讓 nm 收到 SIGPIPE 而誤判失敗；`W338_WORK` 資料夾先建立）。Manager push 後由暫時觸發建置。
  - run 47014960604：第一次排隊 15 分鐘沒有分到 macOS arm64 runner，被取消（GitHub 容量不足，與程式無關）；rerun 後成功，建置 15m43s。
  - 腳本與 lock 釘選一致；dex2class 測試通過；產物解開 56 MB，zip 17,616,746 bytes，sha256 `720bfd3c…3b88`，與 release asset digest 及 `build-manifest.txt` 相同；`libwebhtvjvm.a` 沒有參照 `pthread_jit_write_protect_np`（0）。
  - prerelease `jvm-ios-zero-c1ed06aa-webhtv.1`，tag 指向 `5176bdca`。
- [x] commit 3：lock 填入產物 URL／bytes／SHA／commit／run，拿掉暫時觸發（之後只能從 `ios-poc` 以 `workflow_dispatch`＋`publish` 發布新版）。
- [x] 乾跑：0.1.119 正式發布（run 47017326101）完成後，對 `task/W-346` `a8863797` dispatch `ios-sidestore-release.yml`（`dry_run=true`）→ run 47023020473 成功（11m41s）。
  - Fetch the JVM runtime：`jvm-ios.zip: OK`（SHA 相符）。Check the JVM runtime is in the app：通過，java.home 29 MB、jarhost 1.0 MB，`_webhtv_jvm_start` 在 app 主程式內。
  - 建 Release、驗 Release URL、推 `source.json`、Release summary 四步都是 skipped；Release 清單沒有新增；IPA 只上傳成 workflow artifact `dry-run-WebHTV-0.1.118-119.ipa`（保留 3 天）。
  - **IPA 54,269,835 bytes**，0.1.119（無 JVM）為 36,848,059 bytes，**增加 17,421,776 bytes（約 +16.6 MiB，+47%）**。乾跑分支的程式比 0.1.119 舊兩個 commit（W-345、W-347），對大小影響可忽略。
- [x] 合併候選：`merge/W-346`＝`origin/ios-poc` `2bdcd681`（0.1.119 發布後）`merge --no-ff` W-346，乾淨合併，只動 W-346 的 6 個檔；`swift test` 1,639 tests／70 suites 全過。
- Ponytail：已跑（`e81d4cd7`），修正兩項（`5176bdca`）。
- 開關仍預設關（W-338 的設定，本單未動）；GPL 對應原始碼說明在 `THIRD_PARTY_NOTICES.md`，隨 IPA 放在 `jarhost/`。
