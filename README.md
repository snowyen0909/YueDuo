# legado_flutter

相容 [Legado（開源閱讀）](https://github.com/gedoor/legado) 書源的跨平台閱讀器，用 Flutter 寫成，
目標是 iOS，也能在 Windows / Android 上執行（方便沒有 Mac 時測試）。

授權：本專案參考 Legado 的規則語法與行為，依 GPL-3.0 開源。

---

## 一、在 GitHub 上打包 iOS 安裝檔（不需要 Mac）

1. 到 GitHub 建一個新的 **Public** repo（公開 repo 的 macOS 建置免費；私有 repo 會用掉較多額度）。
2. 把這個資料夾裡的所有檔案上傳（包含 `.github` 資料夾）。
   - 最簡單：repo 頁面 → **Add file → Upload files** → 把整個資料夾內容拖進去 → Commit。
   - 注意 `.github` 是隱藏資料夾，Windows 檔案總管要開「顯示隱藏的項目」才看得到。
3. 上傳後到 **Actions** 分頁，會自動開始跑 **Build iOS IPA**（約 10–20 分鐘）。
   也可以點 **Run workflow** 手動觸發。
4. 跑完後點進那次建置，最下面 **Artifacts** 下載 `legado_flutter-ipa`（解壓後是 `legado_flutter.ipa`）。

## 二、安裝到 iPhone（Windows）

用 [Sideloadly](https://sideloadly.io/)：

1. Windows 先安裝 iTunes 和 iCloud（**從 Apple 官網下載的版本**，不是 Microsoft Store 版）。
2. iPhone 接上電腦、信任這台電腦。
3. 打開 Sideloadly，把 `.ipa` 拖進去，填你的 Apple ID，按 Start。
4. iPhone：設定 → 一般 → VPN 與裝置管理 → 信任你的 Apple ID。
5. iOS 16 以上還要開 **設定 → 隱私權與安全性 → 開發者模式**。

免費 Apple ID 簽的 App **7 天後會失效**，重新用 Sideloadly 簽一次即可（資料不會掉）。
付費開發者帳號（US$99/年）可以簽一年。

## 三、在 Windows 上直接跑（開發、除錯用）

1. 安裝 [Flutter SDK](https://docs.flutter.dev/get-started/install/windows) 和 Visual Studio（勾選「使用 C++ 的桌面開發」）。
2. 在專案資料夾執行：

   ```bash
   flutter create --platforms=windows,android --project-name legado_flutter .
   flutter pub get
   flutter test          # 跑測試
   flutter run -d windows
   ```

改完程式碼存檔後，在終端機按 `r` 就能熱重載，不用重開。iOS 只需要最後交給 GitHub 打包。

---

## 目前功能

- **JS 規則**：`@js:`、`<js></js>`、`{{js}}`、`規則<js>…</js>` 串接；searchUrl / 各欄位 / 目錄 / 正文 / `ruleBookInfo.init` / `replaceRegex` 都可用 JS
  - iOS 用系統內建 JavaScriptCore，Android / Windows 用 QuickJS
  - `java.ajax / connect / ajaxAll / get(url,headers) / post`（同步呼叫，實作方式見 `lib/engine/js_engine.dart` 開頭說明）
  - `java.getString / getStringList / getElements / setContent / put / get`
  - `java.base64Decode / base64Encode / md5Encode / md5Encode16 / digestHex / encodeURI / hexDecodeToString / htmlFormat / timeFormat / randomUUID / log`
  - `cookie.*`、`cache.get/put`、`source.getVariable/setVariable/getLoginHeader/putLoginHeader`、`book`、`chapter`、`baseUrl`、`key`、`page`
- **Cookie**：依主網域自動保存（含重新導向途中的 Set-Cookie）、自動帶上；書源 header 裡的 Cookie 會合併
  - 書源頁點書源 →「網頁登入」（有 loginUrl 的書源，iPhone/Android 可用）或「編輯 Cookie」手動貼上
  - 書源頁右上選單 →「Cookie 管理」、「JS 除錯日誌」（JS 錯誤、java.log 輸出）

- 匯入書源：網址或剪貼簿 JSON（Legado 3.x 格式，單一或陣列）
- 多書源並行搜尋 → 書籍詳情 → 目錄（支援 `nextTocUrl` 分頁）→ 正文（支援 `nextContentUrl` 分頁）
- 書架、閱讀進度、字體大小、4 種背景
- 規則引擎（`lib/engine/analyze_rule.dart`）：
  - 預設語法 `class.xx.0@tag.a@href`、`id.`、`tag.`、`text.`、`children`，索引 `.0` `.-1` `!0` `[0,2]` `[1:5]` `[!0]`
  - `@css:`、`@json:` / `$.` JSONPath、`{$.id}`、`{{規則}}`
  - `&&` `||` `%%`、`##正則##替換###`、清單前綴 `-`
  - 網址：`{{key}}` `{{page}}` `{{(page-1)*20}}` `<,{{page}}>`、`,{"method","body","charset":"gbk","headers"}`

## 尚未支援（依優先順序）

1. 加解密函式：`java.aesDecodeToString`、`createSymmetricCrypto` 等（部分書源用來解密正文）
2. XPath 規則（`@XPath:`、`//`）
3. JS 形式的登入（`loginUi` 表單 + `login()` 函式）、HttpOnly Cookie 的自動擷取（目前需手動貼）
4. Rhino 專屬寫法：`Packages.*`、`org.jsoup.*`、`java.lang.*` 等直接呼叫 Java 類別
5. 發現頁（`exploreUrl`）、換源、離線快取、翻頁動畫、TTS 朗讀、WebDAV 同步
6. 有聲書、漫畫書源（`bookSourceType` ≠ 0）

搜尋時某個書源失敗，搜尋頁上方會顯示「N 個失敗」，點開可以看原因。
