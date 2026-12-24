// 由 Flutter 版 lib/engine/js_engine.dart 的 _prelude 轉來：java／cookie／cache／source 物件與 Rhino 相容層。
enum Prelude {
  static let js = #"""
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
  ajax: function (u, h) {
    var url = String(Array.isArray(u) ? u[0] : u);
    if (h && (typeof h === 'object' || (typeof h === 'string' && /^\s*\{/.test(h)))) {
      url = __legado.opt(url, { headers: __legado.hdr(h) });
    }
    return __legado.call('ajax', [url]);
  },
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
  t2s: function (s) { return __legado.call('t2s', [String(s)]) || ''; },
  s2t: function (s) { return __legado.call('s2t', [String(s)]) || ''; },
  head: function (u, h) { return __legado.resp(__legado.call('connect', [__legado.opt(u, { method: 'HEAD', headers: __legado.hdr(h) })])); },
  webView: function (h, u, j) { return __legado.call('webView', [h == null ? null : String(h), u == null ? null : String(u), j == null ? null : String(j), null]); },
  webViewGetSource: function (h, u, j, r) { return __legado.call('webView', [h == null ? null : String(h), u == null ? null : String(u), j == null ? null : String(j), String(r)]); },
  webViewGetOverrideUrl: function (h, u, j, r) { return java.webViewGetSource(h, u, j, r); },
  cacheFile: function (u, t) { var k = 'file_' + u, v = cache.get(k); if (!v) { v = java.ajax(u); if (v) cache.put(k, v, t || 0); } return v; },
  hexDecodeToByteArray: function (s) { return __legado.call('hexToBytes', [String(s)]); },
  toURL: function (u, b) { return new java.net.URL(u); },
  toNumChapter: function (s) {
    return s == null ? s : String(s).replace(/第([零〇一二两兩三四五六七八九十百千万]+)([章节節回话話集卷])/, function (_, n, u) {
      var d = { 零: 0, 〇: 0, 一: 1, 二: 2, 两: 2, 兩: 2, 三: 3, 四: 4, 五: 5, 六: 6, 七: 7, 八: 8, 九: 9 }, m = { 十: 10, 百: 100, 千: 1000 }, r = 0, c = 0, w = 0;
      if (!/[十百千万]/.test(n)) return '第' + n.split('').map(function (x) { return d[x]; }).join('') + u;
      for (var i = 0; i < n.length; i++) { var x = n.charAt(i); if (x in d) c = d[x]; else if (x === '万') { w = (r + c) * 10000; r = c = 0; } else { r += (c || 1) * m[x]; c = 0; } }
      return '第' + (w + r + c) + u;
    });
  },
  getReadBookConfig: function () { return '{}'; },
  getReadBookConfigMap: function () { return __mapify({}); },
  getThemeMode: function () { return 'light'; },
  getThemeConfig: function () { return '{}'; },
  // 有內建影片播放器的版本
  getAppVariant: function () { return 'yueduo'; },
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
  importScript: function (p) { return /^https?:/.test(String(p)) ? java.cacheFile(p) : ''; }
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
  getInt: function (k) { return parseInt(cache.get(k)) || 0; },
  getLong: function (k) { return parseInt(cache.get(k)) || 0; },
  getFile: function (k) { return cache.get(k); },
  putFile: function (k, v, t) { cache.put(k, v, t || 0); },
  deleteMemory: function (k) { cache.delete(k); },
  delete: function (k) { __legado.call('cachePut', [String(k), null, 0]); }
};
function __mkSource(o) {
  if (!o) return null;
  var u = o.bookSourceUrl;
  o.key = u;
  o.getKey = function () { return u; };
  o.getTag = function () { return o.bookSourceName; };
  o.removeLoginInfo = function () { o.putLoginInfo(''); };
  o.removeLoginHeader = function () { o.putLoginHeader(''); };
  o.getHeaderMap = function () { try { return __mapify(JSON.parse(o.header || '{}')); } catch (e) { return __mapify({}); } };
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
function __mkChapter(o) {
  if (!o) return null;
  o.getVariable = function (k) { return __legado.call('srcGet', ['chapter:' + o.url, String(k || '')]); };
  o.putVariable = function (k, v) { __legado.call('srcPut', ['chapter:' + o.url, String(k), String(v)]); };
  return o;
}
function __mkBook(o) {
  if (!o) return null;
  if (o.order === undefined) o.order = 0;
  o.readConfig = o.readConfig || {};
  o.setUseReplaceRule = function (v) { o.readConfig.useReplaceRule = !!v; };
  o.getUseReplaceRule = function () { return !!o.readConfig.useReplaceRule; };
  o.getVariable = function (k) { return __legado.call('srcGet', ['book:' + o.bookUrl, String(k || '')]); };
  o.getCustomVariable = function () { return o.getVariable('custom'); };
  o.putCustomVariable = function (v) { o.putVariable('custom', v); };
  o.setType = function (t) { o.type = Number(t); };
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
    Thread: { sleep: function (ms) { __legado.call('sleep', [Number(ms) || 0]); } },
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
"""#
}
