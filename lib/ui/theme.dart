import 'package:flutter/material.dart';

/// 一組配色（日間、夜間各一套）
class Palette {
  final String name;
  final Color bg, card, deep, ink, inkSoft, accent;
  final Color nBg, nCard, nDeep, nInk, nInkSoft, nAccent;

  /// 下方導覽列、書架「繼續閱讀」卡片的底色（null = 用文字色，也就是深色膠囊）
  final Color? nav, nNav, hero, nHero;
  const Palette(this.name, this.bg, this.card, this.deep, this.ink, this.inkSoft, this.accent, this.nBg, this.nCard, this.nDeep,
      this.nInk, this.nInkSoft, this.nAccent, {this.nav, this.nNav, this.hero, this.nHero});
}

/// 導覽列與「繼續閱讀」卡片的顏色（依配色與日夜計算）
class AppSurfaces extends ThemeExtension<AppSurfaces> {
  final Color navBg, navFg, heroBg, heroFg;
  const AppSurfaces({required this.navBg, required this.navFg, required this.heroBg, required this.heroFg});

  static AppSurfaces of(BuildContext context) {
    final e = Theme.of(context).extension<AppSurfaces>();
    if (e != null) return e;
    final cs = Theme.of(context).colorScheme;
    return AppSurfaces(navBg: cs.inverseSurface, navFg: cs.onInverseSurface, heroBg: cs.inverseSurface, heroFg: cs.onInverseSurface);
  }

  /// 依底色亮度挑黑或白字
  static Color onColor(Color c) => c.computeLuminance() > 0.45 ? const Color(0xFF15181E) : Colors.white;

  @override
  AppSurfaces copyWith({Color? navBg, Color? navFg, Color? heroBg, Color? heroFg}) => AppSurfaces(
      navBg: navBg ?? this.navBg, navFg: navFg ?? this.navFg, heroBg: heroBg ?? this.heroBg, heroFg: heroFg ?? this.heroFg);

  @override
  AppSurfaces lerp(AppSurfaces? other, double t) => other == null
      ? this
      : AppSurfaces(
          navBg: Color.lerp(navBg, other.navBg, t)!,
          navFg: Color.lerp(navFg, other.navFg, t)!,
          heroBg: Color.lerp(heroBg, other.heroBg, t)!,
          heroFg: Color.lerp(heroFg, other.heroFg, t)!,
        );
}

/// 預設外觀「紙本」：米白紙色底、深藍主色、白色導覽列、深藍「繼續閱讀」卡
const paperPalette = Palette('紙本', Color(0xFFF4F2ED), Color(0xFFFFFFFF), Color(0xFFEAE6DE), Color(0xFF1A1A1C), Color(0xFF6B6A66),
    Color(0xFF2F4A9E), Color(0xFF111214), Color(0xFF1B1C20), Color(0xFF26282D), Color(0xFFE9E7E2), Color(0xFF9C9A94), Color(0xFF8FA6E8),
    nav: Color(0xFFFFFFFF), nNav: Color(0xFF22242A), hero: Color(0xFF1F2A44), nHero: Color(0xFF1F2A44));

/// 進度、重點用的琥珀色（深藍卡片上）
const amber = Color(0xFFF2C46D);

/// 標題、書名用的明體（iOS 內建的宋體－繁；其他平台找不到時用一般字型）
const serifFamily = 'Songti TC';
List<String> get serifFallback => ['STSongti-TC-Bold', 'Noto Serif TC', 'serif', if (AppTheme.effectiveFontFamily != null) AppTheme.effectiveFontFamily!];

/// 標題字樣（明體；若使用者指定介面字體則優先套用）
TextStyle serifStyle({double size = 18, FontWeight weight = FontWeight.w700, Color? color, double? height, double? letterSpacing}) =>
    TextStyle(
        fontFamily: AppTheme.userFontFamily ?? AppTheme.serifOverride ?? serifFamily,
        fontFamilyFallback: serifFallback,
        fontSize: size,
        fontWeight: weight,
        color: color,
        height: height,
        letterSpacing: letterSpacing);

/// 「簡白」是舊版的預設外觀，保留可選；其餘只當作自訂配色的起點範本。
const palettes = <Palette>[
  Palette('簡白', Color(0xFFF7F8FA), Color(0xFFFFFFFF), Color(0xFFECEEF2), Color(0xFF15181E), Color(0xFF6B7280), Color(0xFF2F6FED),
      Color(0xFF0E1014), Color(0xFF181B21), Color(0xFF23272F), Color(0xFFE8EAED), Color(0xFF9AA0A8), Color(0xFF6C9CFF)),
  Palette('松綠', Color(0xFFF4F6F2), Color(0xFFFFFFFF), Color(0xFFE5EBE2), Color(0xFF18221C), Color(0xFF5F6B5F), Color(0xFF2E7D5B),
      Color(0xFF0D120F), Color(0xFF161D18), Color(0xFF212A23), Color(0xFFE3EBE4), Color(0xFF93A397), Color(0xFF5CC293)),
  Palette('櫻粉', Color(0xFFFFF6F7), Color(0xFFFFFFFF), Color(0xFFF7E6EA), Color(0xFF2A1E21), Color(0xFF86696F), Color(0xFFDC5A7A),
      Color(0xFF140E10), Color(0xFF1F171A), Color(0xFF2B2024), Color(0xFFF1E3E6), Color(0xFFAE9298), Color(0xFFF08AA3)),
  Palette('暮紫', Color(0xFFF6F4FB), Color(0xFFFFFFFF), Color(0xFFEAE6F4), Color(0xFF1D1928), Color(0xFF6C6680), Color(0xFF6E56CF),
      Color(0xFF0F0D15), Color(0xFF18151F), Color(0xFF231F2D), Color(0xFFE7E3F2), Color(0xFF9E97B4), Color(0xFF9F8AF0)),
  Palette('墨與紙', Color(0xFFF3EEE5), Color(0xFFFBF8F2), Color(0xFFE9E2D6), Color(0xFF1F1B17), Color(0xFF6F665B), Color(0xFFB5452F),
      Color(0xFF121110), Color(0xFF1C1A17), Color(0xFF26231F), Color(0xFFECE4D6), Color(0xFFA0968A), Color(0xFFE07A5F)),
];

/// 自訂配色：只要挑日間的 主色／背景／卡片／文字，其餘（含夜間）自動推算。
Palette customPalette(Color accent, Color bg, Color card, Color ink,
    {Color? nAccent, Color? nBg, Color? nCard, Color? nInk, Color? nav, Color? nNav, Color? hero, Color? nHero}) {
  final deep = Color.lerp(bg, ink, 0.07)!;
  final inkSoft = Color.lerp(ink, bg, 0.45)!;
  final hsl = HSLColor.fromColor(bg);
  final nb = nBg ?? hsl.withLightness(0.055).withSaturation((hsl.saturation * 0.6).clamp(0, 0.3)).toColor();
  final nc = nCard ?? Color.lerp(nb, Colors.white, 0.05)!;
  final ni = nInk ?? Color.lerp(nb, Colors.white, 0.9)!;
  final na = nAccent ?? (HSLColor.fromColor(accent).lightness < 0.6 ? Color.lerp(accent, Colors.white, 0.28)! : accent);
  return Palette('自訂', bg, card, deep, ink, inkSoft, accent, nb, nc, Color.lerp(nb, Colors.white, 0.1)!, ni,
      Color.lerp(ni, nb, 0.4)!, na, nav: nav, nNav: nNav, hero: hero, nHero: nHero);
}

/// 存在設定裡的自訂配色 → [Palette]
Palette paletteFromMap(Map? m) {
  Color c(String k, int d) => Color((m?[k] as num?)?.toInt() ?? d);
  Color? o(String k) => m?[k] == null ? null : Color((m![k] as num).toInt());
  return customPalette(c('accent', 0xFF2F6FED), c('bg', 0xFFF7F8FA), c('card', 0xFFFFFFFF), c('ink', 0xFF15181E),
      nAccent: o('nAccent'), nBg: o('nBg'), nCard: o('nCard'), nInk: o('nInk'),
      nav: o('nav'), nNav: o('nNav'), hero: o('hero'), nHero: o('nHero'));
}

/// 等寬字（規則、色碼、日誌）。iOS 用 Menlo，找不到時退回一般字型。
List<String> get monoFallback => [if (AppTheme.effectiveFontFamily != null) AppTheme.effectiveFontFamily!, 'Courier'];
const monoFamily = 'Menlo';

class AppTheme {
  /// 只有截圖測試會設定（載入思源黑體）；正式 App 用系統字型
  static String? fontFamily;

  /// 使用者在「字體設定」裡選用的介面自訂字體（null = 系統預設）
  static String? userFontFamily;

  static String? get effectiveFontFamily => userFontFamily ?? fontFamily;

  /// 只有截圖測試會設定（載入思源宋體）；正式 App 用 iOS 內建宋體
  static String? serifOverride;

  /// 預設外觀：true = 舊版「簡白」，false = 「紙本」
  static bool plain = false;

  /// 目前的配色（由設定決定）
  /// true = 用自訂配色，false = 預設（紙本或簡白）
  static bool useCustom = false;
  static Palette custom = paletteFromMap(null);
  static Palette get base => plain ? palettes.first : paperPalette;
  static Palette get palette => useCustom ? custom : base;

  static ThemeData light() => _build(Brightness.light);
  static ThemeData dark() => _build(Brightness.dark);

  static ThemeData _build(Brightness b) {
    final d = b == Brightness.dark;
    final p = palette;
    final bg = d ? p.nBg : p.bg;
    final card = d ? p.nCard : p.card;
    final deep = d ? p.nDeep : p.deep;
    final fg = d ? p.nInk : p.ink;
    final fgSoft = d ? p.nInkSoft : p.inkSoft;
    final accent = d ? p.nAccent : p.accent;

    final scheme = ColorScheme.fromSeed(seedColor: p.accent, brightness: b).copyWith(
      primary: accent,
      onPrimary: Colors.white,
      primaryContainer: accent.withValues(alpha: d ? 0.25 : 0.12),
      onPrimaryContainer: d ? Color.lerp(accent, Colors.white, 0.7)! : Color.lerp(accent, Colors.black, 0.55)!,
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
      surfaceContainerHighest: Color.lerp(deep, fg, 0.06),
      outline: fgSoft.withValues(alpha: 0.6),
      outlineVariant: Color.lerp(deep, fg, d ? 0.08 : 0.05),
      inverseSurface: fg,
      onInverseSurface: bg,
    );
    final navBg = (d ? p.nNav : p.nav) ?? fg;
    final heroBg = (d ? p.nHero : p.hero) ?? fg;
    final surfaces = AppSurfaces(
      navBg: navBg,
      navFg: (d ? p.nNav : p.nav) == null ? bg : AppSurfaces.onColor(navBg),
      heroBg: heroBg,
      heroFg: (d ? p.nHero : p.hero) == null ? bg : AppSurfaces.onColor(heroBg),
    );
    final ff = effectiveFontFamily;
    final base = ThemeData(
        colorScheme: scheme, useMaterial3: true, brightness: b, fontFamily: ff, extensions: [surfaces]);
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
        // 選中時（FilterChip 也一樣）文字換成底色，不然會跟深色底融在一起
        labelStyle: t.labelLarge?.copyWith(color: WidgetStateColor.resolveWith((s) => s.contains(WidgetState.selected) ? bg : fg)),
        secondaryLabelStyle: t.labelLarge?.copyWith(color: bg),
        checkmarkColor: bg,
        padding: const EdgeInsets.symmetric(horizontal: 6),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          textStyle: TextStyle(fontWeight: FontWeight.w700, fontSize: 15, fontFamily: ff),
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
        backgroundColor: fg,
        contentTextStyle: TextStyle(color: bg, fontSize: 14, fontFamily: ff),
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
/// 編號 0..3 為日間預設；4..7 為夜間預設（維持舊版編號 0..5 不變，升級不跑色）。
const readerThemes = <(String, Color, Color)>[
  ('宣紙', Color(0xFFF2EBDD), Color(0xFF2E2620)),
  ('素白', Color(0xFFFAF8F4), Color(0xFF26231F)),
  ('竹青', Color(0xFFDDE6D5), Color(0xFF223024)),
  ('月白', Color(0xFFE1E8EE), Color(0xFF1E2A35)),
  ('檀褐', Color(0xFF3A322A), Color(0xFFD9CDBA)),
  ('夜墨', Color(0xFF111110), Color(0xFF8F8A82)),
  ('墨綠', Color(0xFF16211B), Color(0xFFB5C7BA)),
  ('深藍', Color(0xFF131B26), Color(0xFFB8C7DB)),
];

/// 日間與夜間各自顯示的預設主題編號順序
const dayReaderThemeIds = <int>[0, 1, 2, 3];
const nightReaderThemeIds = <int>[5, 4, 6, 7];

/// 閱讀器「日間自訂」與「夜間自訂」主題編號（彼此獨立、不互蓋）
const customDayReaderTheme = 100;
const customNightReaderTheme = 101;

/// 舊名稱相容別名（等同日間自訂）
const customReaderTheme = customDayReaderTheme;

/// 判斷某個主題編號是否屬於夜間主題清單
bool isNightReaderThemeId(int index) =>
    index == customNightReaderTheme || nightReaderThemeIds.contains(index);

/// 目前閱讀器的 (名稱, 背景, 文字)；日間／夜間自訂各自獨立存放
(String, Color, Color) readerThemeOf(int index, Map<String, dynamic> settings) {
  if (index == customDayReaderTheme) {
    return (
      '日間自訂',
      Color((settings['readerCustomBg'] as num?)?.toInt() ?? 0xFFF2EBDD),
      Color((settings['readerCustomFg'] as num?)?.toInt() ?? 0xFF2E2620),
    );
  }
  if (index == customNightReaderTheme) {
    return (
      '夜間自訂',
      Color((settings['readerNightCustomBg'] as num?)?.toInt() ?? 0xFF15171A),
      Color((settings['readerNightCustomFg'] as num?)?.toInt() ?? 0xFFD0CEC8),
    );
  }
  return readerThemes[index.clamp(0, readerThemes.length - 1)];
}
