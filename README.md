# 閱多（YueDuo）

[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](LICENSE)

## 關於（About）

**閱多（YueDuo）** 是適用於 iPhone、iPad 與 Android 手機的開源多媒體閱讀器。iOS 版採用原生 Swift，最低支援 iOS 16.4；自 2.3.0 起提供以 Kotlin 重寫的 Android 版，最低支援 Android 8.0。相容 **Legado（開源閱讀）** 的書源、訂閱源、淨化規則與 TXT 目錄規則 JSON 格式，同時內建自研 WASM 直譯器，相容 **Aidoku** 新版 `.aix` 漫畫／小說書源；一站整合小說、漫畫（含即時翻譯與 PDF 漫畫模式）、有聲書、影視、RSS 訂閱與網頁閱讀模式。

---

## 取得與安裝

### 一、下載

- [Android：下載最新正式版 yueduo.apk](https://github.com/snowyen0909/YueDuo/releases/latest/download/yueduo.apk)（已簽署，直接安裝）。
- [iPhone／iPad：下載最新正式版 yueduo.ipa](https://github.com/snowyen0909/YueDuo/releases/latest/download/yueduo.ipa)（未簽章）。
- [Swift 開發版](https://github.com/snowyen0909/YueDuo/actions/workflows/build-swift.yml)可從 `main` 成功的建置紀錄下載 `yueduo-swift-ipa`。

> **從 Flutter 1.x 升級**　新版使用不同的 App 識別碼。請在舊版「我的 → 備份與 iCloud 同步」儲存完整 ZIP 備份，另行保留本機書籍。安裝新版後在同一選單還原並核對資料，再移除舊版。詳見[更新紀錄](CHANGELOG.md)。

### 二、安裝到 iPhone／iPad

使用 [Sideloadly](https://sideloadly.io/)（或 AltStore／SideStore）：

1. Windows 請先安裝 **Apple 官網版** iTunes 與 iCloud（勿使用 Microsoft Store 版本）。
2. 將 iPhone／iPad 接上電腦並選擇「信任這部電腦」。
3. 打開 Sideloadly，拖入 `yueduo.ipa`、填入 Apple ID 後按 **Start**。
4. 在裝置上前往「**設定 → 一般 → VPN 與裝置管理**」信任你的 Apple ID。
5. iOS 16 以上請開啟「**設定 → 隱私權與安全性 → 開發者模式**」。

> 免費 Apple ID 簽署的 App 每 **7 天**需重新簽一次（覆蓋安裝資料會保留）；付費開發者帳號（US\$99/年）可簽一年。

### 三、安裝到 Android

1. 下載 `yueduo.apk` 並打開。系統詢問時，允許瀏覽器或檔案 App「安裝不明應用程式」。
2. 正式版之間可以直接覆蓋安裝，資料會保留。
3. 用過 0.x 測試版的話，正式版會另外裝成一個 App。請先在測試版「我的 → 備份與同步」備份，再到正式版還原，核對後移除測試版。

**Android 版尚未提供**：漫畫即時翻譯、離線語音模型與聲音複刻、多角色／AI 朗讀、平板雙頁。下方功能說明以 iOS 版為準。

### 四、Swift 版開發與測試（macOS）

iOS 原始碼位於 [swift](swift/)，由 XcodeGen 讀取 `swift/project.yml`。在 `swift` 目錄執行 `swift test` 可測試核心功能。完整的依賴準備、圖示匯入、編譯和模擬器測試步驟見 [Build Swift IPA](.github/workflows/build-swift.yml)。

### 五、Android 版開發與測試

原始碼位於 [android](android/)，需要 JDK 17 以上、Android SDK／NDK 與 Rust。先執行 `bash android/vendor.sh`，再到 `android` 目錄執行 `./gradlew testDebugUnitTest assembleRelease`。沒有提供正式金鑰時會打包成可並存的測試版。模擬器操作測試見 [Build Android APK](.github/workflows/build-android.yml)。

### 六、舊版 Flutter 開發與測試（Windows／Android）

1. 安裝 [Flutter SDK](https://docs.flutter.dev/get-started/install/windows) 與 Visual Studio（勾選「使用 C++ 的桌面開發」）。
2. 在專案目錄執行：

   ```bash
   flutter create --platforms=windows,android --project-name legado_flutter .
   flutter pub get
   flutter test
   flutter run -d windows
   ```

---

## 主要功能

### 介面與書架
- **紙本書房視覺**：淺色／深色／跟隨系統，支援自訂配色（含導覽列與繼續閱讀卡片）與 iPad 橫放雙頁版面。
- **介面語言與字體設定**：支援「跟隨系統／繁體中文／简体中文」即時切換；「我的 → 字體設定」整合閱讀字體、介面字體、TTF／OTF／TTC 匯入與即時預覽。
- **可自訂導覽列**：預設「書架、發現、瀏覽、書源、我的」，支援拖曳排序、隱藏分頁與切換文字顯示方式。
- **書架管理與編輯**：格狀／清單切換、四段書本大小、資料夾拖曳歸類、長按多選批次操作、下拉檢查更新、**書架封面本機磁碟快取**（秒開且離線可見）；書籍詳情頁支援編輯書名、作者、標籤、資料夾、類型、簡介與更換本機／網路封面（自動鎖定不被書源覆蓋，可一鍵還原）。

### 小說閱讀
- **多種翻頁**：滑動、覆蓋、**3D 仿真翻頁**（圓柱光影、雙側柔和投影、抗鋸齒斜邊；iPad 雙頁以書脊為軸貼合翻頁）、無動畫、上下捲動；支援章節交界直接跨章翻頁、可選開書進場動畫與排版快取。
- **多閱（AI 陪讀）**：接上自己的 AI 服務後，可整理前情提要、回答看到目前為止的疑問並附上原文出處；只送出讀過的章節。可在設定整個關閉。
- **小說翻譯**：外文小說可翻成中文，支援只看譯文或原文對照，使用免費的 Google 翻譯或自己的 AI 服務，譯文會存起來。
- **段評／神評論／本章說**：可自訂氣泡外框、大小、顏色或改用自己的圖片；支援源閱 iOS 與改版閱讀書源的段評氣泡、神評論與本章說卡片，點擊於閱讀器內底部彈窗檢視評論（自動同步 Cookie、不誤觸翻頁、不干擾朗讀與書籤）。
- **排版與自訂**：字體大小、行距、段距、邊距、段首自動縮排兩格（全域＋單本獨立覆寫，自動略過已有縮排）、自訂字體、日間／夜間各自獨立閱讀配色與各自獨立自訂背景文字色、圖片背景（可調遮罩、模糊與文字深淺）、自訂上方工具列按鈕、可拖曳調整的點擊翻閱區、音量鍵翻頁、自動閱讀。
- **內容處理**：長按選字（複製／淨化／從這裡讀）、淨化規則（相容 Legado）、書籤、OpenCC 繁簡轉換（含章名與朗讀）。
- **未刪減章節替換／插入與匯出**：匯入 `.doc`／`.docx`／`.txt`／`.rtf`／`.zip` 自動配對章節，替換原章或插入目錄，換源與清除快取都會保留，閱讀時可一鍵切換「未刪減／原版」；詳情頁支援一鍵快取全書並匯出已快取章節為 **EPUB**／**TXT**。
- **本機書籍**：TXT（相容 Legado TXT 目錄規則、自動偵測編碼與拆章）、EPUB、MOBI／AZW／AZW3（無 DRM）、UMD、PDF（支援文字模式與 **PDF 漫畫模式** 切換）。

### 小說朗讀與說書（TTS）
- **多種語音與離線聲音複刻**：
  - **本機離線 10 秒聲音複刻（ZipVoice）**：免連網、免付費，錄製 10 秒人聲或匯入音訊檔即可離線複刻音色。
  - **多引擎支援**：離線自然語音（Kokoro 等 Sherpa-ONNX 模型）、微軟 Edge（免金鑰）、微軟 Azure（支援情緒風格與 RolePlay）、OpenAI 相容／雲端聲音克隆（CosyVoice、GPT-SoVITS、SiliconFlow 等）、小米 MiMo 語音、Legado `httpTTS` 朗讀引擎與系統語音。
- **多角色說書與 AI 導演**：自動區分旁白與角色對話、AI 導演推斷情緒與語氣、自動分配音色，並支援自訂**讀音替換**。
- **流暢聽書與外觀**：全螢幕聽書主介面搭配精簡設定面板，支援朗讀高亮樣式（文字變色／底色塊／自訂色）、逐句模式、雙播放器預載下一句與下一章、背景與鎖屏保活、定時關閉、0.8x～3.0x 語速與背景音樂混音。

### 漫畫閱讀與即時翻譯（Legado 漫畫源＋Aidoku 新版 `.aix`＋PDF 漫畫模式）
- **閱讀模式**：上下捲動、左右滑動、仿真翻頁（支援左→右與日漫右→左、iPad 橫放雙頁並排、音量鍵翻頁、點擊翻閱區），切換模式與重新開啟皆自動記住**第幾話第幾頁**，並支援單本漫畫一鍵固定專屬翻頁模式與方向。
- **漫畫即時翻譯**：
  - **文字辨識**：預設使用 **iOS 原生 Vision 離線 OCR**（免下載、快速穩定），亦支援自選下載本機日漫離線 ONNX OCR 模型包，或使用雲端 VLM 看圖直譯。
  - **翻譯服務**：內建免費 Google 翻譯批次端點、可自選下載本機離線 GGUF 翻譯小模型，並支援管理多組 OpenAI 相容 AI 服務（一鍵切換、自動拉取模型清單 `/models`）。
  - **在地化品質**：內建漫畫在地化系統提示詞（支援自訂編輯）、單本專有名詞表（自動收錄 `names`）與跨頁上下文記憶，翻譯結果以輕量氣泡覆蓋呈現，可一鍵切換原文／譯文並預翻譯整話。
- **PDF 漫畫模式**：本機 PDF 支援原生 `PDFKit` 逐頁渲染，直接沿用漫畫翻頁、縮放、頁碼記憶與即時翻譯。
- **快捷操作與 Aidoku 相容**：閱讀頁上方直接支援加入／移出書架、離線下載、換源（支援 Legado 與 Aidoku 書源互通換源，換源清單顯示封面、書名與所屬書源）；支援新版 `.aix` 書源與清單（自動過濾不支援的 0.6 以前舊版書源）、帳號／OAuth／網頁登入、Cloudflare 真人驗證與打亂切片圖片重組。

### 有聲書與影視
- **有聲書**：內建本機串流代理（自動依檔頭魔術數修正錯誤 MIME 與副檔名、支援 `206 Range` 拖曳、IPv4 容錯、音檔產生中自動等待重試、無總長度串流免重下無縫補齊進度條），自動記住第幾話第幾分鐘、倍速、快退／快進，上方支援加入書架／下載／換源。
- **短劇模式**：直式全螢幕、上下滑換集、先載好下一集。
- **影視**：橫向全螢幕、長按 2 倍速、長按／水平左右滑動微調進度、快退／快進 10 秒、倍速選單（0.5x～3.0x）、畫面比例切換、螢幕鎖定、全螢幕右側選集抽屜、多組標頭自動重試、自動記住第幾集第幾分鐘並續播、播完自動下一集，上方支援加入書架／下載／換源。

### 書源、訂閱、閱讀瀏覽器與完整備份
- **書源管理**：支援檔案、網址、剪貼簿與 `yueduo://`／`yuedu://`／`legado://`／`aidoku://` 一鍵導入（導入前皆會跳出預覽確認），支援分組、隱藏、批次管理、書源編輯與內建規則除錯。
- **綜合發現**：合併多個 Legado 與 Aidoku 書源的發現內容，分成推薦、完本、新書、榜單、分類；依書架口味在本機計算推薦，可在「我的口味」調整題材比重、逐一關閉書源；書籍詳情附同類推薦，也能用 AI 推書。
- **書源檢測**：實際搜尋、開目錄、抓一章，找出失效或需要驗證、登入的書源。
- **番茄書架匯入**：在官方網頁登入後讀取自己的書架與進度，到自己的書源配對。
- **搜尋**：依相關性排序、繁簡互通、書名篩選、排除書源、各書源結果數量，並從結果與使用習慣整理相關詞。
- **規則引擎**：支援預設語法、CSS、JSONPath、XPath、正則、`{{}}`、`@js:`／`<js>`／`jsLib`、`java.*` 與 Rhino 相容層、背景 WebView 媒體嗅探與 Cookie 管理。
- **訂閱與閱讀瀏覽器**：支援 Legado 訂閱源與標準 RSS／Atom；內建閱讀瀏覽器提供網頁閱讀模式（小說與漫畫）、網頁影片用播放器開、網頁縮放、一鍵加入書架／下載整本、系統級去廣告規則訂閱（含白名單與自動更新）、點選遮蔽廣告、獨立瀏覽器設定與無痕模式。
- **完整備份與統計**：離線下載管理、閱讀紀錄與熱力圖統計；iCloud 雲碟／檔案、自動備份與 WebDAV 同步皆採用**完整備份（`.zip`）**，一併保存書源、書架、登入資訊、書源變數、Cookie、Aidoku 憑證、未刪減章節、自訂本機封面與完整設定；手動與 WebDAV 備份另含本機書、字體、複刻聲音與開屏圖片（離線模型除外）（向下相容舊版 `.json` 備份）。

---

## 參考項目與致謝

本專案在設計與實作過程中參考了以下優秀的開源專案，特此致謝：

- **[gedoor/legado](https://github.com/gedoor/legado)**（GPL-3.0）— 原版 Android「閱讀」，本專案相容其書源、訂閱源、淨化規則與 TXT 目錄規則語法及行為。
- **[Aminark/legado-ios](https://github.com/Aminark/legado-ios)** — iOS 端閱讀移植專案的架構與操作體驗參考。
- **[Aidoku/Aidoku](https://github.com/Aidoku/Aidoku)**（MIT）— iOS 漫畫閱讀器，本專案參考其新版 `.aix` 書源格式與 WASM 介面規範實作相容層。
- **[Kyosee/VeneraX](https://github.com/Kyosee/VeneraX)** — 漫畫即時翻譯流程、提示詞、自動名詞表與多翻譯服務設計參考。
- **[CHANG-JUI-LIN/Yuedu-reader](https://github.com/CHANG-JUI-LIN/Yuedu-reader)**（MPL-2.0）— 說書朗讀、多角色配音、情緒演繹、離線聲音複刻（ZipVoice／Kokoro）與聽書介面設計參考。
- **[autobcb/read](https://github.com/autobcb/read)** & **[autobcb/qysg](https://github.com/autobcb/qysg)** — 有聲書串流代理與音訊相容處理參考。
- **第三方開源元件**：
  - [OpenCC](https://github.com/BYVoid/OpenCC)（Apache-2.0）— 繁簡轉換字典
  - [Sherpa-ONNX](https://github.com/k2-fsa/sherpa-onnx)（Apache-2.0）— 離線神經語音合成
  - [ONNX Runtime](https://github.com/microsoft/onnxruntime)（MIT）— 本機漫畫 OCR 推論引擎
  - [llama.cpp](https://github.com/ggml-org/llama.cpp) / [llamadart](https://pub.dev/packages/llamadart)（MIT）— 本機離線翻譯小模型推論引擎
  - [SafariConverterLib](https://github.com/AdguardTeam/SafariConverterLib)（MIT）& [adblock_auto](https://github.com/lingeringsound/adblock_auto)（GPL-3.0）— 閱讀瀏覽器原生去廣告規則轉換與內建精簡規則清單
  - [QuickJS-ng](https://github.com/quickjs-ng/quickjs)（MIT）、[adblock-rust](https://github.com/brave/adblock-rust)（MPL-2.0）、[wasmi](https://github.com/wasmi-labs/wasmi)（MIT／Apache-2.0）、[jsoup](https://jsoup.org/)（MIT）、[OkHttp](https://github.com/square/okhttp) 與 AndroidX／Media3（Apache-2.0）— Android 版的書源腳本、去廣告、Aidoku 執行、網頁解析、連線與播放元件
  - [flutter_page_curl](https://github.com/Nghi-NV/flutter_page_curl)（MIT）— 早期仿真翻頁著色器靈感來源
  - Flutter 及 `pubspec.yaml` 中所列之各開源套件

---

## 開源協議（License）

本專案採用 **[GNU General Public License v3.0（GPL-3.0）](LICENSE)** 授權開源。

- 你可以自由使用、學習、修改與散布本專案的原始碼。
- 若你基於本專案進行修改並公開散布衍生作品，**必須同樣以 GPL-3.0 授權開源**、保留原始版權與授權聲明，並清楚標示所做的修改。
- 本軟體按「現狀（AS IS）」提供，不附帶任何明示或默示的擔保。完整條款請參閱根目錄 [LICENSE](LICENSE)。

## 免責聲明

本 App 為純粹的開源閱讀工具，本身**不提供、不儲存、也不散布**任何書籍、漫畫、音訊或影片內容。

- 所有內容皆來自使用者自行匯入或開啟的第三方書源、訂閱源或網站，內容版權歸原作者與原網站所有，與本專案無關。
- 請遵守所在地區的法律法規，僅存取你有權閱讀的內容並支持正版；成人或分級內容請自行確認符合當地法規與年齡限制。
- 使用本 App 或任何第三方書源所產生的一切風險、損失與法律責任，均由使用者自行承擔，開發者不負任何責任。
