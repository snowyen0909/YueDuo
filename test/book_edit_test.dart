import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_flutter/models/book.dart';
import 'package:legado_flutter/pages/book_edit_sheet.dart';
import 'package:legado_flutter/services/book_cache.dart';
import 'package:legado_flutter/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({'settings': '{"disclaimerAcceptedVersion":"v1.0"}'});
    await AppStore.instance.load();
  });

  test('Book.customFields 序列化與複製正確保留鎖定欄位', () {
    final b = Book(
      name: '原書名',
      author: '原作者',
      bookUrl: 'https://example.com/b/1',
      origin: 'https://example.com',
      customFields: {'name', 'coverUrl'},
    );
    final j = b.toJson();
    expect(j['customFields'], unorderedEquals(['name', 'coverUrl']));
    final restored = Book.fromJson(j);
    expect(restored.isCustom('name'), isTrue);
    expect(restored.isCustom('coverUrl'), isTrue);
    expect(restored.isCustom('author'), isFalse);

    final copied = restored.copy();
    copied.customFields.add('intro');
    expect(restored.isCustom('intro'), isFalse);
  });

  test('BookCache 自訂封面儲存、換源遷移與備份還原', () async {
    final tmp = await Directory.systemTemp.createTemp('custom_cover_test_');
    final prevRoot = BookCache.localRootPath;
    BookCache.localRootPath = tmp.path;
    try {
      final b1 = Book(name: '書一', bookUrl: 'https://a.test/1', origin: 'https://a.test');
      final b2 = Book(name: '書二', bookUrl: 'https://b.test/2', origin: 'https://b.test');
      final bytes = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 1, 2, 3, 4]);

      final localUrl = await BookCache.saveCustomCover(b1, bytes, ext: 'png');
      expect(localUrl, startsWith('localfile:custom_cover_'));
      expect(localUrl, endsWith('.png'));
      b1.coverUrl = localUrl;

      final p1 = BookCache.localFile(b1, localUrl.substring(10))!;
      expect(await File(p1).readAsBytes(), bytes);

      // 換源遷移封面
      await BookCache.migrateCustomCover(b1, b2);
      final p2 = BookCache.localFile(b2, localUrl.substring(10))!;
      expect(await File(p2).readAsBytes(), bytes);

      // 匯出與還原到新目錄
      final exported = await BookCache.exportCustomCovers();
      expect(exported.length, 2);
      final tmp2 = await Directory.systemTemp.createTemp('custom_cover_restore_');
      try {
        BookCache.localRootPath = tmp2.path;
        await BookCache.importCustomCovers(exported);
        final restoredPath = BookCache.localFile(b1, localUrl.substring(10))!;
        expect(await File(restoredPath).readAsBytes(), bytes);
      } finally {
        if (await tmp2.exists()) await tmp2.delete(recursive: true);
      }
    } finally {
      BookCache.localRootPath = prevRoot;
      if (await tmp.exists()) await tmp.delete(recursive: true);
    }
  });

  testWidgets('showBookEditSheet 編輯書名、作者、標籤並鎖定 customFields 與同步書架', (tester) async {
    final book = Book(
      name: '舊書名',
      author: '舊作者',
      bookUrl: 'https://example.com/book/42',
      origin: 'https://example.com',
      originName: '測試書源',
    );
    await AppStore.instance.addToShelf(book);

    BookEditResult? result;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: ElevatedButton(
              onPressed: () async {
                result = await showBookEditSheet(context, book);
              },
              child: const Text('編輯'),
            ),
          ),
        ),
      ),
    ));

    await tester.tap(find.text('編輯'));
    await tester.pumpAndSettle();

    expect(find.text('編輯書籍'), findsOneWidget);
    expect(find.text('選擇圖片'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextField, '書名'), '新書名');
    await tester.enterText(find.widgetWithText(TextField, '作者'), '新作者');
    await tester.enterText(find.widgetWithText(TextField, '標籤／分類'), '奇幻,完結');

    await tester.tap(find.text('儲存'));
    await tester.pumpAndSettle();

    expect(result, BookEditResult.saved);
    expect(book.name, '新書名');
    expect(book.author, '新作者');
    expect(book.kind, '奇幻,完結');
    expect(book.isCustom('name'), isTrue);
    expect(book.isCustom('author'), isTrue);
    expect(book.isCustom('kind'), isTrue);
    expect(book.isCustom('intro'), isFalse);
    expect(AppStore.instance.shelf.first.name, '新書名');
  });
}
