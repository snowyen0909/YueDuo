import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../engine/analyze_rule.dart';
import '../engine/analyze_url.dart';
import '../engine/cookie_store.dart';
import '../models/book_source.dart';

/// 網頁登入：開啟書源的 loginUrl，使用者登入後按「完成」，把網頁的 Cookie 存起來。
class LoginPage extends StatefulWidget {
  final BookSource source;
  const LoginPage({super.key, required this.source});

  static bool get supported => !kIsWeb && (Platform.isIOS || Platform.isAndroid || Platform.isMacOS);

  /// 書源的登入網址；JS 形式的登入（loginUi 表單）暫不支援，回傳 null。
  static String? loginUrlOf(BookSource s) {
    final raw = '${s.raw['loginUrl'] ?? ''}'.trim();
    if (raw.isEmpty || AnalyzeRule.splitJs(raw) != null || raw.startsWith('function')) return null;
    return AnalyzeRule.absoluteUrl(s.url, raw.split(',{').first);
  }

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  late final WebViewController _web;
  late final String _url = LoginPage.loginUrlOf(widget.source)!;
  int _progress = 0;
  String _current = '';

  @override
  void initState() {
    super.initState();
    _current = _url;
    _web = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setUserAgent(AnalyzeUrl.defaultUA)
      ..setNavigationDelegate(NavigationDelegate(
        onProgress: (p) => setState(() => _progress = p),
        onPageFinished: (u) {
          _current = u;
          _grab(silent: true);
        },
      ));
    _restoreCookies().then((_) => _web.loadRequest(Uri.parse(_url)));
  }

  /// 把已保存的 Cookie 先放進 WebView，讓之前的登入狀態延續。
  Future<void> _restoreCookies() async {
    final manager = WebViewCookieManager();
    final host = Uri.parse(_url).host;
    final saved = CookieStore.parseCookieString(CookieStore.instance.getCookie(_url));
    for (final e in saved.entries) {
      try {
        await manager.setCookie(WebViewCookie(name: e.key, value: e.value, domain: host));
      } catch (_) {}
    }
  }

  /// 讀 document.cookie 存起來（HttpOnly 的 Cookie 網頁讀不到，需改用手動貼上）。
  Future<int> _grab({bool silent = false}) async {
    try {
      var v = await _web.runJavaScriptReturningResult('document.cookie');
      var s = '$v';
      // Android 會回傳帶引號的 JSON 字串
      if (s.startsWith('"')) s = jsonDecode(s) as String;
      if (s.trim().isEmpty) return 0;
      CookieStore.instance.setCookie(_current, s);
      if (CookieStore.domainOf(_current) != CookieStore.domainOf(widget.source.url)) {
        CookieStore.instance.setCookie(widget.source.url, s);
      }
      return CookieStore.parseCookieString(s).length;
    } catch (_) {
      return 0;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('登入：${widget.source.name}', style: const TextStyle(fontSize: 16)),
        actions: [
          IconButton(icon: const Icon(Icons.refresh), onPressed: () => _web.reload()),
          TextButton(
            onPressed: () async {
              final n = await _grab();
              if (!context.mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('已保存 $n 個 Cookie')));
              Navigator.pop(context, true);
            },
            child: const Text('完成'),
          ),
        ],
        bottom: _progress < 100
            ? PreferredSize(
                preferredSize: const Size.fromHeight(3),
                child: LinearProgressIndicator(value: _progress / 100),
              )
            : null,
      ),
      body: WebViewWidget(controller: _web),
    );
  }
}
