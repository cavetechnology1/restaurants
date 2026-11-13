// The v14->v15 migration: order_items.unit_cost (what each sold item cost,
// for profit reports - older sales get today's product cost) and
// orders.loyalty_redeemed. Builds a real current database, turns it back
// into the v14 shape, then upgrades it through AppDatabase.init().
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.basePath);
  final String basePath;

  @override
  Future<String?> getApplicationSupportPath() async => basePath;
}

void main() {
  test(
    'v15 adds unit_cost (filled from product costs) and loyalty_redeemed',
    () async {
      final tempDir = await Directory.systemTemp.createTemp('cave_restaurants_v15_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });
      PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;

      // 1. A current database, turned back into a v14 one with an old sale.
      await AppDatabase.instance.init();
      final db = AppDatabase.instance.db;
      final productId = await db.insert('products', {
        'name': 'Coffee',
        'sku': 'c1',
        'barcode': '',
        'cost_price': 0.8,
        'sell_price': 2,
      });
      final orderId = await db.insert('orders', {
        'receipt_number': 'R-1',
        'user_id': 1,
        'subtotal': 4,
        'discount_amount': 0,
        'tax_amount': 0,
        'total_amount': 4,
        'paid_amount': 4,
        'due_amount': 0,
        'currency_code': 'USD',
        'exchange_rate': 1,
        'payment_method': 'cash',
        'status': 'completed',
      });
      await db.insert('order_items', {
        'order_id': orderId,
        'product_id': productId,
        'product_name': 'Coffee',
        'qty': 2,
        'unit_price': 2,
        'discount': 0,
        'line_total': 4,
      });
      await db.execute('ALTER TABLE order_items DROP COLUMN unit_cost');
      await db.execute('ALTER TABLE orders DROP COLUMN loyalty_redeemed');
      await db.execute('PRAGMA user_version = 14');
      await AppDatabase.instance.close();

      // 2. Upgrade.
      await AppDatabase.instance.init();
      addTearDown(() => AppDatabase.instance.close());
      final upgraded = AppDatabase.instance.db;

      final item = OrderItemEntity.fromMap(
        (await upgraded.query('order_items')).single,
      );
      expect(item.unitCost, 0.8);
      expect(item.profit, closeTo(4 - 1.6, 1e-9));

      final order = OrderEntity.fromMap(
        (await upgraded.query('orders')).single,
      );
      expect(order.loyaltyRedeemed, isFalse);
    },
  );
}
