// 系統聲音與「個人聲音」（iOS 17 Personal Voice）。原生端見 ios_assets/PersonalVoiceBridge.swift。

import 'package:flutter/services.dart';

class SystemVoice {
  final String identifier, name, language;
  final int quality; // 1 一般、2 加強、3 高品質
  final bool personal;
  const SystemVoice(this.identifier, this.name, this.language, this.quality, this.personal);

  String get qualityLabel => switch (quality) { 3 => '高品質', 2 => '加強', _ => '' };
}

class SystemVoices {
  static const _ch = MethodChannel('yueduo/personal_voice');

  /// authorized / denied / notDetermined / unsupported
  static Future<String> status() async {
    try {
      return await _ch.invokeMethod<String>('status') ?? 'unsupported';
    } on MissingPluginException {
      return 'unsupported';
    } catch (_) {
      return 'unsupported';
    }
  }

  static Future<String> request() async {
    try {
      return await _ch.invokeMethod<String>('request') ?? 'unsupported';
    } catch (_) {
      return 'unsupported';
    }
  }

  /// 中文聲音與個人聲音（個人聲音排最前面）
  static Future<List<SystemVoice>> list() async {
    try {
      final raw = await _ch.invokeListMethod<Map>('voices') ?? const [];
      final out = [
        for (final m in raw)
          SystemVoice('${m['identifier']}', '${m['name']}', '${m['language']}', int.tryParse('${m['quality']}') ?? 1,
              '${m['personal']}' == '1')
      ].where((v) => v.personal || v.language.startsWith('zh') || v.language.startsWith('yue')).toList();
      out.sort((a, b) {
        if (a.personal != b.personal) return a.personal ? -1 : 1;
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
