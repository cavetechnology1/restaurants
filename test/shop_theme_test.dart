import 'package:cave_restaurants/app/shop_palette.dart';
import 'package:cave_restaurants/app/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// A spread of accent colours, including the hard ones (pale yellow,
/// near-black, pure red, mid greys).
List<Color> _sweep() => [
      for (var h = 0; h < 360; h += 30)
        for (final s in [0.35, 0.7, 1.0])
          for (final l in [0.12, 0.3, 0.5, 0.7, 0.88])
            HSLColor.fromAHSL(1, h.toDouble(), s, l).toColor(),
      const Color(0xFFFFEB3B),
      const Color(0xFF1D1D1B),
      const Color(0xFFE53E3E),
      const Color(0xFF808080),
      const Color(0xFFFFFFFF),
      const Color(0xFF000000),
    ];

void main() {
  final themes = <String, ThemeData Function(Color)>{
    'light': (c) => PosTheme.light(seedColor: c),
    'dark': (c) => PosTheme.dark(seedColor: c),
    'black': (c) => PosTheme.black(seedColor: c),
  };

  for (final entry in themes.entries) {
    test('an accent colour on ${entry.key}: buttons, links and chips read; graphics reach 3:1', () {
      for (final seed in _sweep()) {
        final t = entry.value(seed);
        final cs = t.colorScheme;
        final why = 'seed ${ShopPalette.hexOf(seed)}';
        expect(ShopPalette.contrastOf(cs.onPrimary, cs.primary), greaterThanOrEqualTo(4.5), reason: why);
        for (final g in [t.scaffoldBackgroundColor, cs.surface, cs.surfaceContainer]) {
          expect(ShopPalette.contrastOf(cs.onPrimaryContainer, g), greaterThanOrEqualTo(4.5), reason: '$why text on $g');
          expect(ShopPalette.contrastOf(t.progressIndicatorTheme.color!, g), greaterThanOrEqualTo(3), reason: '$why graphic on $g');
          final chip = Color.alphaBlend(cs.primaryContainer, g);
          expect(ShopPalette.contrastOf(cs.onPrimaryContainer, chip), greaterThanOrEqualTo(4.5), reason: '$why text on chip over $g');
        }
      }
    });
  }

  test("Cave's own colour is unchanged", () {
    expect(PosTheme.light().colorScheme.primary, PosTheme.defaultSeedColor);
    expect(PosTheme.dark().colorScheme.primary, CaveTokens.teal);
  });

  test('a mid colour that already reads is kept exactly as chosen', () {
    expect(PosTheme.light(seedColor: const Color(0xFF805AD5)).colorScheme.primary, const Color(0xFF805AD5));
  });
}
