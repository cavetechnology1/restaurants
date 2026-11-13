// Currency deletion safety against a real temp database: a currency
// referenced by a product is protected by a real foreign key (SQLite
// refuses the delete); a currency only referenced by past orders (no FK
// there) is still deletable, but detectably so the UI can warn first.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/currency_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/product_service.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.basePath);
  final String basePath;

  @override
  Future<String?> getApplicationSupportPath() async => basePath;
}

void main() {
  late Directory tempDir;
  late CurrencyService currencies;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('cave_restaurants_currency_safety_');
    PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
    await AppDatabase.instance.db.update('shop_profile', {'base_currency': 'LBP'}, where: 'id=1');
    await AppDatabase.instance.db.insert('currencies', {
      'code': 'LBP',
      'name': 'Lebanese Pound',
      'symbol': 'LBP',
      'rate_to_base': 90000.0,
    });
    currencies = CurrencyService();
  });

  tearDown(() async {
    await AppDatabase.instance.close();
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  test('a currency with no products or orders is freely deletable', () async {
    expect(await currencies.isUsedByPastOrders('LBP'), isFalse);
    await currencies.delete('LBP');
    expect(await currencies.getByCode('LBP'), isNull);
  });

  test('deleting a currency still referenced by a product is refused by the database', () async {
    await ProductService(CloudSyncService()).create(
      const ProductEntity(
        id: 0,
        name: 'Halloumi',
        sku: 'H-1',
        barcode: '1',
        costPrice: 1,
        sellPrice: 2,
        stockQty: 1,
        lowStockThreshold: 1,
        currencyCode: 'LBP',
      ),
    );

    expect(
      () => currencies.delete('LBP'),
      throwsA(anything),
      reason: 'products.currency_code is a real foreign key',
    );
    expect(await currencies.getByCode('LBP'), isNotNull);
  });

  test('a currency used only by a past order is deletable, but flagged as used', () async {
    await AppDatabase.instance.db.insert('orders', {
      'receipt_number': 'R-1',
      'user_id': 1,
      'subtotal': 10,
      'total_amount': 10,
      'paid_amount': 10,
      'currency_code': 'LBP',
      'status': 'completed',
    });

    expect(await currencies.isUsedByPastOrders('LBP'), isTrue);
    // No foreign key on orders.currency_code - deleting must still succeed,
    // the caller is responsible for warning first (see currency_tab.dart).
    await currencies.delete('LBP');
    expect(await currencies.getByCode('LBP'), isNull);
  });
}
