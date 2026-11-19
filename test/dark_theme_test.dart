import 'package:cave_restaurants/app/shop_palette.dart';
import 'package:cave_restaurants/app/theme.dart';
import 'package:cave_restaurants/features/customer_display/display_models.dart';
import 'package:cave_restaurants/features/customer_display/lan/lan_display_page.dart';
import 'package:cave_restaurants/features/customer_display/ui/customer_display_host.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('standard Dark uses the current Cave semantic roles, distinct from Black', () {
    final theme = PosTheme.dark();
    final colors = theme.colorScheme;
    expect(theme.scaffoldBackgroundColor, const Color(0xFF10252D));
    expect(colors.surface, const Color(0xFF19333C));
    expect(colors.onSurface, const Color(0xFFE3F4F5));
    expect(colors.onSurfaceVariant, const Color(0xFFB1CBD1));
    expect(colors.outlineVariant, const Color(0xFF38545D));
    expect(colors.primary, const Color(0xFF51DED4));
    expect(colors.onPrimary, const Color(0xFF10252D));
    expect(theme.textTheme.titleLarge?.color, colors.onSurface);
    expect(theme.textTheme.bodySmall?.color, colors.onSurfaceVariant);
    final focus = theme.inputDecorationTheme.focusedBorder! as OutlineInputBorder;
    expect(focus.borderSide.color, colors.primary);
    expect(PosTheme.black().scaffoldBackgroundColor, const Color(0xFF1D1D1B));
    expect(PosTheme.black().colorScheme.primary, const Color(0xFF179D9F));
  });

  test('Dark actions keep readable labels, hover fills and selected controls', () {
    final theme = PosTheme.dark();
    final colors = theme.colorScheme;
    for (final pair in [
      (colors.onPrimary, colors.primary),
      (colors.onSecondary, colors.secondary),
      (colors.onError, colors.error),
      (colors.onTertiary, colors.tertiary),
    ]) {
      expect(ShopPalette.contrastOf(pair.$1, pair.$2), greaterThanOrEqualTo(4.5));
    }
    for (final style in [theme.filledButtonTheme.style!, theme.elevatedButtonTheme.style!]) {
      final hover = style.backgroundColor!.resolve({WidgetState.hovered})!;
      final label = style.foregroundColor!.resolve({WidgetState.hovered})!;
      expect(hover, const Color(0xFF74E5DD));
      expect(ShopPalette.contrastOf(label, hover), greaterThanOrEqualTo(4.5));
    }
    final thumb = theme.switchTheme.thumbColor!.resolve({WidgetState.selected})!;
    final check = theme.checkboxTheme.checkColor!.resolve({WidgetState.selected})!;
    expect(ShopPalette.contrastOf(thumb, colors.primary), greaterThanOrEqualTo(3));
    expect(ShopPalette.contrastOf(check, colors.primary), greaterThanOrEqualTo(4.5));
  });

  test('Dark neutral text stays readable across page, cards and floating surfaces', () {
    final theme = PosTheme.dark();
    for (final ground in [theme.scaffoldBackgroundColor, theme.colorScheme.surface, theme.colorScheme.surfaceContainer]) {
      for (final ink in [theme.colorScheme.onSurface, theme.colorScheme.onSurfaceVariant]) {
        expect(ShopPalette.contrastOf(ink, ground), greaterThanOrEqualTo(4.5));
      }
    }
    final tone = CaveTone.neutral(Brightness.dark, standardDark: true);
    expect(tone.fg, theme.colorScheme.onSurfaceVariant);
    expect(tone.border, theme.colorScheme.outlineVariant);
  });

  test('native and LAN customer displays follow Dark while Black keeps its own palette', () {
    final theme = customerDisplayTheme(const DisplayConfig(theme: 'dark'));
    expect(theme.scaffoldBackgroundColor, CaveDark.page);
    expect(theme.colorScheme.onPrimary, CaveDark.page);
    final page = lanDisplayPage('test-nonce');
    expect(page, contains('[data-theme=dark]{--bg:#10252d;--panel:#19333c;--text:#e3f4f5;--muted:#b1cbd1;--line:#38545d;--brand:#51ded4;--on:#10252d;'));
    expect(page, contains('[data-theme=black]{--bg:#1d1d1b;--panel:#2b2b29;--text:#fff;--muted:rgba(255,255,255,.72);--line:rgba(255,255,255,.16);--brand:#179d9f;--on:#1d1d1b;'));
  });
}
