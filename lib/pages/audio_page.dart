import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';

import '../engine/web_book.dart';
import '../models/book.dart';
import '../services/book_cache.dart';
import '../store.dart';
import '../ui/widgets.dart';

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

class _AudioPageState extends State<AudioPage> {
  final _player = AudioPlayer();
  late int _ci = widget.index;
  String? _error;
  bool _loading = false;
  double _speed = 1.0;
  final _subs = <StreamSubscription>[];

  Book get book => widget.book;

  @override
  void initState() {
    super.initState();
    _subs.add(_player.playerStateStream.listen((s) {
      if (s.processingState == ProcessingState.completed && _ci + 1 < widget.chapters.length) _play(_ci + 1);
      if (mounted) setState(() {});
    }));
    _subs.add(_player.positionStream.listen((p) {
      if (p.inSeconds % 10 == 0) {
        book.durChapterPos = p.inMilliseconds;
        AppStore.instance.saveProgress(book);
      }
    }));
    _subs.add(_player.playbackEventStream.listen((_) {}, onError: (Object e) {
      if (mounted) setState(() => _error = friendlyAudioError(e));
    }));
    _play(_ci, resume: _ci == book.durChapterIndex);
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    book.durChapterPos = _player.position.inMilliseconds;
    AppStore.instance.saveProgress(book);
    _player.dispose();
    super.dispose();
  }

  Future<void> _play(int i, {bool resume = false}) async {
    setState(() {
      _ci = i;
      _loading = true;
      _error = null;
    });
    final ch = widget.chapters[i];
    try {
      final source = AppStore.instance.sourceOf(book.origin);
      // 音訊網址常常有時效（簽名過期就 404），所以每次都重新向書源要；失敗才用上次存的
      String? raw;
      Object? fetchError;
      if (source != null) {
        try {
          raw = await WebBook(source).getContentRaw(ch, book: book);
        } catch (e) {
          fetchError = e;
        }
      }
      if (raw == null || raw.trim().isEmpty) raw = await BookCache.getContent(book, ch);
      if (raw == null || raw.trim().isEmpty) {
        throw fetchError ?? Exception(source == null ? '找不到書源' : '沒有取得音訊網址');
      }
      final (uri, headers) = resolveAudioUrl(raw, ch.url.startsWith('http') ? ch.url : (source?.url ?? ''));
      BookCache.putContent(book, ch, uri.toString());
      final h = {...?source?.headers, ...headers};
      await _player.setAudioSource(AudioSource.uri(uri, headers: h.isEmpty ? null : h));
      if (resume && book.durChapterPos > 0) await _player.seek(Duration(milliseconds: book.durChapterPos));
      book.durChapterIndex = i;
      book.durChapterTitle = ch.title;
      book.totalChapters = widget.chapters.length;
      AppStore.instance.saveProgress(book);
      _player.play();
    } catch (e) {
      _error = friendlyAudioError(e);
    }
    if (mounted) setState(() => _loading = false);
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
      appBar: AppBar(title: Text(book.name)),
      body: SafeArea(
        child: Column(children: [
          const SizedBox(height: 24),
          BookCover(book: book, width: 180, radius: 16),
          const SizedBox(height: 24),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            child: Text(widget.chapters[_ci].title, style: t.titleLarge, textAlign: TextAlign.center, maxLines: 2),
          ),
          const SizedBox(height: 4),
          Text(book.author, style: TextStyle(color: cs.onSurfaceVariant)),
          if (_error != null)
            Padding(padding: const EdgeInsets.all(16), child: Text(_error!, style: TextStyle(color: cs.error))),
          const Spacer(),
          StreamBuilder<Duration>(
            stream: _player.positionStream,
            builder: (_, snap) {
              final pos = snap.data ?? Duration.zero;
              final dur = _player.duration ?? Duration.zero;
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Column(children: [
                  Slider(
                    value: pos.inMilliseconds.clamp(0, dur.inMilliseconds).toDouble(),
                    max: dur.inMilliseconds.toDouble().clamp(1, double.infinity),
                    onChanged: (v) => _player.seek(Duration(milliseconds: v.round())),
                  ),
                  Row(children: [Text(_fmt(pos)), const Spacer(), Text(_fmt(_player.duration))]),
                ]),
              );
            },
          ),
          Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
            IconButton(iconSize: 32, icon: const Icon(Icons.skip_previous_rounded), onPressed: _ci > 0 ? () => _play(_ci - 1) : null),
            IconButton(iconSize: 32, icon: const Icon(Icons.replay_10), onPressed: () => _player.seek(_player.position - const Duration(seconds: 10))),
            _loading
                ? const SizedBox(width: 72, height: 72, child: Padding(padding: EdgeInsets.all(18), child: CircularProgressIndicator()))
                : IconButton.filled(
                    iconSize: 44,
                    icon: Icon(_player.playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
                    onPressed: () => _error != null
                        ? _play(_ci, resume: true)
                        : (_player.playing ? _player.pause() : _player.play()),
                  ),
            IconButton(iconSize: 32, icon: const Icon(Icons.forward_30), onPressed: () => _player.seek(_player.position + const Duration(seconds: 30))),
            IconButton(
              iconSize: 32,
              icon: const Icon(Icons.skip_next_rounded),
              onPressed: _ci + 1 < widget.chapters.length ? () => _play(_ci + 1) : null,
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
          itemCount: widget.chapters.length,
          itemBuilder: (_, i) => ListTile(
            dense: true,
            selected: i == _ci,
            title: Text(widget.chapters[i].title),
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
