# 交接文件：閱多（YueDuo）

> 給接手這個專案的人或 AI（Claude、Gemini Antigravity…）。先讀完「一、二、三」再動手。  
> 最後更新：2026-12-19，版本 **v1.0.0**（build 59）。功能總覽見根目錄 `README.md`，詳細歷程見 `git log`。

---

## 一、專案是什麼

- 專案正式定名為 **閱多（YueDuo）**，以 **Flutter** 打造的跨平台開源多媒體閱讀器（主力目標為 **iOS**，亦支援 Windows／Android 本地測試）。
- 相容 Android **Legado（開源閱讀）3.25** 的書源／訂閱源／淨化規則／TXT 目錄規則 JSON 格式；同時內建自研 WASM 直譯器，相容 **Aidoku**（iOS 漫畫 App）新版 `.aix` 書源（0.7+，已自動過濾不支援的 0.6 以前舊版書源）。
- 一站整合：小說（含 3D 仿真翻頁、本機多格式與多引擎 TTS 朗讀）、漫畫（Legado＋Aidoku）、有聲書（內建本機串流代理）、影視（橫向全螢幕手勢播放器）、RSS 訂閱與閱讀瀏覽器。
- Repo：<https://github.com/snowyen0909/YueDuo>（舊名 `rD`），分支 `main`，授權 **GNU GPL-3.0**（根目錄有正式 `LICENSE` 檔）。
- **識別碼相容性（極重要）**：
  - iOS 桌面與檔案 App 資料夾顯示名稱：`閱多`（`CFBundleDisplayName`）
  - 產出物：`yueduo.ipa`（Actions Artifact `yueduo-ipa`，GitHub Release 附件 `yueduo.ipa`）
  - **刻意保留原 iOS Bundle ID**（`--org com.legado.flutter --project-name legado_flutter` → `com.legado.flutter.legadoFlutter`）、Dart package 名 `legado_flutter` 與 WebDAV 目錄 `legado_flutter/`，讓舊版使用者覆蓋安裝即可無痛升級，**書架、書源、設定與雲端備份全部保留**。除非使用者明確同意做資料遷移，否則不要更動這三項。
- 使用者**沒有 Mac**：每次推到 `main`（或推 `v*` tag），GitHub Actions（`macos-15`）自動跑測試並打包**未簽章 `yueduo.ipa`**，使用者下載後用 Sideloadly 裝到自己的 iPhone／iPad 實測。
- 介面全部**繁體中文（台灣用字）**。

---

## 二、和使用者（Snow）的合作默契

### 溝通
- **一律用繁體中文回覆**。使用者時區 UTC+8（台北）。
- 使用者的訊息通常簡短、一次塞多項需求，常附截圖或螢幕錄影：
  - **紅圈／紅框**＝要改或要新增／移除的地方；**黃圈**＝要搬移的元素。
  - 附「別的 App」截圖／錄影＝「照這個互動與體驗做」（常見參考：原版 Aidoku、安卓原版閱讀、其他中文閱讀／影音 App）。務必先分辨截圖是我們的 App 還是參考 App。
- 回覆格式：**粗體小標＋條列**，聚焦使用者「在手機／iPad 上實際看到的改變」，不要長篇大論技術細節；最後再列還沒做或需使用者補充的項目。
- 說不清楚的 bug：先修能定位到的根因，回覆時列出具體症狀請使用者對號入座；無法重現的問題請使用者到「**我的 → 關於・日誌 → 日誌**」或聽書頁右上角「**聽書紀錄**」複製紀錄。

### 做事方式
- 需求清楚就**直接做完、推上去、等 CI 綠燈**再回報，不先列長篇計畫等批准。
- 使用者說「給我看先不改」或要求重新設計時，先出提案再動手。
- 使用者對 UI 的品味：
  - 偏好簡潔、**說明文字越少越好**。
  - 喜歡高度自訂（導覽列順序與顯示、閱讀頁上方按鈕、點擊翻閱區、配色…）。
  - 改版後不喜歡的部分會直接說「改回來」→ 立刻還原。
- **每次發版固定步驟**：
  1. `lib/version.dart` 的 `appVersion` 與 `pubspec.yaml` 的 `version: x.y.z+N` 一起遞增（`N` 每次 +1）。
  2. `README.md` 的「更新紀錄」最上面補一節（用使用者看得懂的白話；注意使用者曾精簡 `README.md` 的「關於」段落，不要把已刪掉的行加回去）。
  3. Commit 訊息用繁體中文並以版本號開頭，例如 `v1.0.1: 修正…`。
  4. 推送前務必 `git fetch origin main && git rebase FETCH_HEAD`（使用者會在 GitHub 網頁直接改 `README.md`，也可能切換不同 AI 工具開發）。
  5. 正式版可打 annotated tag（`git tag -a vX.Y.Z -m "..." && git push origin vX.Y.Z`），CI 會自動建立 GitHub Release 並附上 `yueduo.ipa`。
  6. 等 GitHub Actions 全綠通過再回報（無 `gh` CLI 時可用 GitHub 公開 REST API 查詢 `/actions/runs` 與 `/jobs`）。
- **同一個工作目錄不要兩個 AI 同時改**：開工前先看 `git status` 與 `git log -n 3`。

### 不做的事（界線，接手後請維持）
- 使用者曾提供某書源的**測試帳號密碼**：**絕對不要用來登入、不要寫進任何檔案或 repo**。登入一律由使用者在自己手機上測。
- **微軟 Edge 語音**（`lib/tts/edge_tts.dart`）是使用者既有的非官方介面；不要擴充繞過驗證（`Sec-MS-GEC`）的部分。
- 不移植**微軟離線語音包**（專有授權）。
- 不繞過音訊／網站的**地區封鎖**（geo-blocking）。
- 使用者若提供閉源 IPA 或逆向工程資料夾（例如 StoneRead、`源阅-1.0.ipa`）：**不要反編譯或複製反編譯程式碼、不要用對方的伺服器或金鑰**；僅可參考開源專案（如 `gedoor/legado`、`Aminark/legado-ios`、`Aidoku/Aidoku`、`autobcb/read`）並以乾淨方式自行實作。
- **成人書源**（如禁漫天堂 `zh.jmcomic`）：可協助除錯相容性，但**不要將其書源或圖片放進 repo 測試資料**。
- 不用 `git reset --hard` 之類會遺失資料的指令。

---

## 三、開發環境與 CI 流程

### Windows 環境（目前使用者本機）
- 目前本機路徑：`C:\Users\Snow\.gemini\antigravity\scratch\rD`（`git remote origin` 已指向 `https://github.com/snowyen0909/YueDuo.git`）。
- 本機為 Windows PowerShell 5.1，**沒有 Flutter SDK、沒有 Mac、沒有 `gh` CLI**；編譯與測試統一由 GitHub Actions 驗證。
- 若改在有 Flutter SDK 的 Linux／macOS 環境開發：
  ```bash
  flutter analyze
  flutter test
  ```
  - 截圖測試：`SCREENSHOTS=1 flutter test test/screens_test.dart --update-goldens --plain-name '書架'`
  - Shader 驗證：以 `impellerc` 編譯 `shaders/page_curl.frag`。

### CI（`.github/workflows/build-ios.yml`）
- Repo 只放 `lib/`、`test/`、`assets/`、`shaders/`、`ios_assets/`；CI 在 `macos-15` 上執行 `flutter create --platforms=ios --org com.legado.flutter --project-name legado_flutter .` 動態產生 iOS 專案，再以 `PlistBuddy` 寫入：
  - `NSAllowsArbitraryLoads = true`（允許 http 書源與本機 `127.0.0.1` 音訊代理）
  - `CFBundleDisplayName = 閱多`
  - `CFBundleURLSchemes`：`yuedu`、`legado`、`aidoku`、`yueduo`
  - `UIBackgroundModes = [audio]`、`UIFileSharingEnabled = true`、`LSSupportsOpeningDocumentsInPlace = true`
- **單元測試步驟**：使用 `flutter test --reporter=expanded` 並掛載測試清單（**新增測試檔務必加進 `.github/workflows/build-ios.yml` 第 72 行**）。測試失敗時自動擷取 `[E]` 前方 28 行例外堆疊輸出成 GitHub `::error::` annotation，不需下載 raw log 也能透過公開 Check Runs API 看到精確錯誤行數。
- **打包與發佈**：
  - 每次推送 `main` → 產出 `yueduo.ipa` 並上傳 artifact `yueduo-ipa`（保留 14 天）。
  - 推送 `v*` tag → 額外自動透過 `softprops/action-gh-release@v2` 建立 **GitHub Release** 並直接附上 `yueduo.ipa`。

---

## 四、程式架構地圖（`lib/`）

| 位置 | 內容 |
|---|---|
| `version.dart` | `appName`（`閱多`）、`appEnglishName`（`YueDuo`）、`appVersion`、`appBuild` |
| `main.dart` | 啟動流程：載入 store、字型、書籤、TXT 目錄規則、OpenCC、Aidoku 原生網路層與真人驗證、深層連結、全域錯誤日誌 |
| `store.dart` | `AppStore`：書源、書架、訂閱源、設定（`settings` map，`getS/getB/getD/set`）、`saveProgress`（含小說／漫畫／有聲／影視進度） |
| `engine/` | Legado 規則引擎：`analyze_rule`（CSS/JSONPath/XPath/正則/JS；修正 `,{webView}` 選項不被 `absoluteUrl` 編碼）、`analyze_url`（含 `%7B` 舊快取相容、`AnalyzeUrl.client`）、`js_engine`（flutter_js＋`java.*`／Rhino 相容層與執行紀錄）、`web_book`（含聚合源依 `book.type` 分流）、`cookie_store`、`kv_store`、`native_client`（iOS `cupertino_http`）、`rss` |
| `aidoku/` | Aidoku 0.7+ 相容：`wasm.dart`（自寫 WASM 直譯器，無 SIMD）、`runtime.dart`（host imports、`_serial` 排隊、`nativeClient`、`VerifiedHosts`）、`aidoku_manager.dart`（自動過濾 0.6 以前舊源、清單／`.aix` 安裝、OAuth／網頁登入、備份）、`canvas_draw.dart`、`image_provider.dart`（打亂切片重組）、`postcard.dart`、`home.dart`、`selector.dart` |
| `pages/reader/` | 小說閱讀器：`reader_page.dart`、`curl_pager.dart`＋`shaders/page_curl.frag`（3D 圓柱光影、雙側柔和投影、抗鋸齒斜邊、iPad 書脊貼合雙頁翻頁）、`tap_zone_page.dart` |
| `pages/manga_page.dart` | 漫畫閱讀：上下捲動／滑動／仿真（切換模式保留頁數、記住第幾話第幾頁）、方向、iPad 雙頁、音量鍵、點擊區、上方加入書架／下載／換源 |
| `pages/audio_page.dart` | 有聲書播放：串接 `AudioProxySession`、遇到伺服器產生音檔回傳 404／5xx 每 2～3 秒自動重試（最多約 30 秒）、無總長度串流免重下無縫切本機檔補齊進度條、記住第幾話第幾分鐘、上方加入書架／下載／換源 |
| `pages/video_page.dart` | 影視播放：橫向全螢幕、長按 2 倍速、長按／水平拖曳調進度、快進／快退 10 秒、倍速（0.5x～3.0x）、畫面比例切換、螢幕鎖定、全螢幕選集抽屜、多組標頭防 403 重試、記住第幾集第幾分鐘、上方加入書架／下載／換源 |
| `pages/listen_page.dart` | 小說朗讀全頁播放介面（含「背景混音」快捷按鈕與語速／定時／章節／音色切換） |
| `pages/web_browser_page.dart` | 閱讀瀏覽器（導覽列「瀏覽」）：無痕／紀錄／收藏、閱讀模式、一鍵加入書架／下載、遮蔽廣告 |
| `pages/settings_page.dart` | 「我的」：外觀、導覽列自訂、WebDAV／iCloud 備份還原、快取清除（含封面快取）、關於頁（致謝／GPL-3.0 授權／第三方授權／免責聲明） |
| `services/audio_proxy.dart` | **App 內建本機音訊串流代理**（`127.0.0.1`）：單一普通 GET 上游（不先送 `Range: bytes=0-1`）、前 32 bytes 魔術數偵測真實格式（`sniffAudioFormat`）、補副檔名與正確 MIME、支援 `HEAD` 與 `206 Range` 拖曳、去標頭與 IPv4 自動容錯、邊播邊寫暫存檔 |
| `services/cover_cache.dart` | 書架封面磁碟快取（供 `BookCover` 離線秒開與清除快取時清理） |
| `services/` | 其餘核心服務：`book_cache`、`local_book`（TXT/EPUB/MOBI/UMD/PDF）、`txt_toc_rules`、`backup`（v2 格式）、`webdav`、`replace_rules`、`bookmarks`、`reading_stats`、`web_reader`、`deep_link`（支援 `yueduo://`、`yuedu://`、`legado://`、`aidoku://`，匯入前一律預覽確認）、`debug_log`、`chinese_convert` |
| `tts/` | 朗讀：`read_aloud.dart`、`reader_speaker.dart`（雙播放器預載下一句與跨章預合成、`ttsMixWithOthers` 背景音樂混音）、`offline_voices.dart`、`azure_tts.dart`、`edge_tts.dart` |
| `ui/` | `theme.dart`、`nav_tabs.dart`（預設 `[書架, 發現, 瀏覽, 書源, 我的]`、預設全顯示文字、RSS 預設隱藏）、`headless_web.dart`（背景 WebView 同步 Cookie＋JS 攔截 `fetch`/`XHR`/`Audio`/`iframe`）、`volume_keys.dart`、`widgets.dart` |

---

## 五、開發容易踩的坑（歷次實戰總結）

1. **全螢幕 `Scaffold.body` 與 `Stack` 尺寸塌陷**：
   - `Scaffold.body` 傳給子元件的是 **loose constraints**；如果 `Stack` 內只有 `Positioned` 的影片與控制列，一旦出現任何非 `Positioned` 元件（緩衝 `CircularProgressIndicator`、拖曳進度膠囊、提示膠囊），整個 `Stack` 會瞬間縮到左上角小方塊。
   - 解法已固定：`Scaffold.body` 外包 `SizedBox.expand`，且播放器外層 `Container` 強制 `width: double.infinity, height: double.infinity`（見 `test/video_page_test.dart` 回歸測試）。
2. **控制列不可包在含 `onDoubleTap` 的 `GestureDetector` 裡**：
   - 外層 `onDoubleTap` 會讓控制列裡每顆 `IconButton` 延遲 300ms 才觸發，連點快進還會誤觸雙擊暫停。手勢層必須放在 `Stack` 底層（控制列下方），且 `onLongPressCancel` 須以 `_inLongPress` 旗標保護，避免打斷水平拖曳進度。
3. **有聲書 CDN 奇葩行為（已由 `AudioProxySession` 統一處理）**：
   - 番茄聽書（`fqnovelvod.com`）：網址無副檔名、回報 `Content-Type: video/mp4` 但內容實為 `FF FB` MP3、帶 `Referer` 回 403、雙棧 4G 下 IPv6 偶發 404、AI 朗讀剛拿到網址時會先回 404 等待產生。
   - 水山聽書（`m.ting13.cc`）：章節帶 `,{webView:"true"}` 且串流不給 `Content-Length`（iOS AVPlayer 顯示 `00:00/00:00`）。代理寫完暫存檔後無縫切 `setFilePath` 即補齊總長度，免重複下載。
   - `audio_page.dart` re-export `sniffAudioFormat` 供 `test/speaker_test.dart` 使用，請勿移除。
4. **iOS App 資料夾路徑每次更新都會變**：
   - 絕不存絕對路徑（Aidoku 書源、本機書、封面快取都每次由根目錄組合）。
5. **Aidoku WASM 單執行緒排隊（`_serial`）**：
   - 所有 WASM 呼叫都要排進 `_serial`；圖片請求須走 `AidokuManager.fetch` 沿用 Cloudflare 驗證後的 UA 與 Cookie（`VerifiedHosts`）。
6. **跨書架物件存進度**：
   - `AppStore.saveProgress(book)` 即使在 `i == 0` 且傳入不同 `Book` 實例時也必須同步 `durChapterPos`，避免漫畫頁數／音影秒數存不到。
7. **漫畫仿真翻頁 Key**：
   - `CurlPager` 必須使用 `GlobalKey`（`_curlKey`），換模式／換話／轉向時換新 key。
8. **測試中推全螢幕路由**：
   - `VideoPage._fullscreen()` 會 `await SystemChrome.setPreferredOrientations` 與 `setEnabledSystemUIMode`，在 `testWidgets` 必須攔截 `SystemChannels.platform` 並推進足夠轉場時間，且結束前先退出全螢幕再 `pumpWidget(SizedBox())` 避免 `_ui` 早於全螢幕頁釋放。

---

## 六、目前狀態與後續可做方向

### 已完成（至 v1.0.0）
- 小說（含新版 3D 仿真翻頁、本機書、TTS 雙播放器預載與跨章預合成、背景音樂混音）、漫畫（Legado＋Aidoku 0.7+、模式切換保頁、上方快捷列）、有聲書（本機串流代理、MIME 修正、IPv4 容錯、404 自動等待重試、無長度串流無縫補進度條）、影視（全螢幕手勢、長按 2 倍速、左右拖曳進度、比例／鎖屏／選集、403 重試）、書架封面磁碟快取、書源匯入前預覽確認、正式定名 **閱多（YueDuo）**、GPL-3.0 授權與首個正式版發佈流程。

### 尚未實作／未來可考慮
- **瀏覽器「瀏覽中網頁」改版**：浮動工具列、偵測章節提示、格狀「更多」選單、頁內搜尋（之前只改了首頁）。
- **Aidoku 進階支援**：WASM SIMD、canvas 繪製中文字、需背景網頁跑腳本的書源、搜尋分類篩選器下拉選單；打亂圖片重組移至背景 Isolate 減少大圖捲動卡頓。
- **Legado 書源類型 3**（檔案下載）。
- **專屬「閱多」新 App Icon**（若使用者後續想為「閱多」重新設計圖示，檔案在 `ios_assets/AppIcon.appiconset`）。

---

## 七、使用者偏好的快速備忘
- 配色只留「自訂」和預設「簡白」；有白天／黑夜快捷按鈕。
- 預設導覽列：`書架、發現、瀏覽、書源、我的`（文字全顯示、RSS 預設不放導覽列，可自訂）；閱讀統計從「我的 → 本週閱讀」進。
- 打開「發現」的切換書源選單時**不要自動彈出鍵盤**，點搜尋欄才開鍵盤。
- 導入任何 Legado／Aidoku 書源前都要先跳預覽確認；Aidoku 0.6 以前舊源不讓導入；不內建 Aidoku 社群清單網址。
- 漫畫、有聲書、影片閱讀／播放頁上方都要有「加入書架、下載、換源」。
- 朗讀支援與背景音樂同時播放，開關放在朗讀頁方便切換。
- 繁簡轉換只留「繁體」「簡體」兩項；退出不在書架上的書時問要不要加入書架；免責聲明放「關於・日誌」。
