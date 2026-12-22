import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import 'package:screen_brightness/screen_brightness.dart';

import '../../aidoku/aidoku_manager.dart';
import '../../aidoku/image_provider.dart' show AidokuNetImage;
import '../../aidoku/runtime.dart' show AidokuChallenge;
import '../../models/book.dart';
import '../aidoku_verify.dart';
import '../download_sheet.dart';
import '../../services/chapter_loader.dart';
import '../../services/chapter_patches.dart';
import '../../services/book_cache.dart';
import '../../services/local_book.dart';
import '../../services/bookmarks.dart';
import '../../services/chinese_convert.dart';
import '../../services/custom_fonts.dart';
import '../../services/debug_log.dart';
import '../../services/para_comments.dart';
import '../../services/reading_stats.dart';
import '../../services/replace_rules.dart';
import '../browser_page.dart' show showCommentSheet;
import '../replace_rules_page.dart';
import '../../ui/volume_keys.dart';
import '../../store.dart';
import '../../tts/read_aloud.dart';
import '../listen_page.dart';
import '../reader_listen_sheet.dart';
import '../../ui/theme.dart';
import '../palette_editor_page.dart' show showColorPicker, hexOf;
import '../../ui/widgets.dart';
import '../change_source_sheet.dart';
import '../chapter_patch_sheet.dart';
import '../reader_launcher.dart';
import '../txt_toc_rules_page.dart';
import 'curl_pager.dart';
import 'paginator.dart';
import 'tap_zone_page.dart';

/// 文字閱讀器：滑動 / 覆蓋 / 無動畫 三種翻頁，或上下捲動；含目錄、外觀設定、朗讀。
class ReaderPage extends StatefulWidget {
  final Book book;
  final List<BookChapter> chapters;
  final int index;

  /// 開書前已從本機讀好的第 [index] 章正文（有的話第一幀就排版，不用等非同步載入）
  final String? initialContent;
  const ReaderPage(
      {super.key,
      required this.book,
      required this.chapters,
      required this.index,
      this.initialContent});

  @override
  State<ReaderPage> createState() => _ReaderPageState();
}

class _ReaderPageState extends State<ReaderPage> {
  late Book _book = widget.book;
  late List<BookChapter> _chapters = widget.chapters;
  late int _ci = widget.index;
  String? _content;
  String? _error;
  Object? _errorObj;
  bool _loading = true;
  bool _viewOriginal = false;

  // 分頁狀態
  List<TextPage> _pages = [];

  /// 前後章的正文與排版：翻到章節交界時直接顯示那章真正的頁面，不出現過渡頁
  final _adjText = <int, String>{};
  final _adjPages = <int, List<TextPage>>{};
  String _adjLayout = '';
  Size? _pageSize;
  ReaderStyle? _pageStyle;
  int _pi = 0;
  int _pos = 0; // 本章閱讀位置（字元）
  bool _toLast = false;
  String _layoutKey = '';
  PageController? _pc;
  GlobalKey<CurlPagerState> _curlKey = GlobalKey();
  final _scroll = ScrollController();
  int? _pendingScrollToPos;
  bool _syncScrollScheduled = false;

  bool _menu = false;

  /// 選單裡展開「設定」面板
  bool _panel = false;

  /// 自動閱讀（翻頁模式定時翻頁；捲動模式慢慢往下捲）
  Timer? _autoTimer;
  bool get _auto => _autoTimer != null;

  /// 亮度（null＝跟隨系統）
  double? _sysBrightness;

  /// 長按選取的文字
  String _selText = '';
  bool _hasSel = false;
  SelectableRegionState? _selRegion;
  Offset? _downAt;

  /// 往下拉加書籤：目前往下拉了多少（像素）；null = 不是在拉
  double? _pull;
  static const _pullTrigger = 90.0;
  DateTime? _downTime;

  /// 手指按在段評氣泡／評論卡片上時，外層 Listener 不觸發翻頁與選單
  bool _touchingComment = false;

  // 朗讀（由全 App 共用的 ReadAloud 負責唸，這裡只顯示高亮、跟著翻頁）
  ReadAloud get _aloud => ReadAloud.instance;
  bool get _speaking => _aloud.isBook(_book);
  bool get _paused => _aloud.paused;

  /// 朗讀中的句子在正文的範圍
  (int, int)? get _hl => _speaking && _aloud.ci == _ci ? _aloud.highlight : null;
  bool get _hlTextOnly => store.getS('ttsHighlightStyle') == 'text';
  Color? _resolvedHlColor(ColorScheme cs) {
    final style = store.getS('ttsHighlightStyle');
    if (style == 'off') return null;
    final raw = store.get<int?>('ttsHighlightColor') ?? 0;
    final base = raw == 0 ? cs.primary : Color(raw);
    return style == 'text' ? base : base.withValues(alpha: 0.28);
  }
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
    _initBrightness();
    Bookmarks.instance.load();
    ChapterPatchStore.instance.loadBook(_book).then((_) {
      if (mounted) setState(() {});
    });
    if (!_speaking) _volKeys.start();
    if (_speaking) {
      _ci = _aloud.ci;
      _open(_ci, pos: _aloud.highlight?.$1 ?? 0);
    } else {
      final pos = _ci == _book.durChapterIndex ? _book.durChapterPos : 0;
      final pre = widget.initialContent;
      if (pre != null && _ci == widget.index) {
        // 正文已在開書前讀好：直接進入排版，省掉一次「轉圈 → 內容」的重繪
        _content = pre;
        _pos = pos;
        _loading = false;
        if (!_paged && _pos > 0) _scheduleScrollToPos(_pos);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          _saveProgressSoon();
          _loadAdjacent(_ci);
        });
      } else {
        _open(_ci, pos: pos);
      }
    }
  }

  bool _firstSaveDone = false;

  /// 第一次存進度（會把書移到書架最前面、通知書架重排）等進場動畫跑完再做，
  /// 避免動畫途中書架重新排版造成掉幀。之後的存檔照常立即進行。
  void _saveProgressSoon() {
    if (_firstSaveDone) {
      _saveProgress();
      return;
    }
    _firstSaveDone = true;
    final anim = mounted ? ModalRoute.of(context)?.animation : null;
    if (anim == null || anim.status == AnimationStatus.completed) {
      _saveProgress();
      return;
    }
    late AnimationStatusListener l;
    l = (s) {
      if (s == AnimationStatus.completed || s == AnimationStatus.dismissed) {
        anim.removeStatusListener(l);
        _saveProgress();
      }
    };
    anim.addStatusListener(l);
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
    _autoTimer?.cancel();
    if (store.get<double?>('readerBrightness') != null) {
      try {
        ScreenBrightness.instance.resetApplicationScreenBrightness().ignore();
      } catch (_) {}
    }
    _life.dispose();
    _pc?.dispose();
    _scroll.dispose();
    super.dispose();
  }

  // ───────────────────────── 載入章節 ─────────────────────────

  Future<String> _fetch(int i, {bool refresh = false, bool useOriginal = false}) =>
      ChapterLoader.load(_book, _chapters, i, refresh: refresh, useOriginal: useOriginal);

  Future<void> _open(int i,
      {int pos = 0, bool toLast = false, bool refresh = false, bool? useOriginal}) async {
    if (i < 0 || i >= _chapters.length) return;
    // 往下一章：上一章算讀完
    if (i == _ci + 1 && (_content?.isNotEmpty ?? false)) ReadingStats.instance.chapter();
    final nextOrig = useOriginal ?? (i == _ci ? _viewOriginal : false);
    final adjacent = (i - _ci).abs() == 1;
    // 重新載入同一章（重整、淨化、切原版）：前後章也可能變了，重讀
    if (i == _ci) {
      _adjText.clear();
      _adjPages.clear();
    }
    // 目前這章變成新章節的前／後一章，留著給交界頁用
    if (adjacent && !_viewOriginal && !_loading && _error == null && _content != null) {
      _adjText[_ci] = _content!;
    }
    final ready = adjacent && !refresh && !nextOrig ? _adjText[i] : null;
    if (ready != null) {
      // 相鄰章節已讀好：直接換，不轉圈、不重排兩次
      setState(() {
        _ci = i;
        _viewOriginal = false;
        _error = null;
        _content = ready;
        _pos = toLast && !_paged ? (ready.length - 1).clamp(0, ready.length) : pos;
        _toLast = toLast;
        _layoutKey = '';
        _loading = false;
      });
      if (!_paged) {
        if (_pos > 0) {
          _scheduleScrollToPos(_pos);
        } else if (_scroll.hasClients) {
          _scroll.jumpTo(0);
        }
      }
      _saveProgressSoon();
      _loadAdjacent(i);
      return;
    }
    setState(() {
      _ci = i;
      _viewOriginal = nextOrig;
      _loading = true;
      _error = null;
    });
    try {
      final text = await _fetch(i, refresh: refresh, useOriginal: nextOrig);
      if (!mounted || _ci != i) return;
      setState(() {
        _content = text;
        _pos = toLast && !_paged ? (text.length - 1).clamp(0, text.length) : pos;
        _toLast = toLast;
        _layoutKey = '';
        _loading = false;
      });
      if (!_paged) {
        if (_pos > 0) {
          _scheduleScrollToPos(_pos);
        } else if (_scroll.hasClients) {
          _scroll.jumpTo(0);
        }
      } else if (_scroll.hasClients) {
        _scroll.jumpTo(0);
      }
      _saveProgressSoon();
      // 前後章＋預先載入後面幾章（設定：預先載入章數，預設 1）
      _loadAdjacent(i);
    } catch (e) {
      if (mounted && _ci == i) {
        setState(() {
          _error = friendlyError(e);
          _errorObj = e;
          _loading = false;
        });
      }
    }
  }

  /// 讀好前一章（只讀本機）與下一章，交界頁才能直接顯示；接著照設定預先載入
  Future<void> _loadAdjacent(int i) async {
    // 開書動畫還在跑：等動畫結束再讀前後章、排版，不跟動畫搶畫面
    final anim = ModalRoute.of(context)?.animation;
    if (anim != null && anim.status != AnimationStatus.completed) {
      await Future<void>.delayed(const Duration(milliseconds: 700));
      if (!mounted || _ci != i) return;
    }
    _adjText.removeWhere((k, _) => (k - i).abs() > 1);
    _adjPages.removeWhere((k, _) => (k - i).abs() > 1);
    Future<void> put(int k, Future<String?> f) async {
      try {
        final t = await f;
        if (t == null || !mounted || _ci != i) return;
        if (_adjText[k] != t) _adjPages.remove(k);
        _adjText[k] = t;
        // 先排好版，翻到交界時就不用在手勢中途排
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _ci == i) _adjPagesOf(k);
        });
        setState(() {});
      } catch (_) {}
    }

    if (i > 0 && !_adjText.containsKey(i - 1)) {
      await put(i - 1, ChapterLoader.loadLocal(_book, _chapters, i - 1));
    }
    if (i + 1 < _chapters.length && !_adjText.containsKey(i + 1)) {
      await put(i + 1, _fetch(i + 1));
    }
    if (mounted && _ci == i) _preload(i);
  }

  /// 前後章的排版（沒讀好回傳 null）
  List<TextPage>? _adjPagesOf(int k) {
    final text = _adjText[k], size = _pageSize, style = _pageStyle;
    if (text == null || size == null || style == null || text.isEmpty) return null;
    final p = _adjPages[k] ??= paginateCached(_title(k), text, size, style);
    return p.isEmpty ? null : p;
  }

  /// 「預先載入」：讀到一章時，先在背景把後面幾章抓好
  Widget _preloadRow(ColorScheme cs) {
    final n = store.getD('preloadChapters').toInt();
    const steps = [0, 1, 2, 3, 5, 10, 20];
    final idx = steps.indexWhere((x) => x >= n).clamp(0, steps.length - 1);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(children: [
        const Icon(Icons.downloading_outlined),
        const SizedBox(width: 16),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('預先載入'),
            Text(n == 0 ? '關閉；讀到哪章才抓哪章' : '先抓好後面 $n 章',
                style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
          ]),
        ),
        IconButton(
          tooltip: '少一點',
          onPressed: idx == 0 ? null : () => store.set('preloadChapters', steps[idx - 1]),
          icon: const Icon(Icons.remove_circle_outline),
        ),
        SizedBox(width: 44, child: Text(n == 0 ? '關' : '$n 章', textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w600))),
        IconButton(
          tooltip: '多一點',
          onPressed: idx >= steps.length - 1 ? null : () => store.set('preloadChapters', steps[steps[idx] == n ? idx + 1 : idx]),
          icon: const Icon(Icons.add_circle_outline),
        ),
      ]),
    );
  }

  /// 正在預先載入的章節（避免重複抓）
  final _preloading = <int>{};

  /// 依設定預先載入第 i 章後面的幾章；一章一章抓，不會同時打太多請求
  Future<void> _preload(int i) async {
    final n = store.getD('preloadChapters').toInt().clamp(0, 50);
    for (var k = i + 1; k <= i + n && k < _chapters.length; k++) {
      if (!mounted || _ci != i) return; // 換章了，交給新章節重新排
      if (_preloading.contains(k)) continue;
      _preloading.add(k);
      try {
        await _fetch(k);
      } catch (_) {
        // 預先載入失敗不打擾使用者，讀到那章時會再試
      } finally {
        _preloading.remove(k);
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

  void _switchPageMode(String nextMode) {
    if (nextMode == _mode) return;
    _stopAuto();
    if (!_paged) {
      _captureScrollPos();
    } else if (_pages.isNotEmpty) {
      _pos = _pages[_pi.clamp(0, _pages.length - 1)].start;
    }
    _saveProgress();
    store.set('pageMode', nextMode);
    _layoutKey = '';
    if (nextMode == 'scroll') {
      _scheduleScrollToPos(_pos);
    } else {
      _pendingScrollToPos = null;
    }
  }

  /// 捲動模式：計算目前視窗最上方所對應的正文字元位置
  void _captureScrollPos() {
    if (!_scroll.hasClients) return;
    final scrollOff = _scroll.offset;
    final maxExt = _scroll.position.maxScrollExtent;
    if (scrollOff <= 1) {
      _pos = 0;
      return;
    }
    final keys = _paraKeys.keys.toList()..sort();
    int? best;
    for (final k in keys) {
      final ro = _paraKeys[k]?.currentContext?.findRenderObject();
      if (ro == null || !ro.attached) continue;
      final vp = RenderAbstractViewport.maybeOf(ro);
      if (vp == null) continue;
      final top = vp.getOffsetToReveal(ro, 0).offset;
      if (top <= scrollOff + 24) {
        best = k;
      } else {
        best ??= k;
        break;
      }
    }
    if (best != null) {
      _pos = best;
    } else if (maxExt > 0) {
      _pos = ((_content?.length ?? 0) * scrollOff / maxExt).round();
    }
  }

  /// 切入捲動模式或開啟已有進度的章節時，跳轉到 [_pos] 對應的段落位置
  void _scheduleScrollToPos(int pos) {
    _pendingScrollToPos = pos;
    if (_syncScrollScheduled) return;
    _syncScrollScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) => _applyPendingScroll());
  }

  void _applyPendingScroll() {
    _syncScrollScheduled = false;
    final targetPos = _pendingScrollToPos;
    if (!mounted || _paged || targetPos == null) return;
    if (!_scroll.hasClients) {
      // ListView 尚未掛載完成，下一幀再試
      _scheduleScrollToPos(targetPos);
      return;
    }
    _pendingScrollToPos = null;
    if (targetPos <= 0) {
      _scroll.jumpTo(0);
      return;
    }
    final pos = _scroll.position;
    int? paraOff;
    for (final k in _paraKeys.keys) {
      if (k <= targetPos && (paraOff == null || k > paraOff)) paraOff = k;
    }
    RenderParagraph? findPara(RenderObject? r) {
      if (r is RenderParagraph) return r;
      RenderParagraph? out;
      r?.visitChildren((c) => out ??= findPara(c));
      return out;
    }

    final rp = paraOff == null ? null : findPara(_paraKeys[paraOff]?.currentContext?.findRenderObject());
    if (rp != null && rp.attached) {
      final vp = RenderAbstractViewport.maybeOf(rp);
      if (vp != null) {
        final plainLen = rp.text.toPlainText().length;
        final caret = rp.getOffsetForCaret(TextPosition(offset: (targetPos - paraOff!).clamp(0, plainLen)), Rect.zero).dy;
        final y = vp.getOffsetToReveal(rp, 0).offset + caret;
        _scroll.jumpTo(y.clamp(pos.minScrollExtent, pos.maxScrollExtent));
        return;
      }
    }
    final len = _content?.length ?? 0;
    if (len > 0 && pos.maxScrollExtent > 0) {
      _scroll.jumpTo((pos.maxScrollExtent * targetPos / len).clamp(pos.minScrollExtent, pos.maxScrollExtent));
    }
  }

  // ───────────────────────── 版面 ─────────────────────────

  /// App 現在是夜間模式
  bool get _appDark => Theme.of(context).brightness == Brightness.dark;

  static bool _isLegacyDarkTheme(int i) =>
      isNightReaderThemeId(i) || readerThemeOf(i, AppStore.instance.settings).$2.computeLuminance() < 0.2;

  /// 目前閱讀器是否處於夜間模式（跟隨 App 時看 App 日夜；獨立模式看 readerNightMode）
  bool get _readerDark {
    if (store.getB('readerFollowApp')) return _appDark;
    if (store.settings.containsKey('readerNightMode')) {
      return store.getB('readerNightMode');
    }
    return _isLegacyDarkTheme(store.get<int>('readerTheme'));
  }

  /// 日間專用配色（含日間自訂，與夜間完全獨立）
  int get _dayTheme {
    final d = store.get<int?>('readerDayTheme');
    if (d != null && (dayReaderThemeIds.contains(d) || d == customDayReaderTheme)) return d;
    final legacy = store.get<int?>('lastDayTheme') ?? store.get<int>('readerTheme');
    if (dayReaderThemeIds.contains(legacy) || legacy == customDayReaderTheme) return legacy;
    return dayReaderThemeIds.first;
  }

  /// 夜間專用配色（含夜間自訂，與日間完全獨立）
  int get _nightTheme {
    final n = store.get<int?>('readerNightTheme');
    if (n != null && (nightReaderThemeIds.contains(n) || n == customNightReaderTheme)) return n;
    final legacy = store.get<int>('readerTheme');
    if (nightReaderThemeIds.contains(legacy)) return legacy;
    return nightReaderThemeIds.first; // 夜墨
  }

  /// 實際使用的閱讀配色：日間走日間配色，夜間走夜間配色
  int get _themeIndex => _readerDark ? _nightTheme : _dayTheme;

  /// 選配色：只更新目前日／夜模式各自的配色，不會誤切另一個模式
  void _pickTheme(int i) {
    if (_readerDark) {
      store.set('readerNightTheme', i);
    } else {
      store.set('readerDayTheme', i);
      store.set('readerTheme', i);
      store.set('lastDayTheme', i);
    }
  }

  /// 夜間按鈕：跟隨 App 時切換整個 App 的日夜；否則只切換閱讀器自己的日夜模式
  void _toggleNight() {
    final nextNight = !_readerDark;
    if (store.getB('readerFollowApp')) {
      store.set('themeMode', nextNight ? 'dark' : 'light');
      return;
    }
    store.set('readerNightMode', nextNight);
  }

  /// 插圖：本機書的圖存在書的資料夾裡；網頁上的圖直接載
  ImageProvider? _imageOf(String src) {
    if (src.startsWith('localfile:')) {
      final path = BookCache.localFile(_book, src.substring(10));
      return path == null ? null : FileImage(File(path));
    }
    if (src.startsWith('file://')) return FileImage(File(Uri.parse(src).toFilePath()));
    if (!src.startsWith('http')) return null;
    return _book.origin.startsWith(aidokuOriginPrefix)
        ? AidokuNetImage(_book.origin.substring(aidokuOriginPrefix.length), src, headers: AidokuManager.instance.headersFor(_book, src))
        : NetworkImage(src);
  }

  String _title(int i) => zh(ReplaceRules.instance.applyTitle(_book, _chapters[i].title));

  bool get _globalParaIndent => store.getB('globalParaIndent');

  /// 本書實際是否套用「段首縮排兩格」
  bool get _bookParaIndent => resolveBookParaIndent(store.settings, _book.bookUrl);

  Future<void> _setGlobalParaIndent(bool on) async {
    await store.set('globalParaIndent', on);
    // 若目前這本書先前有獨立覆蓋，切換全域時同步清除此書的覆蓋讓畫面即時跟隨
    final rawMap = store.get<Map?>('bookParaIndentMap');
    if (rawMap != null && rawMap.containsKey(_book.bookUrl)) {
      final map = Map<String, dynamic>.from(rawMap)..remove(_book.bookUrl);
      await store.set('bookParaIndentMap', map);
    }
    final legacy = store.get<List?>('bookParaIndent');
    if (legacy != null && legacy.any((e) => '$e' == _book.bookUrl)) {
      final list = [for (final e in legacy) '$e']..remove(_book.bookUrl);
      await store.set('bookParaIndent', list);
    }
  }

  Future<void> _setBookParaIndent(bool on) async {
    final map = Map<String, dynamic>.from(store.get<Map?>('bookParaIndentMap') ?? const {});
    map[_book.bookUrl] = on;
    await store.set('bookParaIndentMap', map);
  }

  ReaderStyle get _style => ReaderStyle(
        fontSize: store.getD('fontSize'),
        lineHeight: store.getD('lineHeight'),
        paraSpacing: store.getD('paraSpacing'),
        color: readerThemeOf(_themeIndex, store.settings).$3,
        fontFamily: _fontFamily,
        paraIndent: _bookParaIndent,
      );

  /// 閱讀字體：選了自訂字體而且已載入就用它，否則跟 App 一樣
  String? get _fontFamily {
    final f = store.getS('readerFont');
    if (f.isNotEmpty && CustomFonts.instance.isLoaded(f)) return f;
    return Theme.of(context).textTheme.bodyMedium?.fontFamily;
  }

  void _relayout(Size size, ReaderStyle style) {
    _pageSize = size;
    _pageStyle = style;
    final adjKey = '$_spread|${size.width.round()}x${size.height.round()}|${style.fontSize}|${style.lineHeight}|'
        '${style.paraSpacing}|${style.fontFamily}|${style.paraIndent}';
    if (adjKey != _adjLayout) {
      _adjLayout = adjKey;
      _adjPages.clear();
    }
    final key =
        '$_ci|$_mode|$_spread|${size.width.round()}x${size.height.round()}|${style.fontSize}|${style.lineHeight}|'
        '${style.paraSpacing}|${style.fontFamily}|${style.paraIndent}|${_content.hashCode}';
    if (key == _layoutKey) return;
    _layoutKey = key;
    _pages = paginateCached(_title(_ci), _content ?? '', size, style);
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
              // 護眼：整個畫面蓋一層暖色
              if (store.getB('eyeCare'))
                const Positioned.fill(child: IgnorePointer(child: ColoredBox(color: Color(0x2EFF9A3C)))),
              if (_auto && !_menu) _buildAutoPill(),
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
            if (_errorObj is AidokuChallenge)
              AidokuErrorAction(error: _errorObj, retry: () => _open(_ci, refresh: true))
            else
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

    // 點擊用 Listener 自己判斷（不參與手勢競爭），長按交給選字
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (e) {
        _downAt = e.position;
        _downTime = DateTime.now();
      },
      onPointerMove: (e) {
        // 翻頁模式往下拉：拉到底放開就加／移除這頁的書籤
        final at = _downAt;
        if (!_paged || at == null || _menu || _hasSel) return;
        final dx = e.position.dx - at.dx, dy = e.position.dy - at.dy;
        if (_pull == null && (dy < 16 || dx.abs() > dy * 0.6)) return;
        final v = dy.clamp(0.0, 160.0);
        if (v != _pull) setState(() => _pull = v);
      },
      onPointerCancel: (_) {
        _touchingComment = false;
        if (_pull != null) setState(() => _pull = null);
      },
      onPointerUp: (e) {
        final at = _downAt, time = _downTime;
        _downAt = null;
        if (_touchingComment) {
          _touchingComment = false;
          if (_pull != null) setState(() => _pull = null);
          return;
        }
        final pulled = _pull;
        if (pulled != null) {
          setState(() => _pull = null);
          if (pulled >= _pullTrigger) {
            HapticFeedback.selectionClick();
            _toggleBookmark().then((_) {
              if (mounted) setState(() {});
            });
          }
          return;
        }
        if (at == null || time == null) return;
        if ((e.position - at).distance > 14 || DateTime.now().difference(time) > const Duration(milliseconds: 350)) return;
        _onTap(e.position, media.size);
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
                  // 章節交界：直接顯示上一章最後一頁／下一章第一頁
                  final k = i == 0 ? _ci - 1 : _ci + 1;
                  final adj = _adjPagesOf(k);
                  if (adj == null) return ColoredBox(color: bg);
                  final first = i == 0 ? ((adj.length - 1) ~/ _spread) * _spread : 0;
                  return _pageFrame(first, bg, fg, pad, top, bottom, style, gutter, chapter: k, pagesOf: adj);
                }
                final p = (i - 1) * _spread;
                return _pageFrame(p, bg, fg, pad, top, bottom, style, gutter);
              }

              final marked = _pageBookmark() != null;
              final pull = _pull ?? 0;
              return Stack(children: [
                // 往下拉時露出的提示
                if (pull > 0)
                  Positioned(
                    top: media.padding.top + 4,
                    left: 0,
                    right: 0,
                    child: Opacity(
                      opacity: (pull / _pullTrigger).clamp(0.0, 1.0),
                      child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                        Icon(marked ? Icons.bookmark_remove_outlined : Icons.bookmark_add_outlined, size: 18, color: fg.withValues(alpha: 0.7)),
                        const SizedBox(width: 6),
                        Text(
                          pull >= _pullTrigger ? (marked ? '放開移除書籤' : '放開加入書籤') : (marked ? '下拉移除書籤' : '下拉加入書籤'),
                          style: TextStyle(fontSize: 13, color: fg.withValues(alpha: 0.7)),
                        ),
                      ]),
                    ),
                  ),
                Transform.translate(
                  offset: Offset(0, pull * 0.45),
                  child: Stack(children: [
                if (_mode == 'curl')
                  CurlPager(
                    key: _curlKey,
                    book: _spread == 2,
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
                  ]),
                ),
                // 這頁有書籤：右上角的緞帶
                if (marked || pull >= _pullTrigger)
                  Positioned(
                    top: pull * 0.45,
                    right: pad + 4,
                    child: IgnorePointer(
                      child: CustomPaint(size: const Size(16, 30), painter: _RibbonPainter(Theme.of(context).colorScheme.primary)),
                    ),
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

  void _onTap(Offset p, Size size) {
    if (_hasSel) {
      _clearSel();
      return;
    }
    if (_menu) {
      setState(() {
        _menu = false;
        _panel = false;
      });
      return;
    }
    switch (TapZones.load().actionAt(p.dx, p.dy, size)) {
      case 'prev':
        _turn(-1);
      case 'next':
        _turn(1);
      case 'menu':
        setState(() => _menu = true);
    }
  }

  // ───────────────────────── 選字 ─────────────────────────

  /// 每一頁各自可以長按選字（放在 PageView 外面選不到）
  Widget _selectable(Widget child) => SelectionArea(
        onSelectionChanged: (c) {
          final plain = (c?.plainText ?? '').replaceAll('\uFFFC', '');
          _hasSel = plain.isNotEmpty;
          if (_hasSel) _selText = plain;
        },
        contextMenuBuilder: (ctx, st) {
          _selRegion = st;
          // 點選單時選取可能已被清掉，先記下來
          final picked = _selText;
          return AdaptiveTextSelectionToolbar.buttonItems(
            anchors: st.contextMenuAnchors,
            buttonItems: [
              ContextMenuButtonItem(
                label: '複製',
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: picked));
                  _clearSel();
                  toast(context, '已複製');
                },
              ),
              ContextMenuButtonItem(
                label: '淨化',
                onPressed: () {
                  _clearSel();
                  _purify(picked);
                },
              ),
              ContextMenuButtonItem(
                label: '書籤',
                onPressed: () {
                  _clearSel();
                  _bookmarkText(picked);
                },
              ),
              ContextMenuButtonItem(
                label: '從這裡讀',
                onPressed: () {
                  _clearSel();
                  _readFromText(picked);
                },
              ),
            ],
          );
        },
        child: child,
      );

  void _clearSel() {
    final r = _selRegion;
    if (r != null && r.mounted) {
      r.hideToolbar();
      r.clearSelection();
    }
    FocusManager.instance.primaryFocus?.unfocus();
    _selRegion = null;
    _hasSel = false;
  }

  /// 選到的文字在正文的位置（從目前這頁往後找）
  int _offsetOf(String t) {
    final text = _content ?? '';
    if (t.isEmpty) return -1;
    final from = _paged && _pages.isNotEmpty ? _pages[_pi.clamp(0, _pages.length - 1)].start : 0;
    final i = text.indexOf(t, from);
    return i >= 0 ? i : text.indexOf(t);
  }

  /// 用選到的文字新增淨化規則，存好後重新套用到本章
  Future<void> _purify(String t) async {
    if (t.trim().isEmpty) return;
    final text = _content ?? '';
    final at = _offsetOf(t);
    String? sample;
    if (at >= 0) {
      final a = text.lastIndexOf('\n', at) + 1;
      var b = text.indexOf('\n', at + t.length);
      if (b < 0) b = text.length;
      sample = text.substring(a, b);
    }
    final rule = await editReplaceRule(context, pattern: t, book: _book, sample: sample);
    if (rule != null && mounted) {
      await _open(_ci, pos: _pos);
      if (mounted) toast(context, '已套用淨化規則「${rule.name}」');
    }
  }

  Future<void> _readFromText(String t) async {
    final at = _offsetOf(t);
    if (at < 0 || _content == null) return;
    _stopAuto();
    await _volKeys.stop(restore: false);
    _detached = false;
    if (_speaking && _aloud.ci == _ci) {
      await _aloud.restartAt(at);
    } else {
      await _aloud.start(_book, _chapters, _ci, _content!, at);
    }
    if (mounted) setState(() {});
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

  void _openComment(String url, String title) {
    if (url.isEmpty || !mounted) return;
    if (_menu) {
      setState(() {
        _menu = false;
        _panel = false;
      });
    }
    showCommentSheet(context, url: url, title: title);
  }

  /// 一個畫面：頁首章名、一頁（或並排兩頁）、頁尾時間與頁碼
  Widget _pageFrame(int index, Color bg, Color fg, double pad, double top, double bottom, ReaderStyle style, double gutter,
      {int? chapter, List<TextPage>? pagesOf}) {
    final ci = chapter ?? _ci;
    final pages = pagesOf ?? _pages;
    final current = pagesOf == null;
    final dim = TextStyle(fontSize: 11.5, color: fg.withValues(alpha: 0.45));
    final lastShown = (index + _spread - 1).clamp(0, pages.length - 1);
    final pct = _chapters.isEmpty ? 0 : ((ci + (lastShown + 1) / pages.length) / _chapters.length * 100);
    Widget page(int i) => i < pages.length
        ? ClipRect(
            child: PageView2(
                page: pages[i],
                style: style,
                highlight: _speaking && current ? _hl : null,
                highlightColor: _resolvedHlColor(Theme.of(context).colorScheme),
                highlightTextOnly: _hlTextOnly,
                image: _imageOf,
                onCommentPointerDown: () => _touchingComment = true,
                onCommentTap: _openComment))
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
              child: Text(_title(ci), style: dim, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ),
        ),
        Expanded(
          child: _spread == 1
              ? _selectable(page(index))
              : _selectable(Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Expanded(child: page(index)),
                  SizedBox(
                    width: gutter,
                    child: Center(child: Container(width: 1, margin: const EdgeInsets.symmetric(vertical: 12), color: fg.withValues(alpha: 0.12))),
                  ),
                  Expanded(child: page(index + 1)),
                ])),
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
                Text('$pageNo/${pages.length}    ${pct.toStringAsFixed(1)}%', style: dim),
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
    if (_pendingScrollToPos != null && !_syncScrollScheduled) {
      _scheduleScrollToPos(_pendingScrollToPos!);
    }
    return NotificationListener<ScrollNotification>(
      onNotification: (n) {
        if (n is ScrollEndNotification && n.metrics.maxScrollExtent > 0) {
          _captureScrollPos();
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
          _selectable(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(_title(_ci), style: style.title),
            SizedBox(height: style.gap * 2),
            for (final (o, p) in paras) ...[
              if (imageOfLine(p) case final src?)
                _imageOf(src) == null
                    ? const SizedBox()
                    : Image(image: _imageOf(src)!, fit: BoxFit.fitWidth, errorBuilder: (_, __, ___) => const SizedBox())
              else if (ParaComments.parseCardLine(p) case final card?)
                CommentCardTile(
                  card: card,
                  color: style.color,
                  onPointerDown: () => _touchingComment = true,
                  onTap: _openComment,
                )
              else
                _scrollParagraph(o, p, style),
              SizedBox(height: style.gap),
            ],
          ])),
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

  Widget _scrollParagraph(int offset, String raw, ReaderStyle style) {
    final (clean, cmt) = ParaComments.extractInline(raw);
    final indent = style.paraIndent && clean.trim().isNotEmpty;
    final lead = indent ? leadingIndentLength(clean) : 0;
    final body = lead > 0 ? clean.substring(lead) : clean;
    final base = highlightSpan(
      body,
      offset + lead,
      _speaking ? _hl : null,
      _resolvedHlColor(Theme.of(context).colorScheme),
      textOnly: _hlTextOnly,
    );
    final span = (!indent && cmt == null)
        ? base
        : TextSpan(children: [
            if (indent)
              WidgetSpan(
                alignment: PlaceholderAlignment.baseline,
                baseline: TextBaseline.alphabetic,
                child: SizedBox(width: style.fontSize * 2, height: 1),
              ),
            if (body.isNotEmpty) base,
            if (cmt != null)
              WidgetSpan(
                alignment: PlaceholderAlignment.middle,
                child: CommentBadge(
                  comment: cmt,
                  fontSize: style.fontSize,
                  color: style.color,
                  onPointerDown: () => _touchingComment = true,
                  onTap: _openComment,
                ),
              ),
          ]);
    return Text.rich(
      span,
      key: _paraKeys.putIfAbsent(offset, GlobalKey.new),
      style: style.body,
      strutStyle: style.bodyStrut,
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
                      Text(
                          '${_chapters[_ci].title} · ${_book.originName}${ChapterPatchStore.instance.hasReplacePatchSync(_book, _chapters[_ci]) ? (_viewOriginal ? ' · 原版對照' : ' · 未刪減') : ''}',
                          style: TextStyle(
                              fontSize: 12, color: cs.onSurfaceVariant),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis),
                    ]),
              ),
              if (ChapterPatchStore.instance.hasReplacePatchSync(_book, _chapters[_ci]))
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: ActionChip(
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    backgroundColor: _viewOriginal ? cs.surfaceContainerHighest : cs.primaryContainer,
                    side: BorderSide.none,
                    label: Text(
                      _viewOriginal ? '原版' : '未刪減',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: _viewOriginal ? cs.onSurfaceVariant : cs.onPrimaryContainer,
                      ),
                    ),
                    onPressed: _toggleOriginalVersion,
                  ),
                ),
              // 上方按鈕：可在「更多設定 → 上方按鈕」選要放哪幾個
              for (final k in _topButtons.keys)
                if (_topOn.contains(k)) _topButton(k, cs),
            ]),
          ),
        ),
      ),
    );
  }

  // ───────────────────────── 上方按鈕 ─────────────────────────

  static const _topButtons = {
    'shelf': ('加入書架', Icons.library_add_outlined),
    'bookmark': ('書籤', Icons.bookmark_add_outlined),
    'download': ('下載', Icons.download_outlined),
    'source': ('換源', Icons.swap_horiz),
    'refresh': ('重新載入', Icons.refresh),
  };

  /// 打開的上方按鈕（沒設定過就全開）
  Set<String> get _topOn {
    final l = store.get<List?>('readerTopButtons');
    return l == null ? _topButtons.keys.toSet() : l.whereType<String>().toSet();
  }

  Widget _topButton(String k, ColorScheme cs) {
    switch (k) {
      case 'shelf':
        // 加入書架；已在書架上就打勾，再點一下移出書架
        return ListenableBuilder(
          listenable: store,
          builder: (_, __) {
            final inShelf = store.inShelf(_book);
            return IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: inShelf ? '移出書架' : '加入書架',
              icon: Icon(inShelf ? Icons.library_add_check : Icons.library_add_outlined, color: inShelf ? cs.primary : null),
              onPressed: () => _toggleShelf(inShelf),
            );
          },
        );
      case 'bookmark':
        return ListenableBuilder(
          listenable: Bookmarks.instance,
          builder: (_, __) {
            final on = _pageBookmark() != null;
            return IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: on ? '移除這頁的書籤' : '加書籤',
                icon: Icon(on ? Icons.bookmark : Icons.bookmark_add_outlined, color: on ? cs.primary : null),
                onPressed: _toggleBookmark);
          },
        );
      case 'download':
        return ValueListenableBuilder(
          valueListenable: CacheDownloader.instance.progress,
          builder: (_, p, __) {
            final v = p[_book.bookUrl];
            return IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: v == null ? '下載章節' : '下載中 ${v.$1}/${v.$2}',
              icon: v == null
                  ? const Icon(Icons.download_outlined)
                  : SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2.5, value: v.$2 == 0 ? null : v.$1 / v.$2)),
              onPressed: () => showDownloadSheet(context, _book, _chapters, from: _ci),
            );
          },
        );
      case 'source':
        return IconButton(
            visualDensity: VisualDensity.compact, tooltip: '換源', icon: const Icon(Icons.swap_horiz), onPressed: _changeSource);
      default:
        return IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: '重新載入本章',
            icon: const Icon(Icons.refresh),
            onPressed: () => _open(_ci, pos: _pos, refresh: true));
    }
  }

  Future<void> _toggleShelf(bool inShelf) async {
    if (!inShelf) {
      removedInReader.remove(_book.bookUrl);
      _book.lastReadTime = DateTime.now().millisecondsSinceEpoch;
      await store.addToShelf(_book);
      if (mounted) toast(context, '已加入書架');
      return;
    }
    if (_book.origin == 'local') {
      // 本機書移出書架會連匯入的檔案一起刪掉，先問一下
      final ok = await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          title: const Text('移出書架？'),
          content: const Text('會一併刪除匯入的檔案。'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('移出')),
          ],
        ),
      );
      if (ok != true) return;
    }
    removedInReader.add(_book.bookUrl);
    await store.removeFromShelf(_book);
    if (mounted) toast(context, '已移出書架');
  }

  /// 「更多設定」裡選上方要放哪些按鈕
  Widget _topButtonsRow(ColorScheme cs) {
    final on = _topOn;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.view_week_outlined),
          const SizedBox(width: 16),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('上方按鈕'),
              Text('選要放在閱讀頁上方的按鈕', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
            ]),
          ),
        ]),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final e in _topButtons.entries)
            FilterChip(
              avatar: Icon(e.value.$2, size: 18),
              label: Text(e.value.$1),
              showCheckmark: false,
              selected: on.contains(e.key),
              onSelected: (v) {
                final next = {...on};
                v ? next.add(e.key) : next.remove(e.key);
                store.set('readerTopButtons', [for (final k in _topButtons.keys) if (next.contains(k)) k]);
                setState(() {});
              },
            ),
        ]),
      ]),
    );
  }

  Widget _buildBottomBar() {
    final cs = Theme.of(context).colorScheme;
    final night = _readerDark;
    return AnimatedPositioned(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      bottom: _menu ? MediaQuery.of(context).padding.bottom + 12 : -520,
      left: 12,
      right: 12,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620),
          child: Material(
            color: cs.surfaceContainerLow,
            elevation: 8,
            shadowColor: Colors.black26,
            borderRadius: BorderRadius.circular(26),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                AnimatedSize(
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOutCubic,
                  alignment: Alignment.bottomCenter,
                  child: _panel ? _settingsPanel(cs) : _chapterRow(),
                ),
                Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
                  _MenuButton(icon: Icons.format_list_bulleted, label: '目錄', onTap: _showToc),
                  _MenuButton(
                      icon: _speaking ? Icons.graphic_eq : Icons.headphones_outlined,
                      label: _speaking ? '朗讀頁' : '朗讀',
                      onTap: _toggleTts),
                  _MenuButton(
                    icon: night ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
                    label: night ? '日間' : '夜間',
                    onTap: _toggleNight,
                  ),
                  _MenuButton(
                    icon: Icons.text_fields,
                    label: '設定',
                    selected: _panel,
                    onTap: () => setState(() => _panel = !_panel),
                  ),
                ]),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  Widget _chapterRow() => Row(children: [
        TextButton(onPressed: _ci > 0 ? () => _open(_ci - 1) : null, child: const Text('上一章')),
        Expanded(
          child: Slider(
            value: _ci.toDouble(),
            max: (_chapters.length - 1).clamp(0, 1 << 30).toDouble(),
            divisions: _chapters.length > 1 ? _chapters.length - 1 : null,
            label: _title(_ci),
            onChanged: (v) => setState(() => _ci = v.round()),
            onChangeEnd: (v) => _open(v.round()),
          ),
        ),
        TextButton(onPressed: _ci + 1 < _chapters.length ? () => _open(_ci + 1) : null, child: const Text('下一章')),
      ]);

  // ───────────────────────── 設定面板 ─────────────────────────

  static const _layouts = [
    ('寬鬆', 2.2, 1.0, 28.0),
    ('適中', 1.8, 0.6, 22.0),
    ('緊湊', 1.5, 0.3, 16.0),
  ];

  Widget _settingsPanel(ColorScheme cs) {
    final pill = cs.surfaceContainerHighest;
    final dim = TextStyle(fontSize: 13.5, color: cs.onSurfaceVariant);
    Widget label(String s) => SizedBox(width: 46, child: Text(s, style: dim));
    Widget chip(String text, VoidCallback onTap, {bool selected = false, IconData? icon, Key? key}) => Material(
          key: key,
          color: selected ? cs.primaryContainer : pill,
          borderRadius: BorderRadius.circular(22),
          child: InkWell(
            borderRadius: BorderRadius.circular(22),
            onTap: onTap,
            child: Container(
              height: 42,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              alignment: Alignment.center,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  if (icon != null) ...[
                    Icon(icon, size: 17, color: selected ? cs.onPrimaryContainer : cs.onSurface),
                    const SizedBox(width: 6),
                  ],
                  Text(text, style: TextStyle(fontSize: 13.5, color: selected ? cs.onPrimaryContainer : cs.onSurface)),
                ]),
              ),
            ),
          ),
        );
    Widget row(List<Widget> children) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(children: children),
        );

    final fs = store.getD('fontSize');
    final lh = store.getD('lineHeight'), ps = store.getD('paraSpacing'), pd = store.getD('padding');
    final brightness = store.get<double?>('readerBrightness') ?? _sysBrightness ?? 0.5;
    final night = _readerDark;
    final themes = night
        ? [
            ...nightReaderThemeIds,
            if (store.settings.containsKey('readerNightCustomBg')) customNightReaderTheme,
          ]
        : [
            ...dayReaderThemeIds,
            if (store.settings.containsKey('readerCustomBg')) customDayReaderTheme,
          ];
    final current = _themeIndex;

    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 4, 10, 6),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        row([
          label('亮度'),
          Expanded(
            child: Container(
              height: 42,
              decoration: BoxDecoration(color: pill, borderRadius: BorderRadius.circular(21)),
              child: Row(children: [
                IconButton(
                  tooltip: '跟隨系統亮度',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(Icons.brightness_auto_outlined,
                      size: 18, color: store.get<double?>('readerBrightness') == null ? cs.primary : cs.onSurfaceVariant),
                  onPressed: _resetBrightness,
                ),
                Expanded(
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(trackHeight: 3, overlayShape: SliderComponentShape.noOverlay),
                    child: Slider(value: brightness.clamp(0.0, 1.0), onChanged: _setBrightness),
                  ),
                ),
                const SizedBox(width: 10),
                Icon(Icons.light_mode_outlined, size: 20, color: cs.onSurfaceVariant),
                const SizedBox(width: 12),
              ]),
            ),
          ),
          const SizedBox(width: 10),
          Text('護眼', style: dim),
          Transform.scale(
            scale: 0.8,
            child: Switch(value: store.getB('eyeCare'), onChanged: (v) => store.set('eyeCare', v)),
          ),
        ]),
        row([
          label('字號'),
          Expanded(
            flex: 5,
            child: Container(
              height: 42,
              decoration: BoxDecoration(color: pill, borderRadius: BorderRadius.circular(21)),
              child: Row(children: [
                IconButton(
                  tooltip: '縮小字',
                  icon: const Icon(Icons.remove, size: 20),
                  onPressed: fs <= 12 ? null : () => store.set('fontSize', (fs - 1).roundToDouble()),
                ),
                Expanded(child: Text('${fs.round()}', textAlign: TextAlign.center, style: const TextStyle(fontSize: 15))),
                IconButton(
                  tooltip: '放大字',
                  icon: const Icon(Icons.add, size: 20),
                  onPressed: fs >= 36 ? null : () => store.set('fontSize', (fs + 1).roundToDouble()),
                ),
              ]),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(flex: 4, child: chip('字體與間距', _showSpacing)),
        ]),
        row([
          label('布局'),
          for (final (name, l, p, m) in _layouts) ...[
            Expanded(
              child: chip('$name排版', () {
                store.set('lineHeight', l);
                store.set('paraSpacing', p);
                store.set('padding', m);
              }, selected: (lh - l).abs() < 0.01 && (ps - p).abs() < 0.01 && (pd - m).abs() < 0.5),
            ),
            const SizedBox(width: 8),
          ],
          SizedBox(width: 58, child: chip('更多', _showSpacing)),
        ]),
        row([
          label(night ? '夜間' : '日間'),
          Expanded(
            child: SizedBox(
              height: 48,
              child: ListView(scrollDirection: Axis.horizontal, children: [
                for (final i in themes) _themeDot(i, i == current, cs),
              ]),
            ),
          ),
          const SizedBox(width: 6),
          SizedBox(width: 58, child: chip('更多', () => editReaderColors(context, initialNight: night))),
        ]),
        row([
          Expanded(child: chip(_auto ? '停止自動' : '自動閱讀', _toggleAuto, icon: Icons.slow_motion_video, selected: _auto)),
          const SizedBox(width: 8),
          Expanded(child: chip('翻頁設定', _showPageSettings, icon: Icons.auto_stories_outlined)),
          const SizedBox(width: 8),
          Expanded(child: chip('更多設定', _showMoreSettings, icon: Icons.tune)),
        ]),
      ]),
    );
  }

  Widget _themeDot(int i, bool selected, ColorScheme cs) {
    final t = readerThemeOf(i, store.settings);
    final isCustom = i == customDayReaderTheme || i == customNightReaderTheme;
    return Padding(
      padding: const EdgeInsets.only(right: 10),
      child: Tooltip(
        message: t.$1,
        child: GestureDetector(
          onTap: () => _pickTheme(i),
          child: Container(
            width: 46,
            height: 46,
            decoration: BoxDecoration(
              color: t.$2,
              shape: BoxShape.circle,
              border: Border.all(color: selected ? cs.primary : cs.outlineVariant, width: selected ? 2.5 : 1),
            ),
            alignment: Alignment.center,
            child: selected
                ? Icon(Icons.check, size: 20, color: t.$3)
                : Text(isCustom ? '自' : '文', style: TextStyle(color: t.$3, fontSize: 13, fontWeight: FontWeight.w700)),
          ),
        ),
      ),
    );
  }

  Future<void> _initBrightness() async {
    try {
      _sysBrightness = await ScreenBrightness.instance.system;
      final b = store.get<double?>('readerBrightness');
      if (b != null) await ScreenBrightness.instance.setApplicationScreenBrightness(b);
    } catch (_) {}
  }

  Future<void> _setBrightness(double v) async {
    await store.set('readerBrightness', v);
    try {
      await ScreenBrightness.instance.setApplicationScreenBrightness(v);
    } catch (_) {}
  }

  Future<void> _resetBrightness() async {
    store.settings.remove('readerBrightness');
    await store.set('_', null);
    try {
      await ScreenBrightness.instance.resetApplicationScreenBrightness();
    } catch (_) {}
  }

  /// 設定用的底部表單（跟著 store 即時更新）
  void _sheet(String title, List<Widget> Function(ColorScheme cs) children) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => ListenableBuilder(
        listenable: store,
        builder: (c, _) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(title, style: Theme.of(c).textTheme.titleMedium),
              const SizedBox(height: 8),
              ...children(Theme.of(c).colorScheme),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _slider(String label, String key, double min, double max, int div, String Function(double) fmt) => Row(children: [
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
        SizedBox(width: 40, child: Text(fmt(store.getD(key)), textAlign: TextAlign.end)),
      ]);

  void _showSpacing() => _sheet('字體與間距', (cs) => [
        _fontPicker(cs),
        const SizedBox(height: 8),
        _slider('字級', 'fontSize', 12, 36, 24, (v) => v.round().toString()),
        _slider('行距', 'lineHeight', 1.2, 2.8, 16, (v) => v.toStringAsFixed(1)),
        _slider('段距', 'paraSpacing', 0, 2, 20, (v) => v.toStringAsFixed(1)),
        _slider('邊距', 'padding', 8, 48, 20, (v) => v.round().toString()),
        const Divider(height: 16),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          secondary: const Icon(Icons.format_indent_increase),
          title: const Text('全域段首縮排兩格'),
          subtitle: const Text('已有空兩格的段落不重複縮排'),
          value: _globalParaIndent,
          onChanged: _setGlobalParaIndent,
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          secondary: const Icon(Icons.menu_book_outlined),
          title: const Text('本書段首縮排兩格'),
          value: _bookParaIndent,
          onChanged: _setBookParaIndent,
        ),
      ]);

  Widget _fontPicker(ColorScheme cs) {
    final cur = store.getS('readerFont');
    final fonts = CustomFonts.instance.fonts;
    return Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
      ChoiceChip(label: const Text('系統字體'), selected: cur.isEmpty || !fonts.any((f) => f.family == cur), onSelected: (_) => store.set('readerFont', '')),
      for (final f in fonts)
        GestureDetector(
          onLongPress: () async {
            final ok = await showDialog<bool>(
              context: context,
              builder: (d) => AlertDialog(
                title: Text('刪除字體「${f.name}」？'),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('取消')),
                  FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('刪除')),
                ],
              ),
            );
            if (ok == true) await CustomFonts.instance.remove(f);
          },
          child: ChoiceChip(
            label: Text(f.name, style: TextStyle(fontFamily: CustomFonts.instance.isLoaded(f.family) ? f.family : null)),
            selected: cur == f.family,
            onSelected: (_) => store.set('readerFont', f.family),
          ),
        ),
      ActionChip(
        avatar: const Icon(Icons.add, size: 18),
        label: const Text('匯入字體'),
        onPressed: () async {
          try {
            final name = await CustomFonts.instance.import();
            if (name != null && mounted) {
              final f = CustomFonts.instance.fonts.last;
              await store.set('readerFont', f.family);
              if (mounted) toast(context, '已匯入字體「$name」');
            }
          } catch (e) {
            if (mounted) toast(context, '匯入失敗：不是可用的字體檔');
          }
        },
      ),
      if (fonts.isNotEmpty) Text('長按字體可刪除', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
    ]);
  }

  Widget _volumeSwitch() => SwitchListTile(
        contentPadding: EdgeInsets.zero,
        secondary: const Icon(Icons.volume_up_outlined),
        title: const Text('音量鍵翻頁'),
        subtitle: const Text('音量－下一頁，＋上一頁'),
        value: store.getB('volumeKeyTurn'),
        onChanged: (v) async {
          await store.set('volumeKeyTurn', v);
          if (v && !_speaking) {
            await _volKeys.start();
          } else {
            await _volKeys.stop();
          }
        },
      );

  void _showPageSettings() => _sheet('翻頁設定', (cs) => [
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final (v, l, icon) in const [
            ('slide', '滑動', Icons.swipe_outlined),
            ('cover', '覆蓋', Icons.layers_outlined),
            ('curl', '仿真', Icons.auto_stories_outlined),
            ('scroll', '捲動', Icons.swap_vert),
            ('none', '無', Icons.crop_portrait),
          ])
            ChoiceChip(
              avatar: Icon(icon, size: 18),
              label: Text(l),
              selected: _mode == v,
              onSelected: (_) => _switchPageMode(v),
            ),
        ]),
        const SizedBox(height: 8),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.touch_app_outlined),
          title: const Text('點擊翻頁區'),
          subtitle: const Text('調整各區大小與動作'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () {
            final t = readerThemeOf(_themeIndex, store.settings);
            Navigator.pop(context);
            Navigator.push(context, MaterialPageRoute(fullscreenDialog: true, builder: (_) => TapZonePage(bg: t.$2, fg: t.$3)));
          },
        ),
        _volumeSwitch(),
        if (_paged)
          _slider('自動翻頁', 'autoReadSec', 3, 60, 57, (v) => '${v.round()} 秒')
        else
          _slider('自動捲動', 'autoScrollSpeed', 10, 200, 19, (v) => v.round().toString()),
      ]);

  void _showMoreSettings() => _sheet('更多設定', (cs) => [
        _topButtonsRow(cs),
        _preloadRow(cs),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          secondary: const Icon(Icons.brightness_6_outlined),
          title: const Text('跟隨 App 的日夜模式'),
          subtitle: const Text('和 App 一起切換日夜'),
          value: store.getB('readerFollowApp'),
          onChanged: (v) => store.set('readerFollowApp', v),
        ),
        _volumeSwitch(),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(children: [
            const Icon(Icons.translate),
            const SizedBox(width: 16),
            const Expanded(child: Text('簡繁轉換\n再點一次取消', style: TextStyle(height: 1.3))),
            // 再點一次已選的就取消（不轉換）
            SegmentedButton<String>(
              showSelectedIcon: false,
              emptySelectionAllowed: true,
              style: const ButtonStyle(visualDensity: VisualDensity.compact),
              segments: [for (final e in ChineseConvert.modes.entries) ButtonSegment(value: e.key, label: Text(e.value))],
              selected: {if (ChineseConvert.mode.isNotEmpty) ChineseConvert.mode},
              onSelectionChanged: (v) async {
                final m = v.isEmpty ? '' : v.first;
                await ChineseConvert.instance.ensure(m);
                await store.set('chineseConvert', m);
                if (mounted) await _open(_ci, pos: _pos);
              },
            ),
          ]),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.cleaning_services_outlined),
          title: const Text('淨化規則'),
          subtitle: Text('已啟用 ${ReplaceRules.instance.rules.where((r) => r.isEnabled).length} 條'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () async {
            Navigator.pop(context);
            await Navigator.push(context, MaterialPageRoute(builder: (_) => const ReplaceRulesPage()));
            if (mounted) await _open(_ci, pos: _pos);
          },
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.auto_fix_high_outlined),
          title: const Text('替換章節（匯入未刪減）'),
          subtitle: Text(
            ChapterPatchStore.instance.patchesOf(_book).isEmpty
                ? '支援單檔、多檔、ZIP 匯入或貼上正文'
                : '已套用 ${ChapterPatchStore.instance.patchesOf(_book).length} 章',
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () {
            Navigator.pop(context);
            _openChapterPatchManager();
          },
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.palette_outlined),
          title: const Text('自訂背景與文字顏色'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () async {
            Navigator.pop(context);
            await editReaderColors(context, initialNight: _readerDark);
          },
        ),
      ]);

  // ───────────────────────── 自動閱讀 ─────────────────────────

  void _toggleAuto() => _auto ? _stopAuto() : _startAuto();

  void _startAuto() {
    if (_speaking) {
      toast(context, '朗讀中不能自動閱讀');
      return;
    }
    _autoTimer?.cancel();
    if (_paged) {
      _autoTimer = Timer.periodic(Duration(seconds: store.getD('autoReadSec').round().clamp(3, 60)), (_) {
        if (!mounted || _menu || _loading) return;
        if (_ci + 1 >= _chapters.length && _pi >= _pages.length - _spread) {
          _stopAuto();
          return;
        }
        _turn(1);
      });
    } else {
      _autoTimer = Timer.periodic(const Duration(milliseconds: 32), (_) {
        if (!mounted || _menu || _loading || !_scroll.hasClients) return;
        final max = _scroll.position.maxScrollExtent;
        if (_scroll.offset >= max - 1) {
          _ci + 1 < _chapters.length ? _open(_ci + 1) : _stopAuto();
          return;
        }
        _scroll.jumpTo((_scroll.offset + store.getD('autoScrollSpeed') * 0.032).clamp(0, max));
      });
    }
    setState(() {
      _menu = false;
      _panel = false;
    });
  }

  void _stopAuto() {
    if (_autoTimer == null) return;
    _autoTimer?.cancel();
    _autoTimer = null;
    if (mounted) setState(() {});
  }

  Widget _buildAutoPill() {
    final cs = Theme.of(context).colorScheme;
    final paged = _paged;
    final key = paged ? 'autoReadSec' : 'autoScrollSpeed';
    final v = store.getD(key);
    void change(double d) {
      final n = paged ? (v + d).clamp(3, 60).toDouble() : (v + d * 10).clamp(10, 200).toDouble();
      store.set(key, n);
      if (paged) _startAuto();
    }

    final fg = cs.onInverseSurface;
    return Positioned(
      left: 0,
      right: 0,
      bottom: MediaQuery.of(context).padding.bottom + 40,
      child: Center(
        child: Material(
          color: cs.inverseSurface.withValues(alpha: 0.88),
          borderRadius: BorderRadius.circular(22),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            IconButton(icon: Icon(Icons.remove, size: 18, color: fg), onPressed: () => change(-1), tooltip: paged ? '秒數減少（翻快一點）' : '慢一點'),
            Text(paged ? '自動翻頁・${v.round()} 秒' : '自動捲動・${v.round()}', style: TextStyle(color: fg, fontSize: 13)),
            IconButton(icon: Icon(Icons.add, size: 18, color: fg), onPressed: () => change(1), tooltip: paged ? '秒數增加（翻慢一點）' : '快一點'),
            IconButton(icon: Icon(Icons.close, size: 18, color: fg), onPressed: _stopAuto, tooltip: '停止自動閱讀'),
          ]),
        ),
      ),
    );
  }

  Future<void> _toggleOriginalVersion() async {
    final next = !_viewOriginal;
    await _open(_ci, pos: 0, useOriginal: next);
    if (mounted) toast(context, next ? '已切回書源原版' : '已切回未刪減替換版');
  }

  Future<void> _openChapterPatchManager() async {
    final curUrl = _chapters[_ci].url;
    final curTitle = _chapters[_ci].title;
    final changed = await showChapterPatchManager(
      context,
      _book,
      _chapters,
      currentChapterIndex: _ci,
    );
    if (!changed || !mounted) return;
    final merged = await ChapterPatchStore.instance.mergeToc(_book, _chapters);
    var nextCi = merged.indexWhere((c) => c.url == curUrl);
    if (nextCi < 0) nextCi = merged.indexWhere((c) => c.title == curTitle);
    if (nextCi < 0) nextCi = _ci.clamp(0, merged.isEmpty ? 0 : merged.length - 1);
    setState(() {
      _chapters = merged;
      _ci = nextCi;
      _viewOriginal = false;
    });
    if (merged.isNotEmpty) {
      await _open(_ci, pos: 0, useOriginal: false);
    }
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

  // ───────────────────────── 書籤 ─────────────────────────

  /// 目前這一頁（捲動模式是目前位置往後一小段）的字元範圍
  (int, int) _pageRange() {
    final len = _content?.length ?? 0;
    if (_paged && _pages.isNotEmpty) {
      final a = _pages[_pi.clamp(0, _pages.length - 1)].start;
      final last = (_pi + _spread).clamp(0, _pages.length);
      final b = last < _pages.length ? _pages[last].start : len;
      return (a, b);
    }
    return (_pos, (_pos + 300).clamp(0, len));
  }

  Bookmark? _pageBookmark() {
    if (_content == null) return null;
    final (a, b) = _pageRange();
    return Bookmarks.instance.inRange(_book.bookUrl, _ci, a, b);
  }

  Future<void> _toggleBookmark() async {
    final have = _pageBookmark();
    if (have != null) {
      await Bookmarks.instance.remove(have);
      if (mounted) toast(context, '已移除書籤');
      return;
    }
    final text = _content ?? '';
    if (text.isEmpty) return;
    final (a, b) = _pageRange();
    final snippet = ParaComments.strip(text.substring(a, b.clamp(a, text.length))).trim();
    await Bookmarks.instance.add(_book.bookUrl, _book.name, _ci, _title(_ci), a, snippet);
    if (mounted) toast(context, '已加書籤');
  }

  Future<void> _bookmarkText(String t) async {
    final at = _offsetOf(t);
    if (at < 0) return;
    await Bookmarks.instance.add(_book.bookUrl, _book.name, _ci, _title(_ci), at, t);
    if (mounted) toast(context, '已加書籤');
  }

  /// 匯入的 TXT（可以換目錄規則重新拆章）
  bool get _localTxt => _book.origin == localOrigin && _book.originName.toUpperCase().endsWith('TXT');

  Future<void> _resplit() async {
    final pick = await pickTxtTocRule(context);
    if (pick == null || !mounted) return;
    try {
      final title = _ci < _chapters.length ? _chapters[_ci].title : '';
      final toc = await LocalBook.resplit(_book, pick.$2);
      if (!mounted) return;
      // 盡量回到同一章
      final same = toc.indexWhere((c) => c.title == title);
      setState(() => _chapters = toc);
      if (store.inShelf(_book)) store.saveShelf();
      toast(context, '已重新拆成 ${toc.length} 章');
      _open(same >= 0 ? same : _ci.clamp(0, toc.length - 1));
    } catch (e) {
      if (mounted) toast(context, '重新拆章失敗：$e');
    }
  }

  void _showToc({int tab = 0}) {
    final ctrl = ScrollController(
        initialScrollOffset: (_ci * 48.0 - 200).clamp(0, double.infinity));
    Bookmarks.instance.load();
    ChapterPatchStore.instance.loadBook(_book).then((_) {
      if (mounted) setState(() {});
    });
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (c) => SizedBox(
        height: MediaQuery.of(context).size.height * 0.75,
        child: DefaultTabController(
          length: 2,
          initialIndex: tab,
          child: Column(children: [
            Row(mainAxisAlignment: MainAxisAlignment.end, children: [
              TextButton.icon(
                icon: const Icon(Icons.auto_fix_high_outlined, size: 18),
                label: const Text('替換章節'),
                onPressed: () {
                  Navigator.pop(c);
                  _openChapterPatchManager();
                },
              ),
              if (_localTxt)
                TextButton.icon(
                  icon: const Icon(Icons.format_list_numbered, size: 18),
                  label: const Text('目錄規則'),
                  onPressed: () {
                    Navigator.pop(c);
                    _resplit();
                  },
                ),
            ]),
            TabBar(tabs: [
              Tab(text: '目錄（${_chapters.length}）'),
              ListenableBuilder(
                listenable: Bookmarks.instance,
                builder: (_, __) => Tab(text: '書籤（${Bookmarks.instance.of(_book.bookUrl).length}）'),
              ),
            ]),
            Expanded(
              child: TabBarView(children: [
                ListView.builder(
                  controller: ctrl,
                  itemExtent: 48,
                  itemCount: _chapters.length,
                  itemBuilder: (_, i) {
                    final ch = _chapters[i];
                    final inserted = ChapterPatchStore.isInsertedChapter(ch);
                    final replaced = !inserted && ChapterPatchStore.instance.hasReplacePatchSync(_book, ch);
                    final cs = Theme.of(context).colorScheme;
                    return ListTile(
                      dense: true,
                      selected: i == _ci,
                      title: Text(_title(i), maxLines: 1, overflow: TextOverflow.ellipsis),
                      trailing: inserted
                          ? Tag('已插入', color: cs.tertiaryContainer)
                          : (replaced ? Tag('已替換', color: cs.primaryContainer) : null),
                      onTap: () {
                        Navigator.pop(c);
                        setState(() => _menu = false);
                        _open(i);
                      },
                    );
                  },
                ),
                ListenableBuilder(
                  listenable: Bookmarks.instance,
                  builder: (_, __) {
                    final marks = Bookmarks.instance.of(_book.bookUrl);
                    final cs = Theme.of(context).colorScheme;
                    if (marks.isEmpty) {
                      return Padding(
                        padding: const EdgeInsets.all(32),
                        child: Text('還沒有書籤\n下拉頁面或點上方書籤圖示就能加',
                            textAlign: TextAlign.center, style: TextStyle(color: cs.onSurfaceVariant, height: 1.6)),
                      );
                    }
                    return ListView(children: [
                      for (final m in marks)
                        Dismissible(
                          key: ValueKey('bm${m.id}'),
                          direction: DismissDirection.endToStart,
                          background: Container(
                            color: cs.error,
                            alignment: Alignment.centerRight,
                            padding: const EdgeInsets.only(right: 20),
                            child: Icon(Icons.delete_outline, color: cs.onError),
                          ),
                          onDismissed: (_) => Bookmarks.instance.remove(m),
                          child: ListTile(
                            leading: Icon(Icons.bookmark, color: cs.primary),
                            title: Text(zh(m.text), maxLines: 2, overflow: TextOverflow.ellipsis),
                            subtitle: Text(m.chapter < _chapters.length ? _title(m.chapter) : m.chapterTitle,
                                maxLines: 1, overflow: TextOverflow.ellipsis),
                            onTap: () {
                              Navigator.pop(c);
                              setState(() => _menu = false);
                              _open(m.chapter.clamp(0, _chapters.length - 1), pos: m.pos);
                            },
                          ),
                        ),
                    ]);
                  },
                ),
              ]),
            ),
          ]),
        ),
      ),
    );
  }

  // ───────────────────────── 朗讀 ─────────────────────────

  Future<void> _toggleTts() async {
    setState(() => _menu = false);
    if (_speaking) {
      await showReaderListenSheet(context);
    } else {
      await _startTts();
    }
  }

  Future<void> _startTts() async {
    if (_content == null) return;
    _stopAuto();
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
    // 可選字時 Text 外面還包了一層，往下找真正的段落
    RenderParagraph? para(RenderObject? r) {
      if (r is RenderParagraph) return r;
      RenderParagraph? out;
      r?.visitChildren((c) => out ??= para(c));
      return out;
    }

    final rp = paraOff == null ? null : para(_paraKeys[paraOff]?.currentContext?.findRenderObject());
    if (rp == null || !rp.attached) return;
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

/// 書籤緞帶（下緣有 V 形缺口）
class _RibbonPainter extends CustomPainter {
  final Color color;
  _RibbonPainter(this.color);
  @override
  void paint(Canvas canvas, Size s) {
    final path = Path()
      ..moveTo(0, 0)
      ..lineTo(s.width, 0)
      ..lineTo(s.width, s.height)
      ..lineTo(s.width / 2, s.height - s.width * 0.45)
      ..lineTo(0, s.height)
      ..close();
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(covariant _RibbonPainter old) => old.color != color;
}

class _MenuButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool selected;
  const _MenuButton(
      {required this.icon, required this.label, required this.onTap, this.selected = false});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, color: selected ? Theme.of(context).colorScheme.primary : null),
          const SizedBox(height: 4),
          Text(label, style: TextStyle(fontSize: 12, color: selected ? Theme.of(context).colorScheme.primary : null)),
        ]),
      ),
    );
  }
}


/// 編輯閱讀器的自訂背景與文字顏色（日間、夜間各自獨立，有即時預覽）
Future<void> editReaderColors(BuildContext context, {bool initialNight = false}) async {
  final store = AppStore.instance;
  var editingNight = initialNight;

  Future<void> ensureInit(bool night) async {
    final bgKey = night ? 'readerNightCustomBg' : 'readerCustomBg';
    final fgKey = night ? 'readerNightCustomFg' : 'readerCustomFg';
    if (!store.settings.containsKey(bgKey)) {
      final baseId = night
          ? (store.get<int?>('readerNightTheme') ?? nightReaderThemeIds.first)
          : (store.get<int?>('readerDayTheme') ?? dayReaderThemeIds.first);
      final cur = readerThemeOf(baseId, store.settings);
      await store.set(bgKey, cur.$2.toARGB32());
      await store.set(fgKey, cur.$3.toARGB32());
    }
  }

  void activate(bool night) {
    if (night) {
      store.set('readerNightTheme', customNightReaderTheme);
    } else {
      store.set('readerDayTheme', customDayReaderTheme);
      store.set('readerTheme', customDayReaderTheme);
      store.set('lastDayTheme', customDayReaderTheme);
    }
  }

  await ensureInit(editingNight);
  activate(editingNight);
  if (!context.mounted) return;
  await showModalBottomSheet(
    context: context,
    showDragHandle: true,
    builder: (c) => StatefulBuilder(
      builder: (c, setSheet) => ListenableBuilder(
        listenable: store,
        builder: (c, _) {
          final themeId = editingNight ? customNightReaderTheme : customDayReaderTheme;
          final bgKey = editingNight ? 'readerNightCustomBg' : 'readerCustomBg';
          final fgKey = editingNight ? 'readerNightCustomFg' : 'readerCustomFg';
          final t = readerThemeOf(themeId, store.settings);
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
                  if (picked != null) {
                    await store.set(key, picked.toARGB32());
                    activate(editingNight);
                  }
                },
              );
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<bool>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: false, icon: Icon(Icons.light_mode_outlined, size: 18), label: Text('日間自訂')),
                      ButtonSegment(value: true, icon: Icon(Icons.dark_mode_outlined, size: 18), label: Text('夜間自訂')),
                    ],
                    selected: {editingNight},
                    onSelectionChanged: (s) async {
                      final next = s.first;
                      await ensureInit(next);
                      setSheet(() => editingNight = next);
                    },
                  ),
                ),
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(color: t.$2, borderRadius: BorderRadius.circular(16)),
                  child: Text('　　天色漸暗，街燈一盞一盞亮起來。他翻開書，紙頁發出細微的聲響。',
                      style: TextStyle(color: t.$3, fontSize: 17, height: 1.8)),
                ),
                const SizedBox(height: 8),
                row('背景顏色', bgKey, t.$2),
                row('文字顏色', fgKey, t.$3),
              ]),
            ),
          );
        },
      ),
    ),
  );
}
