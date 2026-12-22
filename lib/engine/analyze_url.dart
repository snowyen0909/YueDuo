import 'dart:convert';
import 'dart:typed_data';

import 'package:fast_gbk/fast_gbk.dart';
import 'package:http/http.dart' as http;

import '../models/book_source.dart';
import 'analyze_rule.dart';
import 'cookie_store.dart';
import 'js_engine.dart';

class StrResponse {
  final String url;
  final String body;
  final int code;
  final Map<String, String> headers;
  StrResponse(this.url, this.body, {this.code = 200, this.headers = const {}});
}

/// 對應 Legado 的 AnalyzeUrl：處理 `{{key}}`、`{{page}}`、`<1,2,3>` 分頁，
/// 以及網址後面的 `,{"method":"POST","body":"...","charset":"gbk","headers":{...}}`。
class AnalyzeUrl {
  final String url;
  final String method;
  final String? body;
  final String? charset;
  final Map<String, String> headers;

  /// 用 WebView 載入（網址選項 webView）；[webJs] 載入後在頁面上執行、結果當作內容
  bool webView = false;
  String? webJs;

  AnalyzeUrl._(this.url, this.method, this.body, this.charset, this.headers);

  static const defaultUA =
      'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 '
      '(KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1';

  static http.Client client = http.Client();

  factory AnalyzeUrl(
    String ruleUrl, {
    String baseUrl = '',
    String? key,
    int page = 1,
    Map<String, String> headers = const {},
    BookSource? source,
    AnalyzeRule? context,
    Map<String, Object?> jsVars = const {},
  }) {
    var s = ruleUrl.trim();

    // 額外的 JS 變數（朗讀引擎的 speakText／speakSpeed）
    final prelude = jsVars.entries.map((e) => 'var ${e.key} = ${jsonEncode(e.value)};').join();
    dynamic js(String code, dynamic result) => JsEngine.instance
        .eval('$prelude$code', result: result, baseUrl: baseUrl, source: source, key: key ?? '', page: page, ctx: context);

    // @js: / <js></js>：先執行 JS 得到網址
    final pieces = AnalyzeRule.splitJs(s);
    if (pieces != null) {
      dynamic cur = '';
      for (final p in pieces) {
        cur = p.isJs ? js(p.text, cur) : p.text;
      }
      s = (cur is String ? cur : (cur == null ? '' : jsonEncode(cur))).trim();
    }

    // 登入後保存的標頭（source.putLoginHeader）
    if (source != null) {
      final login = JsEngine.loginHeaderOf(source.url);
      if (login != null) headers = {...headers, ...login};
    }

    // <a,b,c> 依頁碼取值
    s = s.replaceAllMapped(RegExp(r'<([^<>]*,[^<>]*)>'), (m) {
      final items = m.group(1)!.split(',');
      return items[(page - 1).clamp(0, items.length - 1)].trim();
    });

    // 舊式 searchKey / searchPage
    if (!s.startsWith('data:')) {
      s = s.replaceAll('searchKey', key ?? '');
      s = s.replaceAllMapped(RegExp(r'searchPage([-+]\d+)?'), (m) {
        final d = int.tryParse(m.group(1) ?? '') ?? 0;
        return '${page + d}';
      });
    }

    // {{key}} {{page}} {{page*20-20}}
    s = s.replaceAllMapped(RegExp(r'\{\{([\s\S]*?)\}\}'), (m) {
      final expr = m.group(1)!.trim();
      if (expr == 'key') return key ?? '';
      final v = _evalArithmetic(expr, page);
      if (v != null) return '$v';
      final r = js(expr, null);
      return r == null ? '' : (r is String ? r : '$r');
    });

    // 網址選項
    String method = 'GET';
    String? body;
    String? charset;
    var webView = false;
    String? webJs;
    final hdrs = <String, String>{'User-Agent': defaultUA, ...headers};
    final optMatch = _splitOptions(s);
    if (optMatch != null) {
      try {
        final opt = lenientJson(optMatch.$2);
        if (opt is Map) {
          s = optMatch.$1;
          method = '${opt['method'] ?? 'GET'}'.toUpperCase();
          final b = opt['body'];
          if (b != null) body = b is String ? b : jsonEncode(b);
          if (opt['charset'] != null) charset = '${opt['charset']}';
          var h = opt['headers'];
          if (h is String) {
            try {
              h = jsonDecode(h);
            } catch (_) {}
          }
          if (h is Map) h.forEach((k, v) => hdrs['$k'] = '$v');
          // 閱讀：webView 只要有值（不是空字串、false）就用 WebView
          final wv = opt['webView'];
          webView = wv != null && wv != false && '$wv'.trim().isNotEmpty && '$wv'.trim().toLowerCase() != 'false';
          final wj = opt['webJs'];
          if (wj != null && '$wj'.trim().isNotEmpty) webJs = '$wj';
        }
      } catch (_) {}
    }

    var full = AnalyzeRule.absoluteUrl(baseUrl, s.trim());
    if (!full.startsWith('data:')) full = _encodeQuery(full, charset);
    if (body != null && !body.trimLeft().startsWith('{') && !body.trimLeft().startsWith('[')) {
      body = _encodeForm(body, charset);
    }
    return AnalyzeUrl._(full, method, body, charset, hdrs)
      ..webView = webView
      ..webJs = webJs;
  }

  /// 書源常把網址選項寫成 JS 物件：鍵不加引號、用單引號，甚至中文引號（例如 {webView:“true”}）。
  /// 先試標準 JSON，不行就轉成 JSON 再試。
  static dynamic lenientJson(String text) {
    try {
      return jsonDecode(text);
    } catch (_) {}
    var t = text.replaceAll(RegExp('[“”„‟″]'), '"').replaceAll(RegExp('[‘’‚‛′]'), "'");
    // 單引號字串 → 雙引號
    t = t.replaceAllMapped(RegExp(r"'((?:[^'\\]|\\.)*)'"), (m) => '"${m[1]!.replaceAll('"', r'\"')}"');
    // 沒加引號的鍵
    t = t.replaceAllMapped(RegExp(r'([{,]\s*)([A-Za-z_$][\w$-]*)\s*:'), (m) => '${m[1]}"${m[2]}":');
    // 結尾多的逗號
    t = t.replaceAllMapped(RegExp(r',\s*([}\]])'), (m) => m[1]!);
    return jsonDecode(t);
  }

  /// 找出網址後面的 `,{json 選項}`；網址本身可能含逗號（data:;base64,...），所以從第一個能解析成 JSON 的 ,{ 開始。
  /// 也相容舊版快取裡已被百分號編碼的 `,%7B...%7D`。
  static (String, String)? _splitOptions(String s) {
    var from = 0;
    while (true) {
      final i = s.indexOf(RegExp(r',\s*(?:\{|%7[bB])'), from);
      if (i < 0) return null;
      var rest = s.substring(i + 1).trim();
      if (rest.startsWith('%7B') || rest.startsWith('%7b')) {
        try {
          rest = Uri.decodeComponent(rest);
        } catch (_) {}
      }
      if (rest.endsWith('}')) {
        try {
          if (lenientJson(rest) is Map) return (s.substring(0, i).trim(), rest);
        } catch (_) {}
      }
      from = i + 1;
    }
  }

  /// 下載原始位元組（朗讀引擎的音訊）。回傳（內容, Content-Type, 狀態碼）
  Future<(Uint8List, String, int)> getBytes({Duration timeout = const Duration(seconds: 30)}) async {
    if (url.startsWith('data:')) {
      final m = RegExp(r'^data:([^;,]*)[^,]*?;base64,(.*)$', dotAll: true).firstMatch(url);
      if (m != null) {
        final b64 = m.group(2)!.replaceAll(RegExp(r'\s'), '');
        return (Uint8List.fromList(base64.decode(b64.padRight((b64.length + 3) ~/ 4 * 4, '='))), m.group(1) ?? '', 200);
      }
    }
    var uri = Uri.parse(url);
    var m = method;
    var b = body;
    final explicitCookie = _headerValue(headers, 'cookie');
    for (var hop = 0; hop < 10; hop++) {
      final req = http.Request(m, uri)..followRedirects = false;
      headers.forEach((k, v) {
        if (k.toLowerCase() != 'cookie') req.headers[k] = v;
      });
      final cookie = CookieStore.merge(CookieStore.instance.getCookie(uri.toString()), explicitCookie ?? '');
      if (cookie.isNotEmpty) req.headers['Cookie'] = cookie;
      if (b != null && m != 'GET') {
        final isJson = b.trimLeft().startsWith('{') || b.trimLeft().startsWith('[');
        if (_headerValue(req.headers, 'content-type') == null) {
          req.headers['Content-Type'] = isJson ? 'application/json' : 'application/x-www-form-urlencoded';
        }
        req.bodyBytes = utf8.encode(b);
      }
      final streamed = await client.send(req).timeout(timeout);
      CookieStore.instance.saveResponse(uri.toString(), streamed.headers['set-cookie']);
      final code = streamed.statusCode;
      final location = streamed.headers['location'];
      if (const {301, 302, 303, 307, 308}.contains(code) && location != null) {
        await streamed.stream.drain<void>();
        uri = uri.resolve(location);
        if (code <= 303 && m != 'GET' && m != 'HEAD') {
          m = 'GET';
          b = null;
        }
        continue;
      }
      final bytes = await streamed.stream.toBytes().timeout(timeout);
      return (bytes, streamed.headers['content-type'] ?? '', code);
    }
    throw Exception('重新導向次數過多  $url');
  }

  /// [throwOnHttpError] 為 false 時 4xx/5xx 也回傳內容（java.ajax 的行為，與 Legado 相同：書源自己判斷）。
  Future<StrResponse> getStrResponse(
      {Duration timeout = const Duration(seconds: 15), bool throwOnHttpError = true, String? sourceRegex}) async {
    // webView：交給 App 用 WebView 載入（執行網頁的 JS）；有 sourceRegex 時回傳網頁載入的、符合的資源網址
    if (webView && !url.startsWith('data:')) {
      final wvHeaders = Map<String, String>.from(headers);
      final mergedCookie = CookieStore.merge(
        CookieStore.instance.getCookie(url),
        _headerValue(wvHeaders, 'cookie') ?? '',
      );
      if (mergedCookie.isNotEmpty) wvHeaders['Cookie'] = mergedCookie;
      final got = await JsEngine.host.webView(url, wvHeaders, webJs: webJs, sourceRegex: sourceRegex);
      if (got != null) return StrResponse(url, got);
    }
    // data: 網址不連網：Legado 把解出來的位元組轉成十六進位字串交給規則（書源再用 java.hexDecodeToString 還原）
    if (url.startsWith('data:')) {
      final m = RegExp(r'^data:[^,]*?;base64,([^,]*)').firstMatch(url);
      if (m != null) {
        final b64 = m.group(1)!.replaceAll(RegExp(r'\s'), '');
        final bytes = base64.decode(b64.padRight((b64.length + 3) ~/ 4 * 4, '='));
        return StrResponse(url, bytes.map((x) => x.toRadixString(16).padLeft(2, '0')).join());
      }
      final i = url.indexOf(',');
      return StrResponse(url, i < 0 ? '' : Uri.decodeComponent(url.substring(i + 1)));
    }
    var uri = Uri.parse(url);
    var m = method;
    var b = body;
    final explicitCookie = _headerValue(headers, 'cookie');
    for (var hop = 0; hop < 10; hop++) {
      final req = http.Request(m, uri)..followRedirects = false;
      headers.forEach((k, v) {
        if (k.toLowerCase() != 'cookie') req.headers[k] = v;
      });
      final cookie = CookieStore.merge(CookieStore.instance.getCookie(uri.toString()), explicitCookie ?? '');
      if (cookie.isNotEmpty) req.headers['Cookie'] = cookie;
      if (b != null && m != 'GET') {
        final isJson = b.trimLeft().startsWith('{') || b.trimLeft().startsWith('[');
        if (_headerValue(req.headers, 'content-type') == null) {
          req.headers['Content-Type'] = isJson ? 'application/json' : 'application/x-www-form-urlencoded';
        }
        req.bodyBytes = utf8.encode(b);
      }
      final streamed = await client.send(req).timeout(timeout);
      CookieStore.instance.saveResponse(uri.toString(), streamed.headers['set-cookie']);
      final code = streamed.statusCode;
      final location = streamed.headers['location'];
      if (const {301, 302, 303, 307, 308}.contains(code) && location != null) {
        await streamed.stream.drain<void>();
        uri = uri.resolve(location);
        if (code <= 303 && m != 'GET' && m != 'HEAD') {
          m = 'GET';
          b = null;
        }
        continue;
      }
      final bytes = await streamed.stream.toBytes().timeout(timeout);
      if (code >= 400 && throwOnHttpError) throw Exception('HTTP $code  $uri');
      final cs = charset ?? _charsetFrom(streamed.headers['content-type'], bytes);
      return StrResponse(uri.toString(), decodeBytes(bytes, cs), code: code, headers: streamed.headers);
    }
    throw Exception('重新導向次數過多  $url');
  }

  static String? _headerValue(Map<String, String> h, String name) {
    for (final e in h.entries) {
      if (e.key.toLowerCase() == name) return e.value;
    }
    return null;
  }

  // ───────────────────────── 編碼 ─────────────────────────

  static bool _isGbk(String? cs) {
    final c = (cs ?? '').toLowerCase();
    return c.contains('gbk') || c.contains('gb2312') || c.contains('gb18030');
  }

  static String decodeBytes(List<int> bytes, String? charset) {
    if (_isGbk(charset)) return gbk.decode(bytes);
    return utf8.decode(bytes, allowMalformed: true);
  }

  static String? _charsetFrom(String? contentType, List<int> bytes) {
    final m = RegExp(r'charset=([\w-]+)', caseSensitive: false).firstMatch(contentType ?? '');
    if (m != null) return m.group(1);
    final head = latin1.decode(bytes.take(2048).toList(), allowInvalid: true);
    final m2 = RegExp(r'''<meta[^>]+charset=["']?([\w-]+)''', caseSensitive: false).firstMatch(head);
    return m2?.group(1);
  }

  /// 把字串百分比編碼；已經編碼過的 %XX 保留。
  static String encodeComponent(String s, String? charset) {
    final sb = StringBuffer();
    final runes = s.runes.toList();
    for (var i = 0; i < runes.length; i++) {
      final r = runes[i];
      final ch = String.fromCharCode(r);
      if (RegExp(r'[A-Za-z0-9\-_.~]').hasMatch(ch)) {
        sb.write(ch);
      } else if (ch == '%' &&
          i + 2 < runes.length &&
          RegExp(r'[0-9A-Fa-f]{2}').hasMatch(String.fromCharCodes(runes.sublist(i + 1, i + 3)))) {
        sb.write(ch);
      } else {
        final bytes = _isGbk(charset) ? gbk.encode(ch) : utf8.encode(ch);
        for (final b in bytes) {
          sb.write('%${b.toRadixString(16).toUpperCase().padLeft(2, '0')}');
        }
      }
    }
    return sb.toString();
  }

  static String _encodeForm(String q, String? charset) {
    return q.split('&').map((kv) {
      final i = kv.indexOf('=');
      if (i < 0) return encodeComponent(kv, charset);
      return '${encodeComponent(kv.substring(0, i), charset)}=${encodeComponent(kv.substring(i + 1), charset)}';
    }).join('&');
  }

  static String _encodeQuery(String url, String? charset) {
    final q = url.indexOf('?');
    if (q < 0) return Uri.encodeFull(url);
    final hash = url.indexOf('#', q);
    final query = hash < 0 ? url.substring(q + 1) : url.substring(q + 1, hash);
    final rest = hash < 0 ? '' : url.substring(hash);
    return '${Uri.encodeFull(url.substring(0, q))}?${_encodeForm(query, charset)}$rest';
  }

  // ───────────────────────── 簡易算式（page*20-20 之類） ─────────────────────────

  static int? _evalArithmetic(String expr, int page) {
    final e = expr.replaceAll(RegExp(r'\bpage\b'), '$page').replaceAll(' ', '');
    if (!RegExp(r'^[\d+\-*/()]+$').hasMatch(e)) return null;
    try {
      final p = _Parser(e);
      final v = p.parseExpr();
      return p.pos == e.length ? v.floor() : null;
    } catch (_) {
      return null;
    }
  }
}

class _Parser {
  final String s;
  int pos = 0;
  _Parser(this.s);

  num parseExpr() {
    var v = parseTerm();
    while (pos < s.length && (s[pos] == '+' || s[pos] == '-')) {
      final op = s[pos++];
      final r = parseTerm();
      v = op == '+' ? v + r : v - r;
    }
    return v;
  }

  num parseTerm() {
    var v = parseFactor();
    while (pos < s.length && (s[pos] == '*' || s[pos] == '/')) {
      final op = s[pos++];
      final r = parseFactor();
      v = op == '*' ? v * r : v / r;
    }
    return v;
  }

  num parseFactor() {
    if (s[pos] == '(') {
      pos++;
      final v = parseExpr();
      pos++; // ')'
      return v;
    }
    if (s[pos] == '-') {
      pos++;
      return -parseFactor();
    }
    final start = pos;
    while (pos < s.length && RegExp(r'\d').hasMatch(s[pos])) {
      pos++;
    }
    return int.parse(s.substring(start, pos));
  }
}
