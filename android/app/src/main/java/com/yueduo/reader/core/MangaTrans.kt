package com.yueduo.reader.core

import ai.onnxruntime.OrtEnvironment
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.io.File
import java.util.Base64
import java.util.concurrent.ConcurrentHashMap

/** 翻好的一句；存檔格式與 iOS 版相同 */
data class MangaRegion(
  val box: MangaBox, val text: String, val bg: Int, val fg: Int,
  /** 可以排字的範圍：氣泡，沒有氣泡就是字的範圍 */
  val zone: MangaBox = box,
  /** 氣泡裡面的輪廓（x、y 交錯）；空的是蓋圓角方塊 */
  val shape: DoubleArray = DoubleArray(0),
  /** 氣泡外的字：把字擦掉的小圖（PNG）與位置 */
  val patch: ByteArray? = null, val patchBox: MangaBox? = null,
  val hidden: Boolean = false,
) {
  fun json(): Map<String, Any?> = buildMap {
    fun flat(b: MangaBox) = listOf(b.x, b.y, b.w, b.h)
    putAll(mapOf("x" to box.x, "y" to box.y, "w" to box.w, "h" to box.h, "o" to box.text, "t" to text, "v" to box.vertical, "bg" to (bg.toLong() and 0xFFFFFFFF), "fg" to (fg.toLong() and 0xFFFFFFFF), "z" to flat(zone)))
    if (shape.isNotEmpty()) put("s", shape.map { Math.round(it * 20000) })
    if (patch != null && patchBox != null) { put("p", Base64.getEncoder().encodeToString(patch)); put("pb", flat(patchBox)) }
    if (hidden) put("hide", true)
  }
  companion object {
    fun of(m: Map<String, Any?>): MangaRegion {
      fun n(k: String) = (m[k] as? Number)?.toDouble() ?: 0.0
      fun flat(k: String) = m[k].asList().mapNotNull { (it as? Number)?.toDouble() }.takeIf { it.size == 4 }?.let { MangaBox("", it[0], it[1], it[2], it[3]) }
      val b = MangaBox(Json.text(m["o"]), n("x"), n("y"), n("w"), n("h"), m["v"] == true)
      return MangaRegion(b, Json.text(m["t"]), n("bg").toLong().toInt(), n("fg").toLong().toInt(), flat("z") ?: b, m["s"].asList().map { ((it as? Number)?.toDouble() ?: 0.0) / 20000 }.toDoubleArray(), filled(m["p"])?.let { Base64.getDecoder().decode(it) }, flat("pb"), m["hide"] == true)
    }
  }
}

/** 漫畫翻譯：找氣泡 → 認字 → 翻譯 → 蓋在原圖上。設定鍵與 iOS 版相同 */
object MangaTrans {
  val source get() = Prefs.string("mangaTransSrc").takeIf { it in listOf("ja", "ko", "en") } ?: "auto"
  val ai get() = Prefs.string("mangaTransEngine") == "llm" && AIChat.config != null
  val preload get() = Prefs.value("mangaTransPreload") != false
  val autoGlossary get() = Prefs.value("mangaAutoGlossary") != false
  val service get() = if (ai) AIChat.config!!.label else "Google 翻譯"
  /** 32 位元的手機沒有附執行環境 */
  val supported: Boolean by lazy { try { OrtEnvironment.getEnvironment(); true } catch (e: Throwable) { Log.add("漫譯：這支手機不支援，${e.say}"); false } }

  fun defaultPrompt(t: String) = """
    你是專業的漫畫在地化譯者，負責將漫畫對白翻譯為「$t」。
    請將輸入 JSON 中 `lines` 陣列裡每個元素的 `text` 翻譯為自然、流暢、符合漫畫閱讀節奏的對白。

    ### 翻譯原則
    1. **口語自然，拒絕翻譯腔**：以「真人會這樣說出口」為最高標準。優先使用簡短、有節奏感的句子，貼合漫畫對話框的閱讀體驗，不要擅自加戲或強行使用過時的網路流行語。
    2. **貼合語境與語氣**：
       - 請先通讀整頁所有 `lines`，推測場景氛圍以及角色間的關係（上下級、朋友、敵人等）再開始翻譯。
       - 注意原文省略的主詞與語尾助詞（如敬語、粗魯語氣、撒嬌、猶豫），用${t}對應的語氣詞與句型呈現。
       - 擬聲詞與狀聲詞請依情境與情緒意譯，若為單純背景音效可簡短翻譯或依習慣保留。
       - 一句話常拆在相鄰的兩格：先當成完整的一句理解，再照原本的順序分回兩格，讀起來要接得上。
    3. **OCR 容錯**：輸入文字可能包含 OCR 辨識錯誤（如形近字、漏字、多餘符號），請結合上下文還原真實語意後再翻譯，切勿照字面硬翻。

    ### 專有名詞一致性
    - **沿用詞彙表**：`glossary` 欄位提供已確定的譯法（鍵為原文，值為譯文），遇到時必須嚴格沿用。
    - **收集新名詞**：將本次新出現（`glossary` 中沒有）的人名、地名、組織名、招式或特殊設定詞，收錄至 `names` 欄位（格式為 `"原文": "譯文"`）。
      - 嚴格限制：只收錄確定是「專有名詞」的短詞，不超過 8 個字。絕對不要收錄一般名詞、形容詞、短句對白、擬聲詞、數字或符號。若無新名詞，請回傳空物件 `{}`。

    ### 輸出格式
    - 只輸出一個合法的 JSON 物件，不要包含 Markdown 標記（如 ```json）或任何解釋文字。
    - 格式：`{"lines":[{"id":0,"text":"譯文"}],"names":{"原文":"譯文"}}`
    - `lines` 中每個 `id` 必須與輸入完全一致且恰好出現一次，不可遺漏或合併。
  """.trimIndent()
  fun prompt(target: String): String {
    val n = Translate.langName(target)
    val own = Prefs.string("mangaSystemPrompt").trim()
    return if (own.isNotEmpty()) own.replace("\$target", n) else defaultPrompt(n)
  }
  suspend fun llm(l: List<String>, target: String, g: Map<String, String>, context: List<String>, temperature: Double = 0.2): Translate.Reply {
    val j = linkedMapOf<String, Any?>("lines" to l.mapIndexed { i, t -> mapOf("id" to i, "text" to t) })
    if (g.isNotEmpty()) j["glossary"] = g
    if (context.isNotEmpty()) j["context"] = context
    return Translate.parse(AIChat.send(prompt(target), listOf(AIChat.Turn(true, Json.string(j))), temperature), l.size, g) ?: throw AppError("AI 回傳的格式看不懂，再試一次或換個模型")
  }

  /** 塗色、擦字、可以排字的範圍 */
  fun region(p: MangaPixels, i: MangaGroup.Item, t: String): MangaRegion {
    val w = p.width.toDouble()
    val h = p.height.toDouble()
    val side = minOf(i.box.w * w, i.box.h * h)
    val (bg, fg) = MangaPaint.colors(p, i.box)
    if (!i.free) MangaPaint.shape(p, i.box, i.bubble)?.let { s ->
      val zone = if (s.points.isEmpty()) i.box.grow(side * 0.1 / w, side * 0.1 / h) else i.bubble?.union(i.box) ?: run {
        val x = s.points.filterIndexed { k, _ -> k % 2 == 0 }
        val y = s.points.filterIndexed { k, _ -> k % 2 == 1 }
        MangaBox("", x.min(), y.min(), x.max() - x.min(), y.max() - y.min())
      }
      return MangaRegion(i.box, t, s.bg, MangaPaint.ink(MangaPaint.light(s.bg)), zone, s.points)
    }
    val r = MangaRegion(i.box, t, bg, fg, i.box.grow(side * 0.12 / w, side * 0.12 / h))
    // 底色不是單色：不蓋方塊，只把字擦掉
    val e = MangaPaint.erase(p, i.box) ?: return r
    return r.copy(patch = png(e.data, e.width, e.height), patchBox = e.box, fg = if (e.dark) 0xFF111111.toInt() else 0xFFF7F7F7.toInt(), bg = if (e.dark) 0xFFFFFFFF.toInt() else 0xFF111111.toInt())
  }
  /** 由 App 提供（要用到系統的圖片元件） */
  var png: (IntArray, Int, Int) -> ByteArray = { _, _, _ -> ByteArray(0) }

  suspend fun translate(book: String, l: List<MangaGroup.Item>, context: List<String>, target: String, src: String): List<String> {
    val g = Translate.glossary(book)
    if (ai) {
      val r = llm(l.map { it.box.text }, target, g, context)
      if (autoGlossary && r.names.isNotEmpty()) { Translate.setGlossary(book, r.names + Translate.glossary(book)); Log.add("漫譯：自動收錄 ${r.names.size} 個專有名詞：${r.names.keys.joinToString("、")}") }
      return r.texts
    }
    // 一句一句翻的引擎看不到前後文，拆成兩格的句子先接起來再翻
    val p = MangaGroup.pairs(l)
    val got = Translate.free(p.map { if (it.size == 1) l[it[0]].box.text else MangaGroup.join(l[it[0]].box.text, l[it[1]].box.text) }, target, src)
    val out = l.map { it.box.text }.toMutableList()
    for ((k, x) in p.withIndex()) if (x.size == 1) out[x[0]] = got[k] else MangaGroup.split(got[k], out[x[0]].length, out[x[1]].length).let { (a, b) -> out[x[0]] = a; out[x[1]] = b }
    return out
  }
}

/** 翻譯結果：記憶體＋硬碟快取，同一頁同時只翻一次 */
object MangaTranslator {
  private val mem = ConcurrentHashMap<String, List<MangaRegion>>()
  private val errors = ConcurrentHashMap<String, String>()
  private val running = ConcurrentHashMap<String, Job>()
  private val recent = ConcurrentHashMap<String, List<String>>()
  private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
  private val eyes = Mutex()
  /** 有頁面翻好、開始翻或失敗；在哪個執行緒都可能叫到 */
  val listeners = java.util.concurrent.CopyOnWriteArrayList<() -> Unit>()
  private fun tell() = listeners.forEach { it() }
  @Volatile var progress: Pair<Int, Int>? = null; private set
  private var whole: Job? = null

  private val engine get() = if (MangaTrans.ai) "ppocr+llm:${AIChat.config!!.model}" else "ppocr+free"
  private fun key(b: String, u: String) = "$b|$u|${Translate.target}|$engine|${MangaTrans.source}|1".md5
  val dir get() = File(Paths.root, "manga_translations")
  fun peek(b: String, u: String) = mem[key(b, u)]
  fun error(b: String, u: String) = errors[key(b, u)]
  fun busy(b: String, u: String) = running[key(b, u)]?.isActive == true
  fun size() = dir.listFiles()?.sumOf { it.length() } ?: 0
  fun clear() { mem.clear(); errors.clear(); dir.deleteRecursively(); tell() }
  /** 離開這本：還沒翻的不翻了，模型也放掉 */
  fun stop() {
    cancel()
    running.values.forEach { it.cancel() }
    scope.launch { eyes.withLock { if (running.values.none { it.isActive }) MangaEyes.unload() } }
  }

  fun go(b: String, u: String, force: Boolean = false, image: suspend () -> MangaPixels): Job {
    val k = key(b, u)
    running[k]?.takeIf { it.isActive }?.let { return it }
    errors -= k
    val ctx = recent[b] ?: emptyList()
    val j = scope.launch(start = CoroutineStart.LAZY) {
      try {
        val f = File(dir, "$k.json")
        val old = if (force) null else runCatching { Json.parse(f.readText()).asMap()["regions"] as? List<*> }.getOrNull()
        mem[k] = old?.map { MangaRegion.of(it.asMap()) } ?: work(b, image(), ctx).also { save(k, it); Log.add("漫譯：完成 ${it.size} 句（$engine）") }
      } catch (e: CancellationException) { throw e } catch (e: Throwable) {
        errors[k] = if (e is OutOfMemoryError) "圖片太大，記憶體不夠" else e.say
        Log.add("漫譯：失敗 ${e.say}")
      } finally { running.remove(k); tell() }
    }
    running[k] = j
    j.start()
    tell()
    return j
  }
  private fun save(k: String, l: List<MangaRegion>) { dir.mkdirs(); runCatching { File(dir, "$k.json").writeSafely(Json.string(mapOf("regions" to l.map { it.json() }, "targetLang" to Translate.target, "engine" to engine, "ts" to System.currentTimeMillis()))) } }

  private suspend fun work(b: String, p: MangaPixels, ctx: List<String>): List<MangaRegion> {
    val src = MangaTrans.source
    val target = Translate.target
    val l = eyes.withLock {
      currentCoroutineContext().ensureActive()
      if (!MangaPack.base.ready) throw AppError("還沒下載辨識模型")
      val t0 = System.nanoTime()
      val f = MangaEyes.finds(p)
      Perf.since("漫譯：找氣泡", t0)
      currentCoroutineContext().ensureActive()
      val t1 = System.nanoTime()
      MangaEyes.items(p, f, src).also { Perf.since("漫譯：認字", t1) }
    }
    if (l.isEmpty()) return emptyList()
    val t = MangaTrans.translate(b, l, ctx, target, src)
    recent[b] = (ctx + t.filter { it.isNotBlank() }).takeLast(6)
    val t0 = System.nanoTime()
    return l.mapIndexed { i, x -> MangaTrans.region(p, x, filled(t.getOrNull(i)) ?: x.box.text) }.also { Perf.since("漫譯：塗色與擦字", t0) }
  }

  /** 改一句：換譯文、藏起來 */
  fun edit(b: String, u: String, n: Int, f: (MangaRegion) -> MangaRegion) {
    val k = key(b, u)
    val l = mem[k]?.takeIf { n in it.indices }?.mapIndexed { i, r -> if (i == n) f(r) else r } ?: return
    mem[k] = l
    scope.launch(Dispatchers.IO) { save(k, l) }
    tell()
  }
  /** 重翻一句；原文可以先改過 */
  suspend fun again(b: String, u: String, n: Int, source: String): String {
    val l = peek(b, u)?.takeIf { n in it.indices } ?: throw AppError("這一頁還沒翻好")
    // 整頁的原文和譯文都給它參考，溫度高一點才不會翻出一樣的
    val t = if (MangaTrans.ai) MangaTrans.llm(listOf(source), Translate.target, Translate.glossary(b), l.filterIndexed { i, r -> i != n && r.text.isNotEmpty() }.map { "${it.box.text} → ${it.text}" } + "上次翻成「${l[n].text}」，請換一個更好的說法", 0.7).texts.first() else Translate.free(listOf(source), Translate.target, MangaTrans.source).first()
    if (t.isBlank()) throw AppError("翻譯服務沒有回傳內容")
    edit(b, u, n) { it.copy(text = t, box = it.box.copy(text = source)) }
    return t
  }
  /** 整話依序翻，不並行 */
  fun chapter(b: String, l: List<Pair<String, suspend () -> MangaPixels>>) {
    cancel()
    if (l.isEmpty()) return
    progress = 0 to l.size
    whole = scope.launch { try { l.forEachIndexed { i, (u, f) -> if (peek(b, u) == null) go(b, u, image = f).join(); ensureActive(); progress = i + 1 to l.size; tell() } } finally { progress = null; tell() } }
    tell()
  }
  fun cancel() { whole?.cancel(); whole = null; progress = null }
}
