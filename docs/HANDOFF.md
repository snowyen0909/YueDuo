# 交接文件：閱多（YueDuo）iOS 與 Android

> 給接手這個專案的人或 AI（Claude、Gemini Antigravity…）。先讀完「一、二、三」再動手。
> 2026-12-22 已將 iOS v1.1.3（build 91）合併至 Android 測試分支。新增功能與測試方式見 [Android 開發與驗收](ANDROID.md)。

---

## 一、專案現況總覽

- Android 測試版使用 `com.snowyen0909.yueduo`，詳見 [Android 開發與驗收](ANDROID.md)。`android/` 包含 PDF、ML Kit、音量鍵與前景播放服務，請保留。Android 工作流程只輸出 ARM64 測試 APK，正式版簽章需另外設定。

- **正式名稱**：**閱多（YueDuo）**（iOS 桌面名稱 `閱多`，URL Scheme 支援 `yueduo://`、`yuedu://`、`legado://`、`aidoku://`）。
- **相容識別（切勿改動，確保覆蓋安裝資料不遺失）**：
  - iOS Bundle ID：`com.legado.flutter.legadoFlutter`
  - Dart 套件名：`legado_flutter`
  - WebDAV 遠端資料夾：`legado_flutter/`
- **GitHub Repo**：<https://github.com/snowyen0909/YueDuo>，主分支 `main`，授權 **GNU GPLv3**。
- **正式版 Tag**：`v1.0.0`、`v1.1.0`、`v1.1.1`、`v1.1.2`（推 `v*` tag 會由 CI 自動從 `CHANGELOG.md` 對應 `### vX.Y.Z` 區段擷取更新說明並發布 GitHub Release 附 `yueduo.ipa`，讓 `README.md` 保持精簡）。
- **iOS 最低部署版本**：**iOS 16.4**（由 CI `Patch Info.plist & Native Bridges` 腳本套用，配合 `flutter_onnxruntime` 16.0+ 與 `llamadart` 16.4+）。
- **使用者環境**：無 Mac；每次推送到 `main` 由 GitHub Actions（`macos-15`）跑完 26 支 Flutter 測試＋2 支 JavaScriptCore 測試後編譯未簽章 `yueduo-ipa`，使用者再以 Sideloadly 安裝至 iPhone／iPad 實機測試。

---

## 二、自接手（v0.24.1）至 v1.1.2 完整變更清單

### 階段 A：v0.24.2 ～ v1.0.0（核心閱讀、音視訊與品牌定名）
1. **3D 仿真翻頁重做（v0.24.2）**：重寫 `shaders/page_curl.frag` 與 `lib/pages/reader/curl_pager.dart`，實作圓柱光影、雙側柔和投影、跟手連翻，以及 iPad 雙頁以中縫書脊為軸貼合翻頁。
2. **進度記憶與朗讀預載（v0.24.3）**：
   - 漫畫記住「第幾話＋第幾頁」、有聲書記住「第幾話＋第幾分鐘」、影視記住「第幾集＋第幾分鐘」，重開直接續看／續聽。
   - 小說 TTS（`lib/tts/read_aloud.dart`、`reader_speaker.dart`）改用雙播放器預先合成下一句與下一章前兩句，消除句間停頓延遲。
3. **跨模式體驗與導覽列調整（v0.24.4 ～ v0.24.5）**：
   - 修正漫畫從滑動／仿真切回上下捲動時會跳回該章首頁的問題，完整繼承目前頁碼。
   - 漫畫、有聲書、影視頁頂部皆補上「加入書架／離線下載／換源」快捷鈕。
   - 切換書源選單打開時不再自動彈出鍵盤（點搜尋欄才跳出）；調整初次安裝預設導覽列為「書架、發現、瀏覽、書源、我的」。
4. **書源與音訊強化（v0.24.6 ～ v0.24.7）**：
   - 過濾並禁止導入已不支援的 Aidoku 0.6 以前舊版書源／清單；導入 Legado／Aidoku 書源前一律跳出預覽確認視窗。
   - 新增「與背景音樂同時播放」TTS 音訊混音開關（同步放置於朗讀頁與設定頁）。
   - 新增書架封面磁碟快取（`lib/services/cover_cache.dart`），離線與重開秒顯封面。
   - 重寫 `README.md`、補上根目錄 `LICENSE`（GPL-3.0）與 App 內「開源協議／參考致謝／免責聲明」。
5. **影視播放器全面升級（v0.24.8、v0.24.15）**：
   - `lib/pages/video_page.dart` 新增橫向全螢幕、長按 2 倍速、長按左右拖曳微調進度、快退／快進 10 秒、倍速選單（0.5x～3.0x）、畫面比例切換、螢幕鎖定、全螢幕右側選集抽屜、403 多組標頭自動重試。
   - 修正全螢幕緩衝／拖曳提示時畫面縮至左上角的版面 Bug，以及將手勢層移至控制列下方消除按鈕 300ms 雙擊延遲。
6. **有聲書本機串流代理（v0.24.9 ～ v0.24.14）**：
   - 修復章節網址尾端 `,{webView}` 選項被編碼導致 404 與 WebView 音訊嗅探問題。
   - 新增 `lib/services/audio_proxy.dart` 本機 HTTP 串流代理：依檔頭魔術數自動修正伺服器錯誤 MIME 與補齊副檔名、單一 GET 串流支援 `206 Range`、IPv4 容錯、伺服器產生音檔回傳 404/5xx 時自動等待重試，解決聚合源聽書卡 `00:00` 進度條與無法播放問題。
7. **正式定名「閱多（YueDuo）」與 v1.0.0 正式版**：
   - 更新桌面名稱、專案網址至 `snowyen0909/YueDuo`，新增 CI 自動擷取 `README.md` 對應版本說明並自動建立 GitHub Release 附帶 `yueduo.ipa`。

### 階段 B：v1.1.0-beta.1 ～ v1.1.0 正式版（翻譯、PDF、段評、完整備份與協議）
1. **介面語言與字體設定（`lib/services/app_locale.dart`、`lib/pages/settings_page.dart`）**：
   - 「我的」頁新增「字體設定」（整合閱讀字體、介面字體、TTF／OTF／TTC 匯入、字級行距與即時預覽）。
   - 新增「介面語言」即時切換（跟隨系統／繁體中文／简体中文，去除多餘說明文字）。
2. **漫畫即時翻譯（`ios_assets/MangaOcrBridge.swift`、`lib/services/manga_translator.dart`、`lib/services/local_manga_models.dart`、`lib/ui/translated_manga_overlay.dart`、`lib/pages/manga_translate_settings_page.dart`）**：
   - **辨識層**：預設使用 **iOS 原生 Vision 離線 OCR**（免下載、快速穩定）；另提供可自選下載的日漫離線 ONNX 模型包（CTD＋MangaOCR，純 CPU 固定輸入尺寸＋單頁排隊鎖 `_ocrLock`＋離開漫畫頁自動 `unloadOcr()` 釋放記憶體）及雲端 VLM 看圖直譯。
   - **翻譯層**：升級免費 Google 翻譯至 `/translate_a/t?client=dict-chrome-ex` 1:1 批次端點；支援可自選下載的本機離線 GGUF 小模型（`llamadart`）；新增多組自訂 OpenAI 相容 AI 服務清單（`TranslationProviderStore`）與一鍵抓取 `/models`。
   - **品質與呈現**：採用新版漫畫在地化系統提示詞（支援自訂與 `$target` 佔位符）、單本專有名詞表（自動收錄 `names`）與跨頁上下文記憶；採用輕量 Canvas 氣泡覆蓋層（不重繪整圖、可一鍵切換原文／譯文、順序整話預翻譯）。
   - *實機穩定性定案*：歷經 beta.5／beta.6 實機驗證後，beta.7 回歸最穩的 B4 輕量核心（純 CPU 固定尺寸 ONNX＋嚴格單頁鎖＋離開釋放＋輕量覆蓋），同時保留所有 AI 翻譯進階功能。
3. **PDF 漫畫模式（`ios_assets/PdfRenderBridge.swift`、`lib/services/pdf_manga.dart`、`lib/pages/pdf_page.dart`、`lib/pages/manga_page.dart`）**：
   - 透過原生 iOS `PDFKit` 逐頁渲染 PDF，讓本機 PDF 可切換為漫畫閱讀模式並記住偏好，直接享有滑動／捲動／仿真翻頁、縮放與漫畫即時翻譯。
4. **小說閱讀器段評／神評論／本章說（`lib/services/para_comments.dart`、`lib/engine/analyze_rule.dart`、`lib/pages/reader/paginator.dart`、`lib/pages/reader/reader_page.dart`、`lib/pages/browser_page.dart`、`lib/tts/read_aloud.dart`）**：
   - 支援源閱 iOS `<comment count="..." onPress="java.showReadingBrowser(...)">`、神評論／本章說 `<img onPress="...">`，以及安卓／改版閱讀的 `showCmt(...)` 與 `<comment ident="..." count="..." />`。
   - 網址以 Base64URL 封裝避免繁簡轉換與淨化規則破壞查詢參數；單次安全屬性反跳脫避免 HTML5 解析器將 `&para`／`&para_index` 誤轉成 `¶`（並對舊快取自動修復）。
   - 翻頁與捲動模式皆在段末渲染氣泡（如 `💬 42`）並以卡片呈現神評論／本章說；點擊於底部彈窗開啟評論頁（自動同步 `CookieStore` 與 `deviceId`、關閉 `useShouldOverrideUrlLoading` 避免 iOS `WKWebView` 卡死、對中文參數做 `safeWebUri` 編碼），且不誤觸翻頁、不干擾長按選字、書籤摘要與 TTS 朗讀高亮偏移。
5. **完整備份 v3（`lib/services/backup.dart`、`lib/engine/cookie_store.dart`、`lib/engine/kv_store.dart`、`lib/store.dart`、`lib/aidoku/aidoku_manager.dart`）**：
   - iCloud 雲碟／檔案匯出、自動備份與 WebDAV 同步全部升級為完整備份（`version: 3`），一併保存並還原：**全部 Cookie**、**全部 KvStore**（書源登入資訊 `loginInfo_*`、書源變數 `srcVar_*`、書籍變數 `book:*`、裝置 ID）、**WebDAV 帳號密碼**、**翻譯金鑰與服務清單**、**Aidoku 登入密碼與憑證**、**TXT 目錄規則**。
   - 向下相容舊版 v1／v2 備份（還原舊備份不會覆蓋本機既有 WebDAV 設定）；`AidokuManager.backupData()` 預設仍維持 `includeSecrets: false` 保持既有測試相容，由 `Backup` 顯式傳入 `includeSecrets: true`。
6. **首次啟動 30 秒免責協議與關於頁完善（`lib/pages/disclaimer_page.dart`、`lib/main.dart`、`lib/pages/settings_page.dart`）**：
   - 首次啟動顯示完整《閱讀前的重要說明》（`協議版本：v1.0 · 更新日期：2026-12-19`，第一至第八節），不可返回跳過並強制倒數 30 秒後才啟用「我已閱讀並同意」；之後可在「我的 → 關於・日誌 → 免責協議」隨時重看。
   - 新增 `url_launcher: ^6.3.1`，點擊「關於・日誌 → 閱多（YueDuo）」改以系統外部瀏覽器（Safari）開啟 `https://github.com/snowyen0909/YueDuo`；補全 App 內與 `README.md` 的所有參考專案致謝。
7. **閱讀頁日夜獨立配色／自訂、小說翻頁切換位置繼承與流暢度優化（`lib/ui/theme.dart`、`lib/pages/reader/reader_page.dart`、`lib/main.dart`、`lib/store.dart`、`lib/services/backup.dart`、`lib/pages/explore_page.dart`）**：
   - 閱讀器日間與夜間配色完全分開（夜間新增墨綠、深藍），「自訂背景與文字顏色」拆為獨立的「日間自訂」與「夜間自訂」（`customDayReaderTheme = 100` / `customNightReaderTheme = 101`），互不覆蓋。
   - 修復小說閱讀器在滑動／覆蓋／仿真／上下捲動間切換翻頁模式跳回章首的問題，完整保留目前段落與頁碼位置。
   - 快取 `MyApp` 主題並停止同章翻頁觸發全域重繪與自動備份、自動備份改為 12 秒合併＋背景 Isolate `compute` 編碼、「發現」頁延至首幀後執行書源腳本，大幅改善退出閱讀與切換分頁的卡頓。

### 階段 C：v1.1.1-beta.1 ～ v1.1.1 正式版（Aidoku 換源、段首縮排、漫畫單本鎖定翻頁）
1. **Aidoku 換源與拷貝漫畫修復（`lib/aidoku/selector.dart`、`lib/pages/change_source_sheet.dart`、`lib/pages/reader_launcher.dart`、`lib/pages/book_detail_page.dart`）**：
   - `selector.dart` 補齊 SwiftSoup `[*]`（具備任意屬性）語法，解決拷貝漫畫載入目錄報 `No element found for selector: script:not([*])`。
   - 換源清單納入已啟用的 Aidoku 書源，加上繁簡轉換查詢備援與 `changeSourceMatchScore` 模糊比對；章節匹配新增支援「話／话」；換源後自動清除詳情頁殘留錯誤橫幅。
2. **小說段首縮排兩格（`lib/pages/reader/paginator.dart`、`lib/pages/reader/reader_page.dart`）**：
   - 以 `WidgetSpan` 繪製兩字元寬縮排，並以 `leadingIndentLength` 去除段落既有開頭空格／全形空格，避免原本已空兩格的段落變成四格，同時維持 TTS 字元偏移與乾淨複製。
   - 「設定 → 字體與間距」提供「全域段首縮排兩格」（`globalParaIndent`）與「本書段首縮排兩格」（`bookParaIndentMap` 單本覆寫），經由 `resolveBookParaIndent` 統一解析。
3. **單本漫畫固定翻頁模式（`lib/pages/manga_page.dart`）**：
   - 漫畫底部選單「翻頁」列右側新增鎖頭按鈕，固定後存入 `settings['mangaBookModes'][bookUrl]`，鎖定該本漫畫的翻頁模式與方向、不影響全域、換源自動延續、解鎖回到全域並保留目前頁碼。

### 階段 D：v1.1.2-beta.1 ～ v1.1.2 正式版（換源改版、未刪減章節替換／插入與 ZIP 完整備份）
1. **換源清單介面改版（`lib/pages/change_source_sheet.dart`）**：
   - 新增 `ChangeSourceTile`，顯示書籍封面（相容 Legado 標頭與 Aidoku `AidokuNetImage`）、書名、來源書源名稱（含 Aidoku 標記與目前狀態）、作者與最新章節；同書源比對 `bookUrl` 支援切換同源不同版本。
2. **未刪減章節替換與插入目錄（`lib/services/chapter_doc_parser.dart`、`chapter_patches.dart`、`chapter_loader.dart`、`lib/pages/chapter_patch_sheet.dart`、`book_detail_page.dart`、`reader_page.dart`、`reader_launcher.dart`）**：
   - 內建純 Dart Word 97–2003 二進位 `.doc`（OLE2＋FIB/CLX Piece Table）、`.docx`、`.txt`／`.md`／`.rtf` 與 `.zip`（含巢狀 `.zip`、GBK 檔名修復、合章自動拆章）解析器；支援散張、多選、整包 ZIP 匯入與貼上正文。
   - 支援中文／阿拉伯章號比對、同章衝突防呆二選一、番外與超出目錄章節直接插入書本目錄一起閱讀與 TTS 聽書；獨立存於 `chapter_patches/`，清除快取、重載目錄與換源皆不遺失；閱讀頁上方提供一鍵「未刪減／原版」切換對照。
3. **完整備份與 WebDAV 改用 `.zip`（`lib/services/backup.dart`、`webdav.dart`、`settings_page.dart`）**：
   - 完整備份、自動備份與 WebDAV 同步改以 `.zip` 壓縮封裝 `backup.json` 與全部 `chapter_patches/**`；還原依魔術數自動相容 `.zip` 與舊版 `.json`（WebDAV 優先讀 `backup.zip`，404 自動退回 `backup.json`）。

---

## 三、合作默契與硬性規範（接手請務必維持）

### 溝通與介面原則
- **一律用繁體中文（台灣用字）回覆**，精簡分點、聚焦手機／平板實際體驗。
- 說明文字越少越好，走乾淨的 iOS 設定分組風格。
- **發版規則**：
  - **測試版（beta）**：只推 `main`、**不打 `v*` tag**、**不在 `README.md` 新增測試版更新紀錄**；`pubspec.yaml` 的 `version` 維持純數字 `x.y.z+N`，測試版號（如 `1.1.0-beta.8`）只寫在 `lib/version.dart`。
  - **正式版**：同步更新 `lib/version.dart`、`pubspec.yaml`、`CHANGELOG.md` 的 `### vX.Y.Z` 正式版更新紀錄與 `docs/HANDOFF.md`，推上 `main` 後再推 `vX.Y.Z` tag 觸發自動 GitHub Release。
  - 每次推送前先 `git fetch origin main` 再 `git rebase FETCH_HEAD`。

### 不可踩的技術地雷（實機驗證過的教訓）
1. **漫畫翻譯穩定性（切勿重蹈 beta.5/beta.6 覆轍）**：
   - 不要把動態形狀 ONNX 模型預設開 CoreML，保持純 CPU 固定輸入尺寸＋單頁排隊鎖 `_ocrLock`＋離開漫畫頁 `unloadOcr()`。
   - `TranslatedMangaOverlay` 保持輕量 Canvas 氣泡繪製，**不要**在主執行緒做逐像素 BFS 消字或對原圖 `ui.Image` 大量複製，也不要在每張圖片都監聽全域 `AppStore.instance`。
2. **iOS `InAppWebView` 兩大雷區**：
   - 若設定 `useShouldOverrideUrlLoading: true` 但沒傳 `shouldOverrideUrlLoading` 回呼，iOS `WKWebView` 會永久掛起白屏！不需要攔截時務必設 `useShouldOverrideUrlLoading = false`（或同時給回呼）。
   - 網址含未編碼中文（如 `?source=番茄`）會讓 Swift `URL(string:)` 回傳 `nil` 導致整片空白，務必一律經由 `safeWebUri(...)` 編碼。
3. **HTML5 實體破壞 URL 參數**：
   - 切勿用 `html_parser.parseFragment` 對 URL 屬性反跳脫，HTML5 會把 `&para`／`&para_index` 誤轉成 `¶`（U+00B6）；一律用單次 `_unescapeAttr`。
4. **`file_picker` v11 API 與 iOS 選檔**：
   - 專案使用 `file_picker: ^11.0.3`，一律呼叫靜態方法 `FilePicker.pickFiles(...)`／`FilePicker.saveFile(...)`（沒有 `FilePicker.platform`）；在 iOS 選取 `.doc` 等非標準副檔名時請使用 `FileType.any`。
5. **首頁 Widget 測試與免責協議**：
   - `MyApp()` 首次啟動會先進入 `DisclaimerPage(blocking: true)`；需要直接進 `HomePage` 的 widget 測試請在 `SharedPreferences.setMockInitialValues` 預填 `'settings': '{"disclaimerAcceptedVersion":"v1.0"}'`。
6. **專案界線**：
   - 絕不將使用者測試帳密寫入檔案或 repo；不擴充 Edge TTS 驗證繞過；不移植專有授權語音包；不繞過地區封鎖；不複製反編譯程式碼；成人書源不放進 repo 測試資料；不用 `git reset --hard`。

---

## 四、架構關鍵檔案對照

| 類別 | 關鍵檔案 |
|---|---|
| 入口與版本 | `lib/main.dart`, `lib/version.dart`, `lib/store.dart` |
| 規則引擎與網路 | `lib/engine/analyze_rule.dart`, `analyze_url.dart`, `js_engine.dart`, `web_book.dart`, `cookie_store.dart`, `kv_store.dart`, `native_client.dart` |
| 小說閱讀與段評 | `lib/pages/reader/reader_page.dart`, `paginator.dart`, `curl_pager.dart`, `shaders/page_curl.frag`, `lib/services/chapter_loader.dart`, `para_comments.dart`, `lib/pages/browser_page.dart` |
| 章節替換與插入 | `lib/services/chapter_doc_parser.dart`, `chapter_patches.dart`, `lib/pages/chapter_patch_sheet.dart`, `book_detail_page.dart`, `reader_launcher.dart` |
| 漫畫、翻譯與 PDF | `lib/pages/manga_page.dart`, `pdf_page.dart`, `manga_translate_settings_page.dart`, `lib/services/manga_translator.dart`, `local_manga_models.dart`, `pdf_manga.dart`, `lib/ui/translated_manga_overlay.dart`, `ios_assets/MangaOcrBridge.swift`, `ios_assets/PdfRenderBridge.swift` |
| 朗讀、有聲與影視 | `lib/tts/read_aloud.dart`, `reader_speaker.dart`, `lib/services/audio_proxy.dart`, `lib/pages/audio_page.dart`, `video_page.dart`, `listen_page.dart` |
| Aidoku 相容層 | `lib/aidoku/wasm.dart`, `runtime.dart`, `aidoku_manager.dart`, `image_provider.dart`, `canvas_draw.dart`, `postcard.dart` |
| 備份、語言與協議 | `lib/services/backup.dart`, `webdav.dart`, `app_locale.dart`, `cover_cache.dart`, `lib/pages/disclaimer_page.dart`, `settings_page.dart` |
| CI 與測試 | `.github/workflows/build-ios.yml`（26 支單元／介面測試＋2 支 JSC 測試，新增測試檔務必同步登錄於此） |

---

## 五、後續可規劃方向（待使用者決定）

- 閱讀瀏覽器「瀏覽中網頁」工具列改版與頁內搜尋。
- Aidoku 進階相容：WASM SIMD、Canvas 中文字繪製、搜尋篩選器下拉選單、打亂圖片重組移至 Isolate 降低大圖捲動卡頓。
- Legado 書源類型 3（檔案下載）。
- 依實機回饋持續微調段評顯示與漫畫翻譯體驗。
