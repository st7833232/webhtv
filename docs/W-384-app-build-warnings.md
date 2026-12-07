# W-384 清除 App 編譯警告（0.1.140 建置紀錄第 1～7 類）

看板工單 W-382，分支與文件用 W-384，基準 `origin/ios-poc` `c64f058d`。警告清單：`artifacts/warnings-0.1.140/warnings.txt`（run 47740874024）。沒有動 `ios/Tests`（claude-dev-2 的 W-383 在清）。

| 類 | 位置 | 修法（真修，沒有只消音） |
|---|---|---|
| 1 | `HTTPHost.swift:64-78` | 原本由 completion handler 直接改外部的 `result`、`failure`。逾時後呼叫端已經回傳 `result`，handler 仍可能在 session 的 queue 上繼續寫，形成資料競爭。改成加鎖的 `Outcome`：handler 只透過 `finish` 寫入，呼叫端用 `take` 取出，之後內容就不再改變。逾時結果固定帶 `"error": "timeout"`，正常回應與錯誤時的欄位都和原本相同。 |
| 2 | `JavaScriptSpiderRuntime.swift:64` | `text(_:_:)` 的參數改成 `[any Sendable]`。所有呼叫端傳的都是 String、Bool、`[String]`、`[String: String]`，本來就是 Sendable，跨到 JS 的 queue 時不再是 non-Sendable 的 `[Any]`。 |
| 3 | `AssrtWebProvider.swift:275/394/397`、`PythonBoot.swift:24` | 移除多餘的 `nonisolated(unsafe)`：`NSRegularExpression?` 和 `NSLock` 都是 Sendable 常數，編譯器也指出不需要。 |
| 4 | `WebHTVApp.swift:11479-11481` | `deviceInfo()` 讀的 `UIDevice` 是 main actor 狀態，改成 `@MainActor`。唯一的呼叫端是 bridge 的 `makeCoordinator`，本來就在主執行緒。 |
| 5 | `WebHTVApp.swift:2146/2396` | `resultsSpace`、`chipsSpace` 是 String 常數，改成 `nonisolated`。它們是 Sendable，可以在 `onGeometryChange` 的 Sendable 閉包裡讀取。 |
| 6 | `WebHTVApp.swift:11615` | bridge 的回覆改用 async 的 `evaluateJavaScript(_:in:contentWorld: .page)`，回傳 `Any?`。不用回傳非 optional 的版本，因為它遇到沒有回傳值的 script 會失敗。錯誤和原本一樣忽略。 |
| 7 | `Assets.xcassets` AccentColor | 移除 `ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME`（Debug、Release 各一處）。專案裡從來沒有 AccentColor 資產，這個設定只會產生警告；外觀維持現在的系統預設和 `.tint(appAccent)`。 |

## 驗證

- Release 建置用 CI 同參數（`-sdk iphoneos`、`generic/platform=iOS`、`CODE_SIGNING_ALLOWED=NO` 等）並先 clean：BUILD SUCCEEDED，上表 7 類警告是 0。
- `swift test --package-path ios --jobs 5`：1,670 項、69 個套件全部通過。
- ARM64 Debug Simulator 建置通過。
- 沒有新增測試：「逾時後才回來的回應」這個情境需要動 `ios/Tests`，本單不能動，所以只用讀程式驗證。

## 不在本單範圍的剩餘警告

- `WebHTVConfig.swift:43`：conditional downcast does nothing。不在指定清單裡。
- `MPVEngine.swift:1568` 3 個：iOS 16 的 `AVSampleBufferDisplayLayer` 在 render queue 上讀 `status` 並呼叫 `flush`。程式註解已經寫明這 3 個警告是刻意的，照 VLC 的作法。

Ponytail：沒有必修項目。回復方式：revert 本提交。
