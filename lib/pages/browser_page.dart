import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../services/app_locale.dart';
import '../services/deep_link.dart';
import '../engine/analyze_url.dart';
import '../engine/cookie_store.dart';
import '../store.dart';

/// 把 [CookieStore] 裡對應網域的 Cookie 同步到內建瀏覽器，讓段評／登入網頁直接帶入既有憑證。
Future<void> syncCookiesToWebView(String url) async {
  if (!BrowserPage.supported || !url.startsWith('http')) return;
  try {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) return;
    final raw = CookieStore.instance.getCookie(url);
    if (raw.isEmpty) return;
    final cm = CookieManager.instance();
    final webUri = WebUri(url);
    final entries = CookieStore.parseCookieString(raw);
    for (final e in entries.entries) {
      await cm.setCookie(url: webUri, name: e.key, value: e.value, path: '/');
    }
  } catch (_) {}
}

/// 閱讀器內的段評／神評論／本章說底部彈窗瀏覽器（下滑可關閉，不中斷閱讀）。
Future<void> showCommentSheet(BuildContext context, {required String url, String title = ''}) async {
  await syncCookiesToWebView(url);
  if (!context.mounted) return;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (c) => _CommentBrowserSheet(url: url, title: title),
  );
}

/// 檢查頁面是不是真人驗證頁：回傳「載入完成(1/0)」＋「還在驗證(1/0)」，例如 '10' 代表已通過
const challengeCheckJs = '''(function(){
var t=document.title||'';
var c=!!document.querySelector('#challenge-error-title,#challenge-error-text,#challenge-stage,#challenge-running,#cf-challenge-running,form#challenge-form,#turnstile-wrapper')
 ||/Just a moment|Attention Required|請稍候|请稍候|DDoS-Guard|Checking your browser/i.test(t);
return (document.readyState=='complete'?'1':'0')+(c?'1':'0');})()''';

/// 電腦版瀏覽器的 User-Agent（macOS Safari）
const desktopUA = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 '
    '(KHTML, like Gecko) Version/17.0 Safari/605.1.15';

bool get browserDesktop => AppStore.instance.getB('browserDesktop');

/// 內建瀏覽器設定：依「電腦版／手機版」切換 User-Agent 與排版模式
InAppWebViewSettings browserSettings({String? userAgent}) {
  final desktop = browserDesktop && userAgent == null;
  return InAppWebViewSettings(
    // 讓 legado:// yuedu:// aidoku:// 這類 App 連結能被攔下來交給 App 處理
    useShouldOverrideUrlLoading: true,
    userAgent: userAgent ?? (desktop ? desktopUA : AnalyzeUrl.defaultUA),
    preferredContentMode: desktop ? UserPreferredContentMode.DESKTOP : UserPreferredContentMode.MOBILE,
    useWideViewPort: true,
    loadWithOverviewMode: desktop,
    javaScriptEnabled: true,
    mediaPlaybackRequiresUserGesture: false,
    allowsInlineMediaPlayback: true,
  );
}

/// 右上角的「電腦版／手機版」切換鈕
class UaToggleButton extends StatelessWidget {
  final InAppWebViewController? Function() controller;
  const UaToggleButton({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: AppStore.instance,
      builder: (context, _) {
        final desktop = browserDesktop;
        return IconButton(
          tooltip: desktop ? '目前：電腦版（點一下切換成手機版）' : '目前：手機版（點一下切換成電腦版）',
          icon: Icon(desktop ? Icons.desktop_windows_outlined : Icons.phone_iphone),
          onPressed: () async {
            final messenger = ScaffoldMessenger.maybeOf(context);
            await AppStore.instance.set('browserDesktop', !desktop);
            final c = controller();
            if (c != null) {
              try {
                await c.setSettings(settings: browserSettings());
                await c.reload();
              } catch (_) {}
            }
            messenger
              ?..hideCurrentSnackBar()
              ..showSnackBar(SnackBar(content: Text(desktop ? '已切換成手機版網頁' : '已切換成電腦版網頁'), duration: const Duration(seconds: 1)));
          },
        );
      },
    );
  }
}

/// 內建瀏覽器：書源的 java.startBrowser / startBrowserAwait 都用這頁。
/// - [awaitResult] 為 true 時右上角有 ✓，按下回傳頁面目前的 HTML（書源設定頁就是這樣讀回設定）
/// - 關閉時把網頁的 Cookie（含 HttpOnly）存起來，登入、真人驗證後書源就能用
class BrowserPage extends StatefulWidget {
  final String url;
  final String? html;
  final String title;
  final bool awaitResult;

  /// 顯示 [html] 時，相對網址（圖片、連結）用這個網址解析
  final String? baseUrl;

  /// 固定用這個 User-Agent（真人驗證時要和書源請求一致）
  final String? userAgent;

  /// 真人驗證：頁面不再是驗證頁時自動關閉（回傳 'ok'）
  final bool closeWhenPassed;

  /// 關閉時讀回這些 localStorage 值，放在 [lastLocalStorage]
  final List<String> localStorageKeys;

  /// 頂端的說明文字
  final String? hint;

  /// OAuth 登入：網頁導向這個 scheme（例如 aidoku://）時關閉，回傳完整網址
  final String? callbackScheme;

  const BrowserPage({
    super.key,
    required this.url,
    this.html,
    this.title = '',
    this.awaitResult = false,
    this.baseUrl,
    this.userAgent,
    this.closeWhenPassed = false,
    this.localStorageKeys = const [],
    this.hint,
    this.callbackScheme,
  });

  /// 最近一次讀到的 localStorage（[localStorageKeys]）
  static Map<String, String> lastLocalStorage = {};

  /// 最近一次關閉時的網頁 Cookie（名稱 → 值）
  static Map<String, String> lastCookies = {};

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

  bool _closing = false;
  bool _loaded = false;

  Future<void> _saveCookies() async {
    if (!_current.startsWith('http')) return;
    try {
      final list = await CookieManager.instance().getCookies(url: WebUri(_current));
      if (list.isNotEmpty) {
        CookieStore.instance.setCookie(_current, list.map((c) => '${c.name}=${c.value}').join('; '));
        BrowserPage.lastCookies = {for (final c in list) c.name: '${c.value}'};
      }
      if (widget.localStorageKeys.isNotEmpty) {
        final r = await _web?.evaluateJavascript(
            source: 'JSON.stringify(Object.fromEntries(${jsonEncode(widget.localStorageKeys)}.map(k=>[k,localStorage.getItem(k)]).filter(e=>e[1]!=null)))');
        if (r is String && r.isNotEmpty) {
          final m = jsonDecode(r);
          if (m is Map && m.isNotEmpty) BrowserPage.lastLocalStorage = m.map((k, v) => MapEntry('$k', '$v'));
        }
      }
      if (widget.closeWhenPassed && !_closing && _loaded && mounted) {
        final r = await _web?.evaluateJavascript(source: challengeCheckJs);
        if ('$r' == '10' && mounted && !_closing) {
          _closing = true;
          Navigator.pop(context, 'ok');
        }
      }
    } catch (_) {}
  }

  @override
  void initState() {
    super.initState();
    _current = widget.url;
    BrowserPage.lastCookies = {};
    BrowserPage.lastLocalStorage = {};
    if (widget.html == null && widget.url.startsWith('http')) {
      syncCookiesToWebView(widget.url);
    }
    if (widget.closeWhenPassed) _poll();
  }

  /// 驗證頁通過後不一定會重新載入頁面，定時檢查 Cookie
  Future<void> _poll() async {
    while (mounted && !_closing) {
      await Future.delayed(const Duration(seconds: 2));
      if (mounted && !_closing) await _saveCookies();
    }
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
            if (widget.userAgent == null) UaToggleButton(controller: () => _web),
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
        body: Column(children: [
          if (widget.hint != null)
            Container(
              width: double.infinity,
              color: cs.secondaryContainer,
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
              child: Row(children: [
                Icon(Icons.verified_user_outlined, size: 18, color: cs.onSecondaryContainer),
                const SizedBox(width: 10),
                Expanded(child: Text(widget.hint!, style: TextStyle(fontSize: 13, color: cs.onSecondaryContainer))),
              ]),
            ),
          Expanded(
            child: !BrowserPage.supported
            ? const Center(child: Text('此平台不支援內嵌網頁'))
            : InAppWebView(
                initialUrlRequest: widget.html == null ? URLRequest(url: WebUri(widget.url)) : null,
                initialData: widget.html == null
                    ? null
                    : InAppWebViewInitialData(data: widget.html!, baseUrl: WebUri(widget.baseUrl ?? 'https://localhost/'), mimeType: 'text/html', encoding: 'utf-8'),
                initialSettings: browserSettings(userAgent: widget.userAgent),
                onWebViewCreated: (c) => _web = c,
                onProgressChanged: (_, p) => setState(() => _progress = p / 100),
                onTitleChanged: (_, t) => setState(() => _pageTitle = t ?? ''),
                onLoadStop: (_, u) {
                  if (u != null) _current = u.toString();
                  _loaded = true;
                  _saveCookies();
                },
                shouldOverrideUrlLoading: (_, action) async {
                  // 書源頁面裡的 legado:// / yuedu:// / aidoku:// 匯入連結交給 App 處理
                  final u = action.request.url?.toString() ?? '';
                  final cb = widget.callbackScheme;
                  if (cb != null && cb.isNotEmpty && u.toLowerCase().startsWith('${cb.toLowerCase()}:')) {
                    if (context.mounted) Navigator.pop(context, u);
                    return NavigationActionPolicy.CANCEL;
                  }
                  if (u.startsWith('legado://') || u.startsWith('yuedu://') || u.startsWith('aidoku://')) {
                    if (context.mounted) Navigator.pop(context, null);
                    DeepLinks.handleFromWeb(u);
                    return NavigationActionPolicy.CANCEL;
                  }
                  return NavigationActionPolicy.ALLOW;
                },
              ),
          ),
        ]),
      ),
    );
  }
}

class _CommentBrowserSheet extends StatefulWidget {
  final String url;
  final String title;
  const _CommentBrowserSheet({required this.url, required this.title});

  @override
  State<_CommentBrowserSheet> createState() => _CommentBrowserSheetState();
}

class _CommentBrowserSheetState extends State<_CommentBrowserSheet> {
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

  @override
  void dispose() {
    _saveCookies();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final h = MediaQuery.of(context).size.height * 0.82;
    final displayTitle = widget.title.isNotEmpty
        ? tr(widget.title)
        : (_pageTitle.isNotEmpty ? _pageTitle : tr('段評'));
    return Container(
      height: h,
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(children: [
        const SizedBox(height: 8),
        Container(
          width: 36,
          height: 4,
          decoration: BoxDecoration(
            color: cs.onSurfaceVariant.withValues(alpha: 0.35),
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        SizedBox(
          height: 48,
          child: Row(children: [
            const SizedBox(width: 16),
            Expanded(
              child: Text(
                displayTitle,
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            IconButton(
              tooltip: tr('重新整理'),
              icon: const Icon(Icons.refresh, size: 20),
              onPressed: () => _web?.reload(),
            ),
            IconButton(
              tooltip: tr('全螢幕開啟'),
              icon: const Icon(Icons.open_in_full, size: 19),
              onPressed: () {
                final u = _current.startsWith('http') ? _current : widget.url;
                Navigator.pop(context);
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => BrowserPage(url: u, title: displayTitle)),
                );
              },
            ),
            IconButton(
              tooltip: tr('關閉'),
              icon: const Icon(Icons.close, size: 20),
              onPressed: () => Navigator.pop(context),
            ),
            const SizedBox(width: 4),
          ]),
        ),
        if (_progress < 1)
          LinearProgressIndicator(value: _progress, minHeight: 2)
        else
          Divider(height: 1, color: cs.outlineVariant.withValues(alpha: 0.45)),
        Expanded(
          child: !BrowserPage.supported
              ? Center(child: Text(tr('此平台不支援內嵌網頁')))
              : InAppWebView(
                  initialUrlRequest: URLRequest(url: WebUri(widget.url)),
                  initialSettings: browserSettings(),
                  onWebViewCreated: (c) => _web = c,
                  onProgressChanged: (_, p) => setState(() => _progress = p / 100),
                  onTitleChanged: (_, t) => setState(() => _pageTitle = t ?? ''),
                  onLoadStop: (_, u) {
                    if (u != null) _current = u.toString();
                    _saveCookies();
                  },
                ),
        ),
      ]),
    );
  }
}
