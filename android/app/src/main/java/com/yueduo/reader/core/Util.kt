package com.yueduo.reader.core

import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener
import java.io.File
import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.charset.Charset
import java.nio.charset.CodingErrorAction
import java.security.MessageDigest
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/** 要給使用者看的錯誤 */
class AppError(message: String) : Exception(message)

val String.md5: String
  get() = MessageDigest.getInstance("MD5").digest(toByteArray()).joinToString("") { "%02x".format(it) }

/** 出錯時顯示給人看的一句話 */
val Throwable.say: String get() = if (this is AppError) message!! else message ?: javaClass.simpleName

object Rx {
  private val cache = HashMap<String, Regex?>()
  /** 使用者寫的規則可能不合法：不合法回傳 null */
  fun make(p: String, vararg o: RegexOption): Regex? = synchronized(cache) {
    cache.getOrPut(p + o.joinToString()) { runCatching { Regex(p, o.toSet()) }.getOrNull() }
  }
}

// MARK: JSON

fun jsonMap(o: JSONObject): Map<String, Any?> = o.keys().asSequence().associateWith { plain(o.opt(it)) }
private fun plain(v: Any?): Any? = when (v) {
  is JSONObject -> jsonMap(v)
  is JSONArray -> List(v.length()) { plain(v.opt(it)) }
  JSONObject.NULL -> null
  else -> v
}
fun toJson(v: Any?): Any = when (v) {
  null -> JSONObject.NULL
  is Map<*, *> -> JSONObject().also { o -> v.forEach { (k, x) -> o.put(k.toString(), toJson(x)) } }
  is Iterable<*> -> JSONArray().also { a -> v.forEach { a.put(toJson(it)) } }
  else -> v
}
object Json {
  fun parse(s: String): Any? = runCatching { plain(JSONTokener(s).nextValue()) }.getOrNull()
  /** 數字不留多餘的 .0 */
  fun text(v: Any?): String = when (v) {
    null -> ""
    is String -> v
    is Double -> if (v == Math.rint(v) && Math.abs(v) < 1e15) v.toLong().toString() else v.toString()
    is Map<*, *>, is List<*> -> toJson(v).toString()
    else -> v.toString()
  }
}
@Suppress("UNCHECKED_CAST")
fun Any?.asMap(): Map<String, Any?> = this as? Map<String, Any?> ?: emptyMap()
fun Any?.asList(): List<Any?> = this as? List<Any?> ?: emptyList()

// MARK: 檔案

object Paths {
  lateinit var root: File
  fun dir(name: String) = File(root, name).also { it.mkdirs() }
}

/** App 內附的資料檔；測試時改成讀專案裡的檔案 */
object Res { var open: (String) -> InputStream = { throw AppError("沒有設定資料檔來源") } }

/** 先寫暫存檔再改名，寫到一半被中斷也不會壞掉原檔 */
fun File.writeSafely(f: (File) -> Unit) {
  parentFile?.mkdirs()
  val t = File(path + ".tmp")
  try {
    f(t)
    if (!t.renameTo(this)) {
      delete()
      if (!t.renameTo(this)) throw AppError("寫不進檔案：$name")
    }
  } finally { t.delete() }
}
fun File.writeSafely(s: String) = writeSafely { it.writeText(s) }

/** 延後合併寫檔，不在呼叫端的執行緒上做 */
class JsonFile(private val name: String) {
  companion object {
    private val queue = Executors.newSingleThreadScheduledExecutor { Thread(it, "save").apply { isDaemon = true } }
    private val all = mutableListOf<JsonFile>()
    /** 切到背景時系統隨時會收掉程式：還沒寫的馬上寫完 */
    fun flushAll() = synchronized(all) { all.toList() }.forEach { it.flush() }
  }
  init { synchronized(all) { all += this } }
  private val pending = AtomicBoolean(false)
  private var snapshot: (() -> Any?)? = null

  fun load(): Any? = runCatching { Json.parse(File(Paths.root, name).readText()) }.getOrNull()
  fun save(s: () -> Any?) {
    snapshot = s
    if (!pending.compareAndSet(false, true)) return
    queue.schedule({ flush() }, 300, TimeUnit.MILLISECONDS)
  }
  @Synchronized fun flush() {
    if (!pending.compareAndSet(true, false)) return
    val s = snapshot ?: return
    runCatching { File(Paths.root, name).writeSafely(toJson(s()).toString()) }.onFailure { Log.add("寫入 $name 失敗：${it.say}") }
  }
}

// MARK: 編碼

object Charsets2 {
  val gb18030: Charset = Charset.forName("GB18030")
  private fun strict(b: ByteArray, off: Int, c: Charset): String? =
    runCatching { c.newDecoder().onMalformedInput(CodingErrorAction.REPORT).onUnmappableCharacter(CodingErrorAction.REPORT).decode(ByteBuffer.wrap(b, off, b.size - off)).toString() }.getOrNull()

  /** [name] 是檔案自己聲明的編碼；沒有就先試 UTF-8 再當 GBK */
  fun decode(b: ByteArray, name: String? = null): String {
    fun at(i: Int) = if (i < b.size) b[i].toInt() and 255 else -1
    if (at(0) == 0xEF && at(1) == 0xBB && at(2) == 0xBF) return String(b, 3, b.size - 3)
    if (at(0) == 0xFF && at(1) == 0xFE) return String(b, 2, b.size - 2, Charsets.UTF_16LE)
    if (at(0) == 0xFE && at(1) == 0xFF) return String(b, 2, b.size - 2, Charsets.UTF_16BE)
    if (name != null && !name.equals("utf-8", true)) runCatching { Charset.forName(if (name.lowercase().startsWith("gb")) "GB18030" else name) }.getOrNull()?.let { c -> strict(b, 0, c)?.let { return it } }
    return strict(b, 0, Charsets.UTF_8) ?: String(b, gb18030)
  }
}

// MARK: 日誌

object Log {
  private val lines = ArrayDeque<String>()
  private val time = SimpleDateFormat("MM-dd HH:mm:ss", Locale.US)
  @Synchronized fun add(s: String) {
    lines += time.format(Date()) + " " + s
    while (lines.size > 400) lines.removeFirst()
  }
  val all: List<String> @Synchronized get() = lines.toList()
}

/** 各種耗時：最近一次、平均、最慢 */
object Perf {
  data class Item(val name: String, val count: Int, val last: Double, val total: Double, val worst: Double) { val average get() = total / count }
  private val map = LinkedHashMap<String, Item>()
  @Synchronized fun add(n: String, ms: Double) {
    val o = map[n]
    map[n] = Item(n, (o?.count ?: 0) + 1, ms, (o?.total ?: 0.0) + ms, maxOf(o?.worst ?: 0.0, ms))
  }
  fun since(n: String, t0: Long) = add(n, (System.nanoTime() - t0) / 1e6)
  val all: List<Item> @Synchronized get() = map.values.toList()
}
