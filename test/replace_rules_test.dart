import 'package:flutter_test/flutter_test.dart';
import 'package:legado_flutter/models/book.dart';
import 'package:legado_flutter/services/replace_rules.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final book = Book(name: '十日终焉', bookUrl: 'https://a.com/b/1', origin: 'https://src.com');

  test('文本與正則替換（正則可用 \$1）', () {
    expect(ReplaceRule(pattern: '广告', replacement: '').apply('正文广告正文'), '正文正文');
    final r = ReplaceRule(pattern: r'第(\d+)章', replacement: r'Chapter $1', isRegex: true);
    expect(r.apply('第12章 標題'), 'Chapter 12 標題');
    // 正則寫錯不會壞掉
    expect(ReplaceRule(pattern: '(', isRegex: true).apply('abc'), 'abc');
  });

  test('作用範圍：書名、書源、全局；替換對象：標題／正文', () async {
    SharedPreferences.setMockInitialValues({});
    final rr = ReplaceRules.instance;
    await rr.load();
    await rr.import('''[
      {"name":"全局","pattern":"AD","replacement":""},
      {"name":"本書","pattern":"山羊头","replacement":"羊头人","scope":"十日终焉"},
      {"name":"別本","pattern":"正文","replacement":"X","scope":"別的書"},
      {"name":"書源","pattern":"齐夏","replacement":"QX","scope":"https://src.com"},
      {"name":"標題","pattern":"第","replacement":"","scopeTitle":true,"scopeContent":false},
      {"name":"停用","pattern":"正","replacement":"","isEnabled":false}
    ]''');
    expect(rr.rules.length, 6);
    expect(rr.applyContent(book, 'AD山羊头对齐夏说：正文'), '羊头人对QX说：正文');
    expect(rr.applyTitle(book, '第7章'), '7章');
    expect(rr.rules.firstWhere((r) => r.name == '書源').scopeKind, 'source');
    expect(rr.rules.firstWhere((r) => r.name == '本書').scopeKind, 'book');
    // 重新匯入同樣的規則不會重複
    await rr.import(rr.exportJson());
    expect(rr.rules.length, 6);
    await rr.load();
    expect(rr.rules.length, 6);
  });
}
