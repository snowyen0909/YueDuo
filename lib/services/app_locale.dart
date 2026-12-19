// App 介面語言管理：支援繁體中文（預設）與簡體中文，
// 介面轉簡體時先套用常用術語對照，再透過 OpenCC 繁→簡字典轉換並快取。

import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';

import '../store.dart';
import 'chinese_convert.dart';

class AppLocale {
  AppLocale._();
  static final instance = AppLocale._();

  static const system = 'system';
  static const zhHant = 'zh_Hant';
  static const zhHans = 'zh_Hans';

  static String get code {
    final v = AppStore.instance.getS('appLanguage');
    if (v == zhHans || v == zhHant) return v;
    return system;
  }

  static bool _systemIsSimplified() {
    final sys = PlatformDispatcher.instance.locale;
    if (sys.languageCode.toLowerCase() != 'zh') return false;
    final sc = sys.scriptCode?.toLowerCase();
    if (sc == 'hans') return true;
    if (sc == 'hant') return false;
    final cc = sys.countryCode?.toUpperCase();
    return cc == 'CN' || cc == 'SG' || cc == 'MY';
  }

  static bool get isSimplified => switch (code) {
        zhHans => true,
        zhHant => false,
        _ => _systemIsSimplified(),
      };

  static String get displayLabel => switch (code) {
        zhHans => '簡體中文',
        zhHant => '繁體中文',
        _ => '跟隨系統',
      };

  static Locale get locale => isSimplified
      ? const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans', countryCode: 'CN')
      : const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant', countryCode: 'TW');

  static const supportedLocales = [
    Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant', countryCode: 'TW'),
    Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans', countryCode: 'CN'),
  ];

  // 台灣介面用語 → 簡體常用介面用語（優先於逐字 OpenCC 轉換）
  static const _uiTerms = <String, String>{
    '檔案 App': '文件 App',
    '導覽列': '导航栏',
    '資料夾': '文件夹',
    '上下捲動': '上下滚动',
    '自動捲動': '自动滚动',
    '捲動': '滚动',
    '全螢幕': '全屏',
    '螢幕': '屏幕',
    '影片': '视频',
    '音訊': '音频',
    '快取': '缓存',
    '預設': '默认',
    '雲碟': '云盘',
    '檔案': '文件',
    '設定': '设置',
    '搜尋': '搜索',
    '連結': '链接',
    '匯入': '导入',
    '匯出': '导出',
    '網路': '网络',
    '裝置': '设备',
    '介面': '界面',
    '軟體': '软件',
    '相容': '兼容',
    '紀錄': '记录',
    '資訊': '信息',
    '字級': '字号',
    '剪貼簿': '剪贴板',
    '伺服器': '服务器',
    '圖示': '图标',
    '點選': '点选',
    '程式': '程序',
    '帳密': '账密',
    '倍速': '倍速',
    '繁體中文': '繁体中文',
    '簡體中文': '简体中文',
    '字體': '字体',
    '繁體': '繁体',
    '簡體': '简体',
  };

  final _cache = <String, String>{};

  Future<void> ensure() async {
    if (!isSimplified) return;
    try {
      await ChineseConvert.instance.ensureT2S();
    } catch (_) {}
  }

  Future<void> setLanguage(String lang) async {
    final target = (lang == zhHans || lang == zhHant) ? lang : system;
    if (target == zhHans || (target == system && _systemIsSimplified())) {
      try {
        await ChineseConvert.instance.ensureT2S();
      } catch (_) {}
    }
    _cache.clear();
    await AppStore.instance.set('appLanguage', target);
  }

  String translate(String text) {
    if (!isSimplified || text.isEmpty) return text;
    final cached = _cache[text];
    if (cached != null) return cached;
    var out = text;
    for (final e in _uiTerms.entries) {
      if (out.contains(e.key)) {
        out = out.replaceAll(e.key, e.value);
      }
    }
    out = ChineseConvert.instance.convertT2S(out);
    if (_cache.length < 2000) _cache[text] = out;
    return out;
  }
}

/// 介面文字語言轉換捷徑（繁體模式下 O(1) 原樣回傳）
String tr(String text) => AppLocale.instance.translate(text);
