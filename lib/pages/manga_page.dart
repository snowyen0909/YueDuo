import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/web_book.dart';
import '../aidoku/aidoku_manager.dart';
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
  PageController? _pc;
  int _flatIndex = 0;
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
    _pc?.dispose();
    super.dispose();
  }

  /// scroll：上下捲動；ltr：左→右翻頁；rtl：右→左翻頁（日漫）
  String get _mode => AppStore.instance.getS('mangaMode').isEmpty ? 'scroll' : AppStore.instance.getS('mangaMode');

  /// 所有已載入圖片攤平成一串（翻頁模式用）
  List<(int, int, String)> get _flat => [
        for (final seg in _segments)
          for (var i = 0; i < seg.images.length; i++) (seg.chapter, i, seg.images[i]),
      ];

  void _turn(int dir) {
    final pc = _pc;
    if (pc == null || !pc.hasClients) return;
    pc.animateToPage((pc.page ?? 0).round() + dir, duration: const Duration(milliseconds: 220), curve: Curves.easeOut);
  }

  /// 個別圖片的請求標頭（Aidoku 書源會指定）
  final _imgHeaders = <String, Map<String, String>>{};

  Future<List<String>> _images(int i) async {
    final ch = widget.chapters[i];
    var raw = await BookCache.getContent(book, ch);
    if (raw == null && book.origin.startsWith(aidokuOriginPrefix)) {
      raw = await AidokuManager.instance.pages(book, ch);
      BookCache.putContent(book, ch, raw);
    }
    if (raw == null) {
      final source = AppStore.instance.sourceOf(book.origin);
      if (source == null) throw Exception('找不到書源');
      final next = i + 1 < widget.chapters.length ? widget.chapters[i + 1].url : null;
      raw = await WebBook(source).getContentRaw(ch, book: book, nextChapterUrl: next);
      BookCache.putContent(book, ch, raw);
    }
    final out = <String>[];
    for (final line in raw.split('\n')) {
      final parts = line.trim().split('\t');
      if (!parts.first.startsWith('http')) continue;
      out.add(parts.first);
      if (book.origin.startsWith(aidokuOriginPrefix)) _imgHeaders.putIfAbsent(parts.first, () => {});
      if (parts.length > 1) {
        try {
          _imgHeaders[parts.first] = Map<String, String>.from(jsonDecode(parts[1]) as Map);
        } catch (_) {}
      }
    }
    return out;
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
    _flatIndex = 0;
    if (_pc?.hasClients == true) _pc!.jumpToPage(0);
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
        if (_mode != 'scroll') _pagedView(headers) else GestureDetector(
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
                      headers: _imgHeaders[seg.images[i]] ?? {...headers, 'Referer': widget.chapters[seg.chapter].url},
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
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
                  child: SegmentedButton<String>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: 'scroll', label: Text('上下捲動'), icon: Icon(Icons.swap_vert)),
                      ButtonSegment(value: 'ltr', label: Text('左→右'), icon: Icon(Icons.arrow_forward)),
                      ButtonSegment(value: 'rtl', label: Text('右→左'), icon: Icon(Icons.arrow_back)),
                    ],
                    selected: {_mode},
                    onSelectionChanged: (v) {
                      AppStore.instance.set('mangaMode', v.first);
                      _pc?.dispose();
                      _pc = null;
                      setState(() {});
                    },
                  ),
                ),
                Row(children: [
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
                ]),
              ),
            ),
          ),
      ]),
    );
  }

  Widget _pagedView(Map<String, String> headers) {
    final flat = _flat;
    final rtl = _mode == 'rtl';
    _pc ??= PageController(initialPage: _flatIndex.clamp(0, flat.isEmpty ? 0 : flat.length - 1));
    return GestureDetector(
      onTapUp: (d) {
        final w = MediaQuery.of(context).size.width;
        final x = d.globalPosition.dx;
        if (x > w * 0.3 && x < w * 0.7) {
          setState(() => _menu = !_menu);
        } else {
          // 點右側：左→右模式往後翻；右→左模式往前翻
          final right = x >= w * 0.7;
          _turn(right == !rtl ? 1 : -1);
        }
      },
      child: Stack(children: [
        PageView.builder(
          controller: _pc,
          reverse: rtl,
          itemCount: flat.length + 1,
          onPageChanged: (i) {
            _flatIndex = i;
            if (i < flat.length) _setCurrent(flat[i].$1);
            if (i >= flat.length - 3 && flat.isNotEmpty) _append(flat.last.$1 + 1);
            setState(() {});
          },
          itemBuilder: (_, i) {
            if (i >= flat.length) {
              return Center(
                child: _loading
                    ? const CircularProgressIndicator(color: Colors.white54)
                    : Text(_error ?? '已經是最後一話', style: const TextStyle(color: Colors.white54)),
              );
            }
            final (ch, _, url) = flat[i];
            return InteractiveViewer(
              maxScale: 3,
              child: Center(
                child: Image.network(
                  url,
                  headers: _imgHeaders[url] ?? {...headers, 'Referer': widget.chapters[ch].url},
                  fit: BoxFit.contain,
                  loadingBuilder: (_, child, p) => p == null ? child : const Center(child: CircularProgressIndicator(color: Colors.white38)),
                  errorBuilder: (_, __, ___) => const Center(child: Text('圖片載入失敗', style: TextStyle(color: Colors.white38))),
                ),
              ),
            );
          },
        ),
        if (flat.isNotEmpty && _flatIndex < flat.length)
          Positioned(
            right: 14,
            bottom: MediaQuery.of(context).padding.bottom + 10,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(10)),
              child: Text(
                '${widget.chapters[flat[_flatIndex].$1].title}  ${flat[_flatIndex].$2 + 1}/${_segments.firstWhere((s) => s.chapter == flat[_flatIndex].$1).images.length}',
                style: const TextStyle(color: Colors.white70, fontSize: 12),
              ),
            ),
          ),
      ]),
    );
  }
}
