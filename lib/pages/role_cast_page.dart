// 多角色朗讀的角色配音：本章出現的角色各選一個聲音。

import 'package:flutter/material.dart';

import '../store.dart';
import '../tts/cloud_tts.dart';
import '../tts/edge_tts.dart';
import '../tts/http_tts.dart';
import '../tts/offline_voices.dart';
import '../tts/read_aloud.dart';
import '../tts/role_voices.dart';
import '../tts/voice_labels.dart';
import '../ui/widgets.dart';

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

/// 可選的聲音：旁白、內建 Edge 中文語音、已安裝的離線語音（多說話人模型列出前幾位）
List<String> roleVoiceOptions() => [
      '',
      for (final v in EdgeTts.builtinVoices) 'edge:${v.shortName}',
      if (CloudTts.configured(CloudTtsService.openai)) ...[
        for (final v in CloudTts.openaiVoices) 'openai:${v.id}',
        for (final v in CloudTts.customVoices) 'openai:$v',
      ],
      if (CloudTts.configured(CloudTtsService.mimo))
        for (final v in CloudTts.mimoVoices) 'mimo:${v.id}',
      for (final s in HttpTtsStore.instance.sources) 'http:${s.id}',
      for (final v in OfflineVoiceManager.instance.voices)
        if (v.numSpeakers > 1)
          for (var i = 0; i < v.numSpeakers.clamp(1, 12); i++) '${v.id}#$i'
        else
          v.id,
    ];

Future<String?> pickRoleVoice(BuildContext context, String title, String? current) {
  final options = roleVoiceOptions();
  return showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (c) => SafeArea(
      child: SizedBox(
        height: MediaQuery.of(c).size.height * 0.6,
        child: Column(children: [
          Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          Expanded(
            child: ListView(children: [
              for (final id in options)
                ListTile(
                  title: Text(roleVoiceLabel(id)),
                  trailing: (current ?? '') == id ? const Icon(Icons.check) : null,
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

  @override
  Widget build(BuildContext context) {
    final book = aloud.book;
    final cs = Theme.of(context).colorScheme;
    if (book == null) return const Scaffold();
    final cast = RoleCast.load(book.bookUrl);
    final chars = DialogueScript.characters(aloud.content);
    // 本章沒出場、但之前配過的角色也列出來
    final others = cast.keys.where((n) => !chars.any((c) => c.$1 == n)).toList();
    final store = AppStore.instance;

    Widget roleTile(String name, String sub) => ListTile(
          title: Text(name),
          subtitle: Text(sub),
          trailing: Text(roleVoiceLabel(cast[name]), style: TextStyle(color: cs.primary)),
          onTap: () async {
            final v = await pickRoleVoice(context, name, cast[name]);
            if (v == null) return;
            RoleCast.set(book.bookUrl, name, v);
            setState(() {});
          },
          onLongPress: cast.containsKey(name)
              ? () {
                  RoleCast.set(book.bookUrl, name, null);
                  setState(() {});
                }
              : null,
        );

    return Scaffold(
      appBar: AppBar(
        title: const Text('角色配音'),
        actions: [
          TextButton(
            onPressed: () {
              final n = RoleCast.autoAssign(book.bookUrl, aloud.content).length;
              toast(context, n == 0 ? '沒有可自動配音的角色' : '已為 $n 個角色配音');
              setState(() {});
            },
            child: const Text('自動配音'),
          ),
        ],
      ),
      body: ListView(children: [
        ListTile(
          leading: const Icon(Icons.record_voice_over_outlined),
          title: const Text('旁白'),
          trailing: Text(voiceName(store.getS('ttsVoice')), style: TextStyle(color: cs.onSurfaceVariant)),
        ),
        ListTile(
          leading: const Icon(Icons.forum_outlined),
          title: const Text('不知道是誰說的對話'),
          trailing: Text(roleVoiceLabel(RoleCast.dialogueVoice), style: TextStyle(color: cs.primary)),
          onTap: () async {
            final v = await pickRoleVoice(context, '不知道是誰說的對話', RoleCast.dialogueVoice);
            if (v == null) return;
            await store.set('ttsDialogueVoice', v);
            setState(() {});
          },
        ),
        const Divider(),
        if (chars.isEmpty && others.isEmpty)
          Padding(
            padding: const EdgeInsets.all(24),
            child: Text('這一章沒有認出角色', textAlign: TextAlign.center, style: TextStyle(color: cs.onSurfaceVariant)),
          ),
        for (final (name, n) in chars) roleTile(name, '本章 $n 句'),
        for (final name in others) roleTile(name, '本章未出場'),
      ]),
    );
  }

  String voiceName(String id) => id.isEmpty ? '系統語音' : roleVoiceLabel(id);
}
