import 'package:audio_session/audio_session.dart';
import 'package:flutter/material.dart';

import 'pages/bookshelf_page.dart';
import 'pages/explore_page.dart';
import 'pages/rss_page.dart';
import 'pages/settings_page.dart';
import 'pages/sources_page.dart';
import 'aidoku/aidoku_manager.dart';
import 'services/book_cache.dart';
import 'engine/js_engine.dart';
import 'services/debug_log.dart';
import 'services/deep_link.dart';
import 'services/notifier.dart';
import 'services/reading_stats.dart';
import 'store.dart';
import 'ui/app_host.dart';
import 'ui/theme.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await AppStore.instance.load();
  try {
    await BookCache.localRoot();
    await AidokuManager.instance.init();
  } catch (_) {}
  // 朗讀用「播放」類別：鎖定螢幕、切到背景、靜音開關都不會中斷
  AudioSession.instance.then((s) async {
    await s.configure(const AudioSessionConfiguration.speech());
    DebugLog.add('session', '已設定為朗讀（playback / spokenAudio）');
    s.interruptionEventStream.listen((e) => DebugLog.add('session', '中斷 ${e.begin ? '開始' : '結束'}：${e.type.name}'));
    s.becomingNoisyEventStream.listen((_) => DebugLog.add('session', '耳機拔出'));
    s.devicesChangedEventStream.listen((e) => DebugLog.add('session', '音訊裝置變更'));
  }).catchError((Object e) => DebugLog.add('session', '設定失敗：$e')).ignore();
  AppLifecycleListener(onStateChange: (st) => DebugLog.add('app', '狀態：${st.name}'));
  AppJsHost.install();
  ReadingStats.instance.load().ignore();
  JsLogSource.lines = () => List.of(JsEngine.instance.logs);
  JsLogSource.clear = JsEngine.instance.logs.clear;
  Notifier.instance.inApp = (m) => messengerKey.currentState
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(m), duration: const Duration(seconds: 4)));
  runApp(const MyApp());
  DeepLinks.init(navigatorKey);
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    final store = AppStore.instance;
    return ListenableBuilder(
      listenable: store,
      builder: (_, __) {
        AppTheme.useCustom = store.getB('useCustomPalette') && store.get<Map?>('customPalette') != null;
        AppTheme.custom = paletteFromMap(store.get<Map?>('customPalette'));
        return MaterialApp(
        title: '閱讀',
        navigatorKey: navigatorKey,
        scaffoldMessengerKey: messengerKey,
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light(),
        darkTheme: AppTheme.dark(),
        themeMode: switch (store.getS('themeMode')) {
          'light' => ThemeMode.light,
          'dark' => ThemeMode.dark,
          _ => ThemeMode.system,
        },
        home: const HomePage(),
      );
      },
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  int _tab = 0;

  /// 分頁第一次被打開才建立（發現頁會連網，不要一開 App 就載入）
  final _opened = <int>{0};

  static const _items = [
    (Icons.auto_stories_outlined, Icons.auto_stories, '書架'),
    (Icons.explore_outlined, Icons.explore, '發現'),
    (Icons.rss_feed_outlined, Icons.rss_feed, '訂閱'),
    (Icons.hub_outlined, Icons.hub, '書源'),
    (Icons.person_outline, Icons.person, '我的'),
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBody: true,
      body: IndexedStack(
        index: _tab,
        children: [
          const BookshelfPage(),
          _opened.contains(1) ? const ExplorePage() : const SizedBox(),
          _opened.contains(2) ? const RssPage() : const SizedBox(),
          _opened.contains(3) ? const SourcesPage() : const SizedBox(),
          _opened.contains(4) ? const SettingsPage() : const SizedBox(),
        ],
      ),
      bottomNavigationBar: _FloatingNav(
        index: _tab,
        items: _items,
        onTap: (i) => setState(() {
          _tab = i;
          _opened.add(i);
        }),
      ),
    );
  }
}

/// 浮在畫面底部的墨色膠囊導覽列
class _FloatingNav extends StatelessWidget {
  final int index;
  final List<(IconData, IconData, String)> items;
  final ValueChanged<int> onTap;
  const _FloatingNav({required this.index, required this.items, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final bar = cs.inverseSurface;
    final on = cs.onInverseSurface;
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 28),
        child: Container(
          height: 62,
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(
            color: bar,
            borderRadius: BorderRadius.circular(31),
            boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.18), blurRadius: 24, offset: const Offset(0, 8))],
          ),
          child: Row(children: [
            for (var i = 0; i < items.length; i++)
              Expanded(
                flex: i == index ? 5 : 3,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => onTap(i),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOutCubic,
                    decoration: BoxDecoration(
                      color: i == index ? on : Colors.transparent,
                      borderRadius: BorderRadius.circular(25),
                    ),
                    alignment: Alignment.center,
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(i == index ? items[i].$2 : items[i].$1, size: 22, color: i == index ? bar : on.withValues(alpha: 0.7)),
                      if (i == index) ...[
                        const SizedBox(width: 6),
                        Text(items[i].$3, style: TextStyle(color: bar, fontWeight: FontWeight.w700, fontSize: 14)),
                      ],
                    ]),
                  ),
                ),
              ),
          ]),
        ),
      ),
    );
  }
}
