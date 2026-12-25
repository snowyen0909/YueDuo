package com.yueduo.reader

import android.app.Application
import com.yueduo.reader.core.*
import com.yueduo.reader.ui.CustomFonts
import java.io.File
import kotlin.concurrent.thread

class App : Application() {
  override fun onCreate() {
    super.onCreate()
    me = this
    Paths.root = File(filesDir, "yueduo").also { it.mkdirs() }
    Res.open = { assets.open(it) }
    val old = Thread.getDefaultUncaughtExceptionHandler()
    // 閃退原因寫下來，下次在「關於・日誌」看得到
    Thread.setDefaultUncaughtExceptionHandler { t, e ->
      runCatching { File(Paths.root, "crash.txt").writeText(java.util.Date().toString() + "\n" + android.util.Log.getStackTraceString(e)); JsonFile.flushAll() }
      old?.uncaughtException(t, e)
    }
    Prefs.load()
    KvStore.load()
    CookieStore.load()
    // 用這支手機網頁元件自己的識別，書源連線和驗證網頁才一致。問它要花點時間，先用上次的
    KvStore.get("webUserAgent")?.let { Http.userAgent = it }
    thread(isDaemon = true) { Thread.sleep(1500); runCatching { android.webkit.WebSettings.getDefaultUserAgent(this) }.getOrNull()?.takeIf { it.isNotBlank() }?.let { Http.userAgent = it; if (KvStore.get("webUserAgent") != it) KvStore.put("webUserAgent", it) } }
    Pictures.folder = File(cacheDir, "manga").also { it.mkdirs() }
    thread(isDaemon = true) { Thread.sleep(8000); runCatching { Pictures.trim() } }
    CustomFonts.loadAll()
    AppState.load()
    // 簡繁字典讀起來要一下，會用到就先在背景準備
    if (ChineseConvert.mode.isNotEmpty() || AppLocale.simplified) thread(isDaemon = true) { ChineseConvert.convert("预热", if (ChineseConvert.mode.isEmpty()) "t2s" else ChineseConvert.mode) }
  }
  companion object { lateinit var me: App }
}
