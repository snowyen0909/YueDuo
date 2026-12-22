import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_flutter/pages/aidoku_verify.dart';

void main() {
  test('驗證頁不疊加，返回後不連續彈窗，保留手動重試', () async {
    final gate = VerificationGate();
    final closed = Completer<bool>();
    final first = gate.show('a.example', manual: true, open: () => closed.future);
    expect(await gate.show('b.example', manual: true, open: () async => true), isFalse);
    closed.complete(true);
    expect(await first, isTrue);
    expect(await gate.show('a.example', manual: false, open: () async => true), isFalse);
    expect(await gate.show('a.example', manual: true, open: () async => true), isTrue);
    expect(await gate.show('b.example', manual: true, open: () async => true), isTrue);
  });

  test('取消或開啟失敗後仍可操作', () async {
    final gate = VerificationGate();
    expect(await gate.show('a.example', manual: true, open: () async => false), isFalse);
    await expectLater(
        gate.show('a.example', manual: true, open: () async => throw StateError('closed')), throwsStateError);
    expect(await gate.show('a.example', manual: true, open: () async => true), isTrue);
  });
}
