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

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../store.dart';
import 'http_tts.dart';

class CloudVoice {
  final String id, name, gender; // gender: Female / Male / ''
  const CloudVoice(this.id, this.name, this.gender);
}

enum CloudTtsService { openai, mimo }

class CloudTts {
  static http.Client client = http.Client();

  static const openaiVoices = [
    CloudVoice('coral', 'Coral・女聲', 'Female'),
    CloudVoice('nova', 'Nova・女聲', 'Female'),
    CloudVoice('shimmer', 'Shimmer・女聲', 'Female'),
    CloudVoice('sage', 'Sage・女聲', 'Female'),
    CloudVoice('alloy', 'Alloy・女聲', 'Female'),
    CloudVoice('marin', 'Marin・女聲', 'Female'),
    CloudVoice('ash', 'Ash・男聲', 'Male'),
    CloudVoice('echo', 'Echo・男聲', 'Male'),
    CloudVoice('onyx', 'Onyx・男聲', 'Male'),
    CloudVoice('fable', 'Fable・男聲', 'Male'),
    CloudVoice('ballad', 'Ballad・男聲', 'Male'),
    CloudVoice('verse', 'Verse・男聲', 'Male'),
    CloudVoice('cedar', 'Cedar・男聲', 'Male'),
  ];

  static const mimoVoices = [
    CloudVoice('冰糖', '冰糖・中文女聲', 'Female'),
    CloudVoice('茉莉', '茉莉・中文女聲', 'Female'),
    CloudVoice('苏打', '蘇打・中文男聲', 'Male'),
    CloudVoice('白桦', '白樺・中文男聲', 'Male'),
    CloudVoice('mimo_default', 'MiMo 預設', ''),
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

  /// OpenAI 相容端點上使用者自己加的聲音名稱（克隆的聲音等）
  static List<String> get customVoices =>
      _s('openaiTtsCustomVoices').split(RegExp(r'[,，\n]')).map((e) => e.trim()).where((e) => e.isNotEmpty).toList();

  static Uri endpoint(CloudTtsService s) {
    final b = base(s).replaceAll(RegExp(r'/+$'), '');
    return Uri.parse('$b/${s == CloudTtsService.mimo ? 'chat/completions' : 'audio/speech'}');
  }

  /// 組請求（測試也用）
  static http.Request request(CloudTtsService s, String voice, String text, {double speed = 1.0, String? instructions}) {
    final r = http.Request('POST', endpoint(s))..headers['Content-Type'] = 'application/json';
    final k = key(s);
    final instr = instructions ?? narration;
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
      r.body = jsonEncode({
        'model': openaiModel,
        'voice': voice,
        'input': text,
        'instructions': instr,
        'response_format': 'mp3',
        if ((speed - 1).abs() > 0.01) 'speed': double.parse(speed.clamp(0.25, 4.0).toStringAsFixed(2)),
      });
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

  static Future<(Uint8List, String)> synthesize(CloudTtsService s, String voice, String text,
      {double speed = 1.0, String? instructions}) async {
    if (!configured(s)) throw Exception(s == CloudTtsService.mimo ? '還沒設定 MiMo 金鑰' : '還沒設定 OpenAI 相容語音');
    final res = await http.Response.fromStream(
        await client.send(request(s, voice, text, speed: speed, instructions: instructions)).timeout(const Duration(seconds: 60)));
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
    return voice;
  }
}
