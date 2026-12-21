// 更多朗讀聲音：系統聲音與個人聲音、朗讀引擎（Legado httpTTS）、雲端語音（OpenAI 相容／小米 MiMo）、讀音替換。

import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../engine/analyze_url.dart';
import '../store.dart';
import '../tts/cloud_tts.dart';
import '../tts/http_tts.dart';
import '../tts/pronunciation.dart';
import '../tts/read_aloud.dart';
import '../tts/reader_speaker.dart';
import '../tts/system_voices.dart';
import '../tts/tts_delivery.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'login_page.dart';

const _sample = '天色漸暗，街燈一盞一盞亮起來。他翻開書，紙頁發出細微的聲響。';

/// 試聽任一聲音 ID
Future<void> previewVoice(BuildContext context, String id) async {
  if (ReadAloud.instance.active && !ReadAloud.instance.paused) {
    toast(context, '朗讀中，先暫停再試聽');
    return;
  }
  final sp = ReaderSpeaker.createFor(id);
  final done = Completer<void>();
  sp.onDone = () {
    if (!done.isCompleted) done.complete();
  };
  sp.onError = (e) {
    if (!done.isCompleted) done.completeError(e);
  };
  try {
    await sp.setRate(AppStore.instance.getD('ttsRate'));
    await sp.speak(_sample);
    await done.future.timeout(const Duration(seconds: 60));
  } catch (e) {
    if (context.mounted) toast(context, '試聽失敗：${friendlyError(e)}');
  } finally {
    sp.dispose();
  }
}

Future<void> _useVoice(String id) async {
  await AppStore.instance.set('ttsVoice', id);
  await ReadAloud.instance.refreshEngine();
}

// ───────────────────────── 系統聲音與個人聲音 ─────────────────────────

class SystemVoicesPage extends StatefulWidget {
  const SystemVoicesPage({super.key});
  @override
  State<SystemVoicesPage> createState() => _SystemVoicesPageState();
}

class _SystemVoicesPageState extends State<SystemVoicesPage> {
  String _status = '';
  List<SystemVoice>? _voices;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final st = await SystemVoices.status();
    final vs = await SystemVoices.list();
    if (mounted) {
      setState(() {
        _status = st;
        _voices = vs;
      });
    }
  }

  Future<void> _requestPersonal() async {
    final st = await SystemVoices.request();
    await _refresh();
    if (!mounted) return;
    if (st == 'denied') toast(context, '沒有授權，可到「設定 › 閱多」打開個人聲音');
    if (st == 'authorized' && !(_voices ?? []).any((v) => v.personal)) {
      toast(context, '還沒有個人聲音，先到「設定 › 輔助使用 › 個人聲音」錄製');
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final store = AppStore.instance;
    final current = store.getS('ttsVoice');
    final voices = _voices;
    return Scaffold(
      appBar: AppBar(title: const Text('系統聲音')),
      body: ListenableBuilder(
        listenable: store,
        builder: (_, __) => ListView(padding: const EdgeInsets.only(bottom: 40), children: [
          const SectionTitle('個人聲音'),
          GroupCard(children: [
            ListTile(
              leading: const Icon(Icons.record_voice_over_outlined),
              title: const Text('用自己的聲音朗讀'),
              subtitle: Text(switch (_status) {
                'authorized' => '已授權',
                'denied' => '未授權，可到「設定 › 閱多」打開',
                'notDetermined' => '先在「設定 › 輔助使用 › 個人聲音」錄製，再按授權',
                '' => '檢查中…',
                _ => '需要 iOS 17 以上',
              }),
              trailing: _status == 'notDetermined'
                  ? FilledButton.tonal(onPressed: _requestPersonal, child: const Text('授權'))
                  : null,
            ),
          ]),
          const SectionTitle('聲音'),
          if (voices == null)
            const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
          else
            GroupCard(children: [
              RadioListTile<String>(
                value: '',
                groupValue: current,
                onChanged: (_) => _useVoice(''),
                title: const Text('預設中文聲音'),
              ),
              for (final v in voices)
                RadioListTile<String>(
                  value: 'sys:${v.identifier}',
                  groupValue: current,
                  onChanged: (_) async {
                    await store.set('ttsSysVoiceName_${v.identifier}', v.personal ? '個人聲音・${v.name}' : v.name);
                    await _useVoice('sys:${v.identifier}');
                  },
                  title: Text(v.personal ? '個人聲音・${v.name}' : v.name),
                  subtitle: Text([v.language, if (v.qualityLabel.isNotEmpty) v.qualityLabel].join('・')),
                  secondary: IconButton(
                    icon: const Icon(Icons.play_arrow),
                    onPressed: () async {
                      await store.set('ttsSysVoiceName_${v.identifier}', v.name);
                      if (context.mounted) await previewVoice(context, 'sys:${v.identifier}');
                    },
                  ),
                ),
              if (voices.isEmpty)
                ListTile(title: Text('讀不到系統聲音清單', style: TextStyle(color: cs.onSurfaceVariant))),
            ]),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
            child: Text('更多聲音可到「設定 › 輔助使用 › 朗讀內容 › 聲音」下載。',
                style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
          ),
        ]),
      ),
    );
  }
}

// ───────────────────────── 朗讀引擎（Legado httpTTS） ─────────────────────────

class HttpTtsPage extends StatefulWidget {
  const HttpTtsPage({super.key});
  @override
  State<HttpTtsPage> createState() => _HttpTtsPageState();
}

class _HttpTtsPageState extends State<HttpTtsPage> {
  final store = HttpTtsStore.instance;

  Future<void> _importText(String text) async {
    final list = HttpTtsStore.parse(text);
    if (!mounted) return;
    if (list.isEmpty) {
      toast(context, '沒有認出朗讀引擎（需要 Legado 的 httpTTS JSON）');
      return;
    }
    store.import(list);
    toast(context, '已匯入 ${list.length} 個朗讀引擎');
  }

  Future<void> _import(String how) async {
    try {
      switch (how) {
        case 'clip':
          final t = (await Clipboard.getData('text/plain'))?.text ?? '';
          await _importText(t);
        case 'file':
          final r = await FilePicker.pickFiles(type: FileType.any);
          final p = r?.files.firstOrNull?.path;
          if (p != null) await _importText(await File(p).readAsString());
        case 'url':
          final c = TextEditingController();
          final url = await showDialog<String>(
            context: context,
            builder: (d) => AlertDialog(
              title: const Text('從網址匯入'),
              content: TextField(controller: c, autofocus: true, decoration: const InputDecoration(hintText: 'https://…')),
              actions: [
                TextButton(onPressed: () => Navigator.pop(d), child: const Text('取消')),
                FilledButton(onPressed: () => Navigator.pop(d, c.text.trim()), child: const Text('匯入')),
              ],
            ),
          );
          if (url == null || url.isEmpty) return;
          final res = await AnalyzeUrl(url).getStrResponse(timeout: const Duration(seconds: 20));
          await _importText(res.body);
      }
    } catch (e) {
      if (mounted) toast(context, '匯入失敗：${friendlyError(e)}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = AppStore.instance;
    return Scaffold(
      appBar: AppBar(
        title: const Text('朗讀引擎'),
        actions: [
          PopupMenuButton<String>(
            icon: const Icon(Icons.add),
            tooltip: '匯入',
            onSelected: _import,
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'clip', child: Text('從剪貼簿匯入')),
              PopupMenuItem(value: 'url', child: Text('從網址匯入')),
              PopupMenuItem(value: 'file', child: Text('從檔案匯入')),
            ],
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: Listenable.merge([store, app]),
        builder: (_, __) {
          final list = store.sources;
          final current = app.getS('ttsVoice');
          if (list.isEmpty) {
            return const EmptyHint(
              icon: Icons.settings_voice_outlined,
              title: '還沒有朗讀引擎',
              message: '右上角匯入 Legado 格式的朗讀引擎（httpTTS JSON）',
            );
          }
          return ListView(children: [
            for (final s in list)
              RadioListTile<String>(
                value: 'http:${s.id}',
                groupValue: current,
                onChanged: (_) => _useVoice('http:${s.id}'),
                title: Text(s.name),
                subtitle: Text(s.url.length > 60 ? '${s.url.substring(0, 60)}…' : s.url,
                    maxLines: 1, overflow: TextOverflow.ellipsis),
                secondary: PopupMenuButton<String>(
                  onSelected: (v) async {
                    if (v == 'play') await previewVoice(context, 'http:${s.id}');
                    if (v == 'login') await openLogin(context, s.asSource);
                    if (v == 'del') {
                      store.remove(s.id);
                      if (current == 'http:${s.id}') await _useVoice('');
                    }
                  },
                  itemBuilder: (_) => [
                    const PopupMenuItem(value: 'play', child: Text('試聽')),
                    if (s.hasLogin) const PopupMenuItem(value: 'login', child: Text('登入／參數設定')),
                    const PopupMenuItem(value: 'del', child: Text('刪除')),
                  ],
                ),
              ),
          ]);
        },
      ),
    );
  }
}

// ───────────────────────── 雲端語音 ─────────────────────────

class CloudTtsPage extends StatefulWidget {
  final CloudTtsService service;
  const CloudTtsPage({super.key, required this.service});
  @override
  State<CloudTtsPage> createState() => _CloudTtsPageState();
}

class _CloudTtsPageState extends State<CloudTtsPage> {
  final store = AppStore.instance;
  bool get _mimo => widget.service == CloudTtsService.mimo;
  String get _prefix => _mimo ? 'mimo:' : 'openai:';

  Future<void> _edit(String key, String title, {String hint = '', bool secret = false, bool multi = false}) async {
    final c = TextEditingController(text: store.getS(key));
    final v = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: c,
          autofocus: true,
          obscureText: secret,
          maxLines: multi ? 4 : 1,
          decoration: InputDecoration(hintText: hint),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(d, c.text.trim()), child: const Text('儲存')),
        ],
      ),
    );
    if (v != null) await store.set(key, v);
  }

  Future<void> _editClonedVoice([ClonedVoiceProfile? existing]) async {
    final idCtrl = TextEditingController(text: existing?.id ?? '');
    final labelCtrl = TextEditingController(text: existing?.label ?? '');
    final refTextCtrl = TextEditingController(text: existing?.refText ?? '');
    var gender = existing?.gender ?? TtsVoiceGender.unknown;
    var age = existing?.age ?? TtsVoiceAge.unknown;
    var refPath = existing?.refAudioPath ?? '';

    final saved = await showDialog<bool>(
      context: context,
      builder: (d) => StatefulBuilder(
        builder: (d, setD) => AlertDialog(
          title: Text(existing == null ? '新增克隆聲音' : '編輯克隆聲音'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              TextField(
                controller: idCtrl,
                decoration: const InputDecoration(labelText: '聲音名稱 / Voice ID', hintText: '例如：my_clone_1 或伺服器角色名'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: labelCtrl,
                decoration: const InputDecoration(labelText: '顯示別名（可選）', hintText: '例如：低沉男主'),
              ),
              const SizedBox(height: 12),
              Row(children: [
                const Text('性別', style: TextStyle(fontSize: 13)),
                const SizedBox(width: 8),
                Expanded(
                  child: SegmentedButton<TtsVoiceGender>(
                    showSelectedIcon: false,
                    style: const ButtonStyle(visualDensity: VisualDensity.compact),
                    segments: const [
                      ButtonSegment(value: TtsVoiceGender.unknown, label: Text('不限')),
                      ButtonSegment(value: TtsVoiceGender.female, label: Text('女')),
                      ButtonSegment(value: TtsVoiceGender.male, label: Text('男')),
                    ],
                    selected: {gender},
                    onSelectionChanged: (v) => setD(() => gender = v.first),
                  ),
                ),
              ]),
              const SizedBox(height: 8),
              Wrap(spacing: 6, runSpacing: 4, children: [
                for (final a in TtsVoiceAge.values)
                  ChoiceChip(
                    label: Text(a == TtsVoiceAge.unknown ? '年齡不限' : a.label),
                    selected: age == a,
                    onSelected: (_) => setD(() => age = a),
                  ),
              ]),
              const SizedBox(height: 10),
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                leading: const Icon(Icons.graphic_eq_outlined, size: 20),
                title: Text(refPath.isEmpty ? '附帶參考音檔（可選，零樣本克隆用）' : refPath.split('/').last),
                subtitle: const Text('3–15 秒清晰人聲 wav / mp3 / m4a'),
                trailing: refPath.isEmpty
                    ? TextButton(
                        onPressed: () async {
                          final r = await FilePicker.pickFiles(type: FileType.any, withData: true);
                          final f = r?.files.firstOrNull;
                          if (f == null) return;
                          final bytes = f.bytes ?? (f.path != null ? await File(f.path!).readAsBytes() : null);
                          if (bytes == null || bytes.isEmpty) return;
                          final dir = Directory('${(await getApplicationSupportDirectory()).path}/cloned_refs');
                          await dir.create(recursive: true);
                          final safeName = f.name.replaceAll(RegExp(r'[^\w.\-\u4e00-\u9fff]'), '_');
                          final dest = File('${dir.path}/${DateTime.now().millisecondsSinceEpoch}_$safeName');
                          await dest.writeAsBytes(bytes);
                          setD(() => refPath = dest.path);
                        },
                        child: const Text('選檔'),
                      )
                    : IconButton(icon: const Icon(Icons.close, size: 18), onPressed: () => setD(() => refPath = '')),
              ),
              if (refPath.isNotEmpty)
                TextField(
                  controller: refTextCtrl,
                  maxLines: 2,
                  decoration: const InputDecoration(labelText: '參考音檔說的文字（可選）'),
                ),
            ]),
          ),
          actions: [
            if (existing != null)
              TextButton(
                onPressed: () async {
                  final list = CloudTts.clonedVoices.where((p) => p.id != existing.id).toList();
                  await CloudTts.saveClonedVoices(list);
                  if (d.mounted) Navigator.pop(d, false);
                },
                child: const Text('刪除'),
              ),
            TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('取消')),
            FilledButton(
              onPressed: () {
                if (idCtrl.text.trim().isEmpty) return;
                Navigator.pop(d, true);
              },
              child: const Text('儲存'),
            ),
          ],
        ),
      ),
    );
    if (saved == true) {
      final profile = ClonedVoiceProfile(
        id: idCtrl.text.trim(),
        label: labelCtrl.text.trim(),
        gender: gender,
        age: age,
        refAudioPath: refPath,
        refText: refTextCtrl.text.trim(),
      );
      final list = [...CloudTts.clonedVoices];
      final i = list.indexWhere((p) => p.id == (existing?.id ?? profile.id));
      if (i >= 0) {
        list[i] = profile;
      } else {
        list.add(profile);
      }
      await CloudTts.saveClonedVoices(list);
    }
    idCtrl.dispose();
    labelCtrl.dispose();
    refTextCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(_mimo ? '小米 MiMo 語音' : 'OpenAI 相容／聲音克隆')),
      body: ListenableBuilder(
        listenable: store,
        builder: (_, __) {
          final current = store.getS('ttsVoice');
          final ok = CloudTts.configured(widget.service);
          final cloned = _mimo ? const <ClonedVoiceProfile>[] : CloudTts.clonedVoices;
          final builtin = [
            for (final v in _mimo ? CloudTts.mimoVoices : CloudTts.openaiVoices) (v.id, v.name),
          ];
          return ListView(padding: const EdgeInsets.only(bottom: 40), children: [
            if (!_mimo) ...[
              const SectionTitle('快速範本'),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Wrap(spacing: 8, runSpacing: 6, children: [
                  for (final p in CloudTts.presets)
                    ActionChip(
                      label: Text(p.label),
                      onPressed: () async {
                        await store.set('openaiTtsBase', p.baseUrl);
                        await store.set('openaiTtsModel', p.model);
                        if (context.mounted) toast(context, '已套用「${p.label}」範本');
                      },
                    ),
                ]),
              ),
            ],
            const SectionTitle('連線'),
            GroupCard(children: [
              ListTile(
                title: const Text('端點'),
                subtitle: Text(CloudTts.base(widget.service)),
                onTap: () => _edit(_mimo ? 'mimoTtsBase' : 'openaiTtsBase', '端點',
                    hint: _mimo ? CloudTts.defaultMiMoBase : CloudTts.defaultOpenAIBase),
              ),
              ListTile(
                title: const Text('金鑰'),
                subtitle: Text(CloudTts.key(widget.service).isEmpty ? (_mimo ? '未設定' : '未設定（自架伺服器可不填）') : '已設定'),
                onTap: () => _edit(_mimo ? 'mimoTtsKey' : 'openaiTtsKey', '金鑰', secret: true),
              ),
              if (!_mimo)
                ListTile(
                  title: const Text('模型'),
                  subtitle: Text(CloudTts.openaiModel),
                  onTap: () => _edit('openaiTtsModel', '模型', hint: CloudTts.defaultOpenAIModel),
                ),
            ]),
            if (!_mimo) ...[
              SectionTitle(
                '自訂／克隆聲音',
                trailing: TextButton.icon(
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('新增'),
                  onPressed: () => _editClonedVoice(),
                ),
              ),
              GroupCard(children: [
                if (cloned.isEmpty)
                  ListTile(
                    title: const Text('尚未新增克隆聲音'),
                    subtitle: Text('可填入 CosyVoice / GPT-SoVITS / IndexTTS 音色名，或附帶 3–15 秒參考音檔',
                        style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12.5)),
                    onTap: () => _editClonedVoice(),
                  ),
                for (final p in cloned)
                  RadioListTile<String>(
                    value: '$_prefix${p.id}',
                    groupValue: current,
                    onChanged: ok ? (_) => _useVoice('$_prefix${p.id}') : null,
                    title: Text(p.displayName),
                    subtitle: Text([
                      if (p.label.isNotEmpty) p.id,
                      if (p.gender != TtsVoiceGender.unknown) p.gender.label,
                      if (p.age != TtsVoiceAge.unknown) p.age.label,
                      if (p.refAudioPath.isNotEmpty) '含參考音檔',
                    ].join(' · ')),
                    secondary: Row(mainAxisSize: MainAxisSize.min, children: [
                      IconButton(
                        icon: const Icon(Icons.edit_outlined, size: 20),
                        onPressed: () => _editClonedVoice(p),
                      ),
                      IconButton(
                        icon: const Icon(Icons.play_arrow),
                        onPressed: ok ? () => previewVoice(context, '$_prefix${p.id}') : null,
                      ),
                    ]),
                  ),
              ]),
            ],
            const SectionTitle('內建聲音'),
            GroupCard(children: [
              for (final (id, name) in builtin)
                RadioListTile<String>(
                  value: '$_prefix$id',
                  groupValue: current,
                  onChanged: ok ? (_) => _useVoice('$_prefix$id') : null,
                  title: Text(name),
                  secondary: IconButton(
                    icon: const Icon(Icons.play_arrow),
                    onPressed: ok ? () => previewVoice(context, '$_prefix$id') : null,
                  ),
                ),
            ]),
          ]);
        },
      ),
    );
  }
}

// ───────────────────────── 讀音替換 ─────────────────────────

class PronunciationPage extends StatefulWidget {
  const PronunciationPage({super.key});
  @override
  State<PronunciationPage> createState() => _PronunciationPageState();
}

class _PronunciationPageState extends State<PronunciationPage> {
  Future<void> _edit(int? index) async {
    final list = [...Pronunciation.rules];
    final from = TextEditingController(text: index == null ? '' : list[index].$1);
    final to = TextEditingController(text: index == null ? '' : list[index].$2);
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(index == null ? '新增讀音' : '編輯讀音'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: from, autofocus: true, decoration: const InputDecoration(labelText: '原文', hintText: '例如：長老')),
          TextField(controller: to, decoration: const InputDecoration(labelText: '唸成', hintText: '例如：掌老')),
        ]),
        actions: [
          if (index != null)
            TextButton(
              onPressed: () {
                list.removeAt(index);
                Navigator.pop(d, true);
              },
              child: const Text('刪除'),
            ),
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('取消')),
          FilledButton(
            onPressed: () {
              if (from.text.isEmpty) return;
              final r = (from.text, to.text);
              if (index == null) {
                list.add(r);
              } else {
                list[index] = r;
              }
              Navigator.pop(d, true);
            },
            child: const Text('儲存'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await Pronunciation.save(list);
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final list = Pronunciation.rules;
    return Scaffold(
      appBar: AppBar(
        title: const Text('讀音替換'),
        actions: [IconButton(tooltip: '新增', icon: const Icon(Icons.add), onPressed: () => _edit(null))],
      ),
      body: list.isEmpty
          ? const EmptyHint(
              icon: Icons.spellcheck,
              title: '還沒有讀音替換',
              message: '把唸錯的詞換成正確讀音，只影響朗讀，不改正文',
            )
          : ListView(children: [
              for (var i = 0; i < list.length; i++)
                ListTile(
                  title: Text(list[i].$1),
                  subtitle: Text('唸成：${list[i].$2.isEmpty ? '（不唸）' : list[i].$2}'),
                  onTap: () => _edit(i),
                ),
            ]),
    );
  }
}
