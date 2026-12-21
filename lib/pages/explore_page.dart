import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../aidoku/aidoku_manager.dart';
import '../engine/kv_store.dart';
import '../engine/web_book.dart';
import '../models/book.dart';
import '../models/book_source.dart';
import '../services/app_locale.dart';
import '../store.dart';
import '../ui/app_host.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'aidoku_discover.dart';
import 'book_detail_page.dart';
import 'search_page.dart';

/// 發現頁：選書源 → 工具列（下拉選單 / 輸入框 / 按鈕）＋分類 → 書單（往下捲自動載入下一頁）。
class ExplorePage extends StatefulWidget {
  const ExplorePage({super.key});

  @override
  State<ExplorePage> createState() => _ExplorePageState();
}

class _ExplorePageState extends State<ExplorePage> {
  BookSource? _source;

  /// 選的是 Aidoku 書源時（用書源自己的首頁版面）
  InstalledAidoku? _aidoku;

  List<InstalledAidoku> get _aidokuSources => AidokuManager.instance.installed.where((s) => s.enabled).toList();

  void _selectAidoku(InstalledAidoku s) {
    KvStore.instance.put('exploreSource', '$aidokuOriginPrefix${s.id}');
    KvStore.instance.put('exploreAidoku', s.id);
    setState(() {
      _aidoku = s;
      _source = null;
      _kinds = [];
      _kind = null;
      _books.clear();
    });
  }
  List<ExploreKind> _kinds = [];
  ExploreKind? _kind;
  Map<String, dynamic> _info = {};
  final _books = <Book>[];
  int _page = 1;
  bool _loadingKinds = false;
  bool _loadingBooks = false;
  bool _end = false;
  bool _kindsOpen = true;
  String? _error;
  int _req = 0;

  List<BookSource> get _sources =>
      AppStore.instance.sources.where((s) => s.enabled && s.enabledExplore && s.exploreUrl.isNotEmpty && !AppStore.instance.isHidden(s)).toList();

  @override
  void initState() {
    super.initState();
    exploreRefresh.addListener(_onRefreshRequest);
    final last = KvStore.instance.get('exploreSource');
    final list = _sources;
    AidokuManager.instance.load();
    final a = last != null && last.startsWith(aidokuOriginPrefix)
        ? _aidokuSources.where((x) => '$aidokuOriginPrefix${x.id}' == last).firstOrNull
        : null;
    final s = list.where((x) => x.url == last).firstOrNull ?? list.firstOrNull;
    if (a != null) {
      _aidoku = a;
    } else if (s != null) {
      // 先完成首幀切頁繪製，下一幀再執行書源 exploreUrl JS，避免切到「發現」時卡頓
      _source = s;
      _loadingKinds = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _source?.url == s.url) _selectSource(s);
      });
    } else if (_aidokuSources.isNotEmpty) {
      _aidoku = _aidokuSources.first;
    }
  }

  @override
  void dispose() {
    exploreRefresh.removeListener(_onRefreshRequest);
    super.dispose();
  }

  void _onRefreshRequest() {
    if (_source != null && exploreRefresh.value.$1 == _source!.url) _loadKinds(keepSelection: true, refresh: true);
  }

  /// 切換「一般書源／Aidoku」：各自回到上次看的書源
  void _switchMode(bool aidoku) {
    if (aidoku == (_aidoku != null)) return;
    if (aidoku) {
      final list = _aidokuSources;
      final last = KvStore.instance.get('exploreAidoku');
      final a = list.where((x) => x.id == last).firstOrNull ?? list.firstOrNull;
      if (a != null) _selectAidoku(a);
    } else {
      final list = _sources;
      final last = KvStore.instance.get('exploreLegado');
      final s = list.where((x) => x.url == last).firstOrNull ?? list.firstOrNull;
      if (s != null) _selectSource(s);
    }
  }

  /// 標題右邊的小切換：一般書源／Aidoku（灰底、選中的是白色膠囊）
  Widget _modeSwitch(bool aidoku) {
    final cs = Theme.of(context).colorScheme;
    Widget seg(String label, bool value) {
      final on = aidoku == value;
      return GestureDetector(
        onTap: () => on ? null : _switchMode(value),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          height: 34,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: on ? cs.surfaceContainerLow : Colors.transparent,
            borderRadius: BorderRadius.circular(17),
            boxShadow: on ? [BoxShadow(color: Colors.black.withValues(alpha: 0.1), blurRadius: 3, offset: const Offset(0, 1))] : null,
          ),
          child: Text(label,
              style: TextStyle(
                  fontSize: 13, fontWeight: on ? FontWeight.w700 : FontWeight.w400, color: on ? cs.onSurface : cs.onSurfaceVariant)),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(color: cs.surfaceContainerHigh, borderRadius: BorderRadius.circular(20)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [seg('一般書源', false), seg('Aidoku', true)]),
    );
  }

  final _discover = GlobalKey<AidokuDiscoverViewState>();

  /// 白色圓形小按鈕（搜尋、切換版面）
  Widget _roundButton(IconData icon, String tip, VoidCallback onTap) {
    final cs = Theme.of(context).colorScheme;
    return Tooltip(
      message: tip,
      child: Material(
        color: cs.surfaceContainerLow,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(width: 48, height: 48, child: Icon(icon, size: 21, color: cs.onSurface)),
        ),
      ),
    );
  }

  Future<void> _selectSource(BookSource s) async {
    KvStore.instance.put('exploreSource', s.url);
    KvStore.instance.put('exploreLegado', s.url);
    try {
      _info = Map<String, dynamic>.from(jsonDecode(KvStore.instance.get('exploreInfo_${s.url}') ?? '{}'));
    } catch (_) {
      _info = {};
    }
    setState(() {
      _source = s;
      _aidoku = null;
      _kinds = [];
      _kind = null;
      _books.clear();
    });
    await _loadKinds();
  }

  Future<void> _loadKinds({bool keepSelection = false, bool refresh = false}) async {
    final s = _source;
    if (s == null) return;
    final id = ++_req;
    final keep = keepSelection ? _kind?.title : null;
    setState(() {
      _loadingKinds = true;
      _error = null;
    });
    try {
      final kinds = await WebBook(s).exploreKinds(refresh: refresh);
      if (id != _req || !mounted) return;
      for (final k in kinds) {
        if (k.type == 'select' || k.type == 'text') _info.putIfAbsent(k.title, () => k.defaultValue);
      }
      final links = kinds.where(_isCategory).toList();
      setState(() {
        _kinds = kinds;
        _loadingKinds = false;
      });
      final pick = links.where((k) => k.title == keep).firstOrNull ?? links.firstOrNull;
      if (pick != null) {
        _selectKind(pick);
      } else {
        setState(() => _books.clear());
      }
    } catch (e) {
      if (id == _req && mounted) {
        setState(() {
          _error = friendlyError(e);
          _loadingKinds = false;
        });
      }
    }
  }

  static bool _isCategory(ExploreKind k) => k.isLink && k.url.trim().isNotEmpty && !k.isScriptLink;

  void _selectKind(ExploreKind k) {
    _req++;
    setState(() {
      _kind = k;
      _books.clear();
      _page = 1;
      _end = false;
      _error = null;
      _loadingBooks = false;
    });
    _loadMore();
  }

  Future<void> _loadMore() async {
    final s = _source, k = _kind;
    if (s == null || k == null || _loadingBooks || _end) return;
    final id = _req;
    setState(() => _loadingBooks = true);
    try {
      final list = await WebBook(s).explore(k.url, page: _page);
      if (id != _req || !mounted) return;
      final known = _books.map((b) => b.bookUrl).toSet();
      final fresh = list.where((b) => !known.contains(b.bookUrl)).toList();
      setState(() {
        _books.addAll(fresh);
        _page++;
        _end = fresh.isEmpty || !k.url.contains('page');
        _loadingBooks = false;
      });
    } catch (e) {
      if (id == _req && mounted) {
        setState(() {
          _error = friendlyError(e);
          _loadingBooks = false;
        });
      }
    }
  }

  /// 執行按鈕 / 選單 / 文字框 / {{js}} 連結的動作
  Future<void> _run(String action) async {
    final s = _source;
    if (s == null || action.trim().isEmpty) return;
    KvStore.instance.put('exploreInfo_${s.url}', jsonEncode(_info));
    try {
      await WebBook(s).exploreAction(action, Map.of(_info));
    } catch (e) {
      if (mounted) toast(context, '執行失敗：${friendlyError(e)}');
    }
  }

  // ───────────────────────── 畫面 ─────────────────────────

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([AppStore.instance, AidokuManager.instance]),
      builder: (context, _) {
        final sources = _sources;
        final aidoku = _aidokuSources;
        if (_source != null && !sources.any((s) => s.url == _source!.url)) {
          _source = null;
          if (sources.isNotEmpty) scheduleMicrotask(() => _selectSource(sources.first));
        }
        if (_aidoku != null && !aidoku.any((s) => s.id == _aidoku!.id)) {
          _aidoku = null;
          if (sources.isNotEmpty && _source == null) scheduleMicrotask(() => _selectSource(sources.first));
        }
        final cs = Theme.of(context).colorScheme;
        final aidokuMode = _aidoku != null;
        final both = sources.isNotEmpty && aidoku.isNotEmpty;
        // 一般書源、Aidoku 書源分開：上面切換，下面只列目前這一種
        final picker = Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
          child: Row(children: [
          Expanded(child: _SourcePicker(
            sources: aidokuMode ? const [] : sources,
            current: _source,
            onPick: _selectSource,
            loading: _loadingKinds,
            aidoku: aidokuMode ? aidoku : const [],
            currentAidoku: _aidoku,
            onPickAidoku: _selectAidoku,
          )),
          if (!aidokuMode) ...[
            const SizedBox(width: 8),
            _roundButton(
                AppStore.instance.getS('exploreLayout') == 'list' ? Icons.grid_view_outlined : Icons.view_agenda_outlined,
                '切換版面',
                () => AppStore.instance.set('exploreLayout', AppStore.instance.getS('exploreLayout') == 'list' ? 'grid' : 'list')),
          ],
          const SizedBox(width: 8),
          _roundButton(Icons.search, aidokuMode ? '在這個書源搜尋' : '搜尋', () {
            if (aidokuMode) {
              _discover.currentState?.startSearch();
            } else {
              Navigator.push(context, MaterialPageRoute(builder: (_) => const SearchPage()));
            }
          }),
          ]),
        );
        const barHeight = 58.0;
        final modeAction = [if (both) Padding(padding: const EdgeInsets.only(right: 16), child: _modeSwitch(aidokuMode))];
        if (_aidoku != null) {
          return Scaffold(
            appBar: AppBar(
              toolbarHeight: 64,
              title: Text(tr('發現'), style: serifStyle(size: 30, letterSpacing: 1, color: Theme.of(context).colorScheme.onSurface)),
              actions: modeAction,
              bottom: PreferredSize(preferredSize: const Size.fromHeight(barHeight), child: picker),
            ),
            body: AidokuDiscoverView(key: _discover, source: _aidoku!),
          );
        }
        return Scaffold(
          body: sources.isEmpty && aidoku.isEmpty
              ? const SafeArea(
                  child: EmptyHint(
                    icon: Icons.explore_off_outlined,
                    title: '沒有可用的發現頁',
                    message: '匯入有「發現」的書源後，這裡會出現書單。',
                  ),
                )
              : NotificationListener<ScrollNotification>(
                  onNotification: (n) {
                    if (n.metrics.pixels > n.metrics.maxScrollExtent - 500) _loadMore();
                    return false;
                  },
                  child: RefreshIndicator(
                    onRefresh: () => _loadKinds(keepSelection: true, refresh: true),
                    child: CustomScrollView(slivers: [
                      SliverAppBar(
                        floating: true,
                        toolbarHeight: 64,
                        title: Text(tr('發現'), style: serifStyle(size: 30, letterSpacing: 1, color: Theme.of(context).colorScheme.onSurface)),
                        actions: modeAction,
                        bottom: PreferredSize(
                          preferredSize: const Size.fromHeight(barHeight),
                          child: picker,
                        ),
                      ),
                      ..._kindsPanel(cs),
                      ..._bookGrid(cs),
                    ]),
                  ),
                ),
        );
      },
    );
  }

  /// 發現項目依書源原本的順序排列（和 Legado 一樣）：
  /// 分隔標題佔滿一行，分類依 layout_flexBasisPercent 排成幾欄，下拉／輸入／按鈕夾在其中。
  List<Widget> _kindsPanel(ColorScheme cs) {
    final items = _kinds.where((k) => k.title.trim().isNotEmpty && k.title.trim() != '--').toList();
    if (items.isEmpty) return const [];
    if (!_kindsOpen) {
      return [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 2),
            child: Material(
              color: cs.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(22),
              child: InkWell(
                borderRadius: BorderRadius.circular(22),
                onTap: () => setState(() => _kindsOpen = true),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(18, 12, 14, 12),
                  child: Row(children: [
                    Icon(Icons.category_outlined, size: 18, color: cs.onSurfaceVariant),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(_kind?.title ?? tr('選擇分類'),
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
                    ),
                    Text(tr('全部分類'), style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
                    Icon(Icons.expand_more, color: cs.onSurfaceVariant),
                  ]),
                ),
              ),
            ),
          ),
        ),
      ];
    }
    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
          child: LayoutBuilder(builder: (context, c) {
            const gap = 10.0;
            final full = c.maxWidth;
            double cols(double basis) {
              final n = (1 / basis).floor().clamp(1, 5);
              return ((full - gap * (n - 1)) / n).floorToDouble();
            }

            Widget sized(ExploreKind k, Widget child) {
              if (k.basis > 0 && k.basis < 1) return SizedBox(width: cols(k.basis), child: child);
              if (k.basis >= 1) return SizedBox(width: full, child: child);
              return switch (k.type) {
                'select' || 'text' => SizedBox(width: full, child: child),
                'button' || 'toggle' => SizedBox(width: cols(0.5), child: child),
                _ when k.isScriptLink => SizedBox(width: cols(0.5), child: child),
                _ when !_isCategory(k) => SizedBox(width: full, child: child), // 分隔標題
                _ => child, // 沒指定寬度的分類：依文字寬度
              };
            }

            return Wrap(spacing: gap, runSpacing: gap, children: [
              for (final k in items) sized(k, _isCategory(k) ? _pill(k, cs) : _control(k, cs)),
            ]);
          }),
        ),
      ),
      if (_kind != null)
        SliverToBoxAdapter(
          child: Center(
            child: TextButton.icon(
              icon: const Icon(Icons.expand_less),
              label: const Text('收起分類'),
              onPressed: () => setState(() => _kindsOpen = false),
            ),
          ),
        ),
    ];
  }

  /// 分類按鈕／分隔標題共用的膠囊外觀
  Widget _pill(ExploreKind k, ColorScheme cs, {bool header = false}) {
    final selected = !header && _kind?.title == k.title && _kind?.url == k.url;
    return Material(
      color: selected ? cs.primary : cs.surfaceContainerHighest.withValues(alpha: header ? 0.75 : 1),
      borderRadius: BorderRadius.circular(22),
      child: InkWell(
        borderRadius: BorderRadius.circular(22),
        onTap: header
            ? null
            : () {
                _selectKind(k);
                setState(() => _kindsOpen = false);
              },
        child: Container(
          constraints: const BoxConstraints(minHeight: 42),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Text(
            k.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 15,
              fontWeight: header ? FontWeight.w700 : FontWeight.w500,
              color: selected ? cs.onPrimary : (header ? cs.onSurfaceVariant : cs.onSurface),
            ),
          ),
        ),
      ),
    );
  }

  Widget _control(ExploreKind k, ColorScheme cs) {
    final label = k.viewName.isNotEmpty ? k.viewName : k.title;
    switch (k.type) {
      case 'select':
        final value = '${_info[k.title] ?? k.defaultValue}';
        final options = {...k.chars, if (value.isNotEmpty) value}.toList();
        return _Field(
          label: k.title,
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              value: options.contains(value) ? value : null,
              isExpanded: true,
              isDense: true,
              hint: Text(label),
              borderRadius: BorderRadius.circular(12),
              items: [for (final o in options) DropdownMenuItem(value: o, child: Text(o, overflow: TextOverflow.ellipsis))],
              onChanged: (v) {
                if (v == null) return;
                setState(() => _info[k.title] = v);
                _run(k.action);
              },
            ),
          ),
        );
      case 'text':
        return TextField(
          controller: TextEditingController(text: '${_info[k.title] ?? ''}'),
          textInputAction: TextInputAction.done,
          decoration: InputDecoration(hintText: label, isDense: true, prefixIcon: const Icon(Icons.edit_outlined, size: 18)),
          onChanged: (v) => _info[k.title] = v,
          onSubmitted: (v) {
            _info[k.title] = v;
            _run(k.action);
          },
        );
      case 'button':
      case 'toggle':
        return FilledButton(
          style: neutralButton(cs, height: 42),
          onPressed: () => _run(k.action),
          child: Text(k.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        );
      default:
        if (k.isScriptLink) {
          return OutlinedButton.icon(
            style: OutlinedButton.styleFrom(minimumSize: const Size(0, 42), padding: const EdgeInsets.symmetric(horizontal: 8)),
            icon: const Icon(Icons.open_in_new, size: 16),
            label: Text(k.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            onPressed: () => _run(k.url),
          );
        }
        // 沒有網址的項目是分隔標題
        return _pill(k, cs, header: true);
    }
  }



  List<Widget> _bookGrid(ColorScheme cs) {
    if (_error != null && _books.isEmpty) {
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: EmptyHint(
            icon: Icons.cloud_off,
            title: '載入失敗',
            message: _error,
            action: OutlinedButton(onPressed: () => _kind != null ? _selectKind(_kind!) : _loadKinds(), child: const Text('重試')),
          ),
        ),
      ];
    }
    if (_books.isEmpty) {
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: _loadingBooks || _loadingKinds
              ? const Center(child: CircularProgressIndicator())
              : EmptyHint(
                  icon: Icons.inbox_outlined,
                  title: _kind == null ? '選一個分類開始' : '這個分類沒有內容',
                  message: _kind == null && _kinds.isNotEmpty ? '有些書源要先登入或設定才有書單。' : null,
                ),
        ),
      ];
    }
    return [
      if (_kind != null)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
            child: Text(_kind!.title, style: Theme.of(context).textTheme.titleMedium),
          ),
        ),
      if (AppStore.instance.getS('exploreLayout') == 'list')
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          sliver: SliverList.separated(
            itemCount: _books.length,
            separatorBuilder: (_, __) => const SizedBox(height: 10),
            itemBuilder: (_, i) {
              final b = _books[i];
              final kinds = b.kind.split(RegExp(r'[,，\s]+')).where((k) => k.isNotEmpty).take(3);
              return Card(
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => BookDetailPage(book: b))),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      BookCover(book: b, width: 70),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(b.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.titleMedium),
                          const SizedBox(height: 3),
                          Text(b.author, maxLines: 1, style: TextStyle(fontSize: 12.5, color: cs.primary, fontWeight: FontWeight.w600)),
                          if (kinds.isNotEmpty) ...[
                            const SizedBox(height: 6),
                            Wrap(spacing: 4, runSpacing: 4, children: kinds.map((k) => Tag(k)).toList()),
                          ],
                          if (b.intro.isNotEmpty) ...[
                            const SizedBox(height: 6),
                            Text(b.intro.replaceAll(RegExp(r'\s+'), ' '),
                                maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, height: 1.45, color: cs.onSurfaceVariant)),
                          ],
                        ]),
                      ),
                    ]),
                  ),
                ),
              );
            },
          ),
        )
      else
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
        sliver: SliverGrid(
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 116,
            mainAxisSpacing: 18,
            crossAxisSpacing: 14,
            childAspectRatio: 0.5,
          ),
          delegate: SliverChildBuilderDelegate(
            (_, i) {
              final b = _books[i];
              return GestureDetector(
                onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => BookDetailPage(book: b))),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  LayoutBuilder(builder: (_, c) => BookCover(book: b, width: c.maxWidth)),
                  const SizedBox(height: 8),
                  Text(b.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, height: 1.3)),
                  const SizedBox(height: 2),
                  Text(b.author, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
                ]),
              );
            },
            childCount: _books.length,
          ),
        ),
      ),
      if (!_end)
        const SliverToBoxAdapter(
          child: Padding(padding: EdgeInsets.only(bottom: 32), child: Center(child: CircularProgressIndicator(strokeWidth: 2))),
        ),
      SliverToBoxAdapter(child: SizedBox(height: MediaQuery.of(context).padding.bottom + 16)),
    ];
  }
}

/// 有標題的小欄位（給下拉選單用）
class _Field extends StatelessWidget {
  final String label;
  final Widget child;
  const _Field({required this.label, required this.child});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
      decoration: BoxDecoration(color: cs.surfaceContainerHigh, borderRadius: BorderRadius.circular(12)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Text(label, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
        child,
      ]),
    );
  }
}

class _SourcePicker extends StatelessWidget {
  final List<BookSource> sources;
  final BookSource? current;
  final ValueChanged<BookSource> onPick;
  final bool loading;
  final List<InstalledAidoku> aidoku;
  final InstalledAidoku? currentAidoku;
  final ValueChanged<InstalledAidoku> onPickAidoku;
  const _SourcePicker({
    required this.sources,
    required this.current,
    required this.onPick,
    required this.loading,
    this.aidoku = const [],
    this.currentAidoku,
    required this.onPickAidoku,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final name = currentAidoku?.name ?? current?.name ?? '選擇書源';
    final kind = currentAidoku != null ? (currentAidoku!.novel ? '小說' : '漫畫') : (current?.group.split(RegExp(r'[,，]')).first ?? '');
    final tint = HSLColor.fromAHSL(1, (name.hashCode % 360).abs().toDouble(), 0.32, 0.36).toColor();
    return SizedBox(
      height: 48,
      child: Material(
        color: cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () async {
            final s = await showModalBottomSheet<Object>(
              context: context,
              isScrollControlled: true,
              showDragHandle: true,
              builder: (c) => _SourcePickerSheet(
                sources: sources,
                current: current,
                aidoku: aidoku,
                currentAidoku: currentAidoku,
              ),
            );
            if (s is BookSource) onPick(s);
            if (s is InstalledAidoku) onPickAidoku(s);
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(children: [
              Container(
                width: 26,
                height: 26,
                alignment: Alignment.center,
                decoration: BoxDecoration(color: tint, borderRadius: BorderRadius.circular(7)),
                child: Text(name.isEmpty ? '?' : name.characters.first, style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600)),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600)),
              ),
              if (loading) const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
              const SizedBox(width: 8),
              Text(kind, style: TextStyle(color: cs.onSurfaceVariant, fontSize: 11.5)),
              const SizedBox(width: 2),
              Icon(Icons.expand_more, size: 20, color: cs.onSurfaceVariant),
            ]),
          ),
        ),
      ),
    );
  }
}

/// 挑書源：上方可以打字篩選（名稱、分組、網址）
class _SourcePickerSheet extends StatefulWidget {
  final List<BookSource> sources;
  final BookSource? current;
  final List<InstalledAidoku> aidoku;
  final InstalledAidoku? currentAidoku;
  const _SourcePickerSheet({required this.sources, this.current, this.aidoku = const [], this.currentAidoku});

  @override
  State<_SourcePickerSheet> createState() => _SourcePickerSheetState();
}

class _SourcePickerSheetState extends State<_SourcePickerSheet> {
  String _q = '';

  /// 類型篩選：-1 全部、0 小說、1 聽書、2 漫畫、4 影片（記住上次選的）
  int _type = int.tryParse(KvStore.instance.get('explorePickType') ?? '') ?? -1;
  static const _types = [(0, '小說'), (1, '聽書'), (2, '漫畫'), (4, '影片')];

  static int _typeOf(BookSource s) => s.type == 3 ? 0 : s.type;
  static int _aidokuType(InstalledAidoku a) => a.novel ? 0 : 2;

  bool _hit(List<String> fields) {
    final q = _q.trim().toLowerCase();
    if (q.isEmpty) return true;
    return fields.any((f) => f.toLowerCase().contains(q));
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final present = {for (final s in widget.sources) _typeOf(s), for (final a in widget.aidoku) _aidokuType(a)};
    final type = present.contains(_type) ? _type : -1;
    final sources = [
      for (final s in widget.sources)
        if ((type < 0 || _typeOf(s) == type) && _hit([s.name, s.group, s.url])) s
    ];
    final aidoku = [
      for (final a in widget.aidoku)
        if ((type < 0 || _aidokuType(a) == type) && _hit([a.name, a.id, a.novel ? '小說' : '漫畫'])) a
    ];
    final total = widget.sources.length + widget.aidoku.length;
    Widget chip(int t, String label) => Padding(
          padding: const EdgeInsets.only(right: 8),
          child: ChoiceChip(
            label: Text(label),
            selected: type == t,
            showCheckmark: false,
            onSelected: (_) {
              KvStore.instance.put('explorePickType', '$t');
              setState(() => _type = t);
            },
          ),
        );
    return SizedBox(
      height: MediaQuery.of(context).size.height * 0.75,
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: TextField(
            autofocus: false,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              hintText: '搜尋 $total 個書源',
              isDense: true,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
              filled: true,
              fillColor: cs.surfaceContainerHigh,
            ),
            onChanged: (v) => setState(() => _q = v),
          ),
        ),
        if (present.length > 1)
          SizedBox(
            height: 44,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(16, 0, 8, 8),
              children: [
                chip(-1, '全部'),
                for (final (t, label) in _types)
                  if (present.contains(t)) chip(t, label),
              ],
            ),
          ),
        Expanded(
          child: sources.isEmpty && aidoku.isEmpty
              ? Center(child: Text('沒有符合的書源', style: TextStyle(color: cs.onSurfaceVariant)))
              : ListView(children: [
                  for (final s in sources)
                    ListTile(
                      leading: Icon(s.url == widget.current?.url ? Icons.radio_button_checked : Icons.radio_button_off, color: cs.primary),
                      title: Text(s.name),
                      subtitle: s.group.isEmpty ? null : Text(s.group, maxLines: 1, overflow: TextOverflow.ellipsis),
                      onTap: () => Navigator.pop(context, s),
                    ),
                  if (sources.isNotEmpty && aidoku.isNotEmpty) const Divider(height: 1),
                  for (final a in aidoku)
                    ListTile(
                      leading: Icon(a.id == widget.currentAidoku?.id ? Icons.radio_button_checked : Icons.radio_button_off, color: cs.primary),
                      title: Text(a.name),
                      subtitle: Text([a.novel ? '小說' : '漫畫', ...a.languages].join(' · ')),
                      onTap: () => Navigator.pop(context, a),
                    ),
                ]),
        ),
      ]),
    );
  }
}
