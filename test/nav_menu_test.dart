import 'package:cave_restaurants/core/services/pos_product_boundary.dart';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:cave_restaurants/core/l10n/translations_ar.dart';
import 'package:cave_restaurants/core/l10n/translations_en.dart';
import 'package:cave_restaurants/features/shared/nav_menu.dart';

// The menu all Cave apps share (docs/navigation-spec.json in the web
// project, copied here by scripts/sync-shared-cases.mjs).
Map<String, dynamic> _spec() =>
    jsonDecode(File('test/fixtures/navigation_spec.json').readAsStringSync())
        as Map<String, dynamic>;

void main() {
  test(
    'the drawer follows the shared navigation spec: same groups, items and order',
    () {
      final expected = <Map<String, Object>>[];
      for (final g in (_spec()['shopMenu'] as List)) {
        final ids = [
          for (final i in (g['items'] as List))
            if ((i['surfaces'] as List).contains('pos') &&
                (i['id'] != 'summary' || PosProductBoundary.legacyShopsEnabled))
              i['id'] as String,
        ];
        // Restaurants adds its local inventory workflow to the shared POS base.
        if (g['id'] == 'catalog') ids.insert(0, 'ingredients');
        if (ids.isNotEmpty) {
          expected.add({'id': g['id'] as String, 'items': ids});
        }
      }
      final actual = [
        for (final g in posNavMenu)
          {
            'id': g.id,
            'items': [for (final i in g.items) i.id],
          },
      ];
      expect(actual, expected);
    },
  );

  test(
    'every group and item has its own icon, route and a label in English and Arabic',
    () {
      final items = [for (final g in posNavMenu) ...g.items];
      expect(items.map((i) => i.icon.codePoint).toSet().length, items.length);
      expect(items.map((i) => i.route).toSet().length, items.length);
      for (final key in [
        for (final g in posNavMenu) g.labelKey,
        for (final i in items) i.labelKey,
      ]) {
        expect(translationsEn[key], isNotNull, reason: 'en $key');
        expect(translationsAr[key], isNotNull, reason: 'ar $key');
        expect(translationsEn[key], isNotEmpty, reason: 'en $key');
        expect(translationsAr[key], isNotEmpty, reason: 'ar $key');
      }
    },
  );

  test('finds the group of a route', () {
    expect(navGroupOf('/orders'), 'sales');
    expect(navGroupOf('/expiry'), 'stock');
    expect(navGroupOf('/accounting'), 'money');
    expect(navGroupOf('/features-guide'), 'shop');
    expect(navGroupOf('/nowhere'), isNull);
  });
}
