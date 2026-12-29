package com.yueduo.reader.play

import android.app.*
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import android.os.IBinder
import androidx.core.app.ServiceCompat
import com.yueduo.reader.App
import com.yueduo.reader.AppState
import com.yueduo.reader.MainActivity
import com.yueduo.reader.R
import com.yueduo.reader.core.*
import com.yueduo.reader.ui.Covers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** 正在播放的東西：通知列、鎖定畫面、耳機線控共用。朗讀和聽書同時只有一個 */
object NowPlaying {
  interface Owner {
    fun play()
    fun pause()
    fun next()
    fun previous()
    fun seek(ms: Long) {}
    /** 從通知列按關閉 */
    fun stop()
  }
  data class Info(val book: Book, val title: String, val playing: Boolean, /** 毫秒；沒有進度條時是 null */ val position: Long? = null, val duration: Long = 0, val speed: Float = 1f)

  private const val CHANNEL = "play"
  internal const val ID = 2
  private var owner: Owner? = null
  private var info: Info? = null
  private var session: MediaSession? = null
  private var art: Pair<String, Bitmap?>? = null
  private var idle: Job? = null
  private val manager get() = App.me.getSystemService(NotificationManager::class.java)

  /** 換成新的主人時，原本的先停 */
  fun take(o: Owner) { val old = owner; if (old !== o) { owner = o; info = null; old?.stop() } }
  fun show(o: Owner, i: Info) {
    if (o !== owner) return
    val old = info
    info = i
    val s = session ?: MediaSession(App.me, "yueduo").also { it.setCallback(callback); session = it }
    if (art?.first != i.book.coverUrl + i.book.id) load(i.book)
    s.setMetadata(MediaMetadata.Builder().putString(MediaMetadata.METADATA_KEY_TITLE, i.title).putString(MediaMetadata.METADATA_KEY_ARTIST, i.book.name).putLong(MediaMetadata.METADATA_KEY_DURATION, if (i.duration > 0) i.duration else -1)
      .apply { art?.second?.let { putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART, it) } }.build())
    s.setPlaybackState(PlaybackState.Builder().setActions(PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or PlaybackState.ACTION_PLAY_PAUSE or PlaybackState.ACTION_SKIP_TO_NEXT or PlaybackState.ACTION_SKIP_TO_PREVIOUS or PlaybackState.ACTION_STOP or if (i.position != null) PlaybackState.ACTION_SEEK_TO else 0)
      .setState(if (i.playing) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED, i.position ?: PlaybackState.PLAYBACK_POSITION_UNKNOWN, i.speed)
      .addCustomAction(PlaybackState.CustomAction.Builder("close", tr("停止"), R.drawable.ic_close).build()).build())
    s.isActive = true
    if (i.playing) idle?.cancel()
    if (i.playing && !PlayService.running) PlayService.start() else if (old == null || old.title != i.title || old.playing != i.playing || old.book.id != i.book.id) runCatching { manager.notify(ID, notification()) }
    // 暫停很久了就放手，通知可以滑掉
    if (!i.playing && old?.playing != false) { idle?.cancel(); idle = AppState.scope.launch { delay(600_000); PlayService.loosen() } }
  }
  fun clear(o: Owner) {
    if (o !== owner) return
    owner = null
    info = null
    idle?.cancel()
    session?.run { isActive = false; release() }
    session = null
    // 還沒真的跑起來時不能停（系統會當成錯誤），讓它自己發現沒事做
    if (PlayService.running) App.me.stopService(Intent(App.me, PlayService::class.java))
    manager.cancel(ID)
  }
  private fun load(b: Book) {
    val k = b.coverUrl + b.id
    art = k to null
    AppState.scope.launch { val p = Covers.load(b) ?: return@launch; if (art?.first == k) { art = k to p; val o = owner; val i = info; if (o != null && i != null) { show(o, i); runCatching { manager.notify(ID, notification()) } } } }
  }

  private val callback = object : MediaSession.Callback() {
    override fun onPlay() { owner?.play() }
    override fun onPause() { owner?.pause() }
    override fun onSkipToNext() { owner?.next() }
    override fun onSkipToPrevious() { owner?.previous() }
    override fun onSeekTo(p: Long) { owner?.seek(p) }
    override fun onStop() { owner?.stop() }
    override fun onCustomAction(a: String, e: android.os.Bundle?) { owner?.stop() }
  }
  internal fun act(a: String?) { when (a) { "play" -> owner?.play(); "pause" -> owner?.pause(); "next" -> owner?.next(); "previous" -> owner?.previous(); "stop" -> owner?.stop() } }
  internal val alive get() = info != null

  internal fun notification(): Notification {
    val c = App.me
    manager.createNotificationChannel(NotificationChannel(CHANNEL, tr("朗讀與聽書"), NotificationManager.IMPORTANCE_LOW).apply { setShowBadge(false) })
    val i = info
    val b = Notification.Builder(c, CHANNEL).setSmallIcon(R.drawable.ic_note).setContentTitle(i?.title ?: tr("朗讀與聽書")).setContentText(i?.book?.name ?: "").setVisibility(Notification.VISIBILITY_PUBLIC).setShowWhen(false).setOngoing(i?.playing == true)
      .setContentIntent(PendingIntent.getActivity(c, 1, Intent(c, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)).setDeleteIntent(intent("stop", 9))
    fun add(icon: Int, t: String, a: String, n: Int) = b.addAction(Notification.Action.Builder(android.graphics.drawable.Icon.createWithResource(c, icon), tr(t), intent(a, n)).build())
    if (i != null) {
      art?.second?.let(b::setLargeIcon)
      add(R.drawable.ic_previous, "上一章", "previous", 1)
      if (i.playing) add(R.drawable.ic_pause, "暫停", "pause", 2) else add(R.drawable.ic_play, "播放", "play", 3)
      add(R.drawable.ic_next, "下一章", "next", 4)
      add(R.drawable.ic_close, "停止", "stop", 5)
      session?.let { b.setStyle(Notification.MediaStyle().setMediaSession(it.sessionToken).setShowActionsInCompactView(0, 1, 2)) }
    }
    if (Build.VERSION.SDK_INT >= 31) b.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
    return b.build()
  }
  private fun intent(a: String, n: Int) = PendingIntent.getService(App.me, n, Intent(App.me, PlayService::class.java).setAction(a), PendingIntent.FLAG_IMMUTABLE)
}

/** 播放時掛著前景服務，關螢幕、切到別的 App 才不會被系統停掉 */
class PlayService : Service() {
  override fun onBind(i: Intent?): IBinder? = null
  override fun onStartCommand(i: Intent?, flags: Int, id: Int): Int {
    if (i?.action != null) NowPlaying.act(i.action)
    if (!NowPlaying.alive) { if (i?.action == null) front(); stopSelf(); return START_NOT_STICKY }
    if (i?.action == null) front()
    return START_NOT_STICKY
  }
  private fun front() = runCatching { ServiceCompat.startForeground(this, NowPlaying.ID, NowPlaying.notification(), if (Build.VERSION.SDK_INT >= 29) ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK else 0); running = true; me = this }.onFailure { Log.add("背景播放：${it.say}"); stopSelf() }
  override fun onDestroy() { super.onDestroy(); running = false; me = null }
  /** 從最近使用清單滑掉 App：在播就繼續，沒在播就收 */
  override fun onTaskRemoved(i: Intent?) { JsonFile.flushAll() }

  companion object {
    internal var running = false
      private set
    private var me: PlayService? = null
    internal fun start() { runCatching { App.me.startForegroundService(Intent(App.me, PlayService::class.java)) }.onFailure { Log.add("背景播放：${it.say}") } }
    internal fun loosen() { me?.let { ServiceCompat.stopForeground(it, ServiceCompat.STOP_FOREGROUND_DETACH) }; running = false }
  }
}
