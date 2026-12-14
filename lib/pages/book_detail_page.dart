import 'dart:ui';

import 'package:flutter/material.dart';

import '../models/book.dart';
import '../services/book_cache.dart';
import '../store.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'change_source_sheet.dart';
import 'reader_launcher.dart';

class BookDetailPage extends StatefulWidget {
  final Book book;
  const BookDetailPage({super.key, required this.book});

  @override
  State<BookDetailPage> createState() => _BookDetailPageState();
}

class _BookDetailPageState extends State<BookDetailPage> {
  late Book book = widget.book;
  List<BookChapter>? _chapters;
  Set<String> _cached = {};
  String? _error;
  bool _introOpen = false;
  bool _reversed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _error = null;
      _chapters = null;
    });
    try {
      final (toc, _) = await loadToc(book);
      if (!mounted) return;
      _cached = await BookCache.cachedKeys(book);
      setState(() => _chapters = toc);
      if (AppStore.instance.inShelf(book)) AppStore.instance.saveShelf();
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    }
  }

  Future<void> _read(int index) async {
    final chapters = _chapters;
    if (chapters == null || chapters.isEmpty) return;
    await openReader(context, book, chapters, index);
    _cached = await BookCache.cachedKeys(book);
    if (mounted) setState(() {});
  }

  Future<void> _changeSource() async {
    final picked = await showChangeSource(context, book);
    if (picked == null || !mounted) return;
    setState(() => _chapters = null);
    try {
      final inShelf = AppStore.instance.inShelf(book);
      final (neu, toc) = await switchSource(book, picked);
      if (!inShelf) {
        neu.durChapterIndex = 0;
        neu.durChapterTitle = '';
      }
      _cached = await BookCache.cachedKeys(neu);
      setState(() {
        book = neu;
        _chapters = toc;
      });
      if (mounted) toast(context, '已換到「${neu.originName}」');
    } catch (e) {
      if (mounted) {
        toast(context, '換源失敗：${friendlyError(e)}');
        _load();
      }
    }
  }

  void _cacheMenu() {
    final chapters = _chapters;
    final source = AppStore.instance.sourceOf(book.origin);
    if (chapters == null || source == null) return;
    final dl = CacheDownloader.instance;
    showModalBottomSheet(
      context: context,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(title: Text('離線快取（已快取 ${chapters.where((x) => _cached.contains(_key(x))).length}/${chapters.length} 章）')),
          if (dl.isRunning(book))
            ListTile(
              leading: const Icon(Icons.stop_circle_outlined),
              title: const Text('停止下載'),
              onTap: () {
                dl.cancel(book);
                Navigator.pop(c);
              },
            )
          else ...[
            ListTile(
              leading: const Icon(Icons.download_outlined),
              title: const Text('從目前章節往後 50 章'),
              onTap: () => _startDownload(c, source, chapters, book.durChapterIndex, 50),
            ),
            ListTile(
              leading: const Icon(Icons.download_for_offline_outlined),
              title: const Text('從目前章節到最後'),
              onTap: () => _startDownload(c, source, chapters, book.durChapterIndex, null),
            ),
            ListTile(
              leading: const Icon(Icons.library_books_outlined),
              title: const Text('全部章節'),
              onTap: () => _startDownload(c, source, chapters, 0, null),
            ),
          ],
          ListTile(
            leading: const Icon(Icons.delete_sweep_outlined),
            title: const Text('清除本書快取'),
            onTap: () async {
              Navigator.pop(c);
              await BookCache.clear(book);
              await BookCache.saveToc(book, chapters);
              _cached = {};
              setState(() {});
            },
          ),
        ]),
      ),
    );
  }

  String _key(BookChapter c) => md5Key(c.url);

  void _startDownload(BuildContext sheet, source, List<BookChapter> chapters, int from, int? count) {
    Navigator.pop(sheet);
    if (!AppStore.instance.inShelf(book)) AppStore.instance.addToShelf(book);
    CacheDownloader.instance.download(book, source, chapters, from: from, count: count).then((_) async {
      _cached = await BookCache.cachedKeys(book);
      if (mounted) setState(() {});
    });
    toast(context, '開始下載，可以離開這個頁面');
  }

  @override
  Widget build(BuildContext context) {
    final store = AppStore.instance;
    final chapters = _chapters;
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final list = chapters == null ? <BookChapter>[] : (_reversed ? chapters.reversed.toList() : chapters);
    final kinds = book.kind.split(RegExp(r'[,，\s]+')).where((k) => k.isNotEmpty).take(4).toList();

    return Scaffold(
      body: CustomScrollView(slivers: [
        SliverAppBar(
          pinned: true,
          expandedHeight: 250,
          actions: [
            IconButton(tooltip: '換源', icon: const Icon(Icons.swap_horiz), onPressed: _changeSource),
            ValueListenableBuilder(
              valueListenable: CacheDownloader.instance.progress,
              builder: (_, p, __) {
                final v = p[book.bookUrl];
                return IconButton(
                  tooltip: '離線快取',
                  onPressed: _cacheMenu,
                  icon: v == null
                      ? const Icon(Icons.download_outlined)
                      : SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(strokeWidth: 2.5, value: v.$2 == 0 ? null : v.$1 / v.$2),
                        ),
                );
              },
            ),
            IconButton(tooltip: '重新整理', icon: const Icon(Icons.refresh), onPressed: _load),
          ],
          flexibleSpace: FlexibleSpaceBar(
            background: Stack(fit: StackFit.expand, children: [
              ImageFiltered(
                imageFilter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
                child: Opacity(opacity: 0.55, child: FittedBox(fit: BoxFit.cover, child: BookCover(book: book, width: 200, radius: 0))),
              ),
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [cs.surface.withValues(alpha: 0.2), cs.surface],
                  ),
                ),
              ),
              Positioned(
                left: 20,
                right: 20,
                bottom: 16,
                child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  BookCover(book: book, width: 108),
                  const SizedBox(width: 18),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(book.name, style: t.headlineSmall?.copyWith(fontWeight: FontWeight.w800), maxLines: 2, overflow: TextOverflow.ellipsis),
                      const SizedBox(height: 6),
                      Text(book.author.isEmpty ? '佚名' : book.author, style: TextStyle(color: cs.primary, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 8),
                      Wrap(spacing: 4, runSpacing: 4, children: [
                        Tag(book.originName, color: cs.primaryContainer),
                        if (book.type == 1) const Tag('有聲書'),
                        if (book.type == 2) const Tag('漫畫'),
                        ...kinds.map((k) => Tag(k)),
                      ]),
                    ]),
                  ),
                ]),
              ),
            ]),
          ),
        ),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                ListenableBuilder(
                  listenable: store,
                  builder: (_, __) {
                    final inShelf = store.inShelf(book);
                    return SizedBox(
                      height: 50,
                      child: OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                        ),
                        onPressed: () => inShelf ? store.removeFromShelf(book) : store.addToShelf(book),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(inShelf ? Icons.bookmark_added : Icons.bookmark_add_outlined, size: 20),
                          const SizedBox(width: 6),
                          Text(inShelf ? '已加入' : '書架'),
                        ]),
                      ),
                    );
                  },
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: SizedBox(
                    height: 50,
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
                      icon: Icon(book.type == 1 ? Icons.headphones : Icons.auto_stories),
                      label: Text(book.durChapterTitle.isNotEmpty ? '繼續閱讀' : (book.type == 1 ? '開始收聽' : '開始閱讀')),
                      onPressed: chapters == null || chapters.isEmpty ? null : () => _read(book.durChapterIndex),
                    ),
                  ),
                ),
              ]),
              if (book.durChapterTitle.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text('上次讀到：${book.durChapterTitle}',
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                ),
              if (book.intro.isNotEmpty) ...[
                const SizedBox(height: 18),
                GestureDetector(
                  onTap: () => setState(() => _introOpen = !_introOpen),
                  child: AnimatedSize(
                    duration: const Duration(milliseconds: 200),
                    alignment: Alignment.topCenter,
                    child: Text(
                      book.intro.trim(),
                      maxLines: _introOpen ? null : 4,
                      overflow: _introOpen ? null : TextOverflow.ellipsis,
                      style: t.bodyMedium?.copyWith(height: 1.6, color: cs.onSurfaceVariant),
                    ),
                  ),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 16),
                Card(
                  color: cs.errorContainer,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(children: [
                      Icon(Icons.error_outline, color: cs.onErrorContainer),
                      const SizedBox(width: 8),
                      Expanded(child: Text(_error!, style: TextStyle(color: cs.onErrorContainer, fontSize: 13))),
                      TextButton(onPressed: _changeSource, child: const Text('換源')),
                    ]),
                  ),
                ),
              ],
            ]),
          ),
        ),
        SliverToBoxAdapter(
          child: SectionTitle(
            chapters == null ? '目錄載入中…' : '目錄 · ${chapters.length} 章',
            trailing: IconButton(
              tooltip: '反轉排序',
              icon: Icon(_reversed ? Icons.arrow_upward : Icons.arrow_downward, size: 20),
              onPressed: () => setState(() => _reversed = !_reversed),
            ),
          ),
        ),
        if (chapters == null && _error == null)
          const SliverToBoxAdapter(child: Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))),
        SliverList.builder(
          itemCount: list.length,
          itemBuilder: (_, i) {
            final c = list[i];
            final current = c.index == book.durChapterIndex && book.durChapterTitle.isNotEmpty;
            return ListTile(
              dense: true,
              title: Text(c.title,
                  style: TextStyle(
                    color: current ? cs.primary : null,
                    fontWeight: current ? FontWeight.w700 : null,
                  )),
              trailing: _cached.contains(_key(c)) ? Icon(Icons.offline_pin, size: 16, color: cs.primary.withValues(alpha: 0.7)) : null,
              onTap: () => _read(c.index),
            );
          },
        ),
        const SliverToBoxAdapter(child: SizedBox(height: 32)),
      ]),
    );
  }
}
