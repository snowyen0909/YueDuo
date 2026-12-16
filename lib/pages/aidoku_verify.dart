// Aidoku 書源的真人驗證（Cloudflare 等）：開瀏覽器讓使用者通過，存下 Cookie 與 UA 後重試。

import 'package:flutter/material.dart';

import '../aidoku/runtime.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'browser_page.dart';

/// 開瀏覽器通過驗證。通過（拿到 cf_clearance 或使用者自己關閉）回傳 true。
Future<bool> solveChallenge(BuildContext context, AidokuChallenge c) async {
  if (!BrowserPage.supported) {
    toast(context, '這個平台沒有內建瀏覽器，無法驗證');
    return false;
  }
  final host = Uri.tryParse(c.url)?.host ?? '';
  final r = await Navigator.push<String>(
    context,
    MaterialPageRoute(
      builder: (_) => BrowserPage(
        url: c.url,
        title: '真人驗證',
        userAgent: c.userAgent,
        closeOnCookie: 'cf_clearance',
        hint: '請完成網頁上的驗證（勾選「我不是機器人」等）。通過後會自動回到 App；沒有自動關閉的話，看到網站正常內容後按左上角 ✕。',
      ),
    ),
  );
  if (host.isNotEmpty) {
    final parts = host.split('.');
    // 驗證 Cookie 通常設在主網域（.example.com），UA 也記在主網域
    VerifiedHosts.set(parts.length > 2 ? parts.sublist(parts.length - 2).join('.') : host, c.userAgent);
  }
  if (context.mounted) toast(context, r == 'ok' ? '驗證通過，重新載入中' : '已存下瀏覽器的 Cookie，重新載入中');
  return true;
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

/// 一般錯誤文字（真人驗證錯誤也是好懂的中文）
String aidokuErrorText(Object e) => friendlyError(e);
