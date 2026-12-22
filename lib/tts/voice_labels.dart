// 聲音 ID → 顯示名稱（設定頁、聽書頁、角色配音共用）

import '../store.dart';
import 'azure_tts.dart';
import 'cloud_tts.dart';
import 'edge_tts.dart';
import 'http_tts.dart';
import 'offline_voices.dart';
import 'voice_clone.dart';

String voiceDisplayName(String id) {
  String find(List<AzureVoice> list, String short) {
    for (final v in list) {
      if (v.shortName == short) return '${v.localName}（${v.localeLabel}）';
    }
    return short;
  }

  if (id.isEmpty) return '系統語音';
  if (id.startsWith('clone:')) {
    final c = LocalVoiceCloneManager.instance.byId(id.substring(6));
    return c == null ? '已複刻聲音' : '${c.name}（本機複刻）';
  }
  if (id.startsWith('sys:')) {
    final n = AppStore.instance.getS('ttsSysVoiceName_${id.substring(4)}');
    return n.isEmpty ? '系統聲音' : n;
  }
  if (id.startsWith('edge:')) return find(EdgeTts.builtinVoices, id.substring(5));
  if (id.startsWith('azure:')) {
    final (short, role) = AzureTts.parseVoiceRef(id.substring(6));
    final base = find(AzureTts.cachedVoices.isNotEmpty ? AzureTts.cachedVoices : builtinAzureVoices, short);
    return role == null ? base : '$base・${AzureRoleTraits.label(role)}';
  }
  if (id.startsWith('http:')) return HttpTtsStore.instance.byId(id.substring(5))?.name ?? '朗讀引擎';
  if (id.startsWith('openai:')) return 'OpenAI ${CloudTts.voiceLabel(CloudTtsService.openai, id.substring(7))}';
  if (id.startsWith('mimo:')) return 'MiMo ${CloudTts.voiceLabel(CloudTtsService.mimo, id.substring(5))}';
  final hash = id.lastIndexOf('#');
  final baseId = hash > 0 ? id.substring(0, hash) : id;
  final sid = hash > 0 ? int.tryParse(id.substring(hash + 1)) : AppStore.instance.get<int?>('ttsSpeaker');
  final v = OfflineVoiceManager.instance.byId(baseId);
  if (v == null) return id;
  if (v.kind == 'kokoro' && sid != null) {
    final preset = kokoroFeaturedVoices.where((p) => p.sid == sid).firstOrNull;
    if (preset != null) return preset.name;
  }
  return hash > 0 ? '${v.name} #${id.substring(hash + 1)}' : v.name;
}

/// 顯示目前聲音的來源副標（如「中文 · 本機離線」「雲端 · 微軟 Edge」「本機複刻 · 不連網」）
String voiceOriginSubtitle(String id) {
  if (id.isEmpty || id.startsWith('sys:')) return '中文 · 系統離線';
  if (id.startsWith('clone:')) return '本機複刻 · 不連網';
  if (id.startsWith('edge:')) return '雲端 · 微軟 Edge';
  if (id.startsWith('azure:')) return '雲端 · Azure 語音';
  if (id.startsWith('openai:')) return '雲端 · OpenAI 相容';
  if (id.startsWith('mimo:')) return '雲端 · 小米 MiMo';
  if (id.startsWith('http:')) return '雲端 · 匯入朗讀引擎';
  return '中文 · 本機離線';
}
