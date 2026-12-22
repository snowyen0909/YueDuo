# 閱多 Android 開發與驗收

Android 套件名為 `com.snowyen0909.yueduo`，最低 Android 8.0（API 26）。Android 與 iOS 共用 Dart 程式、備份格式及 WebDAV 路徑。請保留 `android/` 內的 Kotlin 程式與 Gradle 設定。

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
