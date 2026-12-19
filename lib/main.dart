import 'dart:ui' show PlatformDispatcher;
import 'package:audio_session/audio_session.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'pages/bookshelf_page.dart';
import 'pages/disclaimer_page.dart';
import 'services/app_locale.dart';
import 'services/bookmarks.dart';
import 'services/txt_toc_rules.dart';
import 'services/chinese_convert.dart';
import 'services/custom_fonts.dart';
import 'services/web_reader.dart';
import 'pages/explore_page.dart';
import 'pages/listen_page.dart';
import 'pages/rss_page.dart';
import 'pages/settings_page.dart';
import 'pages/sources_page.dart';
import 'pages/stats_page.dart';
import 'ui/nav_tabs.dart';
import 'pages/web_browser_page.dart';
import 'aidoku/aidoku_manager.dart';
import 'aidoku/runtime.dart' show AidokuRuntime;
import 'engine/native_client.dart';
import 'pages/aidoku_verify.dart' show installChallengeSolver;
import 'pages/browser_page.dart' show BrowserPage;
import 'package:flutter_inappwebview/flutter_inappwebview.dart' show InAppWebViewController;
import 'services/book_cache.dart';
import 'engine/js_engine.dart';
import 'services/debug_log.dart';
import 'services/deep_link.dart';
import 'services/notifier.dart';
import 'services/reading_stats.dart';
import 'store.dart';
import 'ui/app_host.dart';
import 'ui/theme.dart';
import 'version.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // 沒接住的錯誤寫進日誌（畫面變灰、功能失效時可以從「我的 → 日誌」查）
  final presentError = FlutterError.onError;
  FlutterError.onError = (d) {
    DebugLog.add('錯誤', '${d.exceptionAsString()}\n${d.stack.toString().split('\n').take(6).join('\n')}');
    presentError?.call(d);
  };
  PlatformDispatcher.instance.onError = (e, st) {
    DebugLog.add('錯誤', '$e\n${st.toString().split('\n').take(6).join('\n')}');
    return false;
  };
  await AppStore.instance.load();
  await CustomFonts.instance.loadAll();
  await WebBlocks.instance.load();
  await Bookmarks.instance.load();
  TxtTocRules.instance.load();
  ChineseConvert.instance.ensure();
  await AppLocale.instance.ensure();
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
  // Aidoku 書源：用系統網路層與裝置真正的瀏覽器 UA，遇到真人驗證自動處理（同原版 Aidoku）
  AidokuRuntime.nativeClient = createNativeClient();
  installChallengeSolver();
  if (BrowserPage.supported) {
    InAppWebViewController.getDefaultUserAgent().then((ua) {
      if (ua.isNotEmpty) AidokuRuntime.systemUA = ua;
    }).catchError((_) {});
  }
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

class MyApp extends StatefulWidget {
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  String _appKey = '';
  String _themeKey = '';
  ThemeData? _lightTheme;
  ThemeData? _darkTheme;

  String _computeThemeKey() {
    final s = AppStore.instance;
    final cp = s.get<Map?>('customPalette');
    final af = s.getS('appFont');
    final afLoaded = af.isNotEmpty && CustomFonts.instance.isLoaded(af);
    return '${s.getS('basePalette')}|${s.getB('useCustomPalette')}|$cp|${afLoaded ? af : ''}';
  }

  String _computeAppKey() {
    final s = AppStore.instance;
    return '${_computeThemeKey()}|${s.getS('themeMode')}|${s.getS('appLanguage')}|$isDisclaimerAccepted';
  }

  void _syncThemes() {
    final tk = _computeThemeKey();
    if (tk == _themeKey && _lightTheme != null && _darkTheme != null) return;
    _themeKey = tk;
    final store = AppStore.instance;
    AppTheme.plain = store.getS('basePalette') == 'plain';
    AppTheme.useCustom = store.getB('useCustomPalette') && store.get<Map?>('customPalette') != null;
    AppTheme.custom = paletteFromMap(store.get<Map?>('customPalette'));
    final af = store.getS('appFont');
    AppTheme.userFontFamily = (af.isNotEmpty && CustomFonts.instance.isLoaded(af)) ? af : null;
    _lightTheme = AppTheme.light();
    _darkTheme = AppTheme.dark();
  }

  void _onStoreChanged() {
    final next = _computeAppKey();
    if (next == _appKey) return;
    _appKey = next;
    _syncThemes();
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _appKey = _computeAppKey();
    _syncThemes();
    AppStore.instance.addListener(_onStoreChanged);
  }

  @override
  void dispose() {
    AppStore.instance.removeListener(_onStoreChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final store = AppStore.instance;
    _syncThemes();
    return MaterialApp(
      title: tr(appName),
      locale: AppLocale.locale,
      supportedLocales: AppLocale.supportedLocales,
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      navigatorKey: navigatorKey,
      scaffoldMessengerKey: messengerKey,
      debugShowCheckedModeBanner: false,
      theme: _lightTheme,
      darkTheme: _darkTheme,
      themeMode: switch (store.getS('themeMode')) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        _ => ThemeMode.system,
      },
      home: isDisclaimerAccepted
          ? const HomePage()
          : const DisclaimerPage(blocking: true),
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
            items: [for (final i in visible) navTabs[i]],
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
        ? 'all'
        : AppStore.instance.getS('navLabels');
    if (labels == 'all') return _labelled(context, bar, on);
    // 淺色導覽列（紙本）：選中的是淡主色底＋主色字；深色導覽列：反白
    final accent = Theme.of(context).colorScheme.primary;
    final lightBar = bar.computeLuminance() > 0.5;
    final selBg = lightBar ? Color.alphaBlend(accent.withValues(alpha: 0.12), bar) : on;
    final selFg = lightBar ? accent : bar;
    final idle = lightBar ? Theme.of(context).colorScheme.onSurfaceVariant : on.withValues(alpha: 0.7);
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.only(bottom: 10),
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Container(
              height: 64,
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: bar,
                borderRadius: BorderRadius.circular(32),
                boxShadow: [
                  BoxShadow(
                      color: Colors.black.withValues(alpha: lightBar ? 0.12 : 0.18),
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
                          color: i == index ? selBg : Colors.transparent,
                          borderRadius: BorderRadius.circular(24),
                        ),
                        alignment: Alignment.center,
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(i == index ? items[i].$2 : items[i].$1,
                              size: 22,
                              color: i == index ? selFg : idle),
                          if (i == index && labels == 'selected') ...[
                            const SizedBox(width: 6),
                            Text(tr(items[i].$3),
                                style: TextStyle(
                                    color: selFg,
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
                              Text(tr(items[i].$3),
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
