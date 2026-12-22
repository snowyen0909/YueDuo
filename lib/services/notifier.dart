// 下載完成等提醒：App 在前景時用畫面底部提示，在背景時用系統通知。

import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import 'debug_log.dart';

class Notifier {
  Notifier._();
  static final instance = Notifier._();

  final _plugin = FlutterLocalNotificationsPlugin();
  bool _ready = false;
  bool _asked = false;
  int _id = 100;

  /// 畫面內提示（由 UI 層設定）
  void Function(String msg)? inApp;

  Future<void> _init() async {
    if (_ready) return;
    _ready = true;
    try {
      await _plugin.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('ic_notification'),
          iOS: DarwinInitializationSettings(
            requestAlertPermission: false,
            requestBadgePermission: false,
            requestSoundPermission: false,
          ),
        ),
      );
    } catch (e) {
      DebugLog.add('通知', '初始化失敗：$e');
    }
  }

  /// 開始下載時先要通知權限（只會問一次）
  Future<void> askPermission() async {
    await _init();
    if (_asked) return;
    _asked = true;
    try {
      await _plugin
          .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
          ?.requestNotificationsPermission();
      await _plugin
          .resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>()
          ?.requestPermissions(alert: true, sound: true);
    } catch (e) {
      DebugLog.add('通知', '要求權限失敗：$e');
    }
  }

  Future<void> notify(String title, String body) async {
    final st = WidgetsBinding.instance.lifecycleState;
    final foreground = st == null || st == AppLifecycleState.resumed;
    if (foreground && inApp != null) {
      inApp!('$title：$body');
      return;
    }
    await _init();
    try {
      await _plugin.show(
        id: _id++,
        title: title,
        body: body,
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails('downloads', '下載通知'),
          iOS: DarwinNotificationDetails(presentAlert: true, presentSound: true, presentBanner: true, presentList: true),
        ),
      );
    } catch (e) {
      DebugLog.add('通知', '顯示失敗：$e');
      inApp?.call('$title：$body');
    }
  }
}
