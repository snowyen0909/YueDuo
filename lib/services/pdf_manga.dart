// 透過 iOS PDFKit 或 Android PdfRenderer 逐頁渲染成圖片，讓 PDF 可直接使用漫畫閱讀器
//（上下捲動／滑動／3D 仿真翻頁／iPad 雙頁並排／漫畫即時翻譯）。

import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';

import '../store.dart';

/// 記錄每本 PDF 偏好用「漫畫模式」還是「文件模式」開啟
class PdfModeStore {
  static const _key = 'pdfMangaMode';

  static bool isMangaMode(String bookUrl) {
    final map = AppStore.instance.get<Map?>(_key);
    return map?[bookUrl] == true;
  }

  static Future<void> setMangaMode(String bookUrl, bool manga) async {
    final raw = AppStore.instance.get<Map?>(_key);
    final next = <String, dynamic>{if (raw != null) ...Map<String, dynamic>.from(raw)};
    next[bookUrl] = manga;
    await AppStore.instance.set(_key, next);
  }
}

/// 呼叫平台原生 PDF 引擎取得頁數與渲染單頁影像
class PdfRenderService {
  static const _channel = MethodChannel('yueduo/pdf_render');

  /// 測試注入點
  static Future<int> Function(String path)? pageCountOverride;
  static Future<Uint8List> Function(String path, int page, int maxWidth)? renderPageOverride;

  static Future<int> pageCount(String path) async {
    if (pageCountOverride != null) return pageCountOverride!(path);
    try {
      return await _channel.invokeMethod<int>('pageCount', {'path': path}) ?? 0;
    } on MissingPluginException {
      throw Exception('此平台不支援 PDF 漫畫模式渲染，請改用文件模式檢視');
    }
  }

  static Future<Uint8List> renderPage(String path, int page, {int maxWidth = 1600}) async {
    if (renderPageOverride != null) return renderPageOverride!(path, page, maxWidth);
    try {
      final bytes = await _channel.invokeMethod<Uint8List>('renderPage', {
        'path': path,
        'page': page,
        'maxWidth': maxWidth,
      });
      if (bytes == null || bytes.isEmpty) throw Exception('PDF 第 ${page + 1} 頁渲染失敗');
      return bytes;
    } on MissingPluginException {
      throw Exception('此平台不支援 PDF 漫畫模式渲染');
    }
  }
}

/// 將 PDF 單頁包裝成 Flutter ImageProvider，完整相容 Image、CurlPager 與漫畫翻譯覆蓋層
class PdfPageImage extends ImageProvider<PdfPageImage> {
  final String path;
  final int page;
  final int maxWidth;

  const PdfPageImage(this.path, this.page, {this.maxWidth = 1600});

  /// 解析 `pdfpage:<path>#<page>` 格式網址
  static (String path, int page)? parseUrl(String url) {
    if (!url.startsWith('pdfpage:')) return null;
    final body = url.substring(8);
    final hash = body.lastIndexOf('#');
    if (hash <= 0) return null;
    final p = int.tryParse(body.substring(hash + 1));
    if (p == null || p < 0) return null;
    return (body.substring(0, hash), p);
  }

  static String buildUrl(String path, int page) => 'pdfpage:$path#$page';

  @override
  Future<PdfPageImage> obtainKey(ImageConfiguration configuration) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(PdfPageImage key, ImageDecoderCallback decode) =>
      MultiFrameImageStreamCompleter(codec: _load(decode), scale: 1.0);

  Future<ui.Codec> _load(ImageDecoderCallback decode) async {
    final bytes = await PdfRenderService.renderPage(path, page, maxWidth: maxWidth);
    final buf = await ui.ImmutableBuffer.fromUint8List(bytes);
    return decode(buf);
  }

  @override
  bool operator ==(Object other) =>
      other is PdfPageImage && other.path == path && other.page == page && other.maxWidth == maxWidth;

  @override
  int get hashCode => Object.hash(path, page, maxWidth);
}
