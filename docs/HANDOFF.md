# 交接文件：閱讀（legado_flutter）iOS 移植

> 給接手這個專案的人或 AI（Claude、Gemini Antigravity…）。先讀完「一、二、三」再動手。
> 最後更新：2026-12-17，版本 v0.24.1（build 43）。功能清單與每版改了什麼看根目錄 `README.md`。

---

## 一、專案是什麼

- 把 Android 小說閱讀器 **Legado（開源閱讀）3.25** 移植到 **iOS**，用 **Flutter** 重寫（不是包 Android 程式碼）。
- 相容 Legado 書源／訂閱源／淨化規則／TXT 目錄規則的 JSON 格式；另外相容 **Aidoku**（iOS 漫畫 App）的新版 `.aix` 書源，WASM 由我們自己寫的直譯器執行。
- Repo：<https://github.com/snowyen0909/rD>，分支 `main`。GPL-3.0。
- 使用者**沒有 Mac**：每次推到 `main`，GitHub Actions（macos-15）自動打包**未簽章 IPA**，使用者下載後用 Sideloadly 裝到自己的 iPhone／iPad 測。
- 介面全部**繁體中文（台灣用字）**。

## 二、和使用者（Snow）的合作默契

### 溝通
- **一律用繁體中文回覆**。使用者時區 UTC+8（台北）。
- 使用者的訊息通常很短、一次塞很多項（用逗號分開），常附截圖或螢幕錄影：
  - **紅圈／紅框**＝要改或要移除的地方；**黃圈**＝要搬到別處的東西。
  - 附「別的 App」的截圖／影片＝「照這個樣子做」（常見參考：原版 Aidoku、iOS 上的「源閱讀」、其他中文閱讀器）。要分辨截圖是我們的 App 還是參考 App（看頁碼格式、配色、簡繁體）。
- 回覆格式：**逐項說明做了什麼**（粗體小標＋條列），最後才寫沒做到、要使用者提供的資訊。不要長篇解釋技術細節，使用者在意的是「手機上看到什麼」。
- 說不清楚的 bug（例如「漫畫音量鍵有問題」）：先修能找到的原因，回覆時**具體列出幾種可能的症狀**請使用者對號入座。
- 無法重現的問題（例如禁漫天堂打開書崩潰）：老實說沒重現，加診斷日誌，請使用者到「我的 → 關於・日誌 → 日誌」複製給你。

### 做事方式
- 需求清楚就**直接做完、推上去、等 CI 綠燈**，再回報。不要先列計畫等批准。
- 使用者說「**給我看先不改**」或要「重新設計」時：先在設計畫布做提案（見下方連結），等使用者說「這版可以」或給修改意見才改 App。
- 使用者對 UI 的品味：
  - 不喜歡**說明文字太多**（v0.22.2 全 App 精簡過一次）。新功能的提示、空白頁說明要短。
  - 改版後不喜歡的部分會說「改回來」→ 立刻照原樣還原（v0.20.1 就是這樣）。
  - 喜歡可以**自訂**（導覽列順序、閱讀頁上方按鈕、點擊翻閱區、配色…）。
- 每次發版：
  1. `lib/version.dart` 的 `appVersion` 和 `pubspec.yaml` 的 `version: x.y.z+N` 一起加（N 每次 +1）。
  2. `README.md` 的「更新紀錄」最上面加一節（用使用者看得懂的話寫）。
  3. commit 訊息用中文、以版本號開頭，例如 `v0.24.0: TXT 目錄規則、漫畫載入進度圈`。
  4. 推送前一定 `git fetch origin main && git rebase FETCH_HEAD`（使用者會在 GitHub 網頁上改 README，也會用 Gemini Antigravity 改程式）。
  5. `gh run watch` 等 CI 成功再回報。
- **同一個工作目錄不要兩個 AI 同時改**（曾發生過另一個 session 同時在改、留下沒提交的檔案）。開工前先 `git status`、看檔案修改時間。

### 不做的事（界線，接手後請維持）
- 使用者曾提供某書源的**測試帳號密碼**：**絕對不要用來登入、不要寫進任何檔案或 repo**。登入一律由使用者在自己手機上測。
- **微軟 Edge 語音**（`lib/tts/edge_tts.dart`）是使用者自己做的非官方介面；不要再擴充繞過驗證（Sec-MS-GEC）的部分，只在文件裡用使用者的話描述。
- 不移植**微軟離線語音包**（專有授權）。
- 不繞過音訊／網站的**地區封鎖**（例如番茄聽書 404）。
- 使用者給過一些逆向工程的資料夾（例如 StoneRead）：只參考「功能」自己重寫，**不要複製反編譯的程式碼、不要用它的伺服器或金鑰**，不碰它的「安全線索」資料夾。
- **成人書源**（例如禁漫天堂 `zh.jmcomic`）：可以幫忙除錯相容性，但**不要放進 repo 的測試資料**、不要看它的圖片內容。除錯用的暫存測試放在 repo 外（或 `test/_scratch_*`，已列在 `.git/info/exclude`）。
- 不用 `git reset --hard` 之類會丟資料的指令。

## 三、開發環境與流程

### 在沒有 Mac 的 Linux 工作區
```bash
export PATH=/opt/flutter/bin:$PATH                       # Flutter 3.50.x
export LIBQUICKJSC_TEST_PATH=/root/.pub-cache/hosted/pub.dev/flutter_js-0.8.7/linux/shared/libquickjs_c_bridge_plugin.so
flutter analyze                                           # 必須 No issues
flutter test                                              # 全部測試（約 2 分半）
```
- **截圖測試**（看畫面用，產生的圖在 `test/goldens/`，不進版控）：
  ```bash
  SCREENSHOTS=1 flutter test test/screens_test.dart --update-goldens --plain-name '書架'
  ```
  測試名稱：`書架`、`閱讀`、`詳情`、`書源、我的`、`Aidoku 首頁版面`、`iPad 橫放兩頁並排…`（含瀏覽器首頁 `60_browser_home`）等。字型用 NotoSerifCJK。
- **仿真翻頁 shader** 編譯檢查：
  ```bash
  /opt/flutter/bin/cache/artifacts/engine/linux-x64/impellerc --sksl --runtime-stage-gles --runtime-stage-metal --iplr \
    --input=shaders/page_curl.frag --sl=/tmp/curl.iplr --spirv=/tmp/curl.spv \
    --include=/opt/flutter/bin/cache/artifacts/engine/linux-x64/shader_lib --input-type=frag
  ```
- `pkill -f` 會把自己的 shell 也砍掉，別用會比對到自己指令列的樣式。
- 工作區對外網路有白名單（GitHub、pub、npm 可以），書源網站大多連不到，所以書源相關測試都用**假伺服器＋存好的回應**（`test/fixtures/`）。

### CI（`.github/workflows/build-ios.yml`）
- repo 只放 `lib/`、`test/`、`assets/`、`shaders/`、`ios_assets/`；iOS 專案在 CI 裡用 `flutter create` 產生，再用 PlistBuddy 改 Info.plist：允許 http、桌面名稱「閱讀」、URL scheme `yuedu` / `legado` / `aidoku`、背景音訊、檔案分享。
- 先跑一串「嚴格」單元測試（清單寫在 workflow 第 70 行左右，**新增測試檔記得加進去**），再 `flutter build ios --release --no-codesign`，產出 IPA artifact。
- 推送指令：`git -c push.negotiate=true push -q origin HEAD:main`。
- 查 CI：`gh run list -R snowyen0909/rD -L 1`、`gh run watch <id> -R snowyen0909/rD --exit-status`。

### 設計畫布
- 「閱讀 App 介面改版提案」：<https://claude.ai/artifact/XkifphRMzFtmeoq5FaEVT3>（書架、發現、詳情、我的、瀏覽器三張）。
- 目前 App 的視覺是「紙本書房」：米白底、深墨字、標題用襯線字（Noto Serif TC）、藍色強調色；導覽列是浮動圓角條，選中的分頁有淡色底。

## 四、程式架構地圖（`lib/`）

| 位置 | 內容 |
|---|---|
| `main.dart` | 啟動：載入 store、字型、書籤、TXT 目錄規則、Aidoku 原生網路層與真人驗證、深層連結；未接住的錯誤寫進日誌 |
| `store.dart` | `AppStore`：書源、書架、訂閱源、設定（`settings` map，`getS/getB/getD/set`），存在 SharedPreferences |
| `engine/` | Legado 規則引擎：`analyze_rule`（CSS/JSONPath/XPath/正則/JS）、`analyze_url`（網址選項、`AnalyzeUrl.client`）、`js_engine`（flutter_js＋`java.*`／Rhino 相容層）、`web_book`（搜尋→詳情→目錄→正文）、`cookie_store`、`kv_store`、`native_client`（iOS 用 cupertino_http）、`rss` |
| `aidoku/` | Aidoku 相容：`wasm.dart`（自寫 WASM 直譯器，MVP＋bulk memory，**無 SIMD**）、`runtime.dart`（host imports：std/net/html/json/defaults/canvas/js…、`_serial` 一次一個呼叫、真人驗證 `challengeSolver`、`VerifiedHosts` 沿用驗證時的 UA）、`aidoku_manager.dart`（安裝、清單、轉成 App 的 Book、登入含 OAuth、備份）、`canvas_draw.dart`（變形／填色／描邊／文字）、`image_provider.dart`（`AidokuNetImage`、打亂圖片重組 `AidokuProcessedImage`、下載進度）、`postcard.dart`（Rust postcard 編解碼）、`home.dart`、`selector.dart` |
| `pages/` | 各畫面。閱讀器在 `pages/reader/`：`reader_page.dart`（小說閱讀、選單、朗讀、下拉書籤、上方按鈕可自訂）、`curl_pager.dart`＋`shaders/page_curl.frag`（仿真翻頁，iPad 雙頁以書脊為軸）、`tap_zone_page.dart`（點擊區；小說 `tapZones`、漫畫 `mangaTapZones`） |
| `pages/manga_page.dart` | 漫畫：上下捲動／滑動／仿真、方向、雙頁、音量鍵、點擊區（只在翻頁模式）、載入進度圈、頁碼「第1話：1/26」、背景跟日夜 |
| `pages/web_browser_page.dart` | 閱讀瀏覽器（導覽列「瀏覽」）：首頁有無痕／紀錄／收藏方塊鍵、搜尋框、導航；瀏覽中有閱讀模式、加入書架、遮蔽廣告 |
| `services/` | `book_cache`（章節快取；本機書在 `local_books/`，路徑每次組，因為 iOS 更新 App 後路徑會變）、`local_book`（TXT/EPUB/MOBI/UMD/PDF 匯入、TXT 重新拆章）、`txt_toc_rules`、`backup`（v2 格式）、`webdav`、`replace_rules`、`bookmarks`、`reading_stats`、`web_reader`（瀏覽器資料）、`deep_link`、`debug_log`（寫檔，App 被殺後還看得到）、`chinese_convert`（OpenCC） |
| `tts/` | 朗讀：系統語音、離線 Sherpa-ONNX、Azure、Edge；`reader_speaker` 管句子高亮與背景播放 |
| `ui/` | `theme.dart`（配色、`AppTheme`、`paperPalette`）、`nav_tabs.dart`（導覽列分頁、順序、`notInNav`）、`volume_keys.dart`（音量鍵翻頁：所有閱讀頁共用一個監聽）、`widgets.dart`（`GroupCard`、`SectionTitle`、`EmptyHint`、`MaxWidth`、`toast`…） |

### 幾個容易踩的坑
- **iOS 的 App 資料夾路徑每次更新都會變**：不要存絕對路徑（Aidoku 書源資料夾、本機書都是每次用根目錄組出來）。
- **Aidoku 書源執行是單執行緒排隊**（`_serial`）：任何會呼叫 WASM 的功能都要走 `_serial`，否則會互相蓋掉記憶體。
- **Aidoku 網路**：iOS 上用系統網路層（cupertino_http），UA 用 WebView 真實 UA；過了 Cloudflare 驗證的網站要沿用驗證時的 UA 與 Cookie（`VerifiedHosts`）。圖片也要走 `AidokuManager.fetch`，不然會被擋（輕小說文庫封面就是這樣修好的）。
- **音量鍵翻頁**：iOS 沒有音量鍵事件，是監聽系統音量變化再調回原值；系統只有一個監聽，所以 `VolumeKeyPager` 是全域共用、最後打開的閱讀頁接收。
- **Java 正則 vs Dart 正則**：Legado 規則的開頭行內旗標 `(?i)`、`(?m)` Dart 不支援，`TxtTocRule.compile` 會轉成參數；可變長度 lookbehind Dart 可以。
- 改漫畫仿真翻頁：`CurlPager` 要用 **GlobalKey**（`_curlKey`），換模式／換話／轉橫直時換新 key；以前用 `ValueKey` 導致音量鍵和點擊都翻不動。
- 設定值存在 `AppStore.settings`，**新設定會自動進備份**（WebDAV 帳密除外）。

## 五、目前狀態與待辦

### 等使用者回報
- **禁漫天堂（Aidoku `zh.jmcomic`）打開書會崩潰**：用模擬的 API（AES 加密回應）跑過搜尋、詳情、目錄、圖片重組、詳情頁畫面都正常，沒重現。v0.23.0 起每次書源呼叫和網路請求都寫進日誌，請使用者重現後把日誌傳來，看最後幾行卡在哪。使用者後來的截圖顯示漫畫已經能打開，需要確認崩潰是否還在。
- **漫畫音量鍵**：v0.22.1 修了仿真模式翻不動和捲動模式找不到開關；若還有問題要問是哪個模式、什麼症狀。
- **漫畫背景改成跟日夜**（v0.24.0）：使用者若不要淺色背景就改回全黑。

### 還沒做
- 瀏覽器「瀏覽中網頁」的改版（浮動工具列、偵測到章節的提示、格狀「更多」選單、頁內搜尋）：設計畫布上有提案，使用者只回饋了首頁的部分，問過要不要做，還沒回答。
- Aidoku：舊版（0.6 以前）書源、WASM SIMD、canvas 畫中文字、需要在背景開網頁跑腳本的書源、搜尋篩選器的分類下拉選單。
- Legado 書源類型 3（檔案下載）。
- 打亂圖片重組在主執行緒做，大圖每張約 1 秒，捲動可能卡頓；可以考慮把圖片解碼／編碼移到 isolate。

## 六、使用者曾經講過的偏好（照時間）
- 配色只留「自訂」和預設「簡白」；小說文字與背景色可自訂；有白天黑夜 icon。
- 書架可以拉資料夾、長按直接進管理（不要另外一頁）。
- 漫畫要有左翻／右翻、上下捲動、仿真；換話可選手動或自動。
- 搜尋可以只搜指定書源（含 Aidoku），可選搜小說或漫畫。
- 外觀頁要像 iOS 設定那樣分組；導覽列分頁可移動、可關；閱讀統計不放導覽列（從「我的 → 本週閱讀」進）。
- 繁簡轉換只留「繁體」「簡體」兩個選項。
- 退出不在書架上的書時問要不要加入書架。
- Aidoku 社群清單網址**不要內建**，讓使用者自己加。
- 免責聲明放在「關於・日誌」。
- 說明文字越少越好。
