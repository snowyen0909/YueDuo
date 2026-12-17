import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../aidoku/runtime.dart' show AidokuRuntime;
import '../engine/analyze_url.dart';
import '../engine/cookie_store.dart';
import '../engine/js_engine.dart';
import '../services/debug_log.dart';
import '../services/reading_stats.dart';

import 'package:just_audio/just_audio.dart';

import '../engine/web_book.dart';
import '../models/book.dart';
import '../services/book_cache.dart';
import '../store.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'change_source_sheet.dart';
import 'download_sheet.dart';
import 'reader_launcher.dart';

/// 從書源正文規則的結果找出音訊網址（支援閱讀的「網址,{選項}」寫法、相對網址、夾在文字或 HTML 裡的網址）
(Uri, Map<String, String>) resolveAudioUrl(String raw, String base) {
  var text = raw.trim();
  final headers = <String, String>{};
  // 先找完整的 http(s) 網址
  final m = RegExp(r'''https?://[^\s"'<>]+''').firstMatch(text);
  String url;
  if (m != null) {
    url = m.group(0)!;
    // 後面緊接的 ,{...} 選項（閱讀的網址寫法）
    String? opt;
    final cut = url.indexOf(',{');
    final optAt = cut >= 0 ? m.start + cut : (text.startsWith(',{', m.end) ? m.end : -1);
    if (cut >= 0) url = url.substring(0, cut);
    if (optAt >= 0) {
      final close = text.lastIndexOf('}');
      if (close > optAt) opt = text.substring(optAt + 1, close + 1);
    }
    if (opt != null) {
      try {
        final j = jsonDecode(opt.replaceAll("'", '"'));
        final hs = j is Map ? j['headers'] : null;
        if (hs is Map) hs.forEach((k, v) => headers['$k'] = '$v');
        if (hs is String) {
          final hm = jsonDecode(hs);
          if (hm is Map) hm.forEach((k, v) => headers['$k'] = '$v');
        }
      } catch (_) {}
    }
    url = url.replaceAll(RegExp(r'[，。,;；)）\]]+$'), '');
    url = url.replaceAll('&amp;', '&');
  } else {
    url = text.split('\n').map((l) => l.trim()).firstWhere((l) => l.isNotEmpty, orElse: () => '');
    final c = url.indexOf(',{');
    if (c > 0) url = url.substring(0, c);
    if (url.startsWith('//')) {
      url = 'https:$url';
    } else if (url.startsWith('/') && base.startsWith('http')) {
      url = Uri.parse(base).resolve(url).toString();
    }
  }
  final uri = Uri.tryParse(url);
  if (uri == null || !(uri.scheme == 'http' || uri.scheme == 'https')) {
    final shown = text.length > 80 ? '${text.substring(0, 80)}…' : text;
    throw FormatException('書源回傳的不是音訊網址：$shown');
  }
  return (uri, headers);
}

String friendlyAudioError(Object e) {
  final s = '$e';
  if (s.contains('拒絕了這支手機')) return s.replaceFirst('Exception: ', '');
  if (s.contains('-1100') || s.contains('404') || s.contains('not found')) {
    return '找不到音訊檔（網址可能已過期或被書源擋下）。按播放鍵會重新取得網址再試一次。\n$s';
  }
  if (s.contains('-1009') || s.contains('offline')) return '沒有網路連線';
  return s.replaceFirst('Exception: ', '').replaceFirst('FormatException: ', '');
}

/// 有聲書播放器（書源類型 1：正文規則回傳音訊網址）
class AudioPage extends StatefulWidget {
  final Book book;
  final List<BookChapter> chapters;
  final int index;
  const AudioPage({super.key, required this.book, required this.chapters, required this.index});

  @override
  State<AudioPage> createState() => _AudioPageState();
}

class _AudioPageState extends State<AudioPage> with WidgetsBindingObserver {
  final _player = AudioPlayer();
  late int _ci = widget.index;
  String? _error;
  bool _loading = false;
  double _speed = 1.0;
  bool _readyForSave = false;
  int _lastSavedSec = -1;
  double? _draggingMs;
  final _subs = <StreamSubscription>[];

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

  void _saveProgress({int? posMs}) {
    if (!_readyForSave || _ci < 0 || _ci >= _chapters.length) return;
    final ms = posMs ?? _player.position.inMilliseconds;
    book.durChapterIndex = _ci;
    book.durChapterTitle = _chapters[_ci].title;
    book.durChapterPos = ms;
    book.totalChapters = _chapters.length;
    AppStore.instance.saveProgress(book);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ReadingStats.instance.start(book, media: true);
    _subs.add(_player.playingStream.listen((playing) {
      ReadingStats.instance.setPlaying(playing);
      if (!playing) _saveProgress();
    }));
    _subs.add(_player.playerStateStream.listen((s) {
      if (s.processingState == ProcessingState.completed && _ci + 1 < _chapters.length) {
        ReadingStats.instance.chapter();
        _play(_ci + 1);
      }
      if (mounted) setState(() {});
    }));
    _subs.add(_player.positionStream.listen((p) {
      if (!_readyForSave) return;
      final sec = p.inSeconds;
      if (sec != _lastSavedSec && sec % 3 == 0) {
        _lastSavedSec = sec;
        _saveProgress(posMs: p.inMilliseconds);
      }
    }));
    _subs.add(_player.playbackEventStream.listen((_) {}, onError: (Object e) {
      _log('播放中錯誤：$e');
      if (mounted) setState(() => _error = friendlyAudioError(e));
    }));
    _subs.add(_player.durationStream.listen((_) {
      if (mounted) setState(() {});
    }));
    _subs.add(_player.processingStateStream.listen((st) => DebugLog.add('聽書', '播放器狀態：${st.name}')));
    _play(_ci, resume: _ci == book.durChapterIndex);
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
    for (final s in _subs) {
      s.cancel();
    }
    _saveProgress();
    _player.dispose();
    super.dispose();
  }

  final _detail = StringBuffer();
  double? _download; // 下載進度（直接串流失敗時改成先下載）

  void _log(String m) {
    _detail.writeln(m);
    DebugLog.add('聽書', m);
  }

  http.Client get _netClient => AidokuRuntime.nativeClient ?? AnalyzeUrl.client;

  /// 全部播放方式都失敗時才用來診斷連線狀態（避免在開播前誤攔可播放的一次性或無 Range 串流）
  Future<int?> _probe(Uri uri, Map<String, String> h) async {
    try {
      final req = http.Request('GET', uri)..headers.addAll({...h, 'Range': 'bytes=0-1'});
      final resp = await _netClient.send(req).timeout(const Duration(seconds: 15));
      _log('測試連線：HTTP ${resp.statusCode}，${resp.headers['content-type'] ?? '?'}，${resp.headers['content-range'] ?? resp.headers['content-length'] ?? ''}');
      resp.stream.listen(null).cancel().ignore();
      return resp.statusCode;
    } catch (e) {
      _log('測試連線失敗：$e');
      return null;
    }
  }

  /// 直接串流不行時：用 iOS 系統網路層（帶書源的標頭與 Cookie）下載整個檔案再播
  Future<String> _downloadTo(Uri uri, Map<String, String> h, int ci, {bool showProgress = true}) async {
    final dir = await getTemporaryDirectory();
    var ext = RegExp(r'\.(mp3|m4a|m4s|aac|mp4|ogg|opus|flac|wav)$', caseSensitive: false).firstMatch(uri.path)?.group(1)?.toLowerCase() ?? 'mp3';
    if (ext == 'm4s' || ext == 'mp4') ext = 'm4a'; // B 站的 .m4s 是 MP4 容器的音訊
    final f = File('${dir.path}/audiobook_${book.bookUrl.hashCode}_$ci.$ext');
    if (await f.exists() && await f.length() > 1024) return f.path;
    var resp = await _netClient.send(http.Request('GET', uri)..headers.addAll(h)).timeout(const Duration(seconds: 30));
    if (resp.statusCode >= 400 && h.isNotEmpty) {
      resp.stream.listen(null).cancel().ignore();
      resp = await _netClient.send(http.Request('GET', uri)).timeout(const Duration(seconds: 30));
    }
    if (resp.statusCode >= 400) throw Exception('下載失敗：HTTP ${resp.statusCode}');
    final total = resp.contentLength ?? 0;
    final tmp = File('${f.path}.part');
    final sink = tmp.openWrite();
    var got = 0;
    await for (final chunk in resp.stream) {
      sink.add(chunk);
      got += chunk.length;
      if (showProgress && mounted && total > 0) setState(() => _download = got / total);
      if (!mounted || _ci != ci) {
        await sink.close();
        throw Exception('已切換章節');
      }
    }
    await sink.close();
    await tmp.rename(f.path);
    _log('下載完成：${(got / 1024 / 1024).toStringAsFixed(1)} MB');
    return f.path;
  }

  Future<void> _play(int i, {bool resume = false}) async {
    if (!resume) _saveProgress();
    final resumeMs = resume ? book.durChapterPos : 0;
    _readyForSave = false;
    _lastSavedSec = -1;
    if (!resume) book.durChapterPos = 0;
    setState(() {
      _ci = i;
      _loading = true;
      _error = null;
      _download = null;
    });
    _detail.clear();
    final ch = _chapters[i];
    try {
      final source = AppStore.instance.sourceOf(book.origin);
      _log('第 ${i + 1} 章：${ch.title}');
      // 音訊網址常常有時效（簽名過期就 404），所以每次都重新向書源要；失敗才用上次存的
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
      if (raw == null || raw.trim().isEmpty) {
        final recent = JsEngine.instance.logs;
        if (recent.isNotEmpty) {
          for (final line in recent.skip(recent.length > 6 ? recent.length - 6 : 0)) {
            _log('JS：$line');
          }
        }
        throw fetchError ?? Exception(source == null ? '找不到書源' : '沒有取得音訊網址');
      }
      _log('書源回傳：${raw.length > 300 ? '${raw.substring(0, 300)}…' : raw}');
      final (uri, headers) = resolveAudioUrl(raw, ch.url.startsWith('http') ? ch.url : (source?.url ?? ''));
      _log('音訊網址：$uri');
      BookCache.putContent(book, ch, uri.toString());
      final extra = {...?source?.headers, ...headers};
      final cookie = CookieStore.instance.getCookie(uri.toString());
      if (cookie.isNotEmpty) extra['Cookie'] = cookie;
      final full = {'User-Agent': AnalyzeUrl.defaultUA, ...extra};
      // 直接交給系統播放器（AVPlayer）嘗試播放，不再用 Range: bytes=0-1 提前攔截：
      // 某些音訊 CDN（例如番茄聽書）不支援小範圍探測或只允許系統原生網路層直連
      final attempts = <(String, Future<void> Function())>[
        if (extra.isEmpty) ('直接串流', () => _player.setAudioSource(AudioSource.uri(uri))),
        ('帶標頭串流', () => _player.setAudioSource(AudioSource.uri(uri, headers: full))),
        if (extra.isNotEmpty) ('直接串流', () => _player.setAudioSource(AudioSource.uri(uri))),
        ('下載後播放', () async => _player.setFilePath(await _downloadTo(uri, full, i))),
      ];
      Object? last;
      var ok = false;
      var usedFile = false;
      for (final (name, run) in attempts) {
        try {
          await run().timeout(name == '下載後播放' ? const Duration(minutes: 5) : const Duration(seconds: 25));
          _log('$name：成功');
          ok = true;
          usedFile = name == '下載後播放';
          break;
        } catch (e) {
          last = e;
          _log('$name：失敗 $e');
          if (!mounted || _ci != i) return;
        }
      }
      if (!ok) {
        final status = await _probe(uri, full) ?? await _probe(uri, const {});
        if (status == 404 || status == 403) {
          throw Exception('音訊伺服器拒絕了這支手機的連線（HTTP $status）。'
              '網址本身是有效的，多半是伺服器依所在地區或網路擋下。可以試試切換 Wi-Fi／行動網路。');
        }
        throw last ?? Exception('無法播放');
      }
      var targetMs = resumeMs;
      if (targetMs > 0) {
        final durMs = _player.duration?.inMilliseconds ?? 0;
        if (durMs > 3000 && targetMs >= durMs - 2000) {
          targetMs = durMs - 2000;
        }
        await _player.seek(Duration(milliseconds: targetMs));
      }
      await _player.setSpeed(_speed);
      _readyForSave = true;
      _lastSavedSec = targetMs ~/ 1000;
      _saveProgress(posMs: targetMs);
      _player.play();
      // iOS AVPlayer 對部分沒有 Content-Length 的串流回報總長 00:00 且無法拖動進度條：
      // 播起來後若仍沒有總長，背景下載為本機暫存檔並無縫切換，就能顯示真實總長度與拖曳進度
      if (!usedFile) {
        _upgradeStreamDuration(uri, full, i);
      }
    } catch (e) {
      _log('錯誤：$e');
      _error = friendlyAudioError(e);
    }
    if (mounted) {
      setState(() {
        _loading = false;
        _download = null;
      });
    }
  }

  /// 串流成功但 iOS 未取得總時長（進度條卡 00:00）時，背景下載完無縫切成本機播放以取得總長度
  Future<void> _upgradeStreamDuration(Uri uri, Map<String, String> headers, int ci) async {
    final startedAt = DateTime.now();
    await Future<void>.delayed(const Duration(seconds: 2));
    if (!mounted || _ci != ci) return;
    final curDur = _player.duration;
    if (curDur != null && curDur.inSeconds > 0) return;
    _log('串流未提供總時長，背景快取以啟用進度條');
    try {
      final path = await _downloadTo(uri, headers, ci, showProgress: false);
      if (!mounted || _ci != ci) return;
      final nowDur = _player.duration;
      if (nowDur != null && nowDur.inSeconds > 0) return;
      final wasPlaying = _player.playing;
      final curPos = _player.position > Duration.zero
          ? _player.position
          : DateTime.now().difference(startedAt);
      final newDur = await _player.setFilePath(path);
      if (!mounted || _ci != ci) return;
      final seekTo = (newDur != null && curPos > newDur - const Duration(seconds: 1))
          ? Duration.zero
          : curPos;
      if (seekTo > Duration.zero) await _player.seek(seekTo);
      await _player.setSpeed(_speed);
      if (wasPlaying) _player.play();
      if (mounted) setState(() => _download = null);
    } catch (e) {
      _log('背景快取略過：$e');
      if (mounted) setState(() => _download = null);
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
          TextButton(
            onPressed: () => Clipboard.setData(ClipboardData(text: text)),
            child: const Text('複製'),
          ),
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('關閉')),
        ],
      ),
    );
  }

  String _fmt(Duration? d) {
    if (d == null) return '--:--';
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return d.inHours > 0 ? '${d.inHours}:$m:$s' : '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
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
        IconButton(
          visualDensity: VisualDensity.compact,
          tooltip: '聽書紀錄',
          icon: const Icon(Icons.receipt_long_outlined),
          onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const DebugLogPage())),
        ),
      ]),
      body: SafeArea(
        child: Column(children: [
          const SizedBox(height: 24),
          BookCover(book: book, width: 180, radius: 16),
          const SizedBox(height: 24),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            child: Text(_chapters[_ci].title, style: t.titleLarge, textAlign: TextAlign.center, maxLines: 2),
          ),
          const SizedBox(height: 4),
          Text(book.author, style: TextStyle(color: cs.onSurfaceVariant)),
          if (_error != null) ...[
            Padding(padding: const EdgeInsets.fromLTRB(16, 16, 16, 0), child: Text(_error!, style: TextStyle(color: cs.error))),
            TextButton.icon(onPressed: _showDetail, icon: const Icon(Icons.info_outline, size: 18), label: const Text('詳細資訊')),
          ],
          if (_download != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 12),
              child: Column(children: [
                LinearProgressIndicator(value: _download),
                const SizedBox(height: 4),
                Text('串流失敗，改為下載後播放 ${(_download! * 100).round()}%', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
              ]),
            ),
          const Spacer(),
          StreamBuilder<Duration>(
            stream: _player.positionStream,
            builder: (_, snap) {
              final rawPos = snap.data ?? _player.position;
              final pos = _draggingMs != null ? Duration(milliseconds: _draggingMs!.round()) : rawPos;
              final dur = _player.duration;
              final hasDur = dur != null && dur.inMilliseconds > 0;
              final maxMs = hasDur ? dur.inMilliseconds.toDouble() : 1.0;
              final valMs = hasDur ? pos.inMilliseconds.clamp(0, dur.inMilliseconds).toDouble() : 0.0;
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Column(children: [
                  Slider(
                    value: valMs,
                    max: maxMs,
                    onChanged: hasDur ? (v) => setState(() => _draggingMs = v) : null,
                    onChangeEnd: hasDur
                        ? (v) {
                            setState(() => _draggingMs = null);
                            _player.seek(Duration(milliseconds: v.round()));
                            _saveProgress(posMs: v.round());
                          }
                        : null,
                  ),
                  Row(children: [Text(_fmt(pos)), const Spacer(), Text(hasDur ? _fmt(dur) : '--:--')]),
                ]),
              );
            },
          ),
          Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
            IconButton(iconSize: 32, icon: const Icon(Icons.skip_previous_rounded), onPressed: _ci > 0 ? () => _play(_ci - 1) : null),
            IconButton(
              iconSize: 32,
              icon: const Icon(Icons.replay_10),
              onPressed: () {
                final to = _player.position - const Duration(seconds: 10);
                final clamped = to.isNegative ? Duration.zero : to;
                _player.seek(clamped);
                _saveProgress(posMs: clamped.inMilliseconds);
              },
            ),
            _loading
                ? const SizedBox(width: 72, height: 72, child: Padding(padding: EdgeInsets.all(18), child: CircularProgressIndicator()))
                : IconButton.filled(
                    iconSize: 44,
                    icon: Icon(_player.playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
                    onPressed: () => _error != null
                        ? _play(_ci, resume: true)
                        : (_player.playing ? _player.pause() : _player.play()),
                  ),
            IconButton(
              iconSize: 32,
              icon: const Icon(Icons.forward_30),
              onPressed: () {
                final to = _player.position + const Duration(seconds: 30);
                final dur = _player.duration;
                final clamped = dur != null && to > dur ? dur : to;
                _player.seek(clamped);
                _saveProgress(posMs: clamped.inMilliseconds);
              },
            ),
            IconButton(
              iconSize: 32,
              icon: const Icon(Icons.skip_next_rounded),
              onPressed: _ci + 1 < _chapters.length ? () => _play(_ci + 1) : null,
            ),
          ]),
          const SizedBox(height: 8),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            TextButton.icon(
              icon: const Icon(Icons.speed),
              label: Text('${_speed}x'),
              onPressed: () {
                const speeds = [0.75, 1.0, 1.25, 1.5, 2.0];
                _speed = speeds[(speeds.indexOf(_speed) + 1) % speeds.length];
                _player.setSpeed(_speed);
                setState(() {});
              },
            ),
            const SizedBox(width: 16),
            TextButton.icon(icon: const Icon(Icons.format_list_bulleted), label: const Text('章節'), onPressed: _showList),
          ]),
          const SizedBox(height: 16),
        ]),
      ),
    );
  }

  void _showList() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (c) => SizedBox(
        height: MediaQuery.of(context).size.height * 0.7,
        child: ListView.builder(
          controller: ScrollController(initialScrollOffset: (_ci * 48.0 - 150).clamp(0, double.infinity)),
          itemExtent: 48,
          itemCount: _chapters.length,
          itemBuilder: (_, i) => ListTile(
            dense: true,
            selected: i == _ci,
            title: Text(_chapters[i].title),
            onTap: () {
              Navigator.pop(c);
              _play(i);
            },
          ),
        ),
      ),
    );
  }
}
