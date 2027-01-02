package com.yueduo.reader.core

/** 使用者設定。鍵名、預設值與 iOS 版相同，備份互通 */
object Prefs {
  private val defaults: Map<String, Any?> = mapOf(
    "showContinueCard" to true, "bookOpenAnim" to true, "fontSize" to 19.0, "preloadChapters" to 1, "lineHeight" to 1.8, "paraSpacing" to 0.6, "padding" to 22.0,
    "readerTheme" to 0, "readerFollowApp" to true, "askAddToShelf" to true, "pageMode" to "slide", "autoReadSec" to 15.0, "autoScrollSpeed" to 30.0,
    "themeMode" to "system", "appLanguage" to "system", "appFont" to "", "readerFont" to "", "shelfLayout" to "grid", "shelfSize" to 1, "shelfSort" to "recent", "shelfKind" to "",
    "ttsRate" to 0.5, "ttsPitch" to 1.0, "ttsVolume" to 1.0, "ttsVolumeFollowSystem" to true, "ttsHighlightStyle" to "text", "ttsHighlightColor" to 0, "ttsPronunciation" to "[]",
    "mangaMode" to "scroll", "mangaChapterMode" to "auto", "mangaSpread" to true, "mangaAutoSpeed" to 80.0,
    "webdavUrl" to "", "webdavUser" to "", "webdavPass" to "", "syncProgress" to true, "backupFiles" to true, "ttsBoost" to 1.0, "mediaBoost" to 1.0, "browserZoom" to 100, "readerCompanion" to true, "companionOK" to false, "discoverTry" to true, "discoverWiden" to true, "novelTransMode" to "only", "novelTransEngine" to "google", "novelTransPreload" to true, "mangaTransEngine" to "free", "mangaTransSrc" to "auto", "mangaTransDst" to "auto", "adBlock" to true, "adUpdate" to "wifi", "splashOn" to true, "splashSec" to 1.5, "hiddenTabs" to listOf(2),
  )
  private val file = JsonFile("settings.json")
  private var state: MutableMap<String, Any?> = mutableMapOf()
  /** 改了設定就通知畫面 */
  var onChange: () -> Unit = {}

  fun load() = synchronized(this) { state = file.load().asMap().toMutableMap() }

  val all: Map<String, Any?> @Synchronized get() = state.toMap()
  @Synchronized fun value(k: String): Any? = state[k] ?: defaults[k]
  fun string(k: String) = Json.text(value(k))
  fun bool(k: String) = value(k) as? Boolean ?: false
  fun num(k: String) = (value(k) as? Number)?.toDouble() ?: 0.0
  fun int(k: String) = (value(k) as? Number)?.toInt() ?: 0
  fun map(k: String) = value(k).asMap()
  fun list(k: String) = value(k) as? List<*>
  fun strings(k: String) = list(k)?.map { Json.text(it) } ?: emptyList()

  fun set(k: String, v: Any?) = merge(mapOf(k to v))
  fun merge(m: Map<String, Any?>) {
    synchronized(this) { m.forEach { (k, v) -> if (v == null) state.remove(k) else state[k] = v } }
    file.save { synchronized(this) { state.toMap() } }
    onChange()
  }
}
