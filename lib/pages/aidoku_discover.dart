// Aidoku 書源的「發現」：書源自己的首頁版面（輪播、排行、最新章節、分類標籤…）、
// 書源提供的清單，以及搜尋／全部。書源頁與「發現」分頁共用。

import 'dart:async';

import 'package:flutter/material.dart';

import '../aidoku/aidoku_manager.dart';
import '../aidoku/home.dart';
import '../aidoku/image_provider.dart' show AidokuNetImage;
import '../aidoku/models.dart';
import '../models/book.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'aidoku_page.dart' show AidokuSettingsPage;
import 'aidoku_verify.dart';
import 'book_detail_page.dart';
import 'browser_page.dart';

typedef BookPageLoader = Future<(List<Book>, bool)> Function(int page);

/// 書源的發現頁：上方分頁（首頁／各清單／全部），下方內容
class AidokuDiscoverView extends StatefulWidget {
  final InstalledAidoku source;
  const AidokuDiscoverView({super.key, required this.source});

  @override
  State<AidokuDiscoverView> createState() => AidokuDiscoverViewState();
}

class AidokuDiscoverViewState extends State<AidokuDiscoverView> {
  bool _ready = false;
  bool _hasHome = false;
  List<AListing> _listings = [];
  int _tab = 0;
  String _query = '';

  /// 改過書源設定後 +1，讓內容重新載入
  int _gen = 0;
  final _searchCtl = TextEditingController();

  InstalledAidoku get s => widget.source;

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void didUpdateWidget(covariant AidokuDiscoverView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source.id != widget.source.id) {
      _ready = false;
      _tab = 0;
      _query = '';
      _searchCtl.clear();
      _init();
    }
  }

  @override
  void dispose() {
    _searchCtl.dispose();
    super.dispose();
  }

  int _initialization = 0;
  Future<void> _init() async {
    final revision = ++_initialization;
    final source = s;
    final mgr = AidokuManager.instance;
    var home = false;
    var listings = <AListing>[];
    try {
      home = await mgr.hasHome(source);
      listings = await mgr.listingsOf(source);
    } catch (_) {}
    if (!mounted || revision != _initialization) return;
    setState(() {
      _hasHome = home;
      _listings = listings;
      _ready = true;
    });
  }

  /// 重新載入（改過書源設定後）
  void reload() {
    setState(() {
      _ready = false;
      _gen++;
    });
    _init();
  }

  /// 在這個書源搜尋（上方的搜尋鈕呼叫）；空白送出就回到「全部」
  Future<void> startSearch() async {
    _searchCtl.text = _query;
    final q = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('在「${s.name}」搜尋'),
        content: TextField(
          controller: _searchCtl,
          autofocus: true,
          textInputAction: TextInputAction.search,
          decoration: const InputDecoration(hintText: '書名、作者', prefixIcon: Icon(Icons.search)),
          onSubmitted: (v) => Navigator.pop(c, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(c, _searchCtl.text), child: const Text('搜尋')),
        ],
      ),
    );
    if (q == null || !mounted) return;
    setState(() {
      _query = q.trim();
      _tab = _tabs.length - 1;
    });
  }

  /// 這個書源的設定（登入、驗證、書源選項），從下方拉出；關掉後重新載入
  Future<void> _openSettings() async {
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: false,
      clipBehavior: Clip.antiAlias,
      builder: (c) => SizedBox(height: MediaQuery.of(c).size.height * 0.82, child: AidokuSettingsPage(source: s)),
    );
    if (mounted) reload();
  }

  /// 分頁：首頁、清單…、全部（搜尋）
  List<String> get _tabs => [if (_hasHome) '首頁', for (final l in _listings) l.name, _query.isEmpty ? '全部' : '搜尋「$_query」'];

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (!_ready) return const Center(child: CircularProgressIndicator());
    final tabs = _tabs;
    final tab = _tab.clamp(0, tabs.length - 1);
    final homeOffset = _hasHome ? 1 : 0;
    final Widget body;
    if (_hasHome && tab == 0) {
      body = AidokuHomeView(key: ValueKey('home-${s.id}-$_gen'), source: s);
    } else if (tab - homeOffset < _listings.length) {
      final l = _listings[tab - homeOffset];
      body = AidokuBookGrid(key: ValueKey('l-${s.id}-${l.id}-$_gen'), loader: (p) => AidokuManager.instance.mangaList(s, l, p));
    } else {
      final q = _query;
      body = AidokuBookGrid(key: ValueKey('q-${s.id}-$q-$_gen'), loader: (p) => AidokuManager.instance.searchFiltered(s, q, p, const []));
    }
    return Column(children: [
      // 分頁（文字＋底線）；右邊灰底「設定」打開這個書源的設定
      Container(
        height: 44,
        decoration: BoxDecoration(border: Border(bottom: BorderSide(color: cs.outlineVariant))),
        child: Row(children: [
          Expanded(
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(left: 20, right: 8),
              itemCount: tabs.length,
              separatorBuilder: (_, __) => const SizedBox(width: 18),
              itemBuilder: (_, i) => InkWell(
                onTap: () => setState(() => _tab = i),
                child: Container(
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    border: Border(bottom: BorderSide(color: i == tab ? cs.onSurface : Colors.transparent, width: 2)),
                  ),
                  child: Text(tabs[i],
                      style: TextStyle(
                          fontSize: 15,
                          fontWeight: i == tab ? FontWeight.w700 : FontWeight.w400,
                          color: i == tab ? cs.onSurface : cs.onSurfaceVariant)),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 16, bottom: 6),
            child: Material(
              color: cs.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(10),
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: _openSettings,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.tune, size: 16, color: cs.onSurface),
                    const SizedBox(width: 5),
                    Text('設定', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: cs.onSurface)),
                  ]),
                ),
              ),
            ),
          ),
        ]),
      ),
      const SizedBox(height: 4),
      Expanded(child: body),
    ]);
  }
}

// ───────────────────────── 首頁版面 ─────────────────────────

class AidokuHomeView extends StatefulWidget {
  final InstalledAidoku source;
  const AidokuHomeView({super.key, required this.source});

  @override
  State<AidokuHomeView> createState() => _AidokuHomeViewState();
}

class _AidokuHomeViewState extends State<AidokuHomeView> {
  AHomeLayout? _layout;
  Object? _error;
  bool _loading = true;

  InstalledAidoku get s => widget.source;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final l = await AidokuManager.instance.home(s, onPartial: (l) {
        if (mounted) setState(() => _layout = l);
      });
      if (mounted) setState(() => _layout = l);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    final layout = _layout;
    if (_error != null && (layout == null || layout.components.every((c) => c.isEmpty))) {
      return EmptyHint(
        icon: Icons.error_outline,
        title: '首頁載入失敗',
        message: friendlyError(_error!),
        action: AidokuErrorAction(error: _error, retry: _load),
      );
    }
    if (layout == null) return const Center(child: CircularProgressIndicator());
    final comps = layout.components;
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.builder(
        padding: const EdgeInsets.only(bottom: 32),
        itemCount: comps.length + (_loading ? 1 : 0),
        itemBuilder: (context, i) {
          if (i >= comps.length) {
            return const Padding(padding: EdgeInsets.all(20), child: Center(child: CircularProgressIndicator()));
          }
          return AidokuHomeSection(source: s, component: comps[i]);
        },
      ),
    );
  }
}

/// 首頁的一個區塊
class AidokuHomeSection extends StatelessWidget {
  final InstalledAidoku source;
  final AHomeComponent component;
  const AidokuHomeSection({super.key, required this.source, required this.component});

  @override
  Widget build(BuildContext context) {
    final c = component;
    final body = c.isEmpty
        ? const _Placeholder()
        : switch (c.kind) {
            0 => _Banner(source: source, c: c),
            1 => _BigScroller(source: source, c: c),
            2 => _Scroller(source: source, links: c.links),
            3 => _RankList(source: source, c: c),
            4 => _ChapterList(source: source, c: c),
            5 => _Filters(source: source, c: c),
            _ => _Links(source: source, links: c.links),
          };
    final showHeader = (c.title ?? '').isNotEmpty && c.kind != 0;
    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (showHeader) _Header(source: source, c: c),
        body,
      ]),
    );
  }
}

class _Header extends StatelessWidget {
  final InstalledAidoku source;
  final AHomeComponent c;
  const _Header({required this.source, required this.c});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final l = c.listing;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 4, 6),
      child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(c.title!, style: serifStyle(size: 18, color: cs.onSurface)),
            if ((c.subtitle ?? '').isNotEmpty) Text(c.subtitle!, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
          ]),
        ),
        if (l != null)
          TextButton(
            onPressed: () => openAidokuListing(context, source, l),
            child: const Row(mainAxisSize: MainAxisSize.min, children: [Text('更多'), Icon(Icons.chevron_right, size: 18)]),
          ),
      ]),
    );
  }
}

class _Placeholder extends StatelessWidget {
  const _Placeholder();
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return SizedBox(
      height: 150,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: 5,
        separatorBuilder: (_, __) => const SizedBox(width: 12),
        itemBuilder: (_, __) => Container(
          width: 100,
          decoration: BoxDecoration(color: cs.surfaceContainerHigh, borderRadius: BorderRadius.circular(8)),
        ),
      ),
    );
  }
}

/// 網路圖片（帶書源的 Referer；測試時可換成本機圖）
Widget aidokuImage(InstalledAidoku s, String? url, {BoxFit fit = BoxFit.cover}) {
  if (url == null || url.isEmpty) return const ColoredBox(color: Color(0x22888888));
  final o = BookCover.imageOverride?.call(url);
  final ImageProvider p = o ?? AidokuNetImage(s.id, url);
  return Image(
    image: p,
    fit: fit,
    errorBuilder: (_, __, ___) => const ColoredBox(color: Color(0x22888888), child: Center(child: Icon(Icons.broken_image_outlined))),
  );
}

/// 點連結：作品 → 詳情、清單 → 清單頁、網址 → 先問書源是不是作品，不是就開瀏覽器
Future<void> openAidokuLink(BuildContext context, InstalledAidoku s, ALink link) async {
  final mgr = AidokuManager.instance;
  if (link.manga != null) {
    final b = mgr.toBook(s, link.manga!);
    await Navigator.push(context, MaterialPageRoute(builder: (_) => BookDetailPage(book: b)));
    return;
  }
  if (link.listing != null) return openAidokuListing(context, s, link.listing!);
  final url = link.url;
  if (url == null || url.isEmpty) return;
  try {
    final b = await mgr.bookFromUrl(s, url);
    if (b != null && context.mounted) {
      await Navigator.push(context, MaterialPageRoute(builder: (_) => BookDetailPage(book: b)));
      return;
    }
  } catch (_) {}
  if (context.mounted && BrowserPage.supported) {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => BrowserPage(url: url, title: link.title)));
  }
}

Future<void> openAidokuListing(BuildContext context, InstalledAidoku s, AListing l) => Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => Scaffold(
          appBar: AppBar(title: Text(l.name)),
          body: AidokuBookGrid(loader: (p) => AidokuManager.instance.mangaList(s, l, p)),
        ),
      ),
    );

/// 輪播大圖
class _Banner extends StatefulWidget {
  final InstalledAidoku source;
  final AHomeComponent c;
  const _Banner({required this.source, required this.c});
  @override
  State<_Banner> createState() => _BannerState();
}

class _BannerState extends State<_Banner> {
  final _pc = PageController();
  Timer? _timer;
  int _page = 0;

  @override
  void initState() {
    super.initState();
    final sec = widget.c.autoScroll;
    if (sec != null && sec > 0 && widget.c.links.length > 1) {
      _timer = Timer.periodic(Duration(milliseconds: (sec * 1000).round().clamp(1500, 60000)), (_) {
        if (!_pc.hasClients) return;
        final next = (_page + 1) % widget.c.links.length;
        _pc.animateToPage(next, duration: const Duration(milliseconds: 400), curve: Curves.easeOut);
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _pc.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final cs = Theme.of(context).colorScheme;
    final ratio = (c.width ?? 0) > 0 && (c.height ?? 0) > 0 ? c.width! / c.height! : 16 / 7;
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth - 32;
      final h = (w / ratio).clamp(100.0, 320.0);
      return Column(children: [
        SizedBox(
          height: h,
          child: PageView.builder(
            controller: _pc,
            itemCount: c.links.length,
            onPageChanged: (i) => setState(() => _page = i),
            itemBuilder: (_, i) {
              final l = c.links[i];
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: GestureDetector(
                  onTap: () => openAidokuLink(context, widget.source, l),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: Stack(fit: StackFit.expand, children: [
                      aidokuImage(widget.source, l.imageUrl ?? l.manga?.cover),
                      if (l.title.isNotEmpty)
                        Align(
                          alignment: Alignment.bottomLeft,
                          child: Container(
                            width: double.infinity,
                            padding: const EdgeInsets.fromLTRB(14, 24, 14, 10),
                            decoration: const BoxDecoration(
                              gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Colors.transparent, Colors.black54]),
                            ),
                            child: Text(l.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                          ),
                        ),
                    ]),
                  ),
                ),
              );
            },
          ),
        ),
        if (c.links.length > 1)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              for (var i = 0; i < c.links.length && i < 12; i++)
                AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  margin: const EdgeInsets.symmetric(horizontal: 3),
                  width: i == _page ? 16 : 6,
                  height: 6,
                  decoration: BoxDecoration(
                    color: i == _page ? cs.primary : cs.outlineVariant,
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
            ]),
          ),
      ]);
    });
  }
}

/// 大卡片輪播（封面＋簡介）
class _BigScroller extends StatelessWidget {
  final InstalledAidoku source;
  final AHomeComponent c;
  const _BigScroller({required this.source, required this.c});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return SizedBox(
      height: 212,
      child: PageView.builder(
        controller: PageController(viewportFraction: 0.9),
        itemCount: c.mangas.length,
        itemBuilder: (_, i) {
          final m = c.mangas[i];
          final b = AidokuManager.instance.toBook(source, m);
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Material(
              color: cs.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(16),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => BookDetailPage(book: b))),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    BookCover(book: b, width: 124),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(m.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                        const SizedBox(height: 4),
                        if (b.author.isNotEmpty)
                          Text(b.author, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: cs.primary)),
                        const SizedBox(height: 6),
                        Expanded(
                          child: Text((m.description ?? '').trim(),
                              maxLines: 6, overflow: TextOverflow.fade, style: TextStyle(fontSize: 12, height: 1.4, color: cs.onSurfaceVariant)),
                        ),
                        if ((m.tags ?? const []).isNotEmpty)
                          Text(m.tags!.take(3).join(' · '), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
                      ]),
                    ),
                  ]),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// 橫向捲動的封面
class _Scroller extends StatelessWidget {
  final InstalledAidoku source;
  final List<ALink> links;
  const _Scroller({required this.source, required this.links});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return SizedBox(
      height: 196,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: links.length,
        separatorBuilder: (_, __) => const SizedBox(width: 12),
        itemBuilder: (_, i) {
          final l = links[i];
          final m = l.manga;
          return SizedBox(
            width: 100,
            child: GestureDetector(
              onTap: () => openAidokuLink(context, source, l),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                m != null
                    ? BookCover(book: AidokuManager.instance.toBook(source, m), width: 100)
                    : ClipRRect(borderRadius: BorderRadius.circular(6), child: SizedBox(width: 100, height: 138, child: aidokuImage(source, l.imageUrl))),
                const SizedBox(height: 6),
                Text(l.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, height: 1.25)),
                if ((l.subtitle ?? '').isNotEmpty)
                  Text(l.subtitle!, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
              ]),
            ),
          );
        },
      ),
    );
  }
}

/// 一排一排的清單（排行榜會有名次），每頁幾列、可左右滑
class _RankList extends StatelessWidget {
  final InstalledAidoku source;
  final AHomeComponent c;
  const _RankList({required this.source, required this.c});

  @override
  Widget build(BuildContext context) {
    final rows = (c.pageSize ?? 0) > 0 ? c.pageSize!.clamp(1, 10) : 4;
    final pages = (c.links.length / rows).ceil();
    const rowH = 84.0;
    return SizedBox(
      height: rowH * (c.links.length < rows ? c.links.length : rows),
      child: PageView.builder(
        controller: PageController(viewportFraction: pages > 1 ? 0.92 : 1),
        padEnds: false,
        itemCount: pages,
        itemBuilder: (_, p) => Column(children: [
          for (var i = p * rows; i < (p + 1) * rows && i < c.links.length; i++)
            SizedBox(height: rowH, child: _row(context, i, c.links[i])),
        ]),
      ),
    );
  }

  Widget _row(BuildContext context, int i, ALink l) {
    final cs = Theme.of(context).colorScheme;
    final m = l.manga;
    final rankColor = switch (i) { 0 => const Color(0xFFE5A100), 1 => const Color(0xFF9AA4AE), 2 => const Color(0xFFC27C4E), _ => cs.onSurfaceVariant };
    return InkWell(
      onTap: () => openAidokuLink(context, source, l),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
        child: Row(children: [
          if (c.ranking)
            SizedBox(
              width: 30,
              child: Text('${i + 1}', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900, color: rankColor, fontStyle: FontStyle.italic)),
            ),
          m != null
              ? BookCover(book: AidokuManager.instance.toBook(source, m), width: 52)
              : ClipRRect(borderRadius: BorderRadius.circular(6), child: SizedBox(width: 52, height: 72, child: aidokuImage(source, l.imageUrl))),
          const SizedBox(width: 12),
          Expanded(
            child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(l.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 3),
              Text(
                (l.subtitle ?? '').isNotEmpty ? l.subtitle! : [...?m?.authors, ...?m?.tags?.take(2)].join(' · '),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// 最新章節（作品＋章節）
class _ChapterList extends StatelessWidget {
  final InstalledAidoku source;
  final AHomeComponent c;
  const _ChapterList({required this.source, required this.c});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final n = (c.pageSize ?? 0) > 0 ? c.pageSize!.clamp(1, 20) : 6;
    final list = c.chapters.take(n * 2).toList();
    return Column(children: [
      for (final e in list)
        InkWell(
          onTap: () => Navigator.push(context,
              MaterialPageRoute(builder: (_) => BookDetailPage(book: AidokuManager.instance.toBook(source, e.manga)))),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
            child: Row(children: [
              BookCover(book: AidokuManager.instance.toBook(source, e.manga), width: 46),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(e.manga.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 3),
                  Text(e.chapter.displayTitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: cs.primary)),
                ]),
              ),
              if (e.chapter.dateUploaded != null)
                Text(_ago(e.chapter.dateUploaded!), style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
            ]),
          ),
        ),
    ]);
  }

  static String _ago(int sec) {
    final d = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(sec * 1000));
    if (d.inMinutes < 60) return '${d.inMinutes.clamp(1, 59)} 分鐘前';
    if (d.inHours < 24) return '${d.inHours} 小時前';
    if (d.inDays < 30) return '${d.inDays} 天前';
    final t = DateTime.fromMillisecondsSinceEpoch(sec * 1000);
    return '${t.year}/${t.month}/${t.day}';
  }
}

/// 分類標籤：點了用這個條件搜尋
class _Filters extends StatelessWidget {
  final InstalledAidoku source;
  final AHomeComponent c;
  const _Filters({required this.source, required this.c});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Wrap(spacing: 8, runSpacing: 8, children: [
        for (final f in c.filters)
          ActionChip(
            label: Text(f.title),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => Scaffold(
                  appBar: AppBar(title: Text(f.title)),
                  body: AidokuBookGrid(
                    loader: (p) => f.values == null
                        ? AidokuManager.instance.searchFiltered(source, f.title, p, const [])
                        : AidokuManager.instance.searchFiltered(source, '', p, f.values!),
                  ),
                ),
              ),
            ),
          ),
      ]),
    );
  }
}

/// 一般連結
class _Links extends StatelessWidget {
  final InstalledAidoku source;
  final List<ALink> links;
  const _Links({required this.source, required this.links});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Column(children: [
      for (final l in links)
        ListTile(
          dense: true,
          leading: l.imageUrl == null
              ? Icon(l.listing != null ? Icons.list_alt : Icons.link, color: cs.primary)
              : ClipRRect(borderRadius: BorderRadius.circular(6), child: SizedBox(width: 36, height: 36, child: aidokuImage(source, l.imageUrl))),
          title: Text(l.title),
          subtitle: (l.subtitle ?? '').isEmpty ? null : Text(l.subtitle!),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => openAidokuLink(context, source, l),
        ),
    ]);
  }
}

// ───────────────────────── 書單格狀（清單、搜尋）─────────────────────────

class AidokuBookGrid extends StatefulWidget {
  final BookPageLoader loader;
  const AidokuBookGrid({super.key, required this.loader});

  @override
  State<AidokuBookGrid> createState() => _AidokuBookGridState();
}

class _AidokuBookGridState extends State<AidokuBookGrid> {
  final _books = <Book>[];
  int _page = 1;
  bool _more = true, _loading = false;
  Object? _error;
  int _req = 0;

  @override
  void initState() {
    super.initState();
    _load(reset: true);
  }

  Future<void> _load({bool reset = false}) async {
    if (reset) {
      _req++;
      _books.clear();
      _page = 1;
      _more = true;
      _error = null;
      _loading = false;
    }
    if (_loading || !_more) return;
    final id = _req;
    setState(() => _loading = true);
    try {
      final (list, more) = await widget.loader(_page);
      if (id != _req || !mounted) return;
      final known = _books.map((b) => b.bookUrl).toSet();
      setState(() {
        _books.addAll(list.where((b) => known.add(b.bookUrl)));
        _page++;
        _more = more && list.isNotEmpty;
        _loading = false;
      });
    } catch (e) {
      if (id != _req || !mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (_error != null && _books.isEmpty) {
      return EmptyHint(
        icon: Icons.error_outline,
        title: '讀取失敗',
        message: friendlyError(_error!),
        action: AidokuErrorAction(error: _error, retry: () => _load(reset: true)),
      );
    }
    if (!_loading && _books.isEmpty) {
      return EmptyHint(
        icon: Icons.search_off,
        title: '沒有找到作品',
        action: OutlinedButton(onPressed: () => _load(reset: true), child: const Text('重新整理')),
      );
    }
    return NotificationListener<ScrollNotification>(
      onNotification: (n) {
        if (n.metrics.pixels > n.metrics.maxScrollExtent - 600) _load();
        return false;
      },
      child: CustomScrollView(slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          sliver: SliverGrid(
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 130,
              mainAxisSpacing: 16,
              crossAxisSpacing: 14,
              childAspectRatio: 0.52,
            ),
            delegate: SliverChildBuilderDelegate(
              (context, i) {
                final b = _books[i];
                return GestureDetector(
                  onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => BookDetailPage(book: b))),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    LayoutBuilder(builder: (_, c) => BookCover(book: b, width: c.maxWidth)),
                    const SizedBox(height: 8),
                    Text(b.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                  ]),
                );
              },
              childCount: _books.length,
            ),
          ),
        ),
        if (_loading)
          const SliverToBoxAdapter(child: Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))),
        if (_error != null && _books.isNotEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 24),
              child: Center(
                  child: AidokuErrorAction(
                      error: _error,
                      retry: () {
                        setState(() => _error = null);
                        _load();
                      })),
            ),
          ),
        if (!_loading && !_more && _books.isNotEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 40),
              child: Center(child: Text('沒有更多了', style: TextStyle(color: cs.onSurfaceVariant))),
            ),
          ),
      ]),
    );
  }
}
