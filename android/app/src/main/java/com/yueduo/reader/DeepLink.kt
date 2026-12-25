package com.yueduo.reader

import android.net.Uri
import com.yueduo.reader.core.*
import com.yueduo.reader.ui.Toast
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

/** 一鍵導入：yuedu:// legado:// yueduo:// */
object DeepLink {
  fun handles(u: Uri) = u.scheme?.lowercase() in setOf("legado", "yuedu", "yueduo")
  private var last = "" to 0L
  fun open(u: Uri) {
    if (!handles(u)) return
    // 啟動時可能收到兩次
    if (u.toString() == last.first && System.currentTimeMillis() - last.second < 3000) return
    last = u.toString() to System.currentTimeMillis()
    val src = (u.getQueryParameter("src") ?: u.getQueryParameter("url"))?.trim() ?: return
    if ("rss" in "${u.host}${u.path}".lowercase()) return Toast.show("訂閱源在之後的版本加入")
    AppState.scope.launch { AppState.importText(src) }
  }
}
