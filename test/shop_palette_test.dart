import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/app/shop_palette.dart';

Color _hsl(double h, double s, double l) => HSLColor.fromAHSL(1, h, s, l).toColor();

List<Color> _sweep() {
  final out = <Color>[];
  for (var h = 0; h < 360; h += 10) {
    for (final s in [0.2, 0.5, 0.8, 1.0]) {
      for (var i = 1; i <= 10; i++) {
        out.add(_hsl(h.toDouble(), s, i / 11));
      }
    }
  }
  for (var i = 0; i <= 16; i++) {
    out.add(_hsl(0, 0, i / 16));
  }
  for (final hex in ['#667eea', '#e53e3e', '#d69e2e', '#744210', '#d53f8c', '#3182ce', '#38a169', '#48bb78', '#2C7A7B', '#047283', '#25D366', '#FFEB3B', '#000000', '#FFFFFF']) {
    out.add(ShopPalette.parseHex(hex)!);
  }
  return out;
}

void main() {
  final all = _sweep();

  test('sweeps enough colours to mean something', () {
    expect(all.length, greaterThan(1400));
  });

  for (final dark in [false, true]) {
    final mode = dark ? 'dark' : 'light';
    final page = dark ? ShopPalette.darkPage : ShopPalette.lightPage;
    final card = dark ? ShopPalette.darkCard : ShopPalette.lightCard;

    group('$mode storefront', () {
      test('text on the fill reads at 4.5:1 for every colour', () {
        for (final c in all) {
          final p = ShopPalette.derive(c, dark: dark);
          expect(ShopPalette.contrastOf(p.onFill, p.fill), greaterThanOrEqualTo(4.495), reason: ShopPalette.hexOf(c));
          expect([ShopPalette.white, ShopPalette.charcoal], contains(p.onFill));
        }
      });

      test('the colour as text reads at 4.5:1 on the page and on cards', () {
        for (final c in all) {
          final p = ShopPalette.derive(c, dark: dark);
          expect(ShopPalette.contrastOf(p.text, page), greaterThanOrEqualTo(4.495), reason: ShopPalette.hexOf(c));
          expect(ShopPalette.contrastOf(p.text, card), greaterThanOrEqualTo(4.495), reason: ShopPalette.hexOf(c));
        }
      });

      test('the colour as an icon or outline reads at 3:1', () {
        for (final c in all) {
          final p = ShopPalette.derive(c, dark: dark);
          expect(ShopPalette.contrastOf(p.graphic, page), greaterThanOrEqualTo(2.995), reason: ShopPalette.hexOf(c));
          expect(ShopPalette.contrastOf(p.graphic, card), greaterThanOrEqualTo(2.995), reason: ShopPalette.hexOf(c));
        }
      });

      test('text on the tint reads at 4.5:1', () {
        for (final c in all) {
          final p = ShopPalette.derive(c, dark: dark);
          expect(ShopPalette.contrastOf(p.text, p.tintSolid), greaterThanOrEqualTo(4.49), reason: ShopPalette.hexOf(c));
        }
      });

      test('asks for an outline exactly when the fill is hard to see', () {
        for (final c in all) {
          final p = ShopPalette.derive(c, dark: dark);
          expect(p.outline, ShopPalette.contrastOf(p.fill, page) < 3, reason: ShopPalette.hexOf(c));
        }
      });
    });
  }

  test('colours that already read are returned exactly', () {
    for (final hex in ['#047283', '#744210', '#D69E2E', '#38A169', '#000000', '#FFFFFF']) {
      final p = ShopPalette.derive(ShopPalette.parseHex(hex));
      expect(ShopPalette.hexOf(p.fill), hex);
      expect(p.adjustedFill, isFalse);
    }
  });

  test('the three built-in templates that failed 4.5:1 are nudged', () {
    for (final hex in ['#e53e3e', '#d53f8c', '#3182ce']) {
      final c = ShopPalette.parseHex(hex)!;
      final best = [ShopPalette.contrastOf(ShopPalette.white, c), ShopPalette.contrastOf(ShopPalette.charcoal, c)].reduce((a, b) => a > b ? a : b);
      expect(best, lessThan(4.5));
      final p = ShopPalette.derive(c);
      expect(ShopPalette.contrastOf(p.onFill, p.fill), greaterThanOrEqualTo(4.495));
      expect(p.adjustedFill, isTrue);
    }
  });

  test('a pale colour is darkened for text and outlined as a fill', () {
    final p = ShopPalette.derive(ShopPalette.parseHex('#FFEB3B'));
    expect(p.onFill, ShopPalette.charcoal);
    expect(p.adjustedText, isTrue);
    expect(p.outline, isTrue);
  });

  test("falls back to Cave's default for anything that is not a colour", () {
    final expected = ShopPalette.derive(ShopPalette.defaultColor);
    for (final bad in <String?>[null, '', 'red', '#12', '#GGGGGG']) {
      final p = ShopPalette.derive(bad);
      expect(p.fill, expected.fill);
      expect(p.text, expected.text);
    }
    expect(ShopPalette.parseHex('12ab34'), isNotNull);
    expect(ShopPalette.parseHex('#12ab3'), isNull);
  });

  test('matches the web vectors exactly (the same shop looks the same everywhere)', () {
    final vectors = jsonDecode(File('test/fixtures/shop_palette_vectors.json').readAsStringSync()) as List;
    expect(vectors.length, greaterThan(60));
    for (final v in vectors) {
      final m = v as Map<String, dynamic>;
      final p = ShopPalette.derive(m['color'] as String, dark: m['mode'] == 'dark');
      final why = '${m['color']} ${m['mode']}';
      expect(ShopPalette.hexOf(p.fill), m['fill'], reason: '$why fill');
      expect(ShopPalette.hexOf(p.onFill), m['onFill'], reason: '$why onFill');
      expect(ShopPalette.hexOf(p.text), m['text'], reason: '$why text');
      expect(ShopPalette.hexOf(p.graphic), m['graphic'], reason: '$why graphic');
      expect(ShopPalette.hexOf(p.tintSolid), m['tintSolid'], reason: '$why tintSolid');
      expect(p.outline, m['outline'], reason: '$why outline');
      expect(p.adjustedFill, m['adjustedFill'], reason: '$why adjustedFill');
      expect(p.adjustedText, m['adjustedText'], reason: '$why adjustedText');
    }
  });
}
