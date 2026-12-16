// 需要書源自己處理（重組打亂的切片）的漫畫圖片：下載 → 交給書源的 process_page_image → 顯示。

import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import 'aidoku_manager.dart';
import 'runtime.dart';

/// 章節圖片行的第三欄：「P:{頁面 context JSON}」代表這張圖要交給書源處理
const aidokuProcessMark = 'P:';

/// 處理完的圖，記在記憶體（同一張圖來回翻頁不用重算）
final _processed = <String, Uint8List>{};
final _order = <String>[];

class AidokuProcessedImage extends ImageProvider<AidokuProcessedImage> {
  final String sourceId;
  final String url;
  final Map<String, String> headers;
  final Map<String, String>? context;
  const AidokuProcessedImage(this.sourceId, this.url, this.headers, this.context);

  @override
  Future<AidokuProcessedImage> obtainKey(ImageConfiguration configuration) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(AidokuProcessedImage key, ImageDecoderCallback decode) =>
      MultiFrameImageStreamCompleter(codec: _load(decode), scale: 1, debugLabel: url);

  Future<ui.Codec> _load(ImageDecoderCallback decode) async {
    final bytes = await processedBytes(sourceId, url, headers, context);
    return decode(await ui.ImmutableBuffer.fromUint8List(bytes));
  }

  @override
  bool operator ==(Object other) => other is AidokuProcessedImage && other.sourceId == sourceId && other.url == url;

  @override
  int get hashCode => Object.hash(sourceId, url);
}

/// 下載並交給書源處理，回傳圖檔位元組
Future<Uint8List> processedBytes(String sourceId, String url, Map<String, String> headers, Map<String, String>? context) async {
  final hit = _processed[url];
  if (hit != null) return hit;
  final req = {'User-Agent': AidokuRuntime.defaultUA, ...headers};
  final ua = VerifiedHosts.uaFor(url);
  if (ua != null) req['User-Agent'] = ua;
  final resp = await AidokuRuntime.client.get(Uri.parse(url), headers: req);
  if (resp.statusCode >= 400) throw Exception('圖片下載失敗（HTTP ${resp.statusCode}）');
  final rt = await AidokuManager.instance.runtime(sourceId);
  final out = await rt.processPageImage(resp.bodyBytes,
      code: resp.statusCode, headers: resp.headers, url: url, requestHeaders: req, context: context);
  _processed[url] = out;
  _order.add(url);
  if (_order.length > 30) _processed.remove(_order.removeAt(0));
  return out;
}

/// 解析章節圖片行的第三欄：不是處理標記回傳 null；是的話回傳 (頁面 context 或 null)
(Map<String, String>?,)? parseProcessMark(String field) {
  if (!field.startsWith(aidokuProcessMark)) return null;
  try {
    final j = jsonDecode(field.substring(aidokuProcessMark.length));
    if (j is Map) return (j.map((k, v) => MapEntry('$k', '$v')),);
  } catch (_) {}
  return (null,);
}
