import 'dart:io';

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/secret_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'receipt index upgrade preserves prior rows in a sealed local snapshot',
    () async {
      final previous = PathProviderPlatform.instance;
      final root = await Directory.systemTemp.createTemp('schema_snapshot_');
      PathProviderPlatform.instance = _Paths(root.path);
      final database = AppDatabase.instance;
      final oldVersion = AppDatabase.schemaVersion - 1;
      try {
        await database.init();
        final db = database.db;
        final receipt = await db.insert('orders', {
          'receipt_number': 'snapshot-fixture',
          'user_id': 1,
          'subtotal': 8.0,
          'total_amount': 8.0,
        });
        final secret = SecretStore.sessionKeys.first;
        await db.insert('app_settings', {
          'key': secret,
          'value': 'fictional-session',
        });
        await db.execute('DROP INDEX idx_order_items_receipt');
        await db.setVersion(oldVersion);
        await database.close();

        await database.init();
        expect(await database.db.getVersion(), AppDatabase.schemaVersion);
        final plan = await database.db.rawQuery(
          'EXPLAIN QUERY PLAN SELECT * FROM order_items WHERE order_id = ? ORDER BY id',
          [receipt],
        );
        expect(plan.single['detail'], contains('idx_order_items_receipt'));

        final snapshots =
            await root
                .list()
                .where(
                  (entry) => p
                      .basename(entry.path)
                      .startsWith('schema-v$oldVersion-to-v'),
                )
                .toList();
        expect(snapshots, hasLength(1));
        final previousCopy = await databaseFactoryFfi.openDatabase(
          p.join(snapshots.single.path, 'cave_restaurants.db'),
          options: OpenDatabaseOptions(readOnly: true, singleInstance: false),
        );
        try {
          expect(await previousCopy.getVersion(), oldVersion);
          expect(
            await previousCopy.query('orders'),
            await database.db.query('orders'),
          );
          expect(
            await previousCopy.query(
              'app_settings',
              where: 'key = ?',
              whereArgs: [secret],
            ),
            isEmpty,
          );
          expect(
            await database.db.query(
              'app_settings',
              where: 'key = ?',
              whereArgs: [secret],
            ),
            hasLength(1),
          );
          expect(
            await File(
              p.join(snapshots.single.path, 'incomplete.sqlite'),
            ).exists(),
            isFalse,
          );
        } finally {
          await previousCopy.close();
        }
      } finally {
        await database.close();
        PathProviderPlatform.instance = previous;
        await root.delete(recursive: true);
      }
    },
  );

  test('refuses a newer local schema without relabeling its data', () async {
    final previous = PathProviderPlatform.instance;
    final root = await Directory.systemTemp.createTemp('newer_schema_');
    PathProviderPlatform.instance = _Paths(root.path);
    final database = AppDatabase.instance;
    final newer = AppDatabase.schemaVersion + 1;
    try {
      await database.init();
      final receipt = await database.db.insert('orders', {
        'receipt_number': 'newer-schema-fixture',
        'user_id': 1,
        'subtotal': 8.0,
        'total_amount': 8.0,
      });
      await database.db.setVersion(newer);
      await database.close();

      await expectLater(
        database.init(),
        throwsA(
          predicate(
            (error) => error.toString().contains('requires a newer app'),
          ),
        ),
      );
      final stored = await databaseFactoryFfi.openDatabase(
        p.join(root.path, 'cave_restaurants.db'),
        options: OpenDatabaseOptions(readOnly: true, singleInstance: false),
      );
      try {
        expect(await stored.getVersion(), newer);
        expect((await stored.query('orders')).single['id'], receipt);
      } finally {
        await stored.close();
      }
    } finally {
      await database.close();
      PathProviderPlatform.instance = previous;
      await root.delete(recursive: true);
    }
  });
}
