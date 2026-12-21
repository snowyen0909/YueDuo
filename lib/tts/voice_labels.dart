// 聲音 ID → 顯示名稱（設定頁、聽書頁、角色配音共用）

import '../store.dart';
import 'azure_tts.dart';
import 'cloud_tts.dart';
import 'edge_tts.dart';
import 'http_tts.dart';
import 'offline_voices.dart';

String voiceDisplayName(String id) {
  String find(List<AzureVoice> list, String short) {
    for (final v in list) {
      if (v.shortName == short) return '${v.localName}（${v.localeLabel}）';
    }
    return short;
  }

  if (id.isEmpty) return '系統語音';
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
  final v = OfflineVoiceManager.instance.byId(hash > 0 ? id.substring(0, hash) : id);
  if (v == null) return id;
  return hash > 0 ? '${v.name} #${id.substring(hash + 1)}' : v.name;
}
