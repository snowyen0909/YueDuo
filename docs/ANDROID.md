# 閱多 Android 開發與驗收

Android 套件名為 `com.snowyen0909.yueduo`，最低 Android 8.0（API 26）。Android 與 iOS 共用 Dart 程式、備份格式及 WebDAV 路徑。請保留 `android/` 內的 Kotlin 程式與 Gradle 設定。

## v1.1.3（93）輕小說文庫官網登入

- Android 的 zh.wenku8 使用「官網登入」。在閱多內開啟官網完成驗證及登入，再按「完成登入並返回閱多」。在舊版已使用內建網頁登入的人可先按「檢查登入狀態」。
- 閱多會透過來源 v1 讀取「今日熱榜」。熱榜有書目才記錄登入並更新清單。若收到該來源明確的未登入訊息，會清除過時的本機登入標記。遇到空白頁、驗證頁、暫時性網路錯誤時保留上次狀態並顯示檢查結果。網站登入後書源若仍無法讀取，請以檢查結果為準。
- 對照 [Aidoku 的登入設定](https://github.com/Aidoku/Aidoku/blob/main/Aidoku/App/Common/Settings/SettingView.swift) 及 [AidokuRunner 的介面](https://github.com/Aidoku/AidokuRunner/blob/main/Sources/AidokuRunner/Interpreter.swift)。輕小說文庫 Android 版使用官網登入，無需在閱多另外填一份帳密。其他來源仍支援原本的帳密或網頁登入介面。
- 本機測試請使用 `flutter test test/wenku8_test.dart test/aidoku_login_dialog_test.dart test/aidoku_compat_test.dart`。第 93 版建置需附加 `--build-number=93 --dart-define=BUILD_NUMBER=93`。

## v1.1.3（92）舊版登入流程

1. 在 Aidoku 的「輕小說文庫」開啟書源設定並登入。需要驗證時，登入視窗會保留輸入並顯示「真人驗證」按鈕。
2. 完成網站的驗證後，若看到網站自己的登入頁，按「返回閱多」。在原來的視窗按「登入」。返回本身不會自動送出表單，也不表示網站已接受登入。
3. 網站直接拒絕存取或限制請求時，登入視窗會顯示 HTTP 狀態。若在載入登入表單前就被拒絕，這次不再提交帳密。只有書源確認成功才會顯示登入成功。輕小說文庫 v1 成功登入後不再把密碼寫入偏好設定。
4. 使用 `flutter test test/aidoku_login_dialog_test.dart test/wenku8_test.dart` 檢查視窗、驗證返回與來源回應。測試以模擬資料進行，無需真實帳號。安裝包以 `--build-number=92 --dart-define=BUILD_NUMBER=92` 建置。

## v1.1.3（91）測試重點

- 搜尋時選「小說」會包含啟用的 Aidoku 文字來源。「輕小說文庫」對應 zh.wenku8。也可在指定書源清單直接選它。
- Android 在書源操作失敗時提供手動驗證，避免背景載入或多個來源同時開啟網頁。在搜尋結果點「需要驗證」，找到該來源並按「驗證」。在網站上完成操作後按「返回重試」，只重試該筆搜尋。書單、目錄、閱讀器也有「驗證」或「重試」按鈕。返回不代表網站已接受驗證，若網站不支援內嵌瀏覽器仍可能拒絕請求。
- Legado 規則增加冒號正則清單、分組取值、@put 與 @get、Jsoup 屬性正則、索引步長限制和多頁正文。書籍及章節暫存變數跟隨目前的閱讀物件，重新開啟 App 後可能需要重新整理目錄。這些暫存值不隨備份匯出。
- 系統聲音取自 Android 目前的文字轉語音引擎。離線 ZipVoice 使用 Android 麥克風或匯入單聲道 16 位元 PCM WAV，長度上限 15 秒。只有在同意聲音使用聲明並按下錄音時才請求麥克風權限。錄音限於前景，模型需自行下載。
- 測試指令為 `flutter test test/legado_325_test.dart test/verification_gate_test.dart test/voice_sample_test.dart test/wenku8_test.dart`。輕小說文庫整合測試透過 `WENKU8_AIX` 指定本機 v1 擴充檔，也可放在 `build/zh.wenku8-v1.aix`。沒有檔案時會跳過該測試。測試使用自製 HTML 回應，不連線至書站，不含第三方擴充檔。

## 本機建置

使用 Flutter 3.50.3、JDK 21、Android SDK。將 Flutter 的 bin 加入 PATH，設定 JAVA_HOME 與 ANDROID_HOME。安裝 Android SDK Platform 34、35、36、37.0、Build Tools 36.0.0 和 37.0.0、NDK 28.2.13676358。較舊的 Flutter 外掛會各自指定編譯用 SDK。

```sh
flutter doctor -v
flutter pub get
flutter test test/android_controls_test.dart test/widget_test.dart test/beta8_features_test.dart
flutter build apk --release --split-per-abi --target-platform android-arm64
```

APK 位於 `build/app/outputs/flutter-apk/app-arm64-v8a-release.apk`。連接測試機後可用 `flutter run -d <裝置 ID>` 測試。執行 Windows 上的 JavaScript 相關測試時，請將 flutter_js 套件內的 `windows/shared` 加入目前終端機的 PATH。

Android 離線朗讀使用 Sherpa 官方的 `sherpa-onnx-static-link-onnxruntime-2.0.4.aar`，由 Gradle 從 GitHub Releases 下載。升級時請同步檢查 `pubspec.yaml`、Gradle 與 `OfflineSpeech.kt`。漫畫 OCR 的 ONNX Runtime 由 flutter_onnxruntime 提供。兩個套件的動態庫版本不同，若以 `pickFirst` 混用，可能在啟動時出現 `OrtGetApiBase` 連結錯誤。APK 應包含 `libsherpa-onnx-jni.so` 和一份 `libonnxruntime.so`。

目前 release 組態使用本機 debug 簽章，僅供安裝測試。正式發行前需另設固定簽章並保管金鑰。GitHub Actions 只產生測試附件，不會自動發行或上架。由於書源與本機播放代理可能使用 HTTP，已啟用明文連線，建議優先使用 HTTPS 書源。

## 實機驗收清單

- 首次開啟應顯示免責聲明，接受後能切換書架、發現、瀏覽、書源與我的。
- 從系統檔案選擇器匯入 TXT、EPUB、PDF。PDF 文件模式可垂直翻頁與雙指縮放，切換漫畫模式與重開後核對頁碼。
- 在小說及漫畫啟用音量鍵翻頁。音量加回上一頁、音量減到下一頁，離開閱讀器後應恢復調音量。
- 在漫畫翻譯設定查看 ML Kit 離線 OCR，分別以日文、韓文、英文頁面確認文字與氣泡位置。自動辨識會按字形挑選日文或韓文模型，遇到誤判可手動指定語言。翻譯服務的連線需求另依使用者選擇。
- 從關閉及已開啟狀態測試 yueduo、yuedu、legado 與 aidoku 連結，確認匯入前有預覽。
- 使用已安裝中文語音的裝置測試連續朗讀、有聲書換章與鎖屏，允許系統通知後確認可從播放通知暫停。停止播放後不應保留播放通知。
- 開始離線下載，核對通知權限流程與完成提示。另測試背景切回前景及手動拒絕通知。
- 在「我的 → 備份與同步」匯出 ZIP，測試跨平台還原與 WebDAV 進度。自動備份保存在 App 私有目錄，解除安裝前須另行匯出。
