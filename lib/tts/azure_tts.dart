// 微軟 Azure 語音服務（官方 API）：曉曉、雲希等神經語音。
// 使用者自己的金鑰與地區；免費方案每月 50 萬字。

import 'dart:convert';
import 'dart:typed_data';

import '../engine/analyze_url.dart';
import '../store.dart';
import 'tts_delivery.dart';

class AzureVoice {
  final String shortName, localName, locale, gender;
  final List<String> styles;
  final List<String> roles;
  AzureVoice(this.shortName, this.localName, this.locale, this.gender, this.styles, [this.roles = const []]);

  static AzureVoice fromJson(Map j) => AzureVoice(
        '${j['ShortName']}',
        '${j['LocalName'] ?? j['DisplayName'] ?? j['ShortName']}',
        '${j['Locale']}',
        '${j['Gender']}',
        ((j['StyleList'] as List?) ?? const []).map((e) => '$e').toList(),
        ((j['RolePlayList'] as List?) ?? const []).map((e) => '$e').where((e) => e != 'Default').toList(),
      );

  String get localeLabel => switch (locale) {
        'zh-CN' => '普通話',
        'zh-TW' => '台灣',
        'zh-HK' => '粵語',
        'zh-CN-liaoning' => '東北話',
        'zh-CN-shaanxi' => '陝西話',
        'zh-CN-henan' => '河南話',
        'zh-CN-shandong' => '山東話',
        'zh-CN-sichuan' => '四川話',
        'wuu-CN' => '吳語',
        'yue-CN' => '粵語（簡）',
        _ => locale,
      };
}

/// 沒有網路時也能選的常用中文聲音（附常見情緒風格與角色扮演清單）
final builtinAzureVoices = [
  AzureVoice('zh-CN-XiaoxiaoNeural', '曉曉', 'zh-CN', 'Female', const [
    'cheerful', 'sad', 'angry', 'fearful', 'gentle', 'affectionate', 'calm', 'whisper', 'serious', 'friendly', 'chat', 'lyrical',
  ]),
  AzureVoice('zh-CN-XiaoyiNeural', '曉伊', 'zh-CN', 'Female', const [
    'cheerful', 'sad', 'angry', 'fearful', 'gentle', 'affectionate', 'disgruntled', 'serious',
  ]),
  AzureVoice('zh-CN-YunxiNeural', '雲希', 'zh-CN', 'Male', const [
    'cheerful', 'sad', 'angry', 'fearful', 'depressed', 'disgruntled', 'serious', 'calm', 'chat',
  ], const [
    'Boy', 'YoungAdultMale', 'OlderAdultMale', 'SeniorMale',
  ]),
  AzureVoice('zh-CN-YunjianNeural', '雲健', 'zh-CN', 'Male', const [
    'angry', 'cheerful', 'sad', 'serious', 'depressed', 'disgruntled',
  ]),
  AzureVoice('zh-CN-YunyangNeural', '雲揚', 'zh-CN', 'Male', const ['narration-professional', 'customerservice']),
  AzureVoice('zh-CN-YunxiaNeural', '雲夏', 'zh-CN', 'Male', const ['calm', 'fearful', 'cheerful', 'angry', 'sad']),
  AzureVoice('zh-CN-XiaomoNeural', '曉墨', 'zh-CN', 'Female', const [
    'cheerful', 'sad', 'angry', 'fearful', 'gentle', 'affectionate', 'calm', 'serious', 'disgruntled', 'depressed',
  ], const [
    'Girl', 'YoungAdultFemale', 'OlderAdultFemale', 'SeniorFemale',
  ]),
  AzureVoice('zh-TW-HsiaoChenNeural', '曉臻', 'zh-TW', 'Female', const []),
  AzureVoice('zh-TW-HsiaoYuNeural', '曉雨', 'zh-TW', 'Female', const []),
  AzureVoice('zh-TW-YunJheNeural', '雲哲', 'zh-TW', 'Male', const []),
  AzureVoice('zh-HK-HiuMaanNeural', '曉曼', 'zh-HK', 'Female', const []),
  AzureVoice('zh-HK-WanLungNeural', '雲龍', 'zh-HK', 'Male', const []),
];

/// Azure 角色扮演（role）與性別年齡對照（移植自 Yuedu-reader AzureTTSRole）
class AzureRoleTraits {
  static (TtsVoiceGender, TtsVoiceAge) traits(String role) => switch (role) {
        'Girl' => (TtsVoiceGender.female, TtsVoiceAge.child),
        'Boy' => (TtsVoiceGender.male, TtsVoiceAge.child),
        'YoungAdultFemale' => (TtsVoiceGender.female, TtsVoiceAge.young),
        'YoungAdultMale' => (TtsVoiceGender.male, TtsVoiceAge.young),
        'OlderAdultFemale' => (TtsVoiceGender.female, TtsVoiceAge.adult),
        'OlderAdultMale' => (TtsVoiceGender.male, TtsVoiceAge.adult),
        'SeniorFemale' => (TtsVoiceGender.female, TtsVoiceAge.elder),
        'SeniorMale' => (TtsVoiceGender.male, TtsVoiceAge.elder),
        _ => (TtsVoiceGender.unknown, TtsVoiceAge.unknown),
      };

  static String label(String role) => switch (role) {
        'Girl' => '小女孩',
        'Boy' => '小男孩',
        'YoungAdultFemale' => '年輕女性',
        'YoungAdultMale' => '年輕男性',
        'OlderAdultFemale' => '成年女性',
        'OlderAdultMale' => '成年男性',
        'SeniorFemale' => '年長女性',
        'SeniorMale' => '年長男性',
        'Narrator' => '旁白',
        _ => role,
      };
}

class AzureTts {
  static String get key => AppStore.instance.getS('azureKey').trim();
  static String get region => AppStore.instance.getS('azureRegion').trim().toLowerCase();
  static bool get configured => key.isNotEmpty && region.isNotEmpty;

  /// 最近一次拉取到的 Azure 聲音清單（用於查詢支援的 StyleList／RolePlayList）
  static List<AzureVoice> cachedVoices = builtinAzureVoices;

  static const stylePreferences = <TtsEmotion, List<String>>{
    TtsEmotion.happy: ['cheerful', 'excited', 'affectionate', 'friendly', 'chat'],
    TtsEmotion.sad: ['sad', 'depressed', 'sorry'],
    TtsEmotion.angry: ['angry', 'disgruntled'],
    TtsEmotion.fearful: ['fearful', 'terrified', 'embarrassed'],
    TtsEmotion.surprised: ['excited', 'cheerful'],
    TtsEmotion.gentle: ['gentle', 'affectionate', 'calm', 'lyrical'],
    TtsEmotion.cold: ['unfriendly', 'serious', 'disgruntled', 'calm'],
    TtsEmotion.whisper: ['whispering', 'whisper'],
    TtsEmotion.shout: ['shouting', 'angry'],
    TtsEmotion.serious: ['serious', 'calm'],
    TtsEmotion.playful: ['cheerful', 'affectionate', 'friendly'],
  };

  /// 解析 `zh-CN-YunxiNeural|Boy` → `(shortName, role)`
  static (String shortName, String? role) parseVoiceRef(String raw) {
    final i = raw.indexOf('|');
    if (i <= 0) return (raw, null);
    final r = raw.substring(i + 1).trim();
    return (raw.substring(0, i).trim(), r.isEmpty ? null : r);
  }

  static String? pickStyle(TtsDelivery? delivery, Set<String>? supported) {
    if (delivery == null || delivery.emotion == TtsEmotion.neutral) return null;
    final prefs = stylePreferences[delivery.emotion];
    if (prefs == null || prefs.isEmpty) return null;
    if (supported == null) return prefs.first;
    if (supported.isEmpty) return null;
    for (final s in prefs) {
      if (supported.contains(s)) return s;
    }
    return null;
  }

  static String _escape(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');

  static String ssml(
    String text,
    String voiceRef,
    double speed, [
    double pitch = 1.0,
    TtsDelivery? delivery,
    Set<String>? supportedStyles,
  ]) {
    final (voice, role) = parseVoiceRef(voiceRef);
    final lang = voice.split('-').take(2).join('-');
    final style = pickStyle(delivery, supportedStyles);
    // 若聲音不支援情緒 style，改以 prosody 微調近似演出
    final fallbackProsody = (delivery != null && !delivery.isNeutral && style == null)
        ? TtsProsody.approximating(delivery)
        : TtsProsody.zero;
    final effSpeed = (speed * fallbackProsody.rateFactor).clamp(0.4, 2.5);
    final effPitch = (pitch * fallbackProsody.pitchFactor).clamp(0.5, 1.5);
    String pct(double x) {
      final v = ((x - 1) * 100).round();
      return '${v >= 0 ? '+' : ''}$v%';
    }

    final volAttr = fallbackProsody.volumePercent != 0
        ? " volume='${fallbackProsody.volumePercent >= 0 ? '+' : ''}${fallbackProsody.volumePercent}%'"
        : '';
    var inner = "<prosody rate='${pct(effSpeed)}' pitch='${pct(effPitch)}'$volAttr>${_escape(text)}</prosody>";
    if (style != null || role != null) {
      final attrs = <String>[
        if (role != null) "role='${_escape(role)}'",
        if (style != null) "style='${_escape(style)}'",
        if (style != null && delivery != null)
          "styledegree='${switch (delivery.intensity) { 1 => '0.8', 3 => '1.5', _ => '1.15' }}'",
      ].join(' ');
      inner = '<mstts:express-as $attrs>$inner</mstts:express-as>';
    }
    final msttsNs = (style != null || role != null) ? " xmlns:mstts='http://www.w3.org/2001/mstts'" : '';
    return "<speak version='1.0' xmlns='http://www.w3.org/2001/10/synthesis'$msttsNs xml:lang='$lang'>"
        "<voice name='$voice'>$inner</voice></speak>";
  }

  static Exception _error(int code, String body) => Exception(switch (code) {
        401 || 403 => 'Azure 金鑰或地區不正確（HTTP $code）',
        429 => '太頻繁或超過免費額度，稍後再試（HTTP 429）',
        400 => '這個聲音不存在或文字格式有誤（HTTP 400）',
        _ => 'Azure 語音服務錯誤（HTTP $code）${body.length > 120 ? body.substring(0, 120) : body}',
      });

  /// 合成，回傳 MP3（支援情緒 style 與 role-play）
  static Future<Uint8List> synthesize(
    String text,
    String voiceRef, {
    double speed = 1.0,
    double pitch = 1.0,
    TtsDelivery? delivery,
    String? key,
    String? region,
  }) async {
    final k = key ?? AzureTts.key, r = region ?? AzureTts.region;
    if (k.isEmpty || r.isEmpty) throw Exception('還沒有設定 Azure 金鑰');
    final (shortName, _) = parseVoiceRef(voiceRef);
    final meta = cachedVoices.where((v) => v.shortName == shortName).firstOrNull;
    final supported = meta == null ? null : meta.styles.toSet();
    final resp = await AnalyzeUrl.client
        .post(
          Uri.parse('https://$r.tts.speech.microsoft.com/cognitiveservices/v1'),
          headers: {
            'Ocp-Apim-Subscription-Key': k,
            'Content-Type': 'application/ssml+xml',
            'X-Microsoft-OutputFormat': 'audio-24khz-48kbitrate-mono-mp3',
            'User-Agent': 'legado-flutter',
          },
          body: utf8.encode(ssml(text, voiceRef, speed, pitch, delivery, supported)),
        )
        .timeout(const Duration(seconds: 30));
    if (resp.statusCode != 200) throw _error(resp.statusCode, resp.body);
    return resp.bodyBytes;
  }

  /// 這個地區可用的聲音（只列中文）
  static Future<List<AzureVoice>> voices({String? key, String? region}) async {
    final k = key ?? AzureTts.key, r = region ?? AzureTts.region;
    final resp = await AnalyzeUrl.client.get(
      Uri.parse('https://$r.tts.speech.microsoft.com/cognitiveservices/voices/list'),
      headers: {'Ocp-Apim-Subscription-Key': k},
    ).timeout(const Duration(seconds: 20));
    if (resp.statusCode != 200) throw _error(resp.statusCode, resp.body);
    final list = (jsonDecode(utf8.decode(resp.bodyBytes)) as List).whereType<Map>().map(AzureVoice.fromJson);
    final zh = list.where((v) => v.locale.startsWith('zh') || v.locale.startsWith('wuu') || v.locale.startsWith('yue')).toList();
    if (zh.isNotEmpty) cachedVoices = zh;
    return zh;
  }
}
