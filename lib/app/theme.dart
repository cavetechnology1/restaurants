import 'package:flutter/material.dart';

import 'shop_palette.dart';

/// Cave Restaurants uses Cave design-system roles from the Shops web adapter
/// (`src/shared/ui/cave/tokens.js`, documented in
/// `docs/dark-theme-alignment-2026-10-30.md`). Light and the separate Black
/// theme retain their established brand neutrals; current Dark uses [CaveDark].
/// Merchant accents remain contrast-adjusted with thin borders and flat panels.
class CaveTokens {
  CaveTokens._();

  static const ink = Color(0xFF182643); // brand navy; Light ink, legacy Dark neutral
  static const gray50 = Color(0xFFF8F8F8); // paper: app background
  static const gray100 = Color(0xFFEDF2F7);
  static const gray200 = Color(0xFFE2E8F0); // borders
  static const gray300 = Color(0xFFCBD5E0);
  static const gray400 = Color(0xFFA0AEC0);
  static const gray500 = Color(0xFF718096);
  static const gray600 = Color(0xFF4A5568); // secondary text
  static const gray700 = Color(0xFF2D3748);
  static const gray800 = Color(0xFF26334E); // legacy navy raised neutral; current Dark uses CaveDark.raised
  static const gray900 = Color(0xFF182643); // legacy navy ground; current Dark uses CaveDark.page
  static const navy = Color(0xFF182643); // page titles

  // Black: the third theme, on the deck's black ground. Near-black, never pure
  // black. Cards are white at 6% over it; text on teal fills is charcoal (5.1:1).
  static const charcoal = Color(0xFF1D1D1B);
  static const blackRaised = Color(0xFF2B2B29);
  static const lagoon = Color(0xFF047283); // action fill in light mode (white text 5.6:1)
  static const teal = Color(0xFF179D9F); // brand teal retained by Black; current Dark uses CaveDark.accent

  /// Text on a fill: white or dark, whichever reads better. The dark text is
  /// navy, or charcoal in the Black theme.
  static Color on(Color bg, {bool black = false}) {
    final dark = black ? charcoal : ink;
    final l = bg.computeLuminance();
    return 1.05 / (l + 0.05) >= (l + 0.05) / (dark.computeLuminance() + 0.05) ? Colors.white : dark;
  }

  static const radiusSm = 8.0;
  static const radiusMd = 10.0;
  static const radiusLg = 14.0;
  static const radiusXl = 18.0;

  /// Page title colour for [brightness].
  static Color title(Brightness b) => b == Brightness.dark ? gray50 : navy;

  /// Card / panel border for [brightness].
  static Color border(Brightness b) =>
      b == Brightness.dark ? const Color(0x29FFFFFF) : const Color(0x29182643);
}

/// Standard Dark roles from the current Cave design-system semantic palette.
/// Brand neutrals above stay intact for Light and the separate Black theme.
class CaveDark {
  CaveDark._();
  static const page = Color(0xFF10252D);
  static const raised = Color(0xFF19333C);
  static const ink = Color(0xFFE3F4F5);
  static const muted = Color(0xFFB1CBD1);
  static const border = Color(0xFF38545D);
  static const borderStrong = Color(0x8CE3F4F5);
  static const accent = Color(0xFF51DED4);
  static const accentHover = Color(0xFF74E5DD);
  static const accentSoft = Color(0x2451DED4);
  static const sunken = Color(0x0AE3F4F5);
  static const disabledFill = Color(0x1AE3F4F5);
  static final surfaceAlt = Color.alphaBlend(sunken, raised);
  static bool matches(ThemeData theme) =>
      theme.brightness == Brightness.dark && theme.scaffoldBackgroundColor == page;

  static Color on(Color fill) =>
      (fill.computeLuminance() + 0.05) / (page.computeLuminance() + 0.05) >=
              1.05 / (fill.computeLuminance() + 0.05)
          ? page
          : Colors.white;
}

/// Status colours for icons, dots and marks. Each reads at 3:1 or more on both
/// paper and navy, so one constant serves light and dark mode. For text, or
/// for a tinted background, use [CaveTone].
class CaveStatus {
  CaveStatus._();

  static const success = Color(0xFF38A169);
  static const warning = Color(0xFFDD6B20);
  static const error = Color(0xFFE53E3E);
  static const info = Color(0xFF3182CE);
}

/// Categorical chart colours (design system `chart-1` to `chart-4`): at most
/// four series, told apart by lightness and hue, 3:1 or more on the page in
/// each theme. Single-series charts use the theme's primary colour.
class CaveChart {
  CaveChart._();

  static const _light = [Color(0xFF047283), Color(0xFF8F2462), Color(0xFFA85F49), Color(0xFF182643)];
  static const _dark = [Color(0xFF3FC7BD), Color(0xFFF08868), Color(0xFFA3C962), Color(0xFFA6EBD8)];

  static Color series(int index, Brightness b) =>
      (b == Brightness.dark ? _dark : _light)[index % 4];
}

/// Soft status colours (badges, alerts): background, text, border.
class CaveTone {
  const CaveTone(this.bg, this.fg, this.border);
  final Color bg;
  final Color fg;
  final Color border;

  static CaveTone success(Brightness b) => b == Brightness.dark
      ? const CaveTone(Color(0x2448BB78), Color(0xFF9AE6B4), Color(0x4748BB78))
      : const CaveTone(Color(0xFFF0FFF4), Color(0xFF276749), Color(0xFFC6F6D5));
  static CaveTone warning(Brightness b) => b == Brightness.dark
      ? const CaveTone(Color(0x24ED8936), Color(0xFFFBD38D), Color(0x47ED8936))
      : const CaveTone(Color(0xFFFFFAF0), Color(0xFF9C4221), Color(0xFFFEEBC8));
  static CaveTone error(Brightness b) => b == Brightness.dark
      ? const CaveTone(Color(0x24F56565), Color(0xFFFEB2B2), Color(0x47F56565))
      : const CaveTone(Color(0xFFFFF5F5), Color(0xFFC53030), Color(0xFFFED7D7));
  static CaveTone info(Brightness b) => b == Brightness.dark
      ? const CaveTone(Color(0x244299E1), Color(0xFF90CDF4), Color(0x474299E1))
      : const CaveTone(Color(0xFFEBF8FF), Color(0xFF2C5282), Color(0xFFBEE3F8));
  static CaveTone neutral(Brightness b, {bool standardDark = false}) => standardDark
      ? const CaveTone(CaveDark.sunken, CaveDark.muted, CaveDark.border)
      : b == Brightness.dark
      ? const CaveTone(Color(0x0AFFFFFF), Color(0xBDFFFFFF), Color(0x29FFFFFF))
      : const CaveTone(Color(0x0A182643), Color(0xBD182643), Color(0x29182643));
}

/// POS app theme, built on [CaveTokens]. The shop's colour (Settings >
/// Appearance) is the accent; everything else stays Cave's.
class PosTheme {
  PosTheme._();

  /// Cave's action colour: lagoon in Light, pale aqua in Dark and brand
  /// teal in Black (see [_build]).
  static const defaultSeedColor = CaveTokens.lagoon;

  /// The colours the app used to start with (the first POS teal, then the
  /// web's old teal); saved choices of either now mean the Cave default
  /// (main.dart).
  static const legacyDefaultSeedColor = Color(0xFF3BACB6);
  static const legacyWebTealSeedColor = Color(0xFF2C7A7B);

  static Color _darken(Color c, double amount) {
    final hsl = HSLColor.fromColor(c);
    return hsl.withLightness((hsl.lightness - amount).clamp(0.0, 1.0)).toColor();
  }

  static Color _lighten(Color c, double amount) {
    final hsl = HSLColor.fromColor(c);
    return hsl.withLightness((hsl.lightness + amount).clamp(0.0, 1.0)).toColor();
  }

  /// A faint tint of [c] for selected rows, chips and menu items.
  static Color _tint(Color c, Brightness b) => b == Brightness.dark
      ? c.withValues(alpha: 0.18)
      : Color.alphaBlend(c.withValues(alpha: 0.10), Colors.white);

  static TextTheme _textTheme(TextTheme base, Brightness b, bool fontBold, {bool standardDark = false}) {
    final text = standardDark ? CaveDark.ink : b == Brightness.dark ? Colors.white : CaveTokens.ink;
    final title = standardDark ? CaveDark.ink : CaveTokens.title(b);
    TextStyle? w(TextStyle? s, FontWeight weight, {Color? color, double? spacing}) => s?.copyWith(
          fontWeight: fontBold ? FontWeight.w700 : weight,
          color: color,
          letterSpacing: spacing,
        );
    final t = base.apply(bodyColor: text, displayColor: text);
    return t.copyWith(
      displaySmall: w(t.displaySmall, FontWeight.w700, color: title, spacing: -0.5),
      headlineLarge: w(t.headlineLarge, FontWeight.w700, color: title, spacing: -0.4),
      headlineMedium: w(t.headlineMedium, FontWeight.w700, color: title, spacing: -0.3),
      headlineSmall: w(t.headlineSmall, FontWeight.w700, color: title, spacing: -0.2),
      titleLarge: w(t.titleLarge, FontWeight.w700, color: title),
      titleMedium: w(t.titleMedium, FontWeight.w600),
      titleSmall: w(t.titleSmall, FontWeight.w600),
      bodyLarge: w(t.bodyLarge, FontWeight.w400),
      bodyMedium: w(t.bodyMedium, FontWeight.w400),
      bodySmall: w(t.bodySmall, FontWeight.w400,
          color: standardDark ? CaveDark.muted : b == Brightness.dark ? const Color(0xBDFFFFFF) : const Color(0xBD182643)),
      labelLarge: w(t.labelLarge, FontWeight.w600),
      labelMedium: w(t.labelMedium, FontWeight.w600),
      labelSmall: w(t.labelSmall, FontWeight.w600, spacing: 0.4),
    );
  }

  static ThemeData light({
    Color seedColor = defaultSeedColor,
    String? fontFamily,
    double fontSizeOffset = 0,
    bool fontBold = false,
  }) =>
      _build(Brightness.light, seedColor, fontFamily, fontBold);

  static ThemeData dark({
    Color seedColor = defaultSeedColor,
    String? fontFamily,
    double fontSizeOffset = 0,
    bool fontBold = false,
  }) =>
      _build(Brightness.dark, seedColor, fontFamily, fontBold);

  /// The near-black theme: a dark theme on charcoal.
  static ThemeData black({
    Color seedColor = defaultSeedColor,
    String? fontFamily,
    double fontSizeOffset = 0,
    bool fontBold = false,
  }) =>
      _build(Brightness.dark, seedColor, fontFamily, fontBold, black: true);

  static ThemeData _build(Brightness b, Color seed, String? fontFamily, bool fontBold, {bool black = false}) {
    assert(!black || b == Brightness.dark, 'Black is a dark theme');
    final dark = b == Brightness.dark;
    final standardDark = dark && !black;
    // In dark mode a deep shop colour is lifted so it stays readable.
    // The Cave default uses pale aqua in Dark and brand teal in Black.
    final isDefault = seed == defaultSeedColor;
    // A shop's own colour is made readable by role (ShopPalette): the fill for
    // buttons and bars with its label, a text-safe shade for links and chips,
    // and a graphic shade for progress and the focus line. Cave's own colours
    // already pass and are used as they are.
    final shop = isDefault
        ? null
        : ShopPalette.derive(
            seed,
            dark: dark,
            // The surfaces of this theme, beyond the storefront's own two.
            grounds: black
                ? const [Color(0xFF262624)]
                : dark
                    ? [CaveDark.page, CaveDark.raised, CaveDark.surfaceAlt]
                    : [CaveTokens.gray50, Colors.white],
          );
    final brand = shop?.fill ??
        (dark && isDefault
            ? standardDark ? CaveDark.accent : CaveTokens.teal
            : dark && HSLColor.fromColor(seed).lightness < 0.5
                ? _lighten(seed, 0.12)
                : seed);
    final brandStrong = shop?.text ?? (standardDark ? CaveDark.accentHover : _darken(brand, 0.10));
    final brandText = shop?.text ?? (standardDark ? CaveDark.accent : dark ? _lighten(brand, 0.2) : brandStrong);
    final brandTextSoft = shop?.text ?? (standardDark ? CaveDark.accent : dark ? _lighten(brand, 0.15) : brandStrong);
    final brandGraphic = shop?.graphic ?? brand;
    final onBrand = shop?.onFill ?? (standardDark ? CaveDark.page : CaveTokens.on(brand, black: black));
    final tint = shop != null ? (dark ? shop.tint : shop.tintSolid) : standardDark ? CaveDark.accentSoft : _tint(brand, b);

    final background = black ? CaveTokens.charcoal : (standardDark ? CaveDark.page : CaveTokens.gray50);
    final surface = black ? CaveTokens.blackRaised : (standardDark ? CaveDark.raised : Colors.white);
    final surfaceAlt = black ? const Color(0xFF262624) : (standardDark ? CaveDark.surfaceAlt : CaveTokens.gray50);
    final border = standardDark ? CaveDark.border : CaveTokens.border(b);
    final text = standardDark ? CaveDark.ink : dark ? Colors.white : CaveTokens.ink;
    final textMuted = standardDark ? CaveDark.muted : dark ? const Color(0xBDFFFFFF) : const Color(0xBD182643);
    final outline = standardDark ? CaveDark.borderStrong : dark ? const Color(0x8CFFFFFF) : const Color(0x99182643);
    final actionFill = standardDark && isDefault
        ? WidgetStateProperty.resolveWith<Color?>((states) =>
            states.contains(WidgetState.disabled) ? CaveDark.disabledFill :
            states.contains(WidgetState.hovered) ? CaveDark.accentHover : brand)
        : null;

    final colorScheme = ColorScheme(
      brightness: b,
      primary: brand,
      onPrimary: onBrand,
      primaryContainer: tint,
      onPrimaryContainer: brandText,
      secondary: brandStrong,
      onSecondary: standardDark ? CaveDark.on(brandStrong) : Colors.white,
      secondaryContainer: tint,
      onSecondaryContainer: brandText,
      error: dark ? const Color(0xFFF56565) : const Color(0xFFC53030), // danger
      onError: dark ? (black ? CaveTokens.charcoal : CaveDark.page) : Colors.white,
      errorContainer: CaveTone.error(b).bg,
      onErrorContainer: CaveTone.error(b).fg,
      // Navy on light; a light blue on dark and black, where navy would vanish.
      tertiary: dark ? const Color(0xFF90CDF4) : CaveTokens.navy,
      onTertiary: dark ? (black ? CaveTokens.charcoal : CaveDark.page) : Colors.white,
      // The license warnings use these: the warning tone, readable in every theme.
      tertiaryContainer: CaveTone.warning(b).bg,
      onTertiaryContainer: CaveTone.warning(b).fg,
      surface: surface,
      onSurface: text,
      onSurfaceVariant: textMuted,
      surfaceContainerLowest: surface,
      surfaceContainerLow: surface,
      surfaceContainer: surfaceAlt,
      surfaceContainerHigh: surfaceAlt,
      surfaceContainerHighest: surfaceAlt,
      outline: outline,
      outlineVariant: border,
      shadow: Colors.black,
    );

    final base = ThemeData(
      useMaterial3: true,
      brightness: b,
      colorScheme: colorScheme,
      // Respect the owner's explicit font choice; use Cave's R3 fonts by default.
      fontFamily: fontFamily ?? 'IBMPlexSans',
      // Arabic letters always have a font, whatever the owner picks.
      fontFamilyFallback: const ['IBMPlexSansArabic', 'Almarai', 'NotoNaskhArabic'],
      scaffoldBackgroundColor: background,
      canvasColor: background,
      dividerColor: border,
      splashFactory: InkSparkle.splashFactory,
    );
    final textTheme = _textTheme(base.textTheme, b, fontBold, standardDark: standardDark);

    final radiusMd = BorderRadius.circular(CaveTokens.radiusMd);
    final buttonShape = RoundedRectangleBorder(borderRadius: radiusMd);
    const buttonPadding = EdgeInsets.symmetric(horizontal: 16, vertical: 12);
    // Every style below starts from the text theme, so it takes the app's
    // font (and the one the owner picks) instead of the platform default.
    TextStyle ts(double size, FontWeight weight, Color color, {double? height}) =>
        (textTheme.bodyMedium ?? const TextStyle()).copyWith(fontSize: size, fontWeight: weight, color: color, height: height);
    // From the text theme, so buttons use the app's font (and the owner's).
    final buttonText = (textTheme.labelLarge ?? const TextStyle()).copyWith(fontWeight: FontWeight.w600, fontSize: 14);

    return base.copyWith(
      textTheme: textTheme,
      primaryTextTheme: textTheme,
      appBarTheme: AppBarTheme(
        centerTitle: false,
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: surface,
        foregroundColor: text,
        surfaceTintColor: Colors.transparent,
        shape: Border(bottom: BorderSide(color: border)),
        titleTextStyle: textTheme.titleLarge,
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        color: surface,
        surfaceTintColor: Colors.transparent,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(CaveTokens.radiusLg),
          side: BorderSide(color: border),
        ),
      ),
      chipTheme: base.chipTheme.copyWith(
        backgroundColor: surface,
        selectedColor: tint,
        side: BorderSide(color: border),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
        labelStyle: ts(13, FontWeight.w600, text),
        secondaryLabelStyle: ts(13, FontWeight.w600, brandText),
        checkmarkColor: brandText,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: brand,
          foregroundColor: onBrand,
          disabledBackgroundColor: standardDark ? CaveDark.disabledFill : dark ? CaveTokens.gray700 : CaveTokens.gray200,
          disabledForegroundColor: textMuted,
          elevation: 0,
          shape: buttonShape,
          padding: buttonPadding,
          textStyle: buttonText,
        ).copyWith(backgroundColor: actionFill),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: brand,
          foregroundColor: onBrand,
          elevation: 0,
          shadowColor: Colors.transparent,
          shape: buttonShape,
          padding: buttonPadding,
          textStyle: buttonText,
        ).copyWith(backgroundColor: actionFill),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: text,
          backgroundColor: surface,
          side: BorderSide(color: outline),
          shape: buttonShape,
          padding: buttonPadding,
          textStyle: buttonText,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: brandTextSoft,
          shape: buttonShape,
          textStyle: buttonText,
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(foregroundColor: textMuted),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: brand,
        foregroundColor: onBrand,
        elevation: 2,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(CaveTokens.radiusLg)),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: black ? const Color(0xFF3A3A38) : (standardDark ? CaveDark.surfaceAlt : CaveTokens.ink),
        contentTextStyle: ts(14, FontWeight.w400, standardDark ? CaveDark.ink : Colors.white),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: radiusMd),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(color: brandGraphic, linearTrackColor: tint),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: surface,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        hintStyle: ts(14, FontWeight.w400, textMuted),
        labelStyle: ts(14, FontWeight.w400, textMuted),
        border: OutlineInputBorder(borderRadius: radiusMd, borderSide: BorderSide(color: outline)),
        enabledBorder: OutlineInputBorder(borderRadius: radiusMd, borderSide: BorderSide(color: outline)),
        focusedBorder: OutlineInputBorder(borderRadius: radiusMd, borderSide: BorderSide(color: brandGraphic, width: 1.6)),
        errorBorder: OutlineInputBorder(borderRadius: radiusMd, borderSide: BorderSide(color: colorScheme.error)),
        disabledBorder: OutlineInputBorder(borderRadius: radiusMd, borderSide: BorderSide(color: border)),
      ),
      dataTableTheme: DataTableThemeData(
        headingRowColor: WidgetStatePropertyAll(surfaceAlt),
        headingTextStyle: ts(13, FontWeight.w600, textMuted),
        dataTextStyle: ts(14, FontWeight.w400, text),
        dividerThickness: 1,
        horizontalMargin: 16,
        headingRowHeight: 44,
        dataRowMinHeight: 52,
        dataRowMaxHeight: 56,
      ),
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: brandGraphic,
        selectionColor: brand.withValues(alpha: 0.24),
        selectionHandleColor: brandGraphic,
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? (standardDark ? onBrand : Colors.white) : (dark ? CaveTokens.gray400 : Colors.white),
        ),
        trackColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? brand : (outline),
        ),
        trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
      ),
      checkboxTheme: CheckboxThemeData(
        checkColor: standardDark ? WidgetStatePropertyAll(onBrand) : null,
        fillColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? brand : null),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      ),
      radioTheme: RadioThemeData(
        fillColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? brand : textMuted),
      ),
      listTileTheme: ListTileThemeData(
        iconColor: textMuted,
        textColor: text,
        selectedColor: brandText,
        selectedTileColor: tint,
        shape: RoundedRectangleBorder(borderRadius: radiusMd),
      ),
      tabBarTheme: TabBarThemeData(
        labelColor: brandTextSoft,
        unselectedLabelColor: textMuted,
        indicatorColor: brand,
        dividerColor: border,
        labelStyle: ts(14, FontWeight.w600, text),
        unselectedLabelStyle: ts(14, FontWeight.w500, textMuted),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: SegmentedButton.styleFrom(
          selectedBackgroundColor: tint,
          selectedForegroundColor: brandText,
          side: BorderSide(color: outline),
          shape: buttonShape,
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: surface,
        surfaceTintColor: Colors.transparent,
        elevation: 6,
        shape: RoundedRectangleBorder(borderRadius: radiusMd, side: BorderSide(color: border)),
      ),
      menuTheme: MenuThemeData(
        style: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(surface),
          surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
          shape: WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: radiusMd, side: BorderSide(color: border))),
        ),
      ),
      dropdownMenuTheme: DropdownMenuThemeData(
        menuStyle: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(surface),
          surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        ),
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(color: black ? const Color(0xFF343432) : standardDark ? CaveDark.surfaceAlt : CaveTokens.ink, borderRadius: BorderRadius.circular(CaveTokens.radiusSm)),
        textStyle: ts(12, FontWeight.w400, standardDark ? CaveDark.ink : Colors.white),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        elevation: 12,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(CaveTokens.radiusXl)),
        titleTextStyle: textTheme.titleLarge,
        contentTextStyle: ts(14, FontWeight.w400, textMuted, height: 1.5),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(CaveTokens.radiusXl))),
      ),
      drawerTheme: DrawerThemeData(backgroundColor: surface, surfaceTintColor: Colors.transparent),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: surface,
        indicatorColor: tint,
        selectedIconTheme: IconThemeData(color: brandText),
        unselectedIconTheme: IconThemeData(color: textMuted),
      ),
      badgeTheme: BadgeThemeData(backgroundColor: colorScheme.error, textColor: colorScheme.onError),
      dividerTheme: DividerThemeData(color: border, thickness: 1, space: 1),
    );
  }
}
