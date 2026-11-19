import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/l10n/translations_ar.dart';
import 'package:cave_restaurants/core/l10n/translations_en.dart';
import 'package:cave_restaurants/core/models/starter_templates.dart';
import 'package:cave_restaurants/core/services/pos_product_boundary.dart';
import 'package:cave_restaurants/features/dashboard/setup_checklist.dart';

void main() {
  test('desktop setup steps', () {
    final fresh = DesktopSetupStep.of(
      hasBusinessType: false,
      categories: 0,
      hasShopDetails: false,
      products: 0,
      hasPrinter: false,
      sales: 0,
      online: false,
    );
    expect(fresh.map((s) => s.id), [
      'type',
      'shop',
      'products',
      'printer',
      'sale',
      if (PosProductBoundary.legacyShopsEnabled) 'online',
    ]);
    expect(fresh.where((s) => s.done), isEmpty);
    final ready = DesktopSetupStep.of(
      hasBusinessType: false,
      categories: 3,
      hasShopDetails: true,
      products: 5,
      hasPrinter: true,
      sales: 1,
      online: true,
    );
    expect(ready.every((s) => s.done), isTrue);
  });

  test('templates match the online ones and every type has a label', () {
    expect(starterTemplates['bakery']!.map((c) => c.$2), [
      'مناقيش',
      'معجنات وحلويات',
      'مشروبات',
    ]);
    for (final type in starterTemplates.keys) {
      expect(starterTemplates[type]!.length, lessThanOrEqualTo(3));
      expect(translationsEn['businessType_$type'], isNotNull);
      expect(translationsAr['businessType_$type'], isNotNull);
    }
  });
}
