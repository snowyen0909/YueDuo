package com.yueduo.reader.core

/** 實際跑一次 搜尋 → 詳情 → 目錄 → 正文，每一步都回報 */
suspend fun debugSource(s: BookSource, key: String, brief: (String, Int) -> String, say: suspend (String) -> Unit) = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.Default) {
  val w = WebBook(s, ScriptWorker.detail)
  val b = if (key.startsWith("http")) { say("▶ 直接用詳情頁網址"); Book(bookUrl = key, origin = s.url, originName = s.name, type = s.type) } else {
    say("▶ 搜尋「$key」")
    val l = w.search(key)
    say("搜尋到 ${l.size} 本" + l.take(3).joinToString("") { "\n・${it.name}／${it.author}\n  ${it.bookUrl}" })
    l.firstOrNull() ?: throw AppError("搜尋結果是空的，檢查「搜尋網址」與「書籍列表」規則")
  }
  say("▶ 詳情：${b.bookUrl}")
  val (i, res) = w.info(b)
  say("書名：${i.name}　作者：${i.author}\n最新章節：${i.lastChapter}\n簡介：${brief(i.intro, 80)}")
  say("▶ 目錄")
  val (n, t) = w.toc(i, res)
  val c = t.firstOrNull() ?: throw AppError("目錄是空的，檢查「章節列表」規則")
  say("共 ${t.size} 章\n第一章：${c.title}\n  ${c.url}\n最後一章：${t.last().title}")
  say("▶ 正文：${c.title}")
  val next = t.getOrNull(1)?.url
  when (s.type) {
    1, 4 -> say("播放網址：${brief(w.raw(c, n), 400)}")
    2 -> { val l = w.images(c, n, next); if (l.isEmpty()) throw AppError("這一話沒有圖片"); say("${l.size} 張圖\n${l[0].url}") }
    else -> { val x = w.content(c, n, next); if (x.isBlank()) throw AppError("正文是空的"); say("${x.length} 字：${brief(x, 160)}") }
  }
  say("✓ 完成，書源可以正常使用")
}
