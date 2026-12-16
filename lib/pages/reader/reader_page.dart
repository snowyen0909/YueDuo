import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../../models/book.dart';
import '../../services/chapter_loader.dart';
import '../../services/debug_log.dart';
import '../../services/reading_stats.dart';
import '../../ui/volume_keys.dart';
import '../../store.dart';
import '../../tts/read_aloud.dart';
import '../listen_page.dart';
import '../../ui/theme.dart';
import '../palette_editor_page.dart' show showColorPicker, hexOf;
import '../../ui/widgets.dart';
import '../change_source_sheet.dart';
import '../reader_launcher.dart';
import 'curl_pager.dart';
import 'paginator.dart';

/// 文字閱讀器：滑動 / 覆蓋 / 無動畫 三種翻頁，或上下捲動；含目錄、外觀設定、朗讀。
class ReaderPage extends StatefulWidget {
  final Book book;
  final List<BookChapter> chapters;
  final int index;
  const ReaderPage(
      {super.key,
      required this.book,
      required this.chapters,
      required this.index});

  @override
  State<ReaderPage> createState() => _ReaderPageState();
}

class _ReaderPageState extends State<ReaderPage> {
  late Book _book = widget.book;
  late List<BookChapter> _chapters = widget.chapters;
  late int _ci = widget.index;
  String? _content;
  String? _error;
  bool _loading = true;

  // 分頁狀態
  List<TextPage> _pages = [];
  int _pi = 0;
  int _pos = 0; // 本章閱讀位置（字元）
  bool _toLast = false;
  String _layoutKey = '';
  PageController? _pc;
  GlobalKey<CurlPagerState> _curlKey = GlobalKey();
  final _scroll = ScrollController();

  bool _menu = false;

  // 朗讀（由全 App 共用的 ReadAloud 負責唸，這裡只顯示高亮、跟著翻頁）
  ReadAloud get _aloud => ReadAloud.instance;
  bool get _speaking => _aloud.isBook(_book);
  bool get _paused => _aloud.paused;

  /// 朗讀中的句子在正文的範圍
  (int, int)? get _hl => _speaking && _aloud.ci == _ci ? _aloud.highlight : null;
  static const _hlColor = Color(0x55FFC94D);
  late final _volKeys = VolumeKeyPager(_turn);
  bool _wasSpeaking = false;

  /// 朗讀中使用者自己翻走了：不再自動跟頁，顯示「回到朗讀處／從本頁讀」
  bool _detached = false;
  bool _autoTurning = false;
  (int, int)? _lastHl;

  // 背景朗讀停住的偵測：回到前景時，如果在背景期間朗讀沒有前進，提示使用者把紀錄傳給開發者
  DateTime? _backgroundAt;
  late final AppLifecycleListener _life = AppLifecycleListener(
    onHide: () {
      _backgroundAt = DateTime.now();
      if (_speaking && !_paused) DebugLog.add('閱讀', '切到背景，朗讀中（第 ${_aloud.index + 1} 句）');
    },
    onShow: () {
      final bg = _backgroundAt;
      _backgroundAt = null;
      if (bg == null || !_speaking || _paused || !mounted) return;
      final away = DateTime.now().difference(bg);
      final stalled = DateTime.now().difference(_aloud.progressAt);
      DebugLog.add('閱讀', '回到前景：離開 ${away.inSeconds} 秒，最後一句在 ${stalled.inSeconds} 秒前');
      if (away.inSeconds >= 25 && stalled.inSeconds >= 20) _reportStall();
    },
  );
  final _paraKeys = <int, GlobalKey>{};
  String? _paraKeysFor;

  AppStore get store => AppStore.instance;

  @override
  void initState() {
    super.initState();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    ReadingStats.instance.start(_book);
    _life; // 建立前後台監聽
    _aloud.readersOpen++;
    _aloud.addListener(_onAloud);
    _wasSpeaking = _speaking;
    if (!_speaking) _volKeys.start();
    if (_speaking) {
      _ci = _aloud.ci;
      _open(_ci, pos: _aloud.highlight?.$1 ?? 0);
    } else {
      _open(_ci, pos: _ci == _book.durChapterIndex ? _book.durChapterPos : 0);
    }
  }

  @override
  void dispose() {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    ReadingStats.instance.stop();
    _aloud.removeListener(_onAloud);
    _aloud.readersOpen--;
    // 離開閱讀頁後繼續朗讀：閱讀統計改由朗讀接手
    if (_aloud.active && _aloud.book != null) {
      ReadingStats.instance.start(_aloud.book!);
      ReadingStats.instance.setPlaying(!_aloud.paused);
    }
    _volKeys.stop();
    _life.dispose();
    _pc?.dispose();
    _scroll.dispose();
    super.dispose();
  }

  // ───────────────────────── 載入章節 ─────────────────────────

  Future<String> _fetch(int i, {bool refresh = false}) => ChapterLoader.load(_book, _chapters, i, refresh: refresh);

  Future<void> _open(int i,
      {int pos = 0, bool toLast = false, bool refresh = false}) async {
    if (i < 0 || i >= _chapters.length) return;
    // 往下一章：上一章算讀完
    if (i == _ci + 1 && (_content?.isNotEmpty ?? false)) ReadingStats.instance.chapter();
    setState(() {
      _ci = i;
      _loading = true;
      _error = null;
    });
    try {
      final text = await _fetch(i, refresh: refresh);
      if (!mounted || _ci != i) return;
      setState(() {
        _content = text;
        _pos = pos;
        _toLast = toLast;
        _layoutKey = '';
        _loading = false;
      });
      if (_scroll.hasClients) _scroll.jumpTo(0);
      _saveProgress();
      // 預先載入下一章
      if (i + 1 < _chapters.length) _fetch(i + 1).ignore();
    } catch (e) {
      if (mounted && _ci == i) {
        setState(() {
          _error = friendlyError(e);
          _loading = false;
        });
      }
    }
  }

  void _saveProgress() {
    _book.durChapterIndex = _ci;
    _book.durChapterTitle = _chapters[_ci].title;
    _book.durChapterPos = _pos;
    _book.totalChapters = _chapters.length;
    store.saveProgress(_book);
  }

  // ───────────────────────── 翻頁 ─────────────────────────

  String get _mode => store.getS('pageMode');

  /// 每個畫面顯示幾頁（iPad 橫放時兩頁並排）
  int _spread = 1;

  /// 第 p 頁在 PageView 裡的位置（0 是「上一章」過渡頁）
  int _itemOfPage(int p) => p ~/ _spread + 1;

  /// PageView 的項目數：前後各一個過渡頁
  int get _itemCount => (_pages.length / _spread).ceil() + 2;
  bool get _paged => _mode != 'scroll';

  void _onPageChanged(int i) {
    final last = _itemCount - 1;
    final page = (i - 1) * _spread;
    if (i >= 1 && i < last && page != _pi) ReadingStats.instance.page();
    if (_speaking && !_autoTurning && i >= 1 && i < last && page != _pi) _detached = true;
    if (i == 0) {
      if (_ci > 0) {
        _open(_ci - 1, toLast: true);
      } else {
        _jumpPage(1);
        toast(context, '已經是第一章');
      }
    } else if (i == last) {
      if (_ci + 1 < _chapters.length) {
        _open(_ci + 1);
      } else {
        _jumpPage(last - 1);
        toast(context, '已經是最後一章');
      }
    } else {
      _pi = page.clamp(0, _pages.length - 1);
      _pos = _pages[_pi].start;
      _saveProgress();
      setState(() {});
    }
  }

  /// 跳到 PageView / 仿真翻頁的第 i 頁（含前後的過渡頁）
  void _jumpPage(int i) {
    if (_mode == 'curl') {
      WidgetsBinding.instance
          .addPostFrameCallback((_) => _curlKey.currentState?.jumpTo(i));
    } else {
      _pc?.animateToPage(i,
          duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
    }
  }

  void _turn(int dir) {
    if (_mode == 'curl') {
      final st = _curlKey.currentState;
      dir > 0 ? st?.next() : st?.previous();
      return;
    }
    if (_paged) {
      final pc = _pc;
      if (pc == null || !pc.hasClients) return;
      final target = (pc.page ?? 1).round() + dir;
      if (_mode == 'none') {
        pc.jumpToPage(target);
      } else {
        pc.animateToPage(target,
            duration: const Duration(milliseconds: 280),
            curve: Curves.easeOutCubic);
      }
    } else if (_scroll.hasClients) {
      final h = MediaQuery.of(context).size.height - 100;
      final max = _scroll.position.maxScrollExtent;
      final to = _scroll.offset + dir * h;
      if (dir > 0 && _scroll.offset >= max - 2) {
        _open(_ci + 1);
      } else if (dir < 0 && _scroll.offset <= 0) {
        _open(_ci - 1);
      } else {
        _scroll.animateTo(to.clamp(0, max),
            duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
      }
    }
  }

  // ───────────────────────── 版面 ─────────────────────────

  /// App 現在是夜間模式
  bool get _appDark => Theme.of(context).brightness == Brightness.dark;

  /// 實際使用的閱讀主題：跟隨 App 時，App 是夜間就用夜墨（自己選了深色主題則保留），日間用選的主題
  int get _themeIndex {
    final sel = store.get<int>('readerTheme');
    final night = readerThemes.length - 1;
    if (!store.getB('readerFollowApp')) return sel;
    final selDark = readerThemeOf(sel, store.settings).$2.computeLuminance() < 0.2;
    if (_appDark) return selDark ? sel : night;
    return sel == night ? (store.get<int?>('lastDayTheme') ?? 0) : sel;
  }

  bool get _readerDark => readerThemeOf(_themeIndex, store.settings).$2.computeLuminance() < 0.2;

  /// 夜間按鈕：跟隨 App 時切換整個 App 的日夜，否則只切換閱讀主題
  void _toggleNight() {
    final night = _readerDark;
    if (store.getB('readerFollowApp')) {
      store.set('themeMode', night ? 'light' : 'dark');
      // 自己選的是深色主題時，切到日間要換回淺色
      if (night && store.get<int>('readerTheme') == readerThemes.length - 1) {
        store.set('readerTheme', store.get<int?>('lastDayTheme') ?? 0);
      }
      return;
    }
    if (night) {
      store.set('readerTheme', store.get<int?>('lastDayTheme') ?? 0);
    } else {
      store.set('lastDayTheme', store.get<int>('readerTheme'));
      store.set('readerTheme', readerThemes.length - 1);
    }
  }

  ReaderStyle get _style => ReaderStyle(
        fontSize: store.getD('fontSize'),
        lineHeight: store.getD('lineHeight'),
        paraSpacing: store.getD('paraSpacing'),
        color: readerThemeOf(_themeIndex, store.settings).$3,
        fontFamily: Theme.of(context).textTheme.bodyMedium?.fontFamily,
      );

  void _relayout(Size size, ReaderStyle style) {
    final key =
        '$_ci|$_spread|${size.width.round()}x${size.height.round()}|${style.fontSize}|${style.lineHeight}|'
        '${style.paraSpacing}|${style.fontFamily}|${_content.hashCode}';
    if (key == _layoutKey) return;
    _layoutKey = key;
    _pages = paginate(_chapters[_ci].title, _content ?? '', size, style);
    if (_toLast) {
      _pi = _pages.length - 1;
      _pos = _pages[_pi].start;
      _toLast = false;
    } else {
      _pi = _pages.indexWhere((p) => _pos < p.end);
      if (_pi < 0) _pi = _pages.length - 1;
    }
    _curlKey = GlobalKey();
    final old = _pc;
    _pc = PageController(initialPage: _itemOfPage(_pi));
    if (old != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
  }

  /// 自訂閱讀背景／文字顏色：選取它；已選取時再點一下可以改顏色
  Widget _customThemeChip(ColorScheme cs) {
    final selected = store.get<int>('readerTheme') == customReaderTheme;
    final t = readerThemeOf(customReaderTheme, store.settings);
    return GestureDetector(
      onTap: () {
        if (selected || !store.settings.containsKey('readerCustomBg')) {
          editReaderColors(context);
        } else {
          store.set('readerTheme', customReaderTheme);
        }
      },
      child: Container(
        width: 56,
        margin: const EdgeInsets.only(right: 10),
        decoration: BoxDecoration(
          color: t.$2,
          shape: BoxShape.circle,
          border: Border.all(color: selected ? cs.primary : cs.outlineVariant, width: selected ? 3 : 1),
        ),
        alignment: Alignment.center,
        child: store.settings.containsKey('readerCustomBg')
            ? Icon(Icons.edit, size: 18, color: t.$3)
            : Icon(Icons.add, color: cs.onSurfaceVariant),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final theme = readerThemeOf(_themeIndex, store.settings);
        final bg = theme.$2, fg = theme.$3;
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: bg.computeLuminance() > 0.5
              ? SystemUiOverlayStyle.dark
              : SystemUiOverlayStyle.light,
          child: Scaffold(
            backgroundColor: bg,
            body: Stack(children: [
              Positioned.fill(child: _buildBody(bg, fg)),
              _buildTopBar(),
              _buildBottomBar(),
              if (!_menu && _aloud.active)
                Positioned(
                  left: 14,
                  bottom: MediaQuery.of(context).padding.bottom + 34,
                  child: const MiniPlayer(fromReader: true),
                ),
              if (_speaking && _detached && !_menu) _buildDetachedButtons(),
            ]),
          ),
        );
      },
    );
  }

  Widget _buildBody(Color bg, Color fg) {
    final media = MediaQuery.of(context);
    final pad = store.getD('padding');
    if (_error != null) {
      return SafeArea(
        child: EmptyHint(
          icon: Icons.cloud_off_outlined,
          title: '這章載入失敗',
          message: _error,
          action: Wrap(spacing: 12, children: [
            FilledButton(
                onPressed: () => _open(_ci, refresh: true),
                child: const Text('重試')),
            OutlinedButton(onPressed: _changeSource, child: const Text('換源')),
          ]),
        ),
      );
    }
    if (_content == null) {
      return const Center(child: CircularProgressIndicator());
    }

    final top = media.padding.top + 34;
    final bottom = media.padding.bottom + 30;
    final style = _style;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapUp: (d) {
        final w = media.size.width;
        final x = d.globalPosition.dx;
        if (_menu) {
          setState(() => _menu = false);
        } else if (x < w * 0.3) {
          _turn(-1);
        } else if (x > w * 0.7) {
          _turn(1);
        } else {
          setState(() => _menu = true);
        }
      },
      child: _paged
          ? LayoutBuilder(builder: (context, c) {
              // iPad 等寬螢幕橫放：一個畫面兩頁並排
              final two = c.maxWidth >= 700 && c.maxWidth > c.maxHeight * 1.05;
              _spread = two ? 2 : 1;
              final gutter = two ? pad * 2 : 0.0;
              final colW = two ? (c.maxWidth - pad * 2 - gutter) / 2 : c.maxWidth - pad * 2;
              final size = Size(colW, c.maxHeight - top - bottom);
              _relayout(size, style);
              final count = _itemCount;
              Widget itemAt(int i) {
                if (i == 0 || i == count - 1) {
                  return Container(
                    color: bg,
                    alignment: Alignment.center,
                    child: Text(
                        i == 0
                            ? (_ci > 0 ? '上一章' : '已經是第一章')
                            : (_ci + 1 < _chapters.length ? '下一章' : '已經是最後一章'),
                        style: TextStyle(color: fg.withValues(alpha: 0.5))),
                  );
                }
                final p = (i - 1) * _spread;
                return _pageFrame(p, bg, fg, pad, top, bottom, style, gutter);
              }

              return Stack(children: [
                if (_mode == 'curl')
                  CurlPager(
                    key: _curlKey,
                    itemCount: count,
                    initialPage: _itemOfPage(_pi),
                    onPageChanged: _onPageChanged,
                    itemBuilder: (_, i) => itemAt(i),
                  )
                else
                  PageView.builder(
                    key: ValueKey(_layoutKey),
                    controller: _pc,
                    physics: _mode == 'none'
                        ? const NeverScrollableScrollPhysics()
                        : const PageScrollPhysics(),
                    itemCount: count,
                    onPageChanged: _onPageChanged,
                    itemBuilder: (_, i) => _mode == 'cover'
                        ? _coverEffect(i, itemAt(i), c.maxWidth)
                        : itemAt(i),
                  ),
                if (_loading)
                  const Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: LinearProgressIndicator(minHeight: 2)),
              ]);
            })
          : _scrollView(bg, fg, pad, top, bottom, style),
    );
  }

  /// 覆蓋翻頁：目前頁固定不動，下一頁從右邊蓋上來
  Widget _coverEffect(int i, Widget page, double width) {
    return AnimatedBuilder(
      animation: _pc!,
      child: page,
      builder: (_, child) {
        final p = _pc!.hasClients && _pc!.position.haveDimensions
            ? _pc!.page ?? i.toDouble()
            : _pc!.initialPage.toDouble();
        final delta = i - p;
        if (delta < 0 && delta > -1) {
          return Transform.translate(
              offset: Offset(-delta * width, 0), child: child);
        }
        if (delta > 0 && delta < 1) {
          return DecoratedBox(
            decoration: BoxDecoration(boxShadow: [
              BoxShadow(
                  color: Colors.black.withValues(alpha: 0.25 * (1 - delta)),
                  blurRadius: 16,
                  offset: const Offset(-4, 0)),
            ]),
            child: child,
          );
        }
        return child!;
      },
    );
  }

  /// 一個畫面：頁首章名、一頁（或並排兩頁）、頁尾時間與頁碼
  Widget _pageFrame(int index, Color bg, Color fg, double pad, double top, double bottom, ReaderStyle style, double gutter) {
    final dim = TextStyle(fontSize: 11.5, color: fg.withValues(alpha: 0.45));
    final lastShown = (index + _spread - 1).clamp(0, _pages.length - 1);
    final pct = _chapters.isEmpty ? 0 : ((_ci + (lastShown + 1) / _pages.length) / _chapters.length * 100);
    Widget page(int i) => i < _pages.length
        ? ClipRect(child: PageView2(page: _pages[i], style: style, highlight: _speaking ? _hl : null, highlightColor: _hlColor))
        : const SizedBox();
    final pageNo = _spread == 1 || lastShown == index ? '${index + 1}' : '${index + 1}-${lastShown + 1}';
    return Container(
      color: bg,
      padding: EdgeInsets.symmetric(horizontal: pad),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SizedBox(
          height: top,
          child: Align(
            alignment: Alignment.bottomLeft,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text(_chapters[_ci].title, style: dim, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ),
        ),
        Expanded(
          child: _spread == 1
              ? page(index)
              : Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Expanded(child: page(index)),
                  SizedBox(
                    width: gutter,
                    child: Center(child: Container(width: 1, margin: const EdgeInsets.symmetric(vertical: 12), color: fg.withValues(alpha: 0.12))),
                  ),
                  Expanded(child: page(index + 1)),
                ]),
        ),
        SizedBox(
          height: bottom,
          child: Align(
            alignment: Alignment.topCenter,
            child: Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(children: [
                Text(TimeOfDay.now().format(context), style: dim),
                const Spacer(),
                Text('$pageNo/${_pages.length}    ${pct.toStringAsFixed(1)}%', style: dim),
              ]),
            ),
          ),
        ),
      ]),
    );
  }

  Widget _scrollView(Color bg, Color fg, double pad, double top, double bottom,
      ReaderStyle style) {
    if (_paraKeysFor != _content) {
      _paraKeys.clear();
      _paraKeysFor = _content;
    }
    final paras = <(int, String)>[];
    var off = 0;
    for (final p in (_content ?? '').split('\n')) {
      if (p.trim().isNotEmpty) paras.add((off, p));
      off += p.length + 1;
    }
    return NotificationListener<ScrollNotification>(
      onNotification: (n) {
        if (n is ScrollEndNotification && n.metrics.maxScrollExtent > 0) {
          _pos = ((_content?.length ?? 0) *
                  n.metrics.pixels /
                  n.metrics.maxScrollExtent)
              .round();
          _saveProgress();
        }
        if (n is OverscrollNotification &&
            n.overscroll > 12 &&
            !_loading &&
            _ci + 1 < _chapters.length) {
          _open(_ci + 1);
        }
        return false;
      },
      child: ListView(
        controller: _scroll,
        padding: EdgeInsets.fromLTRB(pad, top, pad, bottom + 40),
        children: [
          Text(_chapters[_ci].title, style: style.title),
          SizedBox(height: style.gap * 2),
          for (final (o, p) in paras) ...[
            Text.rich(highlightSpan(p, o, _speaking ? _hl : null, _hlColor),
                key: _paraKeys.putIfAbsent(o, GlobalKey.new), style: style.body, strutStyle: style.bodyStrut),
            SizedBox(height: style.gap),
          ],
          const SizedBox(height: 24),
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            TextButton(
                onPressed: _ci > 0 ? () => _open(_ci - 1) : null,
                child: const Text('上一章')),
            TextButton(
                onPressed:
                    _ci + 1 < _chapters.length ? () => _open(_ci + 1) : null,
                child: const Text('下一章')),
          ]),
        ],
      ),
    );
  }

  // ───────────────────────── 選單 ─────────────────────────

  Widget _buildTopBar() {
    final cs = Theme.of(context).colorScheme;
    return AnimatedPositioned(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      top: _menu ? MediaQuery.of(context).padding.top + 8 : -140,
      left: 12,
      right: 12,
      child: Material(
        color: cs.surfaceContainerLow,
        elevation: 6,
        shadowColor: Colors.black26,
        borderRadius: BorderRadius.circular(22),
        child: SafeArea(
          top: false,
          bottom: false,
          child: SizedBox(
            height: 60,
            child: Row(children: [
              const BackButton(),
              Expanded(
                child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_book.name,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis),
                      Text('${_chapters[_ci].title} · ${_book.originName}',
                          style: TextStyle(
                              fontSize: 12, color: cs.onSurfaceVariant),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis),
                    ]),
              ),
              IconButton(
                  tooltip: '換源',
                  icon: const Icon(Icons.swap_horiz),
                  onPressed: _changeSource),
              IconButton(
                  tooltip: '重新載入本章',
                  icon: const Icon(Icons.refresh),
                  onPressed: () => _open(_ci, pos: _pos, refresh: true)),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _buildBottomBar() {
    final cs = Theme.of(context).colorScheme;
    final night = _readerDark;
    return AnimatedPositioned(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      bottom: _menu ? MediaQuery.of(context).padding.bottom + 12 : -300,
      left: 12,
      right: 12,
      child: Material(
        color: cs.surfaceContainerLow,
        elevation: 8,
        shadowColor: Colors.black26,
        borderRadius: BorderRadius.circular(26),
        child: SafeArea(
          top: false,
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Row(children: [
                TextButton(
                    onPressed: _ci > 0 ? () => _open(_ci - 1) : null,
                    child: const Text('上一章')),
                Expanded(
                  child: Slider(
                    value: _ci.toDouble(),
                    max: (_chapters.length - 1).clamp(0, 1 << 30).toDouble(),
                    divisions:
                        _chapters.length > 1 ? _chapters.length - 1 : null,
                    label: _chapters[_ci].title,
                    onChanged: (v) => setState(() => _ci = v.round()),
                    onChangeEnd: (v) => _open(v.round()),
                  ),
                ),
                TextButton(
                    onPressed: _ci + 1 < _chapters.length
                        ? () => _open(_ci + 1)
                        : null,
                    child: const Text('下一章')),
              ]),
              Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
                _MenuButton(
                    icon: Icons.format_list_bulleted,
                    label: '目錄',
                    onTap: _showToc),
                _MenuButton(
                    icon: _speaking
                        ? Icons.graphic_eq
                        : Icons.headphones_outlined,
                    label: _speaking ? '朗讀頁' : '朗讀',
                    onTap: _toggleTts),
                _MenuButton(
                    icon: Icons.text_fields, label: '外觀', onTap: _showStyle),
                _MenuButton(
                  icon: night
                      ? Icons.light_mode_outlined
                      : Icons.dark_mode_outlined,
                  label: night ? '日間' : '夜間',
                  onTap: _toggleNight,
                ),
              ]),
            ]),
          ),
        ),
      ),
    );
  }

  Future<void> _changeSource() async {
    setState(() => _menu = false);
    final picked = await showChangeSource(context, _book);
    if (picked == null || !mounted) return;
    setState(() => _loading = true);
    try {
      final (neu, toc) = await switchSource(_book, picked);
      _book = neu;
      _chapters = toc;
      await _open(neu.durChapterIndex);
      if (mounted) toast(context, '已換到「${neu.originName}」');
    } catch (e) {
      if (mounted) {
        setState(() => _loading = false);
        toast(context, '換源失敗：${friendlyError(e)}');
      }
    }
  }

  void _showToc() {
    final ctrl = ScrollController(
        initialScrollOffset: (_ci * 48.0 - 200).clamp(0, double.infinity));
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (c) => SizedBox(
        height: MediaQuery.of(context).size.height * 0.75,
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Row(children: [
              Text('目錄', style: Theme.of(context).textTheme.titleLarge),
              const Spacer(),
              Text('${_chapters.length} 章'),
            ]),
          ),
          Expanded(
            child: ListView.builder(
              controller: ctrl,
              itemExtent: 48,
              itemCount: _chapters.length,
              itemBuilder: (_, i) => ListTile(
                dense: true,
                selected: i == _ci,
                title: Text(_chapters[i].title,
                    maxLines: 1, overflow: TextOverflow.ellipsis),
                onTap: () {
                  Navigator.pop(c);
                  setState(() => _menu = false);
                  _open(i);
                },
              ),
            ),
          ),
        ]),
      ),
    );
  }

  void _showStyle() {
    setState(() => _menu = false);
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (c) => ListenableBuilder(
        listenable: store,
        builder: (_, __) {
          final cs = Theme.of(context).colorScheme;
          Widget slider(String label, String key, double min, double max,
                  int div, String Function(double) fmt) =>
              Row(children: [
                SizedBox(width: 56, child: Text(label)),
                Expanded(
                  child: Slider(
                    value: store.getD(key).clamp(min, max),
                    min: min,
                    max: max,
                    divisions: div,
                    label: fmt(store.getD(key)),
                    onChanged: (v) => store.set(key, v),
                  ),
                ),
                SizedBox(
                    width: 40,
                    child:
                        Text(fmt(store.getD(key)), textAlign: TextAlign.end)),
              ]);
          return SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                slider(
                    '字級', 'fontSize', 12, 36, 24, (v) => v.round().toString()),
                slider('行距', 'lineHeight', 1.2, 2.8, 16,
                    (v) => v.toStringAsFixed(1)),
                slider(
                    '段距', 'paraSpacing', 0, 2, 20, (v) => v.toStringAsFixed(1)),
                slider('邊距', 'padding', 8, 48, 20, (v) => v.round().toString()),
                const SizedBox(height: 8),
                SizedBox(
                  height: 56,
                  child: ListView(scrollDirection: Axis.horizontal, children: [
                    for (var i = 0; i < readerThemes.length; i++)
                      GestureDetector(
                        onTap: () => store.set('readerTheme', i),
                        child: Container(
                          width: 56,
                          margin: const EdgeInsets.only(right: 10),
                          decoration: BoxDecoration(
                            color: readerThemes[i].$2,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: store.get<int>('readerTheme') == i
                                  ? cs.primary
                                  : cs.outlineVariant,
                              width: store.get<int>('readerTheme') == i ? 3 : 1,
                            ),
                          ),
                          alignment: Alignment.center,
                          child: Text('文',
                              style: TextStyle(
                                  color: readerThemes[i].$3,
                                  fontWeight: FontWeight.w700)),
                        ),
                      ),
                    _customThemeChip(cs),
                  ]),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<String>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: 'slide', label: Text('滑動')),
                      ButtonSegment(value: 'cover', label: Text('覆蓋')),
                      ButtonSegment(value: 'curl', label: Text('仿真')),
                      ButtonSegment(value: 'scroll', label: Text('捲動')),
                      ButtonSegment(value: 'none', label: Text('無')),
                    ],
                    selected: {_mode},
                    onSelectionChanged: (v) {
                      store.set('pageMode', v.first);
                      _layoutKey = '';
                    },
                  ),
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  secondary: const Icon(Icons.brightness_6_outlined),
                  title: const Text('跟隨 App 的日夜模式'),
                  subtitle: Text(store.getB('readerFollowApp') && _appDark
                      ? 'App 現在是夜間，閱讀用夜間配色；上面選的配色在日間使用'
                      : 'App 切到夜間時，閱讀也自動換成夜間配色'),
                  value: store.getB('readerFollowApp'),
                  onChanged: (v) => store.set('readerFollowApp', v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  secondary: const Icon(Icons.volume_up_outlined),
                  title: const Text('音量鍵翻頁'),
                  subtitle: const Text('音量－下一頁，音量＋上一頁（朗讀時不作用）'),
                  value: store.getB('volumeKeyTurn'),
                  onChanged: (v) async {
                    await store.set('volumeKeyTurn', v);
                    if (v && !_speaking) {
                      await _volKeys.start();
                    } else {
                      await _volKeys.stop();
                    }
                  },
                ),
              ]),
            ),
          );
        },
      ),
    );
  }

  // ───────────────────────── 朗讀 ─────────────────────────

  Future<void> _toggleTts() async {
    setState(() => _menu = false);
    if (_speaking) {
      openListenPage(context, fromReader: true);
    } else {
      await _startTts();
    }
  }

  Future<void> _startTts() async {
    if (_content == null) return;
    // 朗讀時音量鍵要拿來調音量；監聽音量會改動音訊工作階段，先停掉
    await _volKeys.stop(restore: false);
    final from = _paged && _pages.isNotEmpty ? _pages[_pi.clamp(0, _pages.length - 1)].start : _pos;
    _detached = false;
    await _aloud.start(_book, _chapters, _ci, _content!, from);
    if (mounted) setState(() {});
  }

  /// 朗讀狀態改變：跟著換章、翻頁、重畫高亮
  void _onAloud() {
    if (!mounted) return;
    if (!_speaking) {
      if (_wasSpeaking) {
        _wasSpeaking = false;
        _detached = false;
        _volKeys.start();
      }
      setState(() {});
      return;
    }
    _wasSpeaking = true;
    // 朗讀換到別章（自動下一章、從朗讀頁選章）
    if (_aloud.ci != _ci && !_aloud.loading && _aloud.content.isNotEmpty) {
      _showChapter(_aloud.ci, _aloud.content);
      return;
    }
    final hl = _hl;
    if (hl != null && hl != _lastHl) {
      _lastHl = hl;
      if (!_detached) _follow(hl.$1);
    }
    setState(() {});
  }

  /// 顯示朗讀已經載好的章節（不用再抓）
  void _showChapter(int i, String text) {
    setState(() {
      _ci = i;
      _content = text;
      _pos = 0;
      _toLast = false;
      _layoutKey = '';
      _loading = false;
      _error = null;
      _detached = false;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _saveProgress();
  }

  /// 翻到第 off 個字所在的頁（或捲過去）
  void _follow(int off) {
    if (!_paged) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _followScroll(off));
      return;
    }
    if (_pages.isEmpty) return;
    // 目前畫面上看得到的頁（並排時兩頁）
    final first = (_pi ~/ _spread) * _spread;
    final lastVisible = (first + _spread - 1).clamp(0, _pages.length - 1);
    if (off >= _pages[first.clamp(0, _pages.length - 1)].start && off < _pages[lastVisible].end) return;
    final target = _pages.indexWhere((p) => off < p.end);
    if (target < 0) return;
    _autoTurning = true;
    if (_mode == 'curl') {
      // 仿真翻頁的 jumpTo 不會回報換頁，要自己更新目前頁碼
      _curlKey.currentState?.jumpTo(_itemOfPage(target));
      _onPageChanged(_itemOfPage(target));
    } else {
      _pc?.jumpToPage(_itemOfPage(target));
    }
    _autoTurning = false;
  }

  /// 「回到朗讀處」
  void _backToReading() {
    setState(() => _detached = false);
    final hl = _hl;
    if (hl != null) {
      _follow(hl.$1);
    } else if (_aloud.ci != _ci) {
      _showChapter(_aloud.ci, _aloud.content);
    }
  }

  /// 「從本頁讀」
  Future<void> _readFromHere() async {
    setState(() => _detached = false);
    final from = _paged && _pages.isNotEmpty ? _pages[_pi.clamp(0, _pages.length - 1)].start : _pos;
    if (_aloud.ci == _ci) {
      await _aloud.restartAt(from);
    } else {
      await _aloud.start(_book, _chapters, _ci, _content ?? '', from);
    }
  }

  /// 捲動模式：朗讀到畫面外時自動捲過去
  void _followScroll(int off) {
    if (!_scroll.hasClients) return;
    int? paraOff;
    for (final k in _paraKeys.keys) {
      if (k <= off && (paraOff == null || k > paraOff)) paraOff = k;
    }
    final rp = paraOff == null ? null : _paraKeys[paraOff]?.currentContext?.findRenderObject();
    if (rp is! RenderParagraph || !rp.attached) return;
    final viewport = RenderAbstractViewport.maybeOf(rp);
    if (viewport == null) return;
    final caret = rp.getOffsetForCaret(TextPosition(offset: (off - paraOff!).clamp(0, rp.text.toPlainText().length)), Rect.zero).dy;
    final paraTop = viewport.getOffsetToReveal(rp, 0).offset; // 段落頂端貼齊畫面頂端時的捲動位置
    final y = paraTop + caret; // 句子在整個清單中的位置
    final pos = _scroll.position;
    final h = pos.viewportDimension;
    if (y >= pos.pixels + h * 0.08 && y <= pos.pixels + h * 0.75) return;
    final target = (y - h * 0.15).clamp(pos.minScrollExtent, pos.maxScrollExtent);
    _scroll.animateTo(target, duration: const Duration(milliseconds: 300), curve: Curves.easeOut);
  }

  @visibleForTesting
  int get debugPageIndex => _pi;
  @visibleForTesting
  double get debugScrollOffset => _scroll.hasClients ? _scroll.offset : 0;
  @visibleForTesting
  bool get debugSpeaking => _speaking;

  /// 測試用：翻頁
  @visibleForTesting
  void debugTurn(int dir) => _turn(dir);

  /// 測試用：模擬目前這句唸完
  @visibleForTesting
  void debugTtsNext() => _aloud.debugNext();

  Future<void> _reportStall() async {
    final log = await DebugLog.instance.fullText();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('朗讀在背景停住了'),
        content: const Text('剛才切到背景後朗讀沒有繼續。按「複製紀錄」後貼給開發者，就能找出原因。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('關閉')),
          FilledButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: log));
              if (d.mounted) Navigator.pop(d);
              if (mounted) toast(context, '已複製朗讀紀錄');
            },
            child: const Text('複製紀錄'),
          ),
        ],
      ),
    );
  }

  /// 朗讀中、使用者翻走時：「回到朗讀處」「從本頁讀」
  Widget _buildDetachedButtons() {
    final cs = Theme.of(context).colorScheme;
    Widget chip(String label, VoidCallback onTap) => Material(
          color: cs.inverseSurface.withValues(alpha: 0.88),
          borderRadius: BorderRadius.circular(18),
          child: InkWell(
            borderRadius: BorderRadius.circular(18),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: Text(label, style: TextStyle(color: cs.onInverseSurface, fontSize: 13)),
            ),
          ),
        );
    return Positioned(
      right: 14,
      bottom: MediaQuery.of(context).padding.bottom + 40,
      child: Row(children: [
        chip('回到朗讀處', _backToReading),
        const SizedBox(width: 8),
        chip('從本頁讀', _readFromHere),
      ]),
    );
  }
}

class _MenuButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  const _MenuButton(
      {required this.icon, required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon),
          const SizedBox(height: 4),
          Text(label, style: const TextStyle(fontSize: 12)),
        ]),
      ),
    );
  }
}


/// 編輯閱讀器的自訂背景與文字顏色（有即時預覽）
Future<void> editReaderColors(BuildContext context) async {
  final store = AppStore.instance;
  if (!store.settings.containsKey('readerCustomBg')) {
    final cur = readerThemeOf(store.get<int>('readerTheme'), store.settings);
    await store.set('readerCustomBg', cur.$2.toARGB32());
    await store.set('readerCustomFg', cur.$3.toARGB32());
  }
  await store.set('readerTheme', customReaderTheme);
  if (!context.mounted) return;
  await showModalBottomSheet(
    context: context,
    showDragHandle: true,
    builder: (c) => ListenableBuilder(
      listenable: store,
      builder: (c, _) {
        final t = readerThemeOf(customReaderTheme, store.settings);
        Widget row(String label, String key, Color color) => ListTile(
              leading: Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle, border: Border.all(color: Colors.black26)),
              ),
              title: Text(label),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [Text(hexOf(color)), const Icon(Icons.chevron_right)]),
              onTap: () async {
                final picked = await showColorPicker(c, color, title: label);
                if (picked != null) await store.set(key, picked.toARGB32());
              },
            );
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(color: t.$2, borderRadius: BorderRadius.circular(16)),
                child: Text('　　天色漸暗，街燈一盞一盞亮起來。他翻開書，紙頁發出細微的聲響。',
                    style: TextStyle(color: t.$3, fontSize: 17, height: 1.8)),
              ),
              const SizedBox(height: 8),
              row('背景顏色', 'readerCustomBg', t.$2),
              row('文字顏色', 'readerCustomFg', t.$3),
            ]),
          ),
        );
      },
    ),
  );
}
