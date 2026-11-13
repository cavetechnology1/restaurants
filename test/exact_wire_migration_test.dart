import 'dart:io';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'v29 migration preserves pending money and never enrolls legacy rows',
    () async {
      final previous = PathProviderPlatform.instance;
      final temp = await Directory.systemTemp.createTemp('wire_migration_');
      PathProviderPlatform.instance = _Paths(temp.path);
      try {
        await AppDatabase.instance.init();
        final db = AppDatabase.instance.db;
        final id = await db.insert('orders', {
          'receipt_number': 'legacy',
          'user_id': 1,
          'subtotal': 10.0,
          'total_amount': 10.0,
          'paid_amount': 2.0,
          'due_amount': 8.0,
          'cloud_actor_uid': 'owner',
          'cloud_shop_id': 'shop',
        });
        await db.insert('due_payments', {
          'order_id': id,
          'amount': 2.0,
          'method': 'cash',
          'user_id': 1,
          'cloud_actor_uid': 'owner',
          'cloud_shop_id': 'shop',
        });
        final ordersBefore = await db.query('orders'),
            paymentsBefore = await db.query('due_payments');
        await db.execute('DROP TABLE exact_wire_intents');
        await db.execute('PRAGMA user_version=29');
        await AppDatabase.instance.close();
        await AppDatabase.instance.init();
        expect(await AppDatabase.instance.db.query('orders'), ordersBefore);
        expect(
          await AppDatabase.instance.db.query('due_payments'),
          paymentsBefore,
        );
        expect(
          await AppDatabase.instance.db.query('exact_wire_intents'),
          isEmpty,
        );
      } finally {
        await AppDatabase.instance.close();
        PathProviderPlatform.instance = previous;
        await temp.delete(recursive: true);
      }
    },
  );
  test(
    'v30 migration preserves unresolved conflicts with no assumed revision',
    () async {
      final previous = PathProviderPlatform.instance;
      final temp = await Directory.systemTemp.createTemp('revision_migration_');
      PathProviderPlatform.instance = _Paths(temp.path);
      try {
        await AppDatabase.instance.init();
        final db = AppDatabase.instance.db;
        await db.insert('cloud_order_state', {
          'cloud_id': 'old-sale',
          'snapshot_json': '{}',
          'conflict': 'ORDER_RECONCILIATION_REQUIRED',
        });
        await db.execute('DROP TABLE cloud_order_refresh_versions');
        await db.execute('PRAGMA user_version=30');
        await AppDatabase.instance.close();
        await AppDatabase.instance.init();
        final rows = await AppDatabase.instance.db.query(
          'cloud_order_refresh_versions',
        );
        expect(rows.single['cloud_id'], 'old-sale');
        expect(rows.single['seconds'], isNull);
        expect(rows.single['nanos'], isNull);
        expect(rows.single['must_refresh'], 1);
        expect(
          (await AppDatabase.instance.db.query(
            'cloud_order_state',
          )).single['conflict'],
          'ORDER_RECONCILIATION_REQUIRED',
        );
      } finally {
        await AppDatabase.instance.close();
        PathProviderPlatform.instance = previous;
        await temp.delete(recursive: true);
      }
    },
  );
}
