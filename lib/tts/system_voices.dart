// 系統離線語音清單（iOS 內建聲音，不含 Personal Voice）。原生端見 ios_assets/VoiceCloneBridge.swift。

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';

class SystemVoice {
  final String identifier, name, language;
  final int quality; // 1 一般、2 加強、3 高品質
  const SystemVoice(this.identifier, this.name, this.language, this.quality);

  String get qualityLabel => switch (quality) { 3 => '高品質', 2 => '加強', _ => '' };
}

class SystemVoices {
  static const _ch = MethodChannel('yueduo/system_voices');

  /// 這台裝置的中文系統聲音
  static Future<List<SystemVoice>> list() async {
    try {
      final List raw;
      if (Platform.isAndroid) {
        final voices = await FlutterTts().getVoices as List;
        raw = [
          for (final v in voices.whereType<Map>())
            if (v['network_required'] != '1' && v['name'] != null && v['locale'] != null)
              {'name': v['name'], 'identifier': '${v['locale']}|${v['name']}', 'language': v['locale']},
        ];
      } else {
        raw = await _ch.invokeListMethod<Map>('voices') ?? const [];
      }
      final out = [
        for (final m in raw)
          SystemVoice('${m['identifier']}', '${m['name']}', '${m['language']}', int.tryParse('${m['quality']}') ?? 1)
      ].where((v) => v.language.startsWith('zh') || v.language.startsWith('yue')).toList();
      out.sort((a, b) {
        final l = a.language.compareTo(b.language);
        if (l != 0) return l;
        return b.quality.compareTo(a.quality);
      });
      return out;
    } catch (_) {
      return const [];
    }
  }
}
