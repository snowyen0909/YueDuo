// 朗讀／聽書的診斷紀錄：記下每一步和 App 前後台切換，方便找出在手機上才會發生的問題。

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

class DebugLog extends ChangeNotifier {
  DebugLog._();
  static final instance = DebugLog._();

  final lines = <String>[];
  File? _file;
  bool _opening = false;

  static void add(String tag, String msg) => instance._add(tag, msg);

  void _add(String tag, String msg) {
    final t = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final line = '${two(t.hour)}:${two(t.minute)}:${two(t.second)}.${t.millisecond.toString().padLeft(3, '0')} [$tag] $msg';
    lines.add(line);
    if (lines.length > 600) lines.removeRange(0, lines.length - 500);
    if (kDebugMode && !Platform.environment.containsKey('FLUTTER_TEST')) debugPrint(line);
    _append(line);
    notifyListeners();
  }

  Future<void> _append(String line) async {
    try {
      if (_file == null) {
        if (_opening) return;
        _opening = true;
        final dir = await getApplicationSupportDirectory();
        _file = File('${dir.path}/debug_log.txt');
        // 上次的紀錄只留最後一段
        if (await _file!.exists() && await _file!.length() > 200000) await _file!.writeAsString('');
      }
      await _file!.writeAsString('$line\n', mode: FileMode.append, flush: false);
    } catch (_) {}
  }

  /// 連同上次執行留下的紀錄（App 被系統關掉時也看得到）
  Future<String> fullText() async {
    try {
      final dir = await getApplicationSupportDirectory();
      final f = File('${dir.path}/debug_log.txt');
      if (await f.exists()) return await f.readAsString();
    } catch (_) {}
    return lines.join('\n');
  }

  Future<void> clear() async {
    lines.clear();
    try {
      await _file?.writeAsString('');
    } catch (_) {}
    notifyListeners();
  }
}

/// 日誌頁：App 紀錄（朗讀、聽書、影片、WebView、通知…）與書源 JS 日誌
class DebugLogPage extends StatefulWidget {
  /// 0：App 紀錄；1：書源 JS
  final int initialTab;
  const DebugLogPage({super.key, this.initialTab = 0});
  @override
  State<DebugLogPage> createState() => _DebugLogPageState();
}

class _DebugLogPageState extends State<DebugLogPage> {
  String _app = '';
  late int _tab = widget.initialTab;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final t = await DebugLog.instance.fullText();
    if (mounted) setState(() => _app = t);
  }

  List<String> get _lines => _tab == 0
      ? (_app.trim().isEmpty ? <String>[] : _app.trim().split('\n'))
      : JsLogSource.lines();

  @override
  Widget build(BuildContext context) {
    final lines = _lines;
    final text = lines.join('\n');
    return Scaffold(
      appBar: AppBar(title: const Text('日誌'), actions: [
        IconButton(
          tooltip: '複製全部',
          icon: const Icon(Icons.copy_all_outlined),
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: text));
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已複製，貼給開發者即可')));
            }
          },
        ),
        IconButton(
          tooltip: '清除',
          icon: const Icon(Icons.delete_outline),
          onPressed: () async {
            if (_tab == 0) {
              await DebugLog.instance.clear();
              await _load();
            } else {
              JsLogSource.clear();
              setState(() {});
            }
          },
        ),
      ]),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: SizedBox(
            width: double.infinity,
            child: SegmentedButton<int>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: 0, label: Text('App（朗讀、聽書、影片）')),
                ButtonSegment(value: 1, label: Text('書源 JS')),
              ],
              selected: {_tab},
              onSelectionChanged: (v) => setState(() => _tab = v.first),
            ),
          ),
        ),
        Expanded(
          child: lines.isEmpty
              ? const Center(child: Text('沒有紀錄'))
              : ListView.builder(
                  reverse: true,
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                  itemCount: lines.length,
                  itemBuilder: (_, i) => SelectableText(lines[lines.length - 1 - i],
                      style: const TextStyle(fontFamily: 'Menlo', fontSize: 11, height: 1.4)),
                ),
        ),
      ]),
    );
  }
}

/// 書源 JS 日誌（由 JsEngine 提供；避免這裡直接相依引擎）
class JsLogSource {
  static List<String> Function() lines = () => const [];
  static void Function() clear = () {};
}
