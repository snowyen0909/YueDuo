package com.yueduo.reader.core

import java.security.MessageDigest
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec

/** 位元組與文字互轉。自己寫 Base64：Android 和電腦上的寬鬆程度不同，書源給的又常常不標準 */
object Bytes {
  private const val T = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
  private val back = IntArray(128) { -1 }.also { b -> T.forEachIndexed { i, c -> b[c.code] = i }; b['-'.code] = 62; b['_'.code] = 63 }
  fun base64(s: String): ByteArray {
    val o = java.io.ByteArrayOutputStream(s.length * 3 / 4 + 3)
    var v = 0
    var n = 0
    for (c in s) {
      val x = if (c.code < 128) back[c.code] else -1
      if (x < 0) continue
      v = v shl 6 or x
      n += 6
      if (n >= 8) { n -= 8; o.write(v shr n and 255) }
    }
    return o.toByteArray()
  }
  fun base64(b: ByteArray): String {
    val o = StringBuilder(b.size * 4 / 3 + 4)
    var i = 0
    while (i < b.size) {
      val v = (b[i].toInt() and 255 shl 16) or ((b.getOrElse(i + 1) { 0 }).toInt() and 255 shl 8) or ((b.getOrElse(i + 2) { 0 }).toInt() and 255)
      o.append(T[v shr 18]).append(T[v shr 12 and 63]).append(if (i + 1 < b.size) T[v shr 6 and 63] else '=').append(if (i + 2 < b.size) T[v and 63] else '=')
      i += 3
    }
    return o.toString()
  }
  fun hex(b: ByteArray) = buildString(b.size * 2) { for (x in b) { append("0123456789abcdef"[x.toInt() shr 4 and 15]); append("0123456789abcdef"[x.toInt() and 15]) } }
  fun hex(s: String) = ByteArray(s.length / 2) { ((Character.digit(s[it * 2], 16).coerceAtLeast(0) shl 4) or Character.digit(s[it * 2 + 1], 16).coerceAtLeast(0)).toByte() }
  fun fit(b: ByteArray, n: Int): ByteArray = b.copyOf(n)
}
object Hash {
  private fun name(a: String) = when (a.uppercase().replace("-", "")) { "SHA1", "SHA" -> "SHA-1"; "SHA224" -> "SHA-224"; "SHA256" -> "SHA-256"; "SHA384" -> "SHA-384"; "SHA512" -> "SHA-512"; else -> "MD5" }
  fun digest(d: ByteArray, a: String): ByteArray = MessageDigest.getInstance(name(a)).digest(d)
  fun hmac(a: String, key: ByteArray, d: ByteArray): ByteArray {
    val n = when (a.uppercase().replace("HMAC", "").replace("-", "")) { "MD5" -> "HmacMD5"; "SHA1" -> "HmacSHA1"; "SHA224" -> "HmacSHA224"; "SHA384" -> "HmacSHA384"; "SHA512" -> "HmacSHA512"; else -> "HmacSHA256" }
    return Mac.getInstance(n).run { init(SecretKeySpec(if (key.isEmpty()) ByteArray(1) else key, n)); doFinal(d) }
  }
}

/** 對稱加解密，格式同 Java：AES/CBC/PKCS5Padding、DESede/ECB/PKCS5Padding…。補位自己做，密文不完整時也盡量解 */
class SymmetricCrypto(t: String, key: ByteArray, iv: ByteArray?) {
  private val p = t.split('/').map { it.trim().uppercase() }
  private fun part(i: Int, d: String) = p.getOrNull(i)?.ifEmpty { null } ?: d
  private val mode = part(1, "ECB")
  private val padding = part(2, "PKCS5PADDING")
  private val alg: String
  private val bs: Int
  private val key: ByteArray
  private val iv: ByteArray
  init {
    when (part(0, "AES")) {
      "DES" -> { alg = "DES"; bs = 8; this.key = Bytes.fit(key, 8) }
      "DESEDE", "TRIPLEDES", "3DES" -> { alg = "DESede"; bs = 8; this.key = Bytes.fit(if (key.size == 16) key + key.copyOf(8) else key, 24) }
      else -> { alg = "AES"; bs = 16; this.key = Bytes.fit(key, if (key.size <= 16) 16 else if (key.size <= 24) 24 else 32) }
    }
    this.iv = Bytes.fit(iv ?: ByteArray(0), bs)
  }
  fun encrypt(d: ByteArray) = run(true, d)
  fun decrypt(d: ByteArray) = run(false, d)
  private fun run(enc: Boolean, d: ByteArray): ByteArray = runCatching {
    if (mode in setOf("CFB", "OFB", "CTR")) return stream(enc, d)
    var x = if (enc) pad(d) else d
    if (x.size % bs != 0) x = Bytes.fit(x, (x.size / bs + 1) * bs)
    val c = Cipher.getInstance("$alg/${if (mode == "CBC") "CBC" else "ECB"}/NoPadding")
    val m = if (enc) Cipher.ENCRYPT_MODE else Cipher.DECRYPT_MODE
    if (mode == "CBC") c.init(m, SecretKeySpec(key, alg), IvParameterSpec(iv)) else c.init(m, SecretKeySpec(key, alg))
    c.doFinal(x).let { if (enc) it else unpad(it) }
  }.getOrDefault(ByteArray(0))
  private fun stream(enc: Boolean, d: ByteArray): ByteArray {
    val c = Cipher.getInstance("$alg/ECB/NoPadding").apply { init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, alg)) }
    val o = ByteArray(d.size)
    var reg = iv
    var off = 0
    while (off < d.size) {
      val ks = c.doFinal(reg)
      val n = minOf(bs, d.size - off)
      for (i in 0 until n) o[off + i] = (d[off + i].toInt() xor ks[i].toInt()).toByte()
      reg = when (mode) {
        "CFB" -> (if (enc) o else d).copyOfRange(off, off + n) + ks.copyOfRange(n, bs)
        "OFB" -> ks
        else -> reg.copyOf().also { r -> for (i in bs - 1 downTo 0) { r[i]++; if (r[i].toInt() != 0) break } }
      }
      off += bs
    }
    return o
  }
  private fun pad(d: ByteArray): ByteArray {
    if (padding.startsWith("NOPADDING")) return d
    val n = bs - d.size % bs
    if (padding.startsWith("ZERO")) return if (n == bs) d else d + ByteArray(n)
    return d + ByteArray(n) { n.toByte() }
  }
  private fun unpad(d: ByteArray): ByteArray {
    if (d.isEmpty() || padding.startsWith("NOPADDING")) return d
    if (padding.startsWith("ZERO")) { var e = d.size; while (e > 0 && d[e - 1].toInt() == 0) e--; return d.copyOf(e) }
    val n = d.last().toInt() and 255
    return if (n < 1 || n > d.size) d else d.copyOf(d.size - n)
  }
  companion object {
    /** 密文字串：自動判斷 Hex 或 Base64 */
    fun input(v: Any?): ByteArray {
      if (v is List<*>) return ByteArray(v.size) { ((v[it] as? Number)?.toInt() ?: 0).toByte() }
      val s = Json.text(v).trim()
      return if (s.length % 2 == 0 && s.has("^[0-9a-fA-F]+$")) Bytes.hex(s) else Bytes.base64(s)
    }
  }
}
