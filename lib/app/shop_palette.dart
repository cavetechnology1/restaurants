import 'dart:math' as math;

import 'package:flutter/material.dart';

/// A shop's own colour, made readable by role. Shops pick any colour; this
/// computes what is drawn from it so text always reads (the Cave design
/// system's "Shop colours" rule). The same algorithm as the web
/// (src/features/shops/domain/shopPalette.js); both are tested against the
/// same vectors, so a shop looks the same everywhere.
///
///  * [fill]    the shop colour for buttons, bars and badges, nudged by the
///              smallest lightness step if neither white nor charcoal reads on it
///  * [onFill]  white or charcoal text on the fill, 4.5:1 or more
///  * [text]    the colour as text (links, prices): moved in lightness only,
///              4.5:1 or more on the page and on cards
///  * [graphic] the colour as an icon or outline, 3:1 or more
///  * [tint]    the colour at low opacity over the card, with [text] on it
///  * [outline] true when the fill is too close to the page to see (under 3:1)
class ShopPalette {
  const ShopPalette({
    required this.source,
    required this.fill,
    required this.onFill,
    required this.text,
    required this.graphic,
    required this.tint,
    required this.tintSolid,
    required this.outline,
    required this.adjustedFill,
    required this.adjustedText,
  });

  final Color source;
  final Color fill;
  final Color onFill;
  final Color text;
  final Color graphic;
  final Color tint;
  final Color tintSolid;
  final bool outline;
  final bool adjustedFill;
  final bool adjustedText;

  /// Cave's own default when a shop has not chosen a colour (lagoon).
  static const defaultColor = Color(0xFF047283);
  static const white = Color(0xFFFFFFFF);
  static const charcoal = Color(0xFF1D1D1B);

  /// The grounds a storefront draws on, [page] and [card]. Dark is Black.
  static const lightPage = Color(0xFFF8F8F8);
  static const lightCard = Color(0xFFFFFFFF);
  static const darkPage = Color(0xFF1D1D1B);
  static const darkCard = Color(0xFF2B2B29);

  static const _minText = 4.5;
  static const _minGraphic = 3.0;
  static const _step = 0.005;

  /// "#RRGGBB" or "RRGGBB"; null for anything else.
  static Color? parseHex(String? value) {
    final m = RegExp(r'^#?([0-9a-fA-F]{6})$').firstMatch((value ?? '').trim());
    if (m == null) return null;
    return Color(0xFF000000 | int.parse(m.group(1)!, radix: 16));
  }

  static List<int> _rgb(Color c) => [
    (c.r * 255).round(),
    (c.g * 255).round(),
    (c.b * 255).round(),
  ];

  static double _channel(int v) {
    final x = v / 255;
    return x <= 0.03928 ? x / 12.92 : math.pow((x + 0.055) / 1.055, 2.4).toDouble();
  }

  static double _lum(List<int> c) => 0.2126 * _channel(c[0]) + 0.7152 * _channel(c[1]) + 0.0722 * _channel(c[2]);

  static double _contrast(List<int> a, List<int> b) {
    final la = _lum(a), lb = _lum(b);
    final hi = la > lb ? la : lb, lo = la > lb ? lb : la;
    return (hi + 0.05) / (lo + 0.05);
  }

  /// WCAG contrast between two colours, for notes in the editor and tests.
  static double contrastOf(Color a, Color b) => _contrast(_rgb(a), _rgb(b));

  static List<double> _toHsl(List<int> c) {
    final r = c[0] / 255, g = c[1] / 255, b = c[2] / 255;
    final mx = math.max(r, math.max(g, b));
    final mn = math.min(r, math.min(g, b));
    final l = (mx + mn) / 2;
    if (mx == mn) return [0, 0, l];
    final d = mx - mn;
    final s = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn);
    double h;
    if (mx == r) {
      h = (g - b) / d + (g < b ? 6 : 0);
    } else if (mx == g) {
      h = (b - r) / d + 2;
    } else {
      h = (r - g) / d + 4;
    }
    return [h / 6, s, l];
  }

  static List<double> _fromHsl(double h, double s, double l) {
    if (s == 0) return [l * 255, l * 255, l * 255];
    final q = l < 0.5 ? l * (1 + s) : l + s - l * s;
    final p = 2 * l - q;
    double hue(double t) {
      var x = t;
      if (x < 0) x += 1;
      if (x > 1) x -= 1;
      if (x < 1 / 6) return p + (q - p) * 6 * x;
      if (x < 1 / 2) return q;
      if (x < 2 / 3) return p + (q - p) * (2 / 3 - x) * 6;
      return p;
    }

    return [hue(h + 1 / 3) * 255, hue(h) * 255, hue(h - 1 / 3) * 255];
  }

  // JS Math.round rounds halves up; for the non-negative values here that is
  // Dart's round(), and negatives only occur as tiny float noise.
  static int _round(double v) => v < 0 ? 0 : v.round();

  static List<int> _withLightness(List<int> c, double l) {
    final hsl = _toHsl(c);
    final rgb = _fromHsl(hsl[0], hsl[1], math.max(0.0, math.min(1.0, l)));
    return [_round(rgb[0]), _round(rgb[1]), _round(rgb[2])];
  }

  static final _white = _rgb(white);
  static final _charcoal = _rgb(charcoal);

  static List<int> _bestOn(List<int> bg) => _contrast(_white, bg) >= _contrast(_charcoal, bg) ? _white : _charcoal;

  static bool _readsOn(List<int> bg) => math.max(_contrast(_white, bg), _contrast(_charcoal, bg)) >= _minText;

  static List<int> _nudgeFill(List<int> rgb) {
    if (_readsOn(rgb)) return rgb;
    final l0 = _toHsl(rgb)[2];
    int? down, up;
    for (var i = 1; i <= 100 && (down == null || up == null); i++) {
      if (down == null && _contrast(_white, _withLightness(rgb, l0 - i * _step)) >= _minText) down = i;
      if (up == null && _contrast(_charcoal, _withLightness(rgb, l0 + i * _step)) >= _minText) up = i;
    }
    if (down == null && up == null) return rgb;
    final useDown = up == null || (down != null && down <= up);
    return _withLightness(rgb, l0 + (useDown ? -down! : up) * _step);
  }

  static List<int> _shiftUntil(List<int> rgb, List<List<int>> grounds, double ratio, int direction) {
    bool ok(List<int> c) => grounds.every((g) => _contrast(c, g) >= ratio);
    if (ok(rgb)) return rgb;
    final l0 = _toHsl(rgb)[2];
    for (var i = 1; i <= 200; i++) {
      final c = _withLightness(rgb, l0 + direction * i * _step);
      if (ok(c)) return c;
    }
    return direction > 0 ? _white : _charcoal;
  }

  static Color _color(List<int> c) => Color.fromARGB(
    255,
    c[0].clamp(0, 255),
    c[1].clamp(0, 255),
    c[2].clamp(0, 255),
  );

  static String _hex(List<int> c) =>
      '#${c.map((v) => v.clamp(0, 255).toRadixString(16).padLeft(2, '0')).join().toUpperCase()}';

  /// The roles for [color] on a light or dark (Black) storefront. An invalid
  /// or missing colour means Cave's own default.
  ///
  /// [grounds] are further surfaces the colour must also read on as text and
  /// as a graphic (an app theme whose page is navy rather than charcoal); they
  /// only ever move the text or graphic colour further, never the fill.
  factory ShopPalette.derive(Object? color, {bool dark = false, List<Color> grounds = const []}) {
    final base = (color is Color ? color : parseHex(color as String?)) ?? defaultColor;
    final rgb = _rgb(base);
    final page = _rgb(dark ? darkPage : lightPage);
    final card = _rgb(dark ? darkCard : lightCard);
    final surfaces = [page, card, for (final g in grounds) _rgb(g)];

    final fillRgb = _nudgeFill(rgb);
    final onFillRgb = _bestOn(fillRgb);

    final direction = dark ? 1 : -1;
    final textRgb = _shiftUntil(rgb, surfaces, _minText, direction);
    final graphicRgb = _shiftUntil(rgb, surfaces, _minGraphic, direction);

    final alpha = dark ? 0.18 : 0.1;
    final tintRgb = [for (var i = 0; i < 3; i++) rgb[i] * alpha + card[i] * (1 - alpha)];
    final tintSolid = [for (final v in tintRgb) _round(v)];
    final tintGrounds = [
      tintSolid,
      for (final g in grounds) [for (var i = 0; i < 3; i++) _round(rgb[i] * alpha + _rgb(g)[i] * (1 - alpha))],
    ];
    final tintText = _shiftUntil(textRgb, tintGrounds, _minText, direction);

    return ShopPalette(
      source: _color(rgb),
      fill: _color(fillRgb),
      onFill: _color(onFillRgb),
      text: _color(tintText),
      graphic: _color(graphicRgb),
      tint: Color.fromRGBO(rgb[0], rgb[1], rgb[2], alpha),
      tintSolid: _color(tintSolid),
      outline: _contrast(fillRgb, page) < _minGraphic,
      adjustedFill: _hex(fillRgb) != _hex(rgb),
      adjustedText: _hex(tintText) != _hex(rgb),
    );
  }

  /// "#RRGGBB" of [c], as the web returns it.
  static String hexOf(Color c) => _hex(_rgb(c));
}
