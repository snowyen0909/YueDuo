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

  @override
  void initState() {
    super.initState();
    ReadingStats.instance.start(widget.book);
    LocalBook.pdfPath(widget.book).then((p) {
      if (!mounted) return;
      setState(() => _path = File(p).existsSync() ? p : '');
    });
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
                widget.book.durChapterPos = 0;
                if (!context.mounted) return;
                Navigator.pushReplacement(
                  context,
                  MaterialPageRoute(
                    builder: (_) => MangaPage(
                      book: widget.book,
                      chapters: [BookChapter(title: widget.book.name, url: 'local://pdf', index: 0)],
                      index: 0,
                    ),
                  ),
                );
              },
            ),
          ],
        ),
        body: path == null
            ? const Center(child: CircularProgressIndicator())
            : path.isEmpty
                ? const Center(child: Text('PDF 檔案不見了，請重新匯入'))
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
