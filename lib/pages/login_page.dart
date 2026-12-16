import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../engine/analyze_rule.dart';
import '../engine/cookie_store.dart';
import '../engine/js_engine.dart';
import '../engine/kv_store.dart';
import '../models/book_source.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'browser_page.dart';

/// 書源登入的兩種形式
enum LoginKind { none, web, form }

LoginKind loginKindOf(BookSource s) {
  final raw = s.loginUrl.trim();
  if (raw.isEmpty) return LoginKind.none;
  if (s.loginUi.trim().isNotEmpty || AnalyzeRule.splitJs(raw) != null || raw.contains('function login')) {
    return LoginKind.form;
  }
  return LoginKind.web;
}

/// 開啟對應的登入畫面
Future<void> openLogin(BuildContext context, BookSource s) async {
  switch (loginKindOf(s)) {
    case LoginKind.web:
      if (!WebLoginPage.supported) {
        toast(context, '此平台不支援內嵌網頁，請改用「編輯 Cookie」貼上');
        return;
      }
      await Navigator.push(context, MaterialPageRoute(builder: (_) => WebLoginPage(source: s)));
    case LoginKind.form:
      await Navigator.push(context, MaterialPageRoute(builder: (_) => FormLoginPage(source: s)));
    case LoginKind.none:
      toast(context, '這個書源不需要登入');
  }
}

// ───────────────────────── 網頁登入 ─────────────────────────

/// 開啟書源的登入網址，登入後把 WebView 裡的所有 Cookie（包含 HttpOnly）存起來。
class WebLoginPage extends StatefulWidget {
  final BookSource source;
  final String? url;
  const WebLoginPage({super.key, required this.source, this.url});

  static bool get supported =>
      !kIsWeb && (Platform.isIOS || Platform.isAndroid || Platform.isMacOS || Platform.isWindows);

  @override
  State<WebLoginPage> createState() => _WebLoginPageState();
}

class _WebLoginPageState extends State<WebLoginPage> {
  late final String _url =
      widget.url ?? AnalyzeRule.absoluteUrl(widget.source.url, widget.source.loginUrl.split(',{').first.trim());
  final _cookies = CookieManager.instance();
  double _progress = 0;
  InAppWebViewController? _web;
  String _current = '';
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _current = _url;
    _restore();
  }

  /// 已保存的 Cookie 先放進 WebView，延續之前的登入狀態
  Future<void> _restore() async {
    final saved = CookieStore.parseCookieString(CookieStore.instance.getCookie(_url));
    for (final e in saved.entries) {
      try {
        await _cookies.setCookie(url: WebUri(_url), name: e.key, value: e.value);
      } catch (_) {}
    }
    if (mounted) setState(() => _ready = true);
  }

  Future<int> _grab() async {
    var n = 0;
    for (final u in {_current, _url, widget.source.url}) {
      try {
        final list = await _cookies.getCookies(url: WebUri(u));
        if (list.isEmpty) continue;
        final s = list.map((c) => '${c.name}=${c.value}').join('; ');
        CookieStore.instance.setCookie(u, s);
        n += list.length;
      } catch (_) {}
    }
    return n;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('登入：${widget.source.name}', style: const TextStyle(fontSize: 16)),
        actions: [
          UaToggleButton(controller: () => _web),
          FilledButton.tonal(
            onPressed: () async {
              final n = await _grab();
              if (!context.mounted) return;
              toast(context, '已保存 $n 個 Cookie');
              Navigator.pop(context, true);
            },
            child: const Text('完成'),
          ),
          const SizedBox(width: 12),
        ],
        bottom: _progress < 1
            ? PreferredSize(preferredSize: const Size.fromHeight(3), child: LinearProgressIndicator(value: _progress, minHeight: 3))
            : null,
      ),
      body: !_ready
          ? const Center(child: CircularProgressIndicator())
          : InAppWebView(
              initialUrlRequest: URLRequest(url: WebUri(_url)),
              initialSettings: browserSettings()..useShouldOverrideUrlLoading = false,
              onWebViewCreated: (c) => _web = c,
              onProgressChanged: (_, p) => setState(() => _progress = p / 100),
              onLoadStop: (_, u) {
                if (u != null) _current = u.toString();
                _grab();
              },
            ),
    );
  }
}

// ───────────────────────── 表單登入（loginUi + login()） ─────────────────────────

/// Legado 的 JS 登入：依 loginUi 產生表單；按鈕執行時 result 是目前表單內容，
/// 並可呼叫書源 loginUrl 與 jsLib 裡定義的函式。
class FormLoginPage extends StatefulWidget {
  final BookSource source;
  const FormLoginPage({super.key, required this.source});

  @override
  State<FormLoginPage> createState() => _FormLoginPageState();
}

class _Field {
  final String name;
  final String type;
  final String action;
  final double basis;
  _Field(this.name, this.type, this.action, this.basis);

  bool get isButton => type == 'button';
  bool get isSeparator => isButton && action.trim().isEmpty;
  bool get isPrimary => isButton && RegExp(r'登[录錄入]|login', caseSensitive: false).hasMatch(name) && !name.contains('退');
}

class _FormLoginPageState extends State<FormLoginPage> {
  late final List<_Field> _fields = _parseUi();
  final _ctrls = <String, TextEditingController>{};
  final _hidden = <String>{};
  bool _busy = false;
  bool _showNote = false;

  BookSource get s => widget.source;

  List<_Field> _parseUi() {
    try {
      final ui = jsonDecode(s.loginUi);
      if (ui is List) {
        return ui.whereType<Map>().map((m) {
          final style = m['style'] is Map ? m['style'] as Map : const {};
          return _Field('${m['name'] ?? ''}'.trim(), '${m['type'] ?? 'text'}', '${m['action'] ?? ''}',
              (style['layout_flexBasisPercent'] as num?)?.toDouble() ?? 0);
        }).where((f) => f.name.isNotEmpty).toList();
      }
    } catch (_) {}
    return [_Field('帳號', 'text', '', 1), _Field('密碼', 'password', '', 1)];
  }

  Map _savedInfo() {
    try {
      return jsonDecode(KvStore.instance.get('loginInfo_${s.url}') ?? '{}') as Map;
    } catch (_) {
      return {};
    }
  }

  @override
  void initState() {
    super.initState();
    final info = _savedInfo();
    for (final f in _fields.where((f) => !f.isButton)) {
      _ctrls[f.name] = TextEditingController(text: '${info[f.name] ?? ''}');
      if (f.type == 'password') _hidden.add(f.name);
    }
  }

  Map<String, String> get _form => {for (final e in _ctrls.entries) e.key: e.value.text};

  String get _loginJs {
    var code = s.loginUrl.trim();
    final pieces = AnalyzeRule.splitJs(code);
    if (pieces != null) code = pieces.where((p) => p.isJs).map((p) => p.text).join('\n');
    return code;
  }

  Future<void> _run(String action) async {
    KvStore.instance.put('loginInfo_${s.url}', jsonEncode(_form));
    setState(() => _busy = true);
    final logStart = JsEngine.instance.logs.length;
    try {
      await JsEngine.run(() => JsEngine.instance.eval('$_loginJs\n$action', source: s, baseUrl: s.url, result: _form));
      final errs = JsEngine.instance.logs.skip(logStart).where((l) => l.startsWith('JS 錯誤')).toList();
      if (errs.isNotEmpty && mounted) toast(context, errs.last.split('\n').first);
    } catch (e) {
      if (mounted) toast(context, '失敗：${friendlyError(e)}');
    }
    // 按鈕可能改了登入資訊（例如查詢帳號後寫回信箱）
    final info = _savedInfo();
    for (final e in _ctrls.entries) {
      final v = info[e.key];
      if (v != null && '$v' != e.value.text) e.value.text = '$v';
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _press(_Field f) async {
    final a = f.action.trim();
    if (a.startsWith('http')) {
      await Navigator.push(context, MaterialPageRoute(builder: (_) => WebLoginPage(source: s, url: a)));
      return;
    }
    await _run(a);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final hasLoginButton = _fields.any((f) => f.isPrimary);
    return Scaffold(
      appBar: AppBar(
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(s.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          Text('帳號與書源設定', style: t.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
        ]),
        bottom: _busy ? const PreferredSize(preferredSize: Size.fromHeight(3), child: LinearProgressIndicator(minHeight: 3)) : null,
      ),
      body: AbsorbPointer(
        absorbing: _busy,
        child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 32), children: [
          if (s.comment.trim().isNotEmpty)
            Card(
              child: InkWell(
                borderRadius: BorderRadius.circular(16),
                onTap: () => setState(() => _showNote = !_showNote),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Icon(Icons.info_outline, size: 18, color: cs.primary),
                      const SizedBox(width: 8),
                      Expanded(child: Text('書源說明', style: t.titleSmall)),
                      Icon(_showNote ? Icons.expand_less : Icons.expand_more, size: 20),
                    ]),
                    AnimatedSize(
                      duration: const Duration(milliseconds: 200),
                      alignment: Alignment.topCenter,
                      child: _showNote
                          ? Padding(
                              padding: const EdgeInsets.only(top: 10),
                              child: SelectableText(s.comment.trim(), style: t.bodySmall?.copyWith(height: 1.6, color: cs.onSurfaceVariant)),
                            )
                          : const SizedBox(width: double.infinity),
                    ),
                  ]),
                ),
              ),
            ),
          const SizedBox(height: 12),
          LayoutBuilder(builder: (context, c) {
            const gap = 10.0;
            double width(_Field f) {
              if (f.isSeparator || !f.isButton) return c.maxWidth;
              final basis = f.basis <= 0 ? 0.5 : f.basis;
              final cols = (1 / basis).floor().clamp(1, 4);
              return (c.maxWidth - gap * (cols - 1)) / cols;
            }

            return Wrap(spacing: gap, runSpacing: gap, children: [
              for (final f in _fields) SizedBox(width: width(f), child: _fieldWidget(f, cs, t)),
            ]);
          }),
          if (!hasLoginButton && _loginJs.contains('login')) ...[
            const SizedBox(height: 20),
            FilledButton(
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
              onPressed: () => _run('if (typeof login === "function") { login.apply(this); } else { throw new Error("書源沒有定義 login()"); }'),
              child: const Text('登入'),
            ),
          ],
          const SizedBox(height: 20),
          Text('帳號資料只存在這台裝置上，按下按鈕時交給書源的腳本使用。',
              textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: cs.outline)),
        ]),
      ),
    );
  }

  Widget _fieldWidget(_Field f, ColorScheme cs, TextTheme t) {
    if (f.isSeparator) {
      final label = f.name.replaceAll(RegExp(r'^[=\-\s]+|[=\-\s]+$'), '');
      return Padding(
        padding: const EdgeInsets.only(top: 14, bottom: 2),
        child: Row(children: [
          Expanded(child: Divider(color: cs.outlineVariant)),
          Padding(padding: const EdgeInsets.symmetric(horizontal: 10), child: Text(label, style: t.labelMedium?.copyWith(color: cs.onSurfaceVariant))),
          Expanded(child: Divider(color: cs.outlineVariant)),
        ]),
      );
    }
    if (f.isButton) {
      final child = Text(f.name, maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center);
      return f.isPrimary
          ? FilledButton(
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 46),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              onPressed: () => _press(f),
              child: child)
          : FilledButton(style: neutralButton(cs, height: 46), onPressed: () => _press(f), child: child);
    }
    final hidden = _hidden.contains(f.name);
    return TextField(
      controller: _ctrls[f.name],
      obscureText: hidden,
      decoration: InputDecoration(
        labelText: f.name,
        suffixIcon: f.type == 'password'
            ? IconButton(
                icon: Icon(hidden ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                onPressed: () => setState(() => hidden ? _hidden.remove(f.name) : _hidden.add(f.name)),
              )
            : null,
      ),
    );
  }
}
