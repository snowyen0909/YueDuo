// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// 朗讀引擎（Legado 的 httpTTS 格式）：匯入 JSON，依 url 規則把句子送去伺服器合成。
//
// 參考並移植 Yuedu-reader（MPL-2.0，© CHANG-JUI-LIN 與貢獻者）的作法：
//   Modules/Core/TTS/ImportedTTSSource.swift、TTSSourceImport.swift（格式、匯入合併）
//   Modules/Core/TTS/TTSAudioProvider.swift（speakSpeed 對應、文字回應判斷、音訊格式辨識、concurrentRate）
// https://github.com/CHANG-JUI-LIN/Yuedu-reader

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../engine/analyze_url.dart';
import '../engine/js_engine.dart';
import '../engine/kv_store.dart';
import '../models/book_source.dart';
import '../services/debug_log.dart';
import 'tts_delivery.dart';

class HttpTtsSource {
  final Map<String, dynamic> raw;
  HttpTtsSource(this.raw);

  String get id => '${raw['id'] ?? ''}'.trim().isEmpty ? '$name|$url' : '${raw['id']}'.trim();
  String get name => '${raw['name'] ?? ''}'.trim().isEmpty ? 'TTS' : '${raw['name']}'.trim();
  String get url => '${raw['url'] ?? ''}'.trim();
  String? get jsLib => _s('jsLib');
  String? get contentType => _s('contentType');
  String? get concurrentRate => _s('concurrentRate');
  String? get loginCheckJs => _s('loginCheckJs');
  bool get hasLogin => (_s('loginUrl') ?? '').isNotEmpty || (_s('loginUi') ?? '').isNotEmpty;
  int get lastUpdateTime => (raw['lastUpdateTime'] as num?)?.toInt() ?? 0;

  String? _s(String k) {
    final v = raw[k];
    if (v == null) return null;
    final t = '$v'.trim();
    return t.isEmpty ? null : t;
  }

  /// header 可能是 JSON 字串或物件
  String get headerJson {
    final h = raw['header'];
    if (h == null) return '';
    if (h is String) return h;
    return jsonEncode(h);
  }

  /// 給 JS 引擎用的書源外殼：jsLib、header、登入資訊都掛在這個「書源」上
  BookSource get asSource => BookSource({
        'bookSourceUrl': 'httptts://$id',
        'bookSourceName': name,
        if (jsLib != null) 'jsLib': jsLib,
        if (headerJson.isNotEmpty) 'header': headerJson,
        if (raw['loginUrl'] != null) 'loginUrl': raw['loginUrl'],
        if (raw['loginUi'] != null) 'loginUi': raw['loginUi'],
        if (concurrentRate != null) 'concurrentRate': concurrentRate,
      });

  Map<String, dynamic> toJson() => raw;
}

/// 匯入的朗讀引擎清單
class HttpTtsStore extends ChangeNotifier {
  HttpTtsStore._();
  static final instance = HttpTtsStore._();

  static const _key = 'httpTtsSources';
  List<HttpTtsSource>? _list;

  List<HttpTtsSource> get sources {
    if (_list != null) return _list!;
    try {
      final v = jsonDecode(KvStore.instance.get(_key) ?? '[]');
      _list = [for (final e in v as List) if (e is Map) HttpTtsSource(Map<String, dynamic>.from(e))];
    } catch (_) {
      _list = [];
    }
    return _list!;
  }

  HttpTtsSource? byId(String id) => sources.where((s) => s.id == id).firstOrNull;

  void _save() {
    KvStore.instance.put(_key, jsonEncode([for (final s in sources) s.raw]));
    notifyListeners();
  }

  /// 解析 JSON：單一物件、陣列、或一行一個物件
  static List<HttpTtsSource> parse(String text) {
    final t = text.trim();
    final items = <Map<String, dynamic>>[];
    void take(dynamic v) {
      if (v is Map && v['url'] != null && '${v['url']}'.trim().isNotEmpty) items.add(Map<String, dynamic>.from(v));
      if (v is List) v.forEach(take);
    }

    try {
      take(jsonDecode(t));
    } catch (_) {
      for (final line in t.split('\n')) {
        try {
          take(jsonDecode(line.trim()));
        } catch (_) {}
      }
    }
    return [for (final m in items) HttpTtsSource(m)];
  }

  /// 匯入：同一個 url 規則視為同一個引擎（覆蓋更新），其餘加入；回傳匯入數
  int import(List<HttpTtsSource> incoming) {
    final list = [...sources];
    for (final s in incoming) {
      final i = list.indexWhere((x) => x.url == s.url || x.id == s.id);
      if (i >= 0) {
        list[i] = s;
      } else {
        list.add(s);
      }
    }
    list.sort((a, b) => a.name.compareTo(b.name));
    _list = list;
    _save();
    return incoming.length;
  }

  void remove(String id) {
    _list = sources.where((s) => s.id != id).toList();
    _save();
  }
}

/// 依 concurrentRate 限制請求頻率：`次數/毫秒`（例如 1/1000），或單一數字＝每次間隔毫秒
class _RateGate {
  static final _last = <String, List<DateTime>>{};
  static final _chain = <String, Future<void>>{};

  static Future<T> run<T>(String key, String? rate, Future<T> Function() f) {
    final r = (rate ?? '').trim();
    if (r.isEmpty || r == '0') return f();
    int count = 1, window;
    if (r.contains('/')) {
      count = int.tryParse(r.split('/').first.trim()) ?? 1;
      window = int.tryParse(r.split('/').last.trim()) ?? 0;
    } else {
      window = int.tryParse(r) ?? 0;
    }
    if (window <= 0 || count <= 0) return f();
    final prev = _chain[key] ?? Future.value();
    final done = Completer<void>();
    _chain[key] = done.future;
    return prev.then((_) async {
      final hist = _last.putIfAbsent(key, () => []);
      final now = DateTime.now();
      hist.removeWhere((t) => now.difference(t).inMilliseconds >= window);
      if (hist.length >= count) {
        final wait = window - now.difference(hist.first).inMilliseconds;
        if (wait > 0) await Future<void>.delayed(Duration(milliseconds: wait));
        hist.removeAt(0);
      }
      hist.add(DateTime.now());
      done.complete();
      return f();
    }, onError: (_) {
      done.complete();
      return f();
    });
  }
}

class HttpTts {
  /// Legado 的 speakSpeed：語速滑桿＋5，10＝1.0 倍、每單位 0.1 倍（範圍 0～50）
  static int legadoSpeed(double multiplier) => (multiplier * 10).round().clamp(0, 50);

  /// 看起來是文字（錯誤訊息、額度用完的網頁）不是音訊
  static bool looksLikeText(Uint8List data, String contentType) {
    final ct = contentType.toLowerCase();
    if (ct.contains('json') || ct.startsWith('text/')) return true;
    final head = utf8.decode(data.take(64).toList(), allowMalformed: true).trimLeft();
    return head.startsWith('{') || head.startsWith('[') || head.startsWith('<');
  }

  /// 依檔頭判斷音訊格式（決定暫存檔副檔名）；認不出來回傳空字串
  static String audioExt(Uint8List b) {
    bool at(int i, List<int> sig) => b.length >= i + sig.length && [for (var k = 0; k < sig.length; k++) b[i + k] == sig[k]].every((x) => x);
    if (at(0, [0x49, 0x44, 0x33]) || (b.length > 1 && b[0] == 0xFF && (b[1] & 0xE0) == 0xE0)) {
      // ID3 或 MPEG 幀同步；AAC ADTS 也是 0xFFF
      if (b.length > 1 && b[0] == 0xFF && (b[1] & 0xF6) == 0xF0) return 'aac';
      return 'mp3';
    }
    if (at(0, [0x52, 0x49, 0x46, 0x46]) && at(8, [0x57, 0x41, 0x56, 0x45])) return 'wav';
    if (at(0, [0x4F, 0x67, 0x67, 0x53])) return 'ogg';
    if (at(0, [0x66, 0x4C, 0x61, 0x43])) return 'flac';
    if (at(4, [0x66, 0x74, 0x79, 0x70])) return 'm4a';
    return '';
  }

  /// 合成一句：回傳（音訊, 副檔名）；同時注入 {{emotion}}／{{emotionDesc}}／{{emotionIntensity}}／{{instruct}}／{{speaker}}
  static Future<(Uint8List, String)> synthesize(
    HttpTtsSource src,
    String text,
    double multiplier, {
    TtsDelivery? delivery,
  }) async {
    final source = src.asSource;
    final speed = legadoSpeed(multiplier);
    final req = await JsEngine.run(() => AnalyzeUrl(
          src.url,
          source: source,
          headers: source.headers,
          jsVars: {
            'speakText': text,
            'speakSpeed': speed,
            'emotion': delivery?.emotion.name ?? 'neutral',
            'emotionDesc': delivery?.emotionDescription ?? '平靜自然',
            'emotionIntensity': delivery?.intensity ?? 2,
            'instruct': delivery?.instruct ?? '',
            'speaker': delivery?.speaker ?? '',
          },
        ));
    final (data, ct, code) = await _RateGate.run(src.id, src.concurrentRate, () => req.getBytes());
    if (code >= 400) throw Exception('朗讀引擎回應 HTTP $code');
    if (data.isEmpty) throw Exception('朗讀引擎回傳空的內容');
    var audio = data;
    if (looksLikeText(data, ct)) {
      // 有些引擎回 JSON／文字，交給 loginCheckJs 取出音訊（回傳 base64 或網址）
      final check = src.loginCheckJs;
      final body = utf8.decode(data, allowMalformed: true);
      final extracted = check == null ? null : await _extract(src, check, body, code);
      if (extracted == null) {
        DebugLog.add('朗讀引擎', '${src.name} 回傳文字：${body.length > 120 ? body.substring(0, 120) : body}');
        throw Exception('朗讀引擎回傳的不是音訊');
      }
      audio = extracted;
    }
    final ext = audioExt(audio);
    if (ext.isEmpty) throw Exception('認不出朗讀引擎的音訊格式');
    return (audio, ext);
  }

  static Future<Uint8List?> _extract(HttpTtsSource src, String js, String body, int code) async {
    try {
      final wrapped = '''
(function(){
  var __b = ${jsonEncode(body)};
  var result = { code: function(){ return $code; }, body: function(){ return { string: function(){ return __b; } }; } };
  result.body.string = function(){ return __b; };
  return (function(){ $js })();
})()''';
      final v = await JsEngine.run(() => JsEngine.instance.eval(wrapped, source: src.asSource));
      if (v is! String || v.trim().isEmpty) return null;
      final s = v.trim();
      if (s.startsWith('http')) {
        final (d, _, c) = await AnalyzeUrl(s, source: src.asSource).getBytes();
        return c < 400 && d.isNotEmpty ? d : null;
      }
      final raw = s.contains(',') && s.startsWith('data:') ? s.substring(s.indexOf(',') + 1) : s;
      final bytes = base64.decode(raw.replaceAll(RegExp(r'\s'), ''));
      return bytes.isEmpty ? null : Uint8List.fromList(bytes);
    } catch (e) {
      DebugLog.add('朗讀引擎', 'loginCheckJs 失敗：$e');
      return null;
    }
  }
}
