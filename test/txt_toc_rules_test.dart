import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_flutter/services/local_book.dart';
import 'package:legado_flutter/services/txt_toc_rules.dart';

void main() {
  final rules = TxtTocRules.parse(File('assets/txt_toc_rules.json').readAsStringSync());

  test('Legado 預設 TXT 目錄規則都能編譯，範例都找得到標題', () {
    expect(rules.length, 26);
    final miss = <String>[];
    for (final r in rules) {
      if (r.bySize || r.name == '通用规则') continue; // 通用規則的範例是說明文字，不是標題
      final re = r.regex;
      expect(re, isNotNull, reason: '${r.name} 編譯失敗');
      // 範例前面補一行內文，像書裡的樣子
      final text = '一些內文。\n${r.example}\n更多內文。';
      if (re!.allMatches(text).where((m) => m.group(0)!.trim().isNotEmpty).isEmpty) miss.add(r.name);
    }
    expect(miss, isEmpty);
  });

  test('自動挑規則、指定規則重新拆章', () {
    TxtTocRules.instance.rules = [TxtTocRules.builtin, ...rules];
    const text = '作者：小明\n這是書的前言，介紹一下這本書在講什麼，內容有點長所以會成為一個獨立的章節。\n'
        '第一章 起點\n內容一\n第2章 中段\n內容二\n  第十二回　終局  \n內容三\n';
    final auto = LocalBook.splitText(text, '書', '');
    expect(auto.chapters.map((c) => c.$1), ['前言', '第一章 起點', '第2章 中段', '第十二回　終局']);
    expect(auto.tocRule?.name, '內建（繁簡通用）');
    // 指定「数字 分隔符 标题名称」
    final r = rules.firstWhere((e) => e.name == '数字 分隔符 标题名称');
    final numbered = LocalBook.splitText('1、開始\n內容\n2、結束\n內容', '書', '', rule: r);
    expect(numbered.chapters.map((c) => c.$1), ['1、開始', '2、結束']);
    // 標題改寫
    final rw = TxtTocRule(id: 1, name: 'x', rule: r'^Chapter (\d+)$', replacement: r'第$1章');
    expect(LocalBook.splitText('Chapter 1\na\nChapter 2\nb', '書', '', rule: rw).chapters.map((c) => c.$1), ['第1章', '第2章']);
    // 行內旗標 (?i)
    expect(TxtTocRule.compile('(?i)^chapter')!.hasMatch('CHAPTER 9'), isTrue);
    expect(TxtTocRule.compile('(第'), isNull);
    TxtTocRules.instance.rules = [TxtTocRules.builtin];
  });
}
