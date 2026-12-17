// 影視書源（bookSourceType 4）的播放頁：上方影片、下方選集。

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';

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
  Timer? _hide;
  Timer? _save;
  double _speed = 1.0;
  final _detail = StringBuffer();
  bool _ended = false;
  bool _readyForSave = false;
  int _resumeGuardMs = 0;
  DateTime _resumeGuardUntil = DateTime.fromMillisecondsSinceEpoch(0);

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
      setState(() => _error = '播放失敗：${v.errorDescription}');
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
      final h = {...?source?.headers, ...headers}..remove('Accept');
      final c = VideoPlayerController.networkUrl(uri, httpHeaders: h,
          formatHint: uri.path.endsWith('.m3u8') ? VideoFormat.hls : null);
      await c.initialize().timeout(const Duration(seconds: 40));
      if (!mounted || _ci != i) {
        c.dispose();
        return;
      }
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
      _error = '$e'.replaceFirst('Exception: ', '').replaceFirst('FormatException: ', '');
    }
    if (mounted) setState(() => _loading = false);
  }

  void _autoHide() {
    _hide?.cancel();
    _hide = Timer(const Duration(seconds: 3), () {
      if (mounted && (_ctl?.value.isPlaying ?? false)) setState(() => _controls = false);
    });
  }

  void _tap() {
    setState(() => _controls = !_controls);
    if (_controls) _autoHide();
  }

  String _fmt(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return d.inHours > 0 ? '${d.inHours}:$m:$s' : '$m:$s';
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
          body: Builder(builder: (c) => _player(fullscreen: true, onExit: () => Navigator.pop(c))),
        ),
      ),
    );
    await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    await SystemChrome.setPreferredOrientations(const []);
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
    {
      {
        final v = c?.value;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _tap,
          onDoubleTap: () => v?.isPlaying == true ? c!.pause() : c?.play(),
          child: Container(
            color: Colors.black,
            child: Stack(alignment: Alignment.center, children: [
              if (ready) Center(child: AspectRatio(aspectRatio: v!.aspectRatio, child: VideoPlayer(c))),
              if (_loading || (ready && v!.isBuffering)) const CircularProgressIndicator(color: Colors.white),
              if (_error != null && !ready)
                Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70, fontSize: 13)),
                    const SizedBox(height: 8),
                    Row(mainAxisSize: MainAxisSize.min, children: [
                      TextButton(onPressed: () => _play(_ci), child: const Text('重試')),
                      TextButton(onPressed: _showDetail, child: const Text('詳細資訊')),
                    ]),
                  ]),
                ),
              if (_controls && ready) ...[
                Positioned.fill(child: IgnorePointer(child: Container(color: Colors.black26))),
                IconButton(
                  iconSize: 56,
                  color: Colors.white,
                  icon: Icon(v!.isPlaying ? Icons.pause_circle_filled : Icons.play_circle_fill),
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
                Positioned(
                  left: 8,
                  right: 8,
                  bottom: 0,
                  child: Row(children: [
                    Text(_fmt(v.position), style: const TextStyle(color: Colors.white, fontSize: 12)),
                    Expanded(
                      child: SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          trackHeight: 2,
                          thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                          activeTrackColor: Colors.white,
                          inactiveTrackColor: Colors.white24,
                          thumbColor: Colors.white,
                        ),
                        child: Slider(
                          max: v.duration.inMilliseconds.toDouble().clamp(1, double.infinity),
                          value: v.position.inMilliseconds.toDouble().clamp(0, v.duration.inMilliseconds.toDouble().clamp(1, double.infinity)),
                          onChanged: (x) {
                            c.seekTo(Duration(milliseconds: x.round()));
                            _autoHide();
                          },
                          onChangeEnd: (x) => _saveProgress(posMs: x.round()),
                        ),
                      ),
                    ),
                    Text(_fmt(v.duration), style: const TextStyle(color: Colors.white, fontSize: 12)),
                    IconButton(
                      color: Colors.white,
                      icon: Icon(fullscreen ? Icons.fullscreen_exit : Icons.fullscreen),
                      onPressed: fullscreen ? onExit : _fullscreen,
                    ),
                  ]),
                ),
                if (fullscreen)
                  Positioned(
                    left: 8,
                    top: 8,
                    child: IconButton(color: Colors.white, icon: const Icon(Icons.arrow_back), onPressed: onExit),
                  ),
              ],
            ]),
          ),
        );
      }
    }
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
              onSelected: (s) {
                setState(() => _speed = s);
                _ctl?.setPlaybackSpeed(s);
              },
              itemBuilder: (_) => [for (final s in [0.75, 1.0, 1.25, 1.5, 2.0]) PopupMenuItem(value: s, child: Text('${s}x'))],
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
