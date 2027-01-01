package com.yueduo.reader.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.unit.dp
import com.yueduo.reader.AppState
import com.yueduo.reader.core.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

private val levels = listOf(2.0 to "多推", 1.0 to "正常", 0.4 to "少推", 0.0 to "不推")

/** 綜合發現怎麼看你的口味；可以自己調 */
@Composable
fun TasteView(type: Int) {
  AppState.tick
  var taste by remember { mutableStateOf<Discover.Taste?>(null) }
  val tune = Discover.tuning
  LaunchedEffect(tune, Prefs.list("discoverDislike")?.size) { val s = AppState.books; val t = ReadingStats.totals(); taste = withContext(Dispatchers.Default) { Discover.taste(s, type, t) } }
  val rows = taste?.rows ?: emptyList()
  val seen = rows.map { it.tag }.toSet()
  val extra = tune.keys.filter { it !in seen }.sorted()
  Page("我的口味", actions = { IconButton("add", "加題材") { addTheme() } }) {
    ListPage {
      if (taste == null) Box(Modifier.fillMaxWidth().padding(top = 80.dp), Alignment.Center) { Spinner() }
      else if (rows.isEmpty() && extra.isEmpty()) EmptyHint("psychology_outlined", "還看不出口味", "多看幾本書，或按右上角加喜歡的題材")
      else {
        SectionTitle("題材")
        GroupCard(*(rows.take(20).map { r -> @Composable { TasteRow(r.tag, r.share, r.books, tune[r.tag] ?: 1.0) } } + extra.map { t -> @Composable { TasteRow(t, 0.0, emptyList(), tune[t] ?: 1.0) } }).toTypedArray())
        val w = taste!!.writers
        if (w.isNotEmpty()) { SectionTitle("作者"); Box(Modifier.padding(horizontal = 16.dp).fillMaxWidth().background(cs.card, RoundedCornerShape(16.dp)).padding(16.dp)) { T(w.take(8).joinToString("、"), 14f, lineHeight = 1.6f) } }
      }
      val hate = Discover.disliked
      if (hate.isNotEmpty()) { SectionTitle("不喜歡的書"); GroupCard(*hate.map { b -> @Composable { ListRow(b.name, b.author, lines = 1, trailing = { IconButton("close", "移除", 18f, cs.soft) { Discover.undislike(b) } }) } }.toTypedArray()) }
    }
  }
}
@Composable
private fun TasteRow(t: String, share: Double, books: List<String>, v: Double) = Row(Modifier.padding(18.dp, 12.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
  Column(Modifier.weight(1f), Arrangement.spacedBy(6.dp)) {
    T(Discover.tagName(t), 15.5f, 600, if (v == 0.0) cs.soft else cs.ink)
    if (share > 0) ThinProgress(share, Modifier.widthIn(max = 180.dp))
    if (books.isNotEmpty()) T(books.joinToString("") { "《$it》" }, 12f, color = cs.soft, lines = 1)
  }
  val i = levels.indexOfFirst { it.first == v }.let { if (it < 0) 1 else it }
  Row(Modifier.height(34.dp).clip(CircleShape).background(if (i == 1) cs.deep else cs.tint).press { Sheet.pick(levels.map { null to it.second }, i) { k -> Discover.tune(t, levels[k].first) } }.padding(start = 12.dp, end = 6.dp), Arrangement.spacedBy(2.dp), Alignment.CenterVertically) {
    val c = if (i == 1) cs.ink else cs.accent
    T(levels[i].second, 13.5f, 600, c)
    Icon("expand_more", 18f, c)
  }
}
@OptIn(ExperimentalLayoutApi::class)
private fun addTheme() = Sheet.show(0.6f) {
  val have = Discover.tuning.filterValues { it > 1 }.keys
  Column(Modifier.verticalScroll(rememberScrollState()).padding(20.dp, 0.dp, 20.dp, 24.dp), Arrangement.spacedBy(14.dp)) {
    T("想多看的題材", 17f, 700)
    FlowRow(Modifier, Arrangement.spacedBy(8.dp), Arrangement.spacedBy(8.dp)) { for (t in Discover.allThemes) Chip(Discover.tagName(t), t in have) { Nav.close { Discover.tune(t, if (t in have) 1.0 else 2.0) } } }
  }
}
