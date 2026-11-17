import 'package:cave_restaurants/core/services/economic_order_guard.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  bool projection(
    String? protocol, {
    bool owner = false,
    bool action = false,
  }) => isNonEconomicOrderProjection(
    protocol: protocol,
    hasEconomicOwner: owner,
    hasBookkeepingAction: action,
  );

  for (final product in ['pos', 'restaurants']) {
    for (final kind in ['projection', 'release']) {
      for (final version in ['v1', 'v999', '']) {
        test('$product $kind $version never represents an economic sale', () {
          // The marker alone is sufficient. Release acknowledgements actually
          // omit owner/action fields, and neither product's copies are sales.
          expect(projection('cave-$product-web-order-$kind-$version'), isTrue);
        });
      }
    }
  }

  test('each explicit non-economic field remains sufficient on its own', () {
    expect(projection(null, owner: true), isTrue);
    expect(projection(null, action: true), isTrue);
    expect(projection('unrelated-protocol', owner: true), isTrue);
    expect(projection('unrelated-protocol', action: true), isTrue);
  });

  test(
    'ordinary historical order envelopes retain their previous treatment',
    () {
      expect(projection(null), isFalse);
      expect(projection(''), isFalse);
      expect(projection('unrelated-protocol'), isFalse);
      expect(projection('idempotent-pos-orders-v1'), isFalse);
    },
  );
}
