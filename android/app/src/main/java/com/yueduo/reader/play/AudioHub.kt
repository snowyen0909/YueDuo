package com.yueduo.reader.play

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.yueduo.reader.core.Book

/** 正在聽的有聲書：離開播放頁也留著，左下角的膠囊和播放頁看的是同一個 */
object AudioHub {
  var model by mutableStateOf<MediaModel?>(null)
    private set
  val playing get() = model?.playing == true

  /** 同一本就接著播，不重新載入 */
  fun open(b: Book): MediaModel {
    model?.let { m ->
      if (m.book.id == b.id) {
        m.onPage = true
        // 從目錄點了別集
        if (b.durChapterIndex != m.book.durChapterIndex) m.play(b.durChapterIndex)
        return m
      }
    }
    stop()
    return MediaModel(b).also { model = it }
  }
  /** 離開播放頁；根本沒播起來的就收掉 */
  fun leave(m: MediaModel) {
    if (m !== model) return m.close()
    if (m.started && m.error == null) m.onPage = false else stop()
  }
  fun stop() {
    val m = model ?: return
    model = null
    m.close()
  }
}
