package com.yueduo.reader

import android.Manifest
import android.app.*
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import com.yueduo.reader.core.Downloader
import com.yueduo.reader.core.tr
import com.yueduo.reader.ui.Toast

/** 下載時掛一則常駐通知，切到別的 App 或關掉螢幕才不會被系統停掉 */
class DownloadService : Service() {
  override fun onBind(i: Intent?): IBinder? = null
  override fun onStartCommand(i: Intent?, flags: Int, id: Int): Int {
    val n = build(this, tr("下載中"), "", true)
    runCatching { ServiceCompat.startForeground(this, 1, n, if (Build.VERSION.SDK_INT >= 29) ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC else 0) }.onSuccess { running = true }.onFailure { stopSelf() }
    if (Downloader.progress.isEmpty()) stopSelf()
    return START_NOT_STICKY
  }
  override fun onDestroy() { super.onDestroy(); running = false }
  /** Android 15 起，這類服務一天最多跑幾小時，到了要自己收 */
  override fun onTimeout(startId: Int, type: Int) = stopSelf()

  companion object {
    private const val CHANNEL = "download"
    private var shown = 0L
    private var running = false
    private fun build(c: Context, title: String, text: String, going: Boolean, done: Int = 0, total: Int = 0): Notification {
      c.getSystemService(NotificationManager::class.java).createNotificationChannel(NotificationChannel(CHANNEL, tr("章節下載"), NotificationManager.IMPORTANCE_LOW))
      return NotificationCompat.Builder(c, CHANNEL).setSmallIcon(R.drawable.ic_note).setContentTitle(title).setContentText(text).setOngoing(going).setOnlyAlertOnce(true).setAutoCancel(!going).apply { if (going) setProgress(total, done, total == 0) }
        .setContentIntent(PendingIntent.getActivity(c, 0, Intent(c, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)).build()
    }
    fun start() { runCatching { App.me.startForegroundService(Intent(App.me, DownloadService::class.java)) } }
    /** 進度變了；一秒最多更新一次 */
    fun update() {
      val p = Downloader.progress.values.toList()
      // 還沒真的跑起來時不能停（系統會當成錯誤），讓它自己發現沒事做
      if (p.isEmpty()) { if (running) App.me.stopService(Intent(App.me, DownloadService::class.java)); return }
      val now = System.currentTimeMillis()
      if (now - shown < 1000) return
      shown = now
      val d = p.sumOf { it.done }
      val t = p.sumOf { it.total }
      runCatching { App.me.getSystemService(NotificationManager::class.java).notify(1, build(App.me, tr("正在下載章節"), "$d / $t", true, d, t)) }
    }
    /** 完成：在前景用畫面提示，在背景用系統通知 */
    fun done(title: String, text: String) {
      if (MainActivity.visible) return Toast.show("$title\n$text")
      runCatching { App.me.getSystemService(NotificationManager::class.java).notify(title.hashCode(), build(App.me, title, tr(text), false)) }
    }
    fun ask(a: Activity) { if (Build.VERSION.SDK_INT >= 33 && a.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) a.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 7) }
  }
}
