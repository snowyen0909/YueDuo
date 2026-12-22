import 'package:flutter/material.dart';

import '../aidoku/runtime.dart' show AidokuChallenge;
import 'aidoku_verify.dart';
import 'download_sheet.dart';
import '../models/book.dart';
import '../services/backup.dart';
import '../services/book_cache.dart';
import '../services/book_export.dart';
import '../services/notifier.dart';
import '../services/web_reader.dart';
import '../services/chapter_patches.dart';
import '../store.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'book_edit_sheet.dart';
import 'change_source_sheet.dart';
import 'chapter_patch_sheet.dart';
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
    final saved = AppStore.instance.shelf.where((e) => e.bookUrl == book.bookUrl).firstOrNull;
    if (saved != null) book = saved;
    _load();
  }

  String _progressSubtitle() {
    final title = book.durChapterTitle;
    if (title.isEmpty) return '';
    if (book.type == 2 && book.durChapterPos > 0) {
      return '$title · 第 ${book.durChapterPos + 1} 頁';
    }
    if ((book.type == 1 || book.type == 4) && book.durChapterPos > 0) {
      final d = Duration(milliseconds: book.durChapterPos);
      final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
      final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
      final t = d.inHours > 0 ? '${d.inHours}:$m:$s' : '$m:$s';
      return '$title · $t';
    }
    return title;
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
    final merged = await ChapterPatchStore.instance.mergeToc(book, chapters);
    if (mounted) {
      setState(() => _chapters = merged);
    }
  }

  Future<void> _editBook() async {
    final res = await showBookEditSheet(context, book);
    if (res == null || !mounted) return;
    setState(() {});
    if (res == BookEditResult.reset) {
      toast(context, '已還原預設資訊，重新整理中…');
      _load();
    } else {
      toast(context, '已儲存書籍資訊');
    }
  }

  Future<void> _openChapterPatches() async {
    final chapters = _chapters;
    if (chapters == null) return;
    final changed = await showChapterPatchManager(context, book, chapters);
    if (!changed || !mounted) return;
    final merged = await ChapterPatchStore.instance.mergeToc(book, chapters);
    if (mounted) setState(() => _chapters = merged);
  }

  Future<void> _changeSource() async {
    final picked = await showChangeSource(context, book);
    if (picked == null || !mounted) return;
    setState(() {
      _chapters = null;
      _error = null;
      _errorObj = null;
    });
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

  Future<void> _cacheMenu() async {
    final chapters = _chapters;
    if (chapters == null) return;
    await showDownloadSheet(context, book, chapters, from: book.durChapterIndex, onChanged: () async {
      _cached = await BookCache.cachedKeys(book);
      if (mounted) setState(() {});
    });
  }

  String _key(BookChapter c) => md5Key(c.url);

  /// 一鍵快取全書（跳過已快取的章節）
  void _downloadAll() {
    final chapters = _chapters;
    if (chapters == null || chapters.isEmpty) return;
    final source = AppStore.instance.sourceOf(book.origin);
    if (source == null && !isWebBook(book) && !book.origin.startsWith('aidoku:')) {
      toast(context, '這本書沒有可用的書源，無法下載');
      return;
    }
    if (!AppStore.instance.inShelf(book)) AppStore.instance.addToShelf(book);
    Notifier.instance.askPermission();
    CacheDownloader.instance.download(book, source, chapters).then((_) async {
      _cached = await BookCache.cachedKeys(book);
      if (mounted) setState(() {});
    });
  }

  /// 把已快取的章節匯出成 TXT／EPUB
  Future<void> _export(String ext) async {
    final chapters = _chapters;
    if (chapters == null || chapters.isEmpty) return;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );
    final (list, missing) = await BookExport.collect(book, chapters);
    if (!mounted) return;
    Navigator.pop(context);
    if (list.isEmpty) {
      toast(context, '還沒有快取的章節，先快取再匯出');
      return;
    }
    if (missing > 0) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          content: Text('有 $missing 章還沒快取，只匯出已快取的 ${list.length} 章？'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('匯出')),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    final bytes = ext == 'epub' ? BookExport.epub(book, list) : BookExport.txt(book, list);
    final saved = await Backup.saveBytes(BookExport.fileName(book, ext), bytes,
        title: '匯出 ${ext.toUpperCase()}', allowedExtensions: [ext]);
    if (saved && mounted) toast(context, '已匯出');
  }

  Widget _offlineCard(ColorScheme cs, int cached, int total) {
    final canCache = book.origin != 'local';
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      child: Card(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (canCache)
              ValueListenableBuilder(
                valueListenable: CacheDownloader.instance.progress,
                builder: (_, p, __) {
                  final v = p[book.bookUrl];
                  final status = v != null
                      ? '正在快取 ${v.$1}/${v.$2} 章'
                      : total == 0
                          ? '目錄載入中…'
                          : cached == 0
                              ? '未快取'
                              : cached >= total
                                  ? '已快取全部 $total 章'
                                  : '已快取 $cached/$total 章';
                  return Row(children: [
                    Icon(Icons.download_for_offline_outlined, color: cs.primary),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        const Text('離線快取', style: TextStyle(fontWeight: FontWeight.w700)),
                        const SizedBox(height: 2),
                        Text(status, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                        if (v != null) ...[
                          const SizedBox(height: 6),
                          LinearProgressIndicator(value: v.$2 == 0 ? null : v.$1 / v.$2, minHeight: 3),
                        ],
                      ]),
                    ),
                    if (v != null)
                      TextButton(onPressed: () => CacheDownloader.instance.cancel(book), child: const Text('取消'))
                    else ...[
                      TextButton(
                        onPressed: total == 0 || cached >= total ? null : _downloadAll,
                        child: const Text('快取全書'),
                      ),
                      IconButton(tooltip: '更多', icon: const Icon(Icons.more_horiz), onPressed: _cacheMenu),
                    ],
                  ]);
                },
              ),
            if (book.type == 0) ...[
              if (canCache) const SizedBox(height: 10),
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Row(children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: total == 0 ? null : () => _export('epub'),
                      icon: const Icon(Icons.menu_book_outlined, size: 18),
                      label: const Text('匯出 EPUB'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: total == 0 ? null : () => _export('txt'),
                      icon: const Icon(Icons.description_outlined, size: 18),
                      label: const Text('匯出 TXT'),
                    ),
                  ),
                ]),
              ),
            ],
          ]),
        ),
      ),
    );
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
                  Text(book.durChapterTitle.isNotEmpty
                      ? (book.type == 1 ? '繼續收聽' : (book.type == 4 ? '繼續觀看' : '繼續閱讀'))
                      : (book.type == 1 ? '開始收聽' : (book.type == 4 ? '開始觀看' : '開始閱讀'))),
                  if (book.durChapterTitle.isNotEmpty)
                    Text(_progressSubtitle(),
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
          actions: [
            IconButton(tooltip: '編輯書籍', icon: const Icon(Icons.edit_outlined), onPressed: _editBook),
            IconButton(tooltip: '重新整理', icon: const Icon(Icons.refresh), onPressed: _load),
          ],
        ),
        SliverToBoxAdapter(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            // 上方色塊：封面＋書名、作者、標籤、來源
            Container(
              color: cs.surfaceContainerHigh,
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 22),
              child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                GestureDetector(
                  onTap: _editBook,
                  child: BookCover(book: book, width: 112, radius: 8),
                ),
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
            if (book.origin != 'local' || book.type == 0) _offlineCard(cs, cached, chapters?.length ?? 0),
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
              if (book.type == 0 && chapters != null)
                ListenableBuilder(
                  listenable: ChapterPatchStore.instance,
                  builder: (_, __) {
                    final n = ChapterPatchStore.instance.patchesOf(book).length;
                    return TextButton.icon(
                      style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                      icon: const Icon(Icons.auto_fix_high_outlined, size: 16),
                      label: Text(n > 0 ? '替換 $n' : '替換章節'),
                      onPressed: _openChapterPatches,
                    );
                  },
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
                    if (ChapterPatchStore.isInsertedChapter(c)) ...[
                      const SizedBox(width: 6),
                      Tag('已插入', color: cs.tertiaryContainer),
                    ] else if (ChapterPatchStore.instance.hasReplacePatchSync(book, c)) ...[
                      const SizedBox(width: 6),
                      Tag('已替換', color: cs.primaryContainer),
                    ],
                    if (_cached.contains(_key(c))) ...[
                      const SizedBox(width: 6),
                      Icon(Icons.offline_pin,
                          size: 15,
                          color: cs.onSurfaceVariant.withValues(alpha: 0.6)),
                    ],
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
