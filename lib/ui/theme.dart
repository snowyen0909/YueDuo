import 'package:flutter/material.dart';

/// 「墨與紙」：紙張底色、墨色文字、朱砂紅點綴。
class AppTheme {
  /// 只有截圖測試會設定（載入思源黑體）；正式 App 用系統字型
  static String? fontFamily;

  // 紙
  static const paper = Color(0xFFF3EEE5);
  static const paperCard = Color(0xFFFBF8F2);
  static const paperDeep = Color(0xFFE9E2D6);
  // 墨
  static const ink = Color(0xFF1F1B17);
  static const inkSoft = Color(0xFF6F665B);
  // 朱砂
  static const cinnabar = Color(0xFFB5452F);

  // 夜
  static const night = Color(0xFF121110);
  static const nightCard = Color(0xFF1C1A17);
  static const nightDeep = Color(0xFF26231F);
  static const moon = Color(0xFFECE4D6);
  static const moonSoft = Color(0xFFA0968A);
  static const ember = Color(0xFFE07A5F);

  static ThemeData light() => _build(Brightness.light);
  static ThemeData dark() => _build(Brightness.dark);

  static ThemeData _build(Brightness b) {
    final d = b == Brightness.dark;
    final bg = d ? night : paper;
    final card = d ? nightCard : paperCard;
    final deep = d ? nightDeep : paperDeep;
    final fg = d ? moon : ink;
    final fgSoft = d ? moonSoft : inkSoft;
    final accent = d ? ember : cinnabar;

    final scheme = ColorScheme.fromSeed(seedColor: cinnabar, brightness: b).copyWith(
      primary: accent,
      onPrimary: Colors.white,
      primaryContainer: accent.withValues(alpha: d ? 0.25 : 0.12),
      onPrimaryContainer: d ? const Color(0xFFFFD9CE) : const Color(0xFF5A1C10),
      secondaryContainer: deep,
      onSecondaryContainer: fg,
      tertiaryContainer: d ? const Color(0xFF2C3329) : const Color(0xFFE2E6D8),
      surface: bg,
      onSurface: fg,
      onSurfaceVariant: fgSoft,
      surfaceContainerLowest: d ? Colors.black : Colors.white,
      surfaceContainerLow: card,
      surfaceContainer: card,
      surfaceContainerHigh: deep,
      surfaceContainerHighest: d ? const Color(0xFF302C27) : const Color(0xFFDFD6C8),
      outline: fgSoft.withValues(alpha: 0.6),
      outlineVariant: d ? const Color(0xFF34302A) : const Color(0xFFDDD4C6),
      inverseSurface: d ? moon : ink,
      onInverseSurface: d ? ink : moon,
    );
    final base = ThemeData(colorScheme: scheme, useMaterial3: true, brightness: b, fontFamily: fontFamily);
    final t = base.textTheme.apply(bodyColor: fg, displayColor: fg);
    return base.copyWith(
      scaffoldBackgroundColor: bg,
      textTheme: t.copyWith(
        displaySmall: t.displaySmall?.copyWith(fontWeight: FontWeight.w800, letterSpacing: 1, height: 1.2),
        headlineMedium: t.headlineMedium?.copyWith(fontWeight: FontWeight.w800, letterSpacing: 0.5, height: 1.25),
        headlineSmall: t.headlineSmall?.copyWith(fontWeight: FontWeight.w800, letterSpacing: 0.5),
        titleLarge: t.titleLarge?.copyWith(fontWeight: FontWeight.w800, letterSpacing: 0.3),
        titleMedium: t.titleMedium?.copyWith(fontWeight: FontWeight.w700),
        titleSmall: t.titleSmall?.copyWith(fontWeight: FontWeight.w700),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: bg,
        foregroundColor: fg,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: t.titleLarge?.copyWith(fontWeight: FontWeight.w800, color: fg),
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        color: card,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      ),
      chipTheme: ChipThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        side: BorderSide(color: scheme.outlineVariant),
        backgroundColor: card,
        selectedColor: fg,
        secondarySelectedColor: fg,
        labelStyle: t.labelLarge?.copyWith(color: fg),
        secondaryLabelStyle: t.labelLarge?.copyWith(color: bg),
        checkmarkColor: bg,
        padding: const EdgeInsets.symmetric(horizontal: 6),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          textStyle: TextStyle(fontWeight: FontWeight.w700, fontSize: 15, fontFamily: fontFamily),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: fg,
          side: BorderSide(color: scheme.outlineVariant),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        ),
      ),
      textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: accent)),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Colors.white : fgSoft),
        trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? accent : deep),
        trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: accent,
        inactiveTrackColor: deep,
        thumbColor: accent,
        trackHeight: 3,
        overlayShape: SliderComponentShape.noOverlay,
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(color: accent, linearTrackColor: deep),
      listTileTheme: ListTileThemeData(
        contentPadding: const EdgeInsets.symmetric(horizontal: 18),
        iconColor: fgSoft,
        titleTextStyle: t.bodyLarge?.copyWith(fontWeight: FontWeight.w600, color: fg),
        subtitleTextStyle: t.bodySmall?.copyWith(color: fgSoft),
      ),
      dividerTheme: DividerThemeData(color: scheme.outlineVariant, space: 1, thickness: 0.6),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: card,
        showDragHandle: true,
        dragHandleColor: scheme.outline,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      ),
      dialogTheme: DialogThemeData(backgroundColor: card, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24))),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: deep,
        hintStyle: TextStyle(color: fgSoft),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: d ? moon : ink,
        contentTextStyle: TextStyle(color: d ? ink : moon, fontSize: 14, fontFamily: fontFamily),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: SegmentedButton.styleFrom(
          selectedBackgroundColor: fg,
          selectedForegroundColor: bg,
          foregroundColor: fg,
          side: BorderSide(color: scheme.outlineVariant),
        ),
      ),
    );
  }
}

/// 次要按鈕：中性底色，避免一整片主題色
ButtonStyle neutralButton(ColorScheme cs, {double height = 44}) => FilledButton.styleFrom(
      backgroundColor: cs.surfaceContainerHigh,
      foregroundColor: cs.onSurface,
      minimumSize: Size(0, height),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    );

/// 錯誤訊息去掉 "Exception: " 之類的前綴
String friendlyError(Object e) => '$e'.replaceFirst(RegExp(r'^(Exception|FormatException|HttpException|ClientException):\s*'), '');

/// 閱讀器背景主題：(名稱, 背景, 文字)
const readerThemes = <(String, Color, Color)>[
  ('宣紙', Color(0xFFF2EBDD), Color(0xFF2E2620)),
  ('素白', Color(0xFFFAF8F4), Color(0xFF26231F)),
  ('竹青', Color(0xFFDDE6D5), Color(0xFF223024)),
  ('月白', Color(0xFFE1E8EE), Color(0xFF1E2A35)),
  ('檀褐', Color(0xFF3A322A), Color(0xFFD9CDBA)),
  ('夜墨', Color(0xFF111110), Color(0xFF8F8A82)),
];
