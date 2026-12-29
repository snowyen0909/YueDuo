package com.yueduo.reader

import android.net.Uri
import com.yueduo.reader.core.*
import com.yueduo.reader.ui.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

/** 一鍵導入：yuedu:// legado:// yueduo:// */
object DeepLink {
  fun handles(u: Uri) = u.scheme?.lowercase() in setOf("legado", "yuedu", "yueduo", "aidoku")
  private var last = "" to 0L
  fun open(u: Uri) {
    if (!handles(u)) return
    // 啟動時可能收到兩次
    if (u.toString() == last.first && System.currentTimeMillis() - last.second < 3000) return
    last = u.toString() to System.currentTimeMillis()
    val src = (u.getQueryParameter("src") ?: u.getQueryParameter("url"))?.trim() ?: return
    if (u.scheme?.lowercase() == "aidoku" || "aidoku" in "${u.host}${u.path}".lowercase()) return aidoku("${u.host}${u.path}".lowercase(), src)
    if ("rss" in "${u.host}${u.path}".lowercase()) return Toast.show("訂閱源在之後的版本加入")
    AppState.scope.launch { AppState.importText(src) }
  }
  private fun aidoku(act: String, url: String) {
    if ("addsourcelist" !in act || !url.startsWith("http")) return Toast.show("看不懂這個 Aidoku 連結")
    AppState.scope.launch {
      try {
        val r = Aidoku.repo(url)
        val have = url in Aidoku.repos
        Dialog.confirm("加入 Aidoku 書源清單", "$url\n\n裡面有 ${r.items.size} 個書源。" + if (have) "\n（這個清單已經加過了）" else "", if (have) "打開清單" else "加入") { if (!have) Aidoku.repos = Aidoku.repos + url; Nav.push { AidokuSourcesView(1) } }
      } catch (e: CancellationException) { throw e } catch (e: Exception) { Toast.show("讀取書源清單失敗：${e.say}") }
    }
  }
}
