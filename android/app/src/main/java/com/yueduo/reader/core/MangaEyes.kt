package com.yueduo.reader.core

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import java.io.File
import java.nio.FloatBuffer
import java.nio.LongBuffer
import kotlin.math.ceil
import kotlin.math.roundToInt

/** 要另外下載的辨識模型；下載完核對內容才算數 */
class MangaPack(val id: String, val name: String, val mb: Int, val files: List<Part>) {
  class Part(val name: String, val url: String, val bytes: Long, val sha: String)
  val dir get() = Paths.dir("models/$id")
  fun file(n: String) = File(dir, n)
  val ready get() = files.all { file(it.name).length() == it.bytes }
  fun delete() { MangaEyes.unload(); dir.deleteRecursively() }

  /** 已經抓好的檔案不重抓 */
  suspend fun download(tell: (Long, Long) -> Unit) = withContext(Dispatchers.IO) {
    val all = files.sumOf { it.bytes }
    var done = 0L
    dir.mkdirs()
    for (f in files) {
      if (file(f.name).length() == f.bytes) { done += f.bytes; continue }
      val t = File(dir, f.name + ".part")
      try {
        val r = okhttp3.Request.Builder().url(f.url).header("User-Agent", "YueDuo").build()
        Http.follow.newCall(r).execute().use { a ->
          if (!a.isSuccessful) throw AppError("下載失敗（HTTP ${a.code}）")
          val sum = java.security.MessageDigest.getInstance("SHA-256")
          a.body!!.byteStream().use { i -> t.outputStream().use { o ->
            val b = ByteArray(64 shl 10)
            var got = 0L
            while (true) { coroutineContext.ensureActive(); val n = i.read(b); if (n < 0) break; o.write(b, 0, n); sum.update(b, 0, n); got += n; tell(done + got, all) }
          } }
          if (sum.digest().joinToString("") { "%02x".format(it) } != f.sha) throw AppError("下載的檔案不完整，請再試一次")
        }
        if (!t.renameTo(file(f.name))) throw AppError("存不進去，看看空間夠不夠")
      } finally { t.delete() }
      done += f.bytes
    }
  }

  companion object {
    private const val MANGA = "https://huggingface.co/Kellenok/PP-OCRv6_manga/resolve/main"
    private const val KOREAN = "https://huggingface.co/monkt/paddleocr-onnx/resolve/main/languages/korean"
    val base = MangaPack("manga", "日文・中文・英文", 34, listOf(
      Part("bubbles.onnx", "https://huggingface.co/ogkalu/comic-text-and-bubble-detector/resolve/main/detector-v4-s_int8.onnx", 11120765, "5fe9e4f576e49d4e7e8b0e029d6d3cdc252abd4694113e1cae120e62c931ea79"),
      Part("det.onnx", "$MANGA/det/manga_det.onnx", 1816958, "97c434ae8deaad83513fb132b605d5085a3af8ffac2cb15e2aa096815c206172"),
      Part("rec.onnx", "$MANGA/rec/manga_rec.onnx", 21334702, "5288bd221a9a047c6b7d1ff56bb98de8c875fb613df98ebe8754946448bda540"),
      Part("dict.txt", "$MANGA/ppocrv6_dict.txt", 76327, "4f0f8971ecb95e3a4d278985d6eaac154413e81fda0b4c941db17389580e9e9b")))
    val korean = MangaPack("korean", "韓文", 13, listOf(
      Part("rec.onnx", "$KOREAN/rec.onnx", 13401252, "322f140154c820fcb83c3d24cfe42c9ec70dd1a1834163306a7338136e4f1eaa"),
      Part("dict.txt", "$KOREAN/dict.txt", 47451, "a88071c68c01707489baa79ebe0405b7beb5cca229f4fc94cc3ef992328802d7")))
  }
}

/** 找氣泡（RT-DETR）與認字（PP-OCRv6 漫畫版）；一次只跑一頁 */
object MangaEyes {
  private class Reader(val net: OrtSession, val dict: List<String>)
  private var bubbles: OrtSession? = null
  private var det: OrtSession? = null
  private val readers = HashMap<String, Reader>()
  private val env by lazy { OrtEnvironment.getEnvironment() }

  @Synchronized fun unload() { bubbles?.close(); det?.close(); readers.values.forEach { it.net.close() }; bubbles = null; det = null; readers.clear() }
  private fun load(f: File): OrtSession = OrtSession.SessionOptions().use { o -> o.setIntraOpNumThreads((Runtime.getRuntime().availableProcessors() - 1).coerceIn(1, 4)); env.createSession(f.path, o) }
  private fun reader(p: MangaPack) = readers.getOrPut(p.id) { Reader(load(p.file("rec.onnx")), p.file("dict.txt").readText().replace("\r", "").split('\n').dropLastWhile { it.isEmpty() }) }

  /** 從整頁切一塊、縮放成 [tw]×[th]，順便轉成模型要的格式；[turn] 是逆時針轉九十度（直排轉橫排） */
  private fun sample(p: MangaPixels, x0: Double, y0: Double, x1: Double, y1: Double, tw: Int, th: Int, turn: Boolean, mean: FloatArray, std: FloatArray): FloatBuffer {
    val n = tw * th
    val out = FloatArray(n * 3)
    val sw = if (turn) y1 - y0 else x1 - x0
    val sh = if (turn) x1 - x0 else y1 - y0
    val kx = sw / tw
    val ky = sh / th
    // 縮小時取平均，放大時內插
    val mx = ceil(kx).toInt().coerceIn(1, 8)
    val my = ceil(ky).toInt().coerceIn(1, 8)
    for (ty in 0 until th) for (tx in 0 until tw) {
      var r = 0.0; var g = 0.0; var b = 0.0
      for (j in 0 until my) for (i in 0 until mx) {
        val u = (tx + (i + 0.5) / mx) * kx
        val v = (ty + (j + 0.5) / my) * ky
        val fx = ((if (turn) x1 - v else x0 + u) - 0.5).coerceIn(0.0, p.width - 1.0)
        val fy = ((if (turn) y0 + u else y0 + v) - 0.5).coerceIn(0.0, p.height - 1.0)
        val ix = fx.toInt(); val iy = fy.toInt()
        val ax = fx - ix; val ay = fy - iy
        val jx = minOf(ix + 1, p.width - 1); val jy = minOf(iy + 1, p.height - 1)
        val a = p.data[iy * p.width + ix]; val c = p.data[iy * p.width + jx]; val d = p.data[jy * p.width + ix]; val e = p.data[jy * p.width + jx]
        val w0 = (1 - ax) * (1 - ay); val w1 = ax * (1 - ay); val w2 = (1 - ax) * ay; val w3 = ax * ay
        r += (a shr 16 and 255) * w0 + (c shr 16 and 255) * w1 + (d shr 16 and 255) * w2 + (e shr 16 and 255) * w3
        g += (a shr 8 and 255) * w0 + (c shr 8 and 255) * w1 + (d shr 8 and 255) * w2 + (e shr 8 and 255) * w3
        b += (a and 255) * w0 + (c and 255) * w1 + (d and 255) * w2 + (e and 255) * w3
      }
      val k = mx * my * 255.0
      val o = ty * tw + tx
      out[o] = ((r / k).toFloat() - mean[0]) / std[0]
      out[n + o] = ((g / k).toFloat() - mean[1]) / std[1]
      out[2 * n + o] = ((b / k).toFloat() - mean[2]) / std[2]
    }
    return FloatBuffer.wrap(out)
  }
  private val zero = floatArrayOf(0f, 0f, 0f)
  private val one = floatArrayOf(1f, 1f, 1f)
  private val half = floatArrayOf(0.5f, 0.5f, 0.5f)
  private val mean = floatArrayOf(0.485f, 0.456f, 0.406f)
  private val std = floatArrayOf(0.229f, 0.224f, 0.225f)

  // MARK: 找氣泡

  @Synchronized fun finds(p: MangaPixels): List<MangaFind> {
    if (bubbles == null) bubbles = load(MangaPack.base.file("bubbles.onnx"))
    if (p.height <= p.width * 11 / 5) return look(p, 0, p.height)
    // 條漫太長會縮到看不清，切成幾段；切在邊上的留給完整的那一段
    val part = p.width * 8 / 5
    val out = ArrayList<MangaFind>()
    var y = 0
    while (true) {
      val h = minOf(part, p.height - y)
      out += look(p, y, h).filter { f -> val a = f.box.y * p.height - y; val b = f.box.bottom * p.height - y; !(y > 0 && a < 4) && !(y + h < p.height && b > h - 4) }
      if (y + h >= p.height) return out
      y += part * 3 / 4
    }
  }
  private fun look(p: MangaPixels, top: Int, h: Int): List<MangaFind> {
    val n = 640
    val w = p.width
    val t = OnnxTensor.createTensor(env, sample(p, 0.0, top.toDouble(), w.toDouble(), (top + h).toDouble(), n, n, false, zero, one), longArrayOf(1, 3, n.toLong(), n.toLong()))
    val s = OnnxTensor.createTensor(env, LongBuffer.wrap(longArrayOf(w.toLong(), h.toLong())), longArrayOf(1, 2))
    try {
      bubbles!!.run(mapOf("images" to t, "orig_target_sizes" to s)).use { r ->
        val kinds = (r.get("labels").get() as OnnxTensor).longBuffer
        val b = (r.get("boxes").get() as OnnxTensor).floatBuffer
        val score = (r.get("scores").get() as OnnxTensor).floatBuffer
        return (0 until score.remaining()).mapNotNull { i ->
          val k = MangaFind.Kind.entries.getOrNull(kinds.get(i).toInt()) ?: return@mapNotNull null
          if (score.get(i) < if (k == MangaFind.Kind.BUBBLE) 0.35f else 0.33f) return@mapNotNull null
          val x0 = b.get(i * 4).toDouble().coerceIn(0.0, w.toDouble()); val y0 = b.get(i * 4 + 1).toDouble().coerceIn(0.0, h.toDouble())
          val x1 = b.get(i * 4 + 2).toDouble().coerceIn(0.0, w.toDouble()); val y1 = b.get(i * 4 + 3).toDouble().coerceIn(0.0, h.toDouble())
          if (x1 - x0 < 10 || y1 - y0 < 10) null else MangaFind(k, MangaBox("", x0 / w, (top + y0) / p.height, (x1 - x0) / w, (y1 - y0) / p.height), score.get(i).toDouble())
        }
      }
    } finally { t.close(); s.close() }
  }

  // MARK: 認字

  /** 一行字的範圍，單位是點 */
  private class Line(val x0: Double, val y0: Double, val x1: Double, val y1: Double) { val w get() = x1 - x0; val h get() = y1 - y0; val up get() = h > w * 1.4 }
  /** 這一塊裡有哪幾行 */
  private fun lines(p: MangaPixels, x0: Double, y0: Double, x1: Double, y1: Double, limit: Int): List<Line> {
    if (det == null) det = load(MangaPack.base.file("det.onnx"))
    val cw = x1 - x0
    val ch = y1 - y0
    val most = maxOf(cw, ch)
    val k = (if (most > limit) limit.toDouble() else if (most < 192) 256.0 else most) / most
    val w = (ceil(cw * k / 32) * 32).toInt().coerceIn(32, limit)
    val h = (ceil(ch * k / 32) * 32).toInt().coerceIn(32, limit)
    val m = OnnxTensor.createTensor(env, sample(p, x0, y0, x1, y1, w, h, false, mean, std), longArrayOf(1, 3, h.toLong(), w.toLong())).use { t -> det!!.run(mapOf(det!!.inputNames.first() to t)).use { r -> (r.get(0) as OnnxTensor).floatBuffer.let { b -> FloatArray(b.remaining()).also(b::get) } } }
    val seen = BooleanArray(w * h)
    val stack = IntArray(w * h)
    val out = ArrayList<Line>()
    for (s in 0 until w * h) {
      if (seen[s] || m[s] < 0.3f) continue
      var size = 1
      stack[0] = s
      seen[s] = true
      var a = w; var b = 0; var c = h; var d = 0; var n = 0; var sum = 0f
      while (size > 0) {
        val i = stack[--size]
        val x = i % w; val y = i / w
        n++; sum += m[i]
        a = minOf(a, x); b = maxOf(b, x); c = minOf(c, y); d = maxOf(d, y)
        fun go(j: Int) { if (!seen[j] && m[j] >= 0.3f) { seen[j] = true; stack[size++] = j } }
        if (x > 0) go(i - 1)
        if (x + 1 < w) go(i + 1)
        if (y > 0) go(i - w)
        if (y + 1 < h) go(i + w)
      }
      val bw = b - a + 1
      val bh = d - c + 1
      if (n < 10 || sum / n < 0.45f || minOf(bw, bh) < 3) continue
      // 模型畫的範圍會縮一圈；順著字的方向多留一點，頭尾的「一」「…」才不會切掉
      val g = minOf(bw, bh).toDouble()
      val up = bh > bw * 1.4
      val dx = maxOf(4.0, g * if (up) 0.42 else 1.0)
      val dy = maxOf(4.0, g * if (up) 1.0 else 0.42)
      val sx = cw / w
      val sy = ch / h
      out += Line(maxOf(x0 + (a - dx) * sx, x0), maxOf(y0 + (c - dy) * sy, y0), minOf(x0 + (b + 1 + dx) * sx, x1), minOf(y0 + (d + 1 + dy) * sy, y1))
    }
    return out
  }
  private fun read(p: MangaPixels, l: Line, r: Reader): Pair<String, Double> {
    val long = if (l.up) l.h else l.w
    val thick = if (l.up) l.w else l.h
    val w = (48 * long / maxOf(thick, 1.0)).roundToInt().coerceIn(32, 1600)
    return OnnxTensor.createTensor(env, sample(p, l.x0, l.y0, l.x1, l.y1, w, 48, l.up, half, half), longArrayOf(1, 3, 48, w.toLong())).use { t ->
      r.net.run(mapOf(r.net.inputNames.first() to t)).use { o ->
        val v = o.get(0) as OnnxTensor
        val (_, steps, size) = v.info.shape.map { it.toInt() }
        val b = v.floatBuffer
        val row = FloatArray(size)
        val s = StringBuilder()
        var sum = 0.0
        var n = 0
        var last = 0
        for (i in 0 until steps) {
          b.position(i * size)
          b.get(row)
          var k = 0
          for (c in 1 until size) if (row[c] > row[k]) k = c
          if (k != 0 && k != last) { s.append(r.dict.getOrElse(k - 1) { if (k - 1 == r.dict.size) " " else "" }); sum += row[k]; n++ }
          last = k
        }
        s.toString().trim() to if (n > 0) sum / n else 0.0
      }
    }
  }
  /** 一塊裡的字接成一段；[sure] 是最低的把握 */
  private fun text(p: MangaPixels, b: MangaBox, source: String, sure: Double): MangaBox? {
    val m = 8.0
    val x0 = maxOf(b.x * p.width - m, 0.0); val y0 = maxOf(b.y * p.height - m, 0.0); val x1 = minOf(b.right * p.width + m, p.width.toDouble()); val y1 = minOf(b.bottom * p.height + m, p.height.toDouble())
    val l = lines(p, x0, y0, x1, y1, 640).ifEmpty { listOf(Line(x0, y0, x1, y1)) }
    fun pass(r: Reader): Pair<List<Pair<Line, String>>, Double> {
      val o = l.map { it to read(p, it, r) }.filter { (_, t) -> t.first.isNotEmpty() && t.second >= 0.35 }
      return o.map { it.first to it.second.first } to if (o.isEmpty()) 0.0 else o.sumOf { it.second.second } / o.size
    }
    val ko = MangaPack.korean.ready
    var got = if (source == "ko" && ko) pass(reader(MangaPack.korean)) else pass(reader(MangaPack.base))
    // 沒指定語言、讀得不夠有把握：可能是韓文，兩個都讀，用比較準的
    if (source == "auto" && ko && got.second < 0.93) pass(reader(MangaPack.korean)).let { if (it.second > got.second && it.first.any { (_, t) -> t.has("[\\uac00-\\ud7af]") }) got = it }
    if (got.second < sure) return null
    // 注音假名又細又小，不要混進句子裡
    val up = got.first.count { it.first.up } * 2 > got.first.size
    fun thick(x: Line) = if (up) x.w else x.h
    val big = got.first.maxOfOrNull { thick(it.first) } ?: return null
    val rows = got.first.filter { (x, t) -> thick(x) >= big * 0.55 || !t.has("^[\\u3040-\\u30ff]+$") }
    return MangaGroup.join(rows.map { (x, t) -> MangaBox(t, x.x0 / p.width, x.y0 / p.height, x.w / p.width, x.h / p.height, x.up && MangaGroup.isCJK(t)) }, source)?.let { it.copy(text = tidy(it.text)) }
  }
  /** 一串點常被切成好幾塊 */
  private fun tidy(s: String) = s.replace(Regex("[.．…⋯](?:\\s*[.．…⋯])+"), "…")

  /** 整頁的字，照閱讀順序 */
  @Synchronized fun items(p: MangaPixels, finds: List<MangaFind>, source: String): List<MangaGroup.Item> {
    val l = MangaGroup.clean(finds)
    val spots = l.filter { it.kind != MangaFind.Kind.BUBBLE }
    val out = ArrayList<MangaGroup.Item>()
    for (f in spots) {
      val o = MangaGroup.bubble(f.box.cx, f.box.cy, l)
      val free = o == null && f.kind == MangaFind.Kind.FREE
      // 氣泡外的多半是音效，讀得準才翻
      text(p, f.box, source, if (free) 0.7 else 0.4)?.let { out += MangaGroup.Item(it, o, free) }
    }
    // 只找到氣泡、沒標出字的
    for (b in l) if (b.kind == MangaFind.Kind.BUBBLE && spots.none { b.box.holds(it.box.cx, it.box.cy) } && l.none { it !== b && it.kind == MangaFind.Kind.BUBBLE && b.box.holds(it.box.cx, it.box.cy) && it.box.area < b.box.area }) text(p, b.box.grow(-b.box.w * 0.06, -b.box.h * 0.06), source, 0.7)?.let { out += MangaGroup.Item(it, b.box) }
    if (finds.isEmpty() && p.height <= p.width * 11 / 5) {
      val r = reader(if (source == "ko" && MangaPack.korean.ready) MangaPack.korean else MangaPack.base)
      val rows = lines(p, 0.0, 0.0, p.width.toDouble(), p.height.toDouble(), 1280).mapNotNull { x -> read(p, x, r).let { (t, c) -> if (t.length < 2 || c < 0.8) null else MangaBox(t, x.x0 / p.width, x.y0 / p.height, x.w / p.width, x.h / p.height, x.up && MangaGroup.isCJK(t)) } }
      out += MangaGroup.merge(rows, source, p.height.toDouble() / p.width).map { MangaGroup.Item(it) }
    }
    return MangaGroup.sort(out.filter { it.box.text.has("[\\p{L}\\p{N}]") }, source)
  }
}
