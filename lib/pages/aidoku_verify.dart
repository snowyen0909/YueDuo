// Aidoku 書源的真人驗證（Cloudflare 等），做法和原版 Aidoku 一樣：
// 1. 被擋下時先在背景用看不見的網頁自動通過（多數「請稍候…」的檢查不用人點）
// 2. 背景過不了才跳出網頁，讓使用者勾「我不是機器人」；通過後自動關閉
// 3. 存下 Cookie 和驗證時的瀏覽器身分（UA），請求自動重送

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../aidoku/runtime.dart';
import '../engine/cookie_store.dart';
import '../ui/app_host.dart' show navigatorKey;
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'browser_page.dart';

/// 進行中的驗證（同一個網站一次只驗證一次，其他請求等結果）
final _inflight = <String, Future<bool>>{};

/// 使用者剛關掉沒通過的網站：一段時間內不再自動跳出來（改顯示「驗證」按鈕）
final _declined = <String, DateTime>{};

/// App 啟動時呼叫：讓書源遇到驗證時自動處理
void installChallengeSolver() {
  AidokuRuntime.challengeSolver = (url, ua) => _solve(url, ua, interactive: true, force: false);
}

String _hostOf(String url) => Uri.tryParse(url)?.host ?? url;

Future<bool> _solve(String url, String ua, {required bool interactive, required bool force}) {
  final host = _hostOf(url);
  final running = _inflight[host];
  if (running != null) return running;
  final f = _run(url, ua, interactive: interactive, force: force).whenComplete(() => _inflight.remove(host));
  return _inflight[host] = f;
}

Future<bool> _run(String url, String ua, {required bool interactive, required bool force}) async {
  if (!BrowserPage.supported) return false;
  final host = _hostOf(url);
  if (await _headless(url, ua)) {
    _remember(url, ua);
    return true;
  }
  if (!interactive) return false;
  final declined = _declined[host];
  if (!force && declined != null && DateTime.now().difference(declined) < const Duration(minutes: 2)) return false;
  if (!force && WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return false;
  final nav = navigatorKey.currentState;
  if (nav == null) return false;
  final r = await nav.push<String>(
    MaterialPageRoute(
      builder: (_) => BrowserPage(
        url: url,
        title: '真人驗證',
        userAgent: ua,
        closeWhenPassed: true,
        hint: '網站要確認你不是機器人。請完成頁面上的驗證（例如勾選方塊），通過後會自動回到 App 繼續。',
      ),
    ),
  );
  if (r == 'ok') {
    _declined.remove(host);
    _remember(url, ua);
    return true;
  }
  _declined[host] = DateTime.now();
  return false;
}

/// 記下驗證時的 UA（主網域），之後同網站的請求都用它
void _remember(String url, String ua) {
  final host = _hostOf(url);
  final parts = host.split('.');
  VerifiedHosts.set(parts.length > 2 ? parts.sublist(parts.length - 2).join('.') : host, ua);
}

/// 背景載入網頁，等驗證自己過（最多 12 秒）
Future<bool> _headless(String url, String ua) async {
  var loaded = false;
  HeadlessInAppWebView? view;
  try {
    view = HeadlessInAppWebView(
      initialUrlRequest: URLRequest(url: WebUri(url)),
      initialSettings: browserSettings(userAgent: ua)..useShouldOverrideUrlLoading = false,
      onLoadStop: (_, __) => loaded = true,
    );
    await view.run();
    final end = DateTime.now().add(const Duration(seconds: 12));
    while (DateTime.now().isBefore(end)) {
      await Future.delayed(const Duration(milliseconds: 600));
      if (!loaded) continue;
      final r = await view.webViewController?.evaluateJavascript(source: challengeCheckJs);
      if ('$r' == '10') {
        await _saveCookies(url);
        return true;
      }
    }
    return false;
  } catch (_) {
    return false;
  } finally {
    try {
      await view?.dispose();
    } catch (_) {}
  }
}

Future<void> _saveCookies(String url) async {
  try {
    final list = await CookieManager.instance().getCookies(url: WebUri(url));
    if (list.isNotEmpty) CookieStore.instance.setCookie(url, list.map((c) => '${c.name}=${c.value}').join('; '));
  } catch (_) {}
}

/// 「驗證」按鈕：一定跳出網頁（不管剛剛是不是關掉過）
Future<bool> solveChallenge(BuildContext context, AidokuChallenge c) async {
  if (!BrowserPage.supported) {
    toast(context, '這個平台沒有內建瀏覽器，無法驗證');
    return false;
  }
  final ok = await _solve(c.url, c.userAgent, interactive: true, force: true);
  if (context.mounted) toast(context, ok ? '驗證通過，重新載入中' : '還沒通過驗證');
  return ok;
}

/// 錯誤畫面下方的按鈕：真人驗證錯誤顯示「驗證」，其他顯示「重試」
class AidokuErrorAction extends StatelessWidget {
  final Object? error;
  final VoidCallback retry;
  const AidokuErrorAction({super.key, required this.error, required this.retry});

  @override
  Widget build(BuildContext context) {
    final e = error;
    if (e is AidokuChallenge) {
      return Wrap(spacing: 8, alignment: WrapAlignment.center, children: [
        FilledButton.icon(
          icon: const Icon(Icons.verified_user_outlined),
          label: const Text('驗證'),
          onPressed: () async {
            if (await solveChallenge(context, e)) retry();
          },
        ),
        OutlinedButton(onPressed: retry, child: const Text('重試')),
      ]);
    }
    return FilledButton(onPressed: retry, child: const Text('重試'));
  }
}

/// 一般錯誤文字
String aidokuErrorText(Object e) => friendlyError(e);
