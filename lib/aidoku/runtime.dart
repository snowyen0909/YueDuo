// 執行一個 Aidoku 書源（新版 SDK，aidoku-rs 0.3+／Aidoku 0.7+）。
// 提供書源需要的 App 函式（env / std / net / html / defaults / js），
// 行為對照官方 AidokuRunner（Swift）實作。

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_js/flutter_js.dart';
import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:image/image.dart' as img;
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';

import '../engine/analyze_url.dart';
import '../engine/cookie_store.dart';
import '../engine/kv_store.dart';
import 'canvas_draw.dart';
import 'home.dart';
import 'models.dart';
import 'postcard.dart';
import 'selector.dart';
import 'wasm.dart';

/// 網站擋下請求、要求真人驗證（Cloudflare 等）。介面可以開瀏覽器讓使用者通過後重試。
class AidokuChallenge implements Exception {
  final String url;

  /// 被擋下的請求用的 User-Agent（驗證時瀏覽器要用同一個，Cookie 才有效）
  final String userAgent;
  AidokuChallenge(this.url, this.userAgent);
  @override
  String toString() => '網站要求真人驗證（${Uri.tryParse(url)?.host ?? url}），請按「驗證」在瀏覽器裡通過後再試';
}

/// 判斷回應是不是真人驗證頁
bool isChallengeResponse(int status, Map<String, String> headers, Uint8List body) {
  if ((headers['cf-mitigated'] ?? '').toLowerCase() == 'challenge') return true;
  if (status != 403 && status != 503 && status != 429) return false;
  final head = utf8.decode(body.length > 20000 ? Uint8List.sublistView(body, 0, 20000) : body, allowMalformed: true);
  return head.contains('challenge-platform') ||
      head.contains('cf-browser-verification') ||
      head.contains('cf_chl_') ||
      head.contains('<title>Just a moment') ||
      head.contains('Attention Required! | Cloudflare') ||
      head.contains('ddos-guard') ||
      head.contains('DDoS-Guard');
}

/// 已經通過驗證的網站要沿用驗證時的 User-Agent（Cookie 綁定 UA）
class VerifiedHosts {
  static const _key = 'aidoku.verifiedUA';
  static Map<String, String> _all() {
    try {
      final raw = KvStore.instance.get(_key);
      if (raw != null) return Map<String, String>.from(jsonDecode(raw) as Map);
    } catch (_) {}
    return {};
  }

  static void set(String host, String ua) => KvStore.instance.put(_key, jsonEncode({..._all(), host: ua}));
  static void remove(String host) => KvStore.instance.put(_key, jsonEncode(_all()..remove(host)));

  static String? uaFor(String url) {
    final host = Uri.tryParse(url)?.host ?? '';
    if (host.isEmpty) return null;
    final all = _all();
    for (final e in all.entries) {
      if (host == e.key || host.endsWith('.${e.key}')) return e.value;
    }
    return null;
  }
}

class AidokuError implements Exception {
  final String message;
  AidokuError(this.message);
  @override
  String toString() => message;
}

/// 一個網路請求（net.init 建立）
class _NetReq {
  final String method;
  String? url;
  final headers = <String, String>{};
  Uint8List? body;
  double? timeout;
  // 回應
  int? status;
  String? finalUrl;
  Map<String, String> respHeaders = {};
  Uint8List? data;
  bool failed = false;
  _NetReq(this.method);
}

/// canvas 的畫布
class _Canvas {
  final img.Image image;
  Affine transform = Affine.identity;
  _Canvas(this.image);
}

/// 書源設定（對應 Aidoku 的 UserDefaults，鍵名為「書源ID.鍵」）
class AidokuSettings {
  final String sourceId;
  final Map<String, Object?> defaults = {};
  AidokuSettings(this.sourceId);

  String _k(String key) => 'aidoku.$sourceId.$key';

  Object? get(String key) {
    final raw = KvStore.instance.get(_k(key));
    if (raw != null) {
      try {
        return _fromJson(jsonDecode(raw));
      } catch (_) {}
    }
    return defaults[key];
  }

  void set(String key, Object? value) {
    if (value == null) {
      KvStore.instance.put(_k(key), null);
    } else {
      KvStore.instance.put(_k(key), jsonEncode(value is Uint8List ? {'__bytes': base64Encode(value)} : value));
    }
  }

  static Object? _fromJson(Object? v) {
    if (v is Map && v['__bytes'] is String) return base64Decode(v['__bytes'] as String);
    if (v is List) return v.map((e) => '$e').toList();
    return v;
  }

  /// 依 settings.json 登記預設值
  void registerDefaults(List settings) {
    for (final s in settings) {
      if (s is! Map) continue;
      final type = '${s['type']}';
      final key = '${s['key'] ?? ''}';
      final d = s['default'];
      switch (type) {
        case 'group' || 'page':
          registerDefaults((s['items'] as List?) ?? const []);
        case 'select' || 'picker':
          final values = (s['values'] as List?)?.map((e) => '$e').toList() ?? const [];
          final v = d ?? (values.isNotEmpty ? values.first : null);
          if (v != null && key.isNotEmpty) defaults[key] = '$v';
        case 'multi-select' || 'editable-list':
          if (d is List && key.isNotEmpty) defaults[key] = d.map((e) => '$e').toList();
        case 'switch':
          if (key.isNotEmpty) defaults[key] = d == true;
        case 'stepper':
          if (d is num && key.isNotEmpty) defaults[key] = d.toDouble();
        case 'segment':
          if (d is num && key.isNotEmpty) defaults[key] = d.toInt();
        case 'text':
          if (d != null && key.isNotEmpty) defaults[key] = '$d';
      }
    }
  }
}

class AidokuRuntime {
  final String sourceId;
  final WasmModule module;
  final AidokuSettings settings;
  final void Function(String)? log;

  late WasmInstance _inst;
  final _store = <int, Object>{};
  int _next = 1;
  final _jsContexts = <int, JavascriptRuntime>{};

  // 速率限制
  int _ratePermits = 0, _ratePeriod = 0;
  final _rateTimes = <DateTime>[];

  Future<void> _lock = Future.value();

  /// 這次呼叫遇到的真人驗證（網址, UA）
  (String, String)? _challenge;

  // 輕小說文庫 v1 的登入函式先載入網站及登入頁，再送表單。
  // 前兩步若遭拒絕，套件仍會嘗試送出帳密，故須在此中止該次登入。
  bool _wenkuLogin = false;
  AidokuError? _loginFailure;

  /// get_home 執行中時，接收 send_partial_result
  void Function(Uint8List)? _partial;

  AidokuRuntime(this.sourceId, Uint8List wasm, this.settings, {this.log}) : module = WasmModule(wasm);

  /// 建立 instance 並執行 start()
  Future<void> init() async {
    _store.clear();
    _next = 1;
    _inst = WasmInstance(module, _imports());
    if (_inst.hasExport('start')) await _inst.call('start');
  }

  bool has(String export) => module.exports[export]?.$1 == 0;

  // ───────────────────────── store ─────────────────────────

  int _put(Object o) {
    final d = _next++;
    _store[d] = o;
    return d;
  }

  void _remove(int d) {
    _store.remove(d);
    if (_store.isEmpty) _next = 1;
  }

  int _putEncoded(void Function(PostcardWriter w) write) {
    final w = PostcardWriter();
    write(w);
    return _put(w.toBytes());
  }

  /// 依序執行（同一個書源一次只跑一個呼叫）；出錯（trap）時重新建立 instance
  Future<T> _serial<T>(Future<T> Function() job, {bool Function(T)? empty}) {
    final c = Completer<T>();
    _lock = _lock.then((_) async {
      _challenge = null;
      try {
        final v = await job();
        final ch = _challenge;
        if (ch != null && (empty?.call(v) ?? false)) {
          c.completeError(AidokuChallenge(ch.$1, ch.$2));
        } else {
          c.complete(v);
        }
      } catch (e, st) {
        final ch = _challenge;
        if (e is WasmTrap) {
          log?.call('[$sourceId] wasm 錯誤：$e，重新啟動書源');
          try {
            await init();
          } catch (_) {}
        }
        c.completeError(ch != null ? AidokuChallenge(ch.$1, ch.$2) : e, st);
      }
    });
    return c.future;
  }

  Future<Uint8List> _callResult(String name, List<int> args) async {
    // 診斷紀錄：App 被系統關掉時，最後一行就是當時在跑的呼叫
    log?.call('[$sourceId] → $name');
    final sw = Stopwatch()..start();
    final int r;
    try {
      r = (await _inst.call(name, args)).single.toSigned(32);
    } catch (e) {
      log?.call('[$sourceId] ✕ $name（${sw.elapsedMilliseconds} ms）：$e');
      rethrow;
    }
    log?.call('[$sourceId] ← $name（${sw.elapsedMilliseconds} ms${r < 0 ? '，錯誤 $r' : ''}）');
    if (r < 0) {
      throw AidokuError(switch (r) {
        -1 => '書源讀取參數失敗',
        -2 => '書源沒有實作這個功能',
        -3 => '網路錯誤',
        -4 => 'HTML 解析錯誤',
        -5 => 'JavaScript 錯誤',
        -6 => '圖片處理錯誤（尚未支援 canvas）',
        -7 => 'UTF-8 解碼錯誤',
        -8 => 'JSON 解析錯誤',
        -9 => '資料格式錯誤',
        _ => '書源沒有回傳結果（$r）',
      });
    }
    final len = _inst.readU32(r);
    if (len == 0xFFFFFFFF) {
      final msgLen = _inst.readU32(r + 8) - 12;
      final msg = _inst.readString(r + 12, msgLen);
      await _free(r);
      throw AidokuError(msg);
    }
    final data = _inst.readBytes(r + 8, len - 8);
    await _free(r);
    return data;
  }

  Future<void> _free(int ptr) async {
    if (_inst.hasExport('free_result')) await _inst.call('free_result', [ptr]);
  }

  // ───────────────────────── 對外 API ─────────────────────────

  Future<MangaPageResult> search(String query, int page, [List<FilterValue> filters = const []]) => _serial(() async {
        final q = _put(Uint8List.fromList(utf8.encode(query)));
        final f = _putEncoded((w) => w.list(filters, (FilterValue x) => x.write(w)));
        try {
          final data = await _callResult('get_search_manga_list', [q, page, f]);
          return MangaPageResult.read(PostcardReader(data));
        } finally {
          _remove(q);
          _remove(f);
        }
      }, empty: (r) => r.entries.isEmpty);

  Future<MangaPageResult> mangaList(AListing listing, int page) => _serial(() async {
        final l = _putEncoded(listing.write);
        try {
          final data = await _callResult('get_manga_list', [l, page]);
          return MangaPageResult.read(PostcardReader(data));
        } finally {
          _remove(l);
        }
      }, empty: (r) => r.entries.isEmpty);

  Future<AManga> mangaUpdate(AManga manga, {bool details = true, bool chapters = true}) => _serial(() async {
        final m = _putEncoded(manga.write);
        try {
          final data = await _callResult('get_manga_update', [m, details ? 1 : 0, chapters ? 1 : 0]);
          return AManga.read(PostcardReader(data));
        } finally {
          _remove(m);
        }
      }, empty: (m) => chapters && (m.chapters?.isEmpty ?? true));

  Future<List<APage>> pageList(AManga manga, AChapter chapter) => _serial(() async {
        final copy = AManga.fromJson(manga.toJson())..chapters = null;
        final m = _putEncoded(copy.write);
        final c = _putEncoded(chapter.write);
        try {
          final data = await _callResult('get_page_list', [m, c]);
          final r = PostcardReader(data);
          final pages = r.list(() => APage.read(r));
          // 書源直接給圖片（kind 2）：趁還在記憶體裡轉成圖檔
          for (final p in pages) {
            final ref = p.imageRef;
            if (p.kind != 2 || ref == null) continue;
            final o = _store[ref];
            final im = o is _Canvas ? o.image : (o is img.Image ? o : null);
            p.bytes = o is Uint8List ? o : (im == null ? null : Uint8List.fromList(img.encodeJpg(im, quality: 92)));
            _remove(ref);
          }
          return pages;
        } finally {
          _remove(m);
          _remove(c);
        }
      }, empty: (r) => r.isEmpty);

  /// 首頁版面（get_home）。[onPartial] 會收到書源一塊一塊送出的內容。
  Future<AHomeLayout> home({void Function(AHomeLayout)? onPartial}) => _serial(() async {
        var layout = AHomeLayout(const []);
        _partial = (data) {
          try {
            layout = layout.merge(PostcardReader(data));
            onPartial?.call(layout);
          } catch (e) {
            log?.call('[$sourceId] 首頁部分結果解析失敗：$e');
          }
        };
        try {
          final data = await _callResult('get_home', []);
          final full = AHomeLayout.read(PostcardReader(data));
          return full.components.isNotEmpty ? full : layout;
        } finally {
          _partial = null;
        }
      }, empty: (l) => l.components.every((c) => c.isEmpty));

  /// 網址 → 作品／章節／清單
  Future<ADeepLink?> deepLink(String url) => _serial(() async {
        final u = _putEncoded((w) => w.string(url));
        try {
          return ADeepLink.read(PostcardReader(await _callResult('handle_deep_link', [u])));
        } finally {
          _remove(u);
        }
      });

  /// 帳號密碼登入，回傳是否成功
  Future<bool> basicLogin(String key, String username, String password) => _serial(() async {
        final k = _putEncoded((w) => w.string(key));
        final u = _putEncoded((w) => w.string(username));
        final p = _putEncoded((w) => w.string(password));
        _wenkuLogin = sourceId == 'zh.wenku8';
        _loginFailure = null;
        try {
          return PostcardReader(await _callResult('handle_basic_login', [k, u, p])).boolean();
        } on AidokuError {
          if (_loginFailure != null) throw _loginFailure!;
          rethrow;
        } finally {
          _wenkuLogin = false;
          _loginFailure = null;
          _remove(k);
          _remove(u);
          _remove(p);
        }
      }, empty: (ok) => !ok);

  /// 網頁登入（把瀏覽器的 Cookie 交給書源判斷），回傳是否成功
  Future<bool> webLogin(String key, Map<String, String> cookies) => _serial(() async {
        final k = _putEncoded((w) => w.string(key));
        final ks = _putEncoded((w) => w.stringList(cookies.keys.toList()));
        final vs = _putEncoded((w) => w.stringList(cookies.values.toList()));
        try {
          return PostcardReader(await _callResult('handle_web_login', [k, ks, vs])).boolean();
        } finally {
          _remove(k);
          _remove(ks);
          _remove(vs);
        }
      });

  /// 通知書源（登入狀態改變等）
  Future<void> notify(String notification) async {
    if (!has('handle_notification')) return;
    await _serial(() async {
      final n = _putEncoded((w) => w.string(notification));
      try {
        await _inst.call('handle_notification', [n]);
      } finally {
        _remove(n);
      }
    });
  }

  Future<List<AListing>> listings() => _serial(() async {
        final data = await _callResult('get_listings', []);
        final r = PostcardReader(data);
        return r.list(() => AListing.read(r));
      });

  /// 圖片請求（網址與標頭）；書源沒有提供時用預設值
  Future<(String, Map<String, String>)> imageRequest(String url, Map<String, String>? context) async {
    if (!has('get_image_request')) return (url, <String, String>{});
    return _serial(() async {
      final u = _putEncoded((w) => w.string(url));
      final c = context == null ? -1 : _putEncoded((w) => w.stringMap(context));
      try {
        final data = await _callResult('get_image_request', [u, c]);
        final rid = PostcardReader(data).i32();
        final req = _store[rid];
        _remove(rid);
        if (req is _NetReq) return (req.url ?? url, Map.of(req.headers));
        return (url, <String, String>{});
      } finally {
        _remove(u);
        if (c >= 0) _remove(c);
      }
    });
  }

  void dispose() {
    for (final rt in _jsContexts.values) {
      try {
        rt.dispose();
      } catch (_) {}
    }
    _jsContexts.clear();
  }

  // ───────────────────────── imports ─────────────────────────

  Map<String, Map<String, HostFunction>> _imports() {
    String str(WasmInstance i, int ptr, int len) => len <= 0 || ptr < 0 ? '' : i.readString(ptr, len);
    Uint8List? bytesOf(Object? o) {
      if (o is Uint8List) return o;
      if (o is String) return Uint8List.fromList(utf8.encode(o));
      return null;
    }

    return {
      'env': {
        'abort': (i, a) => null,
        'print': (i, a) {
          log?.call('[$sourceId] ${str(i, a[0], a[1])}');
          return null;
        },
        'sleep': (i, a) => Future.delayed(Duration(seconds: a[0].clamp(0, 30))),
        'send_partial_result': (i, a) {
          final sink = _partial;
          if (sink == null || a[0] <= 0) return null;
          try {
            final len = i.readU32(a[0]);
            if (len >= 8) sink(i.readBytes(a[0] + 8, len - 8));
          } catch (_) {}
          return null;
        },
      },
      'std': {
        'destroy': (i, a) {
          final o = _store[a[0]];
          if (o is JavascriptRuntime) {
            _jsContexts.remove(a[0]);
            try {
              o.dispose();
            } catch (_) {}
          }
          _remove(a[0]);
          return null;
        },
        'buffer_len': (i, a) {
          final b = bytesOf(_store[a[0]]);
          return b == null ? -1 : b.length;
        },
        'read_buffer': (i, a) {
          final b = bytesOf(_store[a[0]]);
          if (b == null) return -1;
          final size = a[2] & 0xFFFFFFFF;
          if (size > b.length) return -2;
          i.writeBytes(a[1], Uint8List.sublistView(b, 0, size));
          return 0;
        },
        'current_date': (i, a) => WasmInstance.f64Bits(DateTime.now().millisecondsSinceEpoch / 1000.0),
        'utc_offset': (i, a) => -DateTime.now().timeZoneOffset.inSeconds,
        'parse_date': (i, a) {
          final s = str(i, a[0], a[1]);
          final fmt = str(i, a[2], a[3]);
          final locale = a[5] > 0 ? str(i, a[4], a[5]) : null;
          final tz = a[7] > 0 ? str(i, a[6], a[7]) : null;
          final t = parseDate(s, fmt, locale, tz);
          return WasmInstance.f64Bits(t ?? -5);
        },
      },
      'defaults': {
        'get': (i, a) {
          final key = str(i, a[0], a[1]);
          final v = settings.get(key);
          if (v == null) return -2;
          if (v is Uint8List) return _put(v);
          return _putEncoded((w) {
            switch (v) {
              case bool b:
                w.boolean(b);
              case int n:
                w.i32(n);
              case double d:
                w.f32(d);
              case String s:
                w.string(s);
              case List l:
                w.stringList(l.map((e) => '$e').toList());
              default:
                w.string('$v');
            }
          });
        },
        'set': (i, a) {
          final key = str(i, a[0], a[1]);
          final kind = a[2];
          if (kind == 6) {
            settings.set(key, null);
            return 0;
          }
          final ptr = a[3];
          final len = i.readU32(ptr);
          final data = i.readBytes(ptr + 8, len - 8);
          final r = PostcardReader(data);
          try {
            settings.set(key, switch (kind) {
              0 => data,
              1 => r.boolean(),
              2 => r.i32(),
              3 => r.f32(),
              4 => r.string(),
              5 => r.stringList(),
              _ => null,
            });
            return 0;
          } catch (_) {
            return -4;
          }
        },
      },
      'net': _netImports(str),
      'html': _htmlImports(str),
      'js': _jsImports(str),
      'canvas': _canvasImports(str),
    };
  }

  // ───────────────────────── canvas（重組打亂的圖片）─────────────────────────

  /// 取出圖片（原始檔案位元組第一次用到時才解碼，解碼後放回原位）
  img.Image? _imageAt(int rid) {
    final o = _store[rid];
    if (o is img.Image) return o;
    if (o is _Canvas) return o.image;
    if (o is Uint8List) {
      final d = img.decodeImage(o);
      if (d != null) _store[rid] = d;
      return d;
    }
    return null;
  }

  /// 書源放在記憶體裡的 postcard 資料：前 4 位元組是總長度（含 8 位元組標頭）
  Uint8List _encodedAt(WasmInstance i, int ptr) {
    final len = i.readU32(ptr);
    if (len < 8) throw const FormatException('資料長度錯誤');
    return i.readBytes(ptr + 8, len - 8);
  }

  Map<String, HostFunction> _canvasImports(String Function(WasmInstance, int, int) str) {
    double f(int v) => WasmInstance.bitsF32(v);
    int r(double v) => v.round();
    _Canvas? ctx(int d) => _store[d] is _Canvas ? _store[d] as _Canvas : null;
    return {
      'new_context': (i, a) {
        final w = r(f(a[0])), h = r(f(a[1]));
        if (w <= 0 || h <= 0 || w > 20000 || h > 60000) return -6;
        return _put(_Canvas(img.Image(width: w, height: h, numChannels: 4)));
      },
      'set_transform': (i, a) {
        final c = ctx(a[0]);
        if (c == null) return -1;
        c.transform = Affine.fromCanvas(f(a[1]), f(a[2]), f(a[3]), f(a[4]), f(a[5]));
        return 0;
      },
      'copy_image': (i, a) {
        final c = ctx(a[0]);
        if (c == null) return -1;
        final src = _imageAt(a[1]);
        if (src == null) return -2;
        final sw = r(f(a[4])), sh = r(f(a[5])), dw = r(f(a[8])), dh = r(f(a[9]));
        if (sw <= 0 || sh <= 0) return -4;
        if (dw <= 0 || dh <= 0) return 0;
        if (!c.transform.isIdentity) {
          drawTransformed(c.image, src, r(f(a[2])), r(f(a[3])), sw, sh, f(a[6]), f(a[7]), f(a[8]), f(a[9]), c.transform);
          return 0;
        }
        img.compositeImage(c.image, src,
            srcX: r(f(a[2])), srcY: r(f(a[3])), srcW: sw, srcH: sh,
            dstX: r(f(a[6])), dstY: r(f(a[7])), dstW: dw, dstH: dh,
            blend: img.BlendMode.direct);
        return 0;
      },
      'draw_image': (i, a) {
        final c = ctx(a[0]);
        if (c == null) return -1;
        final src = _imageAt(a[1]);
        if (src == null) return -2;
        final dw = r(f(a[4])), dh = r(f(a[5]));
        if (dw <= 0 || dh <= 0) return 0;
        if (!c.transform.isIdentity) {
          drawTransformed(c.image, src, 0, 0, src.width, src.height, f(a[2]), f(a[3]), f(a[4]), f(a[5]), c.transform, blend: true);
          return 0;
        }
        img.compositeImage(c.image, src, dstX: r(f(a[2])), dstY: r(f(a[3])), dstW: dw, dstH: dh, blend: img.BlendMode.alpha);
        return 0;
      },
      'fill': (i, a) {
        final c = ctx(a[0]);
        if (c == null) return -1;
        try {
          final paths = parsePath(_encodedAt(i, a[1]), c.transform);
          fillPolygons(c.image, [for (final p in paths) p.points], rgba(f(a[2]), f(a[3]), f(a[4]), f(a[5])));
        } catch (_) {
          return -7;
        }
        return 0;
      },
      'stroke': (i, a) {
        final c = ctx(a[0]);
        if (c == null) return -1;
        final List<SubPath> paths;
        try {
          paths = parsePath(_encodedAt(i, a[1]), c.transform);
        } catch (_) {
          return -7;
        }
        try {
          final t = c.transform;
          strokePaths(c.image, paths, _encodedAt(i, a[2]), math.sqrt((t.a * t.d - t.b * t.c).abs()));
        } catch (_) {
          return -8;
        }
        return 0;
      },
      'draw_text': (i, a) {
        final c = ctx(a[0]);
        if (c == null) return -1;
        if (a[1] < 0 || a[2] < 0) return -9;
        drawText(c.image, str(i, a[1], a[2]), f(a[3]), f(a[4]), f(a[5]), rgba(f(a[7]), f(a[8]), f(a[9]), f(a[10])), c.transform);
        return 0;
      },
      'get_image': (i, a) {
        final c = ctx(a[0]);
        return c == null ? -1 : _put(c.image);
      },
      'new_font': (i, a) => _put('font'),
      'system_font': (i, a) => _put('font'),
      'load_font': (i, a) => _put('font'),
      'new_image': (i, a) {
        if (a[1] <= 0) return -2;
        final d = img.decodeImage(i.readBytes(a[0], a[1]));
        return d == null ? -3 : _put(d);
      },
      'get_image_data': (i, a) {
        final o = _store[a[0]];
        if (o is Uint8List) return _put(o);
        final im = _imageAt(a[0]);
        return im == null ? -2 : _put(Uint8List.fromList(img.encodePng(im, level: 1)));
      },
      'get_image_width': (i, a) => WasmInstance.f32Bits((_imageAt(a[0])?.width ?? 0).toDouble()),
      'get_image_height': (i, a) => WasmInstance.f32Bits((_imageAt(a[0])?.height ?? 0).toDouble()),
    };
  }

  /// 書源要自己處理的圖片（打亂重組）：傳入下載到的圖，回傳處理後的圖檔（JPEG／原檔）
  Future<Uint8List> processPageImage(Uint8List data,
          {int code = 200,
          Map<String, String> headers = const {},
          String? url,
          Map<String, String> requestHeaders = const {},
          Map<String, String>? context}) =>
      _serial(() async {
        final image = _put(data);
        final resp = _putEncoded((w) {
          w.varint(code);
          w.stringMap(headers);
          w.option(url, w.string);
          w.stringMap(requestHeaders);
          w.i32(image);
        });
        final ctx = context == null ? -1 : _putEncoded((w) => w.stringMap(context));
        try {
          final out = await _callResult('process_page_image', [resp, ctx]);
          final rid = PostcardReader(out).i32();
          final o = _store[rid];
          if (o is Uint8List) return o;
          final im = o is _Canvas ? o.image : (o is img.Image ? o : null);
          if (im == null) throw AidokuError('書源處理圖片失敗');
          return Uint8List.fromList(img.encodeJpg(im, quality: 92));
        } finally {
          _store.removeWhere((k, v) => v is img.Image || v is _Canvas || k == image);
          _remove(resp);
          if (ctx >= 0) _remove(ctx);
        }
      });

  Map<String, HostFunction> _netImports(String Function(WasmInstance, int, int) str) {
    _NetReq? req(int d) => _store[d] is _NetReq ? _store[d] as _NetReq : null;
    const methods = ['GET', 'POST', 'PUT', 'HEAD', 'DELETE', 'PATCH', 'OPTIONS', 'CONNECT', 'TRACE'];
    return {
      'init': (i, a) => a[0] >= 0 && a[0] < methods.length ? _put(_NetReq(methods[a[0]])) : -3,
      'set_url': (i, a) {
        final r = req(a[0]);
        if (r == null) return -1;
        final u = str(i, a[1], a[2]);
        if (u.isEmpty) return -2;
        if (Uri.tryParse(u) == null) return -4;
        r.url = u;
        return 0;
      },
      'set_header': (i, a) {
        final r = req(a[0]);
        if (r == null) return -1;
        final k = str(i, a[1], a[2]), v = str(i, a[3], a[4]);
        if (k.isEmpty) return -2;
        r.headers[k] = v;
        return 0;
      },
      'set_body': (i, a) {
        final r = req(a[0]);
        if (r == null) return -1;
        if (a[2] <= 0) return -2;
        r.body = i.readBytes(a[1], a[2]);
        return 0;
      },
      'set_timeout': (i, a) {
        final r = req(a[0]);
        if (r == null) return -1;
        r.timeout = WasmInstance.bitsF64(a[1]);
        return 0;
      },
      'send': (i, a) async {
        final r = req(a[0]);
        if (r == null) return -1;
        if (r.url == null) return -9;
        await _send(r);
        return r.failed ? -10 : 0;
      },
      'send_all': (i, a) async {
        final ptr = a[0], n = a[1];
        if (ptr < 0 || n <= 0) return -1;
        final ids = [for (var k = 0; k < n; k++) i.memView.getInt32((ptr & 0xFFFFFFFF) + k * 4, Endian.little)];
        final codes = List<int>.filled(n, 0);
        await Future.wait([
          for (var k = 0; k < n; k++)
            () async {
              final r = req(ids[k]);
              if (r == null) {
                codes[k] = -1;
                return;
              }
              if (r.url == null) {
                codes[k] = -9;
                return;
              }
              await _send(r);
              if (r.failed) codes[k] = -10;
            }(),
        ]);
        for (var k = 0; k < n; k++) {
          i.writeI32(ptr + k * 4, codes[k]);
        }
        return codes.any((c) => c != 0) ? -10 : 0;
      },
      'data_len': (i, a) {
        final r = req(a[0]);
        if (r == null) return -1;
        return r.data?.length ?? -7;
      },
      'read_data': (i, a) {
        final r = req(a[0]);
        if (r == null) return -1;
        final d = r.data;
        if (d == null) return -7;
        final size = a[2] & 0xFFFFFFFF;
        if (size > d.length) return -6;
        i.writeBytes(a[1], Uint8List.sublistView(d, 0, size));
        return 0;
      },
      'get_image': (i, a) {
        final r = req(a[0]);
        if (r == null) return -1;
        if (r.data == null) return -7;
        return _put(r.data!);
      },
      'get_status_code': (i, a) {
        final r = req(a[0]);
        if (r == null) return -1;
        return r.status ?? -8;
      },
      'get_url': (i, a) {
        final r = req(a[0]);
        if (r == null) return -1;
        if (r.status == null) return -8;
        return _put(r.finalUrl ?? r.url ?? '');
      },
      'get_header': (i, a) {
        final r = req(a[0]);
        if (r == null) return -1;
        if (r.status == null) return -8;
        final k = str(i, a[1], a[2]).toLowerCase();
        final v = r.respHeaders[k];
        return v == null ? -7 : _put(v);
      },
      'html': (i, a) {
        final r = req(a[0]);
        if (r == null) return -1;
        final d = r.data;
        if (d == null) return -7;
        final doc = html_parser.parse(utf8.decode(d, allowMalformed: true));
        return _put(_Doc(doc, r.finalUrl ?? r.url ?? ''));
      },
      'set_rate_limit': (i, a) {
        final unit = switch (a[2]) { 1 => 60, 2 => 3600, _ => 1 };
        _ratePermits = a[0];
        _ratePeriod = a[1] * unit;
        return null;
      },
    };
  }

  Future<void> _waitRate() async {
    if (_ratePermits <= 0 || _ratePeriod <= 0) return;
    while (true) {
      final now = DateTime.now();
      _rateTimes.removeWhere((t) => now.difference(t).inSeconds >= _ratePeriod);
      if (_rateTimes.length < _ratePermits) {
        _rateTimes.add(now);
        return;
      }
      final wait = Duration(seconds: _ratePeriod) - now.difference(_rateTimes.first);
      await Future.delayed(wait.isNegative ? const Duration(milliseconds: 50) : wait);
    }
  }

  /// 書源請求用的連線（iPhone 上換成系統網路層，比較不會被當成機器人）
  static http.Client? nativeClient;
  static http.Client get client => nativeClient ?? AnalyzeUrl.client;

  /// 裝置瀏覽器真正的 User-Agent（App 啟動時從 WebView 讀出來）
  static String? systemUA;
  static String get defaultUA => systemUA ?? AnalyzeUrl.defaultUA;

  /// 遇到真人驗證時呼叫：先在背景自動通過，不行再跳出網頁給使用者點。
  /// 通過回傳 true，請求會自動重送（和原版 Aidoku 一樣）。
  static Future<bool> Function(String url, String userAgent)? challengeSolver;

  Future<void> _send(_NetReq r, {bool retried = false}) async {
    if (_wenkuLogin && (_challenge != null || _loginFailure != null)) {
      r.failed = true;
      return;
    }
    await _waitRate();
    final url = r.url!;
    try {
      final rq = http.Request(r.method, Uri.parse(url));
      final hasUa = r.headers.keys.any((k) => k.toLowerCase() == 'user-agent');
      if (!hasUa) rq.headers['User-Agent'] = defaultUA;
      final cookie = CookieStore.instance.getCookie(url);
      final hasCookie = r.headers.keys.any((k) => k.toLowerCase() == 'cookie');
      if (cookie.isNotEmpty && !hasCookie) rq.headers['Cookie'] = cookie;
      rq.headers.addAll(r.headers);
      // 通過真人驗證的網站：沿用驗證時的 UA，Cookie 才不會失效
      final verifiedUa = VerifiedHosts.uaFor(url);
      if (verifiedUa != null) {
        rq.headers.removeWhere((k, _) => k.toLowerCase() == 'user-agent');
        rq.headers['User-Agent'] = verifiedUa;
      }
      if (hasCookie && cookie.isNotEmpty) {
        // 書源自己帶了 Cookie 時，補上瀏覽器存下的（驗證、登入用）
        final k = rq.headers.keys.firstWhere((k) => k.toLowerCase() == 'cookie');
        final own = rq.headers[k]!;
        final names = own.split(';').map((e) => e.split('=').first.trim()).toSet();
        final extra = cookie.split(';').map((e) => e.trim()).where((e) => e.isNotEmpty && !names.contains(e.split('=').first.trim()));
        if (extra.isNotEmpty) rq.headers[k] = [own, ...extra].join('; ');
      }
      if (r.body != null) rq.bodyBytes = r.body!;
      final timeout = Duration(milliseconds: ((r.timeout ?? 30) * 1000).round().clamp(1000, 120000));
      final resp = await client.send(rq).timeout(timeout);
      final body = await resp.stream.toBytes().timeout(timeout);
      r.status = resp.statusCode;
      r.respHeaders = {for (final e in resp.headers.entries) e.key.toLowerCase(): e.value};
      r.finalUrl = resp is http.BaseResponseWithUrl ? (resp as http.BaseResponseWithUrl).url.toString() : url;
      r.data = body;
      final u = Uri.tryParse(url);
      log?.call('[$sourceId] ${r.method} ${u?.host}${u?.path} → ${resp.statusCode}（${body.length} B）');
      CookieStore.instance.saveResponse(url, resp.headers['set-cookie']);
      if (_wenkuLogin) {
        final code = resp.statusCode;
        final head = utf8.decode(Uint8List.sublistView(body, 0, math.min(20000, body.length)), allowMalformed: true);
        final denied = head.contains('Sorry, you have been blocked') || head.contains('cf-error-details') ||
            (head.contains('Attention Required! | Cloudflare') && r.respHeaders['cf-mitigated'] != 'challenge');
        if (!denied && (isChallengeResponse(code, r.respHeaders, body) ||
            head.contains('<title>Just a moment') || head.contains('__cf_chl_'))) {
          _challenge = (url, defaultUA);
        } else if (code == 429) {
          _loginFailure = AidokuError('網站暫時限制登入次數（HTTP 429），請稍後再試。');
        } else if (code == 403) {
          _loginFailure = AidokuError('網站拒絕存取登入頁（HTTP 403），無法確認帳密。請稍後再試或聯絡網站管理員。');
        } else if (code < 200 || code >= 300) {
          _loginFailure = AidokuError('網站未能完成登入（HTTP $code），請稍後再試。');
        }
        if (_challenge != null || _loginFailure != null) r.failed = true;
        return;
      }
      if (isChallengeResponse(resp.statusCode, r.respHeaders, body)) {
        final ua0 = rq.headers.entries.firstWhere((e) => e.key.toLowerCase() == 'user-agent', orElse: () => const MapEntry('', '')).value;
        final ua = ua0.isEmpty ? defaultUA : ua0;
        log?.call('[$sourceId] 網站要求真人驗證：$url');
        final solver = challengeSolver;
        if (!retried && solver != null) {
          bool ok;
          try {
            ok = await solver(url, ua);
          } catch (_) {
            ok = false;
          }
          if (ok) {
            log?.call('[$sourceId] 驗證通過，重新送出請求');
            r
              ..status = null
              ..data = null
              ..respHeaders = {}
              ..finalUrl = null;
            await _send(r, retried: true);
            return;
          }
        }
        _challenge ??= (url, ua);
      }
    } catch (e) {
      if (_wenkuLogin) {
        _loginFailure = AidokuError('無法連線到輕小說文庫，請確認網路後再試。');
      } else {
        log?.call('[$sourceId] 網路錯誤 $url：$e');
      }
      r.failed = true;
    }
  }

  // ───────────────────────── html ─────────────────────────

  Map<String, HostFunction> _htmlImports(String Function(WasmInstance, int, int) str) {
    Object? get(int d) => _store[d];
    Node? nodeOf(Object? o) => o is _Doc ? o.doc : (o is Node ? o : null);
    String baseOf(Object? o) {
      if (o is _Doc) return o.base;
      if (o is Node) {
        return _docBase[_rootOf(o)] ?? '';
      }
      return '';
    }

    int storeNode(Node n, Object? origin) {
      final root = _rootOf(n);
      if (_docBase[root] == null) _docBase[root] = baseOf(origin);
      return _put(n);
    }

    return {
      'parse': (i, a) {
        final s = str(i, a[0], a[1]);
        final base = a[3] > 0 ? str(i, a[2], a[3]) : '';
        final doc = html_parser.parse(s);
        _docBase[doc] = base;
        return _put(_Doc(doc, base));
      },
      'parse_fragment': (i, a) {
        final s = str(i, a[0], a[1]);
        final base = a[3] > 0 ? str(i, a[2], a[3]) : '';
        final doc = html_parser.parse('<html><head></head><body>$s</body></html>');
        _docBase[doc] = base;
        return _put(_Doc(doc, base));
      },
      'escape': (i, a) => _put(const HtmlEscape(HtmlEscapeMode.element).convert(str(i, a[0], a[1]))),
      'unescape': (i, a) => _put(html_parser.parseFragment(str(i, a[0], a[1])).text ?? ''),
      'kind': (i, a) {
        final o = get(a[0]);
        return switch (o) {
          _Doc() => 7,
          Document() => 7,
          Element() => 5,
          List() => 6,
          Comment() => 4,
          Text() => 2,
          Node() => 1,
          null => -1,
          _ => 0,
        };
      },
      'child_nodes': (i, a) {
        final n = nodeOf(get(a[0]));
        if (n == null) return -1;
        return _put(<Node>[...n.nodes]);
      },
      'has_attr': (i, a) {
        final n = nodeOf(get(a[0]));
        if (n is! Element) return n == null ? -1 : 0;
        final k = str(i, a[1], a[2]);
        return _attrOf(n, k, '') != null ? 1 : 0;
      },
      'set_attr': (i, a) {
        final n = nodeOf(get(a[0]));
        if (n is! Element) return -1;
        final k = str(i, a[1], a[2]), v = str(i, a[3], a[4]);
        if (v.isEmpty) {
          n.attributes.remove(k);
        } else {
          n.attributes[k] = v;
        }
        return 0;
      },
      'remove_attr': (i, a) {
        final n = nodeOf(get(a[0]));
        if (n is! Element) return -1;
        n.attributes.remove(str(i, a[1], a[2]));
        return 0;
      },
      'set_text': (i, a) {
        final n = nodeOf(get(a[0]));
        if (n is! Element) return -1;
        n.text = str(i, a[1], a[2]);
        return 0;
      },
      'set_html': (i, a) {
        final n = nodeOf(get(a[0]));
        if (n is! Element) return -1;
        n.innerHtml = str(i, a[1], a[2]);
        return 0;
      },
      'prepend': (i, a) {
        final n = nodeOf(get(a[0]));
        if (n is! Element) return -1;
        final frag = html_parser.parseFragment(str(i, a[1], a[2]));
        n.nodes.insertAll(0, frag.nodes.toList());
        return 0;
      },
      'append': (i, a) {
        final n = nodeOf(get(a[0]));
        if (n is! Element) return -1;
        final frag = html_parser.parseFragment(str(i, a[1], a[2]));
        n.nodes.addAll(frag.nodes.toList());
        return 0;
      },
      'children': (i, a) {
        final o = get(a[0]);
        final n = nodeOf(o);
        if (n == null) return -1;
        return _put(<Element>[...n.children]);
      },
      'base_uri': (i, a) => _put(baseOf(get(a[0]))),
      'own_text': (i, a) {
        final n = nodeOf(get(a[0]));
        if (n is! Element) return -1;
        return _put(ownText(n));
      },
      'data': (i, a) {
        final n = nodeOf(get(a[0]));
        if (n is Element) return _put(dataOf(n).isEmpty ? n.text : dataOf(n));
        if (n is Comment) return _put(n.data ?? '');
        if (n is Text) return _put(n.text);
        return -1;
      },
      'id': (i, a) {
        final n = nodeOf(get(a[0]));
        if (n is! Element) return -1;
        return _put(n.id);
      },
      'tag_name': (i, a) {
        final n = nodeOf(get(a[0]));
        if (n is! Element) return -1;
        return _put(n.localName ?? '');
      },
      'class_name': (i, a) {
        final n = nodeOf(get(a[0]));
        if (n is! Element) return -1;
        return _put(n.className);
      },
      'has_class': (i, a) {
        final n = nodeOf(get(a[0]));
        if (n is! Element) return -1;
        return n.classes.contains(str(i, a[1], a[2])) ? 1 : 0;
      },
      'add_class': (i, a) {
        final n = nodeOf(get(a[0]));
        if (n is! Element) return -1;
        n.classes.add(str(i, a[1], a[2]));
        return 0;
      },
      'remove_class': (i, a) {
        final n = nodeOf(get(a[0]));
        if (n is! Element) return -1;
        n.classes.remove(str(i, a[1], a[2]));
        return 0;
      },
      'first': (i, a) {
        final o = get(a[0]);
        if (o is! List) return -1;
        return o.isEmpty ? -5 : _put(o.first as Object);
      },
      'last': (i, a) {
        final o = get(a[0]);
        if (o is! List) return -1;
        return o.isEmpty ? -5 : _put(o.last as Object);
      },
      'get': (i, a) {
        final o = get(a[0]);
        if (o is! List) return -1;
        final k = a[1];
        return k >= 0 && k < o.length ? _put(o[k] as Object) : -5;
      },
      'size': (i, a) {
        final o = get(a[0]);
        if (o is! List) return -1;
        return o.length;
      },
      'parent': (i, a) {
        final n = nodeOf(get(a[0]));
        if (n == null) return -1;
        final p = n.parentNode;
        return p == null ? -5 : _put(p);
      },
      'siblings': (i, a) {
        final n = nodeOf(get(a[0]));
        if (n == null) return -1;
        final p = n.parentNode;
        if (n is Element) return _put(<Element>[...?p?.children.where((e) => !identical(e, n))]);
        return _put(<Node>[...?p?.nodes.where((e) => !identical(e, n))]);
      },
      'next': (i, a) {
        final n = nodeOf(get(a[0]));
        if (n == null) return -1;
        if (n is Element) {
          final x = n.nextElementSibling;
          return x == null ? -5 : _put(x);
        }
        final p = n.parentNode;
        if (p == null) return -5;
        final idx = p.nodes.indexOf(n);
        return idx + 1 < p.nodes.length ? _put(p.nodes[idx + 1]) : -5;
      },
      'previous': (i, a) {
        final n = nodeOf(get(a[0]));
        if (n == null) return -1;
        if (n is Element) {
          final x = n.previousElementSibling;
          return x == null ? -5 : _put(x);
        }
        final p = n.parentNode;
        if (p == null) return -5;
        final idx = p.nodes.indexOf(n);
        return idx > 0 ? _put(p.nodes[idx - 1]) : -5;
      },
      'attr': (i, a) {
        final o = get(a[0]);
        if (o == null) return -1;
        final k = str(i, a[1], a[2]);
        final base = baseOf(o);
        if (o is List) {
          for (final e in o.whereType<Element>()) {
            final v = _attrOf(e, k, base);
            if (v != null) return _put(v);
          }
          return _put('');
        }
        final n = nodeOf(o);
        if (n is Element) return _put(_attrOf(n, k, base) ?? '');
        if (n is Document) {
          final root = n.documentElement;
          return _put(root == null ? '' : (_attrOf(root, k, base) ?? ''));
        }
        return -5;
      },
      'outer_html': (i, a) {
        final o = get(a[0]);
        if (o is List) return _put(o.whereType<Node>().map(_outer).join('\n'));
        final n = nodeOf(o);
        if (n == null) return -1;
        return _put(_outer(n));
      },
      'remove': (i, a) {
        final o = get(a[0]);
        if (o is List) {
          for (final n in o.whereType<Node>()) {
            n.remove();
          }
          return 0;
        }
        final n = nodeOf(o);
        if (n == null) return -5;
        n.remove();
        return 0;
      },
      'select': (i, a) {
        final o = get(a[0]);
        if (o == null) return -1;
        final q = str(i, a[1], a[2]);
        if (q.isEmpty) return -2;
        try {
          final roots = o is List ? o.whereType<Node>().toList() : [nodeOf(o)].whereType<Node>().toList();
          if (roots.isEmpty) return -5;
          final out = <Element>[];
          final seen = <Element>{};
          for (final r in roots) {
            for (final e in jsoupSelect(r, q)) {
              if (seen.add(e)) out.add(e);
            }
          }
          if (roots.isNotEmpty) {
            final root = _rootOf(roots.first);
            if (_docBase[root] == null) _docBase[root] = baseOf(o);
          }
          return _put(out);
        } catch (e) {
          log?.call('[$sourceId] 選擇器錯誤「$q」：$e');
          return -4;
        }
      },
      'select_first': (i, a) {
        final o = get(a[0]);
        if (o == null) return -1;
        final q = str(i, a[1], a[2]);
        if (q.isEmpty) return -2;
        try {
          final roots = o is List ? o.whereType<Node>().toList() : [nodeOf(o)].whereType<Node>().toList();
          for (final r in roots) {
            final found = jsoupSelect(r, q);
            if (found.isNotEmpty) return storeNode(found.first, o);
          }
          return -5;
        } catch (e) {
          log?.call('[$sourceId] 選擇器錯誤「$q」：$e');
          return -4;
        }
      },
      'text': (i, a) {
        final o = get(a[0]);
        if (o is List) return _put(o.whereType<Node>().map(normalizedText).where((t) => t.isNotEmpty).join(' '));
        final n = nodeOf(o);
        if (n == null) return -1;
        if (n is Text) return _put(n.text);
        return _put(normalizedText(n));
      },
      'untrimmed_text': (i, a) {
        final o = get(a[0]);
        if (o is List) return _put(o.whereType<Node>().map(wholeText).join());
        final n = nodeOf(o);
        if (n == null) return -1;
        return _put(wholeText(n));
      },
      'html': (i, a) {
        final o = get(a[0]);
        if (o is List) return _put(o.whereType<Element>().map((e) => e.innerHtml).join('\n'));
        final n = nodeOf(o);
        if (n is Element) return _put(n.innerHtml);
        if (n is Document) return _put(n.documentElement?.outerHtml ?? '');
        return -5;
      },
    };
  }

  final _docBase = Expando<String>();

  static Node _rootOf(Node n) {
    var x = n;
    while (x.parentNode != null) {
      x = x.parentNode!;
    }
    return x;
  }

  static String _outer(Node n) {
    if (n is Element) return n.outerHtml;
    if (n is Document) return n.documentElement?.outerHtml ?? '';
    if (n is Text) return const HtmlEscape(HtmlEscapeMode.element).convert(n.text);
    if (n is Comment) return '<!--${n.data}-->';
    return n.text ?? '';
  }

  /// attr，支援 jsoup 的「abs:」前綴（轉成絕對網址）
  static String? _attrOf(Element e, String key, String base) {
    if (key.startsWith('abs:')) {
      final v = _attrOf(e, key.substring(4), base);
      if (v == null || v.isEmpty) return v;
      try {
        return base.isEmpty ? v : Uri.parse(base).resolve(v.trim()).toString();
      } catch (_) {
        return v;
      }
    }
    final v = e.attributes[key];
    if (v != null) return v;
    final lower = key.toLowerCase();
    for (final k in e.attributes.keys) {
      if ('$k'.toLowerCase() == lower) return e.attributes[k];
    }
    return null;
  }

  // ───────────────────────── js ─────────────────────────

  Map<String, HostFunction> _jsImports(String Function(WasmInstance, int, int) str) {
    JavascriptRuntime? ctx(int d) => _store[d] is JavascriptRuntime ? _store[d] as JavascriptRuntime : null;
    String? eval(JavascriptRuntime rt, String code) {
      final r = rt.evaluate(code);
      if (r.isError) {
        log?.call('[$sourceId] JS 錯誤：${r.stringResult}');
        return null;
      }
      return r.stringResult;
    }

    return {
      'context_create': (i, a) {
        final rt = getJavascriptRuntime(xhr: false);
        final d = _put(rt);
        _jsContexts[d] = rt;
        return d;
      },
      'context_eval': (i, a) {
        final rt = ctx(a[0]);
        if (rt == null) return -1;
        final r = eval(rt, str(i, a[1], a[2]));
        return r == null ? -3 : _put(r);
      },
      'context_eval_async': (i, a) async {
        final rt = ctx(a[0]);
        if (rt == null) return -1;
        try {
          final r = await rt.evaluateAsync(str(i, a[1], a[2]));
          final v = await rt.handlePromise(r);
          return v.isError ? -3 : _put(v.stringResult);
        } catch (_) {
          return -3;
        }
      },
      'context_get': (i, a) {
        final rt = ctx(a[0]);
        if (rt == null) return -1;
        final name = jsonEncode(str(i, a[1], a[2]));
        final r = eval(rt, '(function(){var v=globalThis[$name];return v===undefined?"__aidoku_undefined__":String(v)})()');
        return r == null || r == '__aidoku_undefined__' ? -3 : _put(r);
      },
      for (final n in [
        'webview_create', 'webview_set_rule_list', 'webview_load', 'webview_load_html', 'webview_wait_for_load',
        'webview_eval', 'webview_eval_async', 'webview_get_cookies', 'webview_set_cookies', 'webview_wait_for_element',
      ])
        n: (i, a) {
          log?.call('[$sourceId] 尚未支援網頁檢視（$n）');
          return -1;
        },
    };
  }
}

class _Doc {
  final Document doc;
  final String base;
  _Doc(this.doc, this.base);
}

/// 依 ICU 日期格式（Swift DateFormatter 用的格式）解析，回傳 Unix 秒數；失敗回傳 null
double? parseDate(String s, String format, String? locale, String? timeZone) {
  final loc = (locale == null || locale == 'current') ? 'en_US' : locale.replaceAll('-', '_');
  final utc = timeZone != null && timeZone != 'current' && RegExp(r'^(UTC|GMT|Z|Etc/UTC)$', caseSensitive: false).hasMatch(timeZone);
  for (final l in [loc, 'en_US']) {
    try {
      final f = DateFormat(format, l);
      final d = utc ? f.parseUtc(s.trim()) : f.parseLoose(s.trim());
      return d.millisecondsSinceEpoch / 1000.0;
    } catch (_) {}
  }
  return null;
}
