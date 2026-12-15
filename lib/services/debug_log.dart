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

class DebugLogPage extends StatefulWidget {
  const DebugLogPage({super.key});
  @override
  State<DebugLogPage> createState() => _DebugLogPageState();
}

class _DebugLogPageState extends State<DebugLogPage> {
  String _text = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final t = await DebugLog.instance.fullText();
    if (mounted) setState(() => _text = t);
  }

  @override
  Widget build(BuildContext context) {
    final lines = _text.trim().isEmpty ? <String>[] : _text.trim().split('\n');
    return Scaffold(
      appBar: AppBar(title: const Text('朗讀／聽書紀錄'), actions: [
        IconButton(
          tooltip: '複製全部',
          icon: const Icon(Icons.copy_all_outlined),
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: _text));
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已複製，貼給開發者即可')));
            }
          },
        ),
        IconButton(
          tooltip: '清除',
          icon: const Icon(Icons.delete_outline),
          onPressed: () async {
            await DebugLog.instance.clear();
            _load();
          },
        ),
      ]),
      body: lines.isEmpty
          ? const Center(child: Text('還沒有紀錄。開始朗讀或聽書後再回來看。'))
          : ListView.builder(
              reverse: true,
              padding: const EdgeInsets.all(12),
              itemCount: lines.length,
              itemBuilder: (_, i) => Text(lines[lines.length - 1 - i],
                  style: const TextStyle(fontFamily: 'Menlo', fontSize: 11, height: 1.4)),
            ),
    );
  }
}
