package com.yueduo.reader.ui

import android.view.WindowManager
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.yueduo.reader.App
import com.yueduo.reader.AppState
import com.yueduo.reader.AutoBackup
import com.yueduo.reader.MainActivity
import com.yueduo.reader.core.*
import kotlinx.coroutines.*
import java.io.File

/** 備份與同步；和 iOS 版同一種檔案 */
@Composable
fun BackupView() {
  AppState.tick
  var busy by remember { mutableStateOf(false) }
  var done by remember { mutableDoubleStateOf(0.0) }
  var size by remember { mutableStateOf<Long?>(null) }
  LaunchedEffect(busy) { if (!busy) size = AppState.books.let { b -> withContext(Dispatchers.IO) { UserFiles.size(UserFiles.imported(b)) } } }
  val tell: (Double) -> Unit = { p -> if (p >= done + 0.01 || p >= 1) done = p }
  fun work(f: suspend () -> String?) {
    if (busy) return
    busy = true
    done = 0.0
    // 檔案多時要一陣子，別讓螢幕自動關掉中斷
    val w = MainActivity.now?.window
    w?.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
    AppState.scope.launch {
      try { f()?.let(Toast::show) } catch (e: CancellationException) { throw e } catch (e: Throwable) { Log.add("備份：${e.say}"); Toast.show("失敗：${e.say}") }
      w?.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
      busy = false
    }
  }
  fun dav(f: suspend (WebDav) -> String?) { val d = WebDav.saved ?: return Toast.show("請先設定 WebDAV"); work { f(d) } }
  suspend fun fetch(f: suspend (File) -> Unit): String { val t = File(App.me.cacheDir, "restore.zip"); try { f(t); return AppState.restore(t, tell) } finally { t.delete() } }
  fun server() {
    var u by mutableStateOf(Prefs.string("webdavUrl"))
    var n by mutableStateOf(Prefs.string("webdavUser"))
    var p by mutableStateOf(Prefs.string("webdavPass"))
    Dialog.show("WebDAV 設定", listOf(Dialog.Action("取消"), Dialog.Action("儲存並測試", true) { Prefs.merge(mapOf("webdavUrl" to u.trim(), "webdavUser" to n.trim(), "webdavPass" to p)); dav { it.check(); "連線成功" } })) {
      Column(verticalArrangement = Arrangement.spacedBy(10.dp)) { Labeled("伺服器網址", u) { u = it }; Labeled("帳號", n) { n = it }; Labeled("密碼（堅果雲請用應用密碼）", p, true) { p = it } }
    }
  }
  Page("備份與同步") {
    ListPage {
      if (busy) ThinProgress(done, Modifier.padding(horizontal = 16.dp))
      SectionTitle("備份內容")
      GroupCard({ SwitchRow("匯入的檔案", "本機書、字體、開屏圖片" + (size?.let { if (it > 0) "・" + UserFiles.text(it) else "・目前沒有" } ?: ""), "folder_outlined", on = Prefs.bool("backupFiles")) { Prefs.set("backupFiles", it) } })
      SectionTitle("檔案")
      GroupCard(
        { ListRow("完整備份成檔案", "含書源、書架、登入資訊、Cookie 與設定，請勿公開分享", "save_outlined") { work { val f = AppState.backupFile(tell); Files.save(Backup.fileName) { o -> f.inputStream().use { it.copyTo(o) }; f.delete() }; null } } },
        { ListRow("從檔案還原", "iOS 版的備份也可以，與目前資料合併", "settings_backup_restore") { Files.pick(listOf("*/*")) { l -> l.firstOrNull()?.let { u -> work { fetch { t -> withContext(Dispatchers.IO) { AppState.copy(u, t) } } } } } } })
      SectionTitle("自動備份")
      GroupCard({ SwitchRow("自動備份", if (AutoBackup.on) "存到「${AutoBackup.place}」，不含匯入的檔案" else "書架或書源有變動時，存到你選的資料夾", "save_outlined", on = AutoBackup.on) { v -> if (v) MainActivity.now?.pickFolder { AutoBackup.use(it) } else AutoBackup.stop() } })
      SectionTitle("WebDAV 同步")
      GroupCard(
        { ListRow("伺服器", Prefs.string("webdavUrl").ifEmpty { "尚未設定（堅果雲、Nextcloud…）" }, "cloud_outlined", lines = 1, trailing = { Icon("chevron_right", color = cs.soft) }) { server() } },
        { ListRow("完整備份到雲端", "會蓋掉雲端上一次的備份（包括 iOS 版的）", "backup_outlined") { dav { d -> val f = AppState.backupFile(tell); try { done = 0.0; d.backup(f) } finally { f.delete() }; "備份完成" } } },
        { ListRow("從雲端還原", "與目前資料合併", "settings_backup_restore") { dav { d -> fetch(d::download) } } },
        { ListRow("從舊版（Flutter）的雲端備份還原", null, "settings_backup_restore") { dav { d -> fetch(d::downloadOld) } } },
        { PrefSwitch("同步閱讀進度", null, "sync", "syncProgress") })
    }
  }
}
