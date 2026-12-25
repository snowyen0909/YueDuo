package com.yueduo.reader.ui

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageDecoder
import android.graphics.Matrix
import android.media.ExifInterface
import android.os.Build
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.yueduo.reader.AppState
import com.yueduo.reader.core.*
import kotlinx.coroutines.*
import java.io.ByteArrayInputStream
import java.io.File
import java.nio.ByteBuffer

/** 開屏圖片：內建兩張，加上自己放的。選了好幾張就輪流隨機出現 */
object Splash {
  private val builtin = listOf("splash1", "splash2")
  private val folder get() = Paths.dir("splash")
  val all: List<String> get() = builtin + (folder.list()?.filter { it.endsWith(".jpg") }?.sorted() ?: emptyList())
  /** 記沒選的，新加的圖片就自動算選中 */
  val off get() = Prefs.strings("splashOff").toSet()
  fun custom(id: String) = id !in builtin
  fun toggle(id: String) = Prefs.set("splashOff", off.let { if (id in it) it - id else it + id }.sorted())
  fun remove(id: String) { File(folder, id).delete(); Prefs.set("splashOff", (off - id).sorted()) }
  fun bytes(id: String): ByteArray = if (custom(id)) File(folder, id).readBytes() else Res.open("$id.jpg").use { it.readBytes() }
  /** 縮到夠用的大小再存，順便去掉拍攝地點之類的資訊 */
  fun add(d: ByteArray) { val b = decode(d, 2600) ?: throw AppError("不是可用的圖片"); File(folder, "${System.currentTimeMillis()}_${(0..9999).random()}.jpg").writeSafely { f -> f.outputStream().use { b.compress(Bitmap.CompressFormat.JPEG, 88, it) } } }
  /** 依照片的方向轉正 */
  private fun decode(d: ByteArray, max: Int): Bitmap? = runCatching {
    if (Build.VERSION.SDK_INT >= 28) return@runCatching ImageDecoder.decodeBitmap(ImageDecoder.createSource(ByteBuffer.wrap(d))) { x, i, _ -> x.allocator = ImageDecoder.ALLOCATOR_SOFTWARE; val k = max.toDouble() / maxOf(i.size.width, i.size.height); if (k < 1) x.setTargetSize(maxOf((i.size.width * k).toInt(), 1), maxOf((i.size.height * k).toInt(), 1)) }
    val b = Covers.decode(d, max) ?: return null
    val r = when (ExifInterface(ByteArrayInputStream(d)).getAttributeInt(ExifInterface.TAG_ORIENTATION, 1)) { 3 -> 180f; 6 -> 90f; 8 -> 270f; else -> return b }
    Bitmap.createBitmap(b, 0, 0, b.width, b.height, Matrix().apply { postRotate(r) }, true)
  }.getOrNull()

  /** 正在顯示的那張 */
  var showing by mutableStateOf<String?>(null)
  /** 開 App 時決定要顯示哪張；盡量不跟上次同一張 */
  fun start() {
    if (!Prefs.bool("splashOn")) return
    val o = off
    val l = all.filter { it !in o }
    val last = Prefs.string("splashLast")
    val x = l.filter { it != last }.randomOrNull() ?: l.firstOrNull() ?: return
    if (x != last) Prefs.set("splashLast", x)
    showing = x
  }
}

/** 蓋在最上面，時間到淡出，點一下可跳過 */
@Composable
fun SplashLayer() {
  val id = Splash.showing ?: return
  val a = remember(id) { Animatable(1f) }
  var img by remember(id) { mutableStateOf<Bitmap?>(null) }
  var skip by remember(id) { mutableStateOf(false) }
  LaunchedEffect(id) {
    img = withContext(Dispatchers.IO) { runCatching { Covers.decode(Splash.bytes(id), 2600) }.getOrNull() }
    if (img == null) skip = true
  }
  LaunchedEffect(img, skip) { if (img == null && !skip) return@LaunchedEffect; if (!skip) delay((Prefs.num("splashSec").coerceIn(0.5, 5.0) * 1000).toLong()); a.animateTo(0f, tween(350)); Splash.showing = null }
  BoxWithConstraints(Modifier.fillMaxSize().graphicsLayer { alpha = a.value }.background(cs.bg).tap { skip = true }.semantics { contentDescription = tr("開屏圖片") }) {
    val b = img ?: return@BoxWithConstraints
    val tiny = remember(b) { Bitmap.createScaledBitmap(b, 12, 24, true).asImageBitmap() }
    val r = (maxWidth / maxHeight) / (b.width.toFloat() / b.height)
    // 比例差太多（平板、橫放）時完整顯示，兩側用模糊的同一張圖補滿
    Image(tiny, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop, filterQuality = FilterQuality.High)
    Image(b.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = if (r > 1.35f || r < 0.6f) ContentScale.Fit else ContentScale.Crop)
  }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun SplashSettings() {
  AppState.tick
  var all by remember { mutableStateOf(Splash.all) }
  val scope = rememberCoroutineScope()
  val off = Splash.off
  fun add() = Files.pick(listOf("image/*"), true) { l ->
    scope.launch {
      val bad = withContext(Dispatchers.IO) { l.count { u -> runCatching { Splash.add(AppState.bytes(u)) }.isFailure } }
      all = Splash.all
      if (bad > 0) Toast.show("$bad 張不是可用的圖片")
    }
  }
  Page("開屏圖片") {
    ListPage {
      GroupCard({ PrefSwitch("顯示開屏圖片", null, "photo_library_outlined", "splashOn") }, {
        var v by remember { mutableStateOf(Prefs.num("splashSec")) }
        Row(Modifier.padding(18.dp, 8.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) { T("停留", 16f); YDSlider(v, 0.5..5.0, Modifier.weight(1f), 0.5, { Prefs.set("splashSec", v) }) { v = it }; T("%.1f 秒".format(v), 13f, color = cs.soft, modifier = Modifier.width(48.dp)) }
      }, modifier = Modifier.padding(top = 8.dp))
      SectionTitle("圖片")
      BoxWithConstraints(Modifier.padding(horizontal = 16.dp)) {
        val n = maxOf(((maxWidth + 12.dp) / 112.dp).toInt(), 3)
        val w = (maxWidth - 12.dp * (n - 1)) / n
        val size = Modifier.size(w, w * 16 / 9)
        val shape = RoundedCornerShape(16.dp)
        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
          for (row in (all + null).chunked(n)) Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            for (id in row) if (id == null) Column(size.clip(shape).border(1.dp, cs.line, shape).tap { add() }, Arrangement.spacedBy(6.dp, Alignment.CenterVertically), Alignment.CenterHorizontally) { Icon("add", color = cs.soft); T("加入圖片", 13f, color = cs.soft) }
            else key(id) {
              val on = id !in off
              var img by remember { mutableStateOf<Bitmap?>(null) }
              LaunchedEffect(Unit) { img = withContext(Dispatchers.IO) { runCatching { Covers.decode(Splash.bytes(id), 480) }.getOrNull() } }
              Box(size.clip(shape).background(cs.deep).border(if (on) 2.5.dp else 1.dp, if (on) cs.accent else cs.line, shape).combinedClickable(onLongClickLabel = tr("更多"), onLongClick = {
                Sheet.pick(listOf(null to "預覽") + if (Splash.custom(id)) listOf(null to "刪除") else emptyList()) { if (it == 0) Splash.showing = id else { Splash.remove(id); all = Splash.all } }
              }) { Splash.toggle(id) }) {
                img?.let { Image(it.asImageBitmap(), tr("開屏圖片"), Modifier.fillMaxSize().alpha(if (on) 1f else 0.5f), contentScale = ContentScale.Crop) }
                Box(Modifier.align(Alignment.BottomEnd).padding(8.dp).background(cs.card, CircleShape)) { Icon(if (on) "check_circle" else "radio_button_unchecked", 22f, if (on) cs.accent else cs.soft) }
              }
            }
          }
        }
      }
    }
  }
}
