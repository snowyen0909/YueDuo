import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/web_book.dart';
import '../models/book.dart';
import '../services/book_cache.dart';
import '../store.dart';

/// 漫畫閱讀器（書源類型 2：正文是圖片）。上下捲動，捲到底自動接下一話。
class MangaPage extends StatefulWidget {
  final Book book;
  final List<BookChapter> chapters;
  final int index;
  const MangaPage({super.key, required this.book, required this.chapters, required this.index});

  @override
  State<MangaPage> createState() => _MangaPageState();
}

class _Segment {
  final int chapter;
  final List<String> images;
  _Segment(this.chapter, this.images);
}

class _MangaPageState extends State<MangaPage> {
  final _segments = <_Segment>[];
  final _scroll = ScrollController();
  bool _loading = false;
  bool _menu = false;
  String? _error;
  late int _current = widget.index;

  Book get book => widget.book;

  @override
  void initState() {
    super.initState();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _append(widget.index);
  }

  @override
  void dispose() {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _scroll.dispose();
    super.dispose();
  }

  Future<List<String>> _images(int i) async {
    final ch = widget.chapters[i];
    var raw = await BookCache.getContent(book, ch);
    if (raw == null) {
      final source = AppStore.instance.sourceOf(book.origin);
      if (source == null) throw Exception('找不到書源');
      final next = i + 1 < widget.chapters.length ? widget.chapters[i + 1].url : null;
      raw = await WebBook(source).getContentRaw(ch, book: book, nextChapterUrl: next);
      BookCache.putContent(book, ch, raw);
    }
    return raw.split('\n').map((s) => s.trim()).where((s) => s.startsWith('http')).toList();
  }

  Future<void> _append(int i) async {
    if (_loading || i >= widget.chapters.length) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final imgs = await _images(i);
      if (!mounted) return;
      setState(() => _segments.add(_Segment(i, imgs)));
      _setCurrent(i);
    } catch (e) {
      _error = '$e';
    }
    if (mounted) setState(() => _loading = false);
  }

  void _jump(int i) {
    _segments.clear();
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _append(i);
  }

  void _setCurrent(int i) {
    if (i == _current && book.durChapterTitle.isNotEmpty) return;
    _current = i;
    book.durChapterIndex = i;
    book.durChapterTitle = widget.chapters[i].title;
    book.totalChapters = widget.chapters.length;
    AppStore.instance.saveProgress(book);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final headers = {...?AppStore.instance.sourceOf(book.origin)?.headers};
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(children: [
        GestureDetector(
          onTap: () => setState(() => _menu = !_menu),
          child: NotificationListener<ScrollNotification>(
            onNotification: (n) {
              if (n.metrics.pixels > n.metrics.maxScrollExtent - 1500 && _segments.isNotEmpty) {
                _append(_segments.last.chapter + 1);
              }
              return false;
            },
            child: CustomScrollView(controller: _scroll, cacheExtent: 2500, slivers: [
              for (final seg in _segments) ...[
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(widget.chapters[seg.chapter].title,
                        textAlign: TextAlign.center, style: const TextStyle(color: Colors.white54)),
                  ),
                ),
                SliverList.builder(
                  itemCount: seg.images.length,
                  itemBuilder: (_, i) {
                    if (i == 0) WidgetsBinding.instance.addPostFrameCallback((_) => _setCurrent(seg.chapter));
                    return Image.network(
                      seg.images[i],
                      headers: {...headers, 'Referer': widget.chapters[seg.chapter].url},
                      fit: BoxFit.fitWidth,
                      loadingBuilder: (_, child, p) => p == null
                          ? child
                          : const SizedBox(height: 400, child: Center(child: CircularProgressIndicator(color: Colors.white38))),
                      errorBuilder: (_, __, ___) => SizedBox(
                        height: 200,
                        child: Center(child: Text('圖片載入失敗 ${i + 1}', style: const TextStyle(color: Colors.white38))),
                      ),
                    );
                  },
                ),
              ],
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: Center(
                    child: _loading
                        ? const CircularProgressIndicator(color: Colors.white54)
                        : _error != null
                            ? Column(children: [
                                Text(_error!, style: const TextStyle(color: Colors.white54)),
                                TextButton(onPressed: () => _append(_segments.isEmpty ? widget.index : _segments.last.chapter + 1), child: const Text('重試')),
                              ])
                            : Text(_segments.isNotEmpty && _segments.last.chapter + 1 >= widget.chapters.length ? '已經是最後一話' : '',
                                style: const TextStyle(color: Colors.white38)),
                  ),
                ),
              ),
            ]),
          ),
        ),
        if (_menu)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: Material(
              color: cs.surfaceContainerLow,
              child: SafeArea(
                bottom: false,
                child: Row(children: [
                  const BackButton(),
                  Expanded(child: Text('${book.name} · ${widget.chapters[_current].title}', maxLines: 1, overflow: TextOverflow.ellipsis)),
                ]),
              ),
            ),
          ),
        if (_menu)
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            child: Material(
              color: cs.surfaceContainerLow,
              child: SafeArea(
                top: false,
                child: Row(children: [
                  TextButton(onPressed: _current > 0 ? () => _jump(_current - 1) : null, child: const Text('上一話')),
                  Expanded(
                    child: Slider(
                      value: _current.toDouble(),
                      max: (widget.chapters.length - 1).clamp(0, 1 << 30).toDouble(),
                      onChanged: (v) => setState(() => _current = v.round()),
                      onChangeEnd: (v) => _jump(v.round()),
                    ),
                  ),
                  TextButton(
                    onPressed: _current + 1 < widget.chapters.length ? () => _jump(_current + 1) : null,
                    child: const Text('下一話'),
                  ),
                ]),
              ),
            ),
          ),
      ]),
    );
  }
}
