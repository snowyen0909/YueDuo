import 'package:flutter/material.dart';

/// 全 App 的視覺風格：暖色紙張感、柔和圓角、低對比陰影。
class AppTheme {
  static const seed = Color(0xFFB4663F); // 赤陶色

  /// 只有截圖測試會設定（載入思源黑體）；正式 App 用系統字型
  static String? fontFamily;

  static ThemeData light() => _build(Brightness.light);
  static ThemeData dark() => _build(Brightness.dark);

  static ThemeData _build(Brightness b) {
    final isDark = b == Brightness.dark;
    var scheme = ColorScheme.fromSeed(seedColor: seed, brightness: b);
    scheme = scheme.copyWith(
      surface: isDark ? const Color(0xFF16130F) : const Color(0xFFFBF8F3),
      surfaceContainerLowest: isDark ? const Color(0xFF120F0C) : Colors.white,
      surfaceContainerLow: isDark ? const Color(0xFF1E1A16) : const Color(0xFFF6F1EA),
      surfaceContainer: isDark ? const Color(0xFF231F1A) : const Color(0xFFF1EBE2),
      surfaceContainerHigh: isDark ? const Color(0xFF2A251F) : const Color(0xFFEBE4D9),
      surfaceContainerHighest: isDark ? const Color(0xFF332D26) : const Color(0xFFE4DCCF),
    );
    final base = ThemeData(colorScheme: scheme, useMaterial3: true, brightness: b, fontFamily: fontFamily);
    final t = base.textTheme;
    return base.copyWith(
      scaffoldBackgroundColor: scheme.surface,
      textTheme: t.copyWith(
        headlineMedium: t.headlineMedium?.copyWith(fontWeight: FontWeight.w700, letterSpacing: 0.5),
        titleLarge: t.titleLarge?.copyWith(fontWeight: FontWeight.w700),
        titleMedium: t.titleMedium?.copyWith(fontWeight: FontWeight.w600),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: scheme.surface,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0.5,
        centerTitle: false,
        titleTextStyle: t.titleLarge?.copyWith(fontWeight: FontWeight.w700, color: scheme.onSurface),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: scheme.surfaceContainerLow,
        indicatorColor: scheme.primaryContainer,
        height: 66,
        labelTextStyle: WidgetStatePropertyAll(t.labelSmall?.copyWith(fontWeight: FontWeight.w600)),
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        color: scheme.surfaceContainerLow,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
      chipTheme: ChipThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        side: BorderSide.none,
        backgroundColor: scheme.surfaceContainer,
        selectedColor: scheme.primaryContainer,
        labelStyle: t.labelMedium,
      ),
      listTileTheme: const ListTileThemeData(contentPadding: EdgeInsets.symmetric(horizontal: 20)),
      dividerTheme: DividerThemeData(color: scheme.outlineVariant.withValues(alpha: 0.4), space: 1),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: scheme.surfaceContainerLow,
        showDragHandle: true,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: scheme.surfaceContainer,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );
  }
}

/// 次要按鈕：中性底色，避免一整片主題色
ButtonStyle neutralButton(ColorScheme cs, {double height = 44}) => FilledButton.styleFrom(
      backgroundColor: cs.surfaceContainerHighest,
      foregroundColor: cs.onSurface,
      minimumSize: Size(0, height),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    );

/// 錯誤訊息去掉 "Exception: " 之類的前綴
String friendlyError(Object e) => '$e'.replaceFirst(RegExp(r'^(Exception|FormatException|HttpException|ClientException):\s*'), '');

/// 閱讀器背景主題：(名稱, 背景, 文字)
const readerThemes = <(String, Color, Color)>[
  ('羊皮紙', Color(0xFFF3E9D2), Color(0xFF3B3022)),
  ('象牙白', Color(0xFFFAF8F3), Color(0xFF2A2A2A)),
  ('護眼綠', Color(0xFFD5E8D4), Color(0xFF223024)),
  ('淡藍', Color(0xFFDDE8F0), Color(0xFF1F2B36)),
  ('暖灰', Color(0xFF3A3632), Color(0xFFCFC6B8)),
  ('夜間', Color(0xFF121212), Color(0xFF8E8E8E)),
];
