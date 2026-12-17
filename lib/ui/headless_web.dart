// 書源網址選項 webView：在背景用 WebView 載入網頁（會執行網頁的 JS）。
// - 沒有 sourceRegex：等頁面載完，回傳 webJs 的結果（預設整頁 HTML）
// - 有 sourceRegex：回傳網頁載入的第一個符合的資源網址（閱讀用來抓音訊、影片的真實網址）

import 'dart:async';
import 'dart:collection';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../services/debug_log.dart';

/// 注入到頁面的嗅探腳本：攔截動態 fetch / XHR / Audio / media src，補齊 iOS WKWebView 抓不到動態音訊請求的限制
const _sniffScript = r'''
(function(){
  if (window.__legadoSniffed) return;
  window.__legadoSniffed = true;
  var list = window.__legadoUrls = window.__legadoUrls || [];
  function push(u){
    if (!u || typeof u !== 'string') return;
    if (u.indexOf('//') === 0) u = location.protocol + u;
    else if (u.indexOf('/') === 0) u = location.origin + u;
    if (list.indexOf(u) < 0) list.push(u);
  }
  try {
    var origOpen = XMLHttpRequest.prototype.open;
    XMLHttpRequest.prototype.open = function(m, u){ push(u); return origOpen.apply(this, arguments); };
  } catch(e){}
  try {
    var origFetch = window.fetch;
    if (origFetch) {
      window.fetch = function(input){
        push(typeof input === 'string' ? input : (input && input.url));
        return origFetch.apply(this, arguments);
      };
    }
  } catch(e){}
  try {
    var OrigAudio = window.Audio;
    if (OrigAudio) {
      window.Audio = function(src){ push(src); return new OrigAudio(src); };
      window.Audio.prototype = OrigAudio.prototype;
    }
  } catch(e){}
  try {
    var desc = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, 'src');
    if (desc && desc.set) {
      Object.defineProperty(HTMLMediaElement.prototype, 'src', {
        get: desc.get,
        set: function(v){ push(v); return desc.set.call(this, v); }
      });
    }
  } catch(e){}
})();
''';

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

  // 把 Cookie 同步種進 WKWebView，讓頁面的子請求／AJAX 也帶得到登入與驗證 Cookie
  final cookieHeader = headers.entries.where((e) => e.key.toLowerCase() == 'cookie').map((e) => e.value).firstOrNull;
  if (cookieHeader != null && cookieHeader.isNotEmpty) {
    try {
      final cm = CookieManager.instance();
      final webUri = WebUri(url);
      for (final part in cookieHeader.split(';')) {
        final eq = part.indexOf('=');
        if (eq <= 0) continue;
        final name = part.substring(0, eq).trim();
        final value = part.substring(eq + 1).trim();
        if (name.isNotEmpty) {
          await cm.setCookie(url: webUri, name: name, value: value);
        }
      }
    } catch (_) {}
  }

  // 從頁面上找符合的網址：攔截到的動態網址、<audio>/<video>/<source>、效能紀錄、同源 iframe 與 HTML 內文
  const scan = r'''(function(){
    var a = (window.__legadoUrls || []).slice();
    function collect(doc){
      if (!doc) return;
      doc.querySelectorAll('audio,video,source,iframe,embed').forEach(function(e){
        if (e.currentSrc) a.push(e.currentSrc);
        if (e.src) a.push(e.src);
      });
      try {
        var h = doc.documentElement ? doc.documentElement.outerHTML : '';
        var m = h.match(/https?:\/\/[^"'\s<>\\]+/g);
        if (m) a = a.concat(m);
      } catch(e){}
    }
    collect(document);
    try {
      document.querySelectorAll('iframe').forEach(function(f){
        try { collect(f.contentDocument); } catch(e){}
      });
    } catch(e){}
    try {
      performance.getEntriesByType('resource').forEach(function(e){ a.push(e.name); });
    } catch(e){}
    return a.join('\n');
  })()''';

  final ua = headers.entries.where((e) => e.key.toLowerCase() == 'user-agent').map((e) => e.value).firstOrNull;
  Timer? poll;
  HeadlessInAppWebView? view;
  DebugLog.add('WebView', '載入 $url${re != null ? '（尋找 ${re.pattern}）' : ''}');
  view = HeadlessInAppWebView(
    initialUrlRequest: URLRequest(
      url: WebUri(url),
      headers: {for (final e in headers.entries) if (e.key.toLowerCase() != 'user-agent') e.key: e.value},
    ),
    initialUserScripts: UnmodifiableListView<UserScript>([
      if (re != null)
        UserScript(
          source: _sniffScript,
          injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
          forMainFrameOnly: false,
        ),
    ]),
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
        Future<void> runScan() async {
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
        }

        await runScan();
        if (done.isCompleted) return;
        poll ??= Timer.periodic(const Duration(milliseconds: 500), (_) => runScan());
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
