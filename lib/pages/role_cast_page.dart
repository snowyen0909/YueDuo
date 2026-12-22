// 多角色朗讀與 AI 配音導演（移植自 Yuedu-reader TTSRoleCastView 流程）：
// 支援 AI 辨識角色／性別／年齡／情緒表演指示、全引擎智慧自動配音、手動選聲與試聽、一鍵重設本書角色。

import 'package:flutter/material.dart';

import '../store.dart';
import '../tts/ai_dialogue_cast.dart';
import '../tts/azure_tts.dart';
import '../tts/cloud_tts.dart';
import '../tts/edge_tts.dart';
import '../tts/http_tts.dart';
import '../tts/offline_voices.dart';
import '../tts/read_aloud.dart';
import '../tts/role_voices.dart';
import '../tts/tts_delivery.dart';
import '../tts/voice_clone.dart';
import '../tts/voice_labels.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'tts_sources_page.dart' show previewVoice;

/// 聲音 ID 的顯示名稱；null／空字串＝旁白
String roleVoiceLabel(String? id) {
  if (id == null || id.isEmpty) return '旁白';
  if (id.startsWith('edge:')) {
    final s = id.substring(5);
    for (final v in EdgeTts.builtinVoices) {
      if (v.shortName == s) return '${v.localName}（${v.gender == 'Female' ? '女' : '男'}）';
    }
  }
  return voiceDisplayName(id);
}

/// 可選的聲音：旁白、目前個人/系統聲音、Edge、Azure（含角色扮演）、OpenAI＋自訂克隆聲音、MiMo、httpTTS、離線多說話人
List<String> roleVoiceOptions() {
  final out = <String>[''];
  LocalVoiceCloneManager.instance.load();
  for (final c in LocalVoiceCloneManager.instance.clones) {
    out.add(c.voiceId);
  }
  final currentNarrator = AppStore.instance.getS('ttsVoice');
  if (currentNarrator.startsWith('sys:')) out.add(currentNarrator);
  for (final v in EdgeTts.builtinVoices) {
    out.add('edge:${v.shortName}');
  }
  if (AzureTts.configured) {
    final azureList = AzureTts.cachedVoices.isNotEmpty ? AzureTts.cachedVoices : builtinAzureVoices;
    for (final v in azureList) {
      out.add('azure:${v.shortName}');
      for (final r in v.roles) {
        out.add('azure:${v.shortName}|$r');
      }
    }
  }
  if (CloudTts.configured(CloudTtsService.openai)) {
    for (final p in CloudTts.clonedVoices) {
      out.add('openai:${p.id}');
    }
    for (final v in CloudTts.openaiVoices) {
      out.add('openai:${v.id}');
    }
  }
  if (CloudTts.configured(CloudTtsService.mimo)) {
    for (final v in CloudTts.mimoVoices) {
      out.add('mimo:${v.id}');
    }
  }
  for (final s in HttpTtsStore.instance.sources) {
    out.add('http:${s.id}');
  }
  for (final v in OfflineVoiceManager.instance.voices) {
    if (v.numSpeakers > 1) {
      for (var i = 0; i < v.numSpeakers.clamp(1, 16); i++) {
        out.add('${v.id}#$i');
      }
    } else {
      out.add(v.id);
    }
  }
  return out.toSet().toList();
}

Future<String?> pickRoleVoice(BuildContext context, String title, String? current) {
  final options = roleVoiceOptions();
  return showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (c) => SafeArea(
      child: SizedBox(
        height: MediaQuery.of(c).size.height * 0.65,
        child: Column(children: [
          Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          Expanded(
            child: ListView(children: [
              for (final id in options)
                ListTile(
                  title: Text(roleVoiceLabel(id)),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    if (id.isNotEmpty)
                      IconButton(
                        tooltip: '試聽',
                        icon: const Icon(Icons.play_arrow, size: 20),
                        onPressed: () => previewVoice(c, id),
                      ),
                    if ((current ?? '') == id) const Icon(Icons.check),
                  ]),
                  onTap: () => Navigator.pop(c, id),
                ),
            ]),
          ),
        ]),
      ),
    ),
  );
}

class RoleCastPage extends StatefulWidget {
  const RoleCastPage({super.key});

  @override
  State<RoleCastPage> createState() => _RoleCastPageState();
}

class _RoleCastPageState extends State<RoleCastPage> {
  final aloud = ReadAloud.instance;
  final ai = AiDialogueCastService.instance;
  final store = AppStore.instance;
  bool _dirty = false;

  @override
  void dispose() {
    if (_dirty) aloud.refreshEngine().ignore();
    super.dispose();
  }

  Future<void> _analyzeNow() async {
    final book = aloud.book;
    if (book == null) return;
    if (!AiDialogueCastService.isConfigured) {
      await _configureAiSheet();
      if (!AiDialogueCastService.isConfigured) return;
    }
    try {
      final res = await ai.analyzeChapter(
        bookUrl: book.bookUrl,
        chapterIndex: aloud.ci,
        content: aloud.content,
        force: true,
      );
      _dirty = true;
      if (mounted) {
        toast(context, '分析完成：${res.speakers.length} 位角色、${res.lines.length} 句對白');
        setState(() {});
      }
    } catch (e) {
      if (mounted) toast(context, friendlyError(e));
    }
  }

  Future<void> _configureAiSheet() async {
    final shared = AiDialogueCastService.availableSharedProviders;
    final pickedId = store.getS('ttsAiProviderId');
    final baseCtrl = TextEditingController(text: store.getS('ttsAiBaseUrl'));
    final keyCtrl = TextEditingController(text: store.getS('ttsAiApiKey'));
    final modelCtrl = TextEditingController(text: store.getS('ttsAiModel'));

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => StatefulBuilder(
        builder: (c, setS) {
          var sel = store.getS('ttsAiProviderId');
          return Padding(
            padding: EdgeInsets.fromLTRB(20, 4, 20, MediaQuery.of(c).viewInsets.bottom + 20),
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                const Text('AI 配音導演服務', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                const SizedBox(height: 8),
                if (shared.isNotEmpty) ...[
                  const Text('共用已設定的 AI 服務', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 6),
                  Wrap(spacing: 8, runSpacing: 6, children: [
                    for (final p in shared)
                      ChoiceChip(
                        label: Text(p.name.isEmpty ? p.model : p.name),
                        selected: sel == p.id || (sel.isEmpty && p == shared.first && store.getS('ttsAiBaseUrl').isEmpty),
                        onSelected: (_) async {
                          await store.set('ttsAiProviderId', p.id);
                          setS(() => sel = p.id);
                        },
                      ),
                    ChoiceChip(
                      label: const Text('自訂獨立端點'),
                      selected: sel == '_custom',
                      onSelected: (_) async {
                        await store.set('ttsAiProviderId', '_custom');
                        setS(() => sel = '_custom');
                      },
                    ),
                  ]),
                  const SizedBox(height: 12),
                ],
                if (shared.isEmpty || sel == '_custom' || (pickedId == '_custom' && sel.isEmpty)) ...[
                  TextField(
                    controller: baseCtrl,
                    decoration: const InputDecoration(labelText: 'Base URL', hintText: 'https://api.deepseek.com/v1'),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: keyCtrl,
                    obscureText: true,
                    decoration: const InputDecoration(labelText: 'API Key（本機 Ollama 可留空）'),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: modelCtrl,
                    decoration: const InputDecoration(labelText: '模型名稱', hintText: 'deepseek-chat / gpt-4o-mini / gemini-2.5-flash'),
                  ),
                  const SizedBox(height: 14),
                  FilledButton(
                    onPressed: () async {
                      await store.set('ttsAiProviderId', '_custom');
                      await store.set('ttsAiBaseUrl', baseCtrl.text.trim());
                      await store.set('ttsAiApiKey', keyCtrl.text.trim());
                      await store.set('ttsAiModel', modelCtrl.text.trim());
                      if (c.mounted) Navigator.pop(c);
                    },
                    child: const Text('儲存'),
                  ),
                ],
              ]),
            ),
          );
        },
      ),
    );
    baseCtrl.dispose();
    keyCtrl.dispose();
    modelCtrl.dispose();
    if (mounted) setState(() {});
  }

  Future<void> _resetBook() async {
    final book = aloud.book;
    if (book == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('重設這本書的角色設定？'),
        content: const Text('會清除本書所有角色配音表與 AI 角色名冊，不影響書籍本身與其他聽書設定。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('重設')),
        ],
      ),
    );
    if (ok != true) return;
    RoleCast.save(book.bookUrl, {});
    ai.clearBook(book.bookUrl);
    _dirty = true;
    if (mounted) {
      toast(context, '已重設本書角色設定');
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final book = aloud.book;
    final cs = Theme.of(context).colorScheme;
    if (book == null) return const Scaffold();

    return Scaffold(
      appBar: AppBar(
        title: const Text('多角色朗讀'),
        actions: [
          TextButton(
            onPressed: () {
              final n = RoleCast.autoAssign(book.bookUrl, aloud.content).length;
              if (n > 0) _dirty = true;
              toast(context, n == 0 ? '沒有可自動配音的新角色' : '已為 $n 個角色配音');
              setState(() {});
            },
            child: const Text('自動配音'),
          ),
          IconButton(
            tooltip: '重設本書角色',
            icon: const Icon(Icons.restart_alt),
            onPressed: _resetBook,
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: Listenable.merge([store, ai]),
        builder: (_, __) {
          final cast = RoleCast.load(book.bookUrl);
          final roster = ai.rosterOf(book.bookUrl);
          final rosterMap = {for (final c in roster) c.name: c};
          final aiChapter = ai.cachedChapter(book.bookUrl, aloud.content);
          final analyzing = ai.isAnalyzing(book.bookUrl, aloud.content);
          final aiCfg = AiDialogueCastService.resolvedConfig();

          // 彙整本章角色（AI 分析優先，否則啟發式）
          final chapterCounts = <String, int>{};
          if (aiChapter != null) {
            for (final l in aiChapter.lines) {
              if (l.speaker != null) chapterCounts[l.speaker!] = (chapterCounts[l.speaker!] ?? 0) + 1;
            }
          } else {
            for (final (n, c) in DialogueScript.characters(aloud.content)) {
              chapterCounts[n] = c;
            }
          }
          final chapterChars = chapterCounts.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
          final hereNames = chapterCounts.keys.toSet();
          final others = <String>{...cast.keys, ...roster.where((r) => r.firstChapter <= aloud.ci).map((r) => r.name)}
            ..removeAll(hereNames);

          Widget roleTile(String name, String countText) {
            final meta = rosterMap[name];
            final tags = <String>[
              if (meta != null && meta.gender != TtsVoiceGender.unknown) meta.gender.label,
              if (meta != null && meta.age != TtsVoiceAge.unknown) meta.age.label,
              if (meta?.voiceNote != null && meta!.voiceNote!.isNotEmpty) meta.voiceNote!,
            ];
            final sub = [countText, if (tags.isNotEmpty) tags.join('・')].join(' · ');
            return ListTile(
              title: Text(name),
              subtitle: Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis),
              trailing: Text(roleVoiceLabel(cast[name]), style: TextStyle(color: cs.primary)),
              onTap: () async {
                final v = await pickRoleVoice(context, name, cast[name]);
                if (v == null) return;
                RoleCast.set(book.bookUrl, name, v);
                _dirty = true;
                setState(() {});
              },
              onLongPress: cast.containsKey(name)
                  ? () {
                      RoleCast.set(book.bookUrl, name, null);
                      _dirty = true;
                      setState(() {});
                    }
                  : null,
            );
          }

          return ListView(padding: const EdgeInsets.only(bottom: 40), children: [
            const SectionTitle('說書演繹'),
            GroupCard(children: [
              SwitchListTile(
                secondary: const Icon(Icons.auto_awesome_outlined),
                title: const Text('AI 角色與對白分析'),
                subtitle: const Text('精準辨識說話人、別名與性別年齡'),
                value: store.getB('ttsAiDialogue'),
                onChanged: (v) async {
                  await store.set('ttsAiDialogue', v);
                  _dirty = true;
                  if (v && AiDialogueCastService.isConfigured) {
                    _analyzeNow();
                  }
                },
              ),
              SwitchListTile(
                secondary: const Icon(Icons.mood_outlined),
                title: const Text('情緒演繹'),
                subtitle: const Text('Azure 情緒風格、OpenAI／MiMo 表演指示與語調起伏'),
                value: store.getB('ttsEmotionMode'),
                onChanged: (v) async {
                  await store.set('ttsEmotionMode', v);
                  _dirty = true;
                },
              ),
              SwitchListTile(
                secondary: const Icon(Icons.auto_fix_high_outlined),
                title: const Text('新角色自動配音'),
                value: store.getB('ttsAutoCast'),
                onChanged: (v) => store.set('ttsAutoCast', v),
              ),
              ListTile(
                leading: const Icon(Icons.hub_outlined),
                title: const Text('AI 服務'),
                subtitle: Text(aiCfg == null ? '未設定（點此選用或填寫）' : aiCfg.label),
                trailing: const Icon(Icons.chevron_right),
                onTap: _configureAiSheet,
              ),
              ListTile(
                leading: analyzing
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.psychology_outlined),
                title: Text(analyzing ? '正在分析本章對白…' : (aiChapter != null ? '重新分析本章（已完成）' : '立即分析本章對白')),
                subtitle: ai.lastError(book.bookUrl, aloud.content) != null
                    ? Text(ai.lastError(book.bookUrl, aloud.content)!,
                        maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: cs.error))
                    : null,
                onTap: analyzing ? null : _analyzeNow,
              ),
            ]),
            const SectionTitle('基礎聲音'),
            GroupCard(children: [
              ListTile(
                leading: const Icon(Icons.record_voice_over_outlined),
                title: const Text('旁白'),
                trailing: Text(voiceName(store.getS('ttsVoice')), style: TextStyle(color: cs.onSurfaceVariant)),
              ),
              ListTile(
                leading: const Icon(Icons.forum_outlined),
                title: const Text('未標註說話者的對白'),
                trailing: Text(roleVoiceLabel(RoleCast.dialogueVoice), style: TextStyle(color: cs.primary)),
                onTap: () async {
                  final v = await pickRoleVoice(context, '未標註說話者的對白', RoleCast.dialogueVoice);
                  if (v == null) return;
                  await store.set('ttsDialogueVoice', v);
                  _dirty = true;
                  setState(() {});
                },
              ),
            ]),
            SectionTitle(aiChapter != null ? '本章角色（AI 分析）' : '本章角色'),
            if (chapterChars.isEmpty)
              Padding(
                padding: const EdgeInsets.all(24),
                child: Text('這一章沒有認出角色，可點上方「立即分析本章對白」',
                    textAlign: TextAlign.center, style: TextStyle(color: cs.onSurfaceVariant)),
              )
            else
              GroupCard(children: [
                for (final e in chapterChars) roleTile(e.key, '本章 ${e.value} 句'),
              ]),
            if (others.isNotEmpty) ...[
              const SectionTitle('其他章節角色'),
              GroupCard(children: [
                for (final name in others) roleTile(name, '本章未出場'),
              ]),
            ],
          ]);
        },
      ),
    );
  }

  String voiceName(String id) => id.isEmpty ? '系統語音' : roleVoiceLabel(id);
}
