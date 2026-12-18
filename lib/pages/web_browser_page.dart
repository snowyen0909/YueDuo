import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../services/app_locale.dart';
import '../services/deep_link.dart';
import '../models/book.dart';
import '../services/book_cache.dart';
import '../services/chapter_loader.dart';
import '../services/web_reader.dart';
import '../store.dart';
import '../ui/theme.dart' show friendlyError;
import '../ui/widgets.dart';
import 'book_detail_page.dart';
import 'browser_page.dart' show browserSettings, browserDesktop, BrowserPage;
import 'reader_launcher.dart';

const searchEngines = {
  'bing': ('Bing', 'https://www.bing.com/search?q='),
  'google': ('Google', 'https://www.google.com/search?q='),
  'baidu': ('百度', 'https://www.baidu.com/s?wd='),
  'ddg': ('DuckDuckGo', 'https://duckduckgo.com/?q='),
};

/// 網址列輸入的文字 → 要開的網址（不像網址就用搜尋引擎搜）
String urlFromInput(String input) {
  final t = input.trim();
  if (t.isEmpty) return '';
  if (RegExp(r'^https?://', caseSensitive: false).hasMatch(t)) return t;
  if (!t.contains(' ') && RegExp(r'^[\w-]+(\.[\w-]+)+(:\d+)?(/.*)?$').hasMatch(t)) return 'https://$t';
  final e = searchEngines[AppStore.instance.getS('searchEngine')] ?? searchEngines['bing']!;
  return '${e.$2}${Uri.encodeQueryComponent(t)}';
}

/// 閱讀瀏覽器：任何小說網站都能用閱讀模式讀、加入書架、下載整本；可以點選遮蔽廣告區塊
class WebBrowserPage extends StatefulWidget {
  final String? url;
  const WebBrowserPage({super.key, this.url});

  @override
  State<WebBrowserPage> createState() => _WebBrowserPageState();
}

class _WebBrowserPageState extends State<WebBrowserPage> {
  final data = WebBlocks.instance;
  final _addr = TextEditingController();
  final _focus = FocusNode();
  InAppWebViewController? _web;
  String _url = '';
  String _title = '';
  double _progress = 1;
  bool _canBack = false, _canForward = false;
  bool _blockMode = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    data.load();
    final u = widget.url;
    if (u != null && u.isNotEmpty) {
      _url = u;
      _addr.text = _display;
    }
    _focus.addListener(() {
      if (_focus.hasFocus) {
        _addr.text = _url;
        _addr.selection = TextSelection(baseOffset: 0, extentOffset: _addr.text.length);
      } else {
        _addr.text = _display;
      }
      setState(() {});
    });
  }

  @override
  void dispose() {
    _addr.dispose();
    _focus.dispose();
    super.dispose();
  }

  bool? _webIncognito;

  Future<void> _go(String input) async {
    final u = urlFromInput(input);
    if (u.isEmpty) return;
    _focus.unfocus();
    setState(() {
      _url = u;
      _addr.text = _display;
    });
    // 在首頁切換了無痕模式：先套用到網頁再開
    final inc = browserIncognito;
    if (_web != null && _webIncognito != null && _webIncognito != inc) {
      await _web!.setSettings(settings: browserSettings()..incognito = inc);
    }
    _webIncognito = inc;
    await _web?.loadUrl(urlRequest: URLRequest(url: WebUri(u)));
  }

  /// 網址列沒在編輯時只顯示網域，比較清爽
  String get _display => _url.isEmpty ? '' : WebBlocks.hostOf(_url).replaceFirst(RegExp(r'^www\.'), '');

  Future<String> _html() async {
    final r = await _web?.evaluateJavascript(source: 'document.documentElement.outerHTML');
    return r is String ? r : (r == null ? '' : jsonEncode(r));
  }

  Future<void> _syncNav() async {
    final b = await _web?.canGoBack() ?? false, f = await _web?.canGoForward() ?? false;
    if (mounted) {
      setState(() {
        _canBack = b;
        _canForward = f;
      });
    }
  }

  // ───────────────────────── 遮蔽 ─────────────────────────

  Future<void> _applyBlocks() async {
    final list = data.blocks[WebBlocks.hostOf(_url)] ?? const [];
    if (list.isEmpty) return;
    final css = '${list.join(',\n')}{display:none!important}';
    await _web?.evaluateJavascript(source: '''(function(){var s=document.getElementById('__lgHide');
      if(!s){s=document.createElement('style');s.id='__lgHide';(document.head||document.documentElement).appendChild(s);}
      s.textContent=${jsonEncode(css)};})();''');
  }

  static const _pickJs = r'''(function(){
  if (window.__lgOn) return; window.__lgOn = true;
  var cur = null;
  function sel(e){
    if (e.id && !/^\d/.test(e.id)) return '#' + CSS.escape(e.id);
    var s = e.tagName.toLowerCase();
    var cls = Array.prototype.filter.call(e.classList, function(c){ return !/^\d/.test(c); }).slice(0, 2);
    if (cls.length) s += '.' + cls.map(function(c){ return CSS.escape(c); }).join('.');
    var p = e.parentElement;
    if (document.querySelectorAll(s).length > 3 && p && p !== document.body && p !== document.documentElement) return sel(p) + ' > ' + s;
    return s;
  }
  function mark(e){
    if (cur) { cur.style.outline = cur.__lgO || ''; cur.style.backgroundColor = cur.__lgB || ''; }
    cur = e; e.__lgO = e.style.outline; e.__lgB = e.style.backgroundColor;
    e.style.outline = '3px solid rgba(230,40,40,.9)'; e.style.backgroundColor = 'rgba(230,40,40,.15)';
    window.flutter_inappwebview.callHandler('blockPick', sel(e), (e.innerText || '').replace(/\s+/g, ' ').slice(0, 80));
  }
  window.__lgClick = function(ev){ ev.preventDefault(); ev.stopPropagation(); mark(ev.target); };
  window.__lgParent = function(){ if (cur && cur.parentElement && cur.parentElement !== document.body) mark(cur.parentElement); };
  window.__lgClear = function(){ if (cur) { cur.style.outline = cur.__lgO || ''; cur.style.backgroundColor = cur.__lgB || ''; cur = null; } };
  window.__lgStop = function(){ document.removeEventListener('click', window.__lgClick, true); window.__lgClear(); window.__lgOn = false; };
  document.addEventListener('click', window.__lgClick, true);
})();''';

  Future<void> _toggleBlockMode() async {
    final on = !_blockMode;
    setState(() => _blockMode = on);
    await _web?.evaluateJavascript(source: on ? _pickJs : 'window.__lgStop && window.__lgStop();');
    if (on && mounted) toast(context, '點一下網頁上要遮蔽的區塊');
  }

  bool _picking = false;
  Future<void> _onPick(String selector, String preview) async {
    if (_picking || !mounted) return;
    _picking = true;
    final cs = Theme.of(context).colorScheme;
    final v = await showModalBottomSheet<String>(
      context: context,
      barrierColor: Colors.transparent,
      builder: (c) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('遮蔽這個區塊？', style: Theme.of(c).textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(preview.isEmpty ? '（沒有文字的區塊，例如圖片廣告）' : preview,
                maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: cs.onSurfaceVariant)),
            const SizedBox(height: 4),
            Text(selector, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: cs.outline)),
            const SizedBox(height: 12),
            Row(children: [
              TextButton(onPressed: () => Navigator.pop(c, 'parent'), child: const Text('選大一點')),
              const Spacer(),
              TextButton(onPressed: () => Navigator.pop(c), child: const Text('取消')),
              FilledButton(onPressed: () => Navigator.pop(c, 'ok'), child: const Text('遮蔽')),
            ]),
          ]),
        ),
      ),
    );
    _picking = false;
    if (v == 'parent') {
      await _web?.evaluateJavascript(source: 'window.__lgParent && window.__lgParent();');
    } else if (v == 'ok') {
      await data.addBlock(_url, selector);
      await _web?.evaluateJavascript(source: 'window.__lgClear && window.__lgClear();');
      await _applyBlocks();
    } else {
      await _web?.evaluateJavascript(source: 'window.__lgClear && window.__lgClear();');
    }
  }

  // ───────────────────────── 閱讀模式、書架、下載 ─────────────────────────

  Future<(Book, List<BookChapter>, int)?> _makeBook() async {
    if (_busy || _url.isEmpty) return null;
    setState(() => _busy = true);
    try {
      final html = await _html();
      final made = await WebReader.bookFromPage(_url, html);
      var (book, toc, i) = made;
      final store = AppStore.instance;
      final old = store.shelf.where((b) => b.bookUrl == book.bookUrl).firstOrNull;
      if (old != null) {
        book = old
          ..totalChapters = toc.length
          ..lastChapter = toc.last.title;
      }
      await BookCache.saveToc(book, toc);
      if (toc[i].url == _url) ChapterLoader.primeHtml(_url, html);
      return (book, toc, i);
    } catch (e) {
      if (mounted) toast(context, '這個網頁讀不出來：${friendlyError(e)}');
      return null;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _readMode() async {
    final r = await _makeBook();
    if (r == null || !mounted) return;
    final (book, toc, i) = r;
    if (book.tocUrl == _url) {
      // 目前在目錄頁：打開書籍詳情讓使用者選章
      if (!mounted) return;
      Navigator.push(context, MaterialPageRoute(builder: (_) => BookDetailPage(book: book)));
      return;
    }
    book.durChapterIndex = i;
    book.durChapterTitle = toc[i].title;
    book.durChapterPos = 0;
    if (mounted) await openReader(context, book, toc, i);
  }

  Future<Book?> _addToShelf({bool quiet = false}) async {
    final r = await _makeBook();
    if (r == null || !mounted) return null;
    final (book, toc, i) = r;
    final store = AppStore.instance;
    if (!store.inShelf(book)) {
      book.durChapterIndex = i;
      book.durChapterTitle = toc[i].title;
      book.lastReadTime = DateTime.now().millisecondsSinceEpoch;
      await store.addToShelf(book);
      if (mounted && !quiet) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(
            content: Text(book.tocUrl.isEmpty
                ? '已加入書架《${book.name}》（沒有目錄，會沿下一章讀）'
                : '已加入書架《${book.name}》，共 ${toc.length} 章'),
            action: SnackBarAction(label: '開始讀', onPressed: () => continueReading(context, book)),
            duration: const Duration(seconds: 4),
          ));
      }
    } else if (mounted && !quiet) {
      toast(context, '《${book.name}》已經在書架上了');
    }
    return book;
  }

  Future<void> _download() async {
    final book = await _addToShelf(quiet: true);
    if (book == null || !mounted) return;
    final toc = await BookCache.loadToc(book) ?? const <BookChapter>[];
    if (!mounted) return;
    if (book.tocUrl.isEmpty || toc.length < 2) {
      toast(context, '這個網站找不到目錄頁，沒辦法下載整本');
      return;
    }
    CacheDownloader.instance.download(book, null, toc);
    toast(context, '開始下載《${book.name}》共 ${toc.length} 章，完成時會通知');
  }

  Future<void> _menu() async {
    final cs = Theme.of(context).colorScheme;
    final has = _url.isNotEmpty;
    final marked = data.isBookmarked(_url);
    final blocked = (data.blocks[WebBlocks.hostOf(_url)] ?? const []).length;
    final v = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (has) ...[
            ListTile(leading: Icon(marked ? Icons.star : Icons.star_border, color: marked ? cs.primary : null), title: Text(marked ? '取消收藏' : '收藏這個網頁'), onTap: () => Navigator.pop(c, 'mark')),
            ListTile(leading: const Icon(Icons.add_to_home_screen), title: const Text('加到導航'), onTap: () => Navigator.pop(c, 'shortcut')),
            ListTile(leading: const Icon(Icons.download_outlined), title: const Text('下載整本書'), subtitle: const Text('加入書架並下載所有章節'), onTap: () => Navigator.pop(c, 'download')),
            ListTile(
              leading: Icon(Icons.block, color: _blockMode ? cs.primary : null),
              title: Text(_blockMode ? '結束遮蔽模式' : '點選遮蔽廣告'),
              subtitle: blocked > 0 ? Text('這個網站已遮蔽 $blocked 個區塊') : null,
              onTap: () => Navigator.pop(c, 'block'),
            ),
            if (blocked > 0) ListTile(leading: const Icon(Icons.restore), title: const Text('清除這個網站的遮蔽'), onTap: () => Navigator.pop(c, 'unblock')),
            ListTile(leading: Icon(browserDesktop ? Icons.phone_iphone : Icons.desktop_windows_outlined), title: Text(browserDesktop ? '切換成手機版網頁' : '切換成電腦版網頁'), onTap: () => Navigator.pop(c, 'ua')),
            ListTile(leading: const Icon(Icons.link), title: const Text('複製網址'), onTap: () => Navigator.pop(c, 'copy')),
          ],
          ListTile(leading: const Icon(Icons.home_outlined), title: const Text('瀏覽器首頁'), onTap: () => Navigator.pop(c, 'home')),
        ]),
      ),
    );
    switch (v) {
      case 'mark':
        await data.toggleBookmark(_title.isEmpty ? _url : _title, _url);
        if (mounted) toast(context, marked ? '已取消收藏' : '已收藏');
      case 'shortcut':
        await data.addShortcut(_title.isEmpty ? WebBlocks.hostOf(_url) : _title, _url);
        if (mounted) toast(context, '已加到瀏覽器首頁的導航');
      case 'download':
        await _download();
      case 'block':
        await _toggleBlockMode();
      case 'unblock':
        await data.clearBlocks(_url);
        await _web?.reload();
      case 'ua':
        await AppStore.instance.set('browserDesktop', !browserDesktop);
        await _web?.setSettings(settings: browserSettings()..incognito = browserIncognito);
        await _web?.reload();
      case 'copy':
        await Clipboard.setData(ClipboardData(text: _url));
        if (mounted) toast(context, '已複製網址');
      case 'home':
        if (_blockMode) await _toggleBlockMode();
        setState(() {
          _url = '';
          _addr.text = '';
          _title = '';
        });
    }
  }

  // ───────────────────────── 畫面 ─────────────────────────

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final home = _url.isEmpty;
    return PopScope(
      canPop: home || !_canBack,
      onPopInvokedWithResult: (did, _) {
        if (!did) _web?.goBack();
      },
      child: Scaffold(
        body: SafeArea(
          bottom: false,
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 6, 8, 6),
              child: Row(children: [
                IconButton(tooltip: '關閉', icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context)),
                Expanded(
                  child: Container(
                    height: 42,
                    decoration: BoxDecoration(color: cs.surfaceContainerHighest, borderRadius: BorderRadius.circular(21)),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: Row(children: [
                      Icon(browserIncognito ? Icons.visibility_off_outlined : _url.startsWith('https') ? Icons.lock_outline : Icons.search, size: 18, color: cs.onSurfaceVariant),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _addr,
                          focusNode: _focus,
                          keyboardType: TextInputType.url,
                          textInputAction: TextInputAction.go,
                          autocorrect: false,
                          style: const TextStyle(fontSize: 14.5),
                          decoration: InputDecoration(
                            isCollapsed: true,
                            filled: false,
                            border: InputBorder.none,
                            hintText: '搜尋或輸入網址',
                            hintStyle: TextStyle(color: cs.onSurfaceVariant),
                          ),
                          textAlign: _focus.hasFocus || _url.isEmpty ? TextAlign.start : TextAlign.center,
                          onSubmitted: _go,
                        ),
                      ),
                    ]),
                  ),
                ),
                if (!home)
                  IconButton(
                    tooltip: _progress < 1 ? '停止' : '重新整理',
                    icon: Icon(_progress < 1 ? Icons.close : Icons.refresh),
                    onPressed: () => _progress < 1 ? _web?.stopLoading() : _web?.reload(),
                  ),
              ]),
            ),
            if (_progress < 1 && !home) LinearProgressIndicator(value: _progress, minHeight: 2),
            if (_blockMode)
              Material(
                color: cs.errorContainer,
                child: ListTile(
                  dense: true,
                  leading: Icon(Icons.block, color: cs.onErrorContainer),
                  title: Text('遮蔽模式：點網頁上的廣告區塊', style: TextStyle(color: cs.onErrorContainer)),
                  trailing: TextButton(onPressed: _toggleBlockMode, child: const Text('完成')),
                ),
              ),
            Expanded(
              child: Stack(fit: StackFit.expand, children: [
                Offstage(
                  offstage: home,
                  child: !BrowserPage.supported
                      ? const Center(child: Text('此平台不支援內嵌網頁'))
                      : InAppWebView(
                          initialUrlRequest: _url.isEmpty ? null : URLRequest(url: WebUri(_url)),
                          initialSettings: browserSettings()..incognito = browserIncognito,
                          onWebViewCreated: (c) {
                            _web = c;
                            _webIncognito = browserIncognito;
                            c.addJavaScriptHandler(
                              handlerName: 'blockPick',
                              callback: (args) {
                                if (args.length >= 2) _onPick('${args[0]}', '${args[1]}');
                                return null;
                              },
                            );
                          },
                          onProgressChanged: (_, p) => setState(() => _progress = p / 100),
                          onTitleChanged: (_, t) => setState(() => _title = t ?? ''),
                          shouldOverrideUrlLoading: (_, action) async {
                            // 網頁裡的書源匯入連結（legado:// yuedu:// aidoku://）交給 App 處理
                            final u = action.request.url?.toString() ?? '';
                            if (u.startsWith('legado://') || u.startsWith('yuedu://') || u.startsWith('aidoku://')) {
                              DeepLinks.handleFromWeb(u);
                              return NavigationActionPolicy.CANCEL;
                            }
                            return NavigationActionPolicy.ALLOW;
                          },
                          onLoadStart: (_, u) {
                            if (u != null && !_focus.hasFocus) {
                              _url = u.toString();
                              _addr.text = _display;
                            }
                          },
                          onLoadStop: (c, u) async {
                            if (u != null) {
                              _url = u.toString();
                              if (!_focus.hasFocus) _addr.text = _display;
                            }
                            await _applyBlocks();
                            if (_blockMode) await c.evaluateJavascript(source: _pickJs);
                            if (!browserIncognito) data.visit(_title, _url);
                            _syncNav();
                          },
                          onUpdateVisitedHistory: (_, u, __) {
                            if (u != null) _url = u.toString();
                            _syncNav();
                          },
                        ),
                ),
                if (home) Positioned.fill(child: BrowserHome(onOpen: _go)),
                if (_busy) const Positioned.fill(child: ColoredBox(color: Colors.black26, child: Center(child: CircularProgressIndicator()))),
              ]),
            ),
          ]),
        ),
        bottomNavigationBar: SafeArea(
          child: Container(
            height: 54,
            decoration: BoxDecoration(border: Border(top: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.5)))),
            child: Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
              IconButton(tooltip: '上一頁', icon: const Icon(Icons.arrow_back_ios_new, size: 20), onPressed: !home && _canBack ? () => _web?.goBack() : null),
              IconButton(tooltip: '下一頁', icon: const Icon(Icons.arrow_forward_ios, size: 20), onPressed: !home && _canForward ? () => _web?.goForward() : null),
              _ReadButton(enabled: !home && !_busy, onTap: _readMode),
              IconButton(tooltip: '加入書架', icon: const Icon(Icons.library_add_outlined), onPressed: !home && !_busy ? () => _addToShelf() : null),
              IconButton(tooltip: '更多', icon: const Icon(Icons.more_horiz), onPressed: _menu),
            ]),
          ),
        ),
      ),
    );
  }
}

class _ReadButton extends StatelessWidget {
  final bool enabled;
  final VoidCallback onTap;
  const _ReadButton({required this.enabled, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: enabled ? cs.primary : cs.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: enabled ? onTap : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.chrome_reader_mode_outlined, size: 18, color: enabled ? cs.onPrimary : cs.outline),
            const SizedBox(width: 6),
            Text(tr('閱讀模式'), style: TextStyle(color: enabled ? cs.onPrimary : cs.outline, fontWeight: FontWeight.w600)),
          ]),
        ),
      ),
    );
  }
}

/// 導覽列的「瀏覽」分頁：瀏覽器首頁，點了網址就打開瀏覽器
class BrowserTab extends StatelessWidget {
  const BrowserTab({super.key});

  @override
  Widget build(BuildContext context) {
    void open(String input) {
      final u = urlFromInput(input);
      if (u.isEmpty) return;
      Navigator.push(context, MaterialPageRoute(builder: (_) => WebBrowserPage(url: u)));
    }

    return Scaffold(
      body: SafeArea(bottom: false, child: BrowserHome(onOpen: open, showSearch: true)),
    );
  }
}

/// 瀏覽器首頁：搜尋框、網頁書、導航、收藏與紀錄
class BrowserHome extends StatefulWidget {
  final ValueChanged<String> onOpen;

  /// 分頁裡自己顯示搜尋框（瀏覽器頁面上方已經有網址列時不用）
  final bool showSearch;
  const BrowserHome({super.key, required this.onOpen, this.showSearch = false});

  @override
  State<BrowserHome> createState() => _BrowserHomeState();
}

class _BrowserHomeState extends State<BrowserHome> {
  final _q = TextEditingController();

  @override
  void initState() {
    super.initState();
    WebBlocks.instance.load();
  }

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  /// 長按導航：移動位置、改名、刪除
  Future<void> _shortcutMenu(WebLink l) async {
    final data = WebBlocks.instance;
    final list = data.shortcuts;
    final i = list.indexOf(l);
    final v = await showModalBottomSheet<String>(
      context: context,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(leading: _Favicon(url: l.url), title: Text(l.title), subtitle: Text(l.url, maxLines: 1, overflow: TextOverflow.ellipsis)),
          const Divider(height: 1),
          if (i > 0) ...[
            ListTile(leading: const Icon(Icons.first_page), title: const Text('移到最前面'), onTap: () => Navigator.pop(c, 'first')),
            ListTile(leading: const Icon(Icons.chevron_left), title: const Text('往前移'), onTap: () => Navigator.pop(c, 'left')),
          ],
          if (i < list.length - 1) ...[
            ListTile(leading: const Icon(Icons.chevron_right), title: const Text('往後移'), onTap: () => Navigator.pop(c, 'right')),
            ListTile(leading: const Icon(Icons.last_page), title: const Text('移到最後面'), onTap: () => Navigator.pop(c, 'last')),
          ],
          ListTile(leading: const Icon(Icons.edit_outlined), title: const Text('改名稱'), onTap: () => Navigator.pop(c, 'rename')),
          ListTile(
            leading: Icon(Icons.delete_outline, color: Theme.of(c).colorScheme.error),
            title: Text('刪除', style: TextStyle(color: Theme.of(c).colorScheme.error)),
            onTap: () => Navigator.pop(c, 'delete'),
          ),
        ]),
      ),
    );
    if (v == null || i < 0) return;
    switch (v) {
      case 'first':
        list.insert(0, list.removeAt(i));
      case 'left':
        list.insert(i - 1, list.removeAt(i));
      case 'right':
        list.insert(i + 1, list.removeAt(i));
      case 'last':
        list.add(list.removeAt(i));
      case 'delete':
        list.removeAt(i);
      case 'rename':
        if (!mounted) return;
        final ctl = TextEditingController(text: l.title);
        final name = await showDialog<String>(
          context: context,
          builder: (d) => AlertDialog(
            title: const Text('改名稱'),
            content: TextField(controller: ctl, autofocus: true),
            actions: [
              TextButton(onPressed: () => Navigator.pop(d), child: const Text('取消')),
              FilledButton(onPressed: () => Navigator.pop(d, ctl.text.trim()), child: const Text('確定')),
            ],
          ),
        );
        if (name == null || name.isEmpty) return;
        list[i] = WebLink(name, l.url, l.time);
    }
    await data.save();
  }

  Future<void> _addShortcut() async {
    final name = TextEditingController(), url = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('新增導航'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: name, decoration: const InputDecoration(labelText: '名稱')),
          const SizedBox(height: 10),
          TextField(controller: url, keyboardType: TextInputType.url, decoration: const InputDecoration(labelText: '網址', hintText: 'https://')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('新增')),
        ],
      ),
    );
    final u = urlFromInput(url.text);
    if (ok == true && u.isNotEmpty) {
      await WebBlocks.instance.addShortcut(name.text.trim().isEmpty ? WebBlocks.hostOf(u) : name.text.trim(), u);
    }
  }

  /// 上方的方塊按鈕（無痕、紀錄、收藏）
  Widget _squareButton(IconData icon, String tip, VoidCallback onTap, {bool on = false}) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(left: 10),
      child: Tooltip(
        message: tip,
        child: Material(
          color: on ? cs.primary : cs.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: on ? cs.primary : cs.outlineVariant),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: onTap,
            child: SizedBox(width: 46, height: 46, child: Icon(icon, size: 23, color: on ? cs.onPrimary : cs.onSurface)),
          ),
        ),
      ),
    );
  }

  void _openList(int kind) => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => WebLinksPage(history: kind == 1, onOpen: widget.onOpen)),
      );

  @override
  Widget build(BuildContext context) {
    final data = WebBlocks.instance;
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    return ListenableBuilder(
      listenable: Listenable.merge([data, AppStore.instance]),
      builder: (context, _) {
        final engineKey = AppStore.instance.getS('searchEngine').isEmpty ? 'bing' : AppStore.instance.getS('searchEngine');
        final engine = searchEngines[engineKey] ?? searchEngines['bing']!;
        final incognito = browserIncognito;
        return MaxWidth(
          child: ListView(padding: const EdgeInsets.only(bottom: 120), children: [
            // 標題＋無痕、紀錄、收藏
            Padding(
              padding: EdgeInsets.fromLTRB(22, widget.showSearch ? 16 : 12, 16, 14),
              child: Row(children: [
                if (widget.showSearch) Text(tr('瀏覽'), style: t.headlineSmall),
                const Spacer(),
                _squareButton(incognito ? Icons.visibility_off : Icons.visibility_off_outlined, tr(incognito ? '關閉無痕模式' : '無痕模式'), () {
                  AppStore.instance.set('browserIncognito', !incognito);
                  toast(context, incognito ? '已關閉無痕模式' : '無痕模式：不留紀錄');
                }, on: incognito),
                _squareButton(Icons.history, tr('歷史紀錄'), () => _openList(1)),
                _squareButton(Icons.bookmark_border, tr('收藏'), () => _openList(0)),
              ]),
            ),
            // 搜尋框＋搜尋引擎
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Material(
                color: cs.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(18),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 6, 4),
                  child: Row(children: [
                    Icon(incognito ? Icons.visibility_off_outlined : Icons.search, color: cs.onSurfaceVariant),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: _q,
                        textInputAction: TextInputAction.go,
                        keyboardType: TextInputType.url,
                        autocorrect: false,
                        decoration: InputDecoration(
                          border: InputBorder.none,
                          filled: false,
                          hintText: tr(incognito ? '無痕搜尋或輸入網址' : '搜尋或輸入網址'),
                          hintStyle: TextStyle(color: cs.onSurfaceVariant),
                        ),
                        onSubmitted: (v) {
                          widget.onOpen(v);
                          _q.clear();
                        },
                      ),
                    ),
                    PopupMenuButton<String>(
                      tooltip: '搜尋引擎',
                      initialValue: engineKey,
                      onSelected: (k) => AppStore.instance.set('searchEngine', k),
                      itemBuilder: (_) => [for (final e in searchEngines.entries) PopupMenuItem(value: e.key, child: Text(e.value.$1))],
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(color: cs.surface, borderRadius: BorderRadius.circular(12)),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Text(engine.$1, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                          const Icon(Icons.expand_more, size: 16),
                        ]),
                      ),
                    ),
                  ]),
                ),
              ),
            ),
            // 導航
            const SectionTitle('導航'),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: LayoutBuilder(builder: (context, c) {
                final cols = (c.maxWidth / 86).floor().clamp(4, 8);
                final w = c.maxWidth / cols;
                Widget tile(Widget icon, String label, VoidCallback onTap, {VoidCallback? onLong}) => SizedBox(
                      width: w,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: onTap,
                        onLongPress: onLong,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          child: Column(children: [
                            icon,
                            const SizedBox(height: 6),
                            Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
                          ]),
                        ),
                      ),
                    );
                return Wrap(children: [
                  for (final l in data.shortcuts)
                    tile(_Favicon(url: l.url, size: 46), l.title, () => widget.onOpen(l.url), onLong: () => _shortcutMenu(l)),
                  tile(
                    Container(
                      width: 46,
                      height: 46,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(13),
                        border: Border.all(color: cs.outlineVariant, width: 1.4),
                      ),
                      child: Icon(Icons.add, color: cs.onSurfaceVariant),
                    ),
                    '新增',
                    _addShortcut,
                  ),
                ]);
              }),
            ),
          ]),
        );
      },
    );
  }
}

/// 瀏覽器無痕模式：不留瀏覽紀錄，網頁的 Cookie 和快取也不保存
bool get browserIncognito => AppStore.instance.getB('browserIncognito');

/// 收藏／歷史紀錄
class WebLinksPage extends StatelessWidget {
  final bool history;
  final ValueChanged<String> onOpen;
  const WebLinksPage({super.key, required this.history, required this.onOpen});

  @override
  Widget build(BuildContext context) {
    final data = WebBlocks.instance;
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: data,
      builder: (context, _) {
        final list = history ? data.history : data.bookmarks;
        return Scaffold(
          appBar: AppBar(
            title: Text(history ? '歷史紀錄' : '收藏'),
            actions: [
              if (history && list.isNotEmpty)
                TextButton(
                  onPressed: () async {
                    final ok = await showDialog<bool>(
                      context: context,
                      builder: (d) => AlertDialog(
                        title: const Text('清除所有瀏覽紀錄？'),
                        actions: [
                          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('取消')),
                          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('清除')),
                        ],
                      ),
                    );
                    if (ok != true) return;
                    data.history.clear();
                    await data.save();
                  },
                  child: const Text('清除'),
                ),
            ],
          ),
          body: list.isEmpty
              ? Center(child: Text(history ? '沒有紀錄' : '還沒有收藏', style: TextStyle(color: cs.onSurfaceVariant)))
              : MaxWidth(
                  child: ListView(padding: const EdgeInsets.only(top: 4, bottom: 40), children: [
                    GroupCard(children: [
                      for (final l in list.take(300))
                        ListTile(
                          dense: true,
                          leading: _Favicon(url: l.url),
                          title: Text(l.title.isEmpty ? l.url : l.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text(WebBlocks.hostOf(l.url), maxLines: 1),
                          onTap: () {
                            Navigator.pop(context);
                            onOpen(l.url);
                          },
                          trailing: IconButton(
                            icon: const Icon(Icons.close, size: 18),
                            tooltip: '刪除',
                            onPressed: () {
                              list.remove(l);
                              data.save();
                            },
                          ),
                        ),
                    ]),
                  ]),
                ),
        );
      },
    );
  }
}

/// 網站圖示：用網域第一個字做成圓形（不另外連網抓 favicon）
class _Favicon extends StatelessWidget {
  final String url;
  final double size;
  const _Favicon({required this.url, this.size = 32});

  @override
  Widget build(BuildContext context) {
    final host = WebBlocks.hostOf(url).replaceFirst(RegExp(r'^(www|m|wap)\.'), '');
    final ch = host.isEmpty ? '?' : host[0].toUpperCase();
    final hue = (host.hashCode % 360).abs().toDouble();
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: HSLColor.fromAHSL(1, hue, 0.45, 0.55).toColor(), borderRadius: BorderRadius.circular(size * 0.28)),
      child: Text(ch, style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: size * 0.45)),
    );
  }
}
