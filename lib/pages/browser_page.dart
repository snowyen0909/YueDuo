import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../engine/analyze_url.dart';
import '../engine/cookie_store.dart';

/// 內建瀏覽器：書源的 java.startBrowser / startBrowserAwait 都用這頁。
/// - [awaitResult] 為 true 時右上角有 ✓，按下回傳頁面目前的 HTML（書源設定頁就是這樣讀回設定）
/// - 關閉時把網頁的 Cookie（含 HttpOnly）存起來，登入、真人驗證後書源就能用
class BrowserPage extends StatefulWidget {
  final String url;
  final String? html;
  final String title;
  final bool awaitResult;
  const BrowserPage({super.key, required this.url, this.html, this.title = '', this.awaitResult = false});

  static bool get supported =>
      !kIsWeb && (Platform.isIOS || Platform.isAndroid || Platform.isMacOS || Platform.isWindows);

  @override
  State<BrowserPage> createState() => _BrowserPageState();
}

class _BrowserPageState extends State<BrowserPage> {
  InAppWebViewController? _web;
  double _progress = 0;
  String _current = '';
  String _pageTitle = '';

  @override
  void initState() {
    super.initState();
    _current = widget.url;
  }

  Future<void> _saveCookies() async {
    if (!_current.startsWith('http')) return;
    try {
      final list = await CookieManager.instance().getCookies(url: WebUri(_current));
      if (list.isNotEmpty) {
        CookieStore.instance.setCookie(_current, list.map((c) => '${c.name}=${c.value}').join('; '));
      }
    } catch (_) {}
  }

  Future<void> _confirm() async {
    String html = '';
    try {
      final r = await _web?.evaluateJavascript(source: 'document.documentElement.outerHTML');
      html = r is String ? r : (r == null ? '' : jsonEncode(r));
    } catch (_) {}
    await _saveCookies();
    if (mounted) Navigator.pop(context, html);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _saveCookies();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context)),
          title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(widget.title.isNotEmpty ? widget.title : (_pageTitle.isEmpty ? '瀏覽器' : _pageTitle),
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700), maxLines: 1, overflow: TextOverflow.ellipsis),
            if (_current.startsWith('http'))
              Text(Uri.tryParse(_current)?.host ?? '', style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
          ]),
          actions: [
            IconButton(tooltip: '重新整理', icon: const Icon(Icons.refresh), onPressed: () => _web?.reload()),
            if (widget.awaitResult)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: FilledButton.icon(onPressed: _confirm, icon: const Icon(Icons.check), label: const Text('完成')),
              ),
          ],
          bottom: _progress < 1
              ? PreferredSize(preferredSize: const Size.fromHeight(2), child: LinearProgressIndicator(value: _progress, minHeight: 2))
              : null,
        ),
        body: !BrowserPage.supported
            ? const Center(child: Text('此平台不支援內嵌網頁'))
            : InAppWebView(
                initialUrlRequest: widget.html == null ? URLRequest(url: WebUri(widget.url)) : null,
                initialData: widget.html == null
                    ? null
                    : InAppWebViewInitialData(data: widget.html!, baseUrl: WebUri('https://localhost/'), mimeType: 'text/html', encoding: 'utf-8'),
                initialSettings: InAppWebViewSettings(
                  userAgent: AnalyzeUrl.defaultUA,
                  javaScriptEnabled: true,
                  mediaPlaybackRequiresUserGesture: false,
                  allowsInlineMediaPlayback: true,
                ),
                onWebViewCreated: (c) => _web = c,
                onProgressChanged: (_, p) => setState(() => _progress = p / 100),
                onTitleChanged: (_, t) => setState(() => _pageTitle = t ?? ''),
                onLoadStop: (_, u) {
                  if (u != null) _current = u.toString();
                  _saveCookies();
                },
                shouldOverrideUrlLoading: (_, action) async {
                  // 書源頁面裡的 legado:// / yuedu:// 匯入連結交給 App 處理
                  final u = action.request.url?.toString() ?? '';
                  if (u.startsWith('legado://') || u.startsWith('yuedu://')) {
                    if (context.mounted) Navigator.pop(context, null);
                    return NavigationActionPolicy.CANCEL;
                  }
                  return NavigationActionPolicy.ALLOW;
                },
              ),
      ),
    );
  }
}
