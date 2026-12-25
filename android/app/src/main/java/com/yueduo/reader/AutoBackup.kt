package com.yueduo.reader

import android.net.Uri
import android.provider.DocumentsContract
import com.yueduo.reader.core.*
import kotlinx.coroutines.*
import java.io.File

/** 書架、書源有變動時，自動把資料（不含匯入的檔案）寫到使用者選的資料夾；移除 App 也還在 */
object AutoBackup {
  private const val NAME = "閱多自動備份.zip"
  private const val KEY = "autoBackupDir"
  private var job: Job? = null
  private var dirty = false
  /** 選的資料夾只在這支手機有效，不跟著備份走 */
  private val dir get() = KvStore.get(KEY)?.let(Uri::parse)
  val on get() = Prefs.bool("autoBackup") && dir != null
  val place: String get() = dir?.let { runCatching { DocumentsContract.getTreeDocumentId(it).substringAfterLast(':') }.getOrNull() }?.ifEmpty { "手機儲存空間" } ?: ""

  fun use(u: Uri) {
    val cr = App.me.contentResolver
    val f = android.content.Intent.FLAG_GRANT_READ_URI_PERMISSION or android.content.Intent.FLAG_GRANT_WRITE_URI_PERMISSION
    cr.takePersistableUriPermission(u, f)
    KvStore.put(KEY, u.toString())
    Prefs.set("autoBackup", true)
    changed(true)
  }
  fun stop() { job?.cancel(); dirty = false; Prefs.set("autoBackup", false) }

  fun changed(now: Boolean = false) {
    if (!on) return
    dirty = true
    job?.cancel()
    job = AppState.scope.launch { if (!now) delay(12_000); write(now) }
  }
  /** 切到背景時系統可能收掉程式：還沒寫的先寫 */
  fun flush() { if (dirty && on) changed(true) }
  private suspend fun write(tell: Boolean) = withContext(NonCancellable) {
    val d = dir ?: return@withContext
    dirty = false
    val f = File(App.me.cacheDir, "auto-backup.zip")
    try {
      val c = AppState.snapshot()
      withContext(Dispatchers.IO) {
        Backup.write(c, emptyList(), f)
        val cr = App.me.contentResolver
        val root = DocumentsContract.getTreeDocumentId(d)
        var doc: Uri? = null
        cr.query(DocumentsContract.buildChildDocumentsUriUsingTree(d, root), arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID, DocumentsContract.Document.COLUMN_DISPLAY_NAME), null, null, null)?.use { while (it.moveToNext()) if (it.getString(1) == NAME) doc = DocumentsContract.buildDocumentUriUsingTree(d, it.getString(0)) }
        val to = doc ?: DocumentsContract.createDocument(cr, DocumentsContract.buildDocumentUriUsingTree(d, root), "application/zip", NAME) ?: throw AppError("建不了檔案")
        (cr.openOutputStream(to, "wt") ?: throw AppError("寫不進資料夾")).use { o -> f.inputStream().use { it.copyTo(o) } }
      }
      Log.add("自動備份完成（${UserFiles.text(f.length())}）")
    } catch (e: Exception) { Log.add("自動備份失敗：${e.say}"); if (tell) com.yueduo.reader.ui.Toast.show("自動備份失敗：${e.say}") } finally { f.delete() }
  }
}
