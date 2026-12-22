// 書籍資訊編輯面板：支援換本機封面／封面網址／清除封面、改書名、作者、標籤、資料夾、類型與簡介，
// 並自動鎖定已修改欄位避免重新整理詳情或換源時被書源覆蓋。

import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../models/book.dart';
import '../services/book_cache.dart';
import '../services/local_book.dart' show pdfBookType;
import '../store.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';

enum BookEditResult { saved, reset }

/// 開啟編輯書籍面板；回傳 [BookEditResult.saved] 或 [BookEditResult.reset]，取消回傳 null
Future<BookEditResult?> showBookEditSheet(BuildContext context, Book book) =>
    showModalBottomSheet<BookEditResult>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _BookEditSheet(book: book),
    );

class _BookEditSheet extends StatefulWidget {
  final Book book;
  const _BookEditSheet({required this.book});

  @override
  State<_BookEditSheet> createState() => _BookEditSheetState();
}

class _BookEditSheetState extends State<_BookEditSheet> {
  late final _name = TextEditingController(text: widget.book.name);
  late final _author = TextEditingController(text: widget.book.author);
  late final _kind = TextEditingController(text: widget.book.kind);
  late final _group = TextEditingController(text: widget.book.group);
  late final _intro = TextEditingController(text: widget.book.intro);
  late final _coverUrl = TextEditingController(
    text: widget.book.coverUrl.startsWith('localfile:') ? '' : widget.book.coverUrl,
  );

  late String _effectiveCover = widget.book.coverUrl;
  late int _type = widget.book.type;
  bool _pickingImage = false;
  bool _saving = false;

  static const _typeOptions = <(int value, String label)>[
    (0, '小說'),
    (2, '漫畫'),
    (1, '有聲'),
    (4, '影片'),
  ];

  @override
  void initState() {
    super.initState();
    _coverUrl.addListener(_onCoverUrlTyped);
  }

  @override
  void dispose() {
    _coverUrl.removeListener(_onCoverUrlTyped);
    _name.dispose();
    _author.dispose();
    _kind.dispose();
    _group.dispose();
    _intro.dispose();
    _coverUrl.dispose();
    super.dispose();
  }

  void _onCoverUrlTyped() {
    final text = _coverUrl.text.trim();
    if (text.isNotEmpty && text != _effectiveCover) {
      setState(() => _effectiveCover = text);
    } else if (text.isEmpty && !_effectiveCover.startsWith('localfile:')) {
      setState(() => _effectiveCover = '');
    }
  }

  Future<void> _pickLocalCover() async {
    setState(() => _pickingImage = true);
    try {
      final res = await FilePicker.pickFiles(type: FileType.image, withData: true);
      final file = res?.files.firstOrNull;
      if (file == null) return;
      final bytes = file.bytes ?? (file.path != null ? await File(file.path!).readAsBytes() : null);
      if (bytes == null || bytes.isEmpty) {
        if (mounted) toast(context, '讀不到選取的圖片');
        return;
      }
      final ext = file.extension?.isNotEmpty == true
          ? file.extension!
          : (file.name.contains('.') ? file.name.split('.').last : 'jpg');
      final savedUrl = await BookCache.saveCustomCover(widget.book, bytes, ext: ext);
      if (!mounted) return;
      setState(() {
        _effectiveCover = savedUrl;
        _coverUrl.clear();
      });
    } catch (e) {
      if (mounted) toast(context, '選取圖片失敗：${friendlyError(e)}');
    } finally {
      if (mounted) setState(() => _pickingImage = false);
    }
  }

  void _clearCover() {
    setState(() {
      _effectiveCover = '';
      _coverUrl.clear();
    });
  }

  Book get _previewBook => widget.book.copy()
    ..name = _name.text.trim().isEmpty ? widget.book.name : _name.text.trim()
    ..author = _author.text.trim()
    ..coverUrl = _effectiveCover;

  Future<void> _save() async {
    final nextName = _name.text.trim();
    if (nextName.isEmpty) {
      toast(context, '書名不能是空的');
      return;
    }
    setState(() => _saving = true);
    try {
      final b = widget.book;
      final nextAuthor = _author.text.trim();
      final nextKind = _kind.text.trim();
      final nextGroup = _group.text.trim();
      final nextIntro = _intro.text.trim();
      final nextCover = _effectiveCover.trim();

      if (nextName != b.name) {
        b.name = nextName;
        b.customFields.add('name');
      }
      if (nextAuthor != b.author) {
        b.author = nextAuthor;
        b.customFields.add('author');
      }
      if (nextKind != b.kind) {
        b.kind = nextKind;
        b.customFields.add('kind');
      }
      if (nextIntro != b.intro) {
        b.intro = nextIntro;
        b.customFields.add('intro');
      }
      if (nextCover != b.coverUrl) {
        b.coverUrl = nextCover;
        b.customFields.add('coverUrl');
      }
      if (_type != b.type) {
        b.type = _type;
        b.customFields.add('type');
      }
      b.group = nextGroup;

      await AppStore.instance.updateBook(b);
      if (mounted) Navigator.pop(context, BookEditResult.saved);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _resetDefaults() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('還原書源預設資訊？'),
        content: const Text('將解除自訂書名、封面、作者與簡介的鎖定，並重新從書源載入原始資料。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('還原')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    widget.book.customFields.clear();
    if (widget.book.coverUrl.startsWith('localfile:custom_cover_')) {
      widget.book.coverUrl = '';
    }
    await AppStore.instance.updateBook(widget.book);
    if (mounted) Navigator.pop(context, BookEditResult.reset);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final folders = AppStore.instance.folders;
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final isLocalCover = _effectiveCover.startsWith('localfile:');
    final canChangeType = widget.book.type != pdfBookType;

    return Container(
      height: MediaQuery.of(context).size.height * 0.88,
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: Column(children: [
        const SizedBox(height: 10),
        Container(
          width: 36,
          height: 4,
          decoration: BoxDecoration(color: cs.outlineVariant, borderRadius: BorderRadius.circular(2)),
        ),
        // 頂部標題列：取消 / 編輯書籍 / 儲存
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: Row(children: [
            TextButton(
              onPressed: _saving ? null : () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            const Expanded(
              child: Text(
                '編輯書籍',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
              ),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              ),
              onPressed: _saving ? null : _save,
              child: const Text('儲存'),
            ),
          ]),
        ),
        const Divider(height: 1),
        Expanded(
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(20, 16, 20, 24 + bottomInset),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              // ── 封面區塊 ──
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: cs.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                  GestureDetector(
                    onTap: _pickingImage ? null : _pickLocalCover,
                    child: Stack(children: [
                      BookCover(book: _previewBook, width: 76, radius: 8),
                      if (_pickingImage)
                        Positioned.fill(
                          child: Container(
                            decoration: BoxDecoration(
                              color: Colors.black45,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: const Center(
                              child: SizedBox(
                                width: 22,
                                height: 22,
                                child: CircularProgressIndicator(strokeWidth: 2.2, color: Colors.white),
                              ),
                            ),
                          ),
                        ),
                    ]),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Text('書籍封面', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                      const SizedBox(height: 4),
                      Text(
                        isLocalCover
                            ? '已套用本機圖片（支援備份）'
                            : (_effectiveCover.isEmpty ? '使用預設線裝封面' : '使用網路圖片封面'),
                        style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
                      ),
                      const SizedBox(height: 10),
                      Wrap(spacing: 8, runSpacing: 8, children: [
                        FilledButton.tonalIcon(
                          style: FilledButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                          ),
                          onPressed: _pickingImage ? null : _pickLocalCover,
                          icon: const Icon(Icons.photo_library_outlined, size: 17),
                          label: const Text('選擇圖片'),
                        ),
                        if (_effectiveCover.isNotEmpty)
                          OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                            ),
                            onPressed: _clearCover,
                            child: const Text('清除'),
                          ),
                      ]),
                    ]),
                  ),
                ]),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _coverUrl,
                keyboardType: TextInputType.url,
                autocorrect: false,
                decoration: InputDecoration(
                  labelText: '封面圖片網址',
                  hintText: isLocalCover ? '已選本機圖片，輸入網址可覆蓋' : 'https://...',
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                  suffixIcon: _coverUrl.text.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.clear, size: 18),
                          onPressed: () {
                            _coverUrl.clear();
                            if (!isLocalCover) setState(() => _effectiveCover = '');
                          },
                        ),
                ),
              ),
              const SizedBox(height: 14),
              // ── 書名與作者 ──
              TextField(
                controller: _name,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: '書名',
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _author,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: '作者',
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _kind,
                decoration: InputDecoration(
                  labelText: '標籤／分類',
                  hintText: '以逗號分隔，例如：奇幻,連載中',
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
              ),
              const SizedBox(height: 14),
              // ── 書架資料夾 ──
              TextField(
                controller: _group,
                decoration: InputDecoration(
                  labelText: '書架資料夾',
                  hintText: '留空代表放在書架主頁',
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
              ),
              if (folders.isNotEmpty) ...[
                const SizedBox(height: 8),
                Wrap(spacing: 8, runSpacing: 6, children: [
                  ChoiceChip(
                    label: const Text('無資料夾'),
                    selected: _group.text.trim().isEmpty,
                    onSelected: (_) => setState(() => _group.clear()),
                  ),
                  for (final f in folders)
                    ChoiceChip(
                      label: Text(f),
                      selected: _group.text.trim() == f,
                      onSelected: (_) => setState(() => _group.text = f),
                    ),
                ]),
              ],
              // ── 書籍類型 ──
              if (canChangeType) ...[
                const SizedBox(height: 16),
                Text('書籍類型', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: cs.onSurfaceVariant)),
                const SizedBox(height: 8),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  for (final (val, label) in _typeOptions)
                    ChoiceChip(
                      label: Text(label),
                      selected: _type == val,
                      onSelected: (_) => setState(() => _type = val),
                    ),
                ]),
              ],
              const SizedBox(height: 16),
              // ── 簡介 ──
              TextField(
                controller: _intro,
                maxLines: 5,
                minLines: 3,
                decoration: InputDecoration(
                  labelText: '簡介',
                  alignLabelWithHint: true,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
              ),
              if (widget.book.origin != 'local' && widget.book.customFields.isNotEmpty) ...[
                const SizedBox(height: 20),
                OutlinedButton.icon(
                  onPressed: _resetDefaults,
                  icon: const Icon(Icons.restore, size: 18),
                  label: const Text('還原書源預設資訊'),
                ),
              ],
            ]),
          ),
        ),
      ]),
    );
  }
}
