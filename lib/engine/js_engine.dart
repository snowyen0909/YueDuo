import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:fast_gbk/fast_gbk.dart';
import 'package:flutter_js/flutter_js.dart';
import 'package:html/dom.dart';

import '../models/book.dart';
import '../models/book_source.dart';
import 'analyze_rule.dart';
import 'analyze_url.dart';
import 'cookie_store.dart';
import 'kv_store.dart';

/// JS 規則需要一個還沒下載的網址（java.ajax / java.connect）。
/// 外層用 [JsEngine.run] 接住，下載後重跑同一段解析。
class NeedFetchException implements Exception {
  final List<PendingFetch> pending;
  NeedFetchException(this.pending);
  @override
  String toString() => 'NeedFetch(${pending.map((p) => p.spec).join(', ')})';
}

class PendingFetch {
  final String spec;
  final String baseUrl;
  final BookSource? source;
  PendingFetch(this.spec, this.baseUrl, this.source);
}

/// 執行書源 JS（對應 Legado 的 Rhino + JsExtensions）。
///
/// iOS 用系統內建的 JavaScriptCore，Android / Windows / Linux 用 QuickJS（由 flutter_js 提供）。
///
/// Legado 的 `java.ajax()` 是同步的，但 Flutter 的網路請求只能非同步。
/// 這裡的做法：JS 呼叫 ajax 時若網址還沒快取，就中斷並記下網址，
/// 外層 [run] 下載完成後重跑整段解析，第二次 ajax 就能直接拿到快取結果。
class JsEngine {
  JsEngine._();
  static final instance = JsEngine._();

  JavascriptRuntime? _rt;

  // 每次 eval 的上下文（JS 回呼 Dart 時用）
  AnalyzeRule? _ctx;
  BookSource? _source;
  String _baseUrl = '';

  int _depth = 0;
  final List<String> _bindingStack = [];
  final List<PendingFetch> _pending = [];

  /// ajax 快取：網址規格 → 回應
  final _cache = <String, _Cached>{}; // Dart 的 Map 字面值保留插入順序
  static const _cacheMax = 200;
  static const _cacheTtl = Duration(minutes: 10);

  /// java.put / java.get 的暫存變數
  final Map<String, String> _vars = {};

  /// 最近的 JS 錯誤與 java.log 輸出（除錯用）
  final List<String> logs = [];

  void _log(String s) {
    logs.add(s);
    if (logs.length > 200) logs.removeAt(0);
  }

  JavascriptRuntime get _runtime {
    final existing = _rt;
    if (existing != null) return existing;
    final rt = getJavascriptRuntime(xhr: false);
    rt.onMessage('legado', (dynamic msg) => _handle(msg));
    final r = rt.evaluate(_prelude);
    if (r.isError) _log('prelude error: ${r.stringResult}');
    _rt = rt;
    return rt;
  }

  // ───────────────────────── 對外 API ─────────────────────────

  /// 執行 JS，回傳 String / List / Map / num / bool / null。
  dynamic eval(
    String code, {
    dynamic result,
    String baseUrl = '',
    AnalyzeRule? ctx,
    BookSource? source,
    Book? book,
    BookChapter? chapter,
    String? key,
    int? page,
    String? nextChapterUrl,
  }) {
    final rt = _runtime;
    source ??= ctx?.source;
    book ??= ctx?.book;
    chapter ??= ctx?.chapter;
    key ??= ctx?.key;
    page ??= ctx?.page;

    final prev = (_ctx, _source, _baseUrl);
    _ctx = ctx;
    _source = source;
    _baseUrl = baseUrl;

    final bind = StringBuffer()
      ..write('result=${_lit(result)};')
      ..write('baseUrl=${jsonEncode(baseUrl)};')
      ..write('key=${jsonEncode(key ?? '')};')
      ..write('page=${page ?? 1};')
      ..write('source=__mkSource(${source == null ? 'null' : jsonEncode(_sourceJson(source))});')
      ..write('book=__mkBook(${book == null ? 'null' : jsonEncode(book.toJson())});')
      ..write('chapter=${chapter == null ? 'null' : jsonEncode({'title': chapter.title, 'url': chapter.url, 'index': chapter.index})};')
      ..write('title=${jsonEncode(chapter?.title ?? '')};')
      ..write('nextChapterUrl=${jsonEncode(nextChapterUrl ?? '')};')
      ..write('src=${_lit(_toJs(result) is String ? _toJs(result) : '')};');

    _depth++;
    _bindingStack.add(bind.toString());
    try {
      rt.evaluate(bind.toString());
      final wrapped = '(function(){var __r;try{__r=eval(${jsonEncode(code)});}catch(e){'
          r"var m=String((e&&e.message)||e);if(m.indexOf('__NEED_FETCH__')>=0)return '\u0001F';"
          r"return '\u0001E'+m+((e&&e.stack)?'\n'+e.stack:'');}"
          r"if(__r===undefined||__r===null)return '\u0001N';"
          r"if(typeof __r==='object'){try{return '\u0001J'+JSON.stringify(__r);}catch(e){return '\u0001S'+String(__r);}}"
          r"return '\u0001S'+String(__r);})()";
      final out = rt.evaluate(wrapped).stringResult;

      if (_pending.isNotEmpty) {
        final list = List.of(_pending);
        if (_depth == 1) _pending.clear();
        throw NeedFetchException(list);
      }
      if (!out.startsWith('\u0001') || out.length < 2) {
        _log('JS 執行失敗：$out');
        return null;
      }
      final tag = out[1];
      final body = out.substring(2);
      switch (tag) {
        case 'S':
          return body;
        case 'J':
          return jsonDecode(body);
        case 'E':
          _log('JS 錯誤：$body\n程式碼：${code.length > 300 ? '${code.substring(0, 300)}…' : code}');
          return null;
        default:
          return null;
      }
    } finally {
      _depth--;
      _bindingStack.removeLast();
      _ctx = prev.$1;
      _source = prev.$2;
      _baseUrl = prev.$3;
      // 巢狀呼叫結束後，把外層的變數還原
      if (_bindingStack.isNotEmpty) rt.evaluate(_bindingStack.last);
    }
  }

  /// 執行一段可能用到 java.ajax 的解析程式；遇到未下載的網址就下載後重跑。
  static Future<T> run<T>(FutureOr<T> Function() f) async {
    for (var i = 0; i < 40; i++) {
      try {
        return await f();
      } on NeedFetchException catch (e) {
        await instance._prefetch(e.pending);
      }
    }
    throw Exception('JS 需要的網頁太多（超過 40 次 ajax）');
  }

  Future<void> _prefetch(List<PendingFetch> list) async {
    final seen = <String>{};
    await Future.wait(list.where((p) => seen.add(p.spec)).map((p) async {
      try {
        final res = await run(() => AnalyzeUrl(
              p.spec,
              baseUrl: p.baseUrl,
              headers: p.source?.headers ?? const {},
              source: p.source,
            ).getStrResponse());
        _putCache(p.spec, res);
      } catch (e) {
        _log('ajax 失敗 ${p.spec}：$e');
        _putCache(p.spec, StrResponse(p.spec, '', code: 0));
      }
    }));
  }

  void _putCache(String spec, StrResponse r) {
    _cache.remove(spec);
    _cache[spec] = _Cached(r, DateTime.now());
    while (_cache.length > _cacheMax) {
      _cache.remove(_cache.keys.first);
    }
  }

  StrResponse? _getCache(String spec) {
    final c = _cache[spec];
    if (c == null) return null;
    if (DateTime.now().difference(c.time) > _cacheTtl) {
      _cache.remove(spec);
      return null;
    }
    return c.res;
  }

  void clearCache() => _cache.clear();

  /// 書源登入後保存的標頭（source.putLoginHeader 存的 JSON）。
  static Map<String, String>? loginHeaderOf(String sourceUrl) {
    final s = KvStore.instance.get('loginHeader_$sourceUrl');
    if (s == null || s.trim().isEmpty) return null;
    try {
      final m = jsonDecode(s);
      if (m is Map) return m.map((k, v) => MapEntry('$k', '$v'));
    } catch (_) {}
    return null;
  }

  // ───────────────────────── JS → Dart ─────────────────────────

  String _handle(dynamic msg) {
    try {
      final m = msg is String ? jsonDecode(msg) : msg;
      final name = '${m['n']}';
      final a = (m['a'] as List?) ?? const [];
      final r = _dispatch(name, a);
      if (r == null) return 'N';
      if (r is String) return 'S$r';
      return 'J${jsonEncode(r)}';
    } on NeedFetchException {
      return 'F';
    } catch (e) {
      return 'E$e';
    }
  }

  String _s(List a, int i, [String d = '']) => i < a.length && a[i] != null ? '${a[i]}' : d;

  dynamic _dispatch(String name, List a) {
    switch (name) {
      // 網路
      case 'ajax':
        return _ajax(_s(a, 0))?.body;
      case 'connect':
        final r = _ajax(_s(a, 0));
        return r == null ? null : {'body': r.body, 'url': r.url, 'code': r.code, 'headers': r.headers};
      case 'ajaxAll':
        final urls = (a.isNotEmpty ? a[0] as List : const []).map((e) => '$e').toList();
        final rs = urls.map(_ajaxNoThrow).toList();
        if (_pending.isNotEmpty) throw NeedFetchException(List.of(_pending));
        return rs.map((r) => {'body': r!.body, 'url': r.url, 'code': r.code, 'headers': r.headers}).toList();

      // 變數
      case 'get':
        return _vars[_s(a, 0)] ?? '';
      case 'put':
        final k = _s(a, 0);
        if (a.length < 2 || a[1] == null) {
          _vars.remove(k);
        } else {
          _vars[k] = '${a[1]}';
        }
        return null;

      // 規則
      case 'getString':
        final c = _ctxFor(a.length > 1 ? a[1] : null);
        return c?.getString(_s(a, 0), isUrl: a.length > 2 && a[2] == true) ?? '';
      case 'getStringList':
        final c = _ctxFor(a.length > 1 ? a[1] : null);
        return c?.getStringList(_s(a, 0), isUrl: a.length > 2 && a[2] == true) ?? <String>[];
      case 'getElements':
        final c = _ctxFor(null);
        return (c?.getElements(_s(a, 0)) ?? []).map(_toJs).toList();
      case 'setContent':
        _ctx?.setContent(a.isNotEmpty ? a[0] : '');
        if (a.length > 1 && a[1] != null) _ctx?.baseUrl = '${a[1]}';
        return null;

      // 編碼
      case 'base64Decode':
        final bytes = base64.decode(_padB64(_s(a, 0)));
        return AnalyzeUrl.decodeBytes(bytes, _s(a, 1, 'utf-8'));
      case 'base64Encode':
        return base64.encode(utf8.encode(_s(a, 0)));
      case 'md5Encode':
        return md5.convert(utf8.encode(_s(a, 0))).toString();
      case 'md5Encode16':
        return md5.convert(utf8.encode(_s(a, 0))).toString().substring(8, 24);
      case 'digestHex':
        final input = utf8.encode(_s(a, 0));
        final alg = _s(a, 1, 'MD5').toUpperCase().replaceAll('-', '');
        final h = switch (alg) {
          'SHA1' => sha1.convert(input),
          'SHA256' => sha256.convert(input),
          'SHA512' => sha512.convert(input),
          _ => md5.convert(input),
        };
        return h.toString();
      case 'encodeURI':
        return AnalyzeUrl.encodeComponent(_s(a, 0), _s(a, 1, 'utf-8'));
      case 'hexDecodeToString':
        final hex = _s(a, 0);
        final bytes = [for (var i = 0; i + 1 < hex.length; i += 2) int.parse(hex.substring(i, i + 2), radix: 16)];
        return utf8.decode(bytes, allowMalformed: true);
      case 'hexEncodeToString':
        return utf8.encode(_s(a, 0)).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
      case 'strToBytes':
        final cs = _s(a, 1, 'utf-8').toLowerCase();
        return cs.contains('gb') ? gbk.encode(_s(a, 0)) : utf8.encode(_s(a, 0));
      case 'bytesToStr':
        final list = (a.isNotEmpty ? a[0] as List : const []).map((e) => (e as num).toInt() & 0xff).toList();
        return AnalyzeUrl.decodeBytes(list, _s(a, 1, 'utf-8'));
      case 'htmlFormat':
        return HtmlFormatter.format(_s(a, 0));
      case 'timeFormat':
        final t = DateTime.fromMillisecondsSinceEpoch((a.isNotEmpty ? a[0] as num : 0).toInt());
        return _fmt(t);
      case 'timeFormatUTC':
        final ms = (a.isNotEmpty ? a[0] as num : 0).toInt();
        final shift = (a.length > 2 ? a[2] as num : 0).toInt();
        final t = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).add(Duration(hours: shift));
        return _fmt(t, a.length > 1 ? '${a[1]}' : 'yyyy-MM-dd HH:mm:ss');
      case 'uuid':
        final r = Random();
        String hex(int n) => List.generate(n, (_) => r.nextInt(16).toRadixString(16)).join();
        return '${hex(8)}-${hex(4)}-4${hex(3)}-${(8 + r.nextInt(4)).toRadixString(16)}${hex(3)}-${hex(12)}';
      case 'ua':
        return AnalyzeUrl.defaultUA;
      case 'log':
        _log('[js] ${_s(a, 0)}');
        return null;

      // Cookie
      case 'cookieGet':
        return CookieStore.instance.getCookie(_s(a, 0));
      case 'cookieKey':
        return CookieStore.instance.getKey(_s(a, 0), _s(a, 1));
      case 'cookieSet':
        CookieStore.instance.setCookie(_s(a, 0), _s(a, 1));
        return null;
      case 'cookieReplace':
        CookieStore.instance.replaceCookie(_s(a, 0), _s(a, 1));
        return null;
      case 'cookieRemove':
        CookieStore.instance.removeCookie(_s(a, 0));
        return null;

      // cache
      case 'cacheGet':
        return KvStore.instance.get('cache_${_s(a, 0)}');
      case 'cachePut':
        KvStore.instance.put('cache_${_s(a, 0)}', a.length > 1 && a[1] != null ? '${a[1]}' : null,
            seconds: a.length > 2 && a[2] is num ? (a[2] as num).toInt() : 0);
        return null;

      // 書源變數
      case 'srcVarGet':
        return KvStore.instance.get('srcVar_${_s(a, 0)}') ?? '';
      case 'srcVarSet':
        KvStore.instance.put('srcVar_${_s(a, 0)}', a.length > 1 && a[1] != null ? '${a[1]}' : null);
        return null;
      case 'srcGet':
        return KvStore.instance.get('src_${_s(a, 0)}_${_s(a, 1)}') ?? '';
      case 'srcPut':
        KvStore.instance.put('src_${_s(a, 0)}_${_s(a, 1)}', _s(a, 2));
        return null;
      case 'loginHeaderGet':
        return KvStore.instance.get('loginHeader_${_s(a, 0)}');
      case 'loginHeaderPut':
        KvStore.instance.put('loginHeader_${_s(a, 0)}', _s(a, 1));
        return null;
      case 'loginInfoGet':
        return KvStore.instance.get('loginInfo_${_s(a, 0)}');
      case 'loginInfoPut':
        KvStore.instance.put('loginInfo_${_s(a, 0)}', _s(a, 1));
        return null;
    }
    throw Exception('不支援的函式 java.$name');
  }

  StrResponse? _ajaxNoThrow(String spec) {
    final hit = _getCache(spec);
    if (hit != null) return hit;
    _pending.add(PendingFetch(spec, _baseUrl.isNotEmpty ? _baseUrl : (_source?.url ?? ''), _source));
    return null;
  }

  StrResponse? _ajax(String spec) {
    final r = _ajaxNoThrow(spec);
    if (r == null) throw NeedFetchException(List.of(_pending));
    return r;
  }

  AnalyzeRule? _ctxFor(dynamic content) {
    final c = _ctx;
    if (content == null) return c;
    return AnalyzeRule(content, baseUrl: c?.baseUrl ?? _baseUrl)..copyContextFrom(c);
  }

  // ───────────────────────── 轉換 ─────────────────────────

  static String _padB64(String s) {
    s = s.trim().replaceAll(RegExp(r'\s'), '').replaceAll('-', '+').replaceAll('_', '/');
    return s.padRight((s.length + 3) ~/ 4 * 4, '=');
  }

  static String _fmt(DateTime t, [String pattern = 'yyyy-MM-dd HH:mm:ss']) {
    String two(int v) => v.toString().padLeft(2, '0');
    return pattern
        .replaceAll('yyyy', '${t.year}')
        .replaceAll('MM', two(t.month))
        .replaceAll('dd', two(t.day))
        .replaceAll('HH', two(t.hour))
        .replaceAll('mm', two(t.minute))
        .replaceAll('ss', two(t.second));
  }

  static Map<String, dynamic> _sourceJson(BookSource s) => {
        'bookSourceUrl': s.url,
        'bookSourceName': s.name,
        'bookSourceGroup': s.group,
        'header': s.raw['header'] ?? '',
        'loginUrl': s.raw['loginUrl'] ?? '',
      };

  /// 把 Dart 物件轉成可放進 JS 的值；HTML 節點轉成 HTML 字串。
  static dynamic _toJs(dynamic v) {
    if (v is Document) return v.documentElement?.outerHtml ?? '';
    if (v is Element) return v.outerHtml;
    if (v is Node) return v.text ?? '';
    if (v is List) return v.map(_toJs).toList();
    if (v is Map) return v.map((k, val) => MapEntry('$k', _toJs(val)));
    return v;
  }

  static String _lit(dynamic v) {
    try {
      return jsonEncode(_toJs(v));
    } catch (_) {
      return jsonEncode('$v');
    }
  }

  // ───────────────────────── JS 端的 java / cookie / cache / source 物件 ─────────────────────────

  static const _prelude = r'''
var result, baseUrl, key, page, source, book, chapter, title, src, nextChapterUrl;
var __legado = (function () {
  function call(n, a) {
    var r = sendMessage('legado', JSON.stringify({ n: n, a: a || [] }));
    if (r === undefined || r === null) return null;
    r = String(r);
    var t = r.charAt(0), v = r.substring(1);
    if (t === 'S') return v;
    if (t === 'J') return JSON.parse(v);
    if (t === 'F') throw new Error('__NEED_FETCH__');
    if (t === 'E') throw new Error(v);
    return null;
  }
  function resp(o) {
    o = o || { body: '', url: '', code: 0, headers: {} };
    return {
      body: function () { return o.body; },
      url: function () { return o.url; },
      code: function () { return o.code; },
      statusCode: function () { return o.code; },
      headers: function () { return o.headers || {}; },
      header: function (k) { return (o.headers || {})[String(k).toLowerCase()] || null; },
      toString: function () { return o.body; }
    };
  }
  function opt(url, o) { return String(url) + ',' + JSON.stringify(o); }
  function hdr(h) { return typeof h === 'string' ? JSON.parse(h) : (h || {}); }
  return { call: call, resp: resp, opt: opt, hdr: hdr };
})();
var java = {
  ajax: function (u) { return __legado.call('ajax', [String(Array.isArray(u) ? u[0] : u)]); },
  ajaxAll: function (us) { return __legado.call('ajaxAll', [us.map(String)]).map(__legado.resp); },
  connect: function (u, h) {
    var s = h ? __legado.opt(u, { headers: __legado.hdr(h) }) : String(u);
    return __legado.resp(__legado.call('connect', [s]));
  },
  get: function (a, h) {
    if (arguments.length >= 2) return __legado.resp(__legado.call('connect', [__legado.opt(a, { headers: __legado.hdr(h) })]));
    return __legado.call('get', [String(a)]);
  },
  post: function (u, b, h) {
    return __legado.resp(__legado.call('connect', [__legado.opt(u, { method: 'POST', body: String(b), headers: __legado.hdr(h) })]));
  },
  put: function (k, v) { __legado.call('put', [String(k), v == null ? null : String(v)]); return v; },
  getString: function (r, c, u) { return __legado.call('getString', [String(r), c === undefined ? null : c, !!u]); },
  getStringList: function (r, c, u) { return __legado.call('getStringList', [String(r), c === undefined ? null : c, !!u]); },
  getElements: function (r) { return __legado.call('getElements', [String(r)]); },
  getElement: function (r) { var l = __legado.call('getElements', [String(r)]); return l && l.length ? l[0] : null; },
  setContent: function (c, b) { __legado.call('setContent', [c, b == null ? null : String(b)]); },
  base64Decode: function (s, cs) { return __legado.call('base64Decode', [String(s), typeof cs === 'string' ? cs : 'utf-8']); },
  base64Encode: function (s) { return __legado.call('base64Encode', [String(s)]); },
  md5Encode: function (s) { return __legado.call('md5Encode', [String(s)]); },
  md5Encode16: function (s) { return __legado.call('md5Encode16', [String(s)]); },
  digestHex: function (s, a) { return __legado.call('digestHex', [String(s), String(a || 'MD5')]); },
  encodeURI: function (s, e) { return __legado.call('encodeURI', [String(s), e || 'utf-8']); },
  hexDecodeToString: function (s) { return __legado.call('hexDecodeToString', [String(s)]); },
  hexEncodeToString: function (s) { return __legado.call('hexEncodeToString', [String(s)]); },
  strToBytes: function (s, cs) { return __legado.call('strToBytes', [String(s), cs || 'utf-8']); },
  bytesToStr: function (b, cs) { return __legado.call('bytesToStr', [Array.prototype.slice.call(b), cs || 'utf-8']); },
  htmlFormat: function (s) { return __legado.call('htmlFormat', [String(s)]); },
  timeFormat: function (t) { return __legado.call('timeFormat', [Number(t)]); },
  timeFormatUTC: function (t, f, h) { return __legado.call('timeFormatUTC', [Number(t), f || 'yyyy-MM-dd HH:mm:ss', Number(h || 0)]); },
  getCookie: function (t, k) { return k ? cookie.getKey(t, k) : cookie.getCookie(t); },
  randomUUID: function () { return __legado.call('uuid', []); },
  androidId: function () { return 'legado-flutter'; },
  deviceID: function () { return 'legado-flutter'; },
  getWebViewUA: function () { return __legado.call('ua', []); },
  t2s: function (s) { return s; },
  s2t: function (s) { return s; },
  log: function (m) { __legado.call('log', [String(m)]); return m; },
  logType: function (m) { __legado.call('log', [typeof m]); },
  toast: function (m) { __legado.call('log', [String(m)]); },
  longToast: function (m) { __legado.call('log', [String(m)]); }
};
var cookie = {
  getCookie: function (t) { return __legado.call('cookieGet', [String(t)]); },
  getKey: function (t, k) { return __legado.call('cookieKey', [String(t), String(k)]); },
  setCookie: function (t, c) { __legado.call('cookieSet', [String(t), String(c)]); },
  replaceCookie: function (t, c) { __legado.call('cookieReplace', [String(t), String(c)]); },
  removeCookie: function (t) { __legado.call('cookieRemove', [String(t)]); }
};
var cache = {
  get: function (k) { return __legado.call('cacheGet', [String(k)]); },
  put: function (k, v, t) { __legado.call('cachePut', [String(k), v == null ? null : String(v), Number(t || 0)]); },
  getFromMemory: function (k) { return cache.get(k); },
  putMemory: function (k, v) { cache.put(k, v, 0); },
  delete: function (k) { __legado.call('cachePut', [String(k), null, 0]); }
};
function __mkSource(o) {
  if (!o) return null;
  var u = o.bookSourceUrl;
  o.getKey = function () { return u; };
  o.getVariable = function () { return __legado.call('srcVarGet', [u]); };
  o.setVariable = function (v) { __legado.call('srcVarSet', [u, v == null ? null : String(v)]); };
  o.get = function (k) { return __legado.call('srcGet', [u, String(k)]); };
  o.put = function (k, v) { __legado.call('srcPut', [u, String(k), String(v)]); return v; };
  o.getLoginHeader = function () { return __legado.call('loginHeaderGet', [u]); };
  o.putLoginHeader = function (h) { __legado.call('loginHeaderPut', [u, String(h)]); };
  o.getLoginInfo = function () { return __legado.call('loginInfoGet', [u]); };
  o.putLoginInfo = function (h) { __legado.call('loginInfoPut', [u, String(h)]); };
  o.getLoginInfoMap = function () { try { return JSON.parse(o.getLoginInfo() || '{}'); } catch (e) { return {}; } };
  return o;
}
function __mkBook(o) {
  if (!o) return null;
  o.getVariable = function (k) { return __legado.call('srcGet', ['book:' + o.bookUrl, String(k || '')]); };
  o.putVariable = function (k, v) { __legado.call('srcPut', ['book:' + o.bookUrl, String(k), String(v)]); };
  return o;
}
''';
}

class _Cached {
  final StrResponse res;
  final DateTime time;
  _Cached(this.res, this.time);
}
