// 漫畫即時翻譯設定頁：辨識方式（iOS 離線 OCR／VLM）、翻譯引擎（免費／OpenAI 相容 AI）、
// 語言、API 範本與連線測試、預翻譯、快取與單本漫畫名詞表。

import 'package:flutter/material.dart';

import '../services/app_locale.dart';
import '../services/manga_translator.dart';
import '../store.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';

class MangaTranslateSettingsPage extends StatefulWidget {
  /// 若從漫畫閱讀器進入，帶入 bookUrl 可管理該本漫畫的專有名詞表
  final String? bookUrl;
  final String? bookName;
  const MangaTranslateSettingsPage({super.key, this.bookUrl, this.bookName});

  @override
  State<MangaTranslateSettingsPage> createState() => _MangaTranslateSettingsPageState();
}

class _MangaTranslateSettingsPageState extends State<MangaTranslateSettingsPage> {
  final _urlCtl = TextEditingController();
  final _keyCtl = TextEditingController();
  final _modelCtl = TextEditingController();
  final _promptCtl = TextEditingController();
  bool _hideKey = true;
  bool _testing = false;
  int? _cacheBytes;

  AppStore get store => AppStore.instance;

  @override
  void initState() {
    super.initState();
    _syncFields();
    _loadCacheSize();
  }

  void _syncFields() {
    _urlCtl.text = MangaTranslateConfig.llmBaseUrl;
    _keyCtl.text = MangaTranslateConfig.llmApiKey;
    _modelCtl.text = MangaTranslateConfig.llmModel;
    _promptCtl.text = MangaTranslateConfig.llmPrompt;
  }

  Future<void> _loadCacheSize() async {
    final sz = await MangaTranslationService.instance.cacheSizeBytes();
    if (mounted) setState(() => _cacheBytes = sz);
  }

  @override
  void dispose() {
    _urlCtl.dispose();
    _keyCtl.dispose();
    _modelCtl.dispose();
    _promptCtl.dispose();
    super.dispose();
  }

  Future<void> _applyPreset(LlmPreset p) async {
    await store.set('mangaLlmPreset', p.id);
    if (p.id != 'custom') {
      await store.set('mangaLlmBaseUrl', p.baseUrl);
      await store.set('mangaLlmModel', MangaTranslateConfig.ocrEngine == 'vlm' ? p.vlmModel : p.defaultModel);
      _urlCtl.text = p.baseUrl;
      _modelCtl.text = MangaTranslateConfig.llmModel;
    }
    if (mounted) setState(() {});
  }

  Future<void> _saveApiFields() async {
    await store.set('mangaLlmBaseUrl', _urlCtl.text.trim());
    await store.set('mangaLlmApiKey', _keyCtl.text.trim());
    await store.set('mangaLlmModel', _modelCtl.text.trim());
    await store.set('mangaLlmPrompt', _promptCtl.text.trim());
  }

  Future<void> _testApi() async {
    await _saveApiFields();
    setState(() => _testing = true);
    try {
      final out = await MangaTextTranslator.testConnection(
        baseUrl: _urlCtl.text.trim(),
        apiKey: _keyCtl.text.trim(),
        model: _modelCtl.text.trim(),
      );
      if (mounted) toast(context, '連線成功（こんにちは → $out）');
    } catch (e) {
      if (mounted) toast(context, '連線失敗：${friendlyError(e)}');
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _addGlossaryEntry() async {
    final url = widget.bookUrl;
    if (url == null) return;
    final src = TextEditingController();
    final dst = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(tr('新增名詞對照')),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: src, autofocus: true, decoration: InputDecoration(labelText: tr('原文（角色名／專詞）'))),
          const SizedBox(height: 10),
          TextField(controller: dst, decoration: InputDecoration(labelText: tr('固定譯名'))),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: Text(tr('取消'))),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: Text(tr('加入'))),
        ],
      ),
    );
    final k = src.text.trim(), v = dst.text.trim();
    src.dispose();
    dst.dispose();
    if (ok == true && k.isNotEmpty && v.isNotEmpty) {
      final cur = Map<String, String>.from(MangaTranslationService.instance.glossaryOf(url));
      cur[k] = v;
      await MangaTranslationService.instance.saveGlossary(url, cur);
      if (mounted) setState(() {});
    }
  }

  static String _fmtBytes(int b) {
    if (b < 1024) return '$b B';
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(1)} KB';
    return '${(b / 1024 / 1024).toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final ocr = MangaTranslateConfig.ocrEngine;
        final trans = MangaTranslateConfig.translatorEngine;
        final needLlm = ocr == 'vlm' || trans == 'llm';
        final glossary = widget.bookUrl != null ? MangaTranslationService.instance.glossaryOf(widget.bookUrl!) : const <String, String>{};

        return Scaffold(
          appBar: AppBar(title: Text(tr('漫畫翻譯'))),
          body: MaxWidth(
            child: ListView(
              padding: EdgeInsets.only(bottom: MediaQuery.of(context).padding.bottom + 32),
              children: [
                const SectionTitle('辨識方式'),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: SegmentedButton<String>(
                    showSelectedIcon: false,
                    segments: [
                      ButtonSegment(value: 'vision', label: Text(tr('系統離線 OCR'))),
                      ButtonSegment(value: 'vlm', label: Text(tr('VLM 看圖直譯'))),
                    ],
                    selected: {ocr},
                    onSelectionChanged: (v) async {
                      await store.set('mangaOcrEngine', v.first);
                      _syncFields();
                    },
                  ),
                ),
                if (ocr == 'vision') ...[
                  const SectionTitle('翻譯引擎'),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: SegmentedButton<String>(
                      showSelectedIcon: false,
                      segments: [
                        ButtonSegment(value: 'free', label: Text(tr('免費翻譯'))),
                        ButtonSegment(value: 'llm', label: Text(tr('自訂 AI 模型'))),
                      ],
                      selected: {trans},
                      onSelectionChanged: (v) => store.set('mangaTransEngine', v.first),
                    ),
                  ),
                ],
                const SectionTitle('語言'),
                GroupCard(children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(tr('來源語言'), style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
                      const SizedBox(height: 8),
                      Wrap(spacing: 8, runSpacing: 6, children: [
                        for (final (v, label) in const [
                          ('auto', '自動'),
                          ('ja', '日文'),
                          ('ko', '韓文'),
                          ('en', '英文'),
                        ])
                          ChoiceChip(
                            label: Text(tr(label)),
                            selected: MangaTranslateConfig.sourceLang == v,
                            onSelected: (_) => store.set('mangaTransSrc', v),
                          ),
                      ]),
                    ]),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(tr('目標語言'), style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: SegmentedButton<String>(
                          showSelectedIcon: false,
                          segments: [
                            ButtonSegment(value: 'auto', label: Text(tr('跟隨介面'))),
                            ButtonSegment(value: 'zh_Hant', label: const Text('繁體中文')),
                            ButtonSegment(value: 'zh_Hans', label: const Text('简体中文')),
                          ],
                          selected: {MangaTranslateConfig.targetLangPref},
                          onSelectionChanged: (v) => store.set('mangaTransDst', v.first),
                        ),
                      ),
                    ]),
                  ),
                ]),
                if (needLlm) ...[
                  const SectionTitle('AI 模型設定'),
                  GroupCard(children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
                      child: Wrap(spacing: 8, runSpacing: 6, children: [
                        for (final p in llmPresets)
                          ChoiceChip(
                            label: Text(tr(p.label)),
                            selected: MangaTranslateConfig.llmPreset == p.id,
                            onSelected: (_) => _applyPreset(p),
                          ),
                      ]),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 6, 16, 14),
                      child: Column(children: [
                        TextField(
                          controller: _urlCtl,
                          decoration: InputDecoration(labelText: tr('API 網址（Base URL）'), hintText: 'https://api.deepseek.com/v1'),
                          onChanged: (v) => store.set('mangaLlmBaseUrl', v.trim()),
                        ),
                        const SizedBox(height: 10),
                        TextField(
                          controller: _keyCtl,
                          obscureText: _hideKey,
                          decoration: InputDecoration(
                            labelText: 'API Key',
                            suffixIcon: IconButton(
                              icon: Icon(_hideKey ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                              onPressed: () => setState(() => _hideKey = !_hideKey),
                            ),
                          ),
                          onChanged: (v) => store.set('mangaLlmApiKey', v.trim()),
                        ),
                        const SizedBox(height: 10),
                        TextField(
                          controller: _modelCtl,
                          decoration: InputDecoration(labelText: tr('模型名稱'), hintText: 'deepseek-chat / gemini-2.5-flash'),
                          onChanged: (v) => store.set('mangaLlmModel', v.trim()),
                        ),
                        const SizedBox(height: 10),
                        TextField(
                          controller: _promptCtl,
                          maxLines: 2,
                          decoration: InputDecoration(labelText: tr('補充提示詞（選填）')),
                          onChanged: (v) => store.set('mangaLlmPrompt', v.trim()),
                        ),
                        const SizedBox(height: 12),
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            onPressed: _testing ? null : _testApi,
                            icon: _testing
                                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                                : const Icon(Icons.bolt_outlined, size: 18),
                            label: Text(tr(_testing ? '測試中…' : '測試連線')),
                          ),
                        ),
                      ]),
                    ),
                  ]),
                ],
                if (widget.bookUrl != null) ...[
                  SectionTitle(
                    '本書名詞表',
                    trailing: TextButton.icon(
                      onPressed: _addGlossaryEntry,
                      icon: const Icon(Icons.add, size: 18),
                      label: Text(tr('新增')),
                    ),
                  ),
                  GroupCard(children: [
                    if (glossary.isEmpty)
                      ListTile(title: Text(tr('尚無名詞對照'), style: TextStyle(color: cs.onSurfaceVariant)))
                    else
                      for (final e in glossary.entries)
                        ListTile(
                          title: Text('${e.key}  →  ${e.value}'),
                          trailing: IconButton(
                            icon: const Icon(Icons.close, size: 18),
                            onPressed: () async {
                              final next = Map<String, String>.from(glossary)..remove(e.key);
                              await MangaTranslationService.instance.saveGlossary(widget.bookUrl!, next);
                              if (mounted) setState(() {});
                            },
                          ),
                        ),
                  ]),
                ],
                const SectionTitle('快取與預翻'),
                GroupCard(children: [
                  SwitchListTile(
                    secondary: const Icon(Icons.auto_awesome_outlined),
                    title: Text(tr('自動預翻後面兩頁')),
                    value: MangaTranslateConfig.autoPreload,
                    onChanged: (v) => store.set('mangaTransPreload', v),
                  ),
                  ListTile(
                    leading: const Icon(Icons.cleaning_services_outlined),
                    title: Text(tr('清除翻譯快取')),
                    trailing: Text(_cacheBytes == null ? '' : _fmtBytes(_cacheBytes!), style: TextStyle(color: cs.onSurfaceVariant)),
                    onTap: () async {
                      await MangaTranslationService.instance.clearCache();
                      setState(() => _cacheBytes = 0);
                      if (context.mounted) toast(context, '已清除');
                    },
                  ),
                ]),
              ],
            ),
          ),
        );
      },
    );
  }
}
