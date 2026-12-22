import 'package:flutter/material.dart';

import '../engine/web_book.dart';
import '../models/book.dart';
import '../aidoku/aidoku_manager.dart';
import '../aidoku/runtime.dart' show AidokuChallenge;
import 'aidoku_verify.dart';
import '../models/book_source.dart';
import '../store.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'book_detail_page.dart';

/// 多書源並行搜尋，同名同作者的結果合併成一筆。
class SearchPage extends StatefulWidget {
  final String? initial;

  /// 只用這個書源搜尋（書源自己的搜尋按鈕會指定）
  final String? onlySource;
  const SearchPage({super.key, this.initial, this.onlySource});

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _Group {
  final List<Book> books = [];
  Book get best => books.firstWhere((b) => b.coverUrl.isNotEmpty, orElse: () => books.first);
}

class _SearchPageState extends State<SearchPage> {
  late final _ctrl = TextEditingController(text: widget.initial);
  final _groups = <String, _Group>{};
  final _errors = <String, Object>{};
  final _failedJobs = <String, Future<List<Book>> Function()>{};
  int _done = 0;
  int _total = 0;
  int _searchId = 0;
  String _group = '';

  /// 使用者指定只搜這些書源（網址）；空 = 不限
  Set<String> _picked = {};

  /// 搜尋類型：all / text / comic / audio
  String get _kind => AppStore.instance.getS('searchKind').isEmpty ? 'all' : AppStore.instance.getS('searchKind');

  static const _kindWords = {
    'text': ['小說', '小说', '文字', '轻小说', '輕小說'],
    'comic': ['漫畫', '漫画', 'comic', 'manga'],
    'audio': ['有聲', '有声', '听书', '聽書', '音頻', '音频'],
    'video': ['影視', '影视', '影院', '視頻', '视频', '電影', '电影', '短劇', '短剧'],
  };

  /// 書源是否符合目前的類型（書源類型相符，或分組／名稱有對應關鍵字；「聚合」書源全部都算）
  static bool kindMatches(BookSource s, String kind) {
    if (kind == 'all') return true;
    final type = switch (kind) { 'comic' => 2, 'audio' => 1, 'video' => 4, _ => 0 };
    if (s.type == type) return true;
    final text = '${s.group} ${s.name}'.toLowerCase();
    if (text.contains('聚合')) return true;
    return _kindWords[kind]!.any((w) => text.contains(w.toLowerCase()));
  }

  List<String> get _history => (AppStore.instance.get<List?>('searchHistory') ?? const []).map((e) => '$e').toList();

  void _remember(String key) {
    final h = _history..remove(key);
    h.insert(0, key);
    AppStore.instance.set('searchHistory', h.take(30).toList());
  }

  @override
  void initState() {
    super.initState();
    if ((widget.initial ?? '').isNotEmpty) WidgetsBinding.instance.addPostFrameCallback((_) => _search());
  }

  @override
  void dispose() {
    _searchId++;
    super.dispose();
  }

  Future<void> _search() async {
    final key = _ctrl.text.trim();
    if (key.isEmpty) return;
    FocusScope.of(context).unfocus();
    final id = ++_searchId;
    _remember(key);
    final only = widget.onlySource;
    final sources = AppStore.instance.sources
        .where((s) => only != null
            ? s.url == only
            : _picked.isNotEmpty
                ? _picked.contains(s.url)
                : s.enabled && s.searchUrl.isNotEmpty && (_group.isEmpty || s.group.contains(_group)) && kindMatches(s, _kind))
        .toList();
    setState(() {
      _groups.clear();
      _errors.clear();
      _failedJobs.clear();
      _done = 0;
    });
    // 已識別的文字來源與漫畫來源分別依搜尋類型篩選。
    final aidoku = AidokuManager.instance;
    aidoku.load();
    // 指定書源時，Aidoku 源以「aidoku:<id>」記在 _picked 裡
    final aidokuSources = only != null
        ? aidoku.installed.where((s) => s.origin == only).toList()
        : _picked.isNotEmpty
            ? aidoku.installed.where((s) => _picked.contains('aidoku:${s.id}')).toList()
            : _group.isEmpty || _group == 'Aidoku'
                ? aidoku.installed.where((s) => s.enabled && s.matchesSearchKind(_kind)).toList()
                : const <InstalledAidoku>[];
    final jobs = <(String, Future<List<Book>> Function())>[
      if (_group != 'Aidoku' || _picked.isNotEmpty) for (final s in sources) (s.name, () => WebBook(s).search(key)),
      for (final s in aidokuSources) (s.name, () async => (await aidoku.search(s, key, 1)).$1),
    ];
    setState(() => _total = jobs.length);
    var next = 0;
    Future<void> worker() async {
      while (next < jobs.length && id == _searchId) {
        final (name, job) = jobs[next++];
        await _runSource(id, name, job);
      }
    }

    await Future.wait(List.generate(8, (_) => worker()));
  }

  Future<void> _runSource(int id, String name, Future<List<Book>> Function() job) async {
    try {
      final list = await job();
      if (id != _searchId || !mounted) return;
      setState(() {
        for (final b in list) {
          _groups.putIfAbsent('${b.name}|${b.author}', () => _Group()).books.add(b);
        }
      });
    } catch (e) {
      if (!mounted || id != _searchId) return;
      _errors[name] = e;
      _failedJobs[name] = job;
    }
    if (id == _searchId && mounted) setState(() => _done++);
  }

  Future<void> _verifyAndRetry(String name, AidokuChallenge challenge) async {
    final id = _searchId;
    final job = _failedJobs[name];
    if (job == null || !await solveChallenge(context, challenge)) return;
    if (!mounted || id != _searchId || _failedJobs[name] != job) return;
    setState(() {
      _errors.remove(name);
      _failedJobs.remove(name);
      _done--;
    });
    await _runSource(id, name, job);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final searching = _total > 0 && _done < _total;
    // 精準符合書名的排前面、來源多的排前面
    final key = _ctrl.text.trim();
    final groups = _groups.values.toList()
      ..sort((a, b) {
        final ea = a.best.name == key ? 0 : 1, eb = b.best.name == key ? 0 : 1;
        if (ea != eb) return ea - eb;
        return b.books.length - a.books.length;
      });
    final allGroups = [...AppStore.instance.groups, if (AidokuManager.instance.installed.isNotEmpty) 'Aidoku'];
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Padding(
          padding: const EdgeInsets.only(right: 12),
          child: TextField(
            controller: _ctrl,
            autofocus: (widget.initial ?? '').isEmpty,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => _search(),
            decoration: InputDecoration(
              hintText: '書名或作者',
              prefixIcon: const Icon(Icons.search),
              isDense: true,
              suffixIcon: searching
                  ? IconButton(icon: const Icon(Icons.stop_circle_outlined), onPressed: () => setState(() { _searchId++; _done = _total; }))
                  : null,
            ),
          ),
        ),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(4),
          child: searching ? LinearProgressIndicator(value: _done / _total, minHeight: 3) : const SizedBox(height: 3),
        ),
      ),
      body: Column(children: [
        if (widget.onlySource == null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
            child: SizedBox(
              width: double.infinity,
              child: SegmentedButton<String>(
                showSelectedIcon: false,
                style: const ButtonStyle(visualDensity: VisualDensity.compact),
                segments: const [
                  ButtonSegment(value: 'all', label: Text('全部')),
                  ButtonSegment(value: 'text', label: Text('小說')),
                  ButtonSegment(value: 'comic', label: Text('漫畫')),
                  ButtonSegment(value: 'audio', label: Text('有聲')),
                  ButtonSegment(value: 'video', label: Text('影片')),
                ],
                selected: {_kind},
                onSelectionChanged: (v) async {
                  await AppStore.instance.set('searchKind', v.first);
                  if (mounted) setState(() {});
                  if (_ctrl.text.trim().isNotEmpty) _search();
                },
              ),
            ),
          ),
        if (widget.onlySource == null)
          SizedBox(
            height: 50,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              children: [
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    avatar: Icon(Icons.tune, size: 16, color: _picked.isNotEmpty ? cs.surface : cs.onSurface),
                    label: Text(_picked.isEmpty ? '指定書源' : '已選 ${_picked.length} 個'),
                    selected: _picked.isNotEmpty,
                    showCheckmark: false,
                    onSelected: (_) => _pickSources(),
                  ),
                ),
                for (final g in ['', ...allGroups])
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(g.isEmpty ? '全部書源' : g),
                      selected: _picked.isEmpty && _group == g,
                      showCheckmark: false,
                      onSelected: (_) => setState(() {
                        _group = g;
                        _picked = {};
                      }),
                    ),
                  ),
              ],
            ),
          ),
        if (_total > 0)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 12, 4),
            child: Row(children: [
              Text('$_done/$_total 個書源 · ${groups.length} 本書', style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13)),
              const Spacer(),
              if (_errors.isNotEmpty)
                TextButton.icon(
                  icon: const Icon(Icons.error_outline, size: 16),
                  label: Text(_errors.values.any((e) => e is AidokuChallenge) ? '需要驗證' : '${_errors.length} 個失敗'),
                  onPressed: _showErrors,
                ),
            ]),
          ),
        Expanded(
          child: groups.isEmpty && !searching
              ? (_total == 0
                  ? _historyView(cs)
                  : const EmptyHint(icon: Icons.search_off, title: '沒有找到', message: '試試別的關鍵字，或到書源頁啟用更多書源'))
              : ListView.separated(
                  padding: const EdgeInsets.only(bottom: 24),
                  itemCount: groups.length,
                  separatorBuilder: (_, __) => const Divider(indent: 108),
                  itemBuilder: (_, i) => _ResultTile(group: groups[i]),
                ),
        ),
      ]),
    );
  }

  Widget _historyView(ColorScheme cs) {
    final h = _history;
    if (h.isEmpty) return const EmptyHint(icon: Icons.travel_explore, title: '輸入書名或作者開始搜尋');
    return ListView(padding: const EdgeInsets.fromLTRB(20, 8, 20, 24), children: [
      Row(children: [
        Text('搜尋紀錄', style: sectionLabelOf(context)),
        const Spacer(),
        TextButton(onPressed: () => setState(() => AppStore.instance.set('searchHistory', <String>[])), child: const Text('清除')),
      ]),
      const SizedBox(height: 4),
      Wrap(spacing: 8, runSpacing: 8, children: [
        for (final k in h)
          InputChip(
            label: Text(k),
            onPressed: () {
              _ctrl.text = k;
              _search();
            },
            onDeleted: () {
              AppStore.instance.set('searchHistory', h..remove(k));
              setState(() {});
            },
            deleteIconColor: cs.onSurfaceVariant,
          ),
      ]),
    ]);
  }

  Future<void> _pickSources() async {
    final aidoku = AidokuManager.instance;
    aidoku.load();
    // 一般書源與 Aidoku 漫畫源放在同一個清單：(鍵, 名稱, 說明)
    final all = <(String, String, String)>[
      for (final s in (AppStore.instance.sources.where((s) => s.searchUrl.isNotEmpty && !AppStore.instance.isHidden(s)).toList()
        ..sort((a, b) => (kindMatches(b, _kind) ? 1 : 0) - (kindMatches(a, _kind) ? 1 : 0))))
        (s.url, s.name, [if (!s.enabled) '已停用', if (s.group.isNotEmpty) s.group].join(' · ')),
      for (final s in aidoku.installed) ('aidoku:${s.id}', s.name, [s.novel ? 'Aidoku 小說源' : 'Aidoku 漫畫源', if (!s.enabled) '已停用'].join(' · ')),
    ];
    final picked = Set<String>.of(_picked);
    var q = '';
    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (c) => StatefulBuilder(
        builder: (c, set) {
          final list = all.where((s) => q.isEmpty || s.$2.toLowerCase().contains(q.toLowerCase())).toList();
          return SizedBox(
            height: MediaQuery.of(context).size.height * 0.75,
            child: Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
                child: Row(children: [
                  Text('只搜這些書源', style: Theme.of(context).textTheme.titleMedium),
                  const Spacer(),
                  TextButton(onPressed: () => set(() => picked.clear()), child: const Text('清除')),
                  FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(picked.isEmpty ? '全部' : '確定 (${picked.length})')),
                ]),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: TextField(
                  decoration: const InputDecoration(hintText: '搜尋書源名稱', prefixIcon: Icon(Icons.search), isDense: true),
                  onChanged: (v) => set(() => q = v.trim()),
                ),
              ),
              const SizedBox(height: 8),
              Expanded(
                child: ListView.builder(
                  itemCount: list.length,
                  itemBuilder: (_, i) {
                    final s = list[i];
                    final (k, name, sub) = s;
                    return CheckboxListTile(
                      value: picked.contains(k),
                      secondary: k.startsWith('aidoku:') ? const Icon(Icons.extension_outlined) : null,
                      title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: sub.isEmpty ? null : Text(sub, maxLines: 1),
                      onChanged: (v) => set(() => v == true ? picked.add(k) : picked.remove(k)),
                    );
                  },
                ),
              ),
            ]),
          );
        },
      ),
    );
    if (ok == true) setState(() => _picked = picked);
  }

  void _showErrors() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (_) => SizedBox(
        height: MediaQuery.of(context).size.height * 0.6,
        child: ListView(
          children: [
            for (final e in _errors.entries)
              ListTile(
                title: Text(e.key),
                subtitle: Text(friendlyError(e.value), maxLines: 4),
                trailing: e.value is AidokuChallenge
                    ? TextButton(
                        onPressed: () {
                          Navigator.pop(context);
                          _verifyAndRetry(e.key, e.value as AidokuChallenge);
                        },
                        child: const Text('驗證'),
                      )
                    : null,
              ),
          ],
        ),
      ),
    );
  }
}

class _ResultTile extends StatelessWidget {
  final _Group group;
  const _ResultTile({required this.group});

  @override
  Widget build(BuildContext context) {
    final b = group.best;
    final cs = Theme.of(context).colorScheme;
    final kinds = b.kind.split(RegExp(r'[,，\s]+')).where((k) => k.isNotEmpty).take(3);
    return InkWell(
      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => BookDetailPage(book: b))),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          BookCover(book: b, width: 72),
          const SizedBox(width: 16),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(b.name, style: Theme.of(context).textTheme.titleMedium, maxLines: 1, overflow: TextOverflow.ellipsis),
              const SizedBox(height: 4),
              Row(children: [
                Flexible(
                  child: Text(b.author.isEmpty ? '佚名' : b.author,
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: cs.primary, fontSize: 13)),
                ),
                const SizedBox(width: 8),
                Tag('${group.books.length} 個來源'),
                if (b.type == 1) ...[const SizedBox(width: 4), const Tag('有聲')],
                if (b.type == 2) ...[const SizedBox(width: 4), const Tag('漫畫')],
                if (b.type == 4) ...[const SizedBox(width: 4), const Tag('影片')],
              ]),
              if (kinds.isNotEmpty) ...[
                const SizedBox(height: 6),
                Wrap(spacing: 4, runSpacing: 4, children: kinds.map((k) => Tag(k, color: cs.tertiaryContainer)).toList()),
              ],
              if (b.intro.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(b.intro.replaceAll(RegExp(r'\s+'), ' '),
                    maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant, height: 1.4)),
              ],
              if (b.lastChapter.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text('最新：${b.lastChapter}', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: cs.outline)),
              ],
            ]),
          ),
        ]),
      ),
    );
  }
}

/// 給測試用的公開入口
class SearchPageKinds {
  static bool matches(BookSource s, String kind) => _SearchPageState.kindMatches(s, kind);
}
