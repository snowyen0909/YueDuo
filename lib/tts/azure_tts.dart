// 微軟 Azure 語音服務（官方 API）：曉曉、雲希等神經語音。
// 使用者自己的金鑰與地區；免費方案每月 50 萬字。

import 'dart:convert';
import 'dart:typed_data';

import '../engine/analyze_url.dart';
import '../store.dart';

class AzureVoice {
  final String shortName, localName, locale, gender;
  final List<String> styles;
  AzureVoice(this.shortName, this.localName, this.locale, this.gender, this.styles);

  static AzureVoice fromJson(Map j) => AzureVoice(
        '${j['ShortName']}',
        '${j['LocalName'] ?? j['DisplayName'] ?? j['ShortName']}',
        '${j['Locale']}',
        '${j['Gender']}',
        ((j['StyleList'] as List?) ?? const []).map((e) => '$e').toList(),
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

/// 沒有網路時也能選的常用中文聲音
final builtinAzureVoices = [
  AzureVoice('zh-CN-XiaoxiaoNeural', '曉曉', 'zh-CN', 'Female', const []),
  AzureVoice('zh-CN-XiaoyiNeural', '曉伊', 'zh-CN', 'Female', const []),
  AzureVoice('zh-CN-YunxiNeural', '雲希', 'zh-CN', 'Male', const []),
  AzureVoice('zh-CN-YunjianNeural', '雲健', 'zh-CN', 'Male', const []),
  AzureVoice('zh-CN-YunyangNeural', '雲揚', 'zh-CN', 'Male', const []),
  AzureVoice('zh-CN-YunxiaNeural', '雲夏', 'zh-CN', 'Male', const []),
  AzureVoice('zh-TW-HsiaoChenNeural', '曉臻', 'zh-TW', 'Female', const []),
  AzureVoice('zh-TW-HsiaoYuNeural', '曉雨', 'zh-TW', 'Female', const []),
  AzureVoice('zh-TW-YunJheNeural', '雲哲', 'zh-TW', 'Male', const []),
  AzureVoice('zh-HK-HiuMaanNeural', '曉曼', 'zh-HK', 'Female', const []),
  AzureVoice('zh-HK-WanLungNeural', '雲龍', 'zh-HK', 'Male', const []),
];

class AzureTts {
  static String get key => AppStore.instance.getS('azureKey').trim();
  static String get region => AppStore.instance.getS('azureRegion').trim().toLowerCase();
  static bool get configured => key.isNotEmpty && region.isNotEmpty;

  static String _escape(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');

  static String ssml(String text, String voice, double speed, [double pitch = 1.0]) {
    final lang = voice.split('-').take(2).join('-');
    String pct(double x) {
      final v = ((x - 1) * 100).round();
      return '${v >= 0 ? '+' : ''}$v%';
    }
    return "<speak version='1.0' xmlns='http://www.w3.org/2001/10/synthesis' xml:lang='$lang'>"
        "<voice name='$voice'><prosody rate='${pct(speed)}' pitch='${pct(pitch.clamp(0.5, 1.5))}'>${_escape(text)}</prosody></voice></speak>";
  }

  static Exception _error(int code, String body) => Exception(switch (code) {
        401 || 403 => 'Azure 金鑰或地區不正確（HTTP $code）',
        429 => '太頻繁或超過免費額度，稍後再試（HTTP 429）',
        400 => '這個聲音不存在或文字格式有誤（HTTP 400）',
        _ => 'Azure 語音服務錯誤（HTTP $code）${body.length > 120 ? body.substring(0, 120) : body}',
      });

  /// 合成，回傳 MP3
  static Future<Uint8List> synthesize(String text, String voice, {double speed = 1.0, double pitch = 1.0, String? key, String? region}) async {
    final k = key ?? AzureTts.key, r = region ?? AzureTts.region;
    if (k.isEmpty || r.isEmpty) throw Exception('還沒有設定 Azure 金鑰');
    final resp = await AnalyzeUrl.client
        .post(
          Uri.parse('https://$r.tts.speech.microsoft.com/cognitiveservices/v1'),
          headers: {
            'Ocp-Apim-Subscription-Key': k,
            'Content-Type': 'application/ssml+xml',
            'X-Microsoft-OutputFormat': 'audio-24khz-48kbitrate-mono-mp3',
            'User-Agent': 'legado-flutter',
          },
          body: utf8.encode(ssml(text, voice, speed, pitch)),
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
    return list.where((v) => v.locale.startsWith('zh') || v.locale.startsWith('wuu') || v.locale.startsWith('yue')).toList();
  }
}
