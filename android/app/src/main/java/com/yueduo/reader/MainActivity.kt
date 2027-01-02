package com.yueduo.reader

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.view.KeyEvent
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.runtime.*
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.Density
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import com.yueduo.reader.core.JsonFile
import com.yueduo.reader.core.Prefs
import com.yueduo.reader.core.ReadingStats
import com.yueduo.reader.ui.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

class MainActivity : ComponentActivity() {
  /** 閱讀頁開著時接手音量鍵 */
  var keys: ((KeyEvent) -> Boolean)? = null
  var onStopHook: (() -> Unit)? = null
  private var picked: ((List<Uri>) -> Unit)? = null
  private val many = registerForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { l -> picked?.invoke(l); picked = null }
  private val single = registerForActivityResult(ActivityResultContracts.OpenDocument()) { u -> picked?.invoke(listOfNotNull(u)); picked = null }

  private var tree: ((Uri) -> Unit)? = null
  private val folder = registerForActivityResult(ActivityResultContracts.OpenDocumentTree()) { u -> val f = tree; tree = null; if (u != null) f?.invoke(u) }
  fun pickFolder(f: (Uri) -> Unit) { tree = f; runCatching { folder.launch(null) }.onFailure { tree = null; Toast.show("打不開檔案挑選器") } }
  private var write: ((java.io.OutputStream) -> Unit)? = null
  private val create = registerForActivityResult(ActivityResultContracts.CreateDocument("application/octet-stream")) { u ->
    val f = write
    write = null
    if (u != null && f != null) AppState.scope.launch { runCatching { withContext(Dispatchers.IO) { contentResolver.openOutputStream(u)!!.use(f) } }.onSuccess { Toast.show("已儲存") }.onFailure { Toast.show("儲存失敗：${it.message}") } }
  }

  override fun onDestroy() { super.onDestroy(); if (now === this) now = null }
  override fun onCreate(s: Bundle?) {
    super.onCreate(s)
    now = this
    enableEdgeToEdge()
    if (Build.VERSION.SDK_INT >= 29) window.isNavigationBarContrastEnforced = false
    fastest()
    Files.picker = { types, multiple, f ->
      picked = f
      runCatching { if (multiple) many.launch(types) else single.launch(types) }.onFailure { picked = null; Toast.show("打不開檔案挑選器") }
    }
    Files.saver = { name, f -> write = f; runCatching { create.launch(name) }.onFailure { Toast.show("打不開檔案挑選器") } }
    if (s == null && Prefs.string("disclaimerAcceptedVersion") == DISCLAIMER) Splash.start()
    setContent {
      AppState.tick
      val dark = when (Prefs.string("themeMode")) { "light" -> false; "dark" -> true; else -> isSystemInDarkTheme() }
      val key = if (Palette.usesCustom) Prefs.map("customPalette").toString() else Prefs.string("basePalette")
      val colors = remember(dark, key) { CS(Palette.current, dark) }
      val face = CustomFonts.face(Prefs.string("appFont"))
      val font = remember(face) { face?.let { FontFamily(it) } }
      LaunchedEffect(dark) {
        // 日夜跟著 App 的設定，不是系統的
        val clear = android.graphics.Color.TRANSPARENT
        enableEdgeToEdge(SystemBarStyle.auto(clear, clear) { dark }, SystemBarStyle.auto(clear, clear) { dark })
        if (Build.VERSION.SDK_INT >= 29) window.isNavigationBarContrastEnforced = false
        window.decorView.setBackgroundColor(colors.bg.argb)
      }
      val d = LocalDensity.current
      CompositionLocalProvider(LocalCS provides colors, LocalAppFont provides font, LocalDensity provides Density(d.density, 1f)) { Root() }
    }
    take(intent)
  }
  override fun onNewIntent(i: Intent) { super.onNewIntent(i); take(i) }
  /** 從檔案管理「用閱多開啟」 */
  private fun take(i: Intent?) {
    if (i?.action != Intent.ACTION_VIEW) return
    i.data?.let { if (DeepLink.handles(it)) DeepLink.open(it) else AppState.open(it) }
    i.action = null
  }

  /** 有些手機預設只給 60Hz，主動要求螢幕能跑到的最高更新率 */
  private fun fastest() {
    @Suppress("DEPRECATION") val now = (if (Build.VERSION.SDK_INT >= 30) display else windowManager.defaultDisplay) ?: return
    val m = now.supportedModes.filter { it.physicalWidth == now.mode.physicalWidth && it.physicalHeight == now.mode.physicalHeight }.maxByOrNull { it.refreshRate } ?: return
    window.attributes = window.attributes.also { it.preferredDisplayModeId = m.modeId }
  }
  fun fullscreen(on: Boolean) {
    WindowCompat.getInsetsController(window, window.decorView).run {
      systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
      if (on) hide(WindowInsetsCompat.Type.systemBars()) else show(WindowInsetsCompat.Type.systemBars())
    }
    if (on) window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON) else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
  }
  fun brightness(v: Float?) { window.attributes = window.attributes.also { it.screenBrightness = v?.coerceIn(0.01f, 1f) ?: WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE } }

  override fun dispatchKeyEvent(e: KeyEvent): Boolean = keys?.takeIf { Nav.layers.lastOrNull { l -> !l.closing }?.kind == Layer.Kind.PAGE }?.invoke(e) == true || super.dispatchKeyEvent(e)
  override fun onStart() { super.onStart(); visible = true; ReadingStats.foreground = true }
  override fun onStop() {
    super.onStop()
    visible = false
    ReadingStats.tick()
    ReadingStats.foreground = false
    onStopHook?.invoke()
    com.yueduo.reader.play.AudioHub.model?.background()
    AutoBackup.flush()
    JsonFile.flushAll()
  }
  companion object {
    @android.annotation.SuppressLint("StaticFieldLeak") var now: MainActivity? = null
      private set
    @Volatile var visible = false
      private set
  }
}
