import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_flutter/aidoku/wasm.dart';

/// 用 Rust 編譯的測試程式（test/fixtures/wtest.wasm），比對 wasmtime 算出的結果。
void main() {
  final module = WasmModule(File('test/fixtures/wtest.wasm').readAsBytesSync());
  final cases = (jsonDecode(File('test/fixtures/wtest_expected.json').readAsStringSync()) as List).cast<Map>();

  for (final f in ['ints', 'floats', 'mem', 'calls']) {
    test('與 wasmtime 結果一致：$f', () async {
      final inst = WasmInstance(module, {});
      var n = 0;
      for (final c in cases.where((c) => c['f'] == f)) {
        final args = (c['args'] as List).cast<int>();
        final r = await inst.call(f, args);
        expect(r.single, c['r'], reason: '$f($args)');
        n++;
      }
      expect(n, greaterThan(0));
    });
  }

  test('host 函式可以是非同步的，直譯器會暫停再繼續', () async {
    // (module (import "h" "wait" (func $w (param i32) (result i32)))
    //   (func (export "f") (param i32) (result i32) local.get 0 call $w i32.const 1 i32.add))
    final bytes = base64Decode('AGFzbQEAAAABBgFgAX8BfwIKAQFoBHdhaXQAAAMCAQAHBQEBZgABCgsBCQAgABAAQQFqCwALBG5hbWUBBAEAAXc=');
    final inst = WasmInstance(WasmModule(bytes), {
      'h': {'wait': (inst, args) => Future.delayed(const Duration(milliseconds: 5), () => args[0] * 10)},
    });
    expect(await inst.call('f', [4]), [41]);
  });
}
