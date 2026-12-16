import 'package:audio_session/audio_session.dart';
import 'package:flutter/material.dart';

import 'pages/bookshelf_page.dart';
import 'services/bookmarks.dart';
import 'services/chinese_convert.dart';
import 'services/custom_fonts.dart';
import 'services/web_reader.dart';
import 'pages/explore_page.dart';
import 'pages/listen_page.dart';
import 'pages/rss_page.dart';
import 'pages/settings_page.dart';
import 'pages/sources_page.dart';
import 'pages/stats_page.dart';
import 'pages/web_browser_page.dart';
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
  await CustomFonts.instance.loadAll();
  await WebBlocks.instance.load();
  await Bookmarks.instance.load();
  ChineseConvert.instance.ensure();
  try {
    await BookCache.localRoot();
    await AidokuManager.instance.init();
  } catch (_) {}
  // 朗讀用「播放」類別：鎖定螢幕、切到背景、靜音開關都不會中斷
  AudioSession.instance
      .then((s) async {
        await s.configure(const AudioSessionConfiguration.speech());
        DebugLog.add('session', '已設定為朗讀（playback / spokenAudio）');
        s.interruptionEventStream.listen((e) => DebugLog.add(
            'session', '中斷 ${e.begin ? '開始' : '結束'}：${e.type.name}'));
        s.becomingNoisyEventStream
            .listen((_) => DebugLog.add('session', '耳機拔出'));
        s.devicesChangedEventStream
            .listen((e) => DebugLog.add('session', '音訊裝置變更'));
      })
      .catchError((Object e) => DebugLog.add('session', '設定失敗：$e'))
      .ignore();
  AppLifecycleListener(
      onStateChange: (st) => DebugLog.add('app', '狀態：${st.name}'));
  AppJsHost.install();
  ReadingStats.instance.load().ignore();
  JsLogSource.lines = () => List.of(JsEngine.instance.logs);
  JsLogSource.clear = JsEngine.instance.logs.clear;
  Notifier.instance.inApp = (m) => messengerKey.currentState
    ?..hideCurrentSnackBar()
    ..showSnackBar(
        SnackBar(content: Text(m), duration: const Duration(seconds: 4)));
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
        AppTheme.useCustom = store.getB('useCustomPalette') &&
            store.get<Map?>('customPalette') != null;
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
    (Icons.insights_outlined, Icons.insights, '統計'),
    (Icons.person_outline, Icons.person, '我的'),
    (Icons.travel_explore_outlined, Icons.travel_explore, '瀏覽'),
  ];

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([AppStore.instance, ShelfSelect.instance]),
      builder: (context, _) {
        final visible = visibleTabs();
        if (!visible.contains(_tab)) _tab = 0;
        return Scaffold(
          extendBody: true,
          body: Stack(children: [
            Positioned.fill(
                child: IndexedStack(
              index: _tab,
              children: [
                const BookshelfPage(),
                _opened.contains(1) ? const ExplorePage() : const SizedBox(),
                _opened.contains(2) ? const RssPage() : const SizedBox(),
                _opened.contains(3) ? const SourcesPage() : const SizedBox(),
                _opened.contains(4) ? const StatsPage() : const SizedBox(),
                _opened.contains(5) ? const SettingsPage() : const SizedBox(),
                _opened.contains(6) ? const BrowserTab() : const SizedBox(),
              ],
            )),
            // 朗讀中：導覽列上方的迷你播放器
            Positioned(
              left: 16,
              bottom: MediaQuery.of(context).padding.bottom + 84,
              child: const MiniPlayer(),
            ),
          ]),
          bottomNavigationBar: _tab == 0 && ShelfSelect.instance.active
              ? const ShelfActionBar()
              : _FloatingNav(
            index: visible.indexOf(_tab),
            items: [for (final i in visible) _items[i]],
            onTap: (k) => setState(() {
              ShelfSelect.instance.end();
              _tab = visible[k];
              _opened.add(_tab);
            }),
          ),
        );
      },
    );
  }
}

/// 導覽列的順序（數字是分頁編號；「瀏覽」排在書架後面）
const tabOrder = [0, 6, 1, 2, 3, 4, 5];

/// 導覽列要顯示的分頁（書架與我的一定顯示；其他可以在設定裡關掉）
List<int> visibleTabs() {
  final hidden = (AppStore.instance.get<List?>('hiddenTabs') ?? const []).whereType<num>().map((e) => e.toInt()).toSet();
  return [for (final i in tabOrder) if (i == 0 || i == 5 || !hidden.contains(i)) i];
}

/// 浮在畫面底部的墨色膠囊導覽列
class _FloatingNav extends StatelessWidget {
  final int index;
  final List<(IconData, IconData, String)> items;
  final ValueChanged<int> onTap;
  const _FloatingNav(
      {required this.index, required this.items, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final sf = AppSurfaces.of(context);
    final bar = sf.navBg;
    final on = sf.navFg;
    // 文字顯示方式：selected＝只有選中的顯示、all＝全部顯示在圖示下方、none＝只有圖示
    final labels = AppStore.instance.getS('navLabels').isEmpty
        ? 'selected'
        : AppStore.instance.getS('navLabels');
    if (labels == 'all') return _labelled(context, bar, on);
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.only(bottom: 10),
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 28),
            child: Container(
              height: 62,
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: bar,
                borderRadius: BorderRadius.circular(31),
                boxShadow: [
                  BoxShadow(
                      color: Colors.black.withValues(alpha: 0.18),
                      blurRadius: 24,
                      offset: const Offset(0, 8))
                ],
              ),
              child: Row(children: [
                for (var i = 0; i < items.length; i++)
                  Expanded(
                    flex: i == index && labels == 'selected' ? 5 : 3,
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
                          Icon(i == index ? items[i].$2 : items[i].$1,
                              size: 22,
                              color:
                                  i == index ? bar : on.withValues(alpha: 0.7)),
                          if (i == index && labels == 'selected') ...[
                            const SizedBox(width: 6),
                            Text(items[i].$3,
                                style: TextStyle(
                                    color: bar,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 14)),
                          ],
                        ]),
                      ),
                    ),
                  ),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  /// 每個圖示下方都有文字的樣式
  Widget _labelled(BuildContext context, Color bar, Color on) {
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.only(bottom: 10),
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Container(
              height: 64,
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
              decoration: BoxDecoration(
                color: bar,
                borderRadius: BorderRadius.circular(32),
                boxShadow: [
                  BoxShadow(
                      color: Colors.black.withValues(alpha: 0.18),
                      blurRadius: 24,
                      offset: const Offset(0, 8))
                ],
              ),
              child: Row(children: [
                for (var i = 0; i < items.length; i++)
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => onTap(i),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 220),
                        decoration: BoxDecoration(
                          color: i == index
                              ? on.withValues(alpha: 0.14)
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(24),
                        ),
                        child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(i == index ? items[i].$2 : items[i].$1,
                                  size: 22,
                                  color: i == index
                                      ? on
                                      : on.withValues(alpha: 0.6)),
                              const SizedBox(height: 2),
                              Text(items[i].$3,
                                  style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: i == index
                                          ? FontWeight.w700
                                          : FontWeight.w500,
                                      color: i == index
                                          ? on
                                          : on.withValues(alpha: 0.6))),
                            ]),
                      ),
                    ),
                  ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
