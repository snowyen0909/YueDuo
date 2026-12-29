package com.yueduo.reader.core

import java.io.File
import java.io.OutputStream
import java.util.zip.CRC32
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

/** 把已下載的章節匯出成 TXT／EPUB（不上網） */
object BookExport {
  class Item(val title: String, val paras: List<String>)
  /** 回傳有內容的章節，和還沒下載的章數 */
  fun collect(b: Book, l: List<Chapter>): Pair<List<Item>, Int> {
    val out = ArrayList<Item>()
    for (c in l) {
      val blocks = ChapterPatches.content(b, c)?.let { ChapterStore.blocks(HtmlText.lines(it)) } ?: if (b.isEpub) runCatching { ChapterStore.epub(b).content(c.url).first }.getOrNull() else File(ChapterStore.dir(b), c.url.md5 + ".txt").takeIf { it.exists() }?.let { ChapterStore.blocks(it.readText()) }
      if (blocks != null) out += Item(c.title, blocks.filterIsInstance<Block.Text>().map { ParaComments.mask(it.s).trim() }.filter { it.isNotEmpty() })
    }
    return out to l.size - out.size
  }
  fun txt(b: Book, l: List<Item>, o: OutputStream) = o.bufferedWriter().run {
    write(b.name + "\n" + (if (b.author.isEmpty()) "" else "作者：${b.author}") + "\n\n")
    for (i in l) { write(i.title + "\n\n"); for (p in i.paras) write("　　$p\n"); write("\n") }
    flush()
  }
  private fun esc(s: String) = s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace("\"", "&quot;").filter { it >= ' ' || it == '\t' }
  fun epub(b: Book, l: List<Item>, o: OutputStream) {
    val z = ZipOutputStream(o)
    fun add(n: String, s: String) { z.putNextEntry(ZipEntry(n)); z.write(s.toByteArray()); z.closeEntry() }
    // mimetype 必須是第一個檔案而且不壓縮
    val m = "application/epub+zip".toByteArray()
    z.putNextEntry(ZipEntry("mimetype").apply { method = ZipEntry.STORED; size = m.size.toLong(); compressedSize = size; crc = CRC32().also { it.update(m) }.value })
    z.write(m)
    z.closeEntry()
    val id = "urn:yueduo:${b.bookUrl.md5}"
    val t = esc(b.name)
    val n = l.indices.map { it + 1 }
    val xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
    add("META-INF/container.xml", xml + "<container version=\"1.0\" xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\"><rootfiles><rootfile full-path=\"OEBPS/content.opf\" media-type=\"application/oebps-package+xml\"/></rootfiles></container>")
    add("OEBPS/style.css", "body{line-height:1.8;margin:0 4%;}h2{text-align:center;margin:1.5em 0 1em;}p{text-indent:2em;margin:0 0 .6em;}")
    l.forEachIndexed { i, c -> val h = esc(c.title); add("OEBPS/c${i + 1}.xhtml", xml + "<!DOCTYPE html>\n<html xmlns=\"http://www.w3.org/1999/xhtml\" lang=\"zh\"><head><meta charset=\"UTF-8\"/><title>$h</title><link rel=\"stylesheet\" href=\"style.css\"/></head><body><h2>$h</h2>${c.paras.joinToString("") { "<p>${esc(it)}</p>" }}</body></html>") }
    add("OEBPS/nav.xhtml", xml + "<!DOCTYPE html>\n<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\" lang=\"zh\"><head><meta charset=\"UTF-8\"/><title>目錄</title></head><body><nav epub:type=\"toc\" id=\"toc\"><h1>目錄</h1><ol>${n.joinToString("") { "<li><a href=\"c$it.xhtml\">${esc(l[it - 1].title)}</a></li>" }}</ol></nav></body></html>")
    add("OEBPS/toc.ncx", xml + "<ncx xmlns=\"http://www.daisy.org/z3986/2005/ncx/\" version=\"2005-1\"><head><meta name=\"dtb:uid\" content=\"$id\"/></head><docTitle><text>$t</text></docTitle><navMap>${n.joinToString("") { "<navPoint id=\"n$it\" playOrder=\"$it\"><navLabel><text>${esc(l[it - 1].title)}</text></navLabel><content src=\"c$it.xhtml\"/></navPoint>" }}</navMap></ncx>")
    val now = java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'", java.util.Locale.US).apply { timeZone = java.util.TimeZone.getTimeZone("UTC") }.format(java.util.Date())
    add("OEBPS/content.opf", xml + "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"bookid\" xml:lang=\"zh\"><metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\"><dc:identifier id=\"bookid\">$id</dc:identifier><dc:title>$t</dc:title><dc:creator>${esc(b.author)}</dc:creator><dc:language>zh</dc:language><meta property=\"dcterms:modified\">$now</meta></metadata><manifest><item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/><item id=\"ncx\" href=\"toc.ncx\" media-type=\"application/x-dtbncx+xml\"/><item id=\"css\" href=\"style.css\" media-type=\"text/css\"/>${n.joinToString("") { "<item id=\"c$it\" href=\"c$it.xhtml\" media-type=\"application/xhtml+xml\"/>" }}</manifest><spine toc=\"ncx\">${n.joinToString("") { "<itemref idref=\"c$it\"/>" }}</spine></package>")
    z.finish()
  }
  fun fileName(b: Book, ext: String) = b.name.cut("[\\\\/:*?\"<>|]").trim().ifEmpty { "book" } + "." + ext
}
