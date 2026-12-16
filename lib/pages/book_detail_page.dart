import 'package:flutter/material.dart';

import '../aidoku/runtime.dart' show AidokuChallenge;
import 'aidoku_verify.dart';
import '../models/book.dart';
import '../models/book_source.dart';
import '../services/book_cache.dart';
import '../services/web_reader.dart';
import '../services/notifier.dart';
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
  Object? _errorObj;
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
      if (mounted) {
        setState(() {
          _error = friendlyError(e);
          _errorObj = e;
        });
      }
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
    // 網頁書沒有書源，用網頁閱讀模式抓
    if (chapters == null || (source == null && !isWebBook(book) && !book.origin.startsWith('aidoku:'))) return;
    final dl = CacheDownloader.instance;
    showModalBottomSheet(
      context: context,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
              title: Text(
                  '離線快取（已快取 ${chapters.where((x) => _cached.contains(_key(x))).length}/${chapters.length} 章）')),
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
              onTap: () =>
                  _startDownload(c, source, chapters, book.durChapterIndex, 50),
            ),
            ListTile(
              leading: const Icon(Icons.tune),
              title: const Text('自訂下載章數…'),
              onTap: () => _customDownload(c, source, chapters),
            ),
            ListTile(
              leading: const Icon(Icons.download_for_offline_outlined),
              title: const Text('從目前章節到最後'),
              onTap: () => _startDownload(
                  c, source, chapters, book.durChapterIndex, null),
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

  /// 自訂從第幾章開始、下載幾章
  Future<void> _customDownload(BuildContext sheet, BookSource? source, List<BookChapter> chapters) async {
    final total = chapters.length;
    var start = (book.durChapterIndex + 1).clamp(1, total);
    final startCtl = TextEditingController(text: '$start');
    final countCtl = TextEditingController(text: '${(total - start + 1).clamp(1, 100)}');
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => StatefulBuilder(builder: (d, set) {
        final s = int.tryParse(startCtl.text) ?? 0;
        final n = int.tryParse(countCtl.text) ?? 0;
        final valid = s >= 1 && s <= total && n >= 1;
        final end = (s + n - 1).clamp(1, total);
        return AlertDialog(
          title: const Text('自訂下載'),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            TextField(
              controller: startCtl,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(labelText: '從第幾章開始（1～$total）'),
              onChanged: (_) => set(() {}),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: countCtl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: '下載幾章'),
              onChanged: (_) => set(() {}),
            ),
            const SizedBox(height: 8),
            Wrap(spacing: 8, children: [
              for (final k in [10, 50, 100, 200])
                ActionChip(label: Text('$k 章'), onPressed: () => set(() => countCtl.text = '$k')),
              ActionChip(label: const Text('到最後'), onPressed: () => set(() => countCtl.text = '${total - s + 1}')),
            ]),
            const SizedBox(height: 8),
            Text(valid ? '第 $s 章到第 $end 章，共 ${end - s + 1} 章；下載完會通知你' : '請輸入正確的章數',
                style: TextStyle(fontSize: 13, color: Theme.of(d).colorScheme.onSurfaceVariant)),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('取消')),
            FilledButton(onPressed: valid ? () => Navigator.pop(d, true) : null, child: const Text('開始下載')),
          ],
        );
      }),
    );
    if (ok != true || !sheet.mounted) return;
    start = int.parse(startCtl.text);
    _startDownload(sheet, source, chapters, start - 1, int.parse(countCtl.text));
  }

  void _startDownload(BuildContext sheet, BookSource? source, List<BookChapter> chapters,
      int from, int? count) {
    Navigator.pop(sheet);
    if (!AppStore.instance.inShelf(book)) AppStore.instance.addToShelf(book);
    Notifier.instance.askPermission();
    CacheDownloader.instance
        .download(book, source, chapters, from: from, count: count)
        .then((_) async {
      _cached = await BookCache.cachedKeys(book);
      if (mounted) setState(() {});
    });
    toast(context, '開始下載，完成後會通知你；可以離開這個頁面');
  }

  @override
  Widget build(BuildContext context) {
    final store = AppStore.instance;
    final chapters = _chapters;
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final list = chapters == null
        ? <BookChapter>[]
        : (_reversed ? chapters.reversed.toList() : chapters);
    final kinds = book.kind
        .split(RegExp(r'[,，\s]+'))
        .where((k) => k.isNotEmpty && !k.contains(':'))
        .take(4)
        .toList();
    final cached = chapters == null
        ? 0
        : chapters.where((c) => _cached.contains(_key(c))).length;

    Widget stat(String value, String label) => Expanded(
          child: Column(children: [
            Text(value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            const SizedBox(height: 2),
            Text(label, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
          ]),
        );

    // 底部固定的方形小按鈕（書架、下載、換源）
    Widget square(IconData icon, String label, VoidCallback? onTap, {Widget? iconWidget, Color? color}) => Padding(
          padding: const EdgeInsets.only(right: 8),
          child: Material(
            color: cs.surfaceContainerLow,
            borderRadius: BorderRadius.circular(16),
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: onTap,
              child: SizedBox(
                width: 56,
                height: 54,
                child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  iconWidget ?? Icon(icon, size: 21, color: color ?? cs.onSurface),
                  const SizedBox(height: 2),
                  Text(label, maxLines: 1, style: TextStyle(fontSize: 10, color: color ?? cs.onSurface)),
                ]),
              ),
            ),
          ),
        );

    final pctText = book.durChapterTitle.isEmpty || chapters == null || chapters.isEmpty
        ? '未讀'
        : '${((book.durChapterIndex + 1) / chapters.length * 100).round()}%';
    final hero = AppSurfaces.of(context).heroBg;

    return Scaffold(
      bottomNavigationBar: Container(
        decoration: BoxDecoration(color: cs.surface, border: Border(top: BorderSide(color: cs.outlineVariant))),
        padding: EdgeInsets.fromLTRB(16, 12, 16, 12 + MediaQuery.of(context).padding.bottom),
        child: Row(children: [
          ListenableBuilder(
            listenable: store,
            builder: (_, __) {
              final inShelf = store.inShelf(book);
              return square(
                inShelf ? Icons.bookmark : Icons.bookmark_add_outlined,
                inShelf ? '已在書架' : '加入書架',
                () => inShelf ? store.removeFromShelf(book) : store.addToShelf(book),
                color: inShelf ? cs.primary : null,
              );
            },
          ),
          if (book.origin != 'local')
            ValueListenableBuilder(
              valueListenable: CacheDownloader.instance.progress,
              builder: (_, p, __) {
                final v = p[book.bookUrl];
                return square(
                  Icons.download_outlined,
                  v == null ? (cached > 0 ? '已存 $cached' : '下載') : '${v.$1}/${v.$2}',
                  _cacheMenu,
                  iconWidget: v == null
                      ? null
                      : SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2.5, value: v.$2 == 0 ? null : v.$1 / v.$2)),
                );
              },
            ),
          square(Icons.swap_horiz, '換源', _changeSource),
          Expanded(
            child: SizedBox(
              height: 54,
              child: FilledButton(
                style: FilledButton.styleFrom(
                    backgroundColor: hero,
                    foregroundColor: AppSurfaces.onColor(hero),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
                onPressed: chapters == null || chapters.isEmpty ? null : () => _read(book.durChapterIndex),
                child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Text(book.durChapterTitle.isNotEmpty ? (book.type == 1 ? '繼續收聽' : '繼續閱讀') : (book.type == 1 ? '開始收聽' : '開始閱讀')),
                  if (book.durChapterTitle.isNotEmpty)
                    Text(book.durChapterTitle,
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w400)),
                ]),
              ),
            ),
          ),
        ]),
      ),
      body: CustomScrollView(slivers: [
        SliverAppBar(
          pinned: true,
          backgroundColor: cs.surfaceContainerHigh,
          title: Text(book.name, style: t.titleMedium),
          actions: [IconButton(tooltip: '重新整理', icon: const Icon(Icons.refresh), onPressed: _load)],
        ),
        SliverToBoxAdapter(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            // 上方色塊：封面＋書名、作者、標籤、來源
            Container(
              color: cs.surfaceContainerHigh,
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 22),
              child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                BookCover(book: book, width: 112, radius: 8),
                const SizedBox(width: 18),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(book.name, maxLines: 3, overflow: TextOverflow.ellipsis, style: serifStyle(size: 24, color: cs.onSurface, height: 1.25)),
                    const SizedBox(height: 6),
                    Text(book.author.isEmpty ? '佚名' : book.author,
                        style: TextStyle(color: cs.primary, fontWeight: FontWeight.w600, fontSize: 14)),
                    if (kinds.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Wrap(spacing: 6, runSpacing: 6, children: kinds.map((k) => Tag(k)).toList()),
                    ],
                    if (book.originName.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text('來源：${book.originName}',
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                    ],
                  ]),
                ),
              ]),
            ),
            const SizedBox(height: 18),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Card(
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  child: Row(children: [
                    stat(chapters == null ? '—' : '${chapters.length}', book.type == 2 ? '話' : '章節'),
                    Container(width: 0.6, height: 30, color: cs.outlineVariant),
                    stat(pctText, '已讀'),
                    Container(width: 0.6, height: 30, color: cs.outlineVariant),
                    stat('$cached', '已下載'),
                  ]),
                ),
              ),
            ),
            if (book.intro.isNotEmpty)
              InkWell(
                onTap: () => setState(() => _introOpen = !_introOpen),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 0),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('簡介', style: serifStyle(size: 17, color: cs.onSurface)),
                    const SizedBox(height: 6),
                    AnimatedSize(
                      duration: const Duration(milliseconds: 200),
                      alignment: Alignment.topCenter,
                      child: Text(
                        book.intro.trim(),
                        maxLines: _introOpen ? null : 3,
                        overflow: _introOpen ? null : TextOverflow.ellipsis,
                        style: t.bodyMedium?.copyWith(height: 1.75, color: cs.onSurface.withValues(alpha: 0.85)),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(_introOpen ? '收起' : '展開全文', style: TextStyle(fontSize: 13, color: cs.primary)),
                  ]),
                ),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: Card(
                  color: cs.primaryContainer,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
                    child: Row(children: [
                      Icon(Icons.error_outline, color: cs.primary),
                      const SizedBox(width: 10),
                      Expanded(
                          child: Text(_error!,
                              style: TextStyle(
                                  color: cs.onPrimaryContainer, fontSize: 13))),
                      if (_errorObj is AidokuChallenge)
                        TextButton(
                            onPressed: () async {
                              if (await solveChallenge(context, _errorObj as AidokuChallenge)) _load();
                            },
                            child: const Text('驗證'))
                      else
                        TextButton(
                            onPressed: _changeSource, child: const Text('換源')),
                    ]),
                  ),
                ),
              ),
          ]),
        ),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 8, 4),
            child: Row(children: [
              Text('目錄', style: serifStyle(size: 17, color: cs.onSurface)),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  chapters == null ? '載入中' : (chapters.isEmpty ? '' : '最新：${chapters.last.title}'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
                ),
              ),
              IconButton(
              tooltip: '反轉排序',
              icon: Icon(_reversed ? Icons.arrow_upward : Icons.arrow_downward,
                  size: 18),
              onPressed: () => setState(() => _reversed = !_reversed),
            ),
            ]),
          ),
        ),
        if (chapters == null && _error == null)
          const SliverToBoxAdapter(
              child: Padding(
                  padding: EdgeInsets.all(32),
                  child: Center(child: CircularProgressIndicator()))),
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          sliver: SliverList.builder(
            itemCount: list.length,
            itemBuilder: (_, i) {
              final c = list[i];
              final current = c.index == book.durChapterIndex &&
                  book.durChapterTitle.isNotEmpty;
              return InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () => _read(c.index),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
                  child: Row(children: [
                    SizedBox(
                      width: 44,
                      child: Text('${c.index + 1}',
                          style: TextStyle(
                              fontSize: 12,
                              color:
                                  cs.onSurfaceVariant.withValues(alpha: 0.7))),
                    ),
                    Expanded(
                      child: Text(c.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14.5,
                            color: current ? cs.primary : null,
                            fontWeight:
                                current ? FontWeight.w800 : FontWeight.w500,
                          )),
                    ),
                    if (_cached.contains(_key(c)))
                      Icon(Icons.offline_pin,
                          size: 15,
                          color: cs.onSurfaceVariant.withValues(alpha: 0.6)),
                  ]),
                ),
              );
            },
          ),
        ),
        const SliverToBoxAdapter(child: SizedBox(height: 24)),
      ]),
    );
  }
}
