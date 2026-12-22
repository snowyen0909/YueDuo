import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:fast_gbk/fast_gbk.dart';
import 'package:flutter_js/flutter_js.dart';
import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;

import '../models/book.dart';
import '../models/book_source.dart';
import 'analyze_rule.dart';
import 'analyze_url.dart';
import 'cookie_store.dart';
import 'crypto_util.dart';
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

  /// 'ajax'：下載網頁；'browser'：開內建瀏覽器等使用者按 ✓（startBrowserAwait）
  final String kind;
  final String title;
  PendingFetch(this.spec, this.baseUrl, this.source, {this.kind = 'ajax', this.title = ''});
}

/// JS 需要 App 介面配合的動作（由 UI 層實作並設定到 [JsEngine.host]）。
abstract class JsHost {
  void toast(String msg, {bool long = false});

  /// 開啟內建瀏覽器（不等待）
  void openBrowser(String url, String title, {String? html});

  /// 開啟內建瀏覽器並等使用者按 ✓，回傳頁面最後的 HTML；取消回傳 null。
  Future<String?> browserAwait(String url, String title, {String? html});

  /// 顯示驗證碼圖片讓使用者輸入（java.getVerificationCode）；取消回傳 null
  Future<String?> verificationCode(String imageUrl) async => null;

  /// 在背景用 WebView 載入網頁：回傳 [webJs] 的結果（預設整頁 HTML）；
  /// 有 [sourceRegex] 時回傳網頁載入的第一個符合的資源網址（例如音訊檔）。不支援時回傳 null。
  Future<String?> webView(String url, Map<String, String> headers, {String? webJs, String? sourceRegex}) async => null;

  /// 發現頁需要重新整理
  void refreshExplore(String sourceUrl);

  /// 用指定關鍵字搜尋
  void searchBook(String key, {String? sourceUrl});
}

class _LogHost implements JsHost {
  @override
  Future<String?> verificationCode(String imageUrl) async => null;
  @override
  Future<String?> webView(String url, Map<String, String> headers, {String? webJs, String? sourceRegex}) async => null;
  @override
  void toast(String msg, {bool long = false}) => JsEngine.instance.logs.add('[toast] $msg');
  @override
  void openBrowser(String url, String title, {String? html}) => JsEngine.instance.logs.add('[browser] $title $url');
  @override
  Future<String?> browserAwait(String url, String title, {String? html}) async => null;
  @override
  void refreshExplore(String sourceUrl) {}
  @override
  void searchBook(String key, {String? sourceUrl}) {}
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

  /// 本次執行已遇到未下載的網址：之後的寫入一律忽略（結果會被丟掉並重跑）
  bool _tainted = false;

  /// 本次執行產生、要等執行成功才送出的介面動作（提示、開瀏覽器…）
  final List<void Function(JsHost)> _effects = [];

  /// 介面動作的實作，由 App 設定
  static JsHost host = _LogHost();

  /// ajax / 瀏覽器結果快取，以每次 [run] 為範圍（同一個操作重跑時共用，操作結束就丟掉）
  final Map<int, Map<String, StrResponse>> _scopes = {};
  int _scope = 0;
  int _scopeSeq = 0;

  /// 每個 run 範圍開始的時間：重跑腳本時 Date.now()／Math.random() 要得到同樣的值，
  /// 否則帶時間戳的簽名網址每次都不同，快取永遠對不上（會一直重跑到超過次數）
  final _scopeTime = <int, int>{};
  int _uuidN = 0;

  /// 目前已載入到 JS 全域的 jsLib（書源網址 + 內容雜湊）
  String _libKey = '';

  /// 一般解析時要看到的 infoMap（發現頁按鈕）
  Map<String, dynamic>? _infoMap;

  /// org.jsoup 相容層：JS 端拿到的是編號，實際節點放在這裡（每次最外層 eval 結束後清空）
  final Map<int, Node> _nodes = {};
  int _nodeSeq = 0;

  int _keep(Node n) {
    _nodes[++_nodeSeq] = n;
    return _nodeSeq;
  }

  List<Node> _nodesOf(dynamic ids) =>
      (ids is List ? ids : [ids]).map((i) => _nodes[(i as num).toInt()]).whereType<Node>().toList();

  /// java.put / java.get 的暫存變數
  final Map<String, String> _vars = {};

  /// 最近的 JS 錯誤與 java.log 輸出（除錯用）
  final List<String> logs = [];

  /// 給其他模組（例如 Aidoku 書源）寫除錯日誌
  void log(String s) => _log(s);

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
    Map<String, dynamic>? infoMap,
  }) {
    final rt = _runtime;
    if (infoMap != null) _infoMap = infoMap;
    source ??= ctx?.source;
    book ??= ctx?.book;
    chapter ??= ctx?.chapter;
    key ??= ctx?.key;
    page ??= ctx?.page;

    final prev = (_ctx, _source, _baseUrl);
    _ctx = ctx;
    _source = source;
    _baseUrl = baseUrl;
    if (_depth == 0) {
      _tainted = false;
      _effects.clear();
    }
    if (source != null) _ensureLib(rt, source);
    final bookJson = book == null ? null : _bookJson(book);

    final bind = StringBuffer();
    if (_depth == 0) {
      bind.write('__clockReset(${_scopeTime[_scope] ?? 0});');
      _uuidN = 0;
    }
    bind
      ..write('result=__mapify(${_lit(result)});')
      ..write('baseUrl=${jsonEncode(baseUrl)};')
      ..write('key=${jsonEncode(key ?? '')};')
      ..write('page=${page ?? 1};')
      ..write('source=__mkSource(${source == null ? 'null' : jsonEncode(_sourceJson(source))});')
      ..write('book=__mkBook(${bookJson == null ? 'null' : jsonEncode(bookJson)});')
      ..write('infoMap=__mkInfo(${jsonEncode(_infoMap ?? {})});')
      ..write('chapter=${chapter == null ? 'null' : jsonEncode({'title': chapter.title, 'url': chapter.url, 'index': chapter.index})};')
      ..write('title=${jsonEncode(chapter?.title ?? '')};')
      ..write('nextChapterUrl=${jsonEncode(nextChapterUrl ?? '')};')
      ..write('src=${_lit(_toJs(result) is String ? _toJs(result) : '')};');

    _depth++;
    _bindingStack.add(bind.toString());
    try {
      rt.evaluate(bind.toString());
      final wrapped = '(function(){var __r;try{__r=eval(${jsonEncode(rhinoSyntax(code))});}catch(e){'
          r"var m=String((e&&e.message)||e);if(m.indexOf('__NEED_FETCH__')>=0)return '\u0001F';"
          r"return '\u0001E'+m+((e&&e.stack)?'\n'+e.stack:'');}"
          r"if(__r===undefined||__r===null)return '\u0001N';"
          r"if(typeof __r==='object'){try{return '\u0001J'+JSON.stringify(__r);}catch(e){return '\u0001S'+String(__r);}}"
          r"return '\u0001S'+String(__r);})()";
      final out = rt.evaluate(wrapped).stringResult;

      if (_pending.isNotEmpty || _tainted) {
        final list = List.of(_pending);
        if (_depth == 1) {
          _pending.clear();
          _effects.clear();
        }
        throw NeedFetchException(list);
      }
      if (book != null && bookJson != null) _writeBackBook(rt, book, bookJson);
      if (_depth == 1 && _effects.isNotEmpty) {
        final fx = List.of(_effects);
        _effects.clear();
        // 介面動作延後到目前的同步解析結束後再做
        scheduleMicrotask(() {
          for (final f in fx) {
            try {
              f(host);
            } catch (_) {}
          }
        });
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
      if (_depth == 0) _nodes.clear();
      _ctx = prev.$1;
      _source = prev.$2;
      _baseUrl = prev.$3;
      // 巢狀呼叫結束後，把外層的變數還原
      if (_bindingStack.isNotEmpty) rt.evaluate(_bindingStack.last);
    }
  }

  /// 執行一段可能用到 java.ajax 的解析程式；遇到未下載的網址就下載後重跑。
  /// 同一次 run 裡下載過的內容會保留到 run 結束。
  static Future<T> run<T>(FutureOr<T> Function() f) async {
    final e = instance;
    final id = ++e._scopeSeq;
    e._scopes[id] = {};
    e._scopeTime[id] = DateTime.now().millisecondsSinceEpoch;
    try {
      for (var i = 0; i < 60; i++) {
        final saved = e._scope;
        e._scope = id;
        try {
          return await f();
        } on NeedFetchException catch (ex) {
          e._scope = saved;
          await e._prefetch(id, ex.pending);
        } finally {
          e._scope = saved;
        }
      }
      throw Exception('JS 需要的網頁太多（超過 60 次 ajax）');
    } finally {
      e._scopes.remove(id);
      e._scopeTime.remove(id);
    }
  }

  Future<void> _prefetch(int scope, List<PendingFetch> list) async {
    final seen = <String>{};
    final cache = _scopes[scope] ?? _scopes.putIfAbsent(0, () => {});
    await Future.wait(list.where((p) => seen.add('${p.kind}|${p.spec}')).map((p) async {
      if (p.kind == 'captcha') {
        final code = await host.verificationCode(p.spec);
        cache['captcha|${p.spec}'] = code == null ? StrResponse(p.spec, '', code: -1) : StrResponse(p.spec, code, code: 200);
        return;
      }
      if (p.kind == 'browser') {
        final html = _dataHtml(p.spec);
        final body = await host.browserAwait(html == null ? p.spec : 'about:blank', p.title, html: html);
        cache['browser|${p.spec}|${p.title}'] =
            body == null ? StrResponse(p.spec, '', code: -1) : StrResponse(p.spec, body, code: 200);
        return;
      }
      try {
        final res = await run(() => AnalyzeUrl(
              p.spec,
              baseUrl: p.baseUrl,
              headers: p.source?.headers ?? const {},
              source: p.source,
            ).getStrResponse(throwOnHttpError: false));
        cache[p.spec] = res;
      } catch (err) {
        _log('ajax 失敗 ${p.spec}：$err');
        cache[p.spec] = StrResponse(p.spec, '', code: 0);
      }
    }));
  }

  /// data:text/html;base64,... → HTML 內容
  static String? _dataHtml(String url) {
    final m = RegExp(r'^data:[^,]*?;base64,([^,]+)').firstMatch(url.trim());
    if (m == null) return null;
    try {
      return utf8.decode(SymmetricCrypto.base64Decode(m.group(1)!), allowMalformed: true);
    } catch (_) {
      return null;
    }
  }

  StrResponse? _getCache(String spec) => (_scopes[_scope] ?? _scopes[0])?[spec];

  void clearCache() => _scopes.clear();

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
        return (_ctx?.variables ?? _vars)[_s(a, 0)] ?? '';
      case 'put':
        if (!_canWrite) return null;
        final k = _s(a, 0);
        if (a.length < 2 || a[1] == null) {
          (_ctx?.variables ?? _vars).remove(k);
        } else {
          (_ctx?.variables ?? _vars)[k] = '${a[1]}';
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
        final els = _ctxFor(null)?.getElements(_s(a, 0)) ?? [];
        if (els.isNotEmpty && els.every((e) => e is Node)) {
          return {'__ids': els.map((e) => _keep(e as Node)).toList()};
        }
        return els.map(_toJs).toList();
      case 'setContent':
        if (!_canWrite) return null;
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
        final st = _scopeTime[_scope];
        final r = st == null ? Random() : Random(st + 7919 * (_uuidN++));
        String hex(int n) => List.generate(n, (_) => r.nextInt(16).toRadixString(16)).join();
        return '${hex(8)}-${hex(4)}-4${hex(3)}-${(8 + r.nextInt(4)).toRadixString(16)}${hex(3)}-${hex(12)}';
      case 'ua':
        return AnalyzeUrl.defaultUA;
      case 'log':
        if (_canWrite) _log('[js] ${_s(a, 0)}');
        return null;
      case 'toast':
        final msg = _s(a, 0).trim();
        final long = a.length > 1 && a[1] == true;
        if (msg.isNotEmpty) _effect((h) => h.toast(msg, long: long));
        return null;
      case 'startBrowser':
        final url = _s(a, 0), title = _s(a, 1);
        _effect((h) => h.openBrowser(url, title, html: _dataHtml(url)));
        return null;
      case 'getVerificationCode':
        final img = _s(a, 0);
        final got = _getCache('captcha|$img');
        if (got != null) return got.code == -1 ? '' : got.body;
        if (!_tainted) _pending.add(PendingFetch(img, _baseUrl, _source, kind: 'captcha'));
        _tainted = true;
        throw NeedFetchException(List.of(_pending));
      case 'startBrowserAwait':
        final url = _s(a, 0), title = _s(a, 1);
        final hit = _getCache('browser|$url|$title');
        if (hit != null) {
          if (hit.code == -1) throw Exception('使用者取消');
          return {'body': hit.body, 'url': url, 'code': 200, 'headers': {}};
        }
        if (!_tainted) _pending.add(PendingFetch(url, _baseUrl, _source, kind: 'browser', title: title));
        _tainted = true;
        throw NeedFetchException(List.of(_pending));
      case 'refreshExplore':
        final u = _source?.url ?? '';
        _effect((h) => h.refreshExplore(u));
        return null;
      case 'searchBook':
        final k = _s(a, 0);
        final u = _source?.url;
        _effect((h) => h.searchBook(k, sourceUrl: u));
        return null;
      case 'deviceId':
        var id = KvStore.instance.get('deviceId');
        if (id == null) {
          final r = Random.secure();
          id = List.generate(16, (_) => r.nextInt(16).toRadixString(16)).join();
          KvStore.instance.put('deviceId', id);
        }
        return id;

      // Cookie
      case 'cookieGet':
        return CookieStore.instance.getCookie(_s(a, 0));
      case 'cookieKey':
        return CookieStore.instance.getKey(_s(a, 0), _s(a, 1));
      case 'cookieSet':
        if (!_canWrite) return null;
        CookieStore.instance.setCookie(_s(a, 0), _s(a, 1));
        return null;
      case 'cookieReplace':
        if (!_canWrite) return null;
        CookieStore.instance.replaceCookie(_s(a, 0), _s(a, 1));
        return null;
      case 'cookieRemove':
        if (!_canWrite) return null;
        CookieStore.instance.removeCookie(_s(a, 0));
        return null;

      // cache
      case 'cacheGet':
        return KvStore.instance.get('cache_${_s(a, 0)}');
      case 'cachePut':
        if (!_canWrite) return null;
        KvStore.instance.put('cache_${_s(a, 0)}', a.length > 1 && a[1] != null ? '${a[1]}' : null,
            seconds: a.length > 2 && a[2] is num ? (a[2] as num).toInt() : 0);
        return null;

      // 書源變數
      case 'srcVarGet':
        return KvStore.instance.get('srcVar_${_s(a, 0)}') ?? '';
      case 'srcVarSet':
        if (!_canWrite) return null;
        KvStore.instance.put('srcVar_${_s(a, 0)}', a.length > 1 && a[1] != null ? '${a[1]}' : null);
        return null;
      case 'srcGet':
        return KvStore.instance.get('src_${_s(a, 0)}_${_s(a, 1)}') ?? '';
      case 'srcPut':
        if (!_canWrite) return null;
        KvStore.instance.put('src_${_s(a, 0)}_${_s(a, 1)}', _s(a, 2));
        return null;
      case 'loginHeaderGet':
        return KvStore.instance.get('loginHeader_${_s(a, 0)}');
      case 'loginHeaderPut':
        if (!_canWrite) return null;
        KvStore.instance.put('loginHeader_${_s(a, 0)}', _s(a, 1));
        return null;
      case 'loginInfoGet':
        return KvStore.instance.get('loginInfo_${_s(a, 0)}');
      case 'loginInfoPut':
        if (!_canWrite) return null;
        KvStore.instance.put('loginInfo_${_s(a, 0)}', _s(a, 1));
        return null;

      // 加解密
      case 'symDecrypt': // [transformation, key, iv, data, keyEnc, outType]
        final c = _sym(a);
        final out = c.decrypt(SymmetricCrypto.decodeInput(a[3]));
        return _s(a, 5) == 'bytes' ? out.toList() : utf8.decode(out, allowMalformed: true);
      case 'symEncrypt':
        final c = _sym(a);
        final data = a[3] is List ? (a[3] as List).map((e) => (e as num).toInt() & 0xff).toList() : utf8.encode(_s(a, 3));
        final out = c.encrypt(data);
        return switch (_s(a, 5)) {
          'hex' => SymmetricCrypto.hex(out),
          'bytes' => out.toList(),
          'raw' => latin1.decode(out),
          _ => base64.encode(out),
        };
      case 'hmac':
        final out = SymmetricCrypto.hmac(_s(a, 1), utf8.encode(_s(a, 2)), utf8.encode(_s(a, 0)));
        return _s(a, 3) == 'base64' ? base64.encode(out) : SymmetricCrypto.hex(out);
      case 'b64ToBytes':
        return SymmetricCrypto.base64Decode(_s(a, 0)).toList();
      case 'bytesToB64':
        return base64.encode((a.isNotEmpty ? a[0] as List : const []).map((e) => (e as num).toInt() & 0xff).toList());
      case 'urlDecode':
        final cs = _s(a, 1, 'utf-8').toLowerCase();
        final str = _s(a, 0).replaceAll('+', ' ');
        if (cs.contains('gb')) {
          final bytes = <int>[];
          for (var i = 0; i < str.length; i++) {
            if (str[i] == '%' && i + 2 < str.length) {
              bytes.add(int.parse(str.substring(i + 1, i + 3), radix: 16));
              i += 2;
            } else {
              bytes.addAll(gbk.encode(str[i]));
            }
          }
          return gbk.decode(bytes);
        }
        return Uri.decodeComponent(str);

      // org.jsoup 相容層
      case 'jsoupParse':
        return [_keep(html_parser.parse(_s(a, 0)))];
      case 'jsoupSelect':
        return _nodesOf(a[0])
            .expand((n) => n is Element ? n.querySelectorAll(_s(a, 1)) : n is Document ? n.querySelectorAll(_s(a, 1)) : <Element>[])
            .map(_keep)
            .toList();
      case 'jsoupGet': // [ids, what, arg]
        final nodes = _nodesOf(a[0]);
        final what = _s(a, 1);
        Element? el(Node n) => n is Document ? (n.body ?? n.documentElement) : (n is Element ? n : null);
        switch (what) {
          case 'text':
            return nodes.map((n) => (n.text ?? '').replaceAll(RegExp(r'\s+'), ' ').trim()).join(' ');
          case 'ownText':
            return nodes.map((n) => n.nodes.whereType<Text>().map((t) => t.text).join().trim()).join(' ');
          case 'html':
            return nodes.map((n) => el(n)?.innerHtml ?? '').join('\n');
          case 'outerHtml':
            return nodes.map((n) => el(n)?.outerHtml ?? '').join('\n');
          case 'attr':
            for (final n in nodes) {
              final v = el(n)?.attributes[_s(a, 2)];
              if (v != null) return v;
            }
            return '';
          case 'absUrl':
            for (final n in nodes) {
              final v = el(n)?.attributes[_s(a, 2)];
              if (v != null) return AnalyzeRule.absoluteUrl(_baseUrl, v);
            }
            return '';
          case 'tagName':
            return nodes.isEmpty ? '' : (el(nodes.first)?.localName ?? '');
          case 'children':
            return nodes.expand((n) => el(n)?.children ?? <Element>[]).map(_keep).toList();
          case 'parent':
            return nodes.map((n) => n.parent).whereType<Node>().map(_keep).toList();
          case 'eachText':
            return nodes.map((n) => (n.text ?? '').trim()).toList();
          case 'eachAttr':
            return nodes.map((n) => el(n)?.attributes[_s(a, 2)] ?? '').toList();
          case 'hasClass':
            return nodes.any((n) => el(n)?.classes.contains(_s(a, 2)) ?? false) ? 'true' : 'false';
        }
        return null;
    }
    throw Exception('不支援的函式 java.$name');
  }

  /// a = [transformation, key, iv, data, keyEncoding('utf8'|'base64'|'hex')]
  SymmetricCrypto _sym(List a) {
    List<int>? bytes(dynamic v, String enc) {
      if (v == null) return null;
      if (v is List) return v.map((e) => (e as num).toInt() & 0xff).toList();
      final s = '$v';
      if (s.isEmpty) return null;
      if (enc == 'base64') return SymmetricCrypto.base64Decode(s);
      if (enc == 'hex') return SymmetricCrypto.unhex(s);
      return utf8.encode(s);
    }

    final enc = _s(a, 4, 'utf8');
    return SymmetricCrypto(_s(a, 0, 'AES/ECB/PKCS5Padding'), bytes(a[1], enc) ?? const [], bytes(a.length > 2 ? a[2] : null, enc));
  }

  /// 只記錄「第一個」未下載的網址：之後的呼叫可能是用假資料算出來的，不能信。
  StrResponse? _ajaxNoThrow(String spec) {
    final hit = _getCache(spec);
    if (hit != null) return hit;
    if (!_tainted) {
      _pending.add(PendingFetch(spec, _baseUrl.isNotEmpty ? _baseUrl : (_source?.url ?? ''), _source));
    }
    return null;
  }

  StrResponse? _ajax(String spec) {
    final r = _ajaxNoThrow(spec);
    if (r == null) {
      _tainted = true;
      throw NeedFetchException(List.of(_pending));
    }
    return r;
  }

  /// 會改變狀態的動作：執行已經被標記為要重跑時就略過
  bool get _canWrite => !_tainted;

  void _effect(void Function(JsHost) f) {
    if (!_tainted) _effects.add(f);
  }

  void _ensureLib(JavascriptRuntime rt, BookSource s) {
    final lib = '${s.raw['jsLib'] ?? ''}';
    if (lib.trim().isEmpty) return;
    final key = '${s.url}#${lib.hashCode}';
    if (_libKey == key) return;
    // 最上層的 let/const 改成 var，才能重複載入（切換書源時）而不會「重複宣告」
    final code = lib.replaceFirst('\uFEFF', '').replaceAllMapped(RegExp(r'^(let|const)(\s)', multiLine: true), (m) => 'var${m.group(2)}');
    final r = rt.evaluate(rhinoSyntax(code));
    if (r.isError) _log('jsLib 載入失敗（${s.name}）：${r.stringResult}');
    _libKey = key;
  }

  Map<String, dynamic> _bookJson(Book b) => {
        ...b.toJson(),
        'order': AppStoreBridge.inShelf?.call(b) == true ? 1 : 0,
      };

  /// JS 可能改了 book.type / book.durChapterIndex，寫回 Dart 的 Book
  void _writeBackBook(JavascriptRuntime rt, Book b, Map<String, dynamic> before) {
    final r = rt.evaluate("book?JSON.stringify({t:book.type,d:book.durChapterIndex}):''").stringResult;
    if (r.isEmpty || !r.startsWith('{')) return;
    try {
      final m = jsonDecode(r) as Map;
      final t = m['t'];
      if (t is num && t.toInt() != before['type']) b.type = legadoTypeToLocal(t.toInt());
      final d = m['d'];
      if (d is num && d.toInt() != before['durChapterIndex'] && d >= 0) b.durChapterIndex = d.toInt();
    } catch (_) {}
  }

  /// Legado 的書籍類型：舊版 0 文字 / 1 有聲 / 2 圖片；新版位元旗標 8 文字 / 32 有聲 / 64 圖片
  static int legadoTypeToLocal(int t) {
    if (t <= 3) return t == 3 ? 0 : t;
    if (t & 32 != 0) return 1;
    if (t & 64 != 0) return 2;
    return 0;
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
// 同一次解析重跑時，時間與亂數要一樣（見 Dart 端 _scopeTime）
var __clk = { base: 0, n: 0, seed: 1 };
function __clockReset(b) { __clk.base = b; __clk.n = 0; __clk.seed = (b % 2147483647) || 1; }
(function () {
  var RD = Date;
  function now() { return __clk.base ? __clk.base + (__clk.n++) : RD.now(); }
  function D(a, b, c, d, e, f, g) {
    var n = arguments.length;
    if (!(this instanceof D)) return new RD(now()).toString();
    if (n === 0) return new RD(now());
    if (n === 1) return new RD(a);
    return new RD(a, b, c === undefined ? 1 : c, d || 0, e || 0, f || 0, g || 0);
  }
  D.prototype = RD.prototype;
  D.now = now;
  D.parse = RD.parse;
  D.UTC = RD.UTC;
  try { Object.defineProperty(RD.prototype, 'constructor', { value: D, writable: true, configurable: true }); } catch (e) {}
  Date = D;
  var rr = Math.random;
  Math.random = function () {
    if (!__clk.base) return rr();
    var t = (__clk.seed = (__clk.seed + 0x6D2B79F5) | 0);
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
})();
// 閱讀裡 result、getLoginInfoMap() 等是 Java 的 Map，書源會用 .get(k)／.put(k, v)：
// 在一般物件上補這些方法（不可列舉，不影響 JSON.stringify 與 for-in）
function __mapify(o) {
  if (!o || typeof o !== 'object' || Array.isArray(o)) return o;
  var def = function (n, f) { if (!(n in o)) { try { Object.defineProperty(o, n, { value: f, enumerable: false, configurable: true, writable: true }); } catch (e) {} } };
  def('get', function (k) { var v = o[k]; return v === undefined ? null : v; });
  def('put', function (k, v) { var old = o[k]; o[k] = v; return old === undefined ? null : old; });
  def('containsKey', function (k) { return Object.prototype.hasOwnProperty.call(o, k); });
  def('remove', function (k) { var old = o[k]; delete o[k]; return old === undefined ? null : old; });
  def('keySet', function () { return Object.keys(o); });
  def('size', function () { return Object.keys(o).length; });
  def('isEmpty', function () { return Object.keys(o).length === 0; });
  def('getOrDefault', function (k, d) { return Object.prototype.hasOwnProperty.call(o, k) ? o[k] : d; });
  return o;
}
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
  getWebViewUA: function () { return __legado.call('ua', []); },
  t2s: function (s) { return s; },
  s2t: function (s) { return s; },
  log: function (m) { __legado.call('log', [String(m)]); return m; },
  logType: function (m) { __legado.call('log', [typeof m]); },
  toast: function (m) { __legado.call('toast', [String(m), false]); },
  longToast: function (m) { __legado.call('toast', [String(m), true]); },
  startBrowser: function (u, t) { __legado.call('startBrowser', [String(u), String(t || '')]); },
  getVerificationCode: function (u) { return __legado.call('getVerificationCode', [String(u)]); },
  startBrowserAwait: function (u, t) { return __legado.resp(__legado.call('startBrowserAwait', [String(u), String(t || '')])); },
  showReadingBrowser: function (u, t) { __legado.call('startBrowser', [String(u), String(t || '')]); },
  startBrowserDp: function (u, t) { __legado.call('startBrowser', [String(u), String(t || '')]); },
  showBrowser: function (u, h, j, o) { __legado.call('startBrowser', [h ? 'data:text/html;base64,' + java.base64Encode(String(h)) : String(u), '']); },
  refreshExplore: function () { __legado.call('refreshExplore', []); },
  searchBook: function (k) { __legado.call('searchBook', [String(k)]); },
  open: function (what, k) { if (String(what) === 'search') java.searchBook(k); },
  reLoginView: function () {},
  importScript: function () { return ''; }
};
java.androidId = function () { return __legado.call('deviceId', []); };
java.deviceID = java.androidId;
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
  o.getLoginInfoMap = function () { try { return __mapify(JSON.parse(o.getLoginInfo() || '{}')); } catch (e) { return __mapify({}); } };
  return o;
}
function __mkInfo(o) {
  o = o || {};
  Object.defineProperty(o, 'get', { value: function (k) { return o[k] === undefined ? null : o[k]; }, enumerable: false });
  Object.defineProperty(o, 'put', { value: function (k, v) { o[k] = v; return v; }, enumerable: false });
  return o;
}
var infoMap = __mkInfo({});
function __mkBook(o) {
  if (!o) return null;
  if (o.order === undefined) o.order = 0;
  o.readConfig = o.readConfig || {};
  o.setUseReplaceRule = function (v) { o.readConfig.useReplaceRule = !!v; };
  o.getUseReplaceRule = function () { return !!o.readConfig.useReplaceRule; };
  o.getVariable = function (k) { return __legado.call('srcGet', ['book:' + o.bookUrl, String(k || '')]); };
  o.putVariable = function (k, v) { __legado.call('srcPut', ['book:' + o.bookUrl, String(k), String(v)]); };
  return o;
}

// ── 加解密（對應 Legado JsEncodeUtils）──
(function () {
  function sym(t, k, iv, d, ke, out, enc) { return __legado.call(enc ? 'symEncrypt' : 'symDecrypt', [String(t), k, iv == null ? null : iv, d, ke || 'utf8', out || '']); }
  function wrap(t, k, iv, ke) {
    return {
      decrypt: function (d) { return sym(t, k, iv, d, ke, 'bytes'); },
      decryptStr: function (d) { return sym(t, k, iv, d, ke, ''); },
      encrypt: function (d) { return sym(t, k, iv, d, ke, 'bytes', true); },
      encryptBase64: function (d) { return sym(t, k, iv, d, ke, 'base64', true); },
      encryptHex: function (d) { return sym(t, k, iv, d, ke, 'hex', true); },
      setIv: function (v) { iv = v; return this; }
    };
  }
  java.createSymmetricCrypto = function (t, k, iv) { return wrap(t, k, iv, 'utf8'); };
  var algs = { aes: 'AES', des: 'DES' };
  for (var n in algs) (function (n, A) {
    java[n + 'DecodeToString'] = function (s, k, t, iv) { return sym(t || A + '/ECB/PKCS5Padding', k, iv, s, 'utf8', ''); };
    java[n + 'Base64DecodeToString'] = java[n + 'DecodeToString'];
    java[n + 'DecodeToByteArray'] = function (s, k, t, iv) { return sym(t || A + '/ECB/PKCS5Padding', k, iv, s, 'utf8', 'bytes'); };
    java[n + 'Base64DecodeToByteArray'] = java[n + 'DecodeToByteArray'];
    java[n + 'EncodeToString'] = function (s, k, t, iv) { return sym(t || A + '/ECB/PKCS5Padding', k, iv, s, 'utf8', 'raw', true); };
    java[n + 'EncodeToByteArray'] = function (s, k, t, iv) { return sym(t || A + '/ECB/PKCS5Padding', k, iv, s, 'utf8', 'bytes', true); };
    java[n + 'EncodeToBase64String'] = function (s, k, t, iv) { return sym(t || A + '/ECB/PKCS5Padding', k, iv, s, 'utf8', 'base64', true); };
    java[n + 'EncodeToBase64ByteArray'] = function (s, k, t, iv) { return java.strToBytes(java[n + 'EncodeToBase64String'](s, k, t, iv)); };
  })(n, algs[n]);
  java.tripleDESDecodeStr = function (d, k, m, p, iv) { return sym('DESede/' + m + '/' + p, k, iv, d, 'utf8', ''); };
  java.tripleDESDecodeArgsBase64Str = function (d, k, m, p, iv) { return sym('DESede/' + m + '/' + p, k, iv, d, 'base64', ''); };
  java.tripleDESEncodeBase64Str = function (d, k, m, p, iv) { return sym('DESede/' + m + '/' + p, k, iv, d, 'utf8', 'base64', true); };
  java.tripleDESEncodeArgsBase64Str = function (d, k, m, p, iv) { return sym('DESede/' + m + '/' + p, k, iv, d, 'base64', 'base64', true); };
  java.HMacHex = function (d, a, k) { return __legado.call('hmac', [String(d), String(a), String(k), 'hex']); };
  java.HMacBase64 = function (d, a, k) { return __legado.call('hmac', [String(d), String(a), String(k), 'base64']); };
  java.base64DecodeToByteArray = function (s) { return __legado.call('b64ToBytes', [String(s)]); };
  java.base64EncodeBytes = function (b) { return __legado.call('bytesToB64', [Array.prototype.slice.call(b)]); };
})();

// ── Rhino / Java 相容層：讓為 Android 版寫的書源能直接跑 ──
(function () {
  function sel(ids) {
    var o = {
      __ids: ids,
      size: function () { return ids.length; },
      length: ids.length,
      isEmpty: function () { return ids.length === 0; },
      get: function (i) { return sel(ids[i] === undefined ? [] : [ids[i]]); },
      first: function () { return ids.length ? sel([ids[0]]) : null; },
      last: function () { return ids.length ? sel([ids[ids.length - 1]]) : null; },
      select: function (c) { return sel(__legado.call('jsoupSelect', [ids, String(c)])); },
      selectFirst: function (c) { var r = __legado.call('jsoupSelect', [ids, String(c)]); return r.length ? sel([r[0]]) : null; },
      text: function () { return __legado.call('jsoupGet', [ids, 'text']); },
      ownText: function () { return __legado.call('jsoupGet', [ids, 'ownText']); },
      html: function () { return __legado.call('jsoupGet', [ids, 'html']); },
      outerHtml: function () { return __legado.call('jsoupGet', [ids, 'outerHtml']); },
      attr: function (k) { return __legado.call('jsoupGet', [ids, 'attr', String(k)]); },
      absUrl: function (k) { return __legado.call('jsoupGet', [ids, 'absUrl', String(k)]); },
      hasClass: function (k) { return __legado.call('jsoupGet', [ids, 'hasClass', String(k)]) === 'true'; },
      tagName: function () { return __legado.call('jsoupGet', [ids, 'tagName']); },
      children: function () { return sel(__legado.call('jsoupGet', [ids, 'children'])); },
      child: function (i) { return this.children().get(i); },
      parent: function () { return sel(__legado.call('jsoupGet', [ids, 'parent'])); },
      eachText: function () { return __legado.call('jsoupGet', [ids, 'eachText']); },
      eachAttr: function (k) { return __legado.call('jsoupGet', [ids, 'eachAttr', String(k)]); },
      toArray: function () { return ids.map(function (i) { return sel([i]); }); },
      forEach: function (f) { ids.forEach(function (i, n) { f(sel([i]), n); }); },
      map: function (f) { return ids.map(function (i, n) { return f(sel([i]), n); }); },
      body: function () { return this.select('body').first(); },
      title: function () { var t = this.select('title'); return t.size() ? t.text() : ''; },
      getElementById: function (id) { return this.selectFirst('#' + id); },
      getElementsByClass: function (c) { return this.select('.' + c); },
      getElementsByTag: function (t) { return this.select(t); },
      toString: function () { return this.outerHtml(); }
    };
    for (var i = 0; i < ids.length; i++) (function (i) {
      Object.defineProperty(o, i, { get: function () { return sel([ids[i]]); } });
    })(i);
    return o;
  }
  var Jsoup = { parse: function (h) { return sel(__legado.call('jsoupParse', [String(h)])); } };
  function wrapEls(r) { return r && r.__ids ? sel(r.__ids) : r; }
  java.getElements = function (r) { return wrapEls(__legado.call('getElements', [String(r)])); };
  java.getElement = function (r) { var e = java.getElements(r); return e && e.__ids ? (e.size() ? e.get(0) : null) : (e && e.length ? e[0] : null); };
  Jsoup.parseBodyFragment = Jsoup.parse;
  org = { jsoup: { Jsoup: Jsoup, nodes: {}, select: {} } };

  function JString(x, cs) {
    var s = (x != null && typeof x === 'object' && typeof x.length === 'number' && typeof x !== 'string' && !(x instanceof String))
      ? java.bytesToStr(x, cs || 'utf-8') : String(x == null ? '' : x);
    return (this instanceof JString) ? new String(s) : s;
  }
  function SB(s) {
    var b = s == null ? '' : String(s);
    this.append = function (x) { b += x; return this; };
    this.insert = function (i, x) { b = b.slice(0, i) + x + b.slice(i); return this; };
    this.reverse = function () { b = b.split('').reverse().join(''); return this; };
    this.length = function () { return b.length; };
    this.toString = function () { return b; };
  }
  function HashMap() {
    var m = {};
    this.put = function (k, v) { m[k] = v; return v; };
    this.get = function (k) { return m.hasOwnProperty(k) ? m[k] : null; };
    this.containsKey = function (k) { return m.hasOwnProperty(k); };
    this.remove = function (k) { var v = m[k]; delete m[k]; return v; };
    this.keySet = function () { return Object.keys(m); };
    this.size = function () { return Object.keys(m).length; };
    this.toString = function () { return JSON.stringify(m); };
  }
  function ArrayList() {
    var a = [];
    a.add = function (x) { a.push(x); return true; };
    a.get = function (i) { return a[i]; };
    a.size = function () { return a.length; };
    a.isEmpty = function () { return a.length === 0; };
    return a;
  }
  var num = function (f) { return { parseInt: f, valueOf: f, parseLong: f, parseDouble: parseFloat, parseFloat: parseFloat, toString: String, MAX_VALUE: 2147483647 }; };
  java.lang = {
    String: JString, StringBuilder: SB, StringBuffer: SB,
    Integer: num(function (s, r) { return parseInt(s, r || 10); }),
    Long: num(function (s, r) { return parseInt(s, r || 10); }),
    Double: num(parseFloat), Float: num(parseFloat),
    Math: Math,
    System: { currentTimeMillis: function () { return Date.now(); }, nanoTime: function () { return Date.now() * 1e6; } },
    Thread: { sleep: function () {} },
    Character: { isDigit: function (c) { return /\d/.test(c); }, isLetter: function (c) { return /\p{L}/u.test(c); } },
    Exception: Error
  };
  java.net = {
    URLEncoder: { encode: function (s, e) { return java.encodeURI(s, e || 'utf-8'); } },
    URLDecoder: { decode: function (s, e) { return __legado.call('urlDecode', [String(s), e || 'utf-8']); } },
    URL: function (u) { var m = String(u).match(/^(\w+):\/\/([^/:?#]+)(?::(\d+))?([^?#]*)(\?[^#]*)?/) || []; this.getProtocol = function () { return m[1]; }; this.getHost = function () { return m[2]; }; this.getPath = function () { return m[4] || ''; }; this.getQuery = function () { return (m[5] || '').slice(1); }; this.toString = function () { return String(u); }; }
  };
  var B64 = {
    getDecoder: function () { return { decode: function (s) { return java.base64DecodeToByteArray(s); } }; },
    getEncoder: function () { return { encodeToString: function (b) { return typeof b === 'string' ? java.base64Encode(b) : java.base64EncodeBytes(b); } }; },
    getMimeDecoder: function () { return B64.getDecoder(); },
    getUrlDecoder: function () { return B64.getDecoder(); }
  };
  java.util = {
    HashMap: HashMap, LinkedHashMap: HashMap, ArrayList: ArrayList, Base64: B64,
    UUID: { randomUUID: function () { var u = java.randomUUID(); return { toString: function () { return u; } }; } },
    Date: Date
  };
  java.text = { SimpleDateFormat: function (f) { this.format = function (d) { return java.timeFormatUTC(d && d.getTime ? d.getTime() : Number(d), f, 8); }; } };
  android = {
    util: { Base64: {
      DEFAULT: 0, NO_PADDING: 1, NO_WRAP: 2, URL_SAFE: 8,
      decode: function (s) { return java.base64DecodeToByteArray(typeof s === 'string' ? s : java.bytesToStr(s)); },
      encodeToString: function (b) { return typeof b === 'string' ? java.base64Encode(b) : java.base64EncodeBytes(b); },
      encode: function (b) { return java.strToBytes(android.util.Base64.encodeToString(b)); }
    } },
    text: { TextUtils: { isEmpty: function (s) { return s == null || String(s).length === 0; }, join: function (d, a) { return a.join(d); } } }
  };
  javax = { crypto: {} };
  Packages = { java: java, org: org, android: android, javax: javax, cn: { hutool: {} } };
  importPackage = function () {};
  importClass = function () {};
  JavaImporter = function () {
    var o = {};
    for (var i = 0; i < arguments.length; i++) { var p = arguments[i]; for (var k in p) o[k] = p[k]; }
    return o;
  };

  // Rhino 裡 java.ajax 等回傳的是 Java 字串，書源常直接用 Java 的字串方法
  var SP = String.prototype, nativeReplaceAll = SP.replaceAll;
  SP.equals = function (s) { return String(this) === String(s); };
  SP.equalsIgnoreCase = function (s) { return String(this).toLowerCase() === String(s).toLowerCase(); };
  SP.contains = function (s) { return this.indexOf(s) >= 0; };
  SP.isEmpty = function () { return this.length === 0; };
  SP.matches = function (r) { return new RegExp('^(?:' + r + ')$').test(this); };
  SP.replaceAll = function (a, b) {
    if (a instanceof RegExp) return nativeReplaceAll ? nativeReplaceAll.call(this, a, b) : this.replace(a, b);
    return this.replace(new RegExp(a, 'g'), b);
  };
  SP.replaceFirst = function (a, b) { return this.replace(new RegExp(a), b); };
  SP.getBytes = function (cs) { return java.strToBytes(String(this), cs || 'utf-8'); };
  SP.charAt0 = SP.charAt;
  SP.compareTo = function (s) { return this < s ? -1 : this > s ? 1 : 0; };
})();
''';
}

/// 引擎需要知道書是否在書架上（book.order），由 App 設定，避免引擎直接依賴 UI 狀態
class AppStoreBridge {
  static bool Function(Book)? inShelf;
}

/// Rhino（Android 版閱讀的 JS 引擎）接受、但標準 JS 不接受的寫法，先改成標準寫法：
/// - 箭頭函式的解構參數沒加括號：`[a, b] => …`、`{a, b} => …` → `([a, b]) => …`
String rhinoSyntax(String code) {
  if (!code.contains('=>')) return code;
  return code.replaceAllMapped(
    RegExp(r'(^|[(,=:?&|!;\s])(\[[^\[\]()=;]*\]|\{[^{}()=;]*\})(\s*)=>', multiLine: true),
    (m) => '${m[1]}(${m[2]})${m[3]}=>',
  );
}
