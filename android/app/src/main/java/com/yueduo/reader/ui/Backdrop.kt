package com.yueduo.reader.ui

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.RectF
import android.util.LruCache
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.dp
import com.yueduo.reader.AppState
import com.yueduo.reader.core.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import kotlin.math.roundToInt

/** 閱讀頁的圖片背景：日間、夜間各一張，可調遮罩、模糊和文字深淺。設定鍵與資料夾同 iOS 版 */
object Backdrop {
  /** [light]：文字用淺色（遮罩跟著用深色） */
  data class Look(val file: String = "", val mask: Double = 0.35, val blur: Double = 0.0, val light: Boolean = false) { fun json() = mapOf("file" to file, "mask" to mask, "blur" to blur, "light" to light) }
  private fun key(night: Boolean) = if (night) "readerImageNight" else "readerImageDay"
  private fun file(n: String) = File(Paths.dir("reader_bg"), n)

  fun look(night: Boolean): Look? {
    val m = Prefs.map(key(night))
    val f = Json.text(m["file"])
    if (f.isEmpty() || '/' in f || !file(f).exists()) return null
    fun n(k: String, d: Double) = (m[k] as? Number)?.toDouble() ?: d
    return Look(f, n("mask", 0.35), n("blur", 0.0), m["light"] as? Boolean ?: night)
  }
  fun save(l: Look, night: Boolean) = Prefs.set(key(night), l.json())
  /** 縮小並存檔，回傳檔名；在背景執行緒呼叫 */
  fun store(d: ByteArray): String { val n = "${System.currentTimeMillis()}.jpg"; val b = Splash.decode(d, 2600) ?: throw AppError("不是可用的圖片"); file(n).writeSafely { f -> f.outputStream().use { b.compress(Bitmap.CompressFormat.JPEG, 88, it) } }; return n }
  fun use(n: String, night: Boolean) { val old = look(night); save((old ?: Look(light = night)).copy(file = n), night); drop(old?.file) }
  fun remove(night: Boolean) { val old = look(night)?.file; Prefs.set(key(night), null); drop(old) }
  /** 日夜都沒在用才刪檔 */
  private fun drop(f: String?) { if (!f.isNullOrEmpty() && look(false)?.file != f && look(true)?.file != f) file(f).delete() }

  fun ink(l: Look) = if (l.light) Color(0xFFE4DED2) else Color(0xFF1F1B17)
  private val cache = object : LruCache<String, Bitmap>(56 shl 20) { override fun sizeOf(k: String, v: Bitmap) = v.byteCount }

  /** 依畫面大小裁好、模糊、蓋上遮罩；翻頁時直接貼，不用重算 */
  fun image(l: Look, w: Int, h: Int): Bitmap? {
    if (w < 2 || h < 2) return null
    val k = "$l|${w}x$h"
    cache[k]?.let { return it }
    val soft = l.blur > 0.5
    val src = runCatching { Splash.decode(file(l.file).readBytes(), if (soft) 350 else maxOf(w, h)) }.getOrNull()?.let { if (soft) blur(it, (l.blur * 0.4).roundToInt().coerceAtLeast(1)) else it } ?: return null
    val out = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
    val c = Canvas(out)
    val r = maxOf(w.toFloat() / src.width, h.toFloat() / src.height)
    val x = (w - src.width * r) / 2
    val y = (h - src.height * r) / 2
    c.drawBitmap(src, null, RectF(x, y, x + src.width * r, y + src.height * r), Paint(Paint.FILTER_BITMAP_FLAG or Paint.DITHER_FLAG))
    val m = (l.mask.coerceIn(0.0, 1.0) * 255).toInt()
    c.drawColor(if (l.light) m shl 24 else (m shl 24) or 0xFFFFFF)
    cache.put(k, out)
    return out
  }
  /** 連做三次方框模糊，看起來就是高斯模糊 */
  private fun blur(b: Bitmap, r: Int): Bitmap {
    val w = b.width
    val h = b.height
    var a = IntArray(w * h)
    var o = IntArray(w * h)
    b.getPixels(a, 0, w, 0, 0, w, h)
    val n = 2 * r + 1
    // 每一趟順便轉置，直的橫的用同一段
    fun pass(w: Int, h: Int) {
      for (y in 0 until h) {
        var cr = 0; var cg = 0; var cb = 0
        fun add(x: Int, s: Int) { val p = a[y * w + x.coerceIn(0, w - 1)]; cr += s * (p shr 16 and 255); cg += s * (p shr 8 and 255); cb += s * (p and 255) }
        for (i in -r..r) add(i, 1)
        for (x in 0 until w) { o[x * h + y] = -0x1000000 or (cr / n shl 16) or (cg / n shl 8) or (cb / n); add(x + r + 1, 1); add(x - r, -1) }
      }
      val t = a; a = o; o = t
    }
    repeat(3) { pass(w, h); pass(h, w) }
    return Bitmap.createBitmap(a, w, h, Bitmap.Config.ARGB_8888)
  }
  /** 整張圖的平均色，給選單、載入中這些地方當底色 */
  fun average(l: Look): Color {
    val b = image(l, 12, 24) ?: return if (l.light) Color(0xFF15171A) else Color(0xFFF2EBDD)
    val p = IntArray(12 * 24).also { b.getPixels(it, 0, 12, 0, 0, 12, 24) }
    fun avg(s: Int) = p.sumOf { it shr s and 255 } / p.size
    return Color(-0x1000000 or (avg(16) shl 16) or (avg(8) shl 8) or avg(0))
  }
  /** 滑桿拖著的時候不要一直讀檔 */
  fun Canvas.backdrop(l: Look?, w: Int, h: Int) { if (l != null) image(l, w, h)?.let { drawBitmap(it, null, Rect(0, 0, w, h), null) } }
}

/** 選圖片、調遮罩和模糊，有預覽 */
@Composable
fun BackdropEditor(night: Boolean) {
  AppState.tick
  var look by remember(night) { mutableStateOf(Backdrop.look(night)) }
  val scope = rememberCoroutineScope()
  fun store() { look?.let { Backdrop.save(it, night) } }
  Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
    look?.let { l ->
      BoxWithConstraints(Modifier.fillMaxWidth().height(170.dp).clip(RoundedCornerShape(16.dp))) {
        val (w, h) = with(LocalDensity.current) { maxWidth.roundToPx() to maxHeight.roundToPx() }
        val b = remember(l, w, h) { Backdrop.image(l, w, h)?.asImageBitmap() }
        if (b != null) Image(b, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
        T("　　天色漸暗，街燈一盞一盞亮起來。他翻開書，紙頁發出細微的聲響。", 17f, color = Backdrop.ink(l), modifier = Modifier.padding(16.dp), lineHeight = 1.7f)
      }
      @Composable fun Slide(t: String, v: Double, r: ClosedFloatingPointRange<Double>, s: String, f: (Double) -> Unit) = Row(Modifier, Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
        T(t, 14f, modifier = Modifier.width(40.dp))
        YDSlider(v, r, Modifier.weight(1f), end = ::store, set = f)
        T(s, 13f, color = cs.soft, modifier = Modifier.width(40.dp), align = androidx.compose.ui.text.style.TextAlign.End)
      }
      Slide("遮罩", l.mask, 0.0..0.9, "${(l.mask * 100).roundToInt()}%") { look = l.copy(mask = (it * 50).roundToInt() / 50.0) }
      Slide("模糊", l.blur, 0.0..20.0, "${l.blur.roundToInt()}") { look = l.copy(blur = it.roundToInt().toDouble()) }
      Row(Modifier, Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
        T("文字", 14f, modifier = Modifier.width(40.dp))
        Segmented(listOf(false to "深色", true to "淺色"), l.light, Modifier.weight(1f)) { look = l.copy(light = it); store() }
      }
    }
    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
      YDButton(if (look == null) "選擇圖片" else "換一張", ButtonKind.NEUTRAL, Modifier.weight(1f), icon = "photo_library_outlined") {
        Files.pick(listOf("image/*")) { l ->
          val u = l.firstOrNull() ?: return@pick
          scope.launch {
            try {
              val n = withContext(Dispatchers.IO) { Backdrop.store(AppState.bytes(u)) }
              Backdrop.use(n, night)
              look = Backdrop.look(night)
              ReaderTheme.pick(ReaderTheme.image(night), night)
            } catch (e: Exception) { Toast.show(e.say) }
          }
        }
      }
      if (look != null) YDButton("移除", ButtonKind.OUTLINE) { ReaderTheme.pick(if (night) ReaderTheme.night[0] else ReaderTheme.day[0], night); Backdrop.remove(night); look = null }
    }
  }
}
