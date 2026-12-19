// 漫畫即時翻譯設定頁（完整融合 VeneraX 模型庫／模型來源與授權／加速與並行設定／提示詞／多翻譯服務
// 與閱多 iOS Vision 離線 OCR／本機 GGUF 離線小模型）。

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../services/app_locale.dart';
import '../services/local_manga_models.dart';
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
  int? _cacheBytes;

  AppStore get store => AppStore.instance;
  LocalMangaModels get models => LocalMangaModels.instance;

  @override
  void initState() {
    super.initState();
    _loadCacheSize();
    models.refreshInstalled();
  }

  Future<void> _loadCacheSize() async {
    final sz = await MangaTranslationService.instance.cacheSizeBytes();
    if (mounted) setState(() => _cacheBytes = sz);
  }

  static String _fmtBytes(int b) {
    if (b < 1024) return '$b B';
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(1)} KB';
    if (b < 1024 * 1024 * 1024) return '${(b / 1024 / 1024).toStringAsFixed(1)} MB';
    return '${(b / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
  }

  String _ocrLabel(String v) => switch (v) {
        'manga_ocr' => '離線 ONNX 模型',
        'vlm' => 'VLM 看圖直譯',
        _ => 'iOS Vision 離線 OCR',
      };

  String _serviceSummary() {
    final active = TranslationProviderStore.active;
    if (active.kind == 'local_llm') {
      final id = LocalMangaModels.selectedLlmId;
      if (id == 'custom') {
        final p = LocalMangaModels.customGgufPath;
        return p.isEmpty ? '本機模型' : p.split(RegExp(r'[/\\]')).last;
      }
      final m = localLlmModels.firstWhere((e) => e.id == id, orElse: () => localLlmModels.first);
      return m.name.split('（').first;
    }
    if (active.kind == 'openai') {
      return active.name.isNotEmpty ? active.name : (active.model.isNotEmpty ? active.model : '自訂 AI');
    }
    return 'Google 翻譯';
  }

  String _modelsSummary() {
    var count = 0;
    for (final m in allLocalModels) {
      if (models.isInstalledSync(m.id)) count++;
    }
    if (LocalMangaModels.customGgufPath.isNotEmpty) count++;
    if (count == 0) return '未下載';
    return '$count 個 · ${_fmtBytes(models.totalInstalledBytes)}';
  }

  String _srcLangLabel(String v) => switch (v) {
        'ja' => '日文',
        'zh' => '中文',
        'en' => '英文',
        'ko' => '韓文',
        'latin' => '拉丁字母',
        'cyrillic' => '西里爾字母',
        'th' => '泰語',
        _ => '自動',
      };

  String _dstLangLabel(String v) => switch (v) {
        'zh_Hant' => '繁體中文',
        'zh_Hans' => '简体中文',
        _ => '跟隨介面',
      };

  String _inpaintLabel(String v) => switch (v) {
        'bubble' => '氣泡覆蓋',
        'none' => '不消除',
        _ => '智慧消除',
      };

  void _pickOption({
    required String title,
    required String current,
    required List<(String value, String label)> items,
    required Future<void> Function(String value) onPick,
    bool translateLabels = true,
  }) {
    showModalBottomSheet(
      context: context,
      builder: (c) {
        final primary = Theme.of(c).colorScheme.primary;
        return SafeArea(
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(tr(title), style: Theme.of(c).textTheme.titleMedium),
                ),
              ),
              for (final (value, label) in items)
                ListTile(
                  leading: Icon(
                    current == value ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                    color: current == value ? primary : null,
                  ),
                  title: Text(translateLabels ? tr(label) : label),
                  onTap: () async {
                    Navigator.pop(c);
                    await onPick(value);
                  },
                ),
              const SizedBox(height: 8),
            ]),
          ),
        );
      },
    );
  }

  Widget _navTile(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String value,
    required VoidCallback onTap,
    bool translateValue = true,
  }) {
    final cs = Theme.of(context).colorScheme;
    return ListTile(
      leading: Icon(icon),
      title: Text(tr(title)),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 156),
          child: Text(
            translateValue ? tr(value) : value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13.5),
          ),
        ),
        const SizedBox(width: 4),
        Icon(Icons.chevron_right, size: 18, color: cs.onSurfaceVariant),
      ]),
      onTap: onTap,
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: Listenable.merge([store, models]),
      builder: (context, _) {
        final ocr = MangaTranslateConfig.ocrEngine;
        final glossaryCount =
            widget.bookUrl != null ? MangaTranslationService.instance.glossaryOf(widget.bookUrl!).length : 0;

        return Scaffold(
          appBar: AppBar(title: Text(tr('漫畫翻譯'))),
          body: MaxWidth(
            child: ListView(
              padding: EdgeInsets.only(bottom: MediaQuery.of(context).padding.bottom + 32),
              children: [
                const SectionTitle('引擎'),
                GroupCard(children: [
                  _navTile(
                    context,
                    icon: Icons.document_scanner_outlined,
                    title: '辨識方式',
                    value: _ocrLabel(ocr),
                    onTap: () => _pickOption(
                      title: '辨識方式',
                      current: ocr,
                      items: const [
                        ('vision', 'iOS Vision 離線 OCR'),
                        ('manga_ocr', '離線 ONNX 模型'),
                        ('vlm', 'VLM 看圖直譯'),
                      ],
                      onPick: (v) => store.set('mangaOcrEngine', v),
                    ),
                  ),
                  _navTile(
                    context,
                    icon: Icons.translate,
                    title: ocr == 'vlm' ? 'VLM 模型服務' : '翻譯服務',
                    value: ocr == 'vlm'
                        ? (MangaTranslateConfig.llmModel.isEmpty ? '未設定' : MangaTranslateConfig.llmModel)
                        : _serviceSummary(),
                    translateValue: ocr != 'vlm',
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => _TranslationServicePage(vlmMode: ocr == 'vlm')),
                    ),
                  ),
                  _navTile(
                    context,
                    icon: Icons.download_for_offline_outlined,
                    title: '模型管理',
                    value: _modelsSummary(),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const _ModelManagerPage()),
                    ),
                  ),
                  _navTile(
                    context,
                    icon: Icons.edit_note_outlined,
                    title: '翻譯提示詞',
                    value: MangaTranslateConfig.customSystemPrompt.isEmpty ? '二次元預設' : '自訂',
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const _PromptSettingsPage()),
                    ),
                  ),
                ]),
                const SectionTitle('語言與進階'),
                GroupCard(children: [
                  _navTile(
                    context,
                    icon: Icons.record_voice_over_outlined,
                    title: '來源語言',
                    value: _srcLangLabel(MangaTranslateConfig.sourceLang),
                    onTap: () => _pickOption(
                      title: '來源語言',
                      current: MangaTranslateConfig.sourceLang,
                      items: const [
                        ('auto', '自動'),
                        ('ja', '日文'),
                        ('zh', '中文'),
                        ('en', '英文'),
                        ('ko', '韓文'),
                        ('latin', '拉丁字母'),
                        ('cyrillic', '西里爾字母'),
                        ('th', '泰語'),
                      ],
                      onPick: (v) => store.set('mangaTransSrc', v),
                    ),
                  ),
                  _navTile(
                    context,
                    icon: Icons.language_outlined,
                    title: '目標語言',
                    value: _dstLangLabel(MangaTranslateConfig.targetLangPref),
                    translateValue: MangaTranslateConfig.targetLangPref == 'auto',
                    onTap: () => _pickOption(
                      title: '目標語言',
                      current: MangaTranslateConfig.targetLangPref,
                      items: [
                        ('auto', tr('跟隨介面')),
                        ('zh_Hant', '繁體中文'),
                        ('zh_Hans', '简体中文'),
                      ],
                      translateLabels: false,
                      onPick: (v) => store.set('mangaTransDst', v),
                    ),
                  ),
                  _navTile(
                    context,
                    icon: Icons.tune_outlined,
                    title: '加速與並行設定',
                    value: _inpaintLabel(MangaTranslateConfig.inpaintMode),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const _AccelerationSettingsPage()),
                    ),
                  ),
                ]),
                const SectionTitle('閱讀與快取'),
                GroupCard(children: [
                  if (widget.bookUrl != null)
                    _navTile(
                      context,
                      icon: Icons.menu_book_outlined,
                      title: '本書名詞表',
                      value: glossaryCount == 0 ? '未設定' : '$glossaryCount 條',
                      onTap: () async {
                        await Navigator.push(
                          context,
                          MaterialPageRoute(builder: (_) => _GlossaryPage(bookUrl: widget.bookUrl!)),
                        );
                        if (mounted) setState(() {});
                      },
                    ),
                  SwitchListTile(
                    secondary: const Icon(Icons.bolt_outlined),
                    title: Text(tr('自動預翻後面兩頁')),
                    value: MangaTranslateConfig.autoPreload,
                    onChanged: (v) => store.set('mangaTransPreload', v),
                  ),
                  ListTile(
                    leading: const Icon(Icons.cleaning_services_outlined),
                    title: Text(tr('清除翻譯快取')),
                    trailing: Text(
                      _cacheBytes == null ? '' : _fmtBytes(_cacheBytes!),
                      style: TextStyle(color: cs.onSurfaceVariant),
                    ),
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

/// ============================================================
/// 子頁 1：加速與並行設定（對應 VeneraX「辨識加速、文字消除與並行設定」）
/// ============================================================
class _AccelerationSettingsPage extends StatelessWidget {
  const _AccelerationSettingsPage();

  String _accelLabel(String v) => switch (v) {
        'coreml' => 'CoreML（神經引擎）',
        'cpu' => '純 CPU',
        _ => '自動',
      };

  String _inpaintLabel(String v) => switch (v) {
        'bubble' => '氣泡覆蓋',
        'none' => '不消除',
        _ => '智慧消除',
      };

  void _pickAccel(BuildContext context, String cur) {
    showModalBottomSheet(
      context: context,
      builder: (c) {
        final primary = Theme.of(c).colorScheme.primary;
        Widget row(String v, String label) => ListTile(
              leading: Icon(cur == v ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                  color: cur == v ? primary : null),
              title: Text(tr(label)),
              onTap: () async {
                Navigator.pop(c);
                await AppStore.instance.set('mangaOcrAccel', v);
              },
            );
        return SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            row('auto', '自動'),
            row('coreml', 'CoreML（神經引擎）'),
            row('cpu', '純 CPU'),
            const SizedBox(height: 8),
          ]),
        );
      },
    );
  }

  void _showInpaintHelp(BuildContext context) {
    showDialog(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(tr('文字消除說明')),
        content: Text(tr('• 智慧消除：無需下載模型，自動辨識文字筆畫並由周圍背景擴散重建，保留氣泡外框、網點與漸層。\n'
            '• 氣泡覆蓋：取氣泡底色柔和羽化覆蓋原字，速度快。\n'
            '• 不消除：直接在原圖上方以高對比描邊字覆蓋譯文。')),
        actions: [FilledButton(onPressed: () => Navigator.pop(d), child: Text(tr('知道了')))],
      ),
    );
  }

  Widget _sliderRow(
    BuildContext context, {
    required String title,
    required int value,
    required int min,
    required int max,
    required ValueChanged<int> onChanged,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(tr(title), style: const TextStyle(fontSize: 15)),
        Row(children: [
          Expanded(
            child: Slider(
              value: value.toDouble().clamp(min.toDouble(), max.toDouble()),
              min: min.toDouble(),
              max: max.toDouble(),
              divisions: max - min,
              onChanged: (v) => onChanged(v.round()),
            ),
          ),
          SizedBox(
            width: 28,
            child: Text('$value', textAlign: TextAlign.right, style: TextStyle(color: cs.onSurfaceVariant)),
          ),
        ]),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final store = AppStore.instance;
    final models = LocalMangaModels.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([store, models]),
      builder: (context, _) {
        final accel = LocalMangaModels.ocrAccel;
        final inpaint = MangaTranslateConfig.inpaintMode;
        final rec = models.lastOcrRecord ?? tr('尚無辨識紀錄');
        return Scaffold(
          appBar: AppBar(title: Text(tr('加速與並行設定'))),
          body: MaxWidth(
            child: ListView(
              padding: EdgeInsets.only(bottom: MediaQuery.of(context).padding.bottom + 32),
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                  child: Text(tr('辨識加速、文字消除與並行設定'), style: TextStyle(color: cs.onSurfaceVariant)),
                ),
                GroupCard(children: [
                  ListTile(
                    title: Text(tr('本機辨識加速')),
                    subtitle: Text('${tr('本裝置')} · ${tr(_accelLabel(accel))}\n$rec',
                        style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant, height: 1.4)),
                    trailing: const Icon(Icons.chevron_right, size: 18),
                    onTap: () => _pickAccel(context, accel),
                  ),
                  ListTile(
                    title: Text(tr('文字消除')),
                    subtitle: Text(tr(_inpaintLabel(inpaint)), style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                    trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                      IconButton(
                        tooltip: tr('說明'),
                        icon: const Icon(Icons.help_outline, size: 20),
                        onPressed: () => _showInpaintHelp(context),
                      ),
                      DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          value: inpaint,
                          items: [
                            DropdownMenuItem(value: 'stroke', child: Text(tr('智慧消除'))),
                            DropdownMenuItem(value: 'bubble', child: Text(tr('氣泡覆蓋'))),
                            DropdownMenuItem(value: 'none', child: Text(tr('不消除'))),
                          ],
                          onChanged: (v) {
                            if (v != null) store.set('mangaInpaintMode', v);
                          },
                        ),
                      ),
                    ]),
                  ),
                  SwitchListTile(
                    title: Text(tr('僅翻譯對白氣泡')),
                    subtitle: Text(
                      models.isInstalledSync('enh_rtdetr') ? tr('已啟用 RT-DETR 對白增強') : tr('可於模型庫下載 RT-DETR INT8 增強'),
                      style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                    ),
                    value: MangaTranslateConfig.dialogueOnly,
                    onChanged: (v) => store.set('mangaDialogueOnly', v),
                  ),
                  _sliderRow(
                    context,
                    title: '預翻譯每次請求合併頁數',
                    value: MangaTranslateConfig.mergePages,
                    min: 1,
                    max: 4,
                    onChanged: (v) => store.set('mangaMergePages', v),
                  ),
                  _sliderRow(
                    context,
                    title: 'OCR 並行數（0 = 自動）',
                    value: MangaTranslateConfig.ocrConcurrency,
                    min: 0,
                    max: 4,
                    onChanged: (v) => store.set('mangaOcrThreads', v),
                  ),
                  _sliderRow(
                    context,
                    title: '圖片下載並發數',
                    value: MangaTranslateConfig.imgConcurrency,
                    min: 1,
                    max: 6,
                    onChanged: (v) => store.set('mangaImgConcurrency', v),
                  ),
                  _sliderRow(
                    context,
                    title: '翻譯請求並發數',
                    value: MangaTranslateConfig.transConcurrency,
                    min: 1,
                    max: 4,
                    onChanged: (v) => store.set('mangaTransConcurrency', v),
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

/// ============================================================
/// 子頁 2：模型管理（完全對標 VeneraX「我的模型 / 模型庫」、HF 來源、4 分類分頁與「模型來源與授權」）
/// ============================================================
class _ModelManagerPage extends StatefulWidget {
  const _ModelManagerPage();

  @override
  State<_ModelManagerPage> createState() => _ModelManagerPageState();
}

class _ModelManagerPageState extends State<_ModelManagerPage> {
  bool _showCatalog = true;
  int _tab = 0; // 0: 文字偵測, 1: 文字辨識, 2: 選用增強, 3: 離線翻譯

  AppStore get store => AppStore.instance;
  LocalMangaModels get models => LocalMangaModels.instance;

  @override
  void initState() {
    super.initState();
    models.refreshInstalled();
  }

  static String _fmtBytes(int b) {
    if (b <= 0) return '0 B';
    if (b < 1024) return '$b B';
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(1)} KB';
    if (b < 1024 * 1024 * 1024) return '${(b / 1024 / 1024).toStringAsFixed(1)} MB';
    return '${(b / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
  }

  Future<void> _downloadModel(LocalModelSpec spec) async {
    try {
      await models.download(spec);
      if (!mounted) return;
      if (spec.category == 'det') {
        await store.set('mangaLocalDetId', spec.id);
        await store.set('mangaOcrEngine', 'manga_ocr');
      } else if (spec.category == 'rec') {
        await store.set('mangaOcrEngine', 'manga_ocr');
      } else if (spec.category == 'enh') {
        await store.set('mangaDialogueOnly', true);
      } else if (spec.category == 'llm') {
        await store.set('mangaLocalLlmId', spec.id);
        await TranslationProviderStore.setActive(TranslationProviderStore.localId);
      }
      if (mounted) toast(context, '已下載 ${spec.name}');
    } catch (e) {
      if (mounted && !'$e'.contains('取消')) {
        toast(context, '下載失敗：${friendlyError(e)}');
      }
    }
  }

  Future<void> _importCustomGguf() async {
    try {
      final res = await FilePicker.pickFiles(type: FileType.any);
      final path = res?.files.single.path;
      if (path == null) return;
      if (!path.toLowerCase().endsWith('.gguf')) {
        if (mounted) toast(context, '請選擇 .gguf 模型檔');
        return;
      }
      await models.setCustomGguf(path);
      await TranslationProviderStore.setActive(TranslationProviderStore.localId);
      if (mounted) toast(context, '已匯入本機模型');
    } catch (e) {
      if (mounted) toast(context, '匯入失敗：${friendlyError(e)}');
    }
  }

  void _showSpecInfo(LocalModelSpec spec) {
    showDialog(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(tr(spec.name)),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(tr(spec.sourceNote)),
          const SizedBox(height: 10),
          Text('${tr('授權')}：${spec.license}', style: TextStyle(fontSize: 12.5, color: Theme.of(d).colorScheme.onSurfaceVariant)),
          Text('${tr('預估容量')}：${_fmtBytes(spec.approxBytes)}',
              style: TextStyle(fontSize: 12.5, color: Theme.of(d).colorScheme.onSurfaceVariant)),
        ]),
        actions: [FilledButton(onPressed: () => Navigator.pop(d), child: Text(tr('關閉')))],
      ),
    );
  }

  Widget _modelRow(BuildContext context, LocalModelSpec spec) {
    final cs = Theme.of(context).colorScheme;
    final installed = models.isInstalledSync(spec.id);
    final prog = models.downloadProgress(spec.id);
    final ratio = prog == null || prog.total <= 0 ? null : (prog.received / prog.total).clamp(0.0, 1.0);
    final isActive = (spec.category == 'det' && LocalMangaModels.selectedDetectorId == spec.id) ||
        (spec.category == 'llm' && LocalMangaModels.selectedLlmId == spec.id);

    return ListTile(
      title: Row(children: [
        Expanded(child: Text(tr(spec.name))),
        if (installed && isActive)
          Padding(
            padding: const EdgeInsets.only(left: 6),
            child: Tag(tr('使用中'), color: cs.primaryContainer),
          ),
      ]),
      subtitle: prog != null
          ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const SizedBox(height: 6),
              ThinProgress(ratio ?? 0),
              const SizedBox(height: 4),
              Text('${_fmtBytes(prog.received)} / ${_fmtBytes(prog.total)}',
                  style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
            ])
          : Row(children: [
              Flexible(
                child: Text(
                  installed ? '${tr(spec.subtitle)} · ${tr('已下載')}' : tr(spec.subtitle),
                  style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
                ),
              ),
              const SizedBox(width: 4),
              InkWell(
                onTap: () => _showSpecInfo(spec),
                borderRadius: BorderRadius.circular(12),
                child: Padding(
                  padding: const EdgeInsets.all(2),
                  child: Icon(Icons.info_outline, size: 15, color: cs.onSurfaceVariant),
                ),
              ),
            ]),
      trailing: prog != null
          ? IconButton(
              tooltip: tr('取消'),
              icon: const Icon(Icons.close, size: 20),
              onPressed: () => models.cancelDownload(spec.id),
            )
          : installed
              ? IconButton(
                  tooltip: tr('刪除模型'),
                  icon: const Icon(Icons.delete_outline, size: 20),
                  onPressed: () async {
                    await models.deleteModel(spec);
                    if (context.mounted) toast(context, '已刪除');
                  },
                )
              : IconButton(
                  tooltip: tr('下載'),
                  icon: const Icon(Icons.download_outlined, size: 22),
                  onPressed: () => _downloadModel(spec),
                ),
      onTap: installed
          ? () async {
              if (spec.category == 'det') {
                await store.set('mangaLocalDetId', spec.id);
                await store.set('mangaOcrEngine', 'manga_ocr');
                if (context.mounted) toast(context, '已切換偵測器：${spec.name}');
              } else if (spec.category == 'llm') {
                await store.set('mangaLocalLlmId', spec.id);
                await TranslationProviderStore.setActive(TranslationProviderStore.localId);
                if (context.mounted) toast(context, '已切換離線翻譯模型：${spec.name}');
              }
            }
          : (prog == null ? () => _downloadModel(spec) : null),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: Listenable.merge([store, models]),
      builder: (context, _) {
        final installedList = [for (final m in allLocalModels) if (models.isInstalledSync(m.id)) m];
        final customPath = LocalMangaModels.customGgufPath;
        final catalogItems = switch (_tab) {
          0 => detModels,
          1 => recModels,
          2 => enhModels,
          _ => localLlmModels,
        };

        return Scaffold(
          appBar: AppBar(
            title: Text(tr('模型管理')),
            actions: [
              IconButton(
                tooltip: tr('匯入本機 .gguf 模型'),
                icon: const Icon(Icons.add),
                onPressed: _importCustomGguf,
              ),
              IconButton(
                tooltip: tr('模型來源與授權'),
                icon: const Icon(Icons.help_outline),
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const _ModelLicensesPage()),
                ),
              ),
            ],
          ),
          body: MaxWidth(
            child: ListView(
              padding: EdgeInsets.only(bottom: MediaQuery.of(context).padding.bottom + 32),
              children: [
                // 頂部：「我的模型 / 模型庫」切換 + 已使用容量
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: Row(children: [
                    SegmentedButton<bool>(
                      showSelectedIcon: false,
                      segments: [
                        ButtonSegment(value: false, label: Text(tr('我的模型'))),
                        ButtonSegment(value: true, label: Text(tr('模型庫'))),
                      ],
                      selected: {_showCatalog},
                      onSelectionChanged: (v) => setState(() => _showCatalog = v.first),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        '${tr('已使用')} ${_fmtBytes(models.totalInstalledBytes)}',
                        style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant),
                      ),
                    ),
                  ]),
                ),
                if (!_showCatalog) ...[
                  if (installedList.isEmpty && customPath.isEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 48),
                      child: EmptyHint(
                        icon: Icons.download_for_offline_outlined,
                        title: '尚未下載離線模型',
                        action: FilledButton(
                          onPressed: () => setState(() => _showCatalog = true),
                          child: Text(tr('前往模型庫')),
                        ),
                      ),
                    )
                  else
                    GroupCard(children: [
                      for (final m in installedList) _modelRow(context, m),
                      if (customPath.isNotEmpty)
                        ListTile(
                          title: Text(customPath.split(RegExp(r'[/\\]')).last),
                          subtitle: Text(tr('自訂匯入 GGUF 模型'), style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                          trailing: IconButton(
                            tooltip: tr('刪除模型'),
                            icon: const Icon(Icons.delete_outline, size: 20),
                            onPressed: () => models.removeCustomGguf(),
                          ),
                        ),
                    ]),
                ] else ...[
                  // 模型庫主卡：HF 下載來源下拉 + 4 分類頁籤 + 模型列表
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Card(
                      clipBehavior: Clip.antiAlias,
                      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(tr('Hugging Face 下載來源'), style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                            DropdownButtonHideUnderline(
                              child: DropdownButton<bool>(
                                isExpanded: true,
                                value: LocalMangaModels.useHfMirror,
                                items: const [
                                  DropdownMenuItem(value: false, child: Text('huggingface.co')),
                                  DropdownMenuItem(value: true, child: Text('hf-mirror.com')),
                                ],
                                onChanged: (v) {
                                  if (v != null) store.set('mangaUseHfMirror', v);
                                },
                              ),
                            ),
                          ]),
                        ),
                        const Divider(height: 1),
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: Row(children: [
                            for (final (idx, label) in const [
                              (0, '文字偵測'),
                              (1, '文字辨識'),
                              (2, '選用增強'),
                              (3, '離線翻譯'),
                            ])
                              InkWell(
                                onTap: () => setState(() => _tab = idx),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                                  decoration: BoxDecoration(
                                    border: Border(
                                      bottom: BorderSide(
                                        color: _tab == idx ? cs.primary : Colors.transparent,
                                        width: 2.5,
                                      ),
                                    ),
                                  ),
                                  child: Text(
                                    tr(label),
                                    style: TextStyle(
                                      fontWeight: _tab == idx ? FontWeight.w700 : FontWeight.w500,
                                      color: _tab == idx ? cs.primary : cs.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ),
                          ]),
                        ),
                        const Divider(height: 1),
                        for (var i = 0; i < catalogItems.length; i++) ...[
                          if (i > 0) const Divider(height: 1, indent: 16, endIndent: 16),
                          _modelRow(context, catalogItems[i]),
                        ],
                        if (_tab == 3) ...[
                          const Divider(height: 1, indent: 16, endIndent: 16),
                          ListTile(
                            leading: const Icon(Icons.folder_open_outlined),
                            title: Text(customPath.isEmpty
                                ? tr('匯入本機 .gguf 模型')
                                : customPath.split(RegExp(r'[/\\]')).last),
                            trailing: const Icon(Icons.chevron_right, size: 18),
                            onTap: _importCustomGguf,
                          ),
                        ],
                      ]),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

/// ============================================================
/// 子頁 2-B：模型來源與授權（對應 VeneraX「模型來源與授權」頁）
/// ============================================================
class _ModelLicensesPage extends StatelessWidget {
  const _ModelLicensesPage();

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(tr('模型來源與授權'))),
      body: MaxWidth(
        child: ListView(
          padding: EdgeInsets.fromLTRB(16, 12, 16, MediaQuery.of(context).padding.bottom + 32),
          children: [
            Text(tr('漫畫翻譯模型與授權'), style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 10),
            Text(
              tr('所有離線模型皆由使用者按需下載。文字偵測、文字辨識、筆畫消字與譯文排版均在本機完成；'
                  '若使用 iOS 系統 Vision 離線 OCR 與 Google 翻譯則完全免下載模型。'),
              style: TextStyle(color: cs.onSurfaceVariant, height: 1.55),
            ),
            const SizedBox(height: 18),
            Text(tr('下載檔案與來源'), style: Theme.of(context).textTheme.titleMedium?.copyWith(color: cs.primary)),
            const SizedBox(height: 10),
            for (final m in allLocalModels)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [
                        Expanded(child: Text(tr(m.name), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15))),
                        Tag(m.license),
                      ]),
                      const SizedBox(height: 6),
                      Text(tr(m.sourceNote), style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant, height: 1.45)),
                    ]),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// ============================================================
/// 子頁 3：翻譯服務（多組儲存清單，一鍵切換 Google 翻譯／本機離線模型／多組 OpenAI 相容 AI）
/// ============================================================
class _TranslationServicePage extends StatelessWidget {
  final bool vlmMode;
  const _TranslationServicePage({this.vlmMode = false});

  Future<void> _openEditor(BuildContext context, {TranslationProvider? existing}) async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => _ProviderEditorPage(existing: existing, vlmMode: vlmMode)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: Listenable.merge([AppStore.instance, LocalMangaModels.instance]),
      builder: (context, _) {
        final activeId = TranslationProviderStore.activeId;
        final customs = TranslationProviderStore.customProviders;
        final selLlmId = LocalMangaModels.selectedLlmId;
        final selSpec = localLlmModels.firstWhere((e) => e.id == selLlmId, orElse: () => localLlmModels.first);
        final localSub = selLlmId == 'custom'
            ? (LocalMangaModels.customGgufPath.isEmpty
                ? tr('未匯入模型')
                : LocalMangaModels.customGgufPath.split(RegExp(r'[/\\]')).last)
            : (LocalMangaModels.instance.isInstalledSync(selSpec.id)
                ? tr(selSpec.name)
                : '${tr(selSpec.name)} · ${tr('未下載')}');

        return Scaffold(
          appBar: AppBar(
            title: Text(tr(vlmMode ? 'VLM 模型服務' : '翻譯服務')),
            actions: [
              IconButton(
                tooltip: tr('新增 AI 服務'),
                icon: const Icon(Icons.add),
                onPressed: () => _openEditor(context),
              ),
            ],
          ),
          body: MaxWidth(
            child: ListView(
              padding: EdgeInsets.only(bottom: MediaQuery.of(context).padding.bottom + 32),
              children: [
                if (!vlmMode) ...[
                  const SectionTitle('內建服務'),
                  GroupCard(children: [
                    ListTile(
                      leading: Icon(
                        activeId == TranslationProviderStore.googleId
                            ? Icons.radio_button_checked
                            : Icons.radio_button_unchecked,
                        color: activeId == TranslationProviderStore.googleId ? cs.primary : null,
                      ),
                      title: Text(tr('Google 翻譯')),
                      onTap: () => TranslationProviderStore.setActive(TranslationProviderStore.googleId),
                    ),
                    ListTile(
                      leading: Icon(
                        activeId == TranslationProviderStore.localId
                            ? Icons.radio_button_checked
                            : Icons.radio_button_unchecked,
                        color: activeId == TranslationProviderStore.localId ? cs.primary : null,
                      ),
                      title: Text(tr('本機離線模型')),
                      subtitle: Text(localSub, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                      trailing: IconButton(
                        tooltip: tr('模型管理'),
                        icon: const Icon(Icons.download_for_offline_outlined, size: 20),
                        onPressed: () => Navigator.push(
                          context,
                          MaterialPageRoute(builder: (_) => const _ModelManagerPage()),
                        ),
                      ),
                      onTap: () => TranslationProviderStore.setActive(TranslationProviderStore.localId),
                    ),
                  ]),
                ],
                SectionTitle(
                  'AI 模型服務（OpenAI 相容）',
                  trailing: TextButton.icon(
                    onPressed: () => _openEditor(context),
                    icon: const Icon(Icons.add, size: 18),
                    label: Text(tr('新增')),
                  ),
                ),
                GroupCard(children: [
                  if (customs.isEmpty)
                    ListTile(
                      leading: const Icon(Icons.add_circle_outline),
                      title: Text(tr('新增 AI 服務（DeepSeek／Gemini／OpenAI／Ollama）')),
                      onTap: () => _openEditor(context),
                    )
                  else
                    for (final p in customs)
                      ListTile(
                        leading: Icon(
                          activeId == p.id ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                          color: activeId == p.id ? cs.primary : null,
                        ),
                        title: Text(p.name.isNotEmpty ? p.name : p.model),
                        subtitle: Text(
                          p.model.isNotEmpty ? p.model : p.baseUrl,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                        ),
                        trailing: IconButton(
                          tooltip: tr('編輯'),
                          icon: const Icon(Icons.edit_outlined, size: 19),
                          onPressed: () => _openEditor(context, existing: p),
                        ),
                        onTap: () => TranslationProviderStore.setActive(p.id),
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

/// 子頁 3-B：新增／編輯單一 OpenAI 相容 AI 服務
class _ProviderEditorPage extends StatefulWidget {
  final TranslationProvider? existing;
  final bool vlmMode;
  const _ProviderEditorPage({this.existing, this.vlmMode = false});

  @override
  State<_ProviderEditorPage> createState() => _ProviderEditorPageState();
}

class _ProviderEditorPageState extends State<_ProviderEditorPage> {
  final _nameCtl = TextEditingController();
  final _urlCtl = TextEditingController();
  final _keyCtl = TextEditingController();
  final _modelCtl = TextEditingController();
  String _presetId = 'deepseek';
  bool _hideKey = true;
  bool _testing = false;
  bool _fetchingModels = false;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    if (e != null) {
      _nameCtl.text = e.name;
      _urlCtl.text = e.baseUrl;
      _keyCtl.text = e.apiKey;
      _modelCtl.text = e.model;
      _presetId = llmPresets
          .firstWhere((p) => p.baseUrl.isNotEmpty && e.baseUrl.startsWith(p.baseUrl), orElse: () => llmPresets.last)
          .id;
    } else {
      final p = llmPresets.first;
      _presetId = p.id;
      _nameCtl.text = p.label;
      _urlCtl.text = p.baseUrl;
      _modelCtl.text = widget.vlmMode ? p.vlmModel : p.defaultModel;
    }
  }

  @override
  void dispose() {
    _nameCtl.dispose();
    _urlCtl.dispose();
    _keyCtl.dispose();
    _modelCtl.dispose();
    super.dispose();
  }

  void _applyPreset(LlmPreset p) {
    setState(() {
      _presetId = p.id;
      if (p.id != 'custom') {
        _nameCtl.text = p.label;
        _urlCtl.text = p.baseUrl;
        _modelCtl.text = widget.vlmMode ? p.vlmModel : p.defaultModel;
      }
    });
  }

  Future<void> _pickRemoteModel() async {
    setState(() => _fetchingModels = true);
    try {
      final list = await MangaTextTranslator.fetchModels(baseUrl: _urlCtl.text, apiKey: _keyCtl.text);
      if (!mounted) return;
      if (list.isEmpty) {
        toast(context, '伺服器未回傳模型清單');
        return;
      }
      final picked = await showModalBottomSheet<String>(
        context: context,
        builder: (c) => SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final id in list) ListTile(title: Text(id), onTap: () => Navigator.pop(c, id)),
            ],
          ),
        ),
      );
      if (picked != null && mounted) setState(() => _modelCtl.text = picked);
    } catch (e) {
      if (mounted) toast(context, friendlyError(e));
    } finally {
      if (mounted) setState(() => _fetchingModels = false);
    }
  }

  Future<void> _test() async {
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

  Future<void> _save() async {
    final url = _urlCtl.text.trim();
    final model = _modelCtl.text.trim();
    if (url.isEmpty || model.isEmpty) {
      toast(context, '請填寫 API 網址與模型名稱');
      return;
    }
    final name = _nameCtl.text.trim().isEmpty ? model : _nameCtl.text.trim();
    final id = widget.existing?.id ?? 'ai_${DateTime.now().millisecondsSinceEpoch}';
    await TranslationProviderStore.upsert(
      TranslationProvider(id: id, name: name, kind: 'openai', baseUrl: url, apiKey: _keyCtl.text.trim(), model: model),
      activate: true,
    );
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(tr(widget.existing == null ? '新增 AI 服務' : '編輯 AI 服務')),
        actions: [
          if (widget.existing != null)
            IconButton(
              tooltip: tr('刪除'),
              icon: const Icon(Icons.delete_outline),
              onPressed: () async {
                await TranslationProviderStore.remove(widget.existing!.id);
                if (context.mounted) Navigator.pop(context);
              },
            ),
          TextButton(onPressed: _save, child: Text(tr('儲存'))),
        ],
      ),
      body: MaxWidth(
        child: ListView(
          padding: EdgeInsets.only(bottom: MediaQuery.of(context).padding.bottom + 32),
          children: [
            const SectionTitle('快速範本'),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Wrap(spacing: 8, runSpacing: 6, children: [
                for (final p in llmPresets)
                  ChoiceChip(
                    label: Text(tr(p.label)),
                    selected: _presetId == p.id,
                    onSelected: (_) => _applyPreset(p),
                  ),
              ]),
            ),
            const SectionTitle('連線參數'),
            GroupCard(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                child: Column(children: [
                  TextField(controller: _nameCtl, decoration: InputDecoration(labelText: tr('顯示名稱'), hintText: 'DeepSeek')),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _urlCtl,
                    decoration: InputDecoration(labelText: tr('API 網址（Base URL）'), hintText: 'https://api.deepseek.com/v1'),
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
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _modelCtl,
                    decoration: InputDecoration(
                      labelText: tr('模型名稱'),
                      hintText: 'deepseek-chat / gemini-2.5-flash',
                      suffixIcon: _fetchingModels
                          ? const Padding(
                              padding: EdgeInsets.all(12),
                              child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                            )
                          : IconButton(
                              tooltip: tr('取得模型清單'),
                              icon: const Icon(Icons.list_alt_outlined),
                              onPressed: _pickRemoteModel,
                            ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: _testing ? null : _test,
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
        ),
      ),
    );
  }
}

/// ============================================================
/// 子頁 4：翻譯提示詞與自動名詞表設定
/// ============================================================
class _PromptSettingsPage extends StatefulWidget {
  const _PromptSettingsPage();

  @override
  State<_PromptSettingsPage> createState() => _PromptSettingsPageState();
}

class _PromptSettingsPageState extends State<_PromptSettingsPage> {
  late final TextEditingController _ctl;

  @override
  void initState() {
    super.initState();
    final saved = MangaTranslateConfig.customSystemPrompt;
    _ctl = TextEditingController(text: saved.isEmpty ? defaultMangaTranslatePrompt(r'$target') : saved);
  }

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final v = _ctl.text.trim();
    final def = defaultMangaTranslatePrompt(r'$target').trim();
    await AppStore.instance.set('mangaSystemPrompt', (v.isEmpty || v == def) ? '' : v);
    if (mounted) toast(context, '已儲存提示詞');
  }

  Future<void> _reset() async {
    final def = defaultMangaTranslatePrompt(r'$target');
    _ctl.text = def;
    await AppStore.instance.set('mangaSystemPrompt', '');
    if (mounted) toast(context, '已還原預設提示詞');
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: AppStore.instance,
      builder: (context, _) => Scaffold(
        appBar: AppBar(
          title: Text(tr('翻譯提示詞')),
          actions: [
            TextButton(onPressed: _reset, child: Text(tr('還原預設'))),
            TextButton(onPressed: _save, child: Text(tr('儲存'))),
          ],
        ),
        body: MaxWidth(
          child: ListView(
            padding: EdgeInsets.only(bottom: MediaQuery.of(context).padding.bottom + 32),
            children: [
              const SectionTitle('跨頁一致'),
              GroupCard(children: [
                SwitchListTile(
                  secondary: const Icon(Icons.auto_awesome_outlined),
                  title: Text(tr('自動收錄新專有名詞')),
                  value: MangaTranslateConfig.autoGlossary,
                  onChanged: (v) => AppStore.instance.set('mangaAutoGlossary', v),
                ),
              ]),
              const SectionTitle('系統提示詞（支援 \$target）'),
              GroupCard(children: [
                Padding(
                  padding: const EdgeInsets.all(14),
                  child: TextField(
                    controller: _ctl,
                    maxLines: 14,
                    minLines: 8,
                    style: const TextStyle(fontSize: 13.5, height: 1.5),
                    decoration: const InputDecoration(border: InputBorder.none),
                  ),
                ),
              ]),
            ],
          ),
        ),
      ),
    );
  }
}

/// ============================================================
/// 子頁 5：單本漫畫專有名詞表
/// ============================================================
class _GlossaryPage extends StatefulWidget {
  final String bookUrl;
  const _GlossaryPage({required this.bookUrl});

  @override
  State<_GlossaryPage> createState() => _GlossaryPageState();
}

class _GlossaryPageState extends State<_GlossaryPage> {
  Future<void> _add() async {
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
      final cur = Map<String, String>.from(MangaTranslationService.instance.glossaryOf(widget.bookUrl));
      cur[k] = v;
      await MangaTranslationService.instance.saveGlossary(widget.bookUrl, cur);
      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final glossary = MangaTranslationService.instance.glossaryOf(widget.bookUrl);
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('本書名詞表')),
        actions: [
          IconButton(tooltip: tr('新增'), icon: const Icon(Icons.add), onPressed: _add),
        ],
      ),
      body: MaxWidth(
        child: glossary.isEmpty
            ? EmptyHint(
                icon: Icons.menu_book_outlined,
                title: '尚無名詞對照',
                action: FilledButton.icon(onPressed: _add, icon: const Icon(Icons.add), label: Text(tr('新增名詞對照'))),
              )
            : ListView(
                padding: EdgeInsets.only(top: 12, bottom: MediaQuery.of(context).padding.bottom + 32),
                children: [
                  GroupCard(children: [
                    for (final e in glossary.entries)
                      ListTile(
                        title: Text('${e.key}  →  ${e.value}'),
                        trailing: IconButton(
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: () async {
                            final next = Map<String, String>.from(glossary)..remove(e.key);
                            await MangaTranslationService.instance.saveGlossary(widget.bookUrl, next);
                            if (mounted) setState(() {});
                          },
                        ),
                      ),
                  ]),
                ],
              ),
      ),
    );
  }
}
