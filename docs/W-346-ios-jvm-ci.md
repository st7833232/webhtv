# W-346 發布流程取得 Java 執行環境（CI 建置與釘選 JVM 產物）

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

- [ ] commit 1：workflow＋lock（無產物）＋暫時觸發；push `task/W-346` 觸發建置。
- [ ] commit 2：lock 填入產物 URL／SHA，拿掉暫時觸發。
- [ ] 對 `task/W-346` dispatch `ios-sidestore-release.yml`（`dry_run=true`），確認 IPA 內有 JVM，記錄 IPA 大小。
