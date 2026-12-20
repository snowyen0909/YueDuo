import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../models/book.dart';
import '../services/app_locale.dart';
import '../services/backup.dart';
import '../services/chapter_doc_parser.dart';
import '../services/chapter_patches.dart';
import '../services/chinese_convert.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';

/// 顯示「替換／插入章節（未刪減管理）」面板。
/// 支援單檔（散張）、多檔、或整包 ZIP 匯入（.doc / .docx / .txt / .md / .rtf / .zip），
/// 並在套用前提供自動配對與預覽確認；回傳 true 表示有異動。
Future<bool> showChapterPatchManager(
  BuildContext context,
  Book book,
  List<BookChapter> chapters, {
  int? currentChapterIndex,
}) async {
  await ChapterPatchStore.instance.loadBook(book);
  if (!context.mounted) return false;
  final rawToc = chapters.where((c) => !ChapterPatchStore.isInsertedChapter(c)).toList();
  final currentRaw = (currentChapterIndex != null &&
          currentChapterIndex >= 0 &&
          currentChapterIndex < chapters.length &&
          !ChapterPatchStore.isInsertedChapter(chapters[currentChapterIndex]))
      ? chapters[currentChapterIndex]
      : null;

  final changed = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => _ChapterPatchManagerSheet(
      book: book,
      rawToc: rawToc,
      currentChapter: currentRaw,
    ),
  );
  if (changed == true) Backup.schedule();
  return changed == true;
}

class _ChapterPatchManagerSheet extends StatefulWidget {
  final Book book;
  final List<BookChapter> rawToc;
  final BookChapter? currentChapter;

  const _ChapterPatchManagerSheet({
    required this.book,
    required this.rawToc,
    this.currentChapter,
  });

  @override
  State<_ChapterPatchManagerSheet> createState() => _ChapterPatchManagerSheetState();
}

class _ChapterPatchManagerSheetState extends State<_ChapterPatchManagerSheet> {
  bool _busy = false;
  bool _changed = false;

  Future<void> _importFiles({bool zipOnly = false, bool forCurrentOnly = false}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final res = await FilePicker.pickFiles(
        allowMultiple: !zipOnly && !forCurrentOnly,
        type: zipOnly ? FileType.custom : FileType.any,
        allowedExtensions: zipOnly ? const ['zip'] : null,
        withData: true,
      );
      if (res == null || res.files.isEmpty) return;

      try {
        await ChineseConvert.instance.ensureT2S();
      } catch (_) {}

      final docs = <ImportedDocItem>[];
      var failedFiles = 0;
      for (final f in res.files) {
        final bytes = f.bytes ?? (f.path != null ? await File(f.path!).readAsBytes() : null);
        if (bytes == null || bytes.isEmpty) {
          failedFiles++;
          continue;
        }
        try {
          docs.addAll(extractChapterDocs(f.name, bytes));
        } catch (_) {
          failedFiles++;
        }
      }

      if (!mounted) return;
      if (docs.isEmpty) {
        toast(context, failedFiles > 0 ? '無法解析所選檔案（支援 doc / docx / txt / zip）' : '沒有讀到文字內容');
        return;
      }

      // 若是從閱讀頁點「替換本章」且只選了 1 個章節，直接鎖定當前章節替換
      if (forCurrentOnly && widget.currentChapter != null && docs.length == 1) {
        final cur = widget.currentChapter!;
        final doc = docs.first;
        final ok = await showDialog<bool>(
          context: context,
          builder: (d) => AlertDialog(
            title: Text(tr('替換本章？')),
            content: Text(tr('將「${cur.title}」替換為「${doc.sourceFile}」（約 ${doc.content.length} 字）？')),
            actions: [
              TextButton(onPressed: () => Navigator.pop(d, false), child: Text(tr('取消'))),
              FilledButton(onPressed: () => Navigator.pop(d, true), child: Text(tr('替換'))),
            ],
          ),
        );
        if (ok == true) {
          await ChapterPatchStore.instance.applyReplace(
            widget.book,
            cur,
            doc.content,
            sourceFile: doc.sourceFile,
          );
          _changed = true;
          if (mounted) toast(context, '已替換「${cur.title}」');
        }
        return;
      }

      final plan = buildPatchPlan(docs, widget.rawToc);
      final confirmed = await showModalBottomSheet<bool>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (_) => _PatchPreviewSheet(
          book: widget.book,
          rawToc: widget.rawToc,
          plan: plan,
        ),
      );
      if (confirmed == true) {
        final (rep, ins) = await ChapterPatchStore.instance.applyPlan(widget.book, plan, widget.rawToc);
        if (rep > 0 || ins > 0) {
          _changed = true;
          if (mounted) {
            final msg = [
              if (rep > 0) '替換 $rep 章',
              if (ins > 0) '插入 $ins 章',
            ].join('、');
            toast(context, '已套用：$msg');
          }
        }
      }
    } catch (e) {
      if (mounted) toast(context, '匯入失敗：${friendlyError(e)}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pasteReplaceCurrent() async {
    final cur = widget.currentChapter;
    if (cur == null) return;
    final ctrl = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(tr('貼上未刪減正文')),
        content: SizedBox(
          width: double.maxFinite,
          child: TextField(
            controller: ctrl,
            maxLines: 10,
            minLines: 6,
            decoration: InputDecoration(
              hintText: tr('貼上「${cur.title}」的完整正文'),
              border: const OutlineInputBorder(),
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: Text(tr('取消'))),
          FilledButton(
            onPressed: () => Navigator.pop(d, ctrl.text.trim()),
            child: Text(tr('套用')),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (text == null || text.isEmpty) return;
    await ChapterPatchStore.instance.applyReplace(
      widget.book,
      cur,
      text,
      sourceFile: '手動貼上',
    );
    _changed = true;
    if (mounted) toast(context, '已替換「${cur.title}」');
  }

  Future<void> _clearAll() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(tr('還原全部章節？')),
        content: Text(tr('會移除本書所有已替換與已插入的未刪減章節，恢復書源原版。')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: Text(tr('取消'))),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: Text(tr('全部還原'))),
        ],
      ),
    );
    if (ok == true) {
      await ChapterPatchStore.instance.clearBook(widget.book);
      _changed = true;
      if (mounted) toast(context, '已還原全部章節');
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.pop(context, _changed);
      },
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.8,
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 12, 8),
            child: Row(children: [
              Expanded(
                child: Text(tr('替換章節'), style: Theme.of(context).textTheme.titleLarge),
              ),
              if (_busy)
                const Padding(
                  padding: EdgeInsets.only(right: 12),
                  child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                ),
              IconButton(
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.pop(context, _changed),
              ),
            ]),
          ),
          // 匯入按鈕列：散張／多張檔案、整包 ZIP、以及（閱讀中）替換本章
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: Wrap(spacing: 8, runSpacing: 8, children: [
              FilledButton.icon(
                icon: const Icon(Icons.upload_file_outlined, size: 18),
                label: Text(tr('選單檔／多檔')),
                onPressed: _busy ? null : () => _importFiles(),
              ),
              FilledButton.tonalIcon(
                icon: const Icon(Icons.folder_zip_outlined, size: 18),
                label: Text(tr('匯入 ZIP')),
                onPressed: _busy ? null : () => _importFiles(zipOnly: true),
              ),
              if (widget.currentChapter != null) ...[
                OutlinedButton.icon(
                  icon: const Icon(Icons.find_replace, size: 18),
                  label: Text(tr('替換本章')),
                  onPressed: _busy ? null : () => _importFiles(forCurrentOnly: true),
                ),
                OutlinedButton.icon(
                  icon: const Icon(Icons.content_paste_outlined, size: 18),
                  label: Text(tr('貼上正文')),
                  onPressed: _busy ? null : _pasteReplaceCurrent,
                ),
              ],
            ]),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListenableBuilder(
              listenable: ChapterPatchStore.instance,
              builder: (_, __) {
                final patches = ChapterPatchStore.instance.patchesOf(widget.book);
                if (patches.isEmpty) {
                  return EmptyHint(
                    icon: Icons.auto_fix_high_outlined,
                    title: tr('尚未替換任何章節'),
                    message: tr('支援 .doc、.docx、.txt、.zip，可散張、多選或整包匯入'),
                  );
                }
                final sorted = List<ChapterPatch>.from(patches)
                  ..sort((a, b) => (a.chapterNum ?? 1 << 30).compareTo(b.chapterNum ?? 1 << 30));
                return Column(children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 6, 8, 2),
                    child: Row(children: [
                      Text(
                        tr('已套用 ${sorted.length} 章'),
                        style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
                      ),
                      const Spacer(),
                      TextButton(
                        onPressed: _clearAll,
                        child: Text(tr('全部還原')),
                      ),
                    ]),
                  ),
                  Expanded(
                    child: ListView.separated(
                      itemCount: sorted.length,
                      separatorBuilder: (_, __) => const Divider(indent: 16, height: 1),
                      itemBuilder: (_, i) {
                        final p = sorted[i];
                        return ListTile(
                          dense: true,
                          title: Row(children: [
                            Tag(
                              p.isInsert ? tr('已插入') : tr('已替換'),
                              color: p.isInsert ? cs.tertiaryContainer : cs.primaryContainer,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(p.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                            ),
                          ]),
                          subtitle: p.sourceFile.isEmpty
                              ? null
                              : Text(p.sourceFile, maxLines: 1, overflow: TextOverflow.ellipsis),
                          trailing: IconButton(
                            tooltip: p.isInsert ? tr('刪除') : tr('還原原版'),
                            icon: Icon(p.isInsert ? Icons.delete_outline : Icons.restore, size: 20),
                            onPressed: () async {
                              await ChapterPatchStore.instance.removePatch(widget.book, p.id);
                              _changed = true;
                            },
                          ),
                        );
                      },
                    ),
                  ),
                ]);
              },
            ),
          ),
        ]),
      ),
    );
  }
}

/// 匯入配對預覽與確認視窗
class _PatchPreviewSheet extends StatefulWidget {
  final Book book;
  final List<BookChapter> rawToc;
  final List<PatchPlanItem> plan;

  const _PatchPreviewSheet({
    required this.book,
    required this.rawToc,
    required this.plan,
  });

  @override
  State<_PatchPreviewSheet> createState() => _PatchPreviewSheetState();
}

class _PatchPreviewSheetState extends State<_PatchPreviewSheet> {
  void _toggleSelect(PatchPlanItem item, bool value) {
    setState(() {
      item.selected = value;
      // 同章衝突時，勾選其中一筆自動取消同目標的另一筆
      if (value && item.action == PatchPlanAction.replace && item.targetIndex != null) {
        for (final other in widget.plan) {
          if (other != item &&
              other.action == PatchPlanAction.replace &&
              other.targetIndex == item.targetIndex) {
            other.selected = false;
          }
        }
      }
    });
  }

  Future<void> _editTarget(PatchPlanItem item) async {
    final result = await showModalBottomSheet<(PatchPlanAction, int?)>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _PickChapterTargetSheet(
        rawToc: widget.rawToc,
        initialAction: item.action,
        initialIndex: item.action == PatchPlanAction.replace ? item.targetIndex : item.insertAfterIndex,
      ),
    );
    if (result == null) return;
    setState(() {
      item.action = result.$1;
      if (result.$1 == PatchPlanAction.replace) {
        item.targetIndex = result.$2;
        item.insertAfterIndex = null;
      } else {
        item.insertAfterIndex = result.$2;
        item.targetIndex = null;
      }
      item.selected = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final selectedCount = widget.plan.where((e) => e.selected).length;
    final repCount = widget.plan.where((e) => e.selected && e.action == PatchPlanAction.replace).length;
    final insCount = widget.plan.where((e) => e.selected && e.action == PatchPlanAction.insert).length;
    final conflicts = widget.plan.where((e) => e.hasConflict).length;

    return SizedBox(
      height: MediaQuery.of(context).size.height * 0.85,
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 12, 6),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(tr('匯入預覽確認'), style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 2),
                Text(
                  tr('共 ${widget.plan.length} 章 · 替換 $repCount、插入 $insCount${conflicts > 0 ? '、同章衝突 $conflicts' : ''}'),
                  style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
                ),
              ]),
            ),
            IconButton(
              icon: const Icon(Icons.close),
              onPressed: () => Navigator.pop(context, false),
            ),
          ]),
        ),
        const Divider(height: 1),
        Expanded(
          child: ListView.separated(
            itemCount: widget.plan.length,
            separatorBuilder: (_, __) => const Divider(indent: 52, height: 1),
            itemBuilder: (_, i) {
              final it = widget.plan[i];
              final isRep = it.action == PatchPlanAction.replace;
              final targetText = isRep
                  ? (it.targetIndex != null && it.targetIndex! < widget.rawToc.length
                      ? tr('替換：${widget.rawToc[it.targetIndex!].title}')
                      : tr('選擇替換章節'))
                  : (it.insertAfterIndex != null && it.insertAfterIndex! < widget.rawToc.length
                      ? tr('插入於：${widget.rawToc[it.insertAfterIndex!].title} 後')
                      : tr('插入於目錄尾端'));
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Checkbox(
                    value: it.selected,
                    onChanged: (v) => _toggleSelect(it, v ?? false),
                  ),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [
                        Expanded(
                          child: Text(
                            it.doc.displayTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          '${it.doc.content.length}字',
                          style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                        ),
                      ]),
                      const SizedBox(height: 4),
                      Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                        InkWell(
                          borderRadius: BorderRadius.circular(6),
                          onTap: () => _editTarget(it),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: isRep ? cs.primaryContainer : cs.tertiaryContainer,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Row(mainAxisSize: MainAxisSize.min, children: [
                              ConstrainedBox(
                                constraints: const BoxConstraints(maxWidth: 210),
                                child: Text(
                                  targetText,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    color: isRep ? cs.onPrimaryContainer : cs.onTertiaryContainer,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 2),
                              Icon(Icons.edit_outlined,
                                  size: 12,
                                  color: isRep ? cs.onPrimaryContainer : cs.onTertiaryContainer),
                            ]),
                          ),
                        ),
                        if (it.hasConflict)
                          Tag(tr('同章衝突'), color: cs.errorContainer),
                        if (it.doc.isMergedRange)
                          Tag(tr('合章 ${it.doc.chapterNum}-${it.doc.rangeEndNum}'), color: cs.secondaryContainer),
                      ]),
                    ]),
                  ),
                ]),
              );
            },
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: SizedBox(
              width: double.infinity,
              height: 46,
              child: FilledButton(
                onPressed: selectedCount == 0 ? null : () => Navigator.pop(context, true),
                child: Text(tr('確認套用（已選 $selectedCount 章）')),
              ),
            ),
          ),
        ),
      ]),
    );
  }
}

/// 手動指定某個匯入檔要「替換哪一章」或「插入在哪一章後面」
class _PickChapterTargetSheet extends StatefulWidget {
  final List<BookChapter> rawToc;
  final PatchPlanAction initialAction;
  final int? initialIndex;

  const _PickChapterTargetSheet({
    required this.rawToc,
    required this.initialAction,
    this.initialIndex,
  });

  @override
  State<_PickChapterTargetSheet> createState() => _PickChapterTargetSheetState();
}

class _PickChapterTargetSheetState extends State<_PickChapterTargetSheet> {
  late PatchPlanAction _action = widget.initialAction;
  String _q = '';

  @override
  Widget build(BuildContext context) {
    final q = _q.trim().toLowerCase();
    final filtered = <int>[
      for (var i = 0; i < widget.rawToc.length; i++)
        if (q.isEmpty ||
            widget.rawToc[i].title.toLowerCase().contains(q) ||
            '${i + 1}'.contains(q))
          i,
    ];
    return SizedBox(
      height: MediaQuery.of(context).size.height * 0.78,
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: SegmentedButton<PatchPlanAction>(
            showSelectedIcon: false,
            segments: [
              ButtonSegment(value: PatchPlanAction.replace, label: Text(tr('替換指定章節'))),
              ButtonSegment(value: PatchPlanAction.insert, label: Text(tr('插入到該章後面'))),
            ],
            selected: {_action},
            onSelectionChanged: (v) => setState(() => _action = v.first),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: TextField(
            decoration: InputDecoration(
              hintText: tr('搜尋章號或章名'),
              prefixIcon: const Icon(Icons.search, size: 20),
              isDense: true,
            ),
            onChanged: (v) => setState(() => _q = v),
          ),
        ),
        if (_action == PatchPlanAction.insert)
          ListTile(
            dense: true,
            leading: const Icon(Icons.vertical_align_bottom, size: 18),
            title: Text(tr('插入在目錄最尾端')),
            onTap: () => Navigator.pop(context, (_action, null)),
          ),
        const Divider(height: 1),
        Expanded(
          child: ListView.builder(
            itemExtent: 46,
            itemCount: filtered.length,
            itemBuilder: (_, idx) {
              final i = filtered[idx];
              return ListTile(
                dense: true,
                selected: i == widget.initialIndex,
                title: Text('${i + 1}. ${widget.rawToc[i].title}',
                    maxLines: 1, overflow: TextOverflow.ellipsis),
                onTap: () => Navigator.pop(context, (_action, i)),
              );
            },
          ),
        ),
      ]),
    );
  }
}
