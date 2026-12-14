import 'package:flutter/material.dart';

import '../engine/web_book.dart';
import '../models/book.dart';
import '../store.dart';
import 'reader_page.dart';

class BookDetailPage extends StatefulWidget {
  final Book book;
  const BookDetailPage({super.key, required this.book});

  @override
  State<BookDetailPage> createState() => _BookDetailPageState();
}

class _BookDetailPageState extends State<BookDetailPage> {
  List<BookChapter>? _chapters;
  String? _error;

  Book get book => widget.book;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final source = AppStore.instance.sourceOf(book.origin);
    if (source == null) {
      setState(() => _error = '找不到書源：${book.originName}');
      return;
    }
    setState(() {
      _error = null;
      _chapters = null;
    });
    try {
      final wb = WebBook(source);
      final info = await wb.getBookInfo(book);
      final toc = await wb.getToc(book, preloaded: info);
      if (!mounted) return;
      setState(() => _chapters = toc);
      if (AppStore.instance.inShelf(book)) AppStore.instance.saveShelf();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  void _read(int index) {
    final chapters = _chapters;
    if (chapters == null || chapters.isEmpty) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ReaderPage(book: book, chapters: chapters, index: index.clamp(0, chapters.length - 1)),
      ),
    ).then((_) => setState(() {}));
  }

  @override
  Widget build(BuildContext context) {
    final store = AppStore.instance;
    final chapters = _chapters;
    return Scaffold(
      appBar: AppBar(
        title: Text(book.name),
        actions: [IconButton(icon: const Icon(Icons.refresh), onPressed: _load)],
      ),
      body: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(book.name, style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: 4),
                  Text([book.author, book.originName, book.kind].where((s) => s.isNotEmpty).join('  ·  ')),
                  if (book.intro.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text(book.intro, maxLines: 8, overflow: TextOverflow.ellipsis),
                  ],
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      ListenableBuilder(
                        listenable: store,
                        builder: (_, __) => OutlinedButton.icon(
                          icon: Icon(store.inShelf(book) ? Icons.check : Icons.add),
                          label: Text(store.inShelf(book) ? '已在書架' : '加入書架'),
                          onPressed: () =>
                              store.inShelf(book) ? store.removeFromShelf(book) : store.addToShelf(book),
                        ),
                      ),
                      const SizedBox(width: 12),
                      FilledButton.icon(
                        icon: const Icon(Icons.chrome_reader_mode),
                        label: Text(book.durChapterIndex > 0 ? '繼續閱讀' : '開始閱讀'),
                        onPressed: chapters == null ? null : () => _read(book.durChapterIndex),
                      ),
                    ],
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                  ],
                  const Divider(height: 32),
                  Text(chapters == null ? '目錄載入中…' : '目錄（${chapters.length} 章）'),
                ],
              ),
            ),
          ),
          if (chapters == null && _error == null)
            const SliverToBoxAdapter(child: Center(child: CircularProgressIndicator())),
          if (chapters != null)
            SliverList.builder(
              itemCount: chapters.length,
              itemBuilder: (_, i) => ListTile(
                dense: true,
                title: Text(
                  chapters[i].title,
                  style: i == book.durChapterIndex
                      ? TextStyle(color: Theme.of(context).colorScheme.primary)
                      : null,
                ),
                onTap: () => _read(i),
              ),
            ),
        ],
      ),
    );
  }
}
