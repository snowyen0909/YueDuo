package com.yueduo.reader.ui

import android.graphics.Typeface
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.intl.LocaleList
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.em
import androidx.compose.ui.unit.sp
import com.yueduo.reader.core.*
import java.io.File

/** 設定裡存的是 ARGB 數字，和 iOS 版相同 */
fun rgb(v: Any?): Color? = (v as? Number)?.let { Color(it.toLong().toInt()) }
val Color.argb: Int get() = (alpha * 255 + .5f).toInt() shl 24 or ((red * 255 + .5f).toInt() shl 16) or ((green * 255 + .5f).toInt() shl 8) or (blue * 255 + .5f).toInt()
/** 依底色亮度挑黑或白字 */
val Color.on: Color get() = if (luminance() > 0.45f) Color(0xFF15181E) else Color.White
/** 固定在 sRGB 裡混色，和 iOS 版算出來一樣 */
fun mix(a: Color, b: Color, t: Float) = Color(a.red + (b.red - a.red) * t, a.green + (b.green - a.green) * t, a.blue + (b.blue - a.blue) * t, a.alpha + (b.alpha - a.alpha) * t)

/** 一組配色（日間、夜間各一套）；數值與 iOS 版相同 */
class Palette(val name: String, val day: Set, val night: Set) {
  class Set(val bg: Color, val card: Color, val deep: Color, val ink: Color, val soft: Color, val accent: Color, val nav: Color? = null, val hero: Color? = null)
  companion object {
    private fun s(vararg v: Long, nav: Long? = null, hero: Long? = null): Set {
      fun c(x: Long) = Color(0xFF000000 or x)
      return Set(c(v[0]), c(v[1]), c(v[2]), c(v[3]), c(v[4]), c(v[5]), nav?.let(::c), hero?.let(::c))
    }
    val paper = Palette("紙本", s(0xF4F2ED, 0xFFFFFF, 0xEAE6DE, 0x1A1A1C, 0x6B6A66, 0x2F4A9E, nav = 0xFFFFFF, hero = 0x1F2A44),
      s(0x111214, 0x1B1C20, 0x26282D, 0xE9E7E2, 0x9C9A94, 0x8FA6E8, nav = 0x22242A, hero = 0x1F2A44))
    val plain = Palette("簡白", s(0xF7F8FA, 0xFFFFFF, 0xECEEF2, 0x15181E, 0x6B7280, 0x2F6FED), s(0x0E1014, 0x181B21, 0x23272F, 0xE8EAED, 0x9AA0A8, 0x6C9CFF))
    /** 第一個「簡白」是可選的外觀，其餘是自訂配色的範本 */
    val samples = listOf(plain,
      Palette("松綠", s(0xF4F6F2, 0xFFFFFF, 0xE5EBE2, 0x18221C, 0x5F6B5F, 0x2E7D5B), s(0x0D120F, 0x161D18, 0x212A23, 0xE3EBE4, 0x93A397, 0x5CC293)),
      Palette("櫻粉", s(0xFFF6F7, 0xFFFFFF, 0xF7E6EA, 0x2A1E21, 0x86696F, 0xDC5A7A), s(0x140E10, 0x1F171A, 0x2B2024, 0xF1E3E6, 0xAE9298, 0xF08AA3)),
      Palette("暮紫", s(0xF6F4FB, 0xFFFFFF, 0xEAE6F4, 0x1D1928, 0x6C6680, 0x6E56CF), s(0x0F0D15, 0x18151F, 0x231F2D, 0xE7E3F2, 0x9E97B4, 0x9F8AF0)),
      Palette("墨與紙", s(0xF3EEE5, 0xFBF8F2, 0xE9E2D6, 0x1F1B17, 0x6F665B, 0xB5452F), s(0x121110, 0x1C1A17, 0x26231F, 0xECE4D6, 0xA0968A, 0xE07A5F)))
    /** 自訂配色：只要日間的主色、背景、卡片、文字，其餘自動推算 */
    fun custom(m: Map<String, Any?>): Palette {
      fun c(k: String, d: Long) = rgb(m[k]) ?: Color(0xFF000000 or d)
      val accent = c("accent", 0x2F6FED)
      val bg = c("bg", 0xF7F8FA)
      val ink = c("ink", 0x15181E)
      val h = bg.hsl
      val nb = rgb(m["nBg"]) ?: hsl(h.first, (h.second * 0.6f).coerceIn(0f, 0.3f), 0.055f)
      val ni = rgb(m["nInk"]) ?: mix(nb, Color.White, 0.9f)
      return Palette("自訂", Set(bg, c("card", 0xFFFFFF), mix(bg, ink, 0.07f), ink, mix(ink, bg, 0.45f), accent, rgb(m["nav"]), rgb(m["hero"])),
        Set(nb, rgb(m["nCard"]) ?: mix(nb, Color.White, 0.05f), mix(nb, Color.White, 0.1f), ni, mix(ni, nb, 0.4f), rgb(m["nAccent"]) ?: if (accent.hsl.third < 0.6f) mix(accent, Color.White, 0.28f) else accent, rgb(m["nNav"]), rgb(m["nHero"])))
    }
    val usesCustom get() = Prefs.bool("useCustomPalette") && Prefs.map("customPalette").isNotEmpty()
    val base get() = if (Prefs.string("basePalette") == "plain") plain else paper
    val current get() = if (usesCustom) custom(Prefs.map("customPalette")) else base
  }
}

/** 目前畫面要用的顏色 */
class CS(p: Palette, val dark: Boolean) {
  private val s = if (dark) p.night else p.day
  val bg = s.bg
  val card = s.card
  val deep = s.deep
  val ink = s.ink
  val soft = s.soft
  val accent = s.accent
  val line = mix(s.deep, s.ink, if (dark) 0.08f else 0.05f)
  val highest = mix(s.deep, s.ink, 0.06f)
  val navBg = s.nav ?: s.ink
  val navFg = s.nav?.on ?: s.bg
  val heroBg = s.hero ?: s.ink
  val heroFg = s.hero?.on ?: s.bg
  val error = Color(if (dark) 0xFFFFB4AB else 0xFFBA1A1A)
  val tint = accent.copy(alpha = if (dark) 0.25f else 0.12f)
}
val LocalCS = compositionLocalOf { CS(Palette.paper, false) }
val cs: CS @Composable get() = LocalCS.current
val LocalAppFont = compositionLocalOf<FontFamily?> { null }

private val zh = LocaleList("zh-Hant-TW")

/** 介面文字。大小不跟系統字級放大（和 iOS 版一樣，版面才不會跑掉） */
@Composable
fun T(text: String, size: Float = 14f, weight: Int = 400, color: Color? = null, modifier: Modifier = Modifier, lines: Int = Int.MAX_VALUE, align: TextAlign? = null, lineHeight: Float = 1.35f, spacing: Float = 0f, serif: Boolean = false) {
  BasicText(tr(text), modifier, textStyle(size, weight, color ?: cs.ink, align, lineHeight, spacing, serif), maxLines = lines, overflow = TextOverflow.Ellipsis)
}
@Composable
fun textStyle(size: Float, weight: Int = 400, color: Color = cs.ink, align: TextAlign? = null, lineHeight: Float = 1.35f, spacing: Float = 0f, serif: Boolean = false) = TextStyle(
  color = color, fontSize = size.sp, fontWeight = FontWeight(weight), fontFamily = LocalAppFont.current ?: if (serif) FontFamily.Serif else null, textAlign = align ?: TextAlign.Unspecified,
  lineHeight = lineHeight.em, letterSpacing = if (spacing == 0f) TextUnit.Unspecified else spacing.sp, localeList = zh)

// MARK: 自訂字體

data class CustomFont(val family: String, val name: String, val file: String)

/** 使用者匯入的 TTF／OTF；清單存在設定 customFonts */
object CustomFonts {
  private val loaded = HashMap<String, Typeface>()
  val all: List<CustomFont> get() = Prefs.list("customFonts")?.map { it.asMap() }?.map { CustomFont(Json.text(it["family"]), Json.text(it["name"]), Json.text(it["file"])) } ?: emptyList()
  fun has(id: String) = synchronized(loaded) { id in loaded }
  fun usable(id: String) = id.takeIf { has(it) }
  fun face(id: String?): Typeface? = id?.let { synchronized(loaded) { loaded[it] } }

  private fun load(id: String, f: File): Boolean {
    // 壞掉的檔案有的版本丟例外，有的默默給預設字型
    val t = runCatching { Typeface.Builder(f).build() }.getOrNull() ?: return false
    if (t == Typeface.DEFAULT) return false
    synchronized(loaded) { loaded[id] = t }
    return true
  }
  fun loadAll() { for (f in all) if (!has(f.family)) File(Paths.dir("fonts"), f.file).let { if (it.exists()) load(f.family, it) } }

  /** 在背景執行緒呼叫；[write] 把內容寫進目標檔 */
  fun add(fileName: String, write: (File) -> Unit): CustomFont {
    val id = System.currentTimeMillis()
    val f = CustomFont("userfont_$id", fileName.substringBeforeLast('.'), "$id.${fileName.substringAfterLast('.', "ttf")}")
    val dst = File(Paths.dir("fonts"), f.file)
    write(dst)
    if (!load(f.family, dst)) { dst.delete(); throw AppError("不是可用的字體檔") }
    save(all + f)
    return f
  }
  fun remove(f: CustomFont) {
    synchronized(loaded) { loaded.remove(f.family) }
    File(Paths.dir("fonts"), f.file).delete()
    Prefs.merge(listOf("readerFont", "appFont").filter { Prefs.string(it) == f.family }.associateWith { "" })
    save(all.filter { it != f })
  }
  private fun save(l: List<CustomFont>) = Prefs.set("customFonts", l.map { mapOf("family" to it.family, "name" to it.name, "file" to it.file) })
}

/** 閱讀配色；編號與 iOS 版相同：0…3 日間、4…7 夜間、100／101 自訂、102／103 圖片 */
class ReaderTheme(val id: Int, val name: String, val bg: Color, val fg: Color, /** 圖片背景 */ val look: Backdrop.Look? = null) {
  override fun equals(other: Any?) = other is ReaderTheme && other.id == id && other.bg == bg && other.fg == fg && other.look == look
  override fun hashCode() = id
  companion object {
    val day = listOf(0, 1, 2, 3)
    val night = listOf(5, 4, 6, 7)
    const val DAY = 100
    const val NIGHT = 101
    const val IMAGE_DAY = 102
    const val IMAGE_NIGHT = 103
    fun image(night: Boolean) = if (night) IMAGE_NIGHT else IMAGE_DAY
    private val list = listOf(Triple("宣紙", 0xFFF2EBDD, 0xFF2E2620), Triple("素白", 0xFFFAF8F4, 0xFF26231F), Triple("竹青", 0xFFDDE6D5, 0xFF223024), Triple("月白", 0xFFE1E8EE, 0xFF1E2A35),
      Triple("檀褐", 0xFF3A322A, 0xFFD9CDBA), Triple("夜墨", 0xFF111110, 0xFF8F8A82), Triple("墨綠", 0xFF16211B, 0xFFB5C7BA), Triple("深藍", 0xFF131B26, 0xFFB8C7DB))
    fun of(i: Int): ReaderTheme {
      if (i == DAY) return ReaderTheme(i, "日間自訂", rgb(Prefs.value("readerCustomBg")) ?: Color(0xFFF2EBDD), rgb(Prefs.value("readerCustomFg")) ?: Color(0xFF2E2620))
      if (i == NIGHT) return ReaderTheme(i, "夜間自訂", rgb(Prefs.value("readerNightCustomBg")) ?: Color(0xFF15171A), rgb(Prefs.value("readerNightCustomFg")) ?: Color(0xFFD0CEC8))
      if (i == IMAGE_DAY || i == IMAGE_NIGHT) {
        val l = Backdrop.look(i == IMAGE_NIGHT) ?: return of(if (i == IMAGE_NIGHT) night[0] else day[0])
        return ReaderTheme(i, "圖片背景", Backdrop.average(l), Backdrop.ink(l), l)
      }
      val t = list[i.coerceIn(0, 7)]
      return ReaderTheme(i, t.first, Color(t.second), Color(t.third))
    }
    private fun saved(k: String) = (Prefs.value(k) as? Number)?.toInt()
    val dayId: Int
      get() {
        fun ok(i: Int) = i in day || i == DAY || i == IMAGE_DAY
        saved("readerDayTheme")?.let { if (ok(it)) return it }
        return (saved("lastDayTheme") ?: Prefs.int("readerTheme")).let { if (ok(it)) it else 0 }
      }
    val nightId: Int
      get() {
        saved("readerNightTheme")?.let { if (it in night || it == NIGHT || it == IMAGE_NIGHT) return it }
        return Prefs.int("readerTheme").let { if (it in night) it else 5 }
      }
    fun isDark(app: Boolean): Boolean {
      if (Prefs.bool("readerFollowApp")) return app
      (Prefs.value("readerNightMode") as? Boolean)?.let { return it }
      return Prefs.int("readerTheme").let { it == NIGHT || it in night }
    }
    fun pick(i: Int, dark: Boolean) = if (dark) Prefs.set("readerNightTheme", i) else Prefs.merge(mapOf("readerDayTheme" to i, "readerTheme" to i, "lastDayTheme" to i))
  }
}
