import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/js_engine.dart';
import '../engine/web_book.dart';
import '../models/book.dart';
import '../models/book_source.dart';
import '../store.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';

/// 書源編輯：欄位與 Legado 3.x 相同，分頁編輯；也可以直接改整份 JSON，並用「除錯」實際跑一次搜尋→詳情→目錄→正文。
class SourceEditorPage extends StatefulWidget {
  final BookSource? source;
  const SourceEditorPage({super.key, this.source});

  @override
  State<SourceEditorPage> createState() => _SourceEditorPageState();
}

/// (欄位路徑, 中文名稱, 說明)
typedef _F = (String, String, String);

const _tabs = <(String, List<_F>)>[
  ('基本', [
    ('bookSourceUrl', '書源網址', '必填，用來辨識書源'),
    ('bookSourceName', '書源名稱', '必填'),
    ('bookSourceGroup', '分組', '多個分組用逗號分隔'),
    ('bookSourceComment', '註解', ''),
    ('header', '請求標頭', 'JSON，例如 {"User-Agent":"…"}'),
    ('loginUrl', '登入網址／JS', ''),
    ('loginUi', '登入介面', 'JSON 陣列（表單登入）'),
    ('loginCheckJs', '登入檢查 JS', ''),
    ('jsLib', 'jsLib', '共用 JS 函式'),
    ('bookUrlPattern', '書籍網址正則', ''),
    ('concurrentRate', '並發率', '例如 1000 或 3/1000'),
    ('coverDecodeJs', '封面解密 JS', ''),
  ]),
  ('搜尋', [
    ('searchUrl', '搜尋網址', '{{key}} 關鍵字、{{page}} 頁數'),
    ('ruleSearch.checkKeyWord', '校驗關鍵字', ''),
    ('ruleSearch.bookList', '書籍列表', ''),
    ('ruleSearch.name', '書名', ''),
    ('ruleSearch.author', '作者', ''),
    ('ruleSearch.kind', '分類', ''),
    ('ruleSearch.wordCount', '字數', ''),
    ('ruleSearch.lastChapter', '最新章節', ''),
    ('ruleSearch.intro', '簡介', ''),
    ('ruleSearch.coverUrl', '封面', ''),
    ('ruleSearch.bookUrl', '詳情頁網址', ''),
  ]),
  ('發現', [
    ('exploreUrl', '發現網址', '「名稱::網址」一行一個，或 JSON／@js'),
    ('ruleExplore.bookList', '書籍列表', '留空就沿用搜尋規則'),
    ('ruleExplore.name', '書名', ''),
    ('ruleExplore.author', '作者', ''),
    ('ruleExplore.kind', '分類', ''),
    ('ruleExplore.wordCount', '字數', ''),
    ('ruleExplore.lastChapter', '最新章節', ''),
    ('ruleExplore.intro', '簡介', ''),
    ('ruleExplore.coverUrl', '封面', ''),
    ('ruleExplore.bookUrl', '詳情頁網址', ''),
  ]),
  ('詳情', [
    ('ruleBookInfo.init', '預處理', ''),
    ('ruleBookInfo.name', '書名', ''),
    ('ruleBookInfo.author', '作者', ''),
    ('ruleBookInfo.kind', '分類', ''),
    ('ruleBookInfo.wordCount', '字數', ''),
    ('ruleBookInfo.lastChapter', '最新章節', ''),
    ('ruleBookInfo.intro', '簡介', ''),
    ('ruleBookInfo.coverUrl', '封面', ''),
    ('ruleBookInfo.tocUrl', '目錄網址', ''),
    ('ruleBookInfo.canReName', '允許修改書名作者', ''),
    ('ruleBookInfo.downloadUrls', '下載網址', ''),
  ]),
  ('目錄', [
    ('ruleToc.preUpdateJs', '更新前 JS', ''),
    ('ruleToc.chapterList', '章節列表', '前面加 - 代表反轉順序'),
    ('ruleToc.chapterName', '章節名稱', ''),
    ('ruleToc.chapterUrl', '章節網址', ''),
    ('ruleToc.formatJs', '格式化 JS', ''),
    ('ruleToc.isVolume', '是否為卷名', ''),
    ('ruleToc.isVip', '是否 VIP', ''),
    ('ruleToc.isPay', '是否已購買', ''),
    ('ruleToc.updateTime', '更新時間', ''),
    ('ruleToc.nextTocUrl', '目錄下一頁', ''),
  ]),
  ('正文', [
    ('ruleContent.content', '正文', ''),
    ('ruleContent.title', '章節標題', ''),
    ('ruleContent.nextContentUrl', '正文下一頁', ''),
    ('ruleContent.webJs', 'WebView JS', ''),
    ('ruleContent.sourceRegex', '資源正則', ''),
    ('ruleContent.replaceRegex', '替換規則', ''),
    ('ruleContent.imageStyle', '圖片樣式', 'FULL／TEXT'),
    ('ruleContent.imageDecode', '圖片解密', ''),
    ('ruleContent.payAction', '購買動作', ''),
  ]),
];

const _ruleKeys = ['ruleSearch', 'ruleExplore', 'ruleBookInfo', 'ruleToc', 'ruleContent'];

class _SourceEditorPageState extends State<SourceEditorPage> with SingleTickerProviderStateMixin {
  late Map<String, dynamic> _raw;
  late final TabController _tab = TabController(length: _tabs.length + 1, vsync: this);
  final _ctrls = <String, TextEditingController>{};
  final _json = TextEditingController();
  String? _jsonError;
  bool _dirty = false;

  @override
  void initState() {
    super.initState();
    _raw = _normalize(widget.source == null
        ? {'bookSourceUrl': '', 'bookSourceName': '', 'bookSourceType': 0, 'enabled': true, 'enabledExplore': true}
        : jsonDecode(jsonEncode(widget.source!.raw)) as Map<String, dynamic>);
    _tab.addListener(_onTab);
  }

  /// 規則可能是 JSON 字串，統一轉成 Map 方便編輯
  static Map<String, dynamic> _normalize(Map<String, dynamic> m) {
    for (final k in _ruleKeys) {
      final v = m[k];
      if (v is String && v.trim().startsWith('{')) {
        try {
          m[k] = jsonDecode(v);
        } catch (_) {}
      }
    }
    return m;
  }

  int? _lastTab;
  void _onTab() {
    if (_tab.index == (_lastTab ?? 0)) return;
    final jsonTab = _tabs.length;
    if (_lastTab == jsonTab && _tab.index != jsonTab) _applyJson();
    if (_tab.index == jsonTab) {
      _json.text = const JsonEncoder.withIndent('  ').convert(_clean());
      _jsonError = null;
    }
    _lastTab = _tab.index;
    if (mounted) setState(() {});
  }

  /// 從 JSON 分頁套回欄位；格式錯誤時回傳 false
  bool _applyJson() {
    try {
      final v = jsonDecode(_json.text);
      if (v is! Map) throw const FormatException('最外層要是 { … } 物件');
      _raw = _normalize(Map<String, dynamic>.from(v));
      for (final e in _ctrls.entries) {
        e.value.text = _get(e.key);
      }
      _jsonError = null;
      return true;
    } catch (e) {
      setState(() => _jsonError = '$e');
      return false;
    }
  }

  String _get(String path) {
    final parts = path.split('.');
    dynamic v = _raw;
    for (final p in parts) {
      if (v is! Map) return '';
      v = v[p];
    }
    return v == null ? '' : '$v';
  }

  void _put(String path, String value) {
    _dirty = true;
    final parts = path.split('.');
    if (parts.length == 1) {
      if (value.isNotEmpty) {
        _raw[path] = value;
      } else {
        _raw.remove(path);
      }
      return;
    }
    final m = (_raw[parts[0]] is Map ? Map<String, dynamic>.from(_raw[parts[0]] as Map) : <String, dynamic>{});
    if (value.isEmpty) {
      m.remove(parts[1]);
    } else {
      m[parts[1]] = value;
    }
    _raw[parts[0]] = m;
  }

  /// 去掉空的規則物件
  Map<String, dynamic> _clean() {
    final m = Map<String, dynamic>.of(_raw);
    for (final k in _ruleKeys) {
      if (m[k] is Map && (m[k] as Map).isEmpty) m.remove(k);
    }
    return m;
  }

  TextEditingController _ctrl(String path) => _ctrls.putIfAbsent(path, () => TextEditingController(text: _get(path)));

  Future<void> _save() async {
    if (_tab.index == _tabs.length && !_applyJson()) {
      toast(context, 'JSON 格式有誤，請先修正');
      return;
    }
    final s = BookSource(_clean());
    if (s.url.trim().isEmpty || s.name.trim().isEmpty) {
      toast(context, '書源網址和名稱是必填的');
      _tab.animateTo(0);
      return;
    }
    final store = AppStore.instance;
    final oldUrl = widget.source?.url;
    final idx = store.sources.indexWhere((e) => e.url == (oldUrl ?? s.url));
    if (oldUrl == null && idx >= 0) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('覆蓋現有書源？'),
          content: Text('已經有網址相同的書源「${store.sources[idx].name}」。'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('覆蓋')),
          ],
        ),
      );
      if (ok != true) return;
    }
    // 網址改了，但新網址和別的書源重複 → 移除那個
    if (oldUrl != null && oldUrl != s.url) store.sources.removeWhere((e) => e.url == s.url);
    final at = store.sources.indexWhere((e) => e.url == (oldUrl ?? s.url));
    if (at >= 0) {
      store.sources[at] = s;
    } else {
      store.sources.insert(0, s);
    }
    await store.saveSources();
    _dirty = false;
    if (mounted) {
      toast(context, '已儲存');
      Navigator.pop(context, s);
    }
  }

  Future<bool> _confirmLeave() async {
    if (!_dirty) return true;
    final r = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('還沒儲存'),
        content: const Text('要放棄這次的修改嗎？'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('繼續編輯')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('放棄')),
        ],
      ),
    );
    return r == true;
  }

  void _debug() {
    if (_tab.index == _tabs.length && !_applyJson()) return;
    final s = BookSource(_clean());
    if (s.url.isEmpty) {
      toast(context, '先填書源網址');
      return;
    }
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => FractionallySizedBox(heightFactor: 0.85, child: _DebugSheet(source: s)),
    );
  }

  @override
  void dispose() {
    for (final c in _ctrls.values) {
      c.dispose();
    }
    _json.dispose();
    _tab.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (await _confirmLeave() && context.mounted) {
          _dirty = false;
          Navigator.pop(context);
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.source == null ? '新建書源' : '編輯書源'),
          actions: [
            IconButton(tooltip: '除錯', icon: const Icon(Icons.bug_report_outlined), onPressed: _debug),
            IconButton(
              tooltip: '複製 JSON',
              icon: const Icon(Icons.copy),
              onPressed: () {
                if (_tab.index == _tabs.length && !_applyJson()) return;
                Clipboard.setData(ClipboardData(text: const JsonEncoder.withIndent('  ').convert(_clean())));
                toast(context, '已複製');
              },
            ),
            Padding(padding: const EdgeInsets.only(right: 12), child: FilledButton(onPressed: _save, child: const Text('儲存'))),
          ],
          bottom: TabBar(
            controller: _tab,
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            labelPadding: const EdgeInsets.symmetric(horizontal: 13),
            tabs: [for (final t in _tabs) Tab(text: t.$1), const Tab(text: 'JSON')],
          ),
        ),
        body: TabBarView(controller: _tab, children: [
          for (var i = 0; i < _tabs.length; i++)
            ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 40), children: [
              if (i == 0) ..._basicSwitches(cs),
              for (final f in _tabs[i].$2) _field(f, cs),
            ]),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Column(children: [
              if (_jsonError != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(_jsonError!, style: TextStyle(color: cs.error, fontSize: 12)),
                ),
              Expanded(
                child: TextField(
                  controller: _json,
                  maxLines: null,
                  expands: true,
                  textAlignVertical: TextAlignVertical.top,
                  style: TextStyle(fontFamily: monoFamily, fontFamilyFallback: monoFallback, fontSize: 12.5, height: 1.4),
                  decoration: const InputDecoration(hintText: '{ "bookSourceUrl": … }'),
                  onChanged: (_) => _dirty = true,
                ),
              ),
            ]),
          ),
        ]),
      ),
    );
  }

  List<Widget> _basicSwitches(ColorScheme cs) {
    final type = (_raw['bookSourceType'] as num?)?.toInt() ?? 0;
    return [
      Card(
        child: Column(children: [
          ListTile(
            title: const Text('書源類型'),
            trailing: DropdownButton<int>(
              value: type.clamp(0, 4),
              underline: const SizedBox(),
              borderRadius: BorderRadius.circular(12),
              items: const [
                DropdownMenuItem(value: 0, child: Text('文字')),
                DropdownMenuItem(value: 1, child: Text('有聲')),
                DropdownMenuItem(value: 2, child: Text('圖片／漫畫')),
                DropdownMenuItem(value: 3, child: Text('檔案')),
                DropdownMenuItem(value: 4, child: Text('影片')),
              ],
              onChanged: (v) => setState(() {
                _dirty = true;
                _raw['bookSourceType'] = v ?? 0;
              }),
            ),
          ),
          for (final (key, label) in const [('enabled', '啟用'), ('enabledExplore', '顯示在發現頁'), ('enabledCookieJar', '自動保存 Cookie')])
            SwitchListTile(
              title: Text(label),
              value: key == 'enabledCookieJar' ? _raw[key] == true : _raw[key] != false,
              onChanged: (v) => setState(() {
                _dirty = true;
                _raw[key] = v;
              }),
            ),
        ]),
      ),
      const SizedBox(height: 16),
    ];
  }

  Widget _field(_F f, ColorScheme cs) {
    final (path, label, hint) = f;
    final short = path.contains('.') ? path.split('.').last : path;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 6),
          child: Row(children: [
            Text(label, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
            const SizedBox(width: 8),
            Text(short, style: TextStyle(fontFamily: monoFamily, fontFamilyFallback: monoFallback, fontSize: 11, color: cs.onSurfaceVariant)),
          ]),
        ),
        TextField(
          controller: _ctrl(path),
          minLines: 1,
          maxLines: 8,
          keyboardType: TextInputType.multiline,
          autocorrect: false,
          enableSuggestions: false,
          style: TextStyle(fontFamily: monoFamily, fontFamilyFallback: monoFallback, fontSize: 13.5, height: 1.4),
          decoration: InputDecoration(isDense: true, hintText: hint.isEmpty ? null : hint),
          onChanged: (v) => _put(path, v),
        ),
      ]),
    );
  }
}

// ───────────────────────── 除錯 ─────────────────────────

class _DebugSheet extends StatefulWidget {
  final BookSource source;
  const _DebugSheet({required this.source});

  @override
  State<_DebugSheet> createState() => _DebugSheetState();
}

class _DebugSheetState extends State<_DebugSheet> {
  final _key = TextEditingController(text: '我的');
  final _log = <(String, bool)>[]; // (訊息, 是否錯誤)
  bool _running = false;

  void _add(String s, {bool err = false}) {
    if (mounted) setState(() => _log.add((s, err)));
  }

  String _short(String s, [int n = 160]) {
    final t = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    return t.length > n ? '${t.substring(0, n)}…' : t;
  }

  Future<void> _run() async {
    FocusScope.of(context).unfocus();
    setState(() {
      _log.clear();
      _running = true;
    });
    final logStart = JsEngine.instance.logs.length;
    final wb = WebBook(widget.source);
    try {
      List<Book> books;
      final key = _key.text.trim();
      if (key.startsWith('http')) {
        books = [Book(name: '(直接網址)', bookUrl: key, origin: widget.source.url, originName: widget.source.name)];
        _add('▶ 直接用詳情頁網址');
      } else {
        _add('▶ 搜尋「$key」');
        books = await wb.search(key);
        _add('搜尋到 ${books.length} 本');
        for (final b in books.take(3)) {
          _add('・${b.name}／${b.author}\n  ${b.bookUrl}');
        }
        if (books.isEmpty) throw Exception('搜尋結果是空的，檢查「搜尋網址」與「書籍列表」規則');
      }
      final book = books.first;
      _add('▶ 詳情：${book.bookUrl}');
      final info = await wb.getBookInfo(book);
      _add('書名：${book.name}　作者：${book.author}\n最新章節：${book.lastChapter}\n簡介：${_short(book.intro, 80)}');
      _add('▶ 目錄');
      final toc = await wb.getToc(book, preloaded: info);
      _add('共 ${toc.length} 章');
      if (toc.isEmpty) throw Exception('目錄是空的，檢查「章節列表」規則');
      _add('第一章：${toc.first.title}\n  ${toc.first.url}\n最後一章：${toc.last.title}');
      _add('▶ 正文：${toc.first.title}');
      final text = await wb.getContent(toc.first, book: book, nextChapterUrl: toc.length > 1 ? toc[1].url : null);
      _add('${text.length} 字：${_short(text)}');
      _add('✓ 完成，書源可以正常使用');
    } catch (e) {
      _add('✗ ${friendlyError(e)}', err: true);
    } finally {
      final logs = JsEngine.instance.logs;
      if (logs.length > logStart) {
        _add('JS 日誌：\n${logs.sublist(logStart).take(30).join('\n')}');
      }
      if (mounted) setState(() => _running = false);
    }
  }

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 0, 16, MediaQuery.of(context).viewInsets.bottom),
      child: Column(children: [
        Row(children: [
          Expanded(
            child: TextField(
              controller: _key,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _run(),
              decoration: const InputDecoration(isDense: true, hintText: '關鍵字，或直接貼詳情頁網址', prefixIcon: Icon(Icons.search)),
            ),
          ),
          const SizedBox(width: 10),
          FilledButton(
            onPressed: _running ? null : _run,
            child: _running ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('開始'),
          ),
        ]),
        const SizedBox(height: 12),
        Expanded(
          child: _log.isEmpty
              ? Center(
                  child: Text('會依序測試 搜尋 → 詳情 → 目錄 → 正文\n（用的是目前編輯中、還沒儲存的規則）',
                      textAlign: TextAlign.center, style: TextStyle(color: cs.onSurfaceVariant)))
              : ListView.separated(
                  itemCount: _log.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (_, i) => SelectableText(
                    _log[i].$1,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.45,
                      fontFamily: _log[i].$1.startsWith('▶') ? null : monoFamily,
                      fontFamilyFallback: monoFallback,
                      fontWeight: _log[i].$1.startsWith('▶') ? FontWeight.w700 : null,
                      color: _log[i].$2 ? cs.error : null,
                    ),
                  ),
                ),
        ),
      ]),
    );
  }
}
