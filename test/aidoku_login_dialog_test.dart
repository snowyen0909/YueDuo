import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_flutter/aidoku/runtime.dart';
import 'package:legado_flutter/pages/aidoku_page.dart';

void main() {
  testWidgets('登入視窗在驗證期間保留輸入，使用者回來後才可再次送出', (tester) async {
    final pending = Completer<bool>();
    var calls = 0;
    bool? result;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
            builder: (context) => TextButton(
                  onPressed: () async {
                    result = await showDialog<bool>(
                      context: context,
                      builder: (_) => AidokuLoginDialog(
                        title: '登入',
                        sourceName: '輕小說文庫',
                        email: false,
                        submit: (username, password) async {
                          calls++;
                          expect(username, 'reader');
                          expect(password, 'sample +文字');
                          if (calls == 1) throw AidokuChallenge('https://example.org/login', '');
                          return pending.future;
                        },
                        verify: (context, _) async {
                          final returned = await Navigator.push<bool>(
                              context,
                              MaterialPageRoute(
                                builder: (page) => Scaffold(
                                  body: TextButton(
                                    onPressed: () => Navigator.pop(page, true),
                                    child: const Text('返回閱多'),
                                  ),
                                ),
                              ));
                          return returned == true;
                        },
                      ),
                    );
                  },
                  child: const Text('打開帳號設定'),
                )),
      ),
    ));
    Future<void> tap(String text) async {
      await tester.tap(find.text(text));
      await tester.pumpAndSettle();
    }

    await tap('打開帳號設定');
    await tap('登入');
    expect(find.text('請輸入帳號和密碼'), findsOneWidget);
    expect(calls, 0);
    await tester.enterText(find.byType(TextField).first, ' reader ');
    await tester.enterText(find.byType(TextField).last, 'sample +文字');
    await tap('登入');
    expect(calls, 1);
    await tap('真人驗證');
    await tap('返回閱多');
    expect(calls, 1);
    expect(result, isNull);
    final pass = tester.widget<TextField>(find.byType(TextField).last);
    expect(pass.obscureText, isTrue);
    expect(pass.controller!.text, 'sample +文字');
    expect(find.text('已返回閱多，請按「登入」送出。'), findsOneWidget);
    await tester.tap(find.text('登入'));
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(calls, 2);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);
    pending.complete(true);
    await tester.pumpAndSettle();
    expect(result, isTrue);
    expect(find.byType(AidokuLoginDialog), findsNothing);
  });
}
