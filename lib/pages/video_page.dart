// 影視書源（bookSourceType 4）的播放頁：上方影片、下方選集。
// 支援長按 2 倍速、長按／水平左右拖曳調整進度、畫面比例切換、螢幕鎖定與全螢幕選集。

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';

import '../engine/analyze_url.dart';
import '../engine/cookie_store.dart';
import '../engine/web_book.dart';
import '../models/book.dart';
import '../services/book_cache.dart';
import '../services/debug_log.dart';
import '../services/reading_stats.dart';
import '../store.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'audio_page.dart' show resolveAudioUrl;
import 'change_source_sheet.dart';
import 'download_sheet.dart';
import 'reader_launcher.dart';

class VideoPage extends StatefulWidget {
  final Book book;
  final List<BookChapter> chapters;
  final int index;
  const VideoPage({super.key, required this.book, required this.chapters, required this.index});

  @override
  State<VideoPage> createState() => _VideoPageState();
}

class _VideoPageState extends State<VideoPage> with WidgetsBindingObserver {
  VideoPlayerController? _ctl;
  late int _ci = widget.index;
  bool _loading = false;
  String? _error;
  bool _controls = true;
  bool _locked = false;
  bool _epDrawer = false;
  Timer? _hide;
  Timer? _save;
  Timer? _hintTimer;
  String? _hintText;
  double _speed = 1.0;
  int _fitMode = 0; // 0 = 原始比例, 1 = 鋪滿畫面, 2 = 拉伸填滿
  final _detail = StringBuffer();
  bool _ended = false;
  bool _readyForSave = false;
  int _resumeGuardMs = 0;
  DateTime _resumeGuardUntil = DateTime.fromMillisecondsSinceEpoch(0);

  // 手勢狀態：長按 2x 倍速／左右拖曳調進度
  bool _inLongPress = false;
  bool _longPress2x = false;
  double _gestureStartX = 0;
  Duration _gestureStartPos = Duration.zero;
  Duration? _dragSeekTarget;
  double? _sliderDraggingMs;

  /// 全螢幕頁面不在這個頁面的 build 裡，狀態改變時用它通知
  final _ui = ValueNotifier(0);

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _ui.value++;
  }

  late Book _book = widget.book;
  late List<BookChapter> _chapters = widget.chapters;
  Book get book => _book;

  static const _speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0];
  static const _fitLabels = ['原始比例', '鋪滿畫面', '拉伸填滿'];

  void _showHint(String text) {
    _hintTimer?.cancel();
    setState(() => _hintText = text);
    _hintTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _hintText = null);
    });
  }

  Future<void> _toggleShelf(bool inShelf) async {
    final store = AppStore.instance;
    if (!inShelf) {
      removedInReader.remove(book.bookUrl);
      book.lastReadTime = DateTime.now().millisecondsSinceEpoch;
      await store.addToShelf(book);
      if (mounted) toast(context, '已加入書架');
      return;
    }
    removedInReader.add(book.bookUrl);
    await store.removeFromShelf(book);
    if (mounted) toast(context, '已移出書架');
  }

  Future<void> _changeSource() async {
    final picked = await showChangeSource(context, book);
    if (picked == null || !mounted) return;
    setState(() => _loading = true);
    try {
      final (neu, toc) = await switchSource(book, picked);
      if (!mounted) return;
      _book = neu;
      _chapters = toc;
      toast(context, '已換到 ${neu.originName}');
      await _play(neu.durChapterIndex.clamp(0, toc.length - 1));
    } catch (e) {
      if (mounted) {
        setState(() => _loading = false);
        toast(context, '換源失敗：${friendlyError(e)}');
      }
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ReadingStats.instance.start(book, media: true);
    _play(_ci, resume: _ci == book.durChapterIndex);
    _save = Timer.periodic(const Duration(seconds: 3), (_) => _saveProgress());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive || state == AppLifecycleState.paused) {
      _saveProgress();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    ReadingStats.instance.stop();
    _saveProgress();
    _hide?.cancel();
    _save?.cancel();
    _hintTimer?.cancel();
    _ctl?.removeListener(_onTick);
    _ctl?.dispose();
    _ui.dispose();
    SystemChrome.setPreferredOrientations(const []);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  void _log(String m) {
    _detail.writeln(m);
    DebugLog.add('影片', m);
  }

  void _saveProgress({int? posMs}) {
    final c = _ctl;
    if (!_readyForSave || c == null || !c.value.isInitialized) return;
    var ms = posMs ?? c.value.position.inMilliseconds;
    // iOS AVPlayer 在 seekTo 完成瞬間 position 可能仍為 0，避免把恢復進度洗掉
    if (ms == 0 && _resumeGuardMs > 0 && DateTime.now().isBefore(_resumeGuardUntil)) {
      ms = _resumeGuardMs;
    } else if (ms > 0) {
      _resumeGuardMs = 0;
    }
    book.durChapterIndex = _ci;
    book.durChapterTitle = _chapters[_ci].title;
    book.durChapterPos = ms;
    book.totalChapters = _chapters.length;
    AppStore.instance.saveProgress(book);
  }

  void _onTick() {
    final c = _ctl;
    if (c == null || !mounted) return;
    final v = c.value;
    ReadingStats.instance.setPlaying(v.isPlaying);
    if (v.hasError && _error == null) {
      _log('播放錯誤：${v.errorDescription}');
      setState(() => _error = _friendlyVideoError(v.errorDescription ?? '未知錯誤'));
      return;
    }
    // 播完自動下一集
    if (v.isInitialized && !_ended && v.duration > Duration.zero && v.position >= v.duration - const Duration(milliseconds: 300) && !v.isPlaying) {
      _ended = true;
      ReadingStats.instance.chapter();
      if (_ci + 1 < _chapters.length) {
        _play(_ci + 1);
        return;
      }
    }
    setState(() {});
  }

  String _friendlyVideoError(Object e) {
    final s = '$e';
    if (s.contains('403') || s.contains('-12660') || s.contains('Forbidden')) {
      return '伺服器拒絕存取（HTTP 403），可能是來源站限制地區或 VPN。\n可試試關閉 VPN、切換網路，或按右上角換源。';
    }
    if (s.contains('404') || s.contains('-1100')) {
      return '找不到影片檔案（HTTP 404），連結可能已失效，請重試或換源。';
    }
    if (s.contains('-1009') || s.contains('offline')) {
      return '沒有網路連線，請檢查網路狀態。';
    }
    return friendlyError(e);
  }

  Future<void> _play(int i, {bool resume = false}) async {
    if (!resume) _saveProgress();
    final resumeMs = resume ? book.durChapterPos : 0;
    _readyForSave = false;
    _resumeGuardMs = 0;
    if (!resume) book.durChapterPos = 0;
    final old = _ctl;
    setState(() {
      _ci = i;
      _loading = true;
      _error = null;
      _ctl = null;
      _ended = false;
      _epDrawer = false;
    });
    old?.removeListener(_onTick);
    old?.dispose();
    _detail.clear();
    final ch = _chapters[i];
    try {
      final source = AppStore.instance.sourceOf(book.origin);
      _log('第 ${i + 1} 集：${ch.title}');
      String? raw;
      Object? fetchError;
      if (source != null) {
        try {
          raw = await WebBook(source).getContentRaw(ch, book: book);
        } catch (e) {
          fetchError = e;
          _log('向書源取得內容失敗：$e');
        }
      }
      if (raw == null || raw.trim().isEmpty) raw = await BookCache.getContent(book, ch);
      if (raw == null || raw.trim().isEmpty) throw fetchError ?? Exception(source == null ? '找不到書源' : '書源沒有回傳播放網址');
      _log('書源回傳：${raw.length > 300 ? '${raw.substring(0, 300)}…' : raw}');
      final (uri, headers) = resolveAudioUrl(raw, ch.url.startsWith('http') ? ch.url : (source?.url ?? ''));
      _log('播放網址：$uri');
      BookCache.putContent(book, ch, uri.toString());

      // 組多組標頭自動重試：某些 CDN 要求帶書源 Referer/Cookie，某些 CDN 反而會因為跨站 Referer 回傳 403
      final hFull = {...?source?.headers, ...headers}
        ..removeWhere((k, _) {
          final lk = k.toLowerCase();
          return lk == 'accept' || lk == 'accept-encoding' || lk == 'host';
        });
      final cookie = CookieStore.instance.getCookie(uri.toString());
      if (cookie.isNotEmpty && !hFull.keys.any((k) => k.toLowerCase() == 'cookie')) {
        hFull['Cookie'] = cookie;
      }
      final hNoRef = Map<String, String>.from(hFull)
        ..removeWhere((k, _) => k.toLowerCase() == 'referer' || k.toLowerCase() == 'origin');
      if (!hNoRef.keys.any((k) => k.toLowerCase() == 'user-agent')) {
        hNoRef['User-Agent'] = AnalyzeUrl.defaultUA;
      }

      final attempts = <(String, Map<String, String>)>[
        ('書源標頭', hFull),
        if (hNoRef.length != hFull.length || hFull.isEmpty) ('不帶 Referer', hNoRef),
        if (hFull.isNotEmpty) ('原生直連', const <String, String>{}),
      ];

      VideoPlayerController? readyCtl;
      Object? lastErr;
      final hint = uri.path.toLowerCase().endsWith('.m3u8') ? VideoFormat.hls : null;

      for (final (label, h) in attempts) {
        final candidate = VideoPlayerController.networkUrl(uri, httpHeaders: h, formatHint: hint);
        try {
          await candidate.initialize().timeout(const Duration(seconds: 35));
          if (!mounted || _ci != i) {
            candidate.dispose();
            return;
          }
          _log('$label：初始化成功');
          readyCtl = candidate;
          break;
        } catch (e) {
          lastErr = e;
          _log('$label：失敗 $e');
          candidate.dispose();
          if (!mounted || _ci != i) return;
        }
      }
      if (readyCtl == null) throw lastErr ?? Exception('無法播放');

      final c = readyCtl;
      _log('影片長度 ${c.value.duration}，尺寸 ${c.value.size}');
      var targetMs = resumeMs;
      if (targetMs > 0) {
        final durMs = c.value.duration.inMilliseconds;
        if (durMs > 5000 && targetMs >= durMs - 3000) {
          targetMs = durMs - 3000;
        }
        await c.seekTo(Duration(milliseconds: targetMs));
        _resumeGuardMs = targetMs;
        _resumeGuardUntil = DateTime.now().add(const Duration(seconds: 4));
      }
      await c.setPlaybackSpeed(_speed);
      c.addListener(_onTick);
      _ctl = c;
      _readyForSave = true;
      _saveProgress(posMs: targetMs);
      await c.play();
      _autoHide();
    } catch (e) {
      _log('錯誤：$e');
      _error = _friendlyVideoError(e);
    }
    if (mounted) setState(() => _loading = false);
  }

  void _autoHide() {
    _hide?.cancel();
    _hide = Timer(const Duration(seconds: 4), () {
      if (mounted && (_ctl?.value.isPlaying ?? false) && !_epDrawer && _sliderDraggingMs == null) {
        setState(() => _controls = false);
      }
    });
  }

  void _tap() {
    if (_epDrawer) {
      setState(() => _epDrawer = false);
      return;
    }
    setState(() => _controls = !_controls);
    if (_controls) _autoHide();
  }

  void _seekRelative(int seconds) {
    final c = _ctl;
    if (c == null || !c.value.isInitialized) return;
    final dur = c.value.duration;
    final next = c.value.position + Duration(seconds: seconds);
    final clamped = next < Duration.zero ? Duration.zero : (dur > Duration.zero && next > dur ? dur : next);
    c.seekTo(clamped);
    _saveProgress(posMs: clamped.inMilliseconds);
    _showHint(seconds > 0 ? '快進 $seconds 秒' : '快退 ${-seconds} 秒');
    _autoHide();
  }

  void _setSpeed(double s) {
    setState(() => _speed = s);
    if (!_longPress2x) _ctl?.setPlaybackSpeed(s);
    _showHint('倍速 ${s}x');
  }

  void _cycleFit() {
    setState(() => _fitMode = (_fitMode + 1) % _fitLabels.length);
    _showHint(_fitLabels[_fitMode]);
    _autoHide();
  }

  // ───────────────────────── 手勢：長按 2x / 左右拖曳調進度 ─────────────────────────

  void _onLongPressStart(LongPressStartDetails d) {
    final c = _ctl;
    if (_locked || c == null || !c.value.isInitialized) return;
    _inLongPress = true;
    _gestureStartX = d.globalPosition.dx;
    _gestureStartPos = c.value.position;
    _dragSeekTarget = null;
    _longPress2x = true;
    c.setPlaybackSpeed(2.0);
    setState(() {});
  }

  void _onLongPressMove(LongPressMoveUpdateDetails d, double width) {
    final c = _ctl;
    if (!_inLongPress || _locked || c == null || !c.value.isInitialized) return;
    final dx = d.globalPosition.dx - _gestureStartX;
    if (_dragSeekTarget == null && dx.abs() < 14) return;
    if (_longPress2x) {
      _longPress2x = false;
      c.setPlaybackSpeed(_speed);
    }
    _updateDragSeek(dx, width, c.value.duration);
  }

  void _onLongPressEnd() {
    if (!_inLongPress) return;
    _inLongPress = false;
    final c = _ctl;
    if (c != null && c.value.isInitialized) {
      if (_dragSeekTarget != null) {
        final target = _dragSeekTarget!;
        c.seekTo(target);
        _saveProgress(posMs: target.inMilliseconds);
      }
      if (_longPress2x) {
        c.setPlaybackSpeed(_speed);
      }
    }
    setState(() {
      _longPress2x = false;
      _dragSeekTarget = null;
    });
  }

  void _onHorizontalDragStart(DragStartDetails d) {
    final c = _ctl;
    if (_locked || _epDrawer || c == null || !c.value.isInitialized) return;
    _gestureStartX = d.globalPosition.dx;
    _gestureStartPos = c.value.position;
    _dragSeekTarget = c.value.position;
    setState(() {});
  }

  void _onHorizontalDragUpdate(DragUpdateDetails d, double width) {
    final c = _ctl;
    if (_locked || _epDrawer || c == null || !c.value.isInitialized || _dragSeekTarget == null) return;
    final dx = d.globalPosition.dx - _gestureStartX;
    _updateDragSeek(dx, width, c.value.duration);
  }

  void _onHorizontalDragEnd() {
    final c = _ctl;
    final target = _dragSeekTarget;
    if (c != null && c.value.isInitialized && target != null) {
      c.seekTo(target);
      _saveProgress(posMs: target.inMilliseconds);
    }
    setState(() => _dragSeekTarget = null);
  }

  void _updateDragSeek(double dx, double width, Duration dur) {
    // 橫跨整個畫面約移動 120 秒（2 分鐘），左右拖曳微調精準流暢
    final spanSec = dur.inSeconds > 0 ? math.min(180.0, math.max(60.0, dur.inSeconds * 0.12)) : 120.0;
    final deltaSec = (dx / math.max(width, 200.0) * spanSec).round();
    var target = _gestureStartPos + Duration(seconds: deltaSec);
    if (target < Duration.zero) target = Duration.zero;
    if (dur > Duration.zero && target > dur) target = dur;
    setState(() => _dragSeekTarget = target);
  }

  String _fmt(Duration d) {
    final neg = d.isNegative;
    final abs = neg ? -d : d;
    final m = abs.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = abs.inSeconds.remainder(60).toString().padLeft(2, '0');
    final body = abs.inHours > 0 ? '${abs.inHours}:$m:$s' : '$m:$s';
    return neg ? '-$body' : body;
  }

  Future<void> _fullscreen() async {
    await SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    if (!mounted) return;
    await Navigator.push(
      context,
      PageRouteBuilder(
        opaque: true,
        pageBuilder: (_, __, ___) => Scaffold(
          backgroundColor: Colors.black,
          body: SizedBox.expand(
            child: Builder(builder: (c) => _player(fullscreen: true, onExit: () => Navigator.pop(c))),
          ),
        ),
      ),
    );
    if (!mounted) return;
    _locked = false;
    _epDrawer = false;
    await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    await SystemChrome.setPreferredOrientations(const []);
  }

  Widget _videoLayer(VideoPlayerController c, VideoPlayerValue v) {
    final sz = v.size;
    if (sz.width <= 0 || sz.height <= 0) {
      return Center(child: AspectRatio(aspectRatio: v.aspectRatio, child: VideoPlayer(c)));
    }
    final fit = switch (_fitMode) {
      1 => BoxFit.cover,
      2 => BoxFit.fill,
      _ => BoxFit.contain,
    };
    return SizedBox.expand(
      child: ClipRect(
        child: FittedBox(
          fit: fit,
          child: SizedBox(width: sz.width, height: sz.height, child: VideoPlayer(c)),
        ),
      ),
    );
  }

  Widget _player({bool fullscreen = false, VoidCallback? onExit}) {
    return ValueListenableBuilder(
      valueListenable: _ui,
      builder: (context, _, __) => ListenableBuilder(
        listenable: _ctl ?? _ui,
        builder: (context, _) => _playerBody(context, fullscreen, onExit),
      ),
    );
  }

  Widget _playerBody(BuildContext context, bool fullscreen, VoidCallback? onExit) {
    final c = _ctl;
    final ready = c != null && c.value.isInitialized;
    final v = c?.value;

    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth;
      final durMs = (v?.duration.inMilliseconds ?? 0).toDouble().clamp(1.0, double.infinity);
      final curPos = _dragSeekTarget ??
          (_sliderDraggingMs != null ? Duration(milliseconds: _sliderDraggingMs!.round()) : (v?.position ?? Duration.zero));
      final curMs = curPos.inMilliseconds.toDouble().clamp(0.0, durMs);

      return Container(
        width: double.infinity,
        height: double.infinity,
        color: Colors.black,
        child: Stack(alignment: Alignment.center, children: [
          // 影片與手勢層放在控制列下方：避免點擊控制列按鈕（快進／暫停／全螢幕）被外層 onDoubleTap 延遲 300ms 或連點誤觸暫停
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _tap,
              onDoubleTap: _locked || !ready
                  ? null
                  : () {
                      if (v!.isPlaying) {
                        c.pause();
                        _saveProgress();
                      } else {
                        c.play();
                      }
                      _autoHide();
                    },
              onLongPressStart: _onLongPressStart,
              onLongPressMoveUpdate: (d) => _onLongPressMove(d, w),
              onLongPressEnd: (_) => _onLongPressEnd(),
              onLongPressCancel: _onLongPressEnd,
              onHorizontalDragStart: _onHorizontalDragStart,
              onHorizontalDragUpdate: (d) => _onHorizontalDragUpdate(d, w),
              onHorizontalDragEnd: (_) => _onHorizontalDragEnd(),
              onHorizontalDragCancel: () => setState(() => _dragSeekTarget = null),
              child: ready ? _videoLayer(c, v!) : const SizedBox.expand(),
            ),
          ),
          if (_loading || (ready && v!.isBuffering))
            const IgnorePointer(child: CircularProgressIndicator(color: Colors.white)),
          if (_error != null && !ready)
            Padding(
              padding: const EdgeInsets.all(20),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70, fontSize: 13, height: 1.5)),
                const SizedBox(height: 10),
                Row(mainAxisSize: MainAxisSize.min, children: [
                  TextButton(onPressed: () => _play(_ci, resume: true), child: const Text('重試')),
                  TextButton(onPressed: _showDetail, child: const Text('詳細資訊')),
                ]),
              ]),
            ),

          // 長按 2 倍速膠囊提示
          if (_longPress2x)
            Positioned(
              top: fullscreen ? 24 : 12,
              child: IgnorePointer(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                  decoration: BoxDecoration(color: Colors.black87, borderRadius: BorderRadius.circular(20)),
                  child: const Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.fast_forward_rounded, color: Colors.white, size: 18),
                    SizedBox(width: 6),
                    Text('2.0x 倍速播放中', style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600)),
                  ]),
                ),
              ),
            ),

          // 左右拖曳調整進度膠囊提示
          if (_dragSeekTarget != null && ready)
            IgnorePointer(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                decoration: BoxDecoration(color: Colors.black87, borderRadius: BorderRadius.circular(14)),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(
                    '${_fmt(_dragSeekTarget!)} / ${_fmt(v!.duration)}',
                    style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 2),
                  Builder(builder: (_) {
                    final diff = _dragSeekTarget! - _gestureStartPos;
                    final sign = diff.isNegative ? '' : '+';
                    return Text(
                      '$sign${_fmt(diff)}',
                      style: TextStyle(color: Colors.white.withValues(alpha: 0.8), fontSize: 13),
                    );
                  }),
                ]),
              ),
            ),

          // 短暫功能提示（倍速、畫面比例、快進／快退）
          if (_hintText != null && _dragSeekTarget == null && !_longPress2x)
            IgnorePointer(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                decoration: BoxDecoration(color: Colors.black87, borderRadius: BorderRadius.circular(18)),
                child: Text(_hintText!, style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600)),
              ),
            ),

            // 鎖定狀態：只顯示左側解鎖按鈕
            if (_controls && ready && _locked)
              Positioned(
                left: 16,
                child: SafeArea(
                  child: IconButton.filled(
                    style: IconButton.styleFrom(backgroundColor: Colors.black54, foregroundColor: Colors.white),
                    tooltip: '解除鎖定',
                    icon: const Icon(Icons.lock_outline),
                    onPressed: () {
                      setState(() => _locked = false);
                      _autoHide();
                    },
                  ),
                ),
              ),

            // 完整控制列（參考圖樣式：上方漸層列＋下方兩排控制列）
            if (_controls && ready && !_locked) ...[
              // 上方漸層工具列（全螢幕顯示完整片名與右側工具）
              if (fullscreen)
                Positioned(
                  left: 0,
                  right: 0,
                  top: 0,
                  child: Container(
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Colors.black87, Colors.transparent],
                      ),
                    ),
                    child: SafeArea(
                      bottom: false,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        child: Row(children: [
                          IconButton(
                            color: Colors.white,
                            tooltip: '退出全螢幕',
                            icon: const Icon(Icons.close, size: 26),
                            onPressed: onExit,
                          ),
                          Expanded(
                            child: Text(
                              '${book.name} · ${_chapters[_ci].title}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w600),
                            ),
                          ),
                          IconButton(
                            color: Colors.white,
                            tooltip: _fitLabels[_fitMode],
                            icon: const Icon(Icons.aspect_ratio_outlined),
                            onPressed: _cycleFit,
                          ),
                          IconButton(
                            color: Colors.white,
                            tooltip: '鎖定螢幕',
                            icon: const Icon(Icons.lock_open_outlined),
                            onPressed: () {
                              setState(() => _locked = true);
                              _autoHide();
                            },
                          ),
                          if (_chapters.length > 1)
                            IconButton(
                              color: Colors.white,
                              tooltip: '選集',
                              icon: const Icon(Icons.video_library_outlined),
                              onPressed: () => setState(() => _epDrawer = !_epDrawer),
                            ),
                        ]),
                      ),
                    ),
                  ),
                ),

              // 下方漸層控制列：第一排進度條、第二排播放／快退／快進／倍速／全螢幕
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Container(
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.bottomCenter,
                      end: Alignment.topCenter,
                      colors: [Colors.black87, Colors.transparent],
                    ),
                  ),
                  child: SafeArea(
                    top: false,
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(fullscreen ? 16 : 8, 10, fullscreen ? 16 : 8, fullscreen ? 8 : 2),
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Row(children: [
                          Text(_fmt(curPos), style: const TextStyle(color: Colors.white, fontSize: 12)),
                          Expanded(
                            child: SliderTheme(
                              data: SliderTheme.of(context).copyWith(
                                trackHeight: 2.5,
                                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                                overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
                                activeTrackColor: Colors.white,
                                inactiveTrackColor: Colors.white24,
                                thumbColor: Colors.white,
                              ),
                              child: Slider(
                                max: durMs,
                                value: curMs,
                                onChanged: (x) {
                                  setState(() => _sliderDraggingMs = x);
                                  c.seekTo(Duration(milliseconds: x.round()));
                                  _autoHide();
                                },
                                onChangeEnd: (x) {
                                  setState(() => _sliderDraggingMs = null);
                                  _saveProgress(posMs: x.round());
                                  _autoHide();
                                },
                              ),
                            ),
                          ),
                          Text(_fmt(v!.duration), style: const TextStyle(color: Colors.white, fontSize: 12)),
                        ]),
                        Row(children: [
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            color: Colors.white,
                            iconSize: 28,
                            icon: Icon(v.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded),
                            onPressed: () {
                              if (v.isPlaying) {
                                c.pause();
                                _saveProgress();
                              } else {
                                c.play();
                              }
                              _autoHide();
                            },
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            color: Colors.white,
                            tooltip: '快退 10 秒',
                            icon: const Icon(Icons.replay_10, size: 22),
                            onPressed: () => _seekRelative(-10),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            color: Colors.white,
                            tooltip: '快進 10 秒',
                            icon: const Icon(Icons.forward_10, size: 22),
                            onPressed: () => _seekRelative(10),
                          ),
                          if (_ci + 1 < _chapters.length)
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              color: Colors.white,
                              tooltip: '下一集',
                              icon: const Icon(Icons.skip_next_rounded, size: 24),
                              onPressed: () => _play(_ci + 1),
                            ),
                          const Spacer(),
                          PopupMenuButton<double>(
                            tooltip: '倍速',
                            initialValue: _speed,
                            onSelected: _setSpeed,
                            itemBuilder: (_) => [for (final s in _speeds) PopupMenuItem(value: s, child: Text('${s}x'))],
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                              child: Text(
                                _speed == 1.0 ? '倍速' : '${_speed}x',
                                style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600),
                              ),
                            ),
                          ),
                          if (!fullscreen)
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              color: Colors.white,
                              tooltip: _fitLabels[_fitMode],
                              icon: const Icon(Icons.aspect_ratio_outlined, size: 20),
                              onPressed: _cycleFit,
                            ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            color: Colors.white,
                            icon: Icon(fullscreen ? Icons.fullscreen_exit : Icons.fullscreen),
                            onPressed: fullscreen ? onExit : _fullscreen,
                          ),
                        ]),
                      ]),
                    ),
                  ),
                ),
              ),
            ],

            // 全螢幕右側選集抽屜
            if (fullscreen && _epDrawer)
              Positioned(
                top: 0,
                bottom: 0,
                right: 0,
                width: math.min(300, w * 0.42),
                child: Material(
                  color: Colors.black.withValues(alpha: 0.86),
                  child: SafeArea(
                    left: false,
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
                        child: Row(children: [
                          Text('選集（共 ${_chapters.length} 集）',
                              style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w600)),
                          const Spacer(),
                          IconButton(
                            color: Colors.white70,
                            icon: const Icon(Icons.close, size: 20),
                            onPressed: () => setState(() => _epDrawer = false),
                          ),
                        ]),
                      ),
                      const Divider(height: 1, color: Colors.white12),
                      Expanded(
                        child: ListView.builder(
                          padding: const EdgeInsets.all(12),
                          itemCount: _chapters.length,
                          itemBuilder: (_, i) {
                            final sel = i == _ci;
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Material(
                                color: sel ? Colors.white24 : Colors.white10,
                                borderRadius: BorderRadius.circular(8),
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(8),
                                  onTap: sel ? null : () => _play(i),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                    child: Text(
                                      _chapters[i].title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: sel ? Colors.white : Colors.white70,
                                        fontWeight: sel ? FontWeight.w700 : null,
                                        fontSize: 13,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ]),
                  ),
                ),
              ),
          ]),
        );
      });
  }

  void _showDetail() {
    final text = _detail.toString();
    showDialog<void>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('詳細資訊'),
        content: SingleChildScrollView(child: SelectableText(text, style: const TextStyle(fontSize: 12))),
        actions: [
          TextButton(onPressed: () => Clipboard.setData(ClipboardData(text: text)), child: const Text('複製')),
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('關閉')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final chapters = _chapters;
    return Scaffold(
      appBar: AppBar(title: Text(book.name), actions: [
        ListenableBuilder(
          listenable: AppStore.instance,
          builder: (_, __) {
            final inShelf = AppStore.instance.inShelf(book);
            return IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: inShelf ? '移出書架' : '加入書架',
              icon: Icon(inShelf ? Icons.library_add_check : Icons.library_add_outlined, color: inShelf ? cs.primary : null),
              onPressed: () => _toggleShelf(inShelf),
            );
          },
        ),
        ValueListenableBuilder(
          valueListenable: CacheDownloader.instance.progress,
          builder: (_, p, __) {
            final v = p[book.bookUrl];
            return IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: v == null ? '下載章節' : '下載中 ${v.$1}/${v.$2}',
              icon: v == null
                  ? const Icon(Icons.download_outlined)
                  : SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2.5, value: v.$2 == 0 ? null : v.$1 / v.$2)),
              onPressed: () => showDownloadSheet(context, book, _chapters, from: _ci),
            );
          },
        ),
        IconButton(
          visualDensity: VisualDensity.compact,
          tooltip: '換源',
          icon: const Icon(Icons.swap_horiz),
          onPressed: _changeSource,
        ),
      ]),
      body: Column(children: [
        SizedBox(
          width: double.infinity,
          height: (MediaQuery.of(context).size.width * 9 / 16).clamp(0, MediaQuery.of(context).size.height * 0.45),
          child: _player(),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 8, 4),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(chapters[_ci].title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                Text('${book.originName}・共 ${chapters.length} 集', style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
              ]),
            ),
            PopupMenuButton<double>(
              tooltip: '倍速',
              initialValue: _speed,
              onSelected: _setSpeed,
              itemBuilder: (_) => [for (final s in _speeds) PopupMenuItem(value: s, child: Text('${s}x'))],
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Row(children: [const Icon(Icons.speed, size: 20), const SizedBox(width: 4), Text('${_speed}x')]),
              ),
            ),
            IconButton(
              tooltip: '下一集',
              onPressed: _ci + 1 < chapters.length ? () => _play(_ci + 1) : null,
              icon: const Icon(Icons.skip_next),
            ),
          ]),
        ),
        const Divider(height: 16),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Align(alignment: Alignment.centerLeft, child: Text('選集', style: TextStyle(fontWeight: FontWeight.w600, color: cs.onSurfaceVariant))),
        ),
        Expanded(
          child: GridView.builder(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 110, mainAxisExtent: 44, crossAxisSpacing: 8, mainAxisSpacing: 8),
            itemCount: chapters.length,
            itemBuilder: (_, i) {
              final sel = i == _ci;
              return Material(
                color: sel ? cs.primaryContainer : cs.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(10),
                child: InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: sel ? null : () => _play(i),
                  child: Center(
                    child: Text(chapters[i].title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13, color: sel ? cs.onPrimaryContainer : cs.onSurface, fontWeight: sel ? FontWeight.w600 : null)),
                  ),
                ),
              );
            },
          ),
        ),
      ]),
    );
  }
}
