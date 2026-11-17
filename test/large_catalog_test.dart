import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/customer_service.dart';
import 'package:cave_restaurants/core/services/order_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/product_service.dart';

class _NoNetwork extends HttpOverrides {
  int calls = 0;
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    calls++;
    throw StateError('Free local catalog must not use the network');
  }
}

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  test(
    'a large restored catalog keeps selling and reads history through its date index',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'cave_large_catalog_',
      );
      final oldPaths = PathProviderPlatform.instance;
      final oldOverrides = HttpOverrides.current, network = _NoNetwork();
      HttpOverrides.global = network;
      expect(
        () => HttpClient(),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'canary',
            'Free local catalog must not use the network',
          ),
        ),
      );
      expect(
        network.calls,
        1,
        reason: 'Prove the test zone intercepts HTTP client creation',
      );
      network.calls = 0;
      PathProviderPlatform.instance = _Paths(directory.path);
      addTearDown(() {
        HttpOverrides.global = oldOverrides;
        PathProviderPlatform.instance = oldPaths;
      });
      await AppDatabase.instance.init();
      await PreferencesService().ensureTable();
      addTearDown(() async {
        await AppDatabase.instance.close();
        await directory.delete(recursive: true);
      });
      final db = AppDatabase.instance.db;
      final seed = Stopwatch()..start();
      await db.transaction((txn) async {
        var batch = txn.batch();
        for (var i = 0; i < 5000; i++) {
          batch.insert('products', {
            'name': 'Product $i',
            'sku': 'sku-$i',
            'barcode': 'code-$i',
            'cost_price': 1,
            'sell_price': 2,
            'stock_qty': 10,
            'currency_code': 'USD',
          });
        }
        await batch.commit(noResult: true);
        batch = txn.batch();
        for (var i = 0; i < 1000; i++) {
          batch.insert('customers', {'name': 'Capacity customer $i'});
        }
        await batch.commit(noResult: true);
        for (var start = 0; start < 50000; start += 1000) {
          batch = txn.batch();
          for (var i = start; i < start + 1000; i++) {
            batch.insert('orders', {
              'receipt_number': 'history-$i',
              'user_id': 1,
              'subtotal': 2,
              'total_amount': 2,
              'paid_amount': 2,
              'due_amount': 0,
              'status': 'completed',
              'sync_status': 'synced',
              'created_at':
                  DateTime.utc(
                    2025,
                  ).add(Duration(minutes: i)).toIso8601String(),
            });
          }
          await batch.commit(noResult: true);
        }
      });
      seed.stop();
      final history = Stopwatch()..start();
      final rows = await db.rawQuery(
        'SELECT * FROM orders ORDER BY created_at DESC LIMIT 50',
      );
      history.stop();
      expect(rows.length, 50);
      final plan = await db.rawQuery(
        'EXPLAIN QUERY PLAN SELECT * FROM orders ORDER BY created_at DESC LIMIT 50',
      );
      expect(plan.toString(), contains('idx_orders_date'));
      final cloud = CloudSyncService();
      final service = ProductService(cloud);
      final product = (await service.findBySku('sku-0'))!;
      final prefs = PreferencesService();
      expect(await prefs.getString('cloud_sync_shop_id'), isNull);
      expect(await prefs.getString('pos_registration_token'), isNull);
      final created = await service.create(
        product.copyWith(
          name: 'Product 5001',
          sku: 'new-local-sku',
          barcode: 'new-local-barcode',
        ),
      );
      expect(created.limitReached, isFalse);
      expect(created.id, isNotNull);
      expect(created.id, isNot(product.id));
      final added = await service.findBySku('new-local-sku');
      expect(added?.id, created.id);
      expect(added?.barcode, 'new-local-barcode');
      expect((await service.findBySku('sku-0'))?.id, product.id);
      expect(
        (await db.rawQuery('SELECT COUNT(*) AS c FROM products')).single['c'],
        5001,
      );
      final customerCount =
          (await db.rawQuery('SELECT COUNT(*) AS c FROM customers')).single['c']
              as int;
      expect(customerCount, greaterThanOrEqualTo(1000));
      final addedCustomer = await CustomerService(
        cloud,
      ).create(const CustomerEntity(id: 0, name: 'Capacity addition'));
      expect(addedCustomer.limitReached, isFalse);
      expect(addedCustomer.id, isNotNull);
      expect(
        (await db.query(
          'customers',
          where: 'id=?',
          whereArgs: [addedCustomer.id],
        )).single['name'],
        'Capacity addition',
      );
      expect(
        (await db.rawQuery('SELECT COUNT(*) AS c FROM customers')).single['c'],
        customerCount + 1,
      );
      final checkout = Stopwatch()..start();
      final sale = await OrderService().createOrder(
        items: [CartItem(product: product, qty: 1, unitPrice: 2)],
        userId: 1,
        discountAmount: 0,
        taxAmount: 0,
        paidAmount: 2,
        paymentMethod: 'cash',
        currencyCode: 'USD',
        exchangeRate: 1,
      );
      checkout.stop();
      expect(sale.totalAmount, 2);
      expect(
        (await db.rawQuery('SELECT COUNT(*) AS c FROM orders')).first['c'],
        50001,
      );
      expect(await prefs.getString('cloud_sync_shop_id'), isNull);
      expect(await prefs.getString('pos_registration_token'), isNull);
      expect(network.calls, 0);
      // Measurements are informational: CI hardware differs, correctness does not.
      // ignore: avoid_print
      print(
        'CAPACITY_BENCH products=5000 orders=50000 seed_ms=${seed.elapsedMilliseconds} history_page_ms=${history.elapsedMilliseconds} checkout_ms=${checkout.elapsedMilliseconds}',
      );
    },
  );
}
