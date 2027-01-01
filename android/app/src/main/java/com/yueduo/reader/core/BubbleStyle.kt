package com.yueduo.reader.core

import java.io.File

/** 段評氣泡的樣子；內建幾種外框，也可以用自己的圖。設定格式與 iOS 版相同 */
data class BubbleStyle(val shape: Shape = Shape.PILL, val scale: Double = 1.0, val icon: Boolean = true, val count: Boolean = true, /** 底色濃淡 */ val fill: Double = 0.08, /** 0xAARRGGBB；null 跟著文字顏色 */ val color: Int? = null, /** 自己的圖與寬高比 */ val file: String = "", val aspect: Double = 1.0) {
  enum class Shape { PILL, TAIL, BOX, PLAIN, IMAGE }
  val image get() = File(folder, file)
  fun json(): Map<String, Any?> = mapOf("shape" to shape.name.lowercase(), "scale" to scale, "fill" to fill, "icon" to icon, "count" to count, "file" to file, "aspect" to aspect) + (color?.let { mapOf("color" to (it.toLong() and 0xFFFFFFFFL)) } ?: emptyMap())
  /** 只有這些會影響排版，換顏色不用重排 */
  val metrics get() = copy(color = null, fill = 0.0, file = "")
  /** 兩個都關掉就什麼都看不到了 */
  val showsIcon get() = icon || !count

  /** [fs] 是字級，[dp] 是一點幾個像素 */
  fun size(c: ParaComment, fs: Float, dp: Float = 1f): Pair<Float, Float> {
    val h = (fs * 1.05f).coerceIn(20 * dp, 32 * dp)
    val k = scale.toFloat()
    if (shape == Shape.IMAGE) { val b = h * 1.2f * k; return b * aspect.toFloat() to b }
    val w = (if (showsIcon) fs * 0.9f else 0f) + if (count) c.shown.length * fs * 0.44f else 0f
    if (shape == Shape.PLAIN) return (w + 6 * dp) * k to h * k
    return (w + 14 * dp).coerceIn(if (showsIcon && count) 36 * dp else h * 1.2f, 80 * dp) * k to h * k
  }

  companion object {
    const val KEY = "commentBubble"
    val folder get() = Paths.dir("bubble")
    fun of(m: Map<String, Any?>): BubbleStyle {
      fun n(k: String, d: Double, a: Double, b: Double) = ((m[k] as? Number)?.toDouble() ?: d).coerceIn(a, b)
      return BubbleStyle(Shape.entries.firstOrNull { it.name.equals(Json.text(m["shape"]), true) } ?: Shape.PILL, n("scale", 1.0, 0.7, 1.4), m["icon"] as? Boolean ?: true, m["count"] as? Boolean ?: true, n("fill", 0.08, 0.0, 1.0),
        (m["color"] as? Number)?.toLong()?.toInt(), Json.text(m["file"]).let { if ("/" in it || it.startsWith(".")) "" else it }, n("aspect", 1.0, 0.4, 3.0))
    }
    /** 圖不見了就用原本的樣子 */
    val saved: BubbleStyle get() = of(Prefs.map(KEY)).let { if (it.shape == Shape.IMAGE && (it.file.isEmpty() || !it.image.exists())) it.copy(shape = Shape.PILL) else it }
  }
}
