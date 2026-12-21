import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:legado_flutter/engine/analyze_url.dart';
import 'package:legado_flutter/engine/web_book.dart';
import 'package:legado_flutter/models/book.dart';
import 'package:legado_flutter/models/book_source.dart';
import 'package:legado_flutter/pages/reader/paginator.dart';
import 'package:legado_flutter/services/webdav.dart';
import 'package:legado_flutter/store.dart';
import 'package:legado_flutter/ui/book_open_route.dart';
import 'package:legado_flutter/ui/widgets.dart' show BookCover;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('分頁', () {
    const style = ReaderStyle(fontSize: 18, lineHeight: 1.8, paraSpacing: 0.6, color: Colors.black);
    final content = List.generate(40, (i) => '　　第$i段：${'這是一段用來測試分頁的文字，' * (i % 5 + 1)}').join('\n');

    test('每頁不超過高度，所有文字都排進去且不重複', () {
      const size = Size(320, 560);
      final pages = paginate('第一章 測試', content, size, style);
      expect(pages.length, greaterThan(3));
      // 把每頁內容接回去要等於原文（去掉換行與標題）
      final joined = pages.expand((p) => p.items).where((i) => !i.isTitle).map((i) => i.text).join();
      expect(joined.replaceAll('\n', ''), content.replaceAll('\n', ''));
      // 頁面起訖連續
      for (var i = 1; i < pages.length; i++) {
        expect(pages[i].start, pages[i - 1].end);
      }
      expect(pages.last.end, greaterThanOrEqualTo(content.length - 1));
    });

    test('字級變大頁數變多', () {
      const size = Size(320, 560);
      final a = paginate('', content, size, style);
      final b = paginate('', content, size,
          const ReaderStyle(fontSize: 26, lineHeight: 1.8, paraSpacing: 0.6, color: Colors.black));
      expect(b.length, greaterThan(a.length));
    });

    testWidgets('實際畫出的頁面不會溢出', (tester) async {
      const size = Size(320, 560);
      final pages = paginate('第一章', content, size, style);
      for (final p in pages.take(5)) {
        await tester.pumpWidget(MaterialApp(
          home: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: size.width, height: size.height, child: PageView2(page: p, style: style)),
          ),
        ));
        expect(tester.takeException(), isNull);
      }
    });
  });

  group('發現頁', () {
    setUp(() {
      AnalyzeUrl.client = MockClient((req) async {
        if (req.url.path == '/sort/1/2.html') {
          return http.Response('<div class="b"><a href="/x">玄幻書</a></div>', 200, headers: {'content-type': 'text/html; charset=utf-8'});
        }
        return http.Response('', 404);
      });
    });

    test('解析 分類::網址 格式', () async {
      final s = BookSource({
        'bookSourceUrl': 'https://a.com',
        'exploreUrl': '玄幻::/sort/1/{{page}}.html&&都市::/sort/2/{{page}}.html\n排行榜::',
      });
      final kinds = await WebBook(s).exploreKinds();
      expect(kinds.map((k) => k.title), ['玄幻', '都市', '排行榜']);
      expect(kinds.first.url, '/sort/1/{{page}}.html');
    });

    test('解析 JSON 格式與 ruleExplore 沿用 ruleSearch', () async {
      final s = BookSource({
        'bookSourceUrl': 'https://a.com',
        'exploreUrl': '[{"title":"玄幻","url":"/sort/1/{{page}}.html"},{"title":"分隔"}]',
        'ruleSearch': {'bookList': 'class.b', 'name': 'tag.a@text', 'bookUrl': 'tag.a@href'},
        'ruleExplore': {},
      });
      final kinds = (await WebBook(s).exploreKinds()).where((k) => k.url.isNotEmpty).toList();
      expect(kinds.length, 1);
      final books = await WebBook(s).explore(kinds.first.url, page: 2);
      expect(books.single.name, '玄幻書');
      expect(books.single.bookUrl, 'https://a.com/x');
    });
  });

  group('本機匯入與 WebDAV', () {
    test('匯入含 BOM 的檔案', () async {
      await AppStore.instance.load();
      AppStore.instance.sources.clear();
      final bytes = [0xEF, 0xBB, 0xBF, ...utf8.encode('[{"bookSourceUrl":"https://f.com","bookSourceName":"檔案源"}]')];
      expect(await AppStore.instance.importSourceBytes(bytes), 1);
      expect(AppStore.instance.sources.single.name, '檔案源');
      expect(() => AppStore.instance.importSourceText('{"x":1}'), throwsFormatException);
    });

    test('備份、還原、進度同步', () async {
      final files = <String, List<int>>{};
      AnalyzeUrl.client = MockClient((req) async {
        expect(req.headers['Authorization'], 'Basic ${base64.encode(utf8.encode('u:p'))}');
        final path = req.url.path;
        switch (req.method) {
          case 'PROPFIND':
            return http.Response('', 207);
          case 'MKCOL':
            return http.Response('', 201);
          case 'PUT':
            files[path] = req.bodyBytes;
            return http.Response('', 201);
          case 'GET':
            return files.containsKey(path) ? http.Response.bytes(files[path]!, 200) : http.Response('', 404);
        }
        return http.Response('', 405);
      });
      final store = AppStore.instance;
      await store.load();
      store.sources
        ..clear()
        ..add(BookSource({'bookSourceUrl': 'https://s.com', 'bookSourceName': 'S'}));
      final book = Book(name: '書', author: '某', bookUrl: 'https://s.com/b', origin: 'https://s.com', lastReadTime: 100);
      store.shelf
        ..clear()
        ..add(book);

      final dav = WebDav('https://dav.example.com/dav', 'u', 'p');
      expect(await dav.check(), isNull);
      await dav.backup();
      expect(files.keys, contains('/dav/legado_flutter/backup.zip'));

      store.sources.clear();
      store.shelf.clear();
      final (s, b) = await dav.restore();
      expect((s, b), (1, 1));
      expect(store.shelf.single.name, '書');

      book
        ..durChapterIndex = 42
        ..durChapterTitle = '第四十三章'
        ..lastReadTime = 999;
      await dav.uploadProgress(book);
      final other = Book(name: '書', author: '某', bookUrl: 'https://other.com/b', origin: 'x', lastReadTime: 500);
      expect(await dav.pullProgress(other), isTrue);
      expect(other.durChapterIndex, 42);
      expect(await dav.pullProgress(other), isFalse); // 已經是最新
    });
  });

  group('開書動畫', () {
    testWidgets('封面翻開進場、閱讀頁狀態不重建、左緣右滑可合上返回', (t) async {
      final book = Book(name: '測試書', author: '某', bookUrl: 'https://s.com/anim', origin: 'local');
      late BuildContext shelf;
      await t.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(builder: (c) {
            shelf = c;
            return Align(
              alignment: Alignment.topLeft,
              child: Padding(padding: const EdgeInsets.all(20), child: BookCover(book: book, width: 80)),
            );
          }),
        ),
      ));
      final rect = findCoverRect(shelf, book.bookUrl);
      expect(rect, isNotNull);
      expect(rect!.left, 20);
      expect(rect.width, 80);
      expect(findCoverRect(shelf, 'https://s.com/other'), isNull);

      Navigator.of(shelf).push(BookOpenRoute<void>(
        builder: (_) => const _AnimCounter(),
        book: book,
        from: rect,
        anchors: [shelf],
      ));
      await t.pump();
      await t.pump(const Duration(milliseconds: 150));
      // 動畫中：書架封面＋翻開中的封面
      expect(find.byType(BookCover), findsNWidgets(2));
      final during = t.state(find.byType(_AnimCounter));
      await t.pumpAndSettle();
      expect(identical(t.state(find.byType(_AnimCounter)), during), isTrue);

      await t.tap(find.text('0'));
      await t.pump();
      expect(find.text('1'), findsOneWidget);

      await t.dragFrom(const Offset(4, 300), const Offset(500, 0));
      await t.pumpAndSettle();
      expect(find.byType(_AnimCounter), findsNothing);
    });
  });
}

class _AnimCounter extends StatefulWidget {
  const _AnimCounter();
  @override
  State<_AnimCounter> createState() => _AnimCounterState();
}

class _AnimCounterState extends State<_AnimCounter> {
  int n = 0;
  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(child: TextButton(onPressed: () => setState(() => n++), child: Text('$n'))),
      );
}
