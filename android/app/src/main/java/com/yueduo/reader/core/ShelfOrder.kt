package com.yueduo.reader.core

import java.text.Collator
import java.util.Locale

/** 書架怎麼排：書照選的方式，資料夾照使用者排的順序（不跟著書跑）。設定鍵同 iOS 版 */
object ShelfOrder {
  val keys = listOf("recent", "update", "added", "name")
  val names = listOf("最近閱讀", "最近更新", "加入時間", "書名")

  /** 一樣的（例如都沒有更新過）維持書架原本的順序 */
  fun sort(l: List<Book>, by: String): List<Book> = when (by) {
    "update" -> l.sortedByDescending { it.updateTime }
    "added" -> l.sortedByDescending { it.addTime }
    "name" -> { val c = Collator.getInstance(Locale.TAIWAN); l.sortedWith { a, b -> natural(a.name, b.name, c) } }
    else -> l
  }
  private val part = Regex("\\d+|\\D+")
  /** 第 2 集排在第 10 集前面 */
  private fun natural(a: String, b: String, c: Collator): Int {
    val x = part.findAll(a).map { it.value }.toList()
    val y = part.findAll(b).map { it.value }.toList()
    for (i in 0 until minOf(x.size, y.size)) {
      val n = x[i].toBigIntegerOrNull()
      val m = y[i].toBigIntegerOrNull()
      val r = if (n != null && m != null) n.compareTo(m) else c.compare(x[i], y[i])
      if (r != 0) return r
    }
    return x.size - y.size
  }

  /** 排過的照排好的順序，新的放後面 */
  fun folders(books: List<Book>, saved: List<String>): List<String> {
    val all = books.map { it.group }.filter { it.isNotEmpty() }.distinct()
    return saved.distinct().filter { it in all }.let { it + (all - it.toSet()) }
  }
  /** 把一個資料夾移到另一個現在的位置 */
  fun place(l: List<String>, f: String, at: String): List<String> {
    val b = l.indexOf(at)
    if (f == at || b < 0 || f !in l) return l
    return (l - f).toMutableList().also { it.add(b, f) }
  }
}
