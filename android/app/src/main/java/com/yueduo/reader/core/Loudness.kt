package com.yueduo.reader.core

/** 把聲音放大到超過 100%；大聲的地方自動壓住，不會破音 */
object Loudness {
  val steps = listOf(1.0, 1.5, 2.0, 3.0)
  fun label(x: Double) = if (x <= 1) "關" else "${Json.text(x)}×"
  private const val BLOCK = 64
  private const val TOP = 0.97f

  /** 邊播邊放大 16 位元的聲音：一次處理一小段，變小要馬上、變大慢慢來 */
  class Live {
    private var now = 1f
    fun run(s: ShortArray, size: Int, channels: Int, rate: Int, gain: Float) {
      if (gain <= 1 && now >= 1) { now = 1f; if (gain <= 1) return }
      // 約 0.15 秒回到原本倍數
      val back = maxOf(gain, 1f) * (BLOCK / (0.15f * maxOf(rate, 8000)))
      val k = maxOf(channels, 1)
      val frames = size / k
      var at = 0
      while (at < frames) {
        val end = minOf(at + BLOCK, frames)
        var peak = 0
        for (i in at * k until end * k) peak = maxOf(peak, kotlin.math.abs(s[i].toInt()))
        val full = maxOf(gain, 1f)
        val want = if (peak > 0) minOf(full, TOP * 32768 / peak) else full
        val next = minOf(want, now + back)
        val from = now
        for (i in at until end) {
          val g = from + (next - from) * (i - at + 1) / (end - at)
          for (c in 0 until k) s[i * k + c] = (s[i * k + c] * g).coerceIn(-32440f, 32440f).toInt().toShort()
        }
        now = next
        at = end
      }
    }
  }
}
