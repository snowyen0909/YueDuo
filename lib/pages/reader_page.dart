import 'package:flutter/material.dart';

import '../engine/web_book.dart';
import '../models/book.dart';
import '../store.dart';

class ReaderPage extends StatefulWidget {
  final Book book;
  final List<BookChapter> chapters;
  final int index;
  const ReaderPage({super.key, required this.book, required this.chapters, required this.index});

  @override
  State<ReaderPage> createState() => _ReaderPageState();
}

class _ReaderPageState extends State<ReaderPage> {
  static final _cache = <String, String>{};
  final _scroll = ScrollController();
  late int _index = widget.index;
  String? _content;
  String? _error;
  bool _showMenu = false;
  int _theme = 0;

  static const _themes = [
    (Color(0xFFF5ECD7), Color(0xFF3B3125)), // 羊皮紙
    (Color(0xFFFFFFFF), Color(0xFF222222)), // 白
    (Color(0xFFCCE8CF), Color(0xFF233026)), // 護眼綠
    (Color(0xFF1C1C1E), Color(0xFFB8B8B8)), // 夜間
  ];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<String> _fetch(int i) async {
    final ch = widget.chapters[i];
    final cached = _cache[ch.url];
    if (cached != null) return cached;
    final source = AppStore.instance.sourceOf(widget.book.origin);
    if (source == null) throw Exception('找不到書源');
    final next = i + 1 < widget.chapters.length ? widget.chapters[i + 1].url : null;
    final text = await WebBook(source).getContent(ch, book: widget.book, nextChapterUrl: next);
    _cache[ch.url] = text;
    return text;
  }

  Future<void> _load() async {
    setState(() {
      _content = null;
      _error = null;
    });
    final book = widget.book;
    book.durChapterIndex = _index;
    book.durChapterTitle = widget.chapters[_index].title;
    if (AppStore.instance.inShelf(book)) AppStore.instance.saveShelf();
    try {
      final text = await _fetch(_index);
      if (!mounted) return;
      setState(() => _content = text);
      if (_scroll.hasClients) _scroll.jumpTo(0);
      // 預載下一章
      if (_index + 1 < widget.chapters.length) _fetch(_index + 1).ignore();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  void _go(int delta) {
    final n = _index + delta;
    if (n < 0 || n >= widget.chapters.length) return;
    _index = n;
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final store = AppStore.instance;
    final (bg, fg) = _themes[_theme];
    final chapter = widget.chapters[_index];
    return Scaffold(
      backgroundColor: bg,
      appBar: _showMenu ? AppBar(title: Text(chapter.title, style: const TextStyle(fontSize: 16))) : null,
      body: SafeArea(
        child: GestureDetector(
          onTapUp: (d) {
            final w = MediaQuery.of(context).size.width;
            final h = MediaQuery.of(context).size.height;
            final x = d.globalPosition.dx;
            if (x > w / 3 && x < w * 2 / 3) {
              setState(() => _showMenu = !_showMenu);
            } else if (_scroll.hasClients) {
              final dir = x >= w * 2 / 3 ? 1 : -1;
              _scroll.animateTo(
                (_scroll.offset + dir * (h - 120)).clamp(0, _scroll.position.maxScrollExtent),
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOut,
              );
            }
          },
          child: _buildBody(store.fontSize, fg),
        ),
      ),
      bottomNavigationBar: _showMenu ? _buildMenu(store) : null,
    );
  }

  Widget _buildBody(double fontSize, Color fg) {
    if (_error != null) {
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(padding: const EdgeInsets.all(24), child: Text(_error!, style: TextStyle(color: fg))),
          FilledButton(onPressed: _load, child: const Text('重試')),
        ]),
      );
    }
    if (_content == null) return const Center(child: CircularProgressIndicator());
    return ListView(
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 40),
      children: [
        Text(widget.chapters[_index].title,
            style: TextStyle(fontSize: fontSize + 4, fontWeight: FontWeight.bold, color: fg)),
        const SizedBox(height: 16),
        Text(_content!, style: TextStyle(fontSize: fontSize, height: 1.8, color: fg)),
        const SizedBox(height: 24),
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          TextButton(onPressed: _index > 0 ? () => _go(-1) : null, child: const Text('上一章')),
          TextButton(
            onPressed: _index + 1 < widget.chapters.length ? () => _go(1) : null,
            child: const Text('下一章'),
          ),
        ]),
      ],
    );
  }

  Widget _buildMenu(AppStore store) {
    return BottomAppBar(
      height: 120,
      child: Column(
        children: [
          Row(children: [
            IconButton(icon: const Icon(Icons.skip_previous), onPressed: () => _go(-1)),
            Expanded(
              child: Slider(
                value: _index.toDouble(),
                max: (widget.chapters.length - 1).toDouble().clamp(0, double.infinity),
                onChanged: (v) => setState(() => _index = v.round()),
                onChangeEnd: (_) => _load(),
              ),
            ),
            IconButton(icon: const Icon(Icons.skip_next), onPressed: () => _go(1)),
          ]),
          Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
            IconButton(
              icon: const Icon(Icons.text_decrease),
              onPressed: () => store.setFontSize((store.fontSize - 1).clamp(12, 40)).then((_) => setState(() {})),
            ),
            Text('${store.fontSize.round()}'),
            IconButton(
              icon: const Icon(Icons.text_increase),
              onPressed: () => store.setFontSize((store.fontSize + 1).clamp(12, 40)).then((_) => setState(() {})),
            ),
            IconButton(
              icon: const Icon(Icons.palette_outlined),
              onPressed: () => setState(() => _theme = (_theme + 1) % _themes.length),
            ),
          ]),
        ],
      ),
    );
  }
}
