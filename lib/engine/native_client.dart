// iPhone 上用系統的網路層（NSURLSession）連線。
// 系統網路層的 TLS 指紋和 Safari 一樣，Cloudflare 等防護比較不會把請求當成機器人；
// Dart 內建的 HttpClient 指紋很容易被認出來，常常一連就被要求真人驗證。

import 'dart:io';

import 'package:cupertino_http/cupertino_http.dart';
import 'package:http/http.dart' as http;

/// iOS／macOS 回傳系統網路層的 client，其他平台回傳 null
http.Client? createNativeClient() {
  if (!Platform.isIOS && !Platform.isMacOS) return null;
  try {
    final config = URLSessionConfiguration.ephemeralSessionConfiguration()
      // Cookie 由 App 自己管（CookieStore），不要讓系統自動加或存
      ..httpShouldSetCookies = false
      ..httpCookieAcceptPolicy = NSHTTPCookieAcceptPolicy.NSHTTPCookieAcceptPolicyNever
      ..timeoutIntervalForRequest = const Duration(seconds: 60);
    return CupertinoClient.fromSessionConfiguration(config);
  } catch (_) {
    return null;
  }
}
