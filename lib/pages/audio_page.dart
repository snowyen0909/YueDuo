import 'dart:async';

import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';

import '../engine/web_book.dart';
import '../models/book.dart';
import '../services/book_cache.dart';
import '../store.dart';
import '../ui/widgets.dart';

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
      var url = await BookCache.getContent(book, ch);
      if (url == null || url.isEmpty) {
        if (source == null) throw Exception('找不到書源');
        url = (await WebBook(source).getContentRaw(ch, book: book)).split('\n').first.trim();
        BookCache.putContent(book, ch, url);
      }
      if (url.isEmpty) throw Exception('沒有取得音訊網址');
      await _player.setAudioSource(AudioSource.uri(Uri.parse(url), headers: {
        ...?source?.headers,
        'Referer': ch.url,
      }));
      if (resume && book.durChapterPos > 0) await _player.seek(Duration(milliseconds: book.durChapterPos));
      book.durChapterIndex = i;
      book.durChapterTitle = ch.title;
      book.totalChapters = widget.chapters.length;
      AppStore.instance.saveProgress(book);
      _player.play();
    } catch (e) {
      _error = '$e';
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
                    onPressed: () => _player.playing ? _player.pause() : _player.play(),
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
