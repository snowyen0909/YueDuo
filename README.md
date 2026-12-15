# legado_flutter

相容 [Legado（開源閱讀）](https://github.com/gedoor/legado) 書源的跨平台閱讀器，用 Flutter 寫成，
目標是 iOS，也能在 Windows / Android 上執行（方便沒有 Mac 時測試）。

授權：本專案參考 Legado 的規則語法與行為，依 GPL-3.0 開源。

---

#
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

## 功能

**介面**：書架（格狀/清單、繼續閱讀卡片、下拉檢查更新）、發現、書源、我的；淺色/深色/跟隨系統

**閱讀**
- 文字：滑動 / 覆蓋 / 無動畫 翻頁，或上下捲動；字級、行距、段距、邊距、6 種背景、夜間模式
- 點左右兩側翻頁、中間開選單；目錄、章節進度條、自動記錄閱讀位置
- 朗讀（TTS）：自動翻頁、自動接下一章、可調語速，鎖屏可繼續
- 有聲書（書源類型 1）：播放器、倍速、快轉、自動下一章
- 漫畫（書源類型 2）：上下捲動、自動接下一話
- 換源：搜尋所有書源的同名書，依章名對應進度
- 離線快取：往後 50 章 / 到最後 / 全部，背景下載，離線也能開目錄與內容

**書源**
- 匯入：**本機檔案**（.json/.txt，可多選）、網址、`legado://` 連結、剪貼簿
- 搜尋、分組篩選、批次啟用/停用、複製 JSON
- 規則：預設語法、CSS、JSONPath、**XPath**、正則、`{{}}`、`&&` `||` `%%`
- JS：`@js:`、`<js>`、`{{js}}`；`java.ajax/connect/post/get`、`java.getString/getElements`、`cookie.*`、`cache.*`、`source.*`
- **加解密**：`java.aesDecodeToString` 等全系列、`createSymmetricCrypto`、`tripleDES*`、`HMacHex/Base64`、`digestHex`、`md5Encode`
  - 支援 AES / DES / 3DES，ECB / CBC / CFB / OFB / CTR，PKCS5 / PKCS7 / Zero / NoPadding
- **Rhino 相容層**：`org.jsoup.Jsoup`、`java.lang.String/StringBuilder/Integer`、`java.net.URLEncoder/URLDecoder`、
  `java.util.HashMap/ArrayList/Base64`、`android.util.Base64`、`Packages.*`、`JavaImporter`、`importPackage`、
  Java 字串方法（`equals`、`contains`、`replaceAll` 正則語意…）
- **登入**：網頁登入（擷取所有 Cookie，**含 HttpOnly**）、帳號登入（`loginUi` 表單 + `login()`）、手動編輯 Cookie
  - 登入頁的按鈕依書源的 `layout_flexBasisPercent` 排成格狀；按鈕執行時 `result` 是表單內容
- **進階書源（聚合源）**
  - `jsLib`：書源共用的 JS 函式庫，載入到全域，`this.getVariable()` 等寫法可用
  - `data:;base64,...` 網址：不連網，內容以十六進位交給規則（同 Legado）
  - `java.startBrowserAwait()`：開內建瀏覽器，按 ✓ 後把頁面 HTML 交回腳本（書源設定頁就是這樣）
  - `java.startBrowser / refreshExplore / searchBook / toast / longToast`、`book.type` 回寫、`infoMap`
  - 腳本把 `java.ajax` 包在 try/catch 裡也能正常運作（遇到未下載的網址時，之後的寫入與提示都暫緩，下載完重跑）
- **發現頁互動元件**：下拉選單、輸入框、按鈕、`{{js}}` 連結、分類標籤

**同步**：WebDAV（堅果雲、Nextcloud…）備份/還原書源、書架、設定；閱讀進度自動同步

## 尚未支援

- 書源類型 3（檔案下載）、RSS 訂閱、`webView: true` 的網頁渲染抓取
- 仿真（捲曲）翻頁動畫
- 本機 TXT / EPUB 書籍匯入

搜尋時某個書源失敗，搜尋頁上方會顯示「N 個失敗」，點開可以看原因；JS 錯誤在「我的 → JS 除錯日誌」。

## v0.4 新增
- 五套配色（簡白／松綠／櫻粉／暮紫／墨與紙），設定 → 外觀 切換
- 書架資料夾：長按書籍拖到另一本書上建立資料夾，拖到資料夾即移入；資料夾可改名、解散
- 仿真翻頁（GPU shader 捲頁效果）
- 漫畫翻頁方式：上下捲動／左翻（由左往右）／右翻（日漫，由右往左）
- 搜尋紀錄保留（可單筆刪除或清除）
- 搜尋可指定只搜哪些書源
- 發現頁書籍可切換 格狀（直）／清單（橫）

## v0.5 新增
- 發現頁依書源原順序排列：分隔標題整行顯示，分類依 layout_flexBasisPercent 排成多欄（與 Legado 相同）；點分類後自動收起，可再展開
- 匯入本機書籍：TXT（自動判斷 UTF-8／GBK／UTF-16，依「第X章」等標題拆章，沒有章節就按長度分段）與 EPUB（書名、作者、簡介、封面、目錄）

## v0.6.0 新增
- 自訂配色：自己挑主色／背景／卡片／文字（日間、夜間各一組，夜間可自動推算），有即時預覽與調色盤
- 書源編輯：分頁編輯所有 Legado 規則欄位，或直接改 JSON；內建除錯，一鍵跑 搜尋→詳情→目錄→正文；可新建書源
- 內建瀏覽器（含網頁登入）可切換電腦版／手機版網頁
- 版本號：設定頁「關於」顯示版本與建置編號（GitHub Actions 每次打包自動遞增）

## v0.7.0 新增
- 外觀只保留預設「簡白」與「自訂」（舊版選過其他配色的會自動轉成同色系的自訂配色）
- 閱讀器可自訂背景與文字顏色
- 備份到 iCloud 雲碟／從 iCloud 雲碟還原（透過「檔案」App），以及自動備份到 App 文件資料夾
- 書源多選整理：批次刪除、啟用、停用、設定分組、複製 JSON
- 搜尋可限定 小說／漫畫／有聲
- 書架「繼續閱讀」卡片可在設定關閉
- 新 App 圖示（支援 iOS 18 深色、染色圖示）

## v0.8.0：Aidoku 漫畫源（試作）
- 自帶純 Dart 的 WebAssembly 直譯器（lib/aidoku/wasm.dart），可以執行 Aidoku 0.7+ 新版書源（.aix）
- 與 wasmtime 對照的差異測試（test/wasm_test.dart）、真實書源「包子漫畫」端對端測試（test/aidoku_test.dart）
- 書源頁右上角「Aidoku 漫畫源」：從社群清單安裝／更新／移除、從檔案安裝 .aix、書源設定
- 搜尋頁選「漫畫」或「全部」時一起搜 Aidoku 書源；可加入書架、用漫畫閱讀器閱讀
- 尚未支援：舊版（0.6 以前）書源、需要 WebView 或圖片重組（canvas）的書源、首頁（get_home）與篩選器

## v0.9.0：離線神經語音朗讀
- 用開源的 Sherpa-ONNX 在手機上合成語音，不需要網路
- 「我的 → 朗讀 → 朗讀聲音」或閱讀頁朗讀列的聲音按鈕：可一鍵下載推薦模型，或匯入 Sherpa-ONNX 模型壓縮檔（.zip / .tar.bz2）
- 支援 VITS（含 MeloTTS、icefall、中文 Piper）、Kokoro、Matcha；也能讀 MultiTTS 語音包裡 voice/sherpa/ 的模型
- 需要 espeak-ng 的模型（例如 Piper 英文）目前不支援

## v0.9.1
- 修正：更新 App 後 Aidoku 書源找不到 main.wasm（iOS 更新 App 會換資料夾路徑，改成不存絕對路徑）
- 朗讀改成一句一句唸，目前唸到的句子會高亮；離線語音提前合成後兩句、用更多 CPU 核心，等待時間更短
- 漫畫：新增仿真翻頁、自動慢速捲動（可調速度）、換話可選「自動接續」或「手動點下一話」

## v0.9.2
- 朗讀改成唸到逗號就換下一段（高亮也跟著到逗號），太短的片段自動合併
- 漫畫翻頁拆成「翻頁方式（上下捲動／滑動／仿真）」＋「方向（左→右／右→左）」，仿真翻頁也支援右→左

## v0.9.3

- 修正：離線語音朗讀「唸兩句就停」（just_audio 播完後仍處於播放狀態，下一段的 play() 會直接返回；改成等每段真正播完）
- 新增：微軟神經語音（線上）。走微軟官方 Azure 語音服務，可選曉曉、雲希、曉臻、曉曼等；需要自己的 Azure 金鑰（免費方案 F0 每月 50 萬字）
  - 設定 → 朗讀聲音 → 微軟神經語音 → 設定 Azure 金鑰（填「金鑰 1」和區域，例如 eastasia）

## v0.9.4

- 修正：朗讀唸完一頁左右就停。原因是播放器用的是 iOS 預設的音訊類別，螢幕自動鎖定時聲音會被系統中斷，之後就卡住不再往下唸；現在改成「播放／朗讀」類別，鎖定螢幕、切到背景、打開靜音開關都會繼續唸
- 播放器判斷「這段播完」更可靠（忽略上一段留下的舊狀態，並加上播放位置的保險判斷）
- 修正：仿真翻頁模式朗讀時頁碼沒有跟著更新；捲動模式朗讀時會自動捲到正在唸的句子

## v0.9.5

- 朗讀在背景／鎖定螢幕時繼續唸：
  - 系統語音先把下一兩句排進 iOS 的朗讀佇列，句子之間沒有空檔（iOS 會暫停沒在出聲的背景 App）
  - 離線／微軟語音在等合成、換章載入時先播靜音撐住；快唸完一章時先抓下一章
- 朗讀列新增「語速・音量・音調」三條滑桿（0~100）；離線語音的音調用「慢速合成＋提高取樣率」做出來，不影響語速；微軟語音用 SSML 的 pitch
- 聽書修正：音訊網址每次重新向書源取得（避免網址過期 404）；支援「網址,{"headers":…}」寫法、相對網址、夾在文字或 HTML 中的網址；不再強制加 Referer；出錯時按播放鍵會重試

## v0.9.6

- 背景播放：音訊改為不和其他 App 混音的「播放」模式（跟 Podcast App 一樣）；系統語音也改用相同設定
- 聽書：播放前先用 App 自己的連線測試音訊網址（帶書源標頭、Cookie、瀏覽器 UA），依序嘗試「直接串流 → 帶標頭串流 → 下載後播放」；出錯時有「詳細資訊」可以複製
- 新增「朗讀／聽書紀錄」（朗讀聲音頁、聽書頁右上角）：記錄每一句的開始／結束、App 切到背景、音訊被中斷等，方便找出只在手機上發生的問題

## v0.9.7

- 系統語音：關掉 flutter_tts「每唸完一句就關閉音訊工作階段」的預設行為（在背景時一關掉，iOS 就會暫停 App，也無法再打開）
- 開始朗讀時在前景先啟用音訊工作階段；紀錄中加入啟用結果
- 聽書：音訊伺服器回 403／404 時說明是伺服器擋下這支手機的網路

## v0.10.0

- 新增影片書源（bookSourceType 4）：播放頁有選集、倍速、全螢幕（橫向）、記住每集進度、播完自動下一集；搜尋類型多了「影片」
- 修正：`meta[property=og:title]` 這類 CSS 屬性選擇器被誤當成索引（「Invalid radix-10 number」）；屬性值沒加引號也能用
- 修正：書源登入按鈕用 `result.get("欄位")`／`source.getLoginInfoMap().get()` 讀不到表單值（閱讀裡它們是 Java Map）
- 新增 `java.getVerificationCode(圖片)`：顯示圖片驗證碼讓使用者輸入
- 正文規則是 JS 時，網頁回 4xx 也照樣交給規則（跟閱讀一樣）

## v0.10.1

- 修正「JS 需要的網頁太多（超過 60 次 ajax）」：書源用時間戳或亂數簽名網址時（Y5影院、哔哩哔哩听书），重跑腳本每次網址都不同；現在同一次解析內 Date.now()、Math.random()、java.randomUUID() 都固定
- 修正 `{{@@規則##正則}}`：內嵌規則裡的 ## 不再被當成整條規則的取代（水山听书的分類、簡介）
- `href="javascript:;"` 不當成網址（跟閱讀一樣），目錄網址會改用詳情頁
- 網址選項接受 JS 物件寫法：鍵不加引號、單引號、中文引號（例如 `{webView:“true”}`）
- 支援網址選項 `webView`、`webJs` 與正文的 `sourceRegex`：在背景用 WebView 載入網頁，抓出真正的音訊網址
- B 站 .m4s 音訊下載後以 m4a 播放

## v0.11.0

- 新增「閱讀統計」（設定最上面）：連續閱讀天數與最長紀錄、每日熱度圖、今年每月的章數／頁數／作品／時數、今年讀最久的書
  - 打開書、漫畫、聽書、影片時計時；文字書五分鐘沒翻頁也沒朗讀就暫停，聽書／影片只算播放的時間
- 搜尋的「指定書源」可以選 Aidoku 漫畫源
- 離線下載可以自訂從第幾章開始、下載幾章；下載完成（或停止）會提醒：App 在前景顯示在畫面下方，在背景用系統通知
- 朗讀在背景停住時，回到 App 會跳出提示，可以一鍵複製朗讀紀錄

## v0.12.0

- 新增「訂閱」分頁（閱讀的訂閱源）：匯入網址或 JSON；支援 sortUrl 分類、ruleArticles 等規則、標準 RSS／Atom、singleUrl 直接開網頁；有 ruleContent 的在 App 內顯示內文，沒有的開網頁
- 一鍵導入：書源網站的「一鍵導入」（yuedu://、legado:// 連結）會打開 App，先列出要導入的書源／訂閱源（標出新增或更新），確認後才導入
- 新增「下載管理」（設定 → 資料）：正在下載的進度、每本已下載幾章與佔用空間，可以打開閱讀、看已下載的章節、刪除下載
- 新增音量鍵翻頁（設定 → 外觀）：音量－下一頁、音量＋上一頁；朗讀時自動停用
- 閱讀統計：移除「今年讀最久」，改成「閱讀紀錄」，可以刪除單本或全部清除；修正 iOS 剛開 App 時時間不計算（顯示 0 分鐘）
- 設定 → 資料 → 「日誌」：App（朗讀、聽書、影片、WebView）與書源 JS 的執行紀錄，可以複製

## v0.13.0

- 新增「微軟 Edge 語音（免金鑰）」（設定 → 朗讀聲音）：純 Dart 實作 `rany2/edge-tts` v7.3+ 協定（含 `Sec-MS-GEC v2` 與時鐘偏差校正），免申請 Azure 金鑰即可選用曉曉、雲希、曉臻等微軟神經語音並試聽（需要網路；屬非官方介面，微軟若調整驗證可能暫時失效）

## v0.13.1

- 修正微軟 Edge 語音連線回傳 HTTP 403：`dart:io` `WebSocket.connect` 預設會先附帶 `Dart/... (dart:io)` 的 `User-Agent` 再疊加自訂標頭，導致微軟拒絕握手；改以獨立 `HttpClient` 清空預設 `User-Agent` 與 `Accept-Encoding` 並補齊內建 14 個中文 Edge 語音

## v0.13.2

- 修正小說朗讀切到背景或鎖定螢幕後停住：
  - 新增獨立背景音訊保活播放器（`BackgroundAudioKeeper`），在朗讀期間持續循環極低音量靜音 WAV，消除切句、等待網路合成（Edge／Azure）或換章時的無聲空檔，避免被 iOS 暫停 App
  - 關閉 `just_audio` 每句自動呼叫 `AudioSession.setActive(true)`（改由前景統一啟用），避免在背景被系統拒絕而靜默卡住；補上系統音訊中斷（來電等）暫停／自動恢復處理
  - 修正系統語音（`flutter_tts`）iOS `playback` 音訊類別移除不相容的 `allowBluetooth` 選項
- 將「音量鍵翻頁」開關從「我的 → 外觀」移至小說閱讀器內的「外觀」面板，切換立即生效

## v0.13.3

- 優化朗讀句間流暢度，消除說完一句後「卡一下」才接下一句的停頓：
  - `JustAudioClipPlayer` 改為雙播放器輪流預載（ping-pong）：目前句子播放時就將下一句 MP3 預先載入備用播放器，切句時直接開播、省去 `pause → setFilePath → 預緩衝` 的 ~220 ms 空檔
  - 線上神經語音（Edge／Azure）改為依完整句號切分並合併過短句、預抓後三句，不再於每個逗號切斷連線，讓神經語音自然流暢地唸完整句
