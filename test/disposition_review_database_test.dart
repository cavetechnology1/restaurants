import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/disposition_review_service.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  test(
    'real AppDatabase schema stores whole sale snapshot without economic changes',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'disposition_actual_schema_',
      );
      final previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(temp.path);
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      await AppDatabase.instance.init();
      addTearDown(() async {
        await AppDatabase.instance.close();
        PathProviderPlatform.instance = previous;
        await temp.delete(recursive: true);
      });
      final db = AppDatabase.instance.db;
      final actor = (await db.query('users', limit: 1)).single['id'] as int;
      final product = await db.insert('products', {
        'name': 'Fake meal',
        'sku': 'review-test',
        'barcode': '',
        'sell_price': 4,
      });
      final order = await db.insert('orders', {
        'receipt_number': 'review-fake-1',
        'user_id': actor,
        'subtotal': 8,
        'total_amount': 8,
        'paid_amount': 8,
      });
      final item = await db.insert('order_items', {
        'order_id': order,
        'product_id': product,
        'product_name': 'Fake meal',
        'qty': 2,
        'unit_price': 4,
        'line_total': 8,
      });
      final tables = ['orders', 'order_items', 'order_tenders', 'products'];
      final before = {for (final table in tables) table: await db.query(table)};
      final s = DispositionReviewService(db);
      await s.record(
        operationKey: 'actual-schema-review',
        actorId: actor,
        orderId: order,
        itemId: item,
        preparation: 'unknown',
        decision: 'needs_review',
        reason: 'Fake operator inspection',
      );
      expect((await s.items(actor)).single['id'], item);
      expect((await s.history(actor)).single['actor_id'], actor);
      for (final table in tables) {
        expect(await db.query(table), before[table]);
      }
      final saved = await s.history(actor);
      await AppDatabase.instance.close();
      await AppDatabase.instance.init();
      final reopened = DispositionReviewService(AppDatabase.instance.db);
      await reopened.record(
        operationKey: 'actual-schema-review',
        actorId: actor,
        orderId: order,
        itemId: item,
        preparation: 'unknown',
        decision: 'needs_review',
        reason: 'Fake operator inspection',
      );
      expect(await reopened.history(actor), saved);
      for (final table in tables) {
        expect(await AppDatabase.instance.db.query(table), before[table]);
      }
    },
  );
}
