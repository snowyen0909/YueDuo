// 自訂字體：從「檔案」選 TTF／OTF 匯入，存在 App 的文件資料夾，啟動時載入；閱讀頁可以選用。

import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../store.dart';

class CustomFont {
  final String family;
  final String name;
  final String file;
  const CustomFont(this.family, this.name, this.file);
  Map<String, String> toJson() => {'family': family, 'name': name, 'file': file};
}

class CustomFonts {
  CustomFonts._();
  static final instance = CustomFonts._();

  final _loaded = <String>{};

  List<CustomFont> get fonts => [
        for (final m in (AppStore.instance.get<List?>('customFonts') ?? const []).whereType<Map>())
          CustomFont('${m['family']}', '${m['name']}', '${m['file']}'),
      ];

  bool isLoaded(String family) => _loaded.contains(family);

  static Future<Directory> _dir() async {
    final d = Directory('${(await getApplicationDocumentsDirectory()).path}/fonts');
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  Future<void> _register(String family, Uint8List bytes) async {
    final loader = FontLoader(family)..addFont(Future.value(ByteData.sublistView(bytes)));
    await loader.load();
    _loaded.add(family);
  }

  /// App 啟動時載入所有匯入過的字體
  Future<void> loadAll() async {
    for (final f in fonts) {
      if (_loaded.contains(f.family)) continue;
      try {
        final file = File('${(await _dir()).path}/${f.file}');
        if (await file.exists()) await _register(f.family, await file.readAsBytes());
      } catch (_) {}
    }
  }

  /// 匯入一個字體檔；回傳字體名稱（取消時回傳 null）
  Future<String?> import() async {
    final r = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: const ['ttf', 'otf', 'ttc'], withData: true);
    final f = r?.files.firstOrNull;
    if (f == null) return null;
    final bytes = f.bytes ?? (f.path != null ? await File(f.path!).readAsBytes() : null);
    if (bytes == null) throw Exception('讀不到字體檔');
    return add(f.name, bytes);
  }

  Future<String> add(String fileName, Uint8List bytes) async {
    final id = DateTime.now().millisecondsSinceEpoch;
    final dot = fileName.lastIndexOf('.');
    final name = dot > 0 ? fileName.substring(0, dot) : fileName;
    final ext = dot > 0 ? fileName.substring(dot) : '.ttf';
    final family = 'userfont_$id';
    await _register(family, bytes);
    final file = '$id$ext';
    try {
      await File('${(await _dir()).path}/$file').writeAsBytes(bytes);
    } catch (_) {}
    await AppStore.instance.set('customFonts', [...fonts.map((e) => e.toJson()), CustomFont(family, name, file).toJson()]);
    return name;
  }

  Future<void> remove(CustomFont f) async {
    try {
      await File('${(await _dir()).path}/${f.file}').delete();
    } catch (_) {}
    final store = AppStore.instance;
    if (store.getS('readerFont') == f.family) await store.set('readerFont', '');
    if (store.getS('appFont') == f.family) await store.set('appFont', '');
    await store.set('customFonts', fonts.where((e) => e.family != f.family).map((e) => e.toJson()).toList());
  }
}
