import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../services/backup.dart';
import '../services/txt_toc_rules.dart';
import '../ui/widgets.dart';

/// TXT 目錄規則：開關、排序、編輯、匯入匯出
class TxtTocRulesPage extends StatefulWidget {
  const TxtTocRulesPage({super.key});

  @override
  State<TxtTocRulesPage> createState() => _TxtTocRulesPageState();
}

class _TxtTocRulesPageState extends State<TxtTocRulesPage> {
  final _store = TxtTocRules.instance;

  @override
  void initState() {
    super.initState();
    _store.load().then((_) {
      if (mounted) setState(() {});
    });
  }

  Future<void> _save() async {
    await _store.save();
    if (mounted) setState(() {});
  }

  Future<void> _edit([TxtTocRule? r]) async {
    final edited = await Navigator.push<TxtTocRule>(
      context,
      MaterialPageRoute(fullscreenDialog: true, builder: (_) => TxtTocRuleEditor(rule: r)),
    );
    if (edited == null) return;
    if (r == null) {
      _store.rules.add(edited);
    } else {
      final i = _store.rules.indexOf(r);
      if (i >= 0) _store.rules[i] = edited;
    }
    await _save();
  }

  Future<void> _import(String how) async {
    try {
      String? text;
      switch (how) {
        case 'file':
          final r = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: const ['json', 'txt'], withData: true);
          final b = r?.files.firstOrNull?.bytes;
          if (b != null) text = utf8.decode(b, allowMalformed: true);
        case 'clip':
          text = (await Clipboard.getData('text/plain'))?.text;
        case 'url':
          final c = TextEditingController();
          final u = await showDialog<String>(
            context: context,
            builder: (d) => AlertDialog(
              title: const Text('從網址匯入'),
              content: TextField(controller: c, autofocus: true, keyboardType: TextInputType.url, decoration: const InputDecoration(hintText: 'https://')),
              actions: [
                TextButton(onPressed: () => Navigator.pop(d), child: const Text('取消')),
                FilledButton(onPressed: () => Navigator.pop(d, c.text.trim()), child: const Text('匯入')),
              ],
            ),
          );
          if (u == null || u.isEmpty) return;
          final resp = await http.get(Uri.parse(u));
          text = utf8.decode(resp.bodyBytes, allowMalformed: true);
      }
      if (text == null || text.trim().isEmpty) return;
      final (a, u) = await _store.import(text.trim());
      if (mounted) {
        setState(() {});
        toast(context, '新增 $a 條、更新 $u 條');
      }
    } catch (e) {
      if (mounted) toast(context, '匯入失敗：不是 TXT 目錄規則');
    }
  }

  Future<void> _menu() async {
    final v = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(leading: const Icon(Icons.file_open_outlined), title: const Text('從檔案匯入'), onTap: () => Navigator.pop(c, 'file')),
          ListTile(leading: const Icon(Icons.link), title: const Text('從網址匯入'), onTap: () => Navigator.pop(c, 'url')),
          ListTile(leading: const Icon(Icons.content_paste), title: const Text('從剪貼簿匯入'), onTap: () => Navigator.pop(c, 'clip')),
          ListTile(leading: const Icon(Icons.ios_share), title: const Text('匯出'), onTap: () => Navigator.pop(c, 'export')),
          ListTile(leading: const Icon(Icons.restore), title: const Text('恢復預設規則'), onTap: () => Navigator.pop(c, 'reset')),
        ]),
      ),
    );
    switch (v) {
      case 'file' || 'url' || 'clip':
        await _import(v!);
      case 'export':
        await Backup.saveText('txtTocRules.json', const JsonEncoder.withIndent('  ').convert(_store.rules.map((e) => e.toJson()).toList()));
      case 'reset':
        if (!mounted) return;
        final ok = await showDialog<bool>(
          context: context,
          builder: (d) => AlertDialog(
            title: const Text('恢復預設規則？'),
            content: const Text('自己新增或修改的規則會被取代。'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('取消')),
              FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('恢復')),
            ],
          ),
        );
        if (ok == true) {
          await _store.resetDefaults();
          if (mounted) setState(() {});
        }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final rules = _store.rules;
    return Scaffold(
      appBar: AppBar(
        title: const Text('TXT 目錄規則'),
        actions: [
          IconButton(tooltip: '新增', icon: const Icon(Icons.add), onPressed: () => _edit()),
          IconButton(tooltip: '更多', icon: const Icon(Icons.more_horiz), onPressed: _menu),
        ],
      ),
      body: MaxWidth(
        child: ReorderableListView.builder(
          padding: const EdgeInsets.only(bottom: 40),
          buildDefaultDragHandles: false,
          header: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
            child: Text('匯入 TXT 時自動用找到最多標題的規則', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
          ),
          itemCount: rules.length,
          onReorder: (a, b) {
            if (b > a) b--;
            rules.insert(b, rules.removeAt(a));
            _save();
          },
          itemBuilder: (_, i) {
            final r = rules[i];
            return Dismissible(
              key: ValueKey('rule${r.id}'),
              direction: DismissDirection.endToStart,
              background: Container(
                color: cs.error,
                alignment: Alignment.centerRight,
                padding: const EdgeInsets.only(right: 20),
                child: Icon(Icons.delete_outline, color: cs.onError),
              ),
              onDismissed: (_) {
                rules.remove(r);
                _save();
              },
              child: ListTile(
                leading: ReorderableDragStartListener(index: i, child: const Icon(Icons.drag_handle)),
                title: Text(r.name.isEmpty ? '（未命名）' : r.name),
                subtitle: Text(
                  r.bySize ? '按長度分段' : (r.valid ? r.example.split('\n').first : '正則語法錯誤'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: r.valid ? null : cs.error),
                ),
                trailing: Switch(
                  value: r.enable,
                  onChanged: (v) {
                    r.enable = v;
                    _save();
                  },
                ),
                onTap: () => _edit(r),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// 編輯一條規則：名稱、正則、標題 JavaScript、啟用；下方用測試文字即時看找到的標題
class TxtTocRuleEditor extends StatefulWidget {
  final TxtTocRule? rule;
  const TxtTocRuleEditor({super.key, this.rule});

  @override
  State<TxtTocRuleEditor> createState() => _TxtTocRuleEditorState();
}

class _TxtTocRuleEditorState extends State<TxtTocRuleEditor> {
  late final _name = TextEditingController(text: widget.rule?.name ?? '');
  late final _rule = TextEditingController(text: widget.rule?.rule ?? '');
  late final _js = TextEditingController(text: widget.rule?.titleJs ?? '');
  late final _test = TextEditingController(text: widget.rule?.example ?? '');
  late final _replace = TextEditingController(text: widget.rule?.replacement ?? '');
  late bool _enable = widget.rule?.enable ?? true;
  List<String> _titles = const [];
  String? _error;

  @override
  void initState() {
    super.initState();
    _run();
  }

  TxtTocRule _current() => TxtTocRule(
        id: widget.rule?.id ?? DateTime.now().millisecondsSinceEpoch,
        name: _name.text.trim(),
        rule: _rule.text,
        replacement: _replace.text,
        example: _test.text,
        titleJs: _js.text,
        enable: _enable,
        serialNumber: widget.rule?.serialNumber ?? 999,
      );

  Future<void> _run() async {
    final r = _current();
    if (r.bySize) {
      setState(() {
        _error = null;
        _titles = const [];
      });
      return;
    }
    final re = r.regex;
    if (re == null) {
      setState(() {
        _error = '正則語法錯誤';
        _titles = const [];
      });
      return;
    }
    var titles = [for (final m in re.allMatches(_test.text)) if (m.group(0)!.trim().isNotEmpty) r.titleOf(m)];
    titles = await TxtTocRules.applyTitleJs(r, titles);
    if (mounted) {
      setState(() {
        _error = null;
        _titles = titles;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    InputDecoration deco(String hint) => InputDecoration(hintText: hint, border: InputBorder.none, filled: false, isDense: true);
    const mono = TextStyle(fontFamily: 'monospace', fontSize: 14);
    return Scaffold(
      appBar: AppBar(
        leading: TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        leadingWidth: 72,
        title: const Text('TXT 目錄規則'),
        actions: [
          TextButton(
            onPressed: () {
              final r = _current();
              if (r.name.isEmpty) {
                toast(context, '請輸入名稱');
                return;
              }
              if (!r.valid) {
                toast(context, '正則語法錯誤');
                return;
              }
              Navigator.pop(context, r);
            },
            child: const Text('儲存', style: TextStyle(fontWeight: FontWeight.w700)),
          ),
        ],
      ),
      body: MaxWidth(
        child: ListView(padding: const EdgeInsets.only(bottom: 40), children: [
          GroupCard(children: [
            ListTile(title: TextField(controller: _name, decoration: deco('名稱'))),
            ListTile(
              title: TextField(controller: _rule, decoration: deco('目錄正則'), style: mono, maxLines: 4, minLines: 1, onChanged: (_) => _run()),
            ),
            ListTile(
              title: TextField(controller: _replace, decoration: deco(r'標題改寫（可選，例如 第$1章）'), onChanged: (_) => _run()),
            ),
            ListTile(
              title: TextField(
                  controller: _js, decoration: deco('標題處理 JavaScript（可選，result 是標題）'), style: mono, maxLines: 4, minLines: 1, onChanged: (_) => _run()),
            ),
            SwitchListTile(title: const Text('啟用'), value: _enable, onChanged: (v) => setState(() => _enable = v)),
          ]),
          const SectionTitle('測試文字'),
          GroupCard(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: TextField(
                controller: _test,
                decoration: deco('貼上幾行內容試試看'),
                maxLines: 8,
                minLines: 5,
                onChanged: (_) => _run(),
              ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
              child: _error != null
                  ? Text(_error!, style: TextStyle(color: cs.error))
                  : _rule.text.trim().isEmpty
                      ? Text('沒有正則：按長度分段', style: TextStyle(color: cs.onSurfaceVariant))
                      : _titles.isEmpty
                          ? Text('沒有找到標題', style: TextStyle(color: cs.onSurfaceVariant))
                          : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text('找到 ${_titles.length} 個標題', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                              const SizedBox(height: 4),
                              for (final t in _titles.take(50)) Text(t, style: const TextStyle(height: 1.6)),
                            ]),
            ),
          ]),
        ]),
      ),
    );
  }
}

/// 選一條規則重新拆章：null 代表自動
Future<(bool, TxtTocRule?)?> pickTxtTocRule(BuildContext context) async {
  await TxtTocRules.instance.load();
  if (!context.mounted) return null;
  return showModalBottomSheet<(bool, TxtTocRule?)>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (c) => SizedBox(
      height: MediaQuery.of(context).size.height * 0.6,
      child: ListView(children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
          child: Text('用哪條規則重新拆章？', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        ),
        ListTile(
          leading: const Icon(Icons.auto_awesome_outlined),
          title: const Text('自動'),
          subtitle: const Text('用找到最多標題的規則'),
          onTap: () => Navigator.pop(c, (true, null)),
        ),
        for (final r in TxtTocRules.instance.rules)
          if (r.valid)
            ListTile(
              leading: Icon(r.bySize ? Icons.straighten : Icons.format_list_numbered),
              title: Text(r.name),
              subtitle: r.example.isEmpty ? null : Text(r.example.split('\n').first, maxLines: 1, overflow: TextOverflow.ellipsis),
              onTap: () => Navigator.pop(c, (true, r)),
            ),
      ]),
    ),
  );
}
