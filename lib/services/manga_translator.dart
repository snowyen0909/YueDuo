// 漫畫即時翻譯引擎：
// 三層可插拔架構：
// 1. 辨識層：iOS 系統 Vision 離線 OCR（零模型下載、跑 Apple 神經引擎）或雲端 VLM 看圖直譯
// 2. 翻譯層：免 Key 免費翻譯（Google 公開端點）或自訂 OpenAI 相容 LLM（DeepSeek／Gemini／OpenAI／本機 Ollama）
// 3. 消字與嵌字層：從原圖採樣氣泡背景色＋智慧合併相鄰文字行＋磁碟快取＋背景整話預翻譯＋單本名詞表

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../store.dart';
import 'app_locale.dart';
import 'debug_log.dart';
import 'local_manga_models.dart';

/// 原始 OCR 辨識出的單行文字與標準化座標（0..1，左上角原點）
class RawOcrBox {
  final String text;
  final double x;
  final double y;
  final double w;
  final double h;

  const RawOcrBox({
    required this.text,
    required this.x,
    required this.y,
    required this.w,
    required this.h,
  });

  double get right => x + w;
  double get bottom => y + h;
  double get cx => x + w / 2;
  double get cy => y + h / 2;
}

/// 渲染就緒的單一翻譯氣泡區域
class MangaTextRegion {
  final double x;
  final double y;
  final double w;
  final double h;
  final String original;
  final String translated;
  final bool vertical;
  final int bgColor;
  final int fgColor;

  const MangaTextRegion({
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    required this.original,
    required this.translated,
    required this.vertical,
    required this.bgColor,
    required this.fgColor,
  });

  Map<String, dynamic> toJson() => {
        'x': x,
        'y': y,
        'w': w,
        'h': h,
        'o': original,
        't': translated,
        'v': vertical,
        'bg': bgColor,
        'fg': fgColor,
      };

  factory MangaTextRegion.fromJson(Map<String, dynamic> m) => MangaTextRegion(
        x: (m['x'] as num).toDouble(),
        y: (m['y'] as num).toDouble(),
        w: (m['w'] as num).toDouble(),
        h: (m['h'] as num).toDouble(),
        original: '${m['o'] ?? ''}',
        translated: '${m['t'] ?? ''}',
        vertical: m['v'] == true,
        bgColor: (m['bg'] as num?)?.toInt() ?? 0xFFFFFFFF,
        fgColor: (m['fg'] as num?)?.toInt() ?? 0xFF111111,
      );
}

class MangaPageTranslation {
  final List<MangaTextRegion> regions;
  final String targetLang;
  final String engine;
  final int timestamp;

  const MangaPageTranslation({
    required this.regions,
    required this.targetLang,
    required this.engine,
    required this.timestamp,
  });

  Map<String, dynamic> toJson() => {
        'regions': [for (final r in regions) r.toJson()],
        'targetLang': targetLang,
        'engine': engine,
        'ts': timestamp,
      };

  factory MangaPageTranslation.fromJson(Map<String, dynamic> m) => MangaPageTranslation(
        regions: [
          for (final e in (m['regions'] as List? ?? const []).whereType<Map>())
            MangaTextRegion.fromJson(Map<String, dynamic>.from(e)),
        ],
        targetLang: '${m['targetLang'] ?? ''}',
        engine: '${m['engine'] ?? ''}',
        timestamp: (m['ts'] as num?)?.toInt() ?? 0,
      );
}

/// 預設 LLM 範本
class LlmPreset {
  final String id;
  final String label;
  final String baseUrl;
  final String defaultModel;
  final String vlmModel;
  const LlmPreset(this.id, this.label, this.baseUrl, this.defaultModel, this.vlmModel);
}

const llmPresets = <LlmPreset>[
  LlmPreset('deepseek', 'DeepSeek', 'https://api.deepseek.com/v1', 'deepseek-chat', 'deepseek-chat'),
  LlmPreset('gemini', 'Gemini', 'https://generativelanguage.googleapis.com/v1beta/openai', 'gemini-2.5-flash', 'gemini-2.5-flash'),
  LlmPreset('openai', 'OpenAI', 'https://api.openai.com/v1', 'gpt-4o-mini', 'gpt-4o-mini'),
  LlmPreset('ollama', '本機 Ollama', 'http://192.168.1.100:11434/v1', 'qwen2.5:7b', 'qwen2.5vl:7b'),
  LlmPreset('custom', '自訂', '', '', ''),
];

/// 漫畫翻譯設定（存在 AppStore.settings，隨備份一起同步）
class MangaTranslateConfig {
  static AppStore get _s => AppStore.instance;

  /// 辨識模式：'manga_ocr'（可選下載日漫離線 ONNX）、'vision'（iOS 系統離線 OCR）、'vlm'（視覺模型看圖直譯）
  static String get ocrEngine {
    final v = _s.getS('mangaOcrEngine');
    if (v == 'vlm' || v == 'manga_ocr') return v;
    return 'vision';
  }

  /// 翻譯引擎（OCR 模式用）：'local_llm'（本機離線 GGUF）、'free'（免 Key 免費翻譯）、'llm'（自訂 OpenAI 相容 API）
  static String get translatorEngine {
    final v = _s.getS('mangaTransEngine');
    if (v == 'llm' || v == 'local_llm') return v;
    return 'free';
  }

  /// 來源語言：'auto' | 'ja' | 'ko' | 'en'
  static String get sourceLang {
    final v = _s.getS('mangaTransSrc');
    return const {'auto', 'ja', 'ko', 'en'}.contains(v) ? v : 'auto';
  }

  /// 目標語言：'auto'（跟隨 App 語言）| 'zh_Hant' | 'zh_Hans'
  static String get targetLangPref {
    final v = _s.getS('mangaTransDst');
    return (v == 'zh_Hant' || v == 'zh_Hans') ? v : 'auto';
  }

  static String get resolvedTargetLang {
    final p = targetLangPref;
    if (p == 'zh_Hant' || p == 'zh_Hans') return p;
    return AppLocale.isSimplified ? 'zh_Hans' : 'zh_Hant';
  }

  static String get llmPreset {
    final v = _s.getS('mangaLlmPreset');
    return v.isEmpty ? 'deepseek' : v;
  }

  static String get llmBaseUrl {
    final v = _s.getS('mangaLlmBaseUrl').trim();
    if (v.isNotEmpty) return v;
    return llmPresets.firstWhere((e) => e.id == llmPreset, orElse: () => llmPresets.first).baseUrl;
  }

  static String get llmApiKey => _s.getS('mangaLlmApiKey').trim();

  static String get llmModel {
    final v = _s.getS('mangaLlmModel').trim();
    if (v.isNotEmpty) return v;
    final p = llmPresets.firstWhere((e) => e.id == llmPreset, orElse: () => llmPresets.first);
    return ocrEngine == 'vlm' ? p.vlmModel : p.defaultModel;
  }

  static String get llmPrompt => _s.getS('mangaLlmPrompt').trim();

  static bool get autoPreload => _s.get<bool?>('mangaTransPreload') ?? true;

  static String get engineTag {
    if (ocrEngine == 'vlm') return 'vlm:$llmModel';
    final tTag = switch (translatorEngine) {
      'llm' => 'llm:$llmModel',
      'local_llm' => 'local:${LocalMangaModels.selectedLlmId}',
      _ => 'free',
    };
    return '$ocrEngine+$tTag';
  }

  static String summaryLabel() {
    if (ocrEngine == 'vlm') return 'VLM 看圖';
    final o = ocrEngine == 'manga_ocr' ? '日漫離線 OCR' : '系統 OCR';
    final t = switch (translatorEngine) {
      'local_llm' => '本機模型',
      'llm' => '自訂 AI',
      _ => 'Google 翻譯',
    };
    return '$o + $t';
  }
}

final _cjkRe = RegExp(r'[\u3040-\u30ff\u3400-\u9fff\uac00-\ud7af]');
final _jpKanaRe = RegExp(r'[\u3040-\u30ff]');
final _koRe = RegExp(r'[\uac00-\ud7af]');

/// 把 OCR 辨識出的零散文字行合併為同一個漫畫氣泡框：
/// - 日漫直排氣泡：合併水平相鄰且垂直重疊的直欄，按右→左順序拼接
/// - 橫排氣泡（英／韓／橫排日文）：合併垂直相鄰且水平重疊的橫行，按上→下順序拼接
List<({String text, double x, double y, double w, double h, bool vertical})> mergeOcrLines(
  List<RawOcrBox> raw, {
  String sourceLang = 'auto',
}) {
  final boxes = raw.where((b) => b.text.trim().isNotEmpty && b.w > 0.005 && b.h > 0.005).toList();
  if (boxes.isEmpty) return const [];

  bool isVerticalBox(RawOcrBox b) {
    if (_koRe.hasMatch(b.text)) return false;
    final hasCjk = _cjkRe.hasMatch(b.text);
    if (!hasCjk) return false;
    if (b.h > b.w * 1.35) return true;
    if (sourceLang == 'ja' && b.h >= b.w * 1.05 && b.text.runes.length >= 2) return true;
    return false;
  }

  final vert = [for (final b in boxes) isVerticalBox(b)];
  final parent = List<int>.generate(boxes.length, (i) => i);
  int find(int x) => parent[x] == x ? x : (parent[x] = find(parent[x]));
  void unite(int a, int b) {
    final ra = find(a), rb = find(b);
    if (ra != rb) parent[ra] = rb;
  }

  for (var i = 0; i < boxes.length; i++) {
    for (var j = i + 1; j < boxes.length; j++) {
      final a = boxes[i], b = boxes[j];
      final vA = vert[i], vB = vert[j];
      if (vA && vB) {
        // 直排：檢查垂直區間重疊度，以及水平間距是否夠近（同一氣泡相鄰直欄）
        final yOverlap = math.min(a.bottom, b.bottom) - math.max(a.y, b.y);
        final minH = math.min(a.h, b.h);
        final xGap = math.max(0.0, math.max(a.x - b.right, b.x - a.right));
        final maxW = math.max(a.w, b.w);
        if (yOverlap > -minH * 0.15 && xGap <= math.max(maxW * 1.35, 0.032)) {
          unite(i, j);
        }
      } else if (!vA && !vB) {
        // 橫排：檢查水平區間重疊度，以及垂直間距是否夠近（同一氣泡相鄰橫行）
        final xOverlap = math.min(a.right, b.right) - math.max(a.x, b.x);
        final minW = math.min(a.w, b.w);
        final yGap = math.max(0.0, math.max(a.y - b.bottom, b.y - a.bottom));
        final maxH = math.max(a.h, b.h);
        if (xOverlap > -minW * 0.12 && yGap <= math.max(maxH * 1.15, 0.025)) {
          unite(i, j);
        }
      } else {
        // 單字或短欄可能與旁邊同氣泡的直欄重疊／緊貼
        final xGap = math.max(0.0, math.max(a.x - b.right, b.x - a.right));
        final yGap = math.max(0.0, math.max(a.y - b.bottom, b.y - a.bottom));
        final charSz = math.min(math.min(a.w, a.h), math.min(b.w, b.h));
        if (xGap <= charSz * 0.8 && yGap <= charSz * 0.8) {
          unite(i, j);
        }
      }
    }
  }

  final groups = <int, List<int>>{};
  for (var i = 0; i < boxes.length; i++) {
    groups.putIfAbsent(find(i), () => []).add(i);
  }

  final out = <({String text, double x, double y, double w, double h, bool vertical})>[];
  for (final idxs in groups.values) {
    final vCount = idxs.where((i) => vert[i]).length;
    final groupVert = vCount * 2 >= idxs.length && idxs.any((i) => _cjkRe.hasMatch(boxes[i].text));
    if (groupVert) {
      // 日漫直排：右→左，再上→下
      idxs.sort((i, j) {
        final dx = boxes[j].cx - boxes[i].cx;
        if (dx.abs() > 0.008) return dx > 0 ? 1 : -1;
        return boxes[i].y.compareTo(boxes[j].y);
      });
    } else {
      // 橫排：上→下，再左→右
      idxs.sort((i, j) {
        final dy = boxes[i].cy - boxes[j].cy;
        final rowTol = math.min(boxes[i].h, boxes[j].h) * 0.5;
        if (dy.abs() > rowTol) return dy > 0 ? 1 : -1;
        return boxes[i].x.compareTo(boxes[j].x);
      });
    }
    var minX = 1.0, minY = 1.0, maxR = 0.0, maxB = 0.0;
    final parts = <String>[];
    for (final i in idxs) {
      final b = boxes[i];
      if (b.x < minX) minX = b.x;
      if (b.y < minY) minY = b.y;
      if (b.right > maxR) maxR = b.right;
      if (b.bottom > maxB) maxB = b.bottom;
      parts.add(b.text.trim());
    }
    final isCjkHeavy = parts.any((p) => _cjkRe.hasMatch(p) && !_koRe.hasMatch(p));
    final joined = parts.join(isCjkHeavy ? '' : ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    if (joined.isEmpty) continue;
    final gw = (maxR - minX).clamp(0.01, 1.0);
    final gh = (maxB - minY).clamp(0.01, 1.0);
    final renderVertical = groupVert && gh > gw * 1.15 && !_koRe.hasMatch(joined);
    out.add((text: joined, x: minX, y: minY, w: gw, h: gh, vertical: renderVertical));
  }

  // 頁面整體排序：右→左（偏日漫）或上→下，方便批次送翻譯維持對話語序
  final jpMode = sourceLang == 'ja' || out.any((g) => _jpKanaRe.hasMatch(g.text));
  out.sort((a, b) {
    final bandA = (a.y * 4).floor();
    final bandB = (b.y * 4).floor();
    if (bandA != bandB) return bandA.compareTo(bandB);
    return jpMode ? b.x.compareTo(a.x) : a.x.compareTo(b.x);
  });
  return out;
}

/// 從原圖 RGBA 像素採樣氣泡外緣底色（中位數，抗黑字筆畫干擾），並推算高對比文字顏色
(int bg, int fg) sampleBubbleColors(Uint8List rgba, int imgW, int imgH, double x, double y, double w, double h) {
  if (imgW <= 0 || imgH <= 0 || rgba.length < imgW * imgH * 4) {
    return (0xFFFFFFFF, 0xFF111111);
  }
  final px0 = ((x - 0.008).clamp(0.0, 1.0) * (imgW - 1)).round();
  final py0 = ((y - 0.008).clamp(0.0, 1.0) * (imgH - 1)).round();
  final px1 = ((x + w + 0.008).clamp(0.0, 1.0) * (imgW - 1)).round();
  final py1 = ((y + h + 0.008).clamp(0.0, 1.0) * (imgH - 1)).round();

  final rs = <int>[], gs = <int>[], bs = <int>[];
  void sample(int px, int py) {
    final cx = px.clamp(0, imgW - 1);
    final cy = py.clamp(0, imgH - 1);
    final off = (cy * imgW + cx) * 4;
    if (off + 3 >= rgba.length) return;
    rs.add(rgba[off]);
    gs.add(rgba[off + 1]);
    bs.add(rgba[off + 2]);
  }

  const steps = 6;
  for (var i = 0; i <= steps; i++) {
    final sx = px0 + ((px1 - px0) * i ~/ steps);
    final sy = py0 + ((py1 - py0) * i ~/ steps);
    sample(sx, py0);
    sample(sx, py1);
    sample(px0, sy);
    sample(px1, sy);
  }
  if (rs.isEmpty) return (0xFFFFFFFF, 0xFF111111);
  rs.sort();
  gs.sort();
  bs.sort();
  // 取第 70 百分位偏向氣泡亮底色（多數漫畫氣泡是白底黑字，避免外框黑線拉暗）
  final idx = (rs.length * 0.7).floor().clamp(0, rs.length - 1);
  var r = rs[idx], g = gs[idx], b = bs[idx];
  final lum = (0.299 * r + 0.587 * g + 0.114 * b) / 255.0;
  // 若幾乎接近純白（> 0.88），拉齊成乾淨白底，消字更無痕
  if (lum > 0.88 && (r - g).abs() < 18 && (g - b).abs() < 18) {
    r = 252;
    g = 252;
    b = 252;
  }
  final bg = (0xFF << 24) | (r << 16) | (g << 8) | b;
  final fg = lum >= 0.48 ? 0xFF111111 : 0xFFF7F7F7;
  return (bg, fg);
}

/// 批次文字翻譯（免費 Google 公開端點 / 自訂 OpenAI 相容 LLM）
class MangaTextTranslator {
  static http.Client client = http.Client();

  /// Google 翻譯（免 Key，使用 dict-chrome-ex /translate_a/t POST 批次端點）：
  /// 單次請求以多個 `q=` 欄位送出整頁氣泡，回傳嚴格 1:1 對應陣列，不靠分隔符、不錯位。
  static Future<List<String>> translateFree(
    List<String> texts, {
    required String sourceLang,
    required String targetLang,
  }) async {
    if (texts.isEmpty) return const [];
    final sl = sourceLang == 'auto' ? 'auto' : sourceLang;
    final tl = targetLang == 'zh_Hans' ? 'zh-CN' : 'zh-TW';

    // 分塊上限（避免單次請求過大失敗整頁）
    final chunks = <List<String>>[];
    var cur = <String>[];
    var chars = 0;
    for (final t in texts) {
      if (cur.isNotEmpty && (cur.length >= 64 || chars + t.length > 6000)) {
        chunks.add(cur);
        cur = <String>[];
        chars = 0;
      }
      cur.add(t);
      chars += t.length;
    }
    if (cur.isNotEmpty) chunks.add(cur);

    final out = <String>[];
    for (final chunk in chunks) {
      out.addAll(await _googleBatchChunk(chunk, sl: sl, tl: tl));
    }
    if (out.length != texts.length) {
      throw Exception('Google 翻譯回傳筆數不符（${out.length}/${texts.length}）');
    }
    return out;
  }

  static Future<List<String>> _googleBatchChunk(
    List<String> chunk, {
    required String sl,
    required String tl,
  }) async {
    final uri = Uri.https('translate.googleapis.com', '/translate_a/t', {
      'client': 'dict-chrome-ex',
      'sl': sl,
      'tl': tl,
    });
    final formBody = [for (final t in chunk) 'q=${Uri.encodeQueryComponent(t)}'].join('&');
    Object? lastErr;
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        final resp = await client
            .post(
              uri,
              headers: const {
                'Content-Type': 'application/x-www-form-urlencoded; charset=utf-8',
                'User-Agent': 'Mozilla/5.0',
              },
              body: formBody,
            )
            .timeout(const Duration(seconds: 25));
        if (resp.statusCode == 200) {
          final parsed = parseGoogleBatchResponse(utf8.decode(resp.bodyBytes), chunk.length);
          if (parsed != null) return parsed;
          throw const FormatException('Google 翻譯回傳格式不符');
        }
        lastErr = HttpException('Google 翻譯失敗：HTTP ${resp.statusCode}');
        if (resp.statusCode != 429 && resp.statusCode < 500) break;
      } catch (e) {
        lastErr = e;
      }
      if (attempt < 2) {
        await Future.delayed(Duration(milliseconds: 500 * (attempt + 1)));
      }
    }
    throw lastErr ?? Exception('Google 翻譯失敗');
  }

  /// 解析 Google `/translate_a/t` 回傳：支援 `["譯文1", ...]` 與 `[["譯文1","ja"], ...]` 兩種格式
  static List<String>? parseGoogleBatchResponse(String raw, int expected) {
    final decoded = jsonDecode(raw);
    if (decoded is! List) return null;
    // 單筆請求且 sl=auto 時可能回傳 [["譯文", "ja"]] 或 ["譯文", "ja"]
    if (expected == 1) {
      if (decoded.length == 1 && decoded[0] is String) return [(decoded[0] as String).trim()];
      if (decoded.length == 1 && decoded[0] is List && (decoded[0] as List).isNotEmpty && (decoded[0] as List)[0] is String) {
        return [((decoded[0] as List)[0] as String).trim()];
      }
      if (decoded.length == 2 && decoded[0] is String && decoded[1] is String) {
        return [(decoded[0] as String).trim()];
      }
      return null;
    }
    if (decoded.length != expected) return null;
    final out = <String>[];
    for (final item in decoded) {
      if (item is String) {
        out.add(item.trim());
      } else if (item is List && item.isNotEmpty && item[0] is String) {
        out.add((item[0] as String).trim());
      } else {
        return null;
      }
    }
    return out;
  }

  /// OpenAI 相容 LLM 批次翻譯（DeepSeek / Gemini / OpenAI / 本機 Ollama & SakuraLLM）
  static Future<List<String>> translateLlm(
    List<String> texts, {
    required String targetLang,
    String sourceLang = 'auto',
    Map<String, String> glossary = const {},
    String? baseUrl,
    String? apiKey,
    String? model,
    String? customPrompt,
  }) async {
    if (texts.isEmpty) return const [];
    final url = _chatEndpoint(baseUrl ?? MangaTranslateConfig.llmBaseUrl);
    final key = apiKey ?? MangaTranslateConfig.llmApiKey;
    final mdl = model ?? MangaTranslateConfig.llmModel;
    if (url.isEmpty || mdl.isEmpty) {
      throw Exception('請先到「漫畫翻譯設定」填寫 API 網址與模型名稱');
    }
    final langName = targetLang == 'zh_Hans' ? '简体中文' : '繁體中文（台灣常用口語）';
    final glossaryHint = glossary.isEmpty
        ? ''
        : '\n專有名詞對照（請嚴格遵守）：\n${glossary.entries.map((e) => '- ${e.key} => ${e.value}').join('\n')}';
    final extra = (customPrompt ?? MangaTranslateConfig.llmPrompt).trim();
    final sysPrompt = '你是專業漫畫翻譯。將輸入的 JSON 字串陣列逐項翻譯成自然流暢的$langName對白。'
        '僅回傳相同長度的 JSON 字串陣列（例如 ["譯文1","譯文2"]），不要解釋、不要加多餘說明。'
        '保留語氣與擬聲詞，若某項已是目標語言或僅為符號則原樣保留。$glossaryHint'
        '${extra.isNotEmpty ? '\n補充要求：$extra' : ''}';

    final headers = <String, String>{
      'Content-Type': 'application/json',
      if (key.isNotEmpty) 'Authorization': 'Bearer $key',
    };
    final body = jsonEncode({
      'model': mdl,
      'temperature': 0.2,
      'messages': [
        {'role': 'system', 'content': sysPrompt},
        {'role': 'user', 'content': jsonEncode(texts)},
      ],
    });
    final resp = await client.post(Uri.parse(url), headers: headers, body: body).timeout(const Duration(seconds: 45));
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      final snippet = utf8.decode(resp.bodyBytes, allowMalformed: true);
      throw HttpException('AI 翻譯失敗（HTTP ${resp.statusCode}）：${snippet.length > 160 ? snippet.substring(0, 160) : snippet}');
    }
    final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
    final content = '${decoded['choices']?[0]?['message']?['content'] ?? ''}'.trim();
    final list = _parseJsonStringList(content, texts.length);
    if (list != null) return list;
    throw Exception('AI 回傳格式無法解析：$content');
  }

  /// VLM 視覺模型看圖直譯：一次回傳所有對話氣泡座標（0..1000）與譯文
  static Future<List<({String text, double x, double y, double w, double h, bool vertical})>> translateVlm(
    Uint8List imageBytes, {
    required String targetLang,
    Map<String, String> glossary = const {},
    String mime = 'image/png',
    String? baseUrl,
    String? apiKey,
    String? model,
    String? customPrompt,
  }) async {
    final url = _chatEndpoint(baseUrl ?? MangaTranslateConfig.llmBaseUrl);
    final key = apiKey ?? MangaTranslateConfig.llmApiKey;
    final mdl = model ?? MangaTranslateConfig.llmModel;
    if (url.isEmpty || mdl.isEmpty) {
      throw Exception('請先到「漫畫翻譯設定」填寫視覺模型 API 網址與模型名稱');
    }
    final langName = targetLang == 'zh_Hans' ? '简体中文' : '繁體中文（台灣常用口語）';
    final glossaryHint = glossary.isEmpty
        ? ''
        : '\n專有名詞對照：${glossary.entries.map((e) => '${e.key}=${e.value}').join('、')}';
    final extra = (customPrompt ?? MangaTranslateConfig.llmPrompt).trim();
    final prompt = '請辨識這張漫畫圖片中的所有對話氣泡與文字，將其翻譯為自然流暢的$langName。'
        '僅輸出 JSON 陣列，格式為 [{"box":[ymin,xmin,ymax,xmax],"text":"譯文","vertical":true}]，'
        '其中 box 座標為 0 到 1000 的整數（左上為 0,0，右下為 1000,1000），vertical 表示原氣泡是否為直排。'
        '不要輸出任何多餘解釋。$glossaryHint${extra.isNotEmpty ? '\n$extra' : ''}';

    final b64 = base64Encode(imageBytes);
    final headers = <String, String>{
      'Content-Type': 'application/json',
      if (key.isNotEmpty) 'Authorization': 'Bearer $key',
    };
    final body = jsonEncode({
      'model': mdl,
      'temperature': 0.1,
      'messages': [
        {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': prompt},
            {
              'type': 'image_url',
              'image_url': {'url': 'data:$mime;base64,$b64'},
            },
          ],
        },
      ],
    });
    final resp = await client.post(Uri.parse(url), headers: headers, body: body).timeout(const Duration(seconds: 60));
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      final snippet = utf8.decode(resp.bodyBytes, allowMalformed: true);
      throw HttpException('VLM 翻譯失敗（HTTP ${resp.statusCode}）：${snippet.length > 160 ? snippet.substring(0, 160) : snippet}');
    }
    final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
    final content = '${decoded['choices']?[0]?['message']?['content'] ?? ''}'.trim();
    return parseVlmRegions(content);
  }

  /// 測試自訂 LLM API 連線
  static Future<String> testConnection({required String baseUrl, required String apiKey, required String model}) async {
    final res = await translateLlm(
      const ['こんにちは'],
      targetLang: MangaTranslateConfig.resolvedTargetLang,
      baseUrl: baseUrl,
      apiKey: apiKey,
      model: model,
    );
    return res.isNotEmpty ? res.first : 'OK';
  }

  static String _chatEndpoint(String base) {
    final b = base.trim().replaceAll(RegExp(r'/+$'), '');
    if (b.isEmpty) return '';
    if (b.endsWith('/chat/completions')) return b;
    return '$b/chat/completions';
  }

  static List<String>? _parseJsonStringList(String raw, int expected) {
    final stripped = raw.replaceFirst(RegExp(r'^```(?:json)?\s*'), '').replaceFirst(RegExp(r'\s*```$'), '').trim();
    final start = stripped.indexOf('[');
    final end = stripped.lastIndexOf(']');
    if (start >= 0 && end > start) {
      try {
        final decoded = jsonDecode(stripped.substring(start, end + 1));
        if (decoded is List && decoded.length == expected) {
          return [for (final e in decoded) '$e'.trim()];
        }
      } catch (_) {}
    }
    final lines = stripped
        .split('\n')
        .map((l) => l.replaceFirst(RegExp(r'^\s*\d+[\.\)）、]\s*'), '').trim())
        .where((l) => l.isNotEmpty)
        .toList();
    if (lines.length == expected) return lines;
    return null;
  }

  static List<({String text, double x, double y, double w, double h, bool vertical})> parseVlmRegions(String raw) {
    final stripped = raw.replaceFirst(RegExp(r'^```(?:json)?\s*'), '').replaceFirst(RegExp(r'\s*```$'), '').trim();
    final start = stripped.indexOf('[');
    final end = stripped.lastIndexOf(']');
    if (start < 0 || end <= start) return const [];
    final decoded = jsonDecode(stripped.substring(start, end + 1));
    if (decoded is! List) return const [];
    final out = <({String text, double x, double y, double w, double h, bool vertical})>[];
    for (final item in decoded.whereType<Map>()) {
      final text = '${item['text'] ?? ''}'.trim();
      final box = item['box'];
      if (text.isEmpty || box is! List || box.length < 4) continue;
      final y0 = ((box[0] as num).toDouble() / 1000.0).clamp(0.0, 1.0);
      final x0 = ((box[1] as num).toDouble() / 1000.0).clamp(0.0, 1.0);
      final y1 = ((box[2] as num).toDouble() / 1000.0).clamp(0.0, 1.0);
      final x1 = ((box[3] as num).toDouble() / 1000.0).clamp(0.0, 1.0);
      final w = (x1 - x0).clamp(0.01, 1.0);
      final h = (y1 - y0).clamp(0.01, 1.0);
      final vertical = item['vertical'] == true || (h > w * 1.4);
      out.add((text: text, x: x0, y: y0, w: w, h: h, vertical: vertical));
    }
    return out;
  }
}

/// 漫畫即時翻譯總控服務（記憶體＋磁碟快取、防重複請求、整話預翻譯、名詞表）
class MangaTranslationService extends ChangeNotifier {
  MangaTranslationService._();
  static final instance = MangaTranslationService._();

  static const _ocrChannel = MethodChannel('yueduo/manga_ocr');

  /// 測試或自訂 OCR 引擎注入點（預設呼叫 iOS Vision 原生通道）
  Future<List<RawOcrBox>> Function(Uint8List pngBytes, String lang)? ocrOverride;

  final _mem = <String, MangaPageTranslation>{};
  final _inflight = <String, Future<MangaPageTranslation>>{};
  final _errors = <String, String>{};
  final ValueNotifier<(int done, int total)?> chapterProgress = ValueNotifier(null);
  int _chapterJobId = 0;

  String cacheKey(String bookUrl, String pageUrl) {
    final target = MangaTranslateConfig.resolvedTargetLang;
    final tag = MangaTranslateConfig.engineTag;
    return md5.convert(utf8.encode('$bookUrl|$pageUrl|$target|$tag')).toString();
  }

  MangaPageTranslation? peek(String bookUrl, String pageUrl) => _mem[cacheKey(bookUrl, pageUrl)];
  bool isTranslating(String bookUrl, String pageUrl) => _inflight.containsKey(cacheKey(bookUrl, pageUrl));
  String? lastError(String bookUrl, String pageUrl) => _errors[cacheKey(bookUrl, pageUrl)];

  static Future<Directory> _cacheDir() async {
    final d = Directory('${(await getTemporaryDirectory()).path}/manga_translations');
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  Future<MangaPageTranslation?> _readDisk(String key) async {
    try {
      final f = File('${(await _cacheDir()).path}/$key.json');
      if (!await f.exists()) return null;
      final m = jsonDecode(await f.readAsString());
      if (m is Map<String, dynamic>) return MangaPageTranslation.fromJson(m);
    } catch (_) {}
    return null;
  }

  Future<void> _writeDisk(String key, MangaPageTranslation data) async {
    try {
      final f = File('${(await _cacheDir()).path}/$key.json');
      await f.writeAsString(jsonEncode(data.toJson()));
    } catch (_) {}
  }

  Future<void> clearCache() async {
    _mem.clear();
    _errors.clear();
    try {
      final d = await _cacheDir();
      if (await d.exists()) await d.delete(recursive: true);
    } catch (_) {}
    notifyListeners();
  }

  Future<int> cacheSizeBytes() async {
    try {
      final d = await _cacheDir();
      if (!await d.exists()) return 0;
      var sum = 0;
      await for (final e in d.list()) {
        if (e is File) sum += await e.length();
      }
      return sum;
    } catch (_) {
      return 0;
    }
  }

  /// 單本漫畫名詞表（存在 AppStore.settings['mangaGlossaries']）
  Map<String, String> glossaryOf(String bookUrl) {
    final all = AppStore.instance.get<Map?>('mangaGlossaries');
    final sub = all?[bookUrl];
    if (sub is! Map) return const {};
    return {for (final e in sub.entries) '${e.key}': '${e.value}'};
  }

  Future<void> saveGlossary(String bookUrl, Map<String, String> map) async {
    final raw = AppStore.instance.get<Map?>('mangaGlossaries');
    final next = <String, dynamic>{if (raw != null) ...Map<String, dynamic>.from(raw)};
    if (map.isEmpty) {
      next.remove(bookUrl);
    } else {
      next[bookUrl] = Map<String, String>.from(map);
    }
    await AppStore.instance.set('mangaGlossaries', next);
    notifyListeners();
  }

  /// 從 Flutter 的 ImageProvider 直接取得已解碼（含 Aidoku 重組完成）的 ui.Image
  static Future<ui.Image> resolveUiImage(ImageProvider provider) {
    final c = Completer<ui.Image>();
    final stream = provider.resolve(ImageConfiguration.empty);
    late ImageStreamListener listener;
    listener = ImageStreamListener(
      (info, _) {
        stream.removeListener(listener);
        if (!c.isCompleted) c.complete(info.image.clone());
      },
      onError: (e, st) {
        stream.removeListener(listener);
        if (!c.isCompleted) c.completeError(e, st);
      },
    );
    stream.addListener(listener);
    return c.future.timeout(const Duration(seconds: 25), onTimeout: () {
      stream.removeListener(listener);
      throw TimeoutException('等待漫畫圖片載入逾時');
    });
  }

  /// 將 ui.Image 等比例縮小至最長邊 <= maxSide（加速 OCR 與節省 VLM 流量）並編碼為 PNG
  static Future<Uint8List> _encodeScaledPng(ui.Image image, {int maxSide = 1600}) async {
    final w = image.width, h = image.height;
    final longest = math.max(w, h);
    ui.Image target = image;
    var owned = false;
    if (longest > maxSide) {
      final scale = maxSide / longest;
      final nw = (w * scale).round().clamp(1, maxSide);
      final nh = (h * scale).round().clamp(1, maxSide);
      final rec = ui.PictureRecorder();
      final canvas = Canvas(rec);
      canvas.drawImageRect(
        image,
        Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
        Rect.fromLTWH(0, 0, nw.toDouble(), nh.toDouble()),
        Paint()..filterQuality = FilterQuality.medium,
      );
      final pic = rec.endRecording();
      target = await pic.toImage(nw, nh);
      pic.dispose();
      owned = true;
    }
    try {
      final bd = await target.toByteData(format: ui.ImageByteFormat.png);
      if (bd == null) throw Exception('無法編碼圖片');
      return bd.buffer.asUint8List(bd.offsetInBytes, bd.lengthInBytes);
    } finally {
      if (owned) target.dispose();
    }
  }

  Future<List<RawOcrBox>> _runVisionOcr(Uint8List pngBytes, String lang) async {
    if (ocrOverride != null) return ocrOverride!(pngBytes, lang);
    try {
      final raw = await _ocrChannel.invokeMethod<List<dynamic>>('recognize', {
        'bytes': pngBytes,
        'lang': lang,
      });
      if (raw == null) return const [];
      return [
        for (final e in raw.whereType<Map>())
          RawOcrBox(
            text: '${e['text'] ?? ''}',
            x: (e['x'] as num).toDouble(),
            y: (e['y'] as num).toDouble(),
            w: (e['w'] as num).toDouble(),
            h: (e['h'] as num).toDouble(),
          ),
      ];
    } on MissingPluginException {
      throw Exception('此裝置不支援 iOS 系統離線 OCR，請在「漫畫翻譯設定」改用視覺模型（VLM）');
    }
  }

  /// 翻譯單頁漫畫（支援記憶體與磁碟快取、並發去重）
  Future<MangaPageTranslation> translatePage({
    required String bookUrl,
    required String pageUrl,
    required ImageProvider provider,
    bool force = false,
  }) {
    final key = cacheKey(bookUrl, pageUrl);
    if (!force && _mem.containsKey(key)) return Future.value(_mem[key]!);
    if (!force && _inflight.containsKey(key)) return _inflight[key]!;

    final fut = _doTranslate(key, bookUrl, pageUrl, provider, force: force);
    _inflight[key] = fut;
    _errors.remove(key);
    notifyListeners();
    fut.whenComplete(() {
      _inflight.remove(key);
      notifyListeners();
    });
    return fut;
  }

  Future<MangaPageTranslation> _doTranslate(
    String key,
    String bookUrl,
    String pageUrl,
    ImageProvider provider, {
    required bool force,
  }) async {
    if (!force) {
      final disk = await _readDisk(key);
      if (disk != null) {
        _mem[key] = disk;
        return disk;
      }
    }

    ui.Image? image;
    try {
      image = await resolveUiImage(provider);
      final rgbaBd = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final rgba = rgbaBd?.buffer.asUint8List(rgbaBd.offsetInBytes, rgbaBd.lengthInBytes) ?? Uint8List(0);
      final imgW = image.width, imgH = image.height;
      final targetLang = MangaTranslateConfig.resolvedTargetLang;
      final glossary = glossaryOf(bookUrl);
      final regions = <MangaTextRegion>[];

      if (MangaTranslateConfig.ocrEngine == 'vlm') {
        final png = await _encodeScaledPng(image, maxSide: 1400);
        final vlmBoxes = await MangaTextTranslator.translateVlm(
          png,
          targetLang: targetLang,
          glossary: glossary,
        );
        for (final b in vlmBoxes) {
          final (bg, fg) = sampleBubbleColors(rgba, imgW, imgH, b.x, b.y, b.w, b.h);
          regions.add(MangaTextRegion(
            x: b.x,
            y: b.y,
            w: b.w,
            h: b.h,
            original: '',
            translated: b.text,
            vertical: b.vertical,
            bgColor: bg,
            fgColor: fg,
          ));
        }
      } else {
        final srcLang = MangaTranslateConfig.sourceLang;
        final List<({String text, double x, double y, double w, double h, bool vertical})> merged;
        if (MangaTranslateConfig.ocrEngine == 'manga_ocr') {
          merged = await LocalMangaModels.instance.runOfflineMangaOcr(rgba, imgW, imgH);
        } else {
          final png = await _encodeScaledPng(image, maxSide: 1600);
          final rawBoxes = await _runVisionOcr(png, srcLang);
          merged = mergeOcrLines(rawBoxes, sourceLang: srcLang);
        }
        if (merged.isNotEmpty) {
          final texts = [for (final m in merged) m.text];
          final translated = switch (MangaTranslateConfig.translatorEngine) {
            'local_llm' => await LocalMangaModels.instance.translateLocalLlm(
                texts,
                targetLang: targetLang,
                glossary: glossary,
              ),
            'llm' => await MangaTextTranslator.translateLlm(
                texts,
                targetLang: targetLang,
                sourceLang: srcLang,
                glossary: glossary,
              ),
            _ => await MangaTextTranslator.translateFree(
                texts,
                sourceLang: srcLang,
                targetLang: targetLang,
              ),
          };
          for (var i = 0; i < merged.length; i++) {
            final m = merged[i];
            final t = i < translated.length && translated[i].isNotEmpty ? translated[i] : m.text;
            final (bg, fg) = sampleBubbleColors(rgba, imgW, imgH, m.x, m.y, m.w, m.h);
            regions.add(MangaTextRegion(
              x: m.x,
              y: m.y,
              w: m.w,
              h: m.h,
              original: m.text,
              translated: t,
              vertical: m.vertical,
              bgColor: bg,
              fgColor: fg,
            ));
          }
        }
      }

      final result = MangaPageTranslation(
        regions: regions,
        targetLang: targetLang,
        engine: MangaTranslateConfig.engineTag,
        timestamp: DateTime.now().millisecondsSinceEpoch,
      );
      _mem[key] = result;
      await _writeDisk(key, result);
      DebugLog.add('漫譯', '完成 ${regions.length} 個氣泡（${MangaTranslateConfig.engineTag}）');
      return result;
    } catch (e) {
      final msg = '$e'.replaceFirst('Exception: ', '');
      _errors[key] = msg;
      DebugLog.add('漫譯', '失敗：$msg');
      rethrow;
    } finally {
      image?.dispose();
    }
  }

  /// 整話背景預翻譯（逐頁依序執行，避免記憶體與 API 突刺）
  Future<void> translateChapter({
    required String bookUrl,
    required List<(String url, ImageProvider provider)> pages,
  }) async {
    if (pages.isEmpty) return;
    final id = ++_chapterJobId;
    chapterProgress.value = (0, pages.length);
    var done = 0;
    for (final (url, provider) in pages) {
      if (_chapterJobId != id) break;
      try {
        await translatePage(bookUrl: bookUrl, pageUrl: url, provider: provider);
      } catch (_) {}
      done++;
      if (_chapterJobId == id) chapterProgress.value = (done, pages.length);
    }
    if (_chapterJobId == id) chapterProgress.value = null;
  }

  void cancelChapter() {
    _chapterJobId++;
    chapterProgress.value = null;
  }
}
