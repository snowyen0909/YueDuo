// Aidoku 相容性：小說（文字章節）、首頁版面、真人驗證、登入狀態。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:legado_flutter/aidoku/aidoku_manager.dart';
import 'package:legado_flutter/aidoku/canvas_draw.dart';
import 'package:archive/archive.dart';
import 'package:image/image.dart' as img;
import 'package:legado_flutter/aidoku/home.dart';
import 'package:legado_flutter/aidoku/image_provider.dart';
import 'package:legado_flutter/aidoku/models.dart';
import 'package:legado_flutter/aidoku/postcard.dart';
import 'package:legado_flutter/aidoku/runtime.dart';
import 'package:legado_flutter/engine/analyze_url.dart';
import 'package:legado_flutter/engine/cookie_store.dart';
import 'package:legado_flutter/engine/kv_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late Map<String, dynamic> site;
  final uas = <String>[];
  var blocked = false;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await KvStore.instance.load();
    await CookieStore.instance.load();
    site = jsonDecode(utf8.decode(gzip.decode(File('test/fixtures/aidoku/suduguu_site.json.gz').readAsBytesSync())));
    AnalyzeUrl.client = MockClient((req) async {
      uas.add(req.headers['User-Agent'] ?? req.headers['user-agent'] ?? '');
      if (blocked) {
        return http.Response.bytes(utf8.encode('<!DOCTYPE html><html><head><title>Just a moment...</title></head>'
            '<body><script src="/cdn-cgi/challenge-platform/h/b/orchestrate/chl_page/v1"></script></body></html>'),
            403,
            headers: {'content-type': 'text/html', 'cf-mitigated': 'challenge', 'server': 'cloudflare'});
      }
      final hit = site[req.url.toString()];
      if (hit == null) return http.Response('not found', 404);
      return http.Response.bytes(utf8.encode(hit['body'] as String), hit['status'] as int,
          headers: {'content-type': '${hit['type'] ?? 'text/html; charset=utf-8'}'});
    });
    AidokuManager.rootOverride = Directory.systemTemp.createTempSync('aidoku_compat').path;
  });

  test('Markdown 轉成閱讀器正文（圖片獨立一行）', () {
    final t = markdownToText('# 第一章\n\n他說：**你好**，*再見*。\n\n![插圖](https://img.example/a.jpg)\n\n'
        '[連結](https://x)與\\*星號\\*<br>下一行\n\n---\n\n&lt;完&gt;');
    expect(t.split('\n'), [
      '第一章',
      '他說：你好，再見。',
      '<img src="https://img.example/a.jpg">',
      '連結與*星號*',
      '下一行',
      '<完>',
    ]);
  });

  test('canvas：變形、填色、描邊、文字', () {
    final w = PostcardWriter();
    // 矩形 (10,10)-(30,20)，用 moveTo／lineTo／close
    w.varint(5);
    void pt(int op, double x, double y) {
      w.varint(op);
      w.f32(x);
      w.f32(y);
    }
    pt(0, 10, 10);
    pt(1, 30, 10);
    pt(1, 30, 20);
    pt(1, 10, 20);
    w.varint(5);
    final path = w.toBytes();
    final im = img.Image(width: 40, height: 40, numChannels: 4);
    fillPolygons(im, [for (final p in parsePath(path, Affine.identity)) p.points], rgba(1, 0, 0, 1));
    expect(im.getPixel(20, 15).r, 255);
    expect(im.getPixel(5, 5).a, 0);
    // 平移 5 後再填藍色
    final moved = parsePath(path, Affine.fromCanvas(5, 5, 1, 1, 0));
    expect(moved.first.points.first, (15.0, 15.0));
    // 描邊：2px 綠線
    final sw = PostcardWriter()
      ..f32(0)
      ..f32(1)
      ..f32(0)
      ..f32(1)
      ..f32(2)
      ..u8(2)
      ..u8(2)
      ..f32(10);
    sw.list<double>([], sw.f32);
    sw.f32(0);
    strokePaths(im, parsePath(path, Affine.identity), sw.toBytes(), 1);
    expect(im.getPixel(20, 10).g, 255);
    // 旋轉 180 度複製一塊
    final src = img.Image(width: 2, height: 1, numChannels: 4)
      ..setPixelRgba(0, 0, 255, 0, 0, 255)
      ..setPixelRgba(1, 0, 0, 0, 255, 255);
    final dst = img.Image(width: 4, height: 2, numChannels: 4);
    drawTransformed(dst, src, 0, 0, 2, 1, 0, 0, 2, 1, Affine.fromCanvas(2, 1, 1, 1, 3.141592653589793));
    expect(dst.getPixel(1, 0).r, 255, reason: '旋轉後紅色在右邊');
    expect(dst.getPixel(0, 0).b, 255);
    drawText(dst, 'A', 14, 0, 0, rgba(1, 1, 1, 1), Affine.identity);
  });

  test('首頁版面：完整版面與部分結果合併', () {
    final w = PostcardWriter();
    void link(PostcardWriter w, String title, {String? url, AListing? listing, AManga? manga}) {
      w.string(title);
      w.option<String>(null, w.string);
      w.option<String>('https://img/$title.jpg', w.string);
      if (url == null && listing == null && manga == null) {
        w.u8(0);
        return;
      }
      w.u8(1);
      if (url != null) {
        w.varint(0);
        w.string(url);
      } else if (listing != null) {
        w.varint(1);
        listing.write(w);
      } else {
        w.varint(2);
        manga!.write(w);
      }
    }

    // 部分結果 0：版面（兩個空區塊）
    w.varint(0);
    w.varint(2);
    // 區塊 1：輪播（空）
    w.option<String>(null, w.string);
    w.option<String>(null, w.string);
    w.varint(0);
    w.varint(0); // links
    w.option<double>(5, w.f32);
    w.option<int>(null, w.i32);
    w.option<int>(null, w.i32);
    // 區塊 2：排行（空）
    w.option<String>('排行', w.string);
    w.option<String>(null, w.string);
    w.varint(3);
    w.boolean(true);
    w.option<int>(5, w.i32);
    w.varint(0);
    w.option<AListing>(AListing('rank', '排行'), (l) => l.write(w));
    final layoutBytes = w.toBytes();

    var layout = AHomeLayout(const []).merge(PostcardReader(layoutBytes));
    expect(layout.components.length, 2);
    expect(layout.components.every((c) => c.isEmpty), isTrue);

    // 部分結果 1：補上「排行」的內容
    final w2 = PostcardWriter();
    w2.varint(1);
    w2.option<String>('排行', w2.string);
    w2.option<String>(null, w2.string);
    w2.varint(3);
    w2.boolean(true);
    w2.option<int>(5, w2.i32);
    w2.varint(3);
    for (final n in ['甲', '乙', '丙']) {
      w2.string(n);
      w2.option<String>('副標', w2.string);
      w2.option<String>(null, w2.string);
      w2.u8(1);
      w2.varint(2);
      AManga(key: n, title: n).write(w2);
    }
    w2.option<AListing>(AListing('rank', '排行'), (l) => l.write(w2));
    layout = layout.merge(PostcardReader(w2.toBytes()));
    final rank = layout.components[1];
    expect(rank.kind, 3);
    expect(rank.ranking, isTrue);
    expect(rank.links.map((l) => l.manga?.title), ['甲', '乙', '丙']);
    expect(rank.listing?.id, 'rank');

    // 連結的三種值
    final w3 = PostcardWriter();
    w3.varint(3);
    link(w3, 'a', url: 'https://x/a');
    link(w3, 'b', listing: AListing('l', 'L'));
    link(w3, 'c');
    final r = PostcardReader(w3.toBytes());
    final links = r.list(() => ALink.read(r));
    expect(links[0].url, 'https://x/a');
    expect(links[1].listing?.name, 'L');
    expect(links[2].url, isNull);

    // 篩選值讀回來
    final w4 = PostcardWriter();
    const MultiSelectFilter('genre', ['a'], ['b']).write(w4);
    const RangeFilter('year', 2000, null).write(w4);
    final r4 = PostcardReader(w4.toBytes());
    final f1 = FilterValue.read(r4) as MultiSelectFilter, f2 = FilterValue.read(r4) as RangeFilter;
    expect([f1.id, f1.included, f1.excluded], ['genre', ['a'], ['b']]);
    expect([f2.id, f2.from, f2.to], ['year', 2000, null]);
  });

  test('判斷 Cloudflare 驗證頁', () {
    Uint8List b(String s) => Uint8List.fromList(utf8.encode(s));
    expect(isChallengeResponse(403, {}, b('<title>Just a moment...</title>')), isTrue);
    expect(isChallengeResponse(200, {'cf-mitigated': 'challenge'}, b('')), isTrue);
    expect(isChallengeResponse(503, {}, b('<div id="cf-browser-verification">')), isTrue);
    expect(isChallengeResponse(403, {}, b('Forbidden')), isFalse);
    expect(isChallengeResponse(200, {}, b('<title>Just a moment...</title>')), isFalse);
  });

  test('小說書源：首頁版面、搜尋、目錄、文字章節、自動切成小說', () async {
    final mgr = AidokuManager.instance;
    final s = await mgr.installBytes(File('test/fixtures/aidoku/zh.suduguu-v1.aix').readAsBytesSync());
    expect(s.novel, isTrue, reason: '書源名稱有「小說」字樣，安裝時就標成小說');

    // 首頁版面：書源先送版面再逐塊補內容
    var partials = 0;
    final home = await mgr.home(s, onPartial: (_) => partials++);
    expect(partials, greaterThan(0));
    expect(home.components.map((c) => c.title), ['排行榜', '完结小说', '最新更新']);
    expect(home.components.every((c) => c.kind == 2 && c.links.length == 10 && c.listing != null), isTrue);
    expect(home.components.first.links.first.manga, isNotNull);

    final (books, _) = await mgr.search(s, '斩神', 1);
    expect(books.length, 4);
    final b = books.first;
    expect(b.type, 0, reason: '小說書源的書用小說閱讀器');
    final toc = await mgr.toc(b);
    expect(toc.length, greaterThan(2000));
    expect(toc.first.title, contains('第1章'));

    final text = await mgr.text(b, toc.first);
    final lines = text.split('\n');
    expect(lines.first, '測試段落 168564.html-1，這是示範文字。');
    expect(lines.where((l) => l.startsWith('測試段落 168564-4.html')), isNotEmpty, reason: '分頁的章節要接起來');

    // 從漫畫閱讀器打開：讀到文字章節時丟出 AidokuTextChapter、把書改成小說
    s.novel = false;
    b.type = 2;
    await expectLater(mgr.pages(b, toc.first), throwsA(isA<AidokuTextChapter>()));
    expect(b.type, 0);
    expect(s.novel, isTrue);
  });

  test('備份：Aidoku 書源檔、清單、設定一起備份與還原（密碼不備份）', () async {
    final mgr = AidokuManager.instance;
    final s = await mgr.installBytes(File('test/fixtures/aidoku/zh.suduguu-v1.aix').readAsBytesSync());
    final rt = await mgr.runtime(s.id);
    rt.settings.set('someOption', true);
    rt.settings.set('login.password', 'secret');
    mgr.setRepos(['https://example.com/index.min.json']);
    final data = jsonDecode(jsonEncode(await mgr.backupData())) as Map;
    expect((data['files'] as Map).keys, contains(s.id));
    expect((data['settings'] as Map).keys.any((k) => '$k'.endsWith('.password')), isFalse);
    await mgr.uninstall(s);
    rt.settings.set('someOption', null);
    mgr.setRepos([]);
    expect(mgr.byId(s.id), isNull);
    final n = await mgr.restoreBackup(data);
    expect(n, 1);
    expect(mgr.byId(s.id), isNotNull);
    expect(mgr.repos, ['https://example.com/index.min.json']);
    expect((await mgr.runtime(s.id)).settings.get('someOption'), true);
    rt.settings.set('login.password', null);
  });

  test('真人驗證：被擋時丟出 AidokuChallenge；通過後沿用驗證時的 UA', () async {
    final mgr = AidokuManager.instance;
    final s = mgr.byId('zh.suduguu')!;
    blocked = true;
    try {
      await mgr.search(s, '斩神', 1);
      fail('應該要丟出 AidokuChallenge');
    } on AidokuChallenge catch (e) {
      expect(e.url, startsWith('https://www.suduguu.com/'));
      expect(e.userAgent, isNotEmpty);
      expect(e.toString(), contains('真人驗證'));
    }
    blocked = false;
    VerifiedHosts.set('suduguu.com', 'TestBrowser/1.0');
    uas.clear();
    final (books, _) = await mgr.search(s, '斩神', 1);
    expect(books, isNotEmpty);
    expect(uas, everyElement('TestBrowser/1.0'));
    VerifiedHosts.remove('suduguu.com');
  });

  test('真人驗證自動處理：通過後請求自動重送（同原版 Aidoku）', () async {
    final mgr = AidokuManager.instance;
    final s = mgr.byId('zh.suduguu')!;
    final calls = <String>[];
    blocked = true;
    AidokuRuntime.challengeSolver = (url, ua) async {
      calls.add(url);
      blocked = false; // 模擬在網頁裡通過驗證
      return true;
    };
    try {
      final (books, _) = await mgr.search(s, '斩神', 1);
      expect(books, isNotEmpty);
      expect(calls.length, 1);
      // 驗證沒過：只問一次，接著丟出 AidokuChallenge 讓畫面顯示「驗證」按鈕
      blocked = true;
      calls.clear();
      AidokuRuntime.challengeSolver = (url, ua) async {
        calls.add(url);
        return false;
      };
      await expectLater(mgr.search(s, '斩神', 1), throwsA(isA<AidokuChallenge>()));
      expect(calls.length, 1);
    } finally {
      blocked = false;
      AidokuRuntime.challengeSolver = null;
    }
  });

  test('登入狀態：帳號登入、網頁登入、登出', () async {
    final mgr = AidokuManager.instance;
    final s = mgr.byId('zh.suduguu')!;
    final rt = await mgr.runtime(s.id);
    const basic = {'type': 'login', 'method': 'basic', 'key': 'login'};
    const web = {'type': 'login', 'method': 'web', 'key': 'web', 'localStorageKeys': ['auth']};
    expect(await mgr.loginState(s, basic), isNull);
    expect(await mgr.basicLogin(s, 'login', 'reader', 'pw'), isTrue);
    expect(await mgr.loginState(s, basic), 'reader');
    expect(rt.settings.get('login.password'), 'pw');
    await mgr.logout(s, basic);
    expect(await mgr.loginState(s, basic), isNull);
    expect(rt.settings.get('login.password'), isNull);

    expect(await mgr.webLogin(s, 'web', {'sid': 'abc'}, localStorage: {'auth': '{"token":"t"}'}), isTrue);
    expect(await mgr.loginState(s, web), '已登入');
    expect(rt.settings.get('web.keys'), ['sid']);
    expect(rt.settings.get('web.values'), ['abc']);
    expect(rt.settings.get('web.ls.auth'), '{"token":"t"}');
    await mgr.logout(s, web);
    expect(await mgr.loginState(s, web), isNull);
    expect(rt.settings.get('web.ls.auth'), isNull);
  });

  test('打亂的圖片：書源用 canvas 重組（少年 Jump+ 的 4×4 切片）', () async {
    final zip = ZipDecoder().decodeBytes(File('test/fixtures/aidoku/ja.shonenjumpplus-v2.aix').readAsBytesSync());
    final wasm = zip.files.firstWhere((f) => f.name.endsWith('main.wasm')).content;
    final rt = AidokuRuntime('ja.shonenjumpplus', wasm, AidokuSettings('ja.shonenjumpplus'));
    await rt.init();
    expect(rt.has('process_page_image'), isTrue);
    // 64×64、每格 16×16，第 e 格塗成紅色 e*15
    final src = img.Image(width: 64, height: 64);
    for (var e = 0; e < 16; e++) {
      img.fillRect(src, x1: e % 4 * 16, y1: e ~/ 4 * 16, x2: e % 4 * 16 + 15, y2: e ~/ 4 * 16 + 15, color: img.ColorRgb8(e * 15, 0, 0));
    }
    final out = await rt.processPageImage(Uint8List.fromList(img.encodePng(src)),
        url: 'https://cdn-ak-img.shonenjumpplus.com/public/page/1.jpg', context: {'width': '64', 'height': '64'});
    final o = img.decodeImage(out)!;
    expect([o.width, o.height], [64, 64]);
    // 格子轉置：原本第 e 格（列 r、欄 c）搬到（列 c、欄 r）
    for (var e = 0; e < 16; e++) {
      final dst = e % 4 * 4 + e ~/ 4;
      final px = o.getPixel(dst % 4 * 16 + 8, dst ~/ 4 * 16 + 8);
      expect((px.r - e * 15).abs(), lessThan(6), reason: '第 $e 格');
    }
    // 不是書源 CDN 的圖：原樣回傳
    final same = await rt.processPageImage(Uint8List.fromList(img.encodePng(src)), url: 'https://other/x.png', context: {'width': '64', 'height': '64'});
    expect(img.decodeImage(same)!.getPixel(24, 8).r, 15);
    // 章節圖片行的第三欄標記
    expect(parseProcessMark('P:{"width":"64"}')!.$1, {'width': '64'});
    expect(parseProcessMark('P:null')!.$1, isNull);
    expect(parseProcessMark('{"Referer":"x"}'), isNull);
  });
}
