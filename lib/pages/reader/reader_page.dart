import 'dart:async';
import 'dart:math';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../../engine/web_book.dart';
import '../../models/book.dart';
import '../../services/book_cache.dart';
import '../../services/debug_log.dart';
import '../../services/reading_stats.dart';
import '../../ui/volume_keys.dart';
import '../../store.dart';
import '../../tts/reader_speaker.dart';
import '../tts_voices_page.dart';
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
  static final _mem = <String, String>{};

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

  // 朗讀
  ReaderSpeaker? _tts;
  bool _speaking = false;
  String? _ttsVoice;

  /// 朗讀中的句子在正文的範圍
  (int, int)? _hl;
  static const _hlColor = Color(0x55FFC94D);
  bool _paused = false;
  List<(int, String)> _paras = [];
  int _ttsIndex = 0;
  late final _volKeys = VolumeKeyPager(_turn);
  late final BackgroundAudioKeeper _bgKeeper = BackgroundAudioKeeper.create();
  StreamSubscription<AudioInterruptionEvent>? _interruptionSub;
  bool _interrupted = false;

  // 背景朗讀停住的偵測：回到前景時，如果在背景期間朗讀沒有前進，提示使用者把紀錄傳給開發者
  DateTime _ttsProgressAt = DateTime.now();
  DateTime? _backgroundAt;
  late final AppLifecycleListener _life = AppLifecycleListener(
    onHide: () {
      _backgroundAt = DateTime.now();
      if (_speaking && !_paused) DebugLog.add('閱讀', '切到背景，朗讀中（第 ${_ttsIndex + 1} 句）');
    },
    onShow: () {
      final bg = _backgroundAt;
      _backgroundAt = null;
      if (bg == null || !_speaking || _paused || !mounted) return;
      final away = DateTime.now().difference(bg);
      final stalled = DateTime.now().difference(_ttsProgressAt);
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
    _volKeys.start();
    AudioSession.instance.then((session) {
      if (!mounted) return;
      _interruptionSub = session.interruptionEventStream.listen(_onAudioInterruption);
    }).catchError((_) {});
    _open(_ci, pos: _ci == _book.durChapterIndex ? _book.durChapterPos : 0);
  }

  @override
  void dispose() {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    ReadingStats.instance.stop();
    _volKeys.stop();
    _interruptionSub?.cancel();
    _life.dispose();
    _tts?.stop();
    _tts?.dispose();
    _bgKeeper.dispose();
    _pc?.dispose();
    _scroll.dispose();
    super.dispose();
  }

  // ───────────────────────── 載入章節 ─────────────────────────

  Future<String> _fetch(int i, {bool refresh = false}) async {
    final ch = _chapters[i];
    if (!refresh || _book.origin == 'local') {
      final m = _mem[ch.url];
      if (m != null) return m;
      final cached = await BookCache.getContent(_book, ch);
      if (cached != null) return _mem[ch.url] = cached;
    }
    if (_book.origin == 'local') throw Exception('本機書籍的這一章不見了，請重新匯入');
    final source = store.sourceOf(_book.origin);
    if (source == null) throw Exception('找不到書源「${_book.originName}」，可以試試換源');
    final next = i + 1 < _chapters.length ? _chapters[i + 1].url : null;
    final text =
        await WebBook(source).getContent(ch, book: _book, nextChapterUrl: next);
    _mem[ch.url] = text;
    BookCache.putContent(_book, ch, text);
    return text;
  }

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
  bool get _paged => _mode != 'scroll';

  void _onPageChanged(int i) {
    if (i >= 1 && i <= _pages.length && i - 1 != _pi) ReadingStats.instance.page();
    if (i == 0) {
      if (_ci > 0) {
        _open(_ci - 1, toLast: true);
      } else {
        _jumpPage(1);
        toast(context, '已經是第一章');
      }
    } else if (i == _pages.length + 1) {
      if (_ci + 1 < _chapters.length) {
        _open(_ci + 1);
      } else {
        _jumpPage(_pages.length);
        toast(context, '已經是最後一章');
      }
    } else {
      _pi = i - 1;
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

  ReaderStyle get _style => ReaderStyle(
        fontSize: store.getD('fontSize'),
        lineHeight: store.getD('lineHeight'),
        paraSpacing: store.getD('paraSpacing'),
        color: readerThemeOf(store.get<int>('readerTheme'), store.settings).$3,
        fontFamily: Theme.of(context).textTheme.bodyMedium?.fontFamily,
      );

  void _relayout(Size size, ReaderStyle style) {
    final key =
        '$_ci|${size.width.round()}x${size.height.round()}|${style.fontSize}|${style.lineHeight}|'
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
    _pc = PageController(initialPage: _pi + 1);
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
        final theme = readerThemeOf(store.get<int>('readerTheme'), store.settings);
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
              if (_speaking && !_menu) _buildTtsBar(),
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
              final size =
                  Size(c.maxWidth - pad * 2, c.maxHeight - top - bottom);
              _relayout(size, style);
              Widget itemAt(int i) {
                if (i == 0 || i == _pages.length + 1) {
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
                return _pageFrame(
                    _pages[i - 1], i - 1, bg, fg, pad, top, bottom, style);
              }

              return Stack(children: [
                if (_mode == 'curl')
                  CurlPager(
                    key: _curlKey,
                    itemCount: _pages.length + 2,
                    initialPage: _pi + 1,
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
                    itemCount: _pages.length + 2,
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

  Widget _pageFrame(TextPage page, int index, Color bg, Color fg, double pad,
      double top, double bottom, ReaderStyle style) {
    final dim = TextStyle(fontSize: 11.5, color: fg.withValues(alpha: 0.45));
    final pct = _chapters.isEmpty
        ? 0
        : ((_ci + (index + 1) / _pages.length) / _chapters.length * 100);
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
              child: Text(_chapters[_ci].title,
                  style: dim, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ),
        ),
        Expanded(child: ClipRect(child: PageView2(page: page, style: style, highlight: _speaking ? _hl : null, highlightColor: _hlColor))),
        SizedBox(
          height: bottom,
          child: Align(
            alignment: Alignment.topCenter,
            child: Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(children: [
                Text(TimeOfDay.now().format(context), style: dim),
                const Spacer(),
                Text(
                    '${index + 1}/${_pages.length}    ${pct.toStringAsFixed(1)}%',
                    style: dim),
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
    final night = store.get<int>('readerTheme') == readerThemes.length - 1;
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
                        ? Icons.stop_circle_outlined
                        : Icons.record_voice_over_outlined,
                    label: _speaking ? '停止朗讀' : '朗讀',
                    onTap: _toggleTts),
                _MenuButton(
                    icon: Icons.text_fields, label: '外觀', onTap: _showStyle),
                _MenuButton(
                  icon: night
                      ? Icons.light_mode_outlined
                      : Icons.dark_mode_outlined,
                  label: night ? '日間' : '夜間',
                  onTap: () {
                    if (night) {
                      store.set(
                          'readerTheme', store.get<int?>('lastDayTheme') ?? 0);
                    } else {
                      store.set('lastDayTheme', store.get<int>('readerTheme'));
                      store.set('readerTheme', readerThemes.length - 1);
                    }
                  },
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
    if (_speaking) {
      await _stopTts();
    } else {
      setState(() => _menu = false);
      await _startTts();
    }
  }

  Future<ReaderSpeaker> _engine() async {
    final existing = _tts;
    if (existing != null) return existing;
    final t = ReaderSpeaker.create()
      ..onDone = _ttsNext
      ..onError = (e) {
        if (!mounted) return;
        toast(context, '朗讀失敗：${friendlyError(e)}');
        _stopTts();
      };
    return _tts = t;
  }

  void _buildParas() {
    final id = store.getS('ttsVoice');
    final online = id.startsWith('edge:') || id.startsWith('azure:');
    // 線上神經語音（Edge／Azure）按完整句號切分，讓語音模型自然處理逗號停頓，
    // 避免每個逗號都開新連線與停頓；離線語音維持逗號切分以降低單句合成延遲。
    _paras = sentenceRanges(
      _content ?? '',
      minLen: online ? 12 : 4,
      splitComma: !online,
    );
  }

  Future<void> _activateBackgroundAudio() async {
    try {
      await (await AudioSession.instance).configure(const AudioSessionConfiguration.speech());
      final ok = await (await AudioSession.instance).setActive(true);
      DebugLog.add('session', ok ? '已啟用' : '啟用被拒絕');
    } catch (e) {
      DebugLog.add('session', '啟用失敗：$e');
    }
    await _bgKeeper.start();
  }

  Future<void> _startTts() async {
    // 換過朗讀聲音就重建引擎
    final want = store.getS('ttsVoice');
    if (_tts != null && _ttsVoice != want) {
      _tts!.dispose();
      _tts = null;
    }
    _ttsVoice = want;
    // 朗讀時音量鍵要拿來調音量；監聽音量會改動音訊工作階段，先停掉再重新設定
    await _volKeys.stop(restore: false);
    final t = await _engine();
    await _applyTtsSettings(t);
    // 在前景時先把音訊工作階段打開並啟動獨立保活播放器：
    // iOS 不允許 App 在背景時才打開「不混音」播放，且句子間只要短暫無聲就會被系統暫停 App。
    _interrupted = false;
    await _activateBackgroundAudio();
    _buildParas();
    // 從目前頁面（或捲動位置）的第一句開始
    final from = _paged && _pages.isNotEmpty ? _pages[_pi.clamp(0, _pages.length - 1)].start : _pos;
    _ttsIndex = _paras.indexWhere((p) => p.$1 + p.$2.length > from);
    if (_ttsIndex < 0) _ttsIndex = 0;
    setState(() {
      _speaking = true;
      _paused = false;
    });
    ReadingStats.instance.setPlaying(true);
    _speakCurrent();
  }

  Future<void> _speakCurrent() async {
    if (!_speaking || _paused) return;
    if (_ttsIndex >= _paras.length) {
      if (_ci + 1 >= _chapters.length) return _stopTts();
      _tts?.hold().ignore();
      await _open(_ci + 1);
      _buildParas();
      _ttsIndex = 0;
      if (!_speaking) return;
    }
    final (off, text) = _paras[_ttsIndex];
    _ttsProgressAt = DateTime.now();
    DebugLog.add('閱讀', '第 ${_ci + 1} 章 第 ${_ttsIndex + 1}/${_paras.length} 句');
    // 自動翻到朗讀中的段落
    if (_paged && _pages.isNotEmpty && off >= _pages[_pi].end) {
      final target = _pages.indexWhere((p) => off < p.end);
      if (target >= 0) {
        if (_mode == 'curl') {
          // 仿真翻頁的 jumpTo 不會回報換頁，要自己更新目前頁碼
          _curlKey.currentState?.jumpTo(target + 1);
          _onPageChanged(target + 1);
        } else {
          _pc?.jumpToPage(target + 1);
        }
      }
    }
    setState(() => _hl = (off, off + text.length));
    if (!_paged) WidgetsBinding.instance.addPostFrameCallback((_) => _followScroll(off));
    await _tts?.speak(text);
    for (var k = 1; k <= 3 && _ttsIndex + k < _paras.length; k++) {
      _tts?.prepare(_paras[_ttsIndex + k].$2);
    }
    // 快唸完這章時先把下一章抓下來，換章時才不會停太久
    if (_ttsIndex + 5 >= _paras.length && _ci + 1 < _chapters.length) {
      _fetch(_ci + 1).then((_) {}, onError: (_) {});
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

  /// 測試用：模擬目前這句唸完
  @visibleForTesting
  void debugTtsNext() => _ttsNext();

  void _ttsNext() {
    _ttsIndex++;
    _speakCurrent();
  }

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

  Future<void> _onAudioInterruption(AudioInterruptionEvent e) async {
    if (e.begin) {
      if ((e.type == AudioInterruptionType.pause || e.type == AudioInterruptionType.unknown) &&
          _speaking &&
          !_paused) {
        _interrupted = true;
        DebugLog.add('朗讀', '音訊中斷，暫停朗讀（${e.type.name}）');
        await _tts?.stop();
        await _bgKeeper.stop();
        ReadingStats.instance.setPlaying(false);
        if (mounted) setState(() => _paused = true);
      }
    } else {
      final shouldResume = _interrupted && _speaking && e.type == AudioInterruptionType.pause;
      _interrupted = false;
      if (shouldResume && mounted) {
        DebugLog.add('朗讀', '音訊中斷結束，恢復朗讀');
        setState(() => _paused = false);
        ReadingStats.instance.setPlaying(true);
        await _activateBackgroundAudio();
        _speakCurrent();
      }
    }
  }

  Future<void> _stopTts() async {
    _interrupted = false;
    ReadingStats.instance.setPlaying(false);
    await _tts?.stop();
    await _bgKeeper.stop();
    _volKeys.start();
    if (mounted) {
      setState(() {
        _speaking = false;
        _hl = null;
      });
    }
  }

  bool _ttsSliders = false;

  /// 朗讀設定的三條滑桿：語速、音量、音調（0~100）
  Widget _ttsSlider(IconData icon, double value, ValueChanged<double> onChanged, ValueChanged<double> onEnd, Color fg) {
    return SizedBox(
      height: 40,
      child: Row(children: [
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 3,
              activeTrackColor: fg,
              inactiveTrackColor: fg.withValues(alpha: 0.18),
              thumbColor: fg,
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
            ),
            child: Slider(value: value.clamp(0, 100), max: 100, onChanged: onChanged, onChangeEnd: onEnd),
          ),
        ),
        Icon(icon, size: 22, color: fg),
        SizedBox(
          width: 40,
          child: Text('${value.round()}', textAlign: TextAlign.right, style: TextStyle(color: fg, fontSize: 16, fontFeatures: const [FontFeature.tabularFigures()])),
        ),
        const SizedBox(width: 8),
      ]),
    );
  }

  // 語速：ttsRate 0.2~1.0（0.5 正常）↔ 20~100
  // 音調：ttsPitch 0.5~2.0（1 正常）↔ 0~100（50 正常）
  static double _pitchToUi(double p) => (50 + 50 * (log(p) / ln2)).clamp(0, 100);
  static double _uiToPitch(double v) => pow(2, (v - 50) / 50).toDouble();

  Future<void> _resumeAfterSetting() async {
    // 改了語速或音調：從目前這句重新唸，讓設定馬上生效
    if (!_speaking || _paused) return;
    await _tts?.stop();
    _speakCurrent();
  }

  Widget _buildTtsBar() {
    final cs = Theme.of(context).colorScheme;
    final fg = cs.onInverseSurface;
    return Positioned(
      left: 16,
      right: 16,
      bottom: MediaQuery.of(context).padding.bottom + 40,
      child: Material(
        color: cs.inverseSurface,
        borderRadius: BorderRadius.circular(28),
        elevation: 6,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (_ttsSliders) ...[
              const SizedBox(height: 10),
              _ttsSlider(Icons.speed, store.getD('ttsRate') * 100, (v) => store.set('ttsRate', (v / 100).clamp(0.2, 1.0)),
                  (v) async {
                await _tts?.setRate(store.getD('ttsRate'));
                _resumeAfterSetting();
              }, fg),
              _ttsSlider(Icons.volume_up_outlined, store.getD('ttsVolume') * 100, (v) {
                store.set('ttsVolume', v / 100);
                _tts?.setVolume(v / 100);
              }, (_) {}, fg),
              _ttsSlider(Icons.music_note_outlined, _pitchToUi(store.getD('ttsPitch')), (v) => store.set('ttsPitch', _uiToPitch(v)),
                  (v) async {
                await _tts?.setPitch(store.getD('ttsPitch'));
                _resumeAfterSetting();
              }, fg),
              TextButton(
                onPressed: () async {
                  await store.set('ttsRate', 0.5);
                  await store.set('ttsVolume', 1.0);
                  await store.set('ttsPitch', 1.0);
                  await _tts?.setRate(0.5);
                  await _tts?.setVolume(1.0);
                  await _tts?.setPitch(1.0);
                  _resumeAfterSetting();
                },
                child: Text('恢復預設', style: TextStyle(color: fg.withValues(alpha: 0.8))),
              ),
              Divider(height: 1, color: fg.withValues(alpha: 0.15)),
            ],
            Row(children: [
              IconButton(
                color: fg,
                icon: Icon(_paused ? Icons.play_arrow : Icons.pause),
                onPressed: () async {
                  _interrupted = false;
                  if (_paused) {
                    setState(() => _paused = false);
                    ReadingStats.instance.setPlaying(true);
                    await _activateBackgroundAudio();
                    _speakCurrent();
                  } else {
                    setState(() => _paused = true);
                    ReadingStats.instance.setPlaying(false);
                    await _tts?.stop();
                    await _bgKeeper.stop();
                  }
                },
              ),
              const Spacer(),
              TextButton.icon(
                style: TextButton.styleFrom(foregroundColor: fg),
                onPressed: () => setState(() => _ttsSliders = !_ttsSliders),
                icon: Icon(_ttsSliders ? Icons.expand_more : Icons.tune, size: 20),
                label: const Text('語速・音量・音調'),
              ),
              const Spacer(),
              IconButton(
                color: fg,
                tooltip: '朗讀聲音',
                icon: const Icon(Icons.record_voice_over_outlined),
                onPressed: () async {
                  await _tts?.stop();
                  await _bgKeeper.stop();
                  if (!mounted) return;
                  await Navigator.push(context, MaterialPageRoute(builder: (_) => const TtsVoicesPage()));
                  if (!mounted || !_speaking) return;
                  // 回來後用新的聲音從目前段落繼續
                  final curOff = _hl?.$1 ?? _pos;
                  _tts?.dispose();
                  _tts = null;
                  _ttsVoice = store.getS('ttsVoice');
                  _buildParas();
                  final nextIdx = _paras.indexWhere((p) => p.$1 + p.$2.length > curOff);
                  _ttsIndex = nextIdx < 0 ? 0 : nextIdx;
                  await _applyTtsSettings(await _engine());
                  if (!_paused) {
                    await _activateBackgroundAudio();
                    _speakCurrent();
                  }
                },
              ),
              IconButton(color: fg, icon: const Icon(Icons.close), onPressed: _stopTts),
            ]),
          ]),
        ),
      ),
    );
  }

  Future<void> _applyTtsSettings(ReaderSpeaker t) async {
    await t.setRate(store.getD('ttsRate'));
    await t.setVolume(store.getD('ttsVolume'));
    await t.setPitch(store.getD('ttsPitch'));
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
