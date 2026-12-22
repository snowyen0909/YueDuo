import 'dart:io';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../engine/web_book.dart';
import '../aidoku/aidoku_manager.dart';
import '../aidoku/image_provider.dart';
import '../models/book.dart';
import 'reader/curl_pager.dart';
import '../services/app_locale.dart';
import '../services/book_cache.dart';
import '../services/local_book.dart';
import '../services/local_manga_models.dart';
import '../services/manga_translator.dart';
import '../services/pdf_manga.dart';
import '../services/reading_stats.dart';
import '../ui/translated_manga_overlay.dart';
import '../ui/volume_keys.dart';
import 'reader/tap_zone_page.dart';
import '../store.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'aidoku_verify.dart';
import 'change_source_sheet.dart';
import 'download_sheet.dart';
import 'manga_translate_settings_page.dart';
import 'pdf_page.dart';
import 'reader/reader_page.dart';
import 'reader_launcher.dart';

/// 解析某本漫畫實際使用的翻頁模式（若本書有固定模式則優先套用，否則跟隨全域 mangaMode）
String resolveMangaMode(Map<String, dynamic> settings, String bookUrl) {
  final map = settings['mangaBookModes'];
  if (map is Map) {
    final v = '${map[bookUrl] ?? ''}'.trim();
    if (v.isNotEmpty) return v;
  }
  final global = '${settings['mangaMode'] ?? ''}'.trim();
  return global.isEmpty ? 'scroll' : global;
}

/// 某本漫畫是否已固定專屬翻頁模式
bool isMangaModeLocked(Map<String, dynamic> settings, String bookUrl) {
  final map = settings['mangaBookModes'];
  return map is Map && '${map[bookUrl] ?? ''}'.trim().isNotEmpty;
}

/// 漫畫閱讀器（書源類型 2：正文是圖片）。上下捲動，捲到底自動接下一話。
class MangaPage extends StatefulWidget {
  final Book book;
  final List<BookChapter> chapters;
  final int index;
  const MangaPage({super.key, required this.book, required this.chapters, required this.index});

  @override
  State<MangaPage> createState() => _MangaPageState();
}

class _Segment {
  final int chapter;
  final List<String> images;
  _Segment(this.chapter, this.images);
}

class _MangaPageState extends State<MangaPage> with WidgetsBindingObserver {
  final _segments = <_Segment>[];
  final _scroll = ScrollController();
  PageController? _pc;
  int _flatIndex = 0;
  bool _loading = false;
  bool _menu = false;
  String? _error;
  Object? _errorObj;
  late Book _book = widget.book;
  late List<BookChapter> _chapters = widget.chapters;
  late int _current = widget.index;
  int _currentPage = 0;
  int? _restorePage;
  bool _scrollRestoring = false;
  double _pageMark = 0;

  /// 仿真翻頁
  GlobalKey<CurlPagerState> _curlKey = GlobalKey();
  int _curlKeyGen = -1;
  final _curlReady = <String>{};
  int _curlGen = 0;

  /// 自動捲動（上下捲動模式）
  Ticker? _ticker;
  bool _autoScroll = false;
  Duration _lastTick = Duration.zero;

  /// 漫畫即時翻譯
  bool _translateOn = false;
  bool _showTranslated = true;

  bool get _isCurl => _mode == 'curl' || _mode == 'curl_rtl';
  bool get _isRtl => _mode == 'rtl' || _mode == 'curl_rtl';
  bool get _isPdf => book.type == pdfBookType;

  bool get _modeLocked => isMangaModeLocked(AppStore.instance.settings, book.bookUrl);

  static String _modeLabel(String m) => switch (m) {
        'scroll' => '上下捲動',
        'ltr' => '滑動（左→右）',
        'rtl' => '滑動（右→左）',
        'curl' => '仿真（左→右）',
        'curl_rtl' => '仿真（右→左）',
        _ => '上下捲動',
      };

  /// 翻頁方式（捲動／滑動／仿真）與方向（左→右／右→左）組合成 mangaMode。
  /// 若本書已固定翻頁模式，切換只更新本書固定值，不影響其他漫畫；否則更新全域預設。
  void _setMode(String style, bool rtl) {
    final m = switch (style) { 'scroll' => 'scroll', 'curl' => rtl ? 'curl_rtl' : 'curl', _ => rtl ? 'rtl' : 'ltr' };
    if (_modeLocked) {
      final map = Map<String, dynamic>.from(AppStore.instance.get<Map?>('mangaBookModes') ?? const {});
      map[book.bookUrl] = m;
      AppStore.instance.set('mangaBookModes', map);
    } else {
      AppStore.instance.set('mangaMode', m);
    }
    _applyModeTransition(style);
  }

  /// 切換本書翻頁模式的固定狀態（固定時記住目前模式＋方向；取消固定時改回跟隨全域模式）
  Future<void> _toggleModeLock() async {
    final store = AppStore.instance;
    final map = Map<String, dynamic>.from(store.get<Map?>('mangaBookModes') ?? const {});
    if (_modeLocked) {
      final prevMode = _mode;
      map.remove(book.bookUrl);
      await store.set('mangaBookModes', map);
      final nextMode = _mode;
      if (nextMode != prevMode) {
        _applyModeTransition(nextMode == 'scroll' ? 'scroll' : (nextMode.startsWith('curl') ? 'curl' : 'slide'));
      } else if (mounted) {
        setState(() {});
      }
      if (mounted) toast(context, tr('已取消固定，改為跟隨全域翻頁模式'));
    } else {
      final cur = _mode;
      map[book.bookUrl] = cur;
      await store.set('mangaBookModes', map);
      if (mounted) {
        setState(() {});
        toast(context, tr('已為本書固定「${_modeLabel(cur)}」'));
      }
    }
  }

  void _applyModeTransition(String style) {
    final targetCh = _current;
    final targetPage = _currentPage;
    if (_autoScroll) _toggleAutoScroll();
    _pc?.dispose();
    _pc = null;
    _curlGen++;
    if (style == 'scroll') {
      _scrollRestoring = true;
      _scrollAt = (targetCh, targetPage);
      setState(() {});
      _scrollToPage(targetCh, targetPage);
    } else {
      final flat = _flat;
      final idx = flat.indexWhere((e) => e.$1 == targetCh && e.$2 == targetPage);
      if (idx >= 0) _flatIndex = idx;
      setState(() {});
    }
  }

  /// 上下捲動模式跳到指定話數與頁碼（用於初次恢復進度或從翻頁模式切回上下捲動）
  void _scrollToPage(int ch, int page) {
    _scrollRestoring = true;
    _scrollAt = (ch, page);
    var beforeImgs = 0;
    var beforeHeaders = 1;
    for (final seg in _segments) {
      if (seg.chapter == ch) {
        beforeImgs += page.clamp(0, seg.images.length);
        break;
      }
      beforeImgs += seg.images.length;
      beforeHeaders++;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) {
        _scrollRestoring = false;
        return;
      }
      final est = beforeHeaders * 44.0 + beforeImgs * MediaQuery.of(context).size.width * 1.42;
      _scroll.jumpTo(est.clamp(0.0, _scroll.position.maxScrollExtent));
      void align(int retries) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_scroll.hasClients) {
            _scrollRestoring = false;
            return;
          }
          final ctx = _itemKeys[(ch, page)]?.currentContext;
          if (ctx != null) {
            Scrollable.ensureVisible(ctx, alignment: 0.0, duration: Duration.zero);
            _scrollRestoring = false;
            return;
          }
          if (retries > 0) {
            // 若圖片實際高度與估計差距較大，依目前已顯示的頁碼往目標方向微調
            (int, int)? vis;
            for (final e in _itemKeys.entries) {
              final box = e.value.currentContext?.findRenderObject();
              if (box is RenderBox && box.attached) {
                vis = e.key;
                break;
              }
            }
            if (vis != null) {
              final delta = (ch != vis.$1 ? (ch - vis.$1) * 5 : page - vis.$2);
              final step = delta * MediaQuery.of(context).size.height * 0.6;
              _scroll.jumpTo((_scroll.offset + step).clamp(0.0, _scroll.position.maxScrollExtent));
              align(retries - 1);
              return;
            }
          }
          _scrollRestoring = false;
        });
      }

      align(3);
    });
  }

  /// 圖片還沒載好：佔一個畫面高的位置，中間是下載進度圈（同 Aidoku）
  Widget _placeholder(ImageChunkEvent? p, double? height) {
    final total = p?.expectedTotalBytes ?? 0;
    final v = total > 0 ? (p!.cumulativeBytesLoaded / total).clamp(0.0, 1.0) : null;
    final ring = SizedBox(
      width: 34,
      height: 34,
      child: CircularProgressIndicator(
        value: p == null ? 0 : v,
        strokeWidth: 3,
        backgroundColor: _fg.withValues(alpha: 0.12),
        color: Theme.of(context).colorScheme.primary,
      ),
    );
    return height == null ? Center(child: ring) : SizedBox(height: height, child: Center(child: ring));
  }

  /// 上下捲動模式：記住每張圖的位置，算出現在看到第幾張
  final _itemKeys = <(int, int), GlobalKey>{};
  (int, int)? _scrollAt;

  GlobalKey _itemKey(int ch, int i) => _itemKeys.putIfAbsent((ch, i), GlobalKey.new);

  void _trackScroll() {
    if (_restorePage != null || _scrollRestoring) return;
    final mid = MediaQuery.of(context).size.height * 0.5;
    (int, int)? best;
    for (final e in _itemKeys.entries) {
      final box = e.value.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.attached) continue;
      final top = box.localToGlobal(Offset.zero).dy;
      if (top <= mid && top + box.size.height > mid) {
        best = e.key;
        break;
      }
    }
    if (best != null && best != _scrollAt) {
      setState(() => _scrollAt = best);
      _setCurrent(best.$1, page: best.$2);
    }
  }

  Widget _counter(String chapter, int n, int total) => Positioned(
        left: 14,
        bottom: MediaQuery.of(context).padding.bottom + 8,
        child: IgnorePointer(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(color: _bg.withValues(alpha: 0.72), borderRadius: BorderRadius.circular(10)),
            child: Text('$chapter：$n/$total', style: TextStyle(color: _fg.withValues(alpha: 0.85), fontSize: 13)),
          ),
        ),
      );

  /// 背景跟著 App 的日夜：白天淺色、夜間黑色
  bool get _light => Theme.of(context).brightness == Brightness.light;
  Color get _bg => _light ? Theme.of(context).colorScheme.surface : Colors.black;
  Color get _fg => _light ? Theme.of(context).colorScheme.onSurface : Colors.white;
  Color get _dim => _fg.withValues(alpha: 0.5);

  /// 換話：auto 讀到底自動接下一話；manual 要手動點「下一話」
  bool get _autoNext => AppStore.instance.getS('mangaChapterMode') != 'manual';
  double get _autoSpeed => AppStore.instance.get<double?>('mangaAutoSpeed') ?? 80;

  Book get book => _book;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    ReadingStats.instance.start(book);
    _volKeys.start();
    if (widget.index == book.durChapterIndex && book.durChapterPos > 0) {
      _restorePage = book.durChapterPos;
      _currentPage = book.durChapterPos;
    }
    _append(widget.index);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive || state == AppLifecycleState.paused) {
      _saveProgressNow();
    }
  }

  void _saveProgressNow() {
    if (_segments.isEmpty || _current < 0 || _current >= _chapters.length) return;
    book.durChapterIndex = _current;
    book.durChapterTitle = _chapters[_current].title;
    book.durChapterPos = _currentPage;
    book.totalChapters = _chapters.length;
    AppStore.instance.saveProgress(book);
  }

  Future<void> _toggleShelf(bool inShelf) async {
    final store = AppStore.instance;
    if (!inShelf) {
      removedInReader.remove(book.bookUrl);
      book.lastReadTime = DateTime.now().millisecondsSinceEpoch;
      await store.addToShelf(book);
      if (mounted) toast(context, '已加入書架');
      return;
    }
    if (book.origin == 'local') {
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
    removedInReader.add(book.bookUrl);
    await store.removeFromShelf(book);
    if (mounted) toast(context, '已移出書架');
  }

  Future<void> _changeSource() async {
    setState(() => _menu = false);
    final picked = await showChangeSource(context, book);
    if (picked == null || !mounted) return;
    setState(() => _loading = true);
    try {
      final oldUrl = book.bookUrl;
      final (neu, toc) = await switchSource(book, picked);
      if (!mounted) return;
      if (oldUrl != neu.bookUrl && isMangaModeLocked(AppStore.instance.settings, oldUrl)) {
        final map = Map<String, dynamic>.from(AppStore.instance.get<Map?>('mangaBookModes') ?? const {});
        map[neu.bookUrl] = map[oldUrl];
        await AppStore.instance.set('mangaBookModes', map);
      }
      _book = neu;
      _chapters = toc;
      _imgHeaders.clear();
      _process.clear();
      _curlReady.clear();
      _loading = false;
      _jump(neu.durChapterIndex);
      toast(context, '已換到 ${neu.originName}');
    } catch (e) {
      if (mounted) {
        setState(() => _loading = false);
        toast(context, '換源失敗：${friendlyError(e)}');
      }
    }
  }

  void _toggleAutoScroll() {
    if (_autoScroll) {
      _ticker?.stop();
      setState(() => _autoScroll = false);
      return;
    }
    _ticker ??= Ticker((elapsed) {
      final dt = (elapsed - _lastTick).inMicroseconds / 1e6;
      _lastTick = elapsed;
      if (!_scroll.hasClients || dt <= 0 || dt > 0.5) return;
      final p = _scroll.position;
      final to = (p.pixels + _autoSpeed * dt).clamp(0.0, p.maxScrollExtent);
      if (to >= p.maxScrollExtent && !_loading && (!_autoNext || _segments.isEmpty || _segments.last.chapter + 1 >= _chapters.length)) {
        // 到底了：停下來
        _ticker?.stop();
        if (mounted) setState(() => _autoScroll = false);
        return;
      }
      _scroll.jumpTo(to);
    });
    _lastTick = Duration.zero;
    _ticker!.start();
    setState(() {
      _autoScroll = true;
      _menu = false;
    });
  }

  @override
  void dispose() {
    MangaTranslationService.instance.cancelChapter();
    LocalMangaModels.instance.unloadOcr();
    LocalMangaModels.instance.unloadLlm();
    WidgetsBinding.instance.removeObserver(this);
    _saveProgressNow();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    ReadingStats.instance.stop();
    _volKeys.stop();
    _ticker?.dispose();
    _scroll.dispose();
    _pc?.dispose();
    super.dispose();
  }

  /// scroll：上下捲動；ltr：左→右翻頁；rtl：右→左翻頁（日漫）；若本書有固定模式優先採用
  String get _mode => resolveMangaMode(AppStore.instance.settings, book.bookUrl);

  /// 所有已載入圖片攤平成一串（翻頁模式用）
  List<(int, int, String)> get _flat => [
        for (final seg in _segments)
          for (var i = 0; i < seg.images.length; i++) (seg.chapter, i, seg.images[i]),
      ];

  late final _volKeys = VolumeKeyPager(_turn);

  void _turn(int dir) {
    if (_isCurl) {
      dir > 0 ? _curlKey.currentState?.next() : _curlKey.currentState?.previous();
      return;
    }
    final pc = _pc;
    if ((pc == null || !pc.hasClients) && _scroll.hasClients) {
      // 捲動模式：捲一個畫面
      final p = _scroll.position;
      final to = (p.pixels + dir * p.viewportDimension * 0.85).clamp(p.minScrollExtent, p.maxScrollExtent);
      _scroll.animateTo(to, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
      return;
    }
    if (pc == null || !pc.hasClients) return;
    pc.animateToPage((pc.page ?? 0).round() + dir, duration: const Duration(milliseconds: 220), curve: Curves.easeOut);
  }

  /// 點擊翻閱區（漫畫翻頁模式自己一組設定；上下捲動不用）；右→左時左右兩側的上一頁、下一頁對調
  void _onTap(TapUpDetails d, bool rtl) {
    if (_menu) {
      setState(() => _menu = false);
      return;
    }
    final size = MediaQuery.of(context).size;
    var a = TapZones.load(mangaTapZonesKey).actionAt(d.globalPosition.dx, d.globalPosition.dy, size);
    if (rtl && (a == 'prev' || a == 'next')) a = a == 'prev' ? 'next' : 'prev';
    switch (a) {
      case 'prev':
        _turn(-1);
      case 'next':
        _turn(1);
      case 'menu':
        setState(() => _menu = true);
    }
  }

  void _openTapZones() {
    setState(() => _menu = false);
    Navigator.push(
        context,
        MaterialPageRoute(
            fullscreenDialog: true,
            builder: (_) => TapZonePage(bg: _bg, fg: _fg, storeKey: mangaTapZonesKey)));
  }

  /// 個別圖片的請求標頭（Aidoku 書源會指定）
  final _imgHeaders = <String, Map<String, String>>{};

  Future<List<String>> _images(int i) async {
    if (_isPdf) {
      final path = await LocalBook.pdfPath(book);
      if (!File(path).existsSync()) throw Exception('PDF 檔案不見了，請重新匯入');
      final count = await PdfRenderService.pageCount(path);
      if (count <= 0) throw Exception('PDF 沒有可顯示的頁面');
      return [for (var p = 0; p < count; p++) PdfPageImage.buildUrl(path, p)];
    }
    final ch = _chapters[i];
    var raw = await BookCache.getContent(book, ch);
    if (raw == null && book.origin.startsWith(aidokuOriginPrefix)) {
      raw = await AidokuManager.instance.pages(book, ch);
      BookCache.putContent(book, ch, raw);
    }
    if (raw == null) {
      final source = AppStore.instance.sourceOf(book.origin);
      if (source == null) throw Exception('找不到書源');
      final next = i + 1 < _chapters.length ? _chapters[i + 1].url : null;
      raw = await WebBook(source).getContentRaw(ch, book: book, nextChapterUrl: next);
      BookCache.putContent(book, ch, raw);
    }
    final out = <String>[];
    for (final line in raw.split('\n')) {
      final parts = line.trim().split('\t');
      if (!parts.first.startsWith('http') && !parts.first.startsWith('localfile:') && !parts.first.startsWith('file://')) continue;
      out.add(parts.first);
      if (book.origin.startsWith(aidokuOriginPrefix)) _imgHeaders.putIfAbsent(parts.first, () => {});
      if (parts.length > 1) {
        try {
          _imgHeaders[parts.first] = Map<String, String>.from(jsonDecode(parts[1]) as Map);
        } catch (_) {}
      }
      final mark = parts.length > 2 ? parseProcessMark(parts[2]) : null;
      if (mark != null) _process[parts.first] = mark.$1;
    }
    return out;
  }

  Future<void> _append(int i) async {
    if (_loading || i >= _chapters.length) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final imgs = await _images(i);
      if (!mounted) return;
      int? restored;
      if (_segments.isEmpty && _restorePage != null && imgs.isNotEmpty) {
        restored = _restorePage!.clamp(0, imgs.length - 1);
        _restorePage = null;
      }
      setState(() {
        _segments.add(_Segment(i, imgs));
        if (restored != null) {
          _flatIndex = restored;
          _currentPage = restored;
          if (_mode == 'scroll') {
            _scrollAt = (i, restored);
          } else {
            _pc?.dispose();
            _pc = null;
            _curlGen++;
          }
        }
      });
      if (restored != null && _mode == 'scroll' && restored > 0) {
        _scrollToPage(i, restored);
      }
      _setCurrent(i, page: restored ?? (_segments.length == 1 ? 0 : null));
    } on AidokuTextChapter catch (e) {
      // 小說書源：存好這章的正文，換成小說閱讀器
      await BookCache.putContent(book, _chapters[i], e.text);
      if (!mounted) return;
      if (AppStore.instance.inShelf(book)) AppStore.instance.saveShelf();
      Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => ReaderPage(book: book, chapters: _chapters, index: i)));
      return;
    } catch (e) {
      _error = friendlyError(e);
      _errorObj = e;
    }
    if (mounted) setState(() => _loading = false);
  }

  void _jump(int i) {
    _restorePage = null;
    _currentPage = 0;
    book.durChapterPos = 0;
    _segments.clear();
    _itemKeys.clear();
    _scrollAt = null;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _flatIndex = 0;
    if (_pc?.hasClients == true) _pc!.jumpToPage(0);
    _curlGen++;
    _append(i);
  }

  void _jumpPdfPage(int page) {
    if (_segments.isEmpty) return;
    final total = _segments.first.images.length;
    if (total == 0) return;
    final target = page.clamp(0, total - 1);
    _setCurrent(0, page: target);
    if (_mode == 'scroll') {
      _scrollToPage(0, target);
    } else {
      _flatIndex = target;
      final spread = target ~/ _sp;
      if (_isCurl) {
        _curlGen++;
      } else if (_pc?.hasClients == true) {
        _pc!.jumpToPage(spread);
      }
      setState(() {});
    }
  }

  /// 手動換話模式的「下一話」按鈕
  Widget _nextChapterButton() {
    final next = _segments.isEmpty ? _current : _segments.last.chapter + 1;
    if (next >= _chapters.length) {
      return Text('已經是最後一話', style: TextStyle(color: _dim));
    }
    return Column(mainAxisSize: MainAxisSize.min, children: [
      Text('本話完', style: TextStyle(color: _dim)),
      const SizedBox(height: 12),
      FilledButton.icon(
        onPressed: () => _jump(next),
        icon: const Icon(Icons.skip_next),
        label: Text('下一話：${_chapters[next].title}', maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
    ]);
  }

  void _toggleTranslate() {
    setState(() {
      _translateOn = !_translateOn;
      if (_translateOn) _showTranslated = true;
    });
    _curlGen++;
    if (_translateOn) {
      toast(context, '已開啟即時翻譯（${MangaTranslateConfig.summaryLabel()}）');
      _preloadTranslations(_current, _currentPage, {...?AppStore.instance.sourceOf(book.origin)?.headers});
    } else {
      MangaTranslationService.instance.cancelChapter();
    }
  }

  void _toggleShowTranslated() {
    setState(() => _showTranslated = !_showTranslated);
    _curlGen++;
  }

  void _preloadTranslations(int ch, int page, Map<String, String> headers) {
    if (!_translateOn || !MangaTranslateConfig.autoPreload) return;
    final seg = _segments.where((s) => s.chapter == ch).firstOrNull;
    if (seg == null) return;
    final svc = MangaTranslationService.instance;
    for (final p in [page + 1, page + 2]) {
      if (p >= 0 && p < seg.images.length) {
        final url = seg.images[p];
        if (svc.peek(book.bookUrl, url) == null && !svc.isTranslating(book.bookUrl, url)) {
          final prov = _provider(url, _imgHeaders[url] ?? {...headers, 'Referer': _chapters[ch].url});
          svc.translatePage(bookUrl: book.bookUrl, pageUrl: url, provider: prov).catchError(
              (_) => const MangaPageTranslation(regions: [], targetLang: '', engine: '', timestamp: 0));
        }
      }
    }
  }

  void _translateCurrentChapter(Map<String, String> headers) {
    final svc = MangaTranslationService.instance;
    if (svc.chapterProgress.value != null) {
      svc.cancelChapter();
      toast(context, '已停止整話翻譯');
      return;
    }
    final seg = _segments.where((s) => s.chapter == _current).firstOrNull;
    if (seg == null || seg.images.isEmpty) return;
    if (!_translateOn) setState(() => _translateOn = true);
    setState(() => _showTranslated = true);
    final pages = [
      for (final url in seg.images)
        (url, _provider(url, _imgHeaders[url] ?? {...headers, 'Referer': _chapters[_current].url})),
    ];
    svc.translateChapter(bookUrl: book.bookUrl, pages: pages);
  }

  void _setCurrent(int i, {int? page}) {
    if (_restorePage != null || _scrollRestoring || i < 0 || i >= _chapters.length) return;
    final nextPage = page ?? (i != _current ? 0 : _currentPage);
    if (i == _current && nextPage == _currentPage && book.durChapterTitle.isNotEmpty) return;
    if (i == _current + 1) ReadingStats.instance.chapter();
    _current = i;
    _currentPage = nextPage;
    book.durChapterIndex = i;
    book.durChapterTitle = _isPdf ? '第 ${nextPage + 1} 頁' : _chapters[i].title;
    book.durChapterPos = nextPage;
    book.totalChapters = _chapters.length;
    AppStore.instance.saveProgress(book);
    if (_translateOn) {
      _preloadTranslations(i, nextPage, {...?AppStore.instance.sourceOf(book.origin)?.headers});
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final headers = {...?AppStore.instance.sourceOf(book.origin)?.headers};
    return Scaffold(
      backgroundColor: _bg,
      body: Stack(children: [
        if (_mode != 'scroll') _pagedView(headers) else GestureDetector(
          onTap: () {
            if (_autoScroll) {
              _toggleAutoScroll();
              return;
            }
            setState(() => _menu = !_menu);
          },
          child: NotificationListener<ScrollNotification>(
            onNotification: (n) {
              _trackScroll();
              // 捲動模式：每捲過一個畫面高度算一頁
              if ((n.metrics.pixels - _pageMark).abs() >= n.metrics.viewportDimension) {
                _pageMark = n.metrics.pixels;
                ReadingStats.instance.page();
              }
              if (_autoNext && n.metrics.pixels > n.metrics.maxScrollExtent - 1500 && _segments.isNotEmpty) {
                _append(_segments.last.chapter + 1);
              }
              return false;
            },
            child: CustomScrollView(controller: _scroll, cacheExtent: 2500, slivers: [
              for (final seg in _segments) ...[
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(_chapters[seg.chapter].title,
                        textAlign: TextAlign.center, style: TextStyle(color: _dim)),
                  ),
                ),
                SliverList.builder(
                  itemCount: seg.images.length,
                  itemBuilder: (_, i) {
                    if (i == 0) WidgetsBinding.instance.addPostFrameCallback((_) => _setCurrent(seg.chapter));
                    final h = MediaQuery.of(context).size.width * 1.42;
                    final url = seg.images[i];
                    final prov = _provider(url, _imgHeaders[url] ?? {...headers, 'Referer': _chapters[seg.chapter].url});
                    return KeyedSubtree(
                      key: _itemKey(seg.chapter, i),
                      child: TranslatedMangaOverlay(
                        bookUrl: book.bookUrl,
                        pageUrl: url,
                        provider: prov,
                        enabled: _translateOn,
                        showTranslated: _showTranslated,
                        fit: BoxFit.fitWidth,
                        child: Image(
                          image: prov,
                          fit: BoxFit.fitWidth,
                          width: double.infinity,
                          frameBuilder: (_, child, frame, sync) => frame == null && !sync ? _placeholder(null, h) : child,
                          loadingBuilder: (_, child, p) => p == null ? child : _placeholder(p, h),
                          errorBuilder: (_, __, ___) => SizedBox(
                            height: 200,
                            child: Center(child: Text(tr('圖片載入失敗 ${i + 1}'), style: TextStyle(color: _dim))),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ],
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: Center(
                    child: _loading
                        ? CircularProgressIndicator(color: _dim)
                        : _error != null
                            ? Column(children: [
                                Text(_error!, textAlign: TextAlign.center, style: TextStyle(color: _dim)),
                                const SizedBox(height: 12),
                                AidokuErrorAction(
                                    error: _errorObj, retry: () => _append(_segments.isEmpty ? _current : _segments.last.chapter + 1)),
                              ])
                            : !_autoNext && _segments.isNotEmpty
                                ? _nextChapterButton()
                                : Text(_segments.isNotEmpty && _segments.last.chapter + 1 >= _chapters.length ? '已經是最後一話' : '',
                                    style: TextStyle(color: _dim)),
                  ),
                ),
              ),
            ]),
          ),
        ),
        if (_mode == 'scroll') _scrollCounter(),
        // 開啟即時翻譯時，右下角提供極簡「譯／原」秒切膠囊（不擋畫面、點一下看原文）
        if (_translateOn && !_menu)
          Positioned(
            right: 14,
            bottom: MediaQuery.of(context).padding.bottom + 8,
            child: GestureDetector(
              onTap: _toggleShowTranslated,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: (_showTranslated ? cs.primary : Colors.black).withValues(alpha: 0.72),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  tr(_showTranslated ? '譯文' : '原文'),
                  style: const TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.w600),
                ),
              ),
            ),
          ),
        if (_menu)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: Material(
              color: cs.surfaceContainerLow,
              child: SafeArea(
                bottom: false,
                child: Row(children: [
                  const BackButton(),
                  Expanded(
                    child: Text(
                      _isPdf ? book.name : '${book.name} · ${_chapters[_current].title}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (!_isPdf) ...[
                    ListenableBuilder(
                      listenable: AppStore.instance,
                      builder: (_, __) {
                        final inShelf = AppStore.instance.inShelf(book);
                        return IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: inShelf ? '移出書架' : '加入書架',
                          icon: Icon(inShelf ? Icons.library_add_check : Icons.library_add_outlined, color: inShelf ? cs.primary : null),
                          onPressed: () => _toggleShelf(inShelf),
                        );
                      },
                    ),
                    ValueListenableBuilder(
                      valueListenable: CacheDownloader.instance.progress,
                      builder: (_, p, __) {
                        final v = p[book.bookUrl];
                        return IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: v == null ? '下載章節' : '下載中 ${v.$1}/${v.$2}',
                          icon: v == null
                              ? const Icon(Icons.download_outlined)
                              : SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(strokeWidth: 2.5, value: v.$2 == 0 ? null : v.$1 / v.$2)),
                          onPressed: () => showDownloadSheet(context, book, _chapters, from: _current),
                        );
                      },
                    ),
                  ],
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: tr(_translateOn ? '關閉即時翻譯' : '即時翻譯'),
                    icon: Icon(Icons.translate, color: _translateOn ? cs.primary : null),
                    onPressed: _toggleTranslate,
                  ),
                  if (_isPdf)
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: tr('切換為文件模式'),
                      icon: const Icon(Icons.picture_as_pdf_outlined),
                      onPressed: () async {
                        await PdfModeStore.setMangaMode(book.bookUrl, false);
                        if (!Platform.isAndroid) book.durChapterPos = 0;
                        if (!context.mounted) return;
                        Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => PdfPage(book: book)));
                      },
                    )
                  else
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: tr('換源'),
                      icon: const Icon(Icons.swap_horiz),
                      onPressed: _changeSource,
                    ),
                ]),
              ),
            ),
          ),
        if (_menu)
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            child: Material(
              color: cs.surfaceContainerLow,
              child: SafeArea(
                top: false,
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 8, 0),
                  child: Row(children: [
                    Text(tr('翻譯')),
                    const SizedBox(width: 10),
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(children: [
                          FilterChip(
                            label: Text(tr(_translateOn ? '已開啟' : '即時翻譯')),
                            selected: _translateOn,
                            onSelected: (_) => _toggleTranslate(),
                          ),
                          if (_translateOn) ...[
                            const SizedBox(width: 8),
                            ActionChip(
                              label: Text(tr(_showTranslated ? '看原文' : '看譯文')),
                              onPressed: _toggleShowTranslated,
                            ),
                            const SizedBox(width: 8),
                            ValueListenableBuilder<(int, int)?>(
                              valueListenable: MangaTranslationService.instance.chapterProgress,
                              builder: (_, prog, __) => ActionChip(
                                label: Text(prog == null ? tr('翻譯本話') : '${prog.$1}/${prog.$2}'),
                                onPressed: () => _translateCurrentChapter(headers),
                              ),
                            ),
                          ],
                        ]),
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: tr('漫畫翻譯設定'),
                      icon: const Icon(Icons.tune, size: 20),
                      onPressed: () async {
                        await Navigator.push(
                          context,
                          MaterialPageRoute(builder: (_) => MangaTranslateSettingsPage(bookUrl: book.bookUrl, bookName: book.name)),
                        );
                        if (mounted) setState(() => _curlGen++);
                      },
                    ),
                  ]),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 8, 0),
                  child: Row(children: [
                    Text(tr('翻頁')),
                    const SizedBox(width: 10),
                    Expanded(
                      child: SegmentedButton<String>(
                        showSelectedIcon: false,
                        segments: [
                          ButtonSegment(value: 'scroll', label: Text(tr('上下捲動'))),
                          ButtonSegment(value: 'slide', label: Text(tr('滑動'))),
                          ButtonSegment(value: 'curl', label: Text(tr('仿真'))),
                        ],
                        selected: {_mode == 'scroll' ? 'scroll' : (_isCurl ? 'curl' : 'slide')},
                        onSelectionChanged: (v) => _setMode(v.first, _isRtl),
                      ),
                    ),
                    const SizedBox(width: 4),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: tr(_modeLocked ? '已固定本書翻頁模式（點一下取消）' : '固定本書翻頁模式'),
                      icon: Icon(
                        _modeLocked ? Icons.lock : Icons.lock_open_outlined,
                        size: 20,
                        color: _modeLocked ? cs.primary : cs.onSurfaceVariant,
                      ),
                      onPressed: _toggleModeLock,
                    ),
                  ]),
                ),
                if (_mode != 'scroll')
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                    child: Row(children: [
                      const Text('方向'),
                      const SizedBox(width: 12),
                      Expanded(
                        child: SegmentedButton<bool>(
                          showSelectedIcon: false,
                          segments: const [
                            ButtonSegment(value: false, label: Text('左→右'), icon: Icon(Icons.arrow_forward)),
                            ButtonSegment(value: true, label: Text('右→左（日漫）'), icon: Icon(Icons.arrow_back)),
                          ],
                          selected: {_isRtl},
                          onSelectionChanged: (v) => _setMode(_isCurl ? 'curl' : 'slide', v.first),
                        ),
                      ),
                    ]),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
                  child: Row(children: [
                    Expanded(
                      child: SwitchListTile(
                        dense: true,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                        title: const Text('音量鍵翻頁'),
                        value: AppStore.instance.getB('volumeKeyTurn'),
                        onChanged: (v) async {
                          await AppStore.instance.set('volumeKeyTurn', v);
                          v ? await _volKeys.start() : await _volKeys.stop();
                          if (mounted) setState(() {});
                        },
                      ),
                    ),
                    if (_wide && _mode != 'scroll')
                      Expanded(
                        child: SwitchListTile(
                          dense: true,
                          contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                          title: const Text('橫放雙頁'),
                          value: _spreadOn,
                          onChanged: (v) {
                            AppStore.instance.set('mangaSpread', v);
                            setState(() {});
                          },
                        ),
                      ),
                    if (_mode != 'scroll')
                    TextButton.icon(
                      onPressed: _openTapZones,
                      icon: const Icon(Icons.touch_app_outlined, size: 18),
                      label: const Text('點擊翻閱區'),
                    ),
                  ]),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                  child: Row(children: [
                    const Text('換話'),
                    const SizedBox(width: 12),
                    Expanded(
                      child: SegmentedButton<String>(
                        showSelectedIcon: false,
                        segments: const [
                          ButtonSegment(value: 'auto', label: Text('自動接續')),
                          ButtonSegment(value: 'manual', label: Text('手動點下一話')),
                        ],
                        selected: {_autoNext ? 'auto' : 'manual'},
                        onSelectionChanged: (v) {
                          AppStore.instance.set('mangaChapterMode', v.first);
                          setState(() {});
                        },
                      ),
                    ),
                  ]),
                ),
                if (_mode == 'scroll')
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 4, 12, 0),
                    child: Row(children: [
                      TextButton.icon(
                        onPressed: _toggleAutoScroll,
                        icon: Icon(_autoScroll ? Icons.pause : Icons.play_arrow),
                        label: const Text('自動捲動'),
                      ),
                      const Icon(Icons.slow_motion_video, size: 18),
                      Expanded(
                        child: Slider(
                          value: _autoSpeed.clamp(20, 400),
                          min: 20,
                          max: 400,
                          label: '${_autoSpeed.round()}',
                          onChanged: (v) => setState(() => AppStore.instance.set('mangaAutoSpeed', v)),
                        ),
                      ),
                      const Icon(Icons.speed, size: 18),
                    ]),
                  ),
                if (_isPdf && _segments.isNotEmpty)
                  Row(children: [
                    TextButton(
                      onPressed: _currentPage > 0 ? () => _jumpPdfPage(_currentPage - 1) : null,
                      child: Text(tr('上一頁')),
                    ),
                    Expanded(
                      child: Slider(
                        value: _currentPage.toDouble().clamp(0, (_segments.first.images.length - 1).clamp(0, 1 << 30).toDouble()),
                        max: (_segments.first.images.length - 1).clamp(1, 1 << 30).toDouble(),
                        onChanged: (v) => setState(() => _currentPage = v.round()),
                        onChangeEnd: (v) => _jumpPdfPage(v.round()),
                      ),
                    ),
                    TextButton(
                      onPressed: _currentPage + 1 < _segments.first.images.length ? () => _jumpPdfPage(_currentPage + 1) : null,
                      child: Text(tr('下一頁')),
                    ),
                  ])
                else
                  Row(children: [
                    TextButton(onPressed: _current > 0 ? () => _jump(_current - 1) : null, child: const Text('上一話')),
                    Expanded(
                      child: Slider(
                        value: _current.toDouble().clamp(0, (_chapters.length - 1).clamp(0, 1 << 30).toDouble()),
                        max: (_chapters.length - 1).clamp(0, 1 << 30).toDouble(),
                        onChanged: (v) => setState(() => _current = v.round()),
                        onChangeEnd: (v) => _jump(v.round()),
                      ),
                    ),
                    TextButton(
                      onPressed: _current + 1 < _chapters.length ? () => _jump(_current + 1) : null,
                      child: const Text('下一話'),
                    ),
                  ]),
                ]),
              ),
            ),
          ),
      ]),
    );
  }

  /// 網路圖片或本機漫畫（MOBI／AZW3／EPUB 匯入的）的圖片
  /// 要交給書源重組的圖片（網址 → 頁面 context）
  final _process = <String, Map<String, String>?>{};

  ImageProvider _provider(String url, Map<String, String> headers) {
    final pdfRef = PdfPageImage.parseUrl(url);
    if (pdfRef != null) return PdfPageImage(pdfRef.$1, pdfRef.$2);
    if (url.startsWith('localfile:')) return FileImage(File(BookCache.localFile(book, url.substring(10)) ?? ''));
    if (url.startsWith('file://')) return FileImage(File(Uri.parse(url).toFilePath()));
    if (_process.containsKey(url) && book.origin.startsWith(aidokuOriginPrefix)) {
      return AidokuProcessedImage(book.origin.substring(aidokuOriginPrefix.length), url, headers, _process[url]);
    }
    if (book.origin.startsWith(aidokuOriginPrefix)) {
      // 書源已經給好標頭了（get_image_request），用系統網路層下載
      return AidokuNetImage(book.origin.substring(aidokuOriginPrefix.length), url, headers: headers, askSource: false);
    }
    return NetworkImage(url, headers: headers);
  }

  Widget _pageImage(int ch, int index, String url, Map<String, String> headers, {bool zoom = true, Alignment align = Alignment.center}) {
    final prov = _provider(url, _imgHeaders[url] ?? {...headers, 'Referer': _chapters[ch].url});
    final img = TranslatedMangaOverlay(
      bookUrl: book.bookUrl,
      pageUrl: url,
      provider: prov,
      enabled: _translateOn,
      showTranslated: _showTranslated,
      fit: BoxFit.contain,
      onReady: _isCurl ? () => _curlKey.currentState?.invalidate(index ~/ _sp) : null,
      child: Image(
        image: prov,
        fit: BoxFit.contain,
        frameBuilder: (_, child, frame, sync) {
          // 仿真翻頁要等圖片出來再截圖
          if (frame != null && _isCurl && _curlReady.add(url)) {
            WidgetsBinding.instance.addPostFrameCallback((_) => _curlKey.currentState?.invalidate(index ~/ _sp));
          }
          return frame == null && !sync ? _placeholder(null, null) : child;
        },
        loadingBuilder: (_, child, p) => p == null ? child : _placeholder(p, null),
        errorBuilder: (_, __, ___) => Center(child: Text(tr('圖片載入失敗'), style: TextStyle(color: _dim))),
      ),
    );
    final page = ColoredBox(color: _bg, child: Align(alignment: align, child: img));
    return zoom ? InteractiveViewer(maxScale: 3, child: page) : page;
  }

  /// iPad 橫放：翻頁模式一次顯示兩張（可在選單關掉）
  bool get _wide {
    final size = MediaQuery.of(context).size;
    return size.width >= 700 && size.width > size.height * 1.05;
  }

  bool get _spreadOn => AppStore.instance.get<bool?>('mangaSpread') ?? true;
  int get _sp => _mode != 'scroll' && _wide && _spreadOn ? 2 : 1;
  int _lastSp = 1;

  /// 一個畫面（並排時兩張；右→左時第一張放右邊）
  Widget _spreadAt(int k, List<(int, int, String)> flat, Map<String, String> headers, {required bool zoom}) {
    final sp = _sp;
    final a = k * sp;
    if (a >= flat.length) return _endPage();
    if (sp == 1) {
      final (ch, _, url) = flat[a];
      return _pageImage(ch, a, url, headers, zoom: zoom);
    }
    Widget one(int i, Alignment align) {
      if (i >= flat.length) return ColoredBox(color: _bg);
      final (ch, _, url) = flat[i];
      return _pageImage(ch, i, url, headers, zoom: false, align: align);
    }
    final rtl = _isRtl;
    final row = Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Expanded(child: one(rtl ? a + 1 : a, Alignment.centerRight)),
      Expanded(child: one(rtl ? a : a + 1, Alignment.centerLeft)),
    ]);
    return zoom ? InteractiveViewer(maxScale: 3, child: row) : row;
  }

  void _onPaged(int i, List<(int, int, String)> flat, Map<String, String> headers) {
    if (i != _flatIndex) ReadingStats.instance.page();
    _flatIndex = i;
    if (i < flat.length) _setCurrent(flat[i].$1, page: flat[i].$2);
    if (_autoNext && i >= flat.length - 3 && flat.isNotEmpty) _append(flat.last.$1 + 1);
    // 預先載入後面兩張
    for (final k in [i + 1, i + 2]) {
      if (k < flat.length) {
        final (ch, _, url) = flat[k];
        precacheImage(_provider(url, _imgHeaders[url] ?? {...headers, 'Referer': _chapters[ch].url}), context)
            .ignore();
      }
    }
    setState(() {});
  }

  Widget _endPage() => ColoredBox(
        color: _bg,
        child: Center(
          child: _loading
              ? CircularProgressIndicator(color: _dim)
              : _error != null
                  ? Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Text(_error!, textAlign: TextAlign.center, style: TextStyle(color: _dim)),
                        const SizedBox(height: 12),
                        AidokuErrorAction(
                            error: _errorObj, retry: () => _append(_segments.isEmpty ? _current : _segments.last.chapter + 1)),
                      ]),
                    )
                  : !_autoNext
                      ? _nextChapterButton()
                      : Text('已經是最後一話', style: TextStyle(color: _dim)),
        ),
      );

  Widget _pagedView(Map<String, String> headers) {
    final flat = _flat;
    final rtl = _isRtl;
    final sp = _sp;
    if (sp != _lastSp) {
      // 轉橫轉直、開關雙頁：重建翻頁器
      _lastSp = sp;
      final old = _pc;
      _pc = null;
      if (old != null) WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
      _curlGen++;
    }
    final count = (flat.length / sp).ceil() + 1;
    void paged(int k) => _onPaged((k * sp).clamp(0, flat.length), flat, headers);
    void onTap(TapUpDetails d) => _onTap(d, rtl);

    if (_isCurl) {
      // 換模式、換話、轉橫直時換一個新的翻頁器（音量鍵、點擊翻頁靠這個 key 找到它）
      if (_curlKeyGen != _curlGen) {
        _curlKeyGen = _curlGen;
        _curlKey = GlobalKey();
      }
      // 右→左：把整個翻頁器左右鏡像，頁面內容再鏡像回來；
      // 這樣捲頁效果、拖曳方向都反過來，圖片仍是正的
      Widget mirror(Widget w) => rtl ? Transform.flip(flipX: true, child: w) : w;
      return GestureDetector(
        onTapUp: onTap,
        child: Stack(children: [
          if (flat.isEmpty)
            _endPage()
          else
            mirror(CurlPager(
              key: _curlKey,
              book: sp == 2,
              initialPage: (_flatIndex ~/ sp).clamp(0, count - 1),
              itemCount: count,
              onPageChanged: paged,
              itemBuilder: (_, k) => mirror(_spreadAt(k, flat, headers, zoom: false)),
            )),
          _pageCounter(flat),
        ]),
      );
    }
    _pc ??= PageController(initialPage: (_flatIndex ~/ sp).clamp(0, flat.isEmpty ? 0 : count - 1));
    return GestureDetector(
      onTapUp: onTap,
      child: Stack(children: [
        PageView.builder(
          controller: _pc,
          reverse: rtl,
          itemCount: count,
          onPageChanged: paged,
          itemBuilder: (_, k) => _spreadAt(k, flat, headers, zoom: true),
        ),
        _pageCounter(flat),
      ]),
    );
  }

  Widget _pageCounter(List<(int, int, String)> flat) {
    if (flat.isEmpty || _flatIndex >= flat.length) return const SizedBox.shrink();
    final (ch, i, _) = flat[_flatIndex];
    final seg = _segments.where((s) => s.chapter == ch).firstOrNull;
    return _counter(_chapters[ch].title, i + 1, seg?.images.length ?? 0);
  }

  /// 上下捲動模式的頁碼
  Widget _scrollCounter() {
    final at = _scrollAt;
    if (at == null || _menu) return const SizedBox.shrink();
    final seg = _segments.where((s) => s.chapter == at.$1).firstOrNull;
    if (seg == null) return const SizedBox.shrink();
    return _counter(_chapters[at.$1].title, at.$2 + 1, seg.images.length);
  }
}
