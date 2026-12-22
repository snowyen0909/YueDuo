import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../models/book.dart';
import '../services/app_locale.dart';
import '../services/local_book.dart';
import '../services/pdf_manga.dart';
import '../services/reading_stats.dart';
import '../store.dart';
import 'browser_page.dart' show BrowserPage;
import 'manga_page.dart';

/// PDF：用系統內建的 PDF 檢視（可縮放、捲動），記住捲到哪裡
class PdfPage extends StatefulWidget {
  final Book book;
  const PdfPage({super.key, required this.book});

  @override
  State<PdfPage> createState() => _PdfPageState();
}

class _PdfPageState extends State<PdfPage> {
  InAppWebViewController? _web;
  String? _path;
  bool _restored = false;
  PageController? _pages;
  int _count = 0;
  int _page = 0;
  String? _error;

  @override
  void initState() {
    super.initState();
    ReadingStats.instance.start(widget.book);
    _open();
  }

  Future<void> _open() async {
    try {
      final path = await LocalBook.pdfPath(widget.book);
      if (!await File(path).exists()) {
        if (mounted) setState(() => _path = '');
        return;
      }
      if (Platform.isAndroid) {
        _count = await PdfRenderService.pageCount(path);
        if (!mounted) return;
        if (_count < 1) throw Exception('PDF 沒有頁面');
        // 舊版 iOS 文件模式儲存的是捲動距離。
        _page = widget.book.durChapterTitle == '全文' ? 0 : widget.book.durChapterPos.clamp(0, _count - 1);
        _pages = PageController(initialPage: _page);
      }
      if (mounted) setState(() => _path = path);
    } catch (e) {
      if (mounted) setState(() => _error = '無法開啟 PDF：$e');
    }
  }

  Widget _androidDocument(String path) {
    return SafeArea(
      child: Column(children: [
        Expanded(
          child: PageView.builder(
            controller: _pages,
            scrollDirection: Axis.vertical,
            itemCount: _count,
            onPageChanged: (index) {
              setState(() => _page = index);
              ReadingStats.instance.page();
              widget.book
                ..durChapterIndex = 0
                ..durChapterPos = index
                ..durChapterTitle = '第 ${index + 1} 頁';
              AppStore.instance.saveProgress(widget.book);
            },
            itemBuilder: (_, index) => InteractiveViewer(
              minScale: 1,
              maxScale: 5,
              child: Image(
                image: PdfPageImage(path, index),
                fit: BoxFit.contain,
                frameBuilder: (_, child, frame, __) =>
                    frame == null ? const Center(child: CircularProgressIndicator()) : child,
                errorBuilder: (_, error, __) => Center(child: Text('第 ${index + 1} 頁無法顯示')),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(children: [
            Text('${_page + 1} / $_count'),
            if (_count > 1)
              Expanded(
                  child: Slider(
                min: 0,
                max: (_count - 1).toDouble(),
                value: _page.toDouble(),
                onChanged: (value) => _pages!.jumpToPage(value.round()),
              )),
          ]),
        ),
      ]),
    );
  }

  Future<void> _savePos() async {
    try {
      final y = await _web?.getScrollY();
      if (y == null) return;
      final b = widget.book
        ..durChapterPos = y
        ..durChapterIndex = 0
        ..durChapterTitle = '全文'
        ..lastReadTime = DateTime.now().millisecondsSinceEpoch;
      if (AppStore.instance.inShelf(b)) await AppStore.instance.saveShelf();
    } catch (_) {}
  }

  @override
  void dispose() {
    _pages?.dispose();
    _savePos();
    ReadingStats.instance.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final path = _path;
    return PopScope(
      onPopInvokedWithResult: (_, __) => _savePos(),
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.book.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          actions: [
            IconButton(
              tooltip: tr('切換為漫畫模式'),
              icon: const Icon(Icons.auto_stories_outlined),
              onPressed: () async {
                await PdfModeStore.setMangaMode(widget.book.bookUrl, true);
                if (!Platform.isAndroid) widget.book.durChapterPos = 0;
                if (!context.mounted) return;
                Navigator.pushReplacement(
                  context,
                  MaterialPageRoute(
                    builder: (_) => MangaPage(
                      book: widget.book,
                      chapters: [BookChapter(widget.book.name, 'local://pdf', 0)],
                      index: 0,
                    ),
                  ),
                );
              },
            ),
          ],
        ),
        body: _error != null
            ? Center(child: Text(_error!))
            : path == null
                ? const Center(child: CircularProgressIndicator())
                : path.isEmpty
                    ? const Center(child: Text('PDF 檔案不見了，請重新匯入'))
                    : Platform.isAndroid
                        ? _androidDocument(path)
                        : !BrowserPage.supported
                            ? const Center(child: Text('此平台不支援 PDF 檢視'))
                            : InAppWebView(
                                initialSettings: InAppWebViewSettings(
                                  allowingReadAccessTo: WebUri('file://${File(path).parent.path}/'),
                                  allowFileAccess: true,
                                  allowFileAccessFromFileURLs: true,
                                ),
                                initialUrlRequest: URLRequest(url: WebUri('file://$path')),
                                onWebViewCreated: (c) => _web = c,
                                onLoadStop: (c, _) async {
                                  if (_restored) return;
                                  _restored = true;
                                  final y = widget.book.durChapterPos;
                                  if (y > 0) {
                                    await Future.delayed(const Duration(milliseconds: 400));
                                    await c.scrollTo(x: 0, y: y, animated: false);
                                  }
                                },
                                onScrollChanged: (_, __, ___) => ReadingStats.instance.page(),
                              ),
      ),
    );
  }
}
