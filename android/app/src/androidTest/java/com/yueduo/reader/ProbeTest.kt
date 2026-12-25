package com.yueduo.reader

import android.content.Intent
import android.os.SystemClock
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.UiDevice
import com.yueduo.reader.browser.Web
import com.yueduo.reader.core.*
import com.yueduo.reader.ui.Nav
import kotlinx.coroutines.*
import org.junit.Test
import java.io.File

/** 只看驗證頁在兩種載入方式下的反應，不代替使用者按任何東西 */
class ProbeTest {
  private val ins = InstrumentationRegistry.getInstrumentation()
  private val ctx = ins.targetContext
  private val out = ctx.getExternalFilesDir("shots")!!.also { it.mkdirs() }
  private fun <T> main(f: () -> T): T { var r: Result<T>? = null; ins.runOnMainSync { r = runCatching(f) }; return r!!.getOrThrow() }
  @Test fun probe() {
    val dev = UiDevice.getInstance(ins)
    main { Prefs.merge(mapOf("disclaimerAcceptedVersion" to "v1.0", "splashOn" to false)) }
    ctx.startActivity(Intent(ctx, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)); SystemClock.sleep(4000)
    val site = "https://www.wenku8.net/"
    fun note(s: String) = File(out, "log.txt").appendText(s + "\n")
    note("OKHTTP " + runBlocking { runCatching { Http.data(site + "cdn-cgi/trace").let { String(it.body) } }.getOrElse { it.say } }.replace('\n', ' '))
    note("OKHTTP HOME " + runBlocking { runCatching { Http.data(site, headers = mapOf("User-Agent" to Http.userAgent)).let { "${it.code} ${it.headers["cf-mitigated"]}" } }.getOrElse { it.say } })
    for ((i, early) in listOf(true, false, true, false).withIndex()) {
      main { android.webkit.CookieManager.getInstance().removeAllCookies(null); android.webkit.WebStorage.getInstance().deleteAllData(); Web.early = early }
      SystemClock.sleep(1500)
      Log.add("==== early=$early")
      var r: Boolean? = null
      main { AppState.scope.launch { r = Web.challenge(site, Http.userAgent) } }
      for (k in 1..3) { SystemClock.sleep(12000); dev.takeScreenshot(File(out, "probe-$i-$early-$k.png"), 0.5f, 90) }
      note("early=$early result=$r cookies=" + CookieStore.parse(main { android.webkit.CookieManager.getInstance().getCookie(site) } ?: "").keys)
      main { Nav.close() }; SystemClock.sleep(1500)
    }
    Log.all.forEach { note("LOG $it") }
  }
}
