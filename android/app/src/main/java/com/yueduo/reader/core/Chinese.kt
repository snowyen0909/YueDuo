package com.yueduo.reader.core

import java.util.Locale

/** OpenCC 字典（Apache-2.0）：先比對詞組（最長優先），再逐字轉 */
object ChineseConvert {
  private class Dict(c: String, p: String) {
    val chars = HashMap<Char, String>(6000)
    val phrases = HashMap<String, String>(60000)
    val longest = HashMap<Char, Int>()
    init {
      for (n in listOf(p, c)) Res.open("$n.txt").bufferedReader().useLines { ls ->
        for (l in ls) {
          val t = l.indexOf('\t')
          if (t <= 0) continue
          val v = l.substring(t + 1).substringBefore(' ')
          if (t == 1) chars[l[0]] = v else {
            phrases[l.substring(0, t)] = v
            longest[l[0]] = minOf(maxOf(longest[l[0]] ?: 0, t), 12)
          }
        }
      }
    }
    fun apply(s: String): String {
      val o = StringBuilder(s.length + 16)
      var i = 0
      while (i < s.length) {
        var n = minOf(longest[s[i]] ?: 0, s.length - i)
        var hit: String? = null
        while (n >= 2) {
          hit = phrases[s.substring(i, i + n)]
          if (hit != null) break
          n--
        }
        if (hit != null) { o.append(hit); i += n } else {
          val v = chars[s[i]]
          if (v != null) o.append(v) else o.append(s[i])
          i++
        }
      }
      return o.toString()
    }
  }
  private val dicts = HashMap<String, Dict>()
  private fun dict(c: String, p: String) = synchronized(dicts) { dicts.getOrPut(c) { Dict(c, p) } }

  /** 閱讀器設定：空字串不轉換、s2tw 轉繁體（台灣用語）、t2s 轉簡體 */
  val mode: String get() = Prefs.string("chineseConvert").let { if (it == "s2t") "s2tw" else it }

  fun convert(s: String, mode: String = this.mode): String = when {
    mode.isEmpty() || s.isEmpty() -> s
    mode == "t2s" -> dict("TSCharacters", "TSPhrases").apply(s)
    else -> dict("STCharacters", "STPhrases").apply(s).let { if (mode == "s2tw") dict("TWVariants", "TWPhrases").apply(it) else it }
  }
}

/** 介面語言：預設繁體，可切簡體 */
object AppLocale {
  private val terms = listOf(
    "導覽列" to "导航栏", "資料夾" to "文件夹", "上下捲動" to "上下滚动", "自動捲動" to "自动滚动", "捲動" to "滚动", "全螢幕" to "全屏", "螢幕" to "屏幕", "影片" to "视频", "音訊" to "音频",
    "快取" to "缓存", "預設" to "默认", "雲碟" to "云盘", "檔案" to "文件", "設定" to "设置", "搜尋" to "搜索", "連結" to "链接", "匯入" to "导入", "匯出" to "导出", "網路" to "网络", "裝置" to "设备",
    "介面" to "界面", "軟體" to "软件", "相容" to "兼容", "紀錄" to "记录", "資訊" to "信息", "字級" to "字号", "剪貼簿" to "剪贴板", "伺服器" to "服务器", "圖示" to "图标", "點選" to "点选", "程式" to "程序",
    "帳密" to "账密", "字體" to "字体", "繁體" to "繁体", "簡體" to "简体")
  val code: String get() = Prefs.string("appLanguage").let { if (it == "zh_Hant" || it == "zh_Hans") it else "system" }
  val simplified: Boolean
    get() = if (code != "system") code == "zh_Hans" else Locale.getDefault().let { it.language == "zh" && (it.script == "Hans" || it.script.isEmpty() && it.country in listOf("CN", "SG", "")) }
  val label: String get() = mapOf("zh_Hant" to "繁體中文", "zh_Hans" to "簡體中文")[code] ?: "跟隨系統"

  private val cache = HashMap<String, String>()
  fun translate(s: String): String {
    if (s.isEmpty() || !simplified) return s
    return synchronized(cache) { cache.getOrPut(s) { ChineseConvert.convert(terms.fold(s) { a, t -> a.replace(t.first, t.second) }, "t2s") } }
  }
}
fun tr(s: String) = AppLocale.translate(s)
