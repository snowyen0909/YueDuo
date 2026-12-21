// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// 雲端語音：OpenAI 相容（/audio/speech）與小米 MiMo（chat/completions 音訊）。
// OpenAI 相容端點也能接自架的聲音克隆伺服器（CosyVoice、IndexTTS、GPT-SoVITS 等），
// 聲音名稱填伺服器上的自訂聲音即可。
//
// 移植自 Yuedu-reader（MPL-2.0，© CHANG-JUI-LIN 與貢獻者）：
//   Modules/Core/TTS/OpenAICompatibleTTS.swift（聲音清單、請求格式、MiMo 回應解析、朗讀指示）
// https://github.com/CHANG-JUI-LIN/Yuedu-reader

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../store.dart';
import 'http_tts.dart';
import 'tts_delivery.dart';

class CloudVoice {
  final String id, name, gender; // gender: Female / Male / ''
  final TtsVoiceAge age;
  const CloudVoice(this.id, this.name, this.gender, [this.age = TtsVoiceAge.unknown]);

  TtsVoiceGender get voiceGender => TtsVoiceGender.parse(gender);
}

/// 常見雲端語音／自架聲音克隆服務一鍵範本
class CloudTtsPreset {
  final String id;
  final String label;
  final String baseUrl;
  final String model;
  final String hint;
  const CloudTtsPreset(this.id, this.label, this.baseUrl, this.model, this.hint);
}

/// 使用者自訂的克隆聲音設定（可標記性別／年齡供自動配音，亦可選擇附帶參考音檔與參考文字供零樣本克隆伺服器使用）
class ClonedVoiceProfile {
  final String id; // 伺服器上的聲音名稱／voice ID
  final String label; // 顯示名稱
  final TtsVoiceGender gender;
  final TtsVoiceAge age;
  final String refAudioPath; // 本機參考音檔（可選，3~15 秒 wav/mp3/m4a）
  final String refText; // 參考音檔對應台詞（可選）

  const ClonedVoiceProfile({
    required this.id,
    this.label = '',
    this.gender = TtsVoiceGender.unknown,
    this.age = TtsVoiceAge.unknown,
    this.refAudioPath = '',
    this.refText = '',
  });

  String get displayName => label.trim().isNotEmpty ? label.trim() : id;

  Map<String, dynamic> toJson() => {
        'id': id,
        if (label.isNotEmpty) 'label': label,
        'gender': gender.name,
        'age': age.name,
        if (refAudioPath.isNotEmpty) 'refAudioPath': refAudioPath,
        if (refText.isNotEmpty) 'refText': refText,
      };

  factory ClonedVoiceProfile.fromJson(Map m) => ClonedVoiceProfile(
        id: '${m['id'] ?? ''}'.trim(),
        label: '${m['label'] ?? ''}'.trim(),
        gender: TtsVoiceGender.parse('${m['gender'] ?? ''}'),
        age: TtsVoiceAge.parse('${m['age'] ?? ''}'),
        refAudioPath: '${m['refAudioPath'] ?? ''}'.trim(),
        refText: '${m['refText'] ?? ''}'.trim(),
      );
}

enum CloudTtsService { openai, mimo }

class CloudTts {
  static http.Client client = http.Client();

  static const presets = [
    CloudTtsPreset('openai', 'OpenAI 官方', 'https://api.openai.com/v1', 'gpt-4o-mini-tts', '支援自然語言表演指示'),
    CloudTtsPreset('siliconflow', 'SiliconFlow（CosyVoice2 / Fish）', 'https://api.siliconflow.cn/v1', 'FunAudioLLM/CosyVoice2-0.5B', '支援系統音色與上傳參考音檔克隆'),
    CloudTtsPreset('cosyvoice', '自架 CosyVoice / IndexTTS', 'http://192.168.1.100:9880/v1', 'cosyvoice-v2', '區域網路自架聲音克隆，免金鑰'),
    CloudTtsPreset('gptsovits', '自架 GPT-SoVITS（OpenAI 橋接）', 'http://192.168.1.100:9880/v1', 'gpt-sovits', '填入模型／角色名稱為自訂聲音'),
  ];

  static const openaiVoices = [
    CloudVoice('coral', 'Coral・女聲', 'Female', TtsVoiceAge.young),
    CloudVoice('nova', 'Nova・女聲', 'Female', TtsVoiceAge.young),
    CloudVoice('shimmer', 'Shimmer・女聲', 'Female', TtsVoiceAge.adult),
    CloudVoice('sage', 'Sage・女聲', 'Female', TtsVoiceAge.adult),
    CloudVoice('alloy', 'Alloy・女聲', 'Female', TtsVoiceAge.adult),
    CloudVoice('marin', 'Marin・女聲', 'Female', TtsVoiceAge.young),
    CloudVoice('ash', 'Ash・男聲', 'Male', TtsVoiceAge.adult),
    CloudVoice('echo', 'Echo・男聲', 'Male', TtsVoiceAge.young),
    CloudVoice('onyx', 'Onyx・男聲', 'Male', TtsVoiceAge.elder),
    CloudVoice('fable', 'Fable・男聲', 'Male', TtsVoiceAge.young),
    CloudVoice('ballad', 'Ballad・男聲', 'Male', TtsVoiceAge.adult),
    CloudVoice('verse', 'Verse・男聲', 'Male', TtsVoiceAge.adult),
    CloudVoice('cedar', 'Cedar・男聲', 'Male', TtsVoiceAge.elder),
  ];

  static const mimoVoices = [
    CloudVoice('冰糖', '冰糖・中文女聲', 'Female', TtsVoiceAge.young),
    CloudVoice('茉莉', '茉莉・中文女聲', 'Female', TtsVoiceAge.adult),
    CloudVoice('苏打', '蘇打・中文男聲', 'Male', TtsVoiceAge.young),
    CloudVoice('白桦', '白樺・中文男聲', 'Male', TtsVoiceAge.adult),
    CloudVoice('mimo_default', 'MiMo 預設', '', TtsVoiceAge.unknown),
  ];

  static const defaultOpenAIBase = 'https://api.openai.com/v1';
  static const defaultOpenAIModel = 'gpt-4o-mini-tts';
  static const defaultMiMoBase = 'https://api.xiaomimimo.com/v1';
  static const mimoModel = 'mimo-v2.5-tts';

  /// 旁白的朗讀指示（會依指示演出的模型才看得懂）
  static const narration = '以平穩自然、適合長時間聆聽的語氣朗讀小說旁白。';

  static String _s(String k) => AppStore.instance.getS(k).trim();
  static String key(CloudTtsService s) => _s(s == CloudTtsService.openai ? 'openaiTtsKey' : 'mimoTtsKey');
  static String base(CloudTtsService s) {
    final v = _s(s == CloudTtsService.openai ? 'openaiTtsBase' : 'mimoTtsBase');
    return v.isEmpty ? (s == CloudTtsService.openai ? defaultOpenAIBase : defaultMiMoBase) : v;
  }

  static String get openaiModel => _s('openaiTtsModel').isEmpty ? defaultOpenAIModel : _s('openaiTtsModel');

  /// OpenAI 相容：自架伺服器可以不需要金鑰，只要填了端點就算設定好
  static bool configured(CloudTtsService s) =>
      s == CloudTtsService.openai ? (key(s).isNotEmpty || _s('openaiTtsBase').isNotEmpty) : key(s).isNotEmpty;

  /// 結構化克隆聲音清單（相容舊版純逗號字串 `openaiTtsCustomVoices`）
  static List<ClonedVoiceProfile> get clonedVoices {
    final out = <ClonedVoiceProfile>[];
    final seen = <String>{};
    final raw = AppStore.instance.get<List?>('openaiTtsClonedProfiles');
    if (raw != null) {
      for (final item in raw.whereType<Map>()) {
        final p = ClonedVoiceProfile.fromJson(item);
        if (p.id.isNotEmpty && seen.add(p.id)) out.add(p);
      }
    }
    for (final name in customVoices) {
      if (seen.add(name)) out.add(ClonedVoiceProfile(id: name));
    }
    return out;
  }

  static Future<void> saveClonedVoices(List<ClonedVoiceProfile> list) =>
      AppStore.instance.set('openaiTtsClonedProfiles', [for (final p in list) p.toJson()]);

  static ClonedVoiceProfile? clonedProfileOf(String voiceId) =>
      clonedVoices.where((p) => p.id == voiceId).firstOrNull;

  /// OpenAI 相容端點上使用者自己加的聲音名稱（克隆的聲音等）
  static List<String> get customVoices =>
      _s('openaiTtsCustomVoices').split(RegExp(r'[,，\n]')).map((e) => e.trim()).where((e) => e.isNotEmpty).toList();

  static Uri endpoint(CloudTtsService s) {
    final b = base(s).replaceAll(RegExp(r'/+$'), '');
    return Uri.parse('$b/${s == CloudTtsService.mimo ? 'chat/completions' : 'audio/speech'}');
  }

  /// 組請求（測試也用）；若提供 [delivery] 則動態帶入角色人設、情緒與表演指示；
  /// 若選用的自訂克隆聲音附帶參考音檔 [refAudioBase64]，則一併帶入 `references`（相容 Fish/SiliconFlow/CosyVoice 零樣本克隆）。
  static http.Request request(
    CloudTtsService s,
    String voice,
    String text, {
    double speed = 1.0,
    String? instructions,
    TtsDelivery? delivery,
    String? refAudioBase64,
    String? refText,
  }) {
    final r = http.Request('POST', endpoint(s))..headers['Content-Type'] = 'application/json';
    final k = key(s);
    final instr = instructions ?? (delivery != null ? delivery.toCloudInstructions() : narration);
    if (s == CloudTtsService.mimo) {
      r.headers['api-key'] = k;
      r.body = jsonEncode({
        'model': mimoModel,
        'messages': [
          {'role': 'user', 'content': instr},
          {'role': 'assistant', 'content': text},
        ],
        'audio': {'format': 'wav', 'voice': voice},
      });
    } else {
      if (k.isNotEmpty) r.headers['Authorization'] = 'Bearer $k';
      final payload = <String, dynamic>{
        'model': openaiModel,
        'voice': voice,
        'input': text,
        'instructions': instr,
        'response_format': 'mp3',
        if ((speed - 1).abs() > 0.01) 'speed': double.parse(speed.clamp(0.25, 4.0).toStringAsFixed(2)),
      };
      if (refAudioBase64 != null && refAudioBase64.isNotEmpty) {
        payload['references'] = [
          {
            'audio': refAudioBase64,
            if (refText != null && refText.trim().isNotEmpty) 'text': refText.trim(),
          }
        ];
      }
      r.body = jsonEncode(payload);
    }
    return r;
  }

  /// MiMo：choices[0].message.audio.data（base64 WAV）
  static Uint8List mimoAudio(String body) {
    final j = jsonDecode(body);
    final data = (((j['choices'] as List?)?.firstOrNull as Map?)?['message'] as Map?)?['audio']?['data'];
    if (data is! String || data.isEmpty) throw Exception('MiMo 沒有回傳音訊');
    return base64.decode(data);
  }

  static Future<(Uint8List, String)> synthesize(
    CloudTtsService s,
    String voice,
    String text, {
    double speed = 1.0,
    String? instructions,
    TtsDelivery? delivery,
  }) async {
    if (!configured(s)) throw Exception(s == CloudTtsService.mimo ? '還沒設定 MiMo 金鑰' : '還沒設定 OpenAI 相容語音');
    String? refAudioB64;
    String? refText;
    if (s == CloudTtsService.openai) {
      final profile = clonedProfileOf(voice);
      if (profile != null && profile.refAudioPath.isNotEmpty) {
        try {
          final f = File(profile.refAudioPath);
          if (await f.exists()) {
            final bytes = await f.readAsBytes();
            if (bytes.isNotEmpty) {
              final ext = profile.refAudioPath.toLowerCase().endsWith('.wav')
                  ? 'wav'
                  : (profile.refAudioPath.toLowerCase().endsWith('.m4a') ? 'mp4' : 'mpeg');
              refAudioB64 = 'data:audio/$ext;base64,${base64.encode(bytes)}';
              refText = profile.refText;
            }
          }
        } catch (_) {}
      }
    }
    final res = await http.Response.fromStream(await client
        .send(request(
          s,
          voice,
          text,
          speed: speed,
          instructions: instructions,
          delivery: delivery,
          refAudioBase64: refAudioB64,
          refText: refText,
        ))
        .timeout(const Duration(seconds: 60)));
    if (res.statusCode >= 400) {
      final msg = res.body.length > 200 ? res.body.substring(0, 200) : res.body;
      throw Exception('${s == CloudTtsService.mimo ? 'MiMo' : 'OpenAI'} 語音 HTTP ${res.statusCode}：$msg');
    }
    final audio = s == CloudTtsService.mimo ? mimoAudio(res.body) : res.bodyBytes;
    final ext = HttpTts.audioExt(audio);
    if (ext.isEmpty) throw Exception('雲端語音回傳的不是音訊');
    return (audio, ext);
  }

  static String voiceLabel(CloudTtsService s, String voice) {
    for (final v in s == CloudTtsService.mimo ? mimoVoices : openaiVoices) {
      if (v.id == voice) return v.name;
    }
    if (s == CloudTtsService.openai) {
      final p = clonedProfileOf(voice);
      if (p != null) return p.displayName;
    }
    return voice;
  }
}
