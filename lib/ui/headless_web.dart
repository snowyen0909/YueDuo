// 書源網址選項 webView：在背景用 WebView 載入網頁（會執行網頁的 JS）。
// - 沒有 sourceRegex：等頁面載完，回傳 webJs 的結果（預設整頁 HTML）
// - 有 sourceRegex：回傳網頁載入的第一個符合的資源網址（閱讀用來抓音訊、影片的真實網址）

import 'dart:async';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../services/debug_log.dart';

Future<String?> loadInWebView(String url, Map<String, String> headers,
    {String? webJs, String? sourceRegex, Duration timeout = const Duration(seconds: 25)}) async {
  RegExp? re;
  if (sourceRegex != null && sourceRegex.trim().isNotEmpty) {
    try {
      re = RegExp(sourceRegex.trim(), dotAll: true);
    } catch (_) {}
  }
  final done = Completer<String?>();
  void finish(String? v, String why) {
    if (done.isCompleted) return;
    DebugLog.add('WebView', '$why：${v == null ? '（無）' : (v.length > 120 ? '${v.substring(0, 120)}…' : v)}');
    done.complete(v);
  }

  // 從頁面上找符合的網址：<audio>/<video>/<source>、效能紀錄裡的資源、HTML 內文
  const scan = '''(function(){var a=[];
    document.querySelectorAll('audio,video,source,iframe,embed').forEach(function(e){a.push(e.currentSrc||'');a.push(e.src||'');});
    try{performance.getEntriesByType('resource').forEach(function(e){a.push(e.name);});}catch(e){}
    var h=document.documentElement.outerHTML;var m=h.match(/https?:\\/\\/[^"'\\s<>]+/g);if(m)a=a.concat(m);
    return a.join('\\n');})()''';

  final ua = headers.entries.where((e) => e.key.toLowerCase() == 'user-agent').map((e) => e.value).firstOrNull;
  Timer? poll;
  HeadlessInAppWebView? view;
  DebugLog.add('WebView', '載入 $url${re != null ? '（尋找 ${re.pattern}）' : ''}');
  view = HeadlessInAppWebView(
    initialUrlRequest: URLRequest(
      url: WebUri(url),
      headers: {for (final e in headers.entries) if (e.key.toLowerCase() != 'user-agent') e.key: e.value},
    ),
    initialSettings: InAppWebViewSettings(
      userAgent: ua,
      javaScriptEnabled: true,
      useOnLoadResource: true,
      mediaPlaybackRequiresUserGesture: false,
      allowsInlineMediaPlayback: true,
    ),
    onLoadResource: (c, res) {
      final u = res.url?.toString() ?? '';
      if (re != null && re.hasMatch(u)) finish(u, '找到資源');
    },
    onLoadStop: (c, u) async {
      if (re != null) {
        poll ??= Timer.periodic(const Duration(milliseconds: 600), (_) async {
          try {
            final r = await c.evaluateJavascript(source: scan);
            for (final line in '${r ?? ''}'.split('\n')) {
              final s = line.trim();
              if (s.isNotEmpty && re!.hasMatch(s)) {
                finish(s, '頁面上找到');
                return;
              }
            }
          } catch (_) {}
        });
        return;
      }
      // 給網頁的 JS 一點時間跑完再取結果
      await Future<void>.delayed(const Duration(milliseconds: 800));
      try {
        final r = await c.evaluateJavascript(source: webJs ?? 'document.documentElement.outerHTML');
        finish(r == null ? '' : '$r', '載入完成');
      } catch (e) {
        finish(null, '執行 webJs 失敗 $e');
      }
    },
    onReceivedError: (c, req, err) {
      if (req.isForMainFrame ?? false) finish(null, '載入失敗 ${err.description}');
    },
  );
  try {
    await view.run();
  } catch (e) {
    DebugLog.add('WebView', '無法啟動：$e');
    return null;
  }
  final timer = Timer(timeout, () => finish(null, '逾時'));
  final out = await done.future;
  timer.cancel();
  poll?.cancel();
  try {
    await view.dispose();
  } catch (_) {}
  return out;
}
