import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../models/book.dart';
import '../services/backup.dart';
import '../services/replace_rules.dart';
import '../store.dart';
import '../ui/widgets.dart';

/// 淨化規則管理：開關、編輯、分組篩選、匯入匯出（與 Legado 格式相同）
class ReplaceRulesPage extends StatefulWidget {
  const ReplaceRulesPage({super.key});

  @override
  State<ReplaceRulesPage> createState() => _ReplaceRulesPageState();
}

class _ReplaceRulesPageState extends State<ReplaceRulesPage> {
  final rr = ReplaceRules.instance;
  String _group = '';
  Set<int>? _sel;

  List<ReplaceRule> get _list => rr.rules.where((r) => _group.isEmpty || r.group.split(RegExp(r'[,，]')).map((e) => e.trim()).contains(_group)).toList();

  Future<void> _importText(String text) async {
    try {
      final t = text.trim();
      final body = t.startsWith('http') ? (await http.get(Uri.parse(t))).body : t;
      final n = await rr.import(body);
      if (mounted) toast(context, '匯入 $n 條淨化規則');
    } catch (e) {
      if (mounted) toast(context, '匯入失敗：不是淨化規則的 JSON');
    }
  }

  Future<void> _menu(String v) async {
    switch (v) {
      case 'file':
        final r = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: const ['json', 'txt'], withData: true);
        final bytes = r?.files.firstOrNull?.bytes;
        if (bytes != null) await _importText(utf8.decode(bytes, allowMalformed: true));
      case 'clip':
        final d = await Clipboard.getData('text/plain');
        if ((d?.text ?? '').trim().isEmpty) {
          if (mounted) toast(context, '剪貼簿是空的');
          return;
        }
        await _importText(d!.text!);
      case 'url':
        final c = TextEditingController();
        final url = await showDialog<String>(
          context: context,
          builder: (d) => AlertDialog(
            title: const Text('從網址匯入'),
            content: TextField(controller: c, autofocus: true, decoration: const InputDecoration(hintText: 'https://…')),
            actions: [
              TextButton(onPressed: () => Navigator.pop(d), child: const Text('取消')),
              FilledButton(onPressed: () => Navigator.pop(d, c.text), child: const Text('匯入')),
            ],
          ),
        );
        if (url != null && url.trim().isNotEmpty) await _importText(url);
      case 'save':
        await Backup.saveText('淨化規則.json', rr.exportJson(_list), title: '匯出淨化規則');
      case 'copy':
        await Clipboard.setData(ClipboardData(text: rr.exportJson(_list)));
        if (mounted) toast(context, '已複製 ${_list.length} 條規則的 JSON');
      case 'delOff':
        await rr.remove(rr.rules.where((r) => !r.isEnabled).toList());
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: rr,
      builder: (context, _) {
        final list = _list;
        final groups = rr.groups;
        final sel = _sel;
        return Scaffold(
          appBar: sel != null
              ? AppBar(
                  leading: IconButton(icon: const Icon(Icons.close), onPressed: () => setState(() => _sel = null)),
                  title: Text('已選 ${sel.length} 條'),
                  actions: [
                    IconButton(
                      tooltip: '全選',
                      icon: const Icon(Icons.select_all),
                      onPressed: () => setState(() => sel.length == list.length ? sel.clear() : sel.addAll(list.map((e) => e.id))),
                    ),
                    IconButton(
                      tooltip: '刪除',
                      icon: Icon(Icons.delete_outline, color: cs.error),
                      onPressed: sel.isEmpty
                          ? null
                          : () async {
                              await rr.remove(rr.rules.where((r) => sel.contains(r.id)).toList());
                              setState(() => _sel = null);
                            },
                    ),
                    PopupMenuButton<String>(
                      onSelected: (v) async {
                        final targets = rr.rules.where((r) => sel.contains(r.id)).toList();
                        if (v == 'on' || v == 'off') {
                          for (final r in targets) {
                            r.isEnabled = v == 'on';
                          }
                          await rr.save();
                        } else if (v == 'save') {
                          await Backup.saveText('淨化規則.json', rr.exportJson(targets), title: '匯出淨化規則');
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'on', child: Text('啟用')),
                        PopupMenuItem(value: 'off', child: Text('停用')),
                        PopupMenuItem(value: 'save', child: Text('匯出成檔案')),
                      ],
                    ),
                  ],
                )
              : AppBar(
                  title: const Text('淨化規則'),
                  actions: [
                    IconButton(
                      tooltip: '多選',
                      icon: const Icon(Icons.checklist),
                      onPressed: rr.rules.isEmpty ? null : () => setState(() => _sel = {}),
                    ),
                    PopupMenuButton<String>(
                      onSelected: _menu,
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'file', child: Text('從檔案匯入')),
                        PopupMenuItem(value: 'url', child: Text('從網址匯入')),
                        PopupMenuItem(value: 'clip', child: Text('從剪貼簿匯入')),
                        PopupMenuDivider(),
                        PopupMenuItem(value: 'save', child: Text('匯出成檔案')),
                        PopupMenuItem(value: 'copy', child: Text('複製 JSON')),
                        PopupMenuDivider(),
                        PopupMenuItem(value: 'delOff', child: Text('刪除所有停用的規則')),
                      ],
                    ),
                  ],
                ),
          floatingActionButton: sel != null
              ? null
              : FloatingActionButton.extended(
                  icon: const Icon(Icons.add),
                  label: const Text('新增規則'),
                  onPressed: () => editReplaceRule(context),
                ),
          body: MaxWidth(
            child: rr.rules.isEmpty
                ? const EmptyHint(
                    icon: Icons.cleaning_services_outlined,
                    title: '還沒有淨化規則',
                    message: '把正文裡的廣告、亂碼、重複的字換掉或刪掉。\n閱讀時長按選字，選「淨化」就能直接新增；\n也可以從右上角匯入 Legado 的淨化規則。',
                  )
                : Column(children: [
                    if (groups.isNotEmpty)
                      SizedBox(
                        height: 48,
                        child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 12), children: [
                          for (final g in ['', ...groups])
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: ChoiceChip(
                                label: Text(g.isEmpty ? '全部' : g),
                                selected: _group == g,
                                onSelected: (_) => setState(() => _group = g),
                              ),
                            ),
                        ]),
                      ),
                    Expanded(
                      child: ListView.builder(
                        padding: const EdgeInsets.only(bottom: 96),
                        itemCount: list.length,
                        itemBuilder: (_, i) {
                          final r = list[i];
                          final scope = switch (r.scopeKind) { 'global' => '全局', 'source' => '書源', _ => r.scopes.join('、') };
                          final target = r.scopeTitle && r.scopeContent ? '標題與正文' : (r.scopeTitle ? '標題' : '正文');
                          return ListTile(
                            leading: sel != null
                                ? Checkbox(
                                    value: sel.contains(r.id),
                                    onChanged: (_) => setState(() => sel.contains(r.id) ? sel.remove(r.id) : sel.add(r.id)),
                                  )
                                : null,
                            title: Text(r.name.isEmpty ? r.pattern : r.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                            subtitle: Text('${r.isRegex ? '正則' : '文本'} · $target · $scope${r.group.isEmpty ? '' : ' · ${r.group}'}',
                                maxLines: 1, overflow: TextOverflow.ellipsis),
                            trailing: sel != null
                                ? null
                                : Switch(
                                    value: r.isEnabled,
                                    onChanged: (v) {
                                      r.isEnabled = v;
                                      rr.save();
                                    },
                                  ),
                            onTap: sel != null
                                ? () => setState(() => sel.contains(r.id) ? sel.remove(r.id) : sel.add(r.id))
                                : () => editReplaceRule(context, rule: r),
                            onLongPress: () => setState(() => (_sel ??= {}).add(r.id)),
                          );
                        },
                      ),
                    ),
                  ]),
          ),
        );
      },
    );
  }
}

/// 打開淨化規則編輯頁。[pattern]／[book] 從閱讀頁選字帶進來；存檔後回傳規則
Future<ReplaceRule?> editReplaceRule(BuildContext context, {ReplaceRule? rule, String? pattern, Book? book, String? sample}) {
  return Navigator.push<ReplaceRule>(
    context,
    MaterialPageRoute(builder: (_) => ReplaceRuleEditPage(rule: rule, pattern: pattern, book: book, sample: sample)),
  );
}

class ReplaceRuleEditPage extends StatefulWidget {
  final ReplaceRule? rule;
  final String? pattern;
  final Book? book;
  final String? sample;
  const ReplaceRuleEditPage({super.key, this.rule, this.pattern, this.book, this.sample});

  @override
  State<ReplaceRuleEditPage> createState() => _ReplaceRuleEditPageState();
}

class _ReplaceRuleEditPageState extends State<ReplaceRuleEditPage> {
  late final r = widget.rule;
  late final _name = TextEditingController(text: r?.name ?? (widget.pattern != null ? _defaultName() : ''));
  late final _group = TextEditingController(text: r?.group ?? '');
  late final _order = TextEditingController(text: '${r?.order ?? 0}');
  late final _pattern = TextEditingController(text: r?.pattern ?? widget.pattern ?? '');
  late final _replacement = TextEditingController(text: r?.replacement ?? '');
  late final _scope = TextEditingController(text: r == null ? (widget.book?.name ?? '') : (r!.scopeKind == 'global' ? '' : r!.scope));
  late bool _regex = r?.isRegex ?? false;
  late String _target = r == null ? 'content' : (r!.scopeTitle && r!.scopeContent ? 'all' : (r!.scopeTitle ? 'title' : 'content'));
  late String _kind = r?.scopeKind ?? (widget.book != null ? 'book' : 'global');
  late bool _enabled = r?.isEnabled ?? true;

  String _defaultName() {
    final p = widget.pattern!.replaceAll('\n', ' ');
    final short = p.length > 16 ? '${p.substring(0, 16)}…' : p;
    return widget.book == null ? short : '${widget.book!.name}－$short';
  }

  @override
  void initState() {
    super.initState();
    for (final c in [_pattern, _replacement]) {
      c.addListener(() => setState(() {}));
    }
  }

  ReplaceRule _build() => ReplaceRule(
        id: r?.id,
        name: _name.text.trim(),
        group: _group.text.trim(),
        order: int.tryParse(_order.text.trim()) ?? 0,
        pattern: _pattern.text,
        replacement: _replacement.text,
        isRegex: _regex,
        scopeTitle: _target != 'content',
        scopeContent: _target != 'title',
        scope: _kind == 'global' ? '' : _scope.text.trim(),
        isEnabled: _enabled,
      );

  Future<void> _save() async {
    if (_pattern.text.isEmpty) {
      toast(context, '替換規則不能是空的');
      return;
    }
    final rule = _build();
    if (rule.isRegex && rule.regex == null) {
      toast(context, '正則寫法有誤，請檢查');
      return;
    }
    if (_kind != 'global' && rule.scope.isEmpty) {
      toast(context, _kind == 'book' ? '請填書籍名稱' : '請選擇書源');
      return;
    }
    if (rule.name.isEmpty) rule.name = rule.pattern.length > 20 ? '${rule.pattern.substring(0, 20)}…' : rule.pattern;
    await ReplaceRules.instance.put(rule);
    if (mounted) Navigator.pop(context, rule);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    Widget group(List<Widget> children) => Card(
          margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Column(children: [
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0) Divider(height: 1, indent: 16, color: cs.outlineVariant.withValues(alpha: 0.5)),
              children[i],
            ],
          ]),
        );
    Widget field(String label, TextEditingController c, {bool required = false, String? hint, int maxLines = 1, TextInputType? type}) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
          child: Row(crossAxisAlignment: maxLines > 1 ? CrossAxisAlignment.start : CrossAxisAlignment.center, children: [
            SizedBox(
              width: 92,
              child: Padding(
                padding: EdgeInsets.only(top: maxLines > 1 ? 12 : 0),
                child: Text.rich(TextSpan(text: label, children: [if (required) TextSpan(text: '*', style: TextStyle(color: cs.error))])),
              ),
            ),
            Expanded(
              child: TextField(
                controller: c,
                minLines: 1,
                maxLines: maxLines,
                keyboardType: type,
                textAlign: maxLines > 1 ? TextAlign.start : TextAlign.end,
                decoration: InputDecoration(border: InputBorder.none, filled: false, hintText: hint, isDense: true),
              ),
            ),
          ]),
        );
    Widget seg(String label, List<(String, String)> opts, String value, ValueChanged<String> onChanged, {bool required = true}) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
          child: Row(children: [
            Text.rich(TextSpan(text: label, children: [if (required) TextSpan(text: '*', style: TextStyle(color: cs.error))])),
            const Spacer(),
            SegmentedButton<String>(
              showSelectedIcon: false,
              style: const ButtonStyle(visualDensity: VisualDensity.compact),
              segments: [for (final (v, l) in opts) ButtonSegment(value: v, label: Text(l))],
              selected: {value},
              onSelectionChanged: (v) => onChanged(v.first),
            ),
          ]),
        );

    final preview = widget.sample;
    final rule = _build();
    final sources = AppStore.instance.sources;
    return Scaffold(
      appBar: AppBar(title: Text(r == null ? '新增淨化規則' : '編輯淨化規則')),
      body: MaxWidth(
        child: ListView(padding: const EdgeInsets.only(top: 8, bottom: 24), children: [
          group([
            field('規則名稱', _name, required: true, hint: '不填就用替換規則當名稱'),
            Column(children: [
              field('分組', _group, hint: '可選擇分組'),
              if (ReplaceRules.instance.groups.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(108, 0, 16, 8),
                  child: Wrap(spacing: 6, children: [
                    for (final g in ReplaceRules.instance.groups) ActionChip(label: Text(g), onPressed: () => _group.text = g, visualDensity: VisualDensity.compact),
                  ]),
                ),
            ]),
            field('排序', _order, type: TextInputType.number),
          ]),
          group([
            seg('規則類型', const [('text', '文本'), ('regex', '正則')], _regex ? 'regex' : 'text', (v) => setState(() => _regex = v == 'regex')),
            field('替換規則', _pattern, required: true, hint: _regex ? '正規表示式' : '要替換的文字', maxLines: 6),
            if (_regex && _pattern.text.isNotEmpty && rule.regex == null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: Text('正則寫法有誤', style: TextStyle(color: cs.error, fontSize: 12.5)),
              ),
          ]),
          group([
            seg('替換對象', const [('all', '全部'), ('title', '標題'), ('content', '正文')], _target, (v) => setState(() => _target = v), required: false),
            field('替換內容', _replacement, hint: '留空就是刪除', maxLines: 3),
          ]),
          group([
            seg('作用範圍', const [('book', '書籍'), ('source', '書源'), ('global', '全局')], _kind, (v) {
              setState(() {
                _kind = v;
                if (v == 'book' && !_scope.text.contains('://')) {
                  _scope.text = _scope.text.isEmpty ? (widget.book?.name ?? '') : _scope.text;
                } else if (v == 'book') {
                  _scope.text = widget.book?.name ?? '';
                } else if (v == 'source') {
                  _scope.text = widget.book != null && widget.book!.origin.contains('://') ? widget.book!.origin : '';
                }
              });
            }),
            if (_kind == 'book') field('書籍名稱', _scope, hint: '多本用逗號分隔'),
            if (_kind == 'source')
              ListTile(
                title: const Text('書源'),
                trailing: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 220),
                  child: Text(
                    _scope.text.isEmpty ? '選擇書源' : (sources.where((s) => s.url == _scope.text).firstOrNull?.name ?? _scope.text),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: cs.onSurfaceVariant),
                  ),
                ),
                onTap: () async {
                  final picked = await showModalBottomSheet<String>(
                    context: context,
                    isScrollControlled: true,
                    builder: (c) => SizedBox(
                      height: MediaQuery.of(context).size.height * 0.6,
                      child: ListView(children: [
                        for (final s in sources) ListTile(title: Text(s.name), subtitle: Text(s.url, maxLines: 1), onTap: () => Navigator.pop(c, s.url)),
                      ]),
                    ),
                  );
                  if (picked != null) setState(() => _scope.text = picked);
                },
              ),
          ]),
          group([
            SwitchListTile(
              title: Text.rich(TextSpan(text: '啟用', children: [TextSpan(text: '*', style: TextStyle(color: cs.error))])),
              value: _enabled,
              onChanged: (v) => setState(() => _enabled = v),
            ),
          ]),
          if (preview != null && preview.isNotEmpty && _pattern.text.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('預覽', style: t.titleSmall),
                const SizedBox(height: 6),
                Text(rule.apply(preview), style: TextStyle(color: cs.onSurfaceVariant, height: 1.6)),
              ]),
            ),
        ]),
      ),
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: FilledButton(
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
          onPressed: _save,
          child: const Text('儲存'),
        ),
      ),
    );
  }
}
