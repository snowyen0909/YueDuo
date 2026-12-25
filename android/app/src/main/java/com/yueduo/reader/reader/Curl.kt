package com.yueduo.reader.reader

import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

/**
 * 仿真翻頁的幾何：把紙沿著一條斜線捲在圓柱上。
 * 軸線的法向量是 (cos t, sin t)，[a] 是軸線在法向量上的位置；法向量那側的紙被捲起來。
 * 只算座標，不碰畫布，方便測試。
 */
class Curl(private val w: Float, private val h: Float) {
  /** 三角形頂點：畫面座標與原本在紙上的座標 */
  class Mesh(max: Int) {
    val xy = FloatArray(max * 2)
    val uv = FloatArray(max * 2)
    /** Android 9 以前要求和座標陣列一樣長，不然會閃退 */
    val color = IntArray(max * 2)
    var n = 0
    fun clear() { n = 0 }
    fun add(x: Float, y: Float, u: Float, v: Float, c: Int) {
      if (n * 2 + 2 > xy.size) return
      xy[n * 2] = x; xy[n * 2 + 1] = y; uv[n * 2] = u; uv[n * 2 + 1] = v; color[n++] = c
    }
  }
  /** 正面（還沒翻過去的）與背面 */
  val front = Mesh(1200)
  val back = Mesh(1200)
  var nx = 1f; private set
  var ny = 0f; private set
  var a = 0f; private set
  var r = 1f; private set

  /** [x] 是紙的右緣目前被拉到哪；從 w（沒翻）到 [end]（完全翻過去）。[tilt] 正值表示抓著下緣 */
  fun set(x: Float, tilt: Float) {
    val big = w * 0.13f
    r = max(min(big, (w - x) / PI.toFloat()), 0.5f)
    // 快翻完時把紙扶正，才會整張離開畫面
    val p = ((w - x) / (w * 2)).coerceIn(0f, 1f)
    val t = tilt * MAX_TILT * min(p * 8, 1f) * (1 - p)
    nx = cos(t)
    ny = sin(t)
    val a0 = (x + w - PI.toFloat() * r) / 2
    // 軸線通過抓著的那個高度
    val y = if (tilt >= 0) h else 0f
    a = a0 * nx + y * ny
    build()
  }
  val end get() = -w - PI.toFloat() * w * 0.13f

  /** 法向量方向上離軸線多遠的點，捲起來後落在哪 */
  fun map(d: Float): Float = when {
    d <= 0 -> d
    d < PI.toFloat() * r -> r * sin(d / r)
    else -> -(d - PI.toFloat() * r)
  }

  private var poly = FloatArray(32)
  private var next = FloatArray(32)
  private var pn = 0
  private fun clip(from: Float, sign: Float) {
    var o = 0
    for (i in 0 until pn) {
      val x1 = poly[i * 2]; val y1 = poly[i * 2 + 1]
      val k = (i + 1) % pn
      val x2 = poly[k * 2]; val y2 = poly[k * 2 + 1]
      val d1 = (x1 * nx + y1 * ny - a - from) * sign
      val d2 = (x2 * nx + y2 * ny - a - from) * sign
      if (d1 >= 0) { next[o++] = x1; next[o++] = y1 }
      if ((d1 >= 0) != (d2 >= 0)) { val t = d1 / (d1 - d2); next[o++] = x1 + (x2 - x1) * t; next[o++] = y1 + (y2 - y1) * t }
    }
    pn = o / 2
    val t = poly; poly = next; next = t
  }
  private fun strip(d0: Float, d1: Float, m: Mesh, shade: (Float) -> Int) {
    poly[0] = 0f; poly[1] = 0f; poly[2] = w; poly[3] = 0f; poly[4] = w; poly[5] = h; poly[6] = 0f; poly[7] = h
    pn = 4
    if (d0 > -1e8f) clip(d0, 1f)
    if (pn > 2 && d1 < 1e8f) clip(d1, -1f)
    if (pn < 3) return
    fun put(i: Int) {
      val x = poly[i * 2]; val y = poly[i * 2 + 1]
      val d = x * nx + y * ny - a
      val k = map(d) - d
      m.add(x + nx * k, y + ny * k, x, y, shade(d))
    }
    for (i in 1 until pn - 1) { put(0); put(i); put(i + 1) }
  }
  private fun gray(v: Float): Int { val c = (v.coerceIn(0f, 1f) * 255).toInt(); return -0x1000000 or (c shl 16) or (c shl 8) or c }

  private fun build() {
    front.clear()
    back.clear()
    val turn = PI.toFloat() * r
    strip(-1e9f, 0f, front) { WHITE }
    for (i in 0 until HALF) strip(turn / 2 * i / HALF, turn / 2 * (i + 1) / HALF, front) { d -> gray(1 - 0.28f * (1 - cos(d / r))) }
    // 背面由下往上疊：先彎的部分，再是平的部分
    for (i in 0 until HALF) strip(turn / 2 + turn / 2 * i / HALF, turn / 2 + turn / 2 * (i + 1) / HALF, back) { d -> gray(0.76f + 0.22f * -cos(d / r)) }
    strip(turn, 1e9f, back) { gray(0.98f) }
  }

  companion object {
    const val MAX_TILT = 0.42f
    private const val HALF = 9
    private const val WHITE = -1
  }
}
