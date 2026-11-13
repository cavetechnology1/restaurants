import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/online_order_cart.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const product = ProductEntity(
    id: 1,
    name: 'Tea',
    sku: '',
    barcode: '',
    costPrice: 1,
    sellPrice: 7,
    stockQty: 10,
    lowStockThreshold: 0,
    currencyCode: 'USD',
  );
  TableOrder source({
    double qty = 2,
    double price = 5,
    bool missing = false,
    bool empty = false,
  }) => TableOrder(
    id: 'order',
    table: '1',
    status: 'pending',
    createdAt: DateTime.utc(2026),
    items:
        empty
            ? []
            : [
              (
                productId: 'p1',
                name: 'Tea',
                qty: qty,
                unitPrice: price,
                note: 'No sugar',
              ),
              if (missing)
                (
                  productId: 'missing',
                  name: 'Cake',
                  qty: 1,
                  unitPrice: 3,
                  note: null,
                ),
            ],
  );
  test(
    'complete resolution preserves source quantity, price and note',
    () async {
      final items = await resolveOnlineOrderCart(
        source(),
        (_) async => product,
      );
      expect(items.single.qty, 2);
      expect(items.single.unitPrice, 5); // not today's catalog price
      expect(items.single.note, 'No sugar');
    },
  );
  test(
    'one missing product rejects the whole cart rather than charging a subset',
    () async {
      await expectLater(
        resolveOnlineOrderCart(
          source(missing: true),
          (id) async => id == 'p1' ? product : null,
        ),
        throwsA(
          isA<MissingOnlineOrderProducts>().having((e) => e.names, 'names', [
            'Cake',
          ]),
        ),
      );
    },
  );
  test(
    'empty and invalid quantities/prices fail before product lookup',
    () async {
      var lookups = 0;
      for (final order in [
        source(empty: true),
        source(qty: 0),
        source(qty: -1),
        source(qty: double.nan),
        source(price: -1),
        source(price: double.infinity),
      ]) {
        await expectLater(
          resolveOnlineOrderCart(order, (_) async {
            lookups++;
            return product;
          }),
          throwsArgumentError,
        );
      }
      expect(lookups, 0);
    },
  );
}
