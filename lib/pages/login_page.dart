import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../engine/analyze_rule.dart';
import '../engine/analyze_url.dart';
import '../engine/cookie_store.dart';
import '../engine/js_engine.dart';
import '../engine/kv_store.dart';
import '../models/book_source.dart';
import '../ui/widgets.dart';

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
              initialSettings: InAppWebViewSettings(userAgent: AnalyzeUrl.defaultUA, javaScriptEnabled: true),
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

/// Legado 的 JS 登入：依 loginUi 產生表單，送出時把欄位存成 loginInfo，再執行 loginUrl 裡的 login()。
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
  _Field(this.name, this.type, this.action);
}

class _FormLoginPageState extends State<FormLoginPage> {
  late final List<_Field> _fields = _parseUi();
  final _ctrls = <String, TextEditingController>{};
  bool _busy = false;
  String? _message;

  BookSource get s => widget.source;

  List<_Field> _parseUi() {
    try {
      final ui = jsonDecode(s.loginUi);
      if (ui is List) {
        return ui
            .whereType<Map>()
            .map((m) => _Field('${m['name'] ?? ''}', '${m['type'] ?? 'text'}', '${m['action'] ?? ''}'))
            .where((f) => f.name.isNotEmpty)
            .toList();
      }
    } catch (_) {}
    return [_Field('帳號', 'text', ''), _Field('密碼', 'password', '')];
  }

  @override
  void initState() {
    super.initState();
    Map info = {};
    try {
      info = jsonDecode(KvStore.instance.get('loginInfo_${s.url}') ?? '{}') as Map;
    } catch (_) {}
    for (final f in _fields.where((f) => f.type != 'button')) {
      _ctrls[f.name] = TextEditingController(text: '${info[f.name] ?? ''}');
    }
  }

  String get _loginJs {
    var code = s.loginUrl.trim();
    final pieces = AnalyzeRule.splitJs(code);
    if (pieces != null) code = pieces.where((p) => p.isJs).map((p) => p.text).join('\n');
    return code;
  }

  Future<void> _run(String code, String okMsg) async {
    setState(() {
      _busy = true;
      _message = null;
    });
    final logStart = JsEngine.instance.logs.length;
    try {
      final r = await JsEngine.run(() => JsEngine.instance.eval(code, source: s, baseUrl: s.url));
      final errs = JsEngine.instance.logs.skip(logStart).where((l) => l.startsWith('JS 錯誤')).toList();
      _message = errs.isNotEmpty ? errs.join('\n') : (r == null || '$r'.isEmpty ? okMsg : '$okMsg\n$r');
    } catch (e) {
      _message = '失敗：$e';
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _submit() async {
    final info = {for (final e in _ctrls.entries) e.key: e.value.text};
    KvStore.instance.put('loginInfo_${s.url}', jsonEncode(info));
    await _run(
      '$_loginJs\nif (typeof login === "function") { login.apply(this); } else { throw new Error("書源沒有定義 login()"); }',
      '登入完成',
    );
  }

  Future<void> _button(_Field f) async {
    final a = f.action.trim();
    if (a.startsWith('http')) {
      await Navigator.push(context, MaterialPageRoute(builder: (_) => WebLoginPage(source: s, url: a)));
      return;
    }
    final info = {for (final e in _ctrls.entries) e.key: e.value.text};
    KvStore.instance.put('loginInfo_${s.url}', jsonEncode(info));
    await _run('$_loginJs\n$a', '已執行「${f.name}」');
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text('登入：${s.name}')),
      body: ListView(padding: const EdgeInsets.all(20), children: [
        for (final f in _fields)
          if (f.type == 'button')
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: OutlinedButton(onPressed: _busy ? null : () => _button(f), child: Text(f.name)),
            )
          else
            Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: TextField(
                controller: _ctrls[f.name],
                obscureText: f.type == 'password',
                decoration: InputDecoration(labelText: f.name),
              ),
            ),
        const SizedBox(height: 8),
        FilledButton(
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
          onPressed: _busy ? null : _submit,
          child: _busy ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('登入'),
        ),
        if (_message != null) ...[
          const SizedBox(height: 16),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: SelectableText(_message!, style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13)),
            ),
          ),
        ],
        const SizedBox(height: 16),
        Text('帳號資料只存在這台裝置上，登入時交給書源的 login() 使用。',
            style: TextStyle(fontSize: 12, color: cs.outline)),
      ]),
    );
  }
}
