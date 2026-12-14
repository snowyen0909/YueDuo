import 'package:flutter/material.dart';

import '../engine/js_engine.dart';
import '../pages/browser_page.dart';
import '../pages/search_page.dart';
import '../store.dart';

final navigatorKey = GlobalKey<NavigatorState>();
final messengerKey = GlobalKey<ScaffoldMessengerState>();

/// 發現頁重新整理的通知（值是書源網址；每次變動都會通知）
final exploreRefresh = ValueNotifier<(String, int)>(('', 0));

/// 書源 JS 要求的介面動作在 App 裡的實作
class AppJsHost implements JsHost {
  static void install() {
    JsEngine.host = AppJsHost();
    AppStoreBridge.inShelf = AppStore.instance.inShelf;
  }

  @override
  void toast(String msg, {bool long = false}) {
    final text = msg.trim();
    if (text.isEmpty) return;
    final lines = '\n'.allMatches(text).length + 1;
    final ctx = navigatorKey.currentContext;
    // 很長的訊息（例如帳號資訊表格）用對話框，其餘用底部提示
    if (lines > 4 && ctx != null) {
      showDialog(
        context: ctx,
        builder: (c) => AlertDialog(
          content: SingleChildScrollView(child: SelectableText(text, style: const TextStyle(height: 1.5))),
          actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('好'))],
        ),
      );
      return;
    }
    messengerKey.currentState
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text), duration: Duration(seconds: long ? 4 : 2)));
  }

  @override
  void openBrowser(String url, String title, {String? html}) {
    navigatorKey.currentState?.push(MaterialPageRoute(builder: (_) => BrowserPage(url: url, html: html, title: title)));
  }

  @override
  Future<String?> browserAwait(String url, String title, {String? html}) async {
    final nav = navigatorKey.currentState;
    if (nav == null) return null;
    return nav.push<String>(
      MaterialPageRoute(builder: (_) => BrowserPage(url: url, html: html, title: title, awaitResult: true)),
    );
  }

  @override
  void refreshExplore(String sourceUrl) => exploreRefresh.value = (sourceUrl, exploreRefresh.value.$2 + 1);

  @override
  void searchBook(String key, {String? sourceUrl}) {
    navigatorKey.currentState?.push(
      MaterialPageRoute(builder: (_) => SearchPage(initial: key, onlySource: sourceUrl)),
    );
  }
}
