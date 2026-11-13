import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/utils/catalog_pricing.dart';

void main() {
  test('missing and empty cloud labels inherit without a USD guess', () {
    expect(inheritedCatalogCurrency(null, 'TMN'), 'TMN');
    expect(inheritedCatalogCurrency('', 'TMN'), 'TMN');
    expect(inheritedCatalogCurrency('LBP', 'USD'), 'LBP');
  });
  test(
    'inherited catalog serialization never converts numeric amounts or mutates legacy provenance',
    () {
      final old = <String, dynamic>{
        'currency': 'USD',
        'price': 1.0001,
        'costPrice': 0.2222,
        'variations': [
          {'price': 0.0001, 'currency': 'USD'},
        ],
      };
      final next = inheritedCatalogFields(old);
      expect(next.containsKey('currency'), isFalse);
      expect(next['price'], 1.0001);
      expect(next['costPrice'], 0.2222);
      expect(
        (next['variations'] as List).first.containsKey('currency'),
        isFalse,
      );
      expect(old['currency'], 'USD');
    },
  );
  test(
    'missing labels inherit, foreign parents or options stay quarantined',
    () {
      expect(catalogCurrencyCompatible({'price': 150000}, 'TMN'), isTrue);
      expect(catalogCurrencyCompatible({'variations': {}}, 'USD'), isFalse);
      expect(
        catalogCurrencyCompatible({
          'variations': [null],
        }, 'USD'),
        isFalse,
      );
      expect(catalogCurrencyCompatible({'currency': 'LBP'}, 'USD'), isFalse);
      expect(
        catalogCurrencyCompatible({
          'variations': [
            {'currency': 'LBP'},
          ],
        }, 'USD'),
        isFalse,
      );
      expect(
        catalogCurrencyCompatible({
          'variations': [
            {'currency': ''},
          ],
        }, 'USD'),
        isTrue,
      );
    },
  );
}
