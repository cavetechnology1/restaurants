import 'dart:io';

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/backup_archive_worker.dart'
    show backupFileChecksum;
import 'package:cave_restaurants/core/services/backup_service.dart';
import 'package:cave_restaurants/core/services/order_history_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _OwnedPaths extends PathProviderPlatform {
  _OwnedPaths(this.path);
  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;
  final backups = BackupService();
  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('restaurant_backup_scale_');
    final previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _OwnedPaths(tempDir.path);
    addTearDown(() async {
      await AppDatabase.instance.close();
      PathProviderPlatform.instance = previousPaths;
      await tempDir.delete(recursive: true);
    });
    await AppDatabase.instance.init();
  });

  // Run this file explicitly to keep release QA outside daily test discovery.
  const largeOrderCount = int.fromEnvironment(
    'CAVE_LARGE_BACKUP_ORDERS',
    defaultValue: 75000,
  );
  test(
    'large fictional history survives portable backup and restore',
    () async {
      expect(largeOrderCount, inInclusiveRange(1000, 500000));
      final db = AppDatabase.instance.db;
      final product = await db.insert('products', {
        'name': 'Synthetic qualification dish',
        'sku': 'QUAL-DISH-1',
        'barcode': 'QUAL-1',
        'sell_price': 2.0,
        'cost_price': 1,
      });
      final image = File(p.join(tempDir.path, 'product_images', 'dish.png'));
      final imageBytes =
          await File('assets/images/cave_logo.png').readAsBytes();
      await image.create(recursive: true);
      await image.writeAsBytes(imageBytes);
      await db.update(
        'products',
        {'image_path': image.path},
        where: 'id = ?',
        whereArgs: [product],
      );

      final seed = Stopwatch()..start();
      await db.transaction((txn) async {
        await txn.execute("""
          WITH RECURSIVE catalog(n) AS (
            VALUES(2)
            UNION ALL SELECT n + 1 FROM catalog WHERE n < 20000
          )
          INSERT INTO products (name, sku, barcode, sell_price, cost_price)
          SELECT 'Synthetic menu dish ' || n, 'QUAL-DISH-' || n, 'QUAL-' || n, 2, 1
          FROM catalog
          """);
        await txn.execute(
          """
          WITH RECURSIVE numbers(n) AS (
            VALUES(1)
            UNION ALL SELECT n + 1 FROM numbers WHERE n < ?
          )
          INSERT INTO orders (
            receipt_number, user_id, subtotal, total_amount, paid_amount,
            currency_code, currency_decimal_places, payment_method,
            table_number, created_at, notes
          )
          SELECT 'STRESS-' || n, 1, 10, 10, 10, 'USD', 2, 'split',
                 'Table ' || (1 + n % 20),
                 datetime('2026-11-18 12:00:00', '-' || n || ' minutes'),
                 'Fictional saved table receipt ' || n
          FROM numbers
          """,
          [largeOrderCount],
        );
        await txn.execute(
          """
          INSERT INTO order_items (
            order_id, product_id, product_name, qty, unit_price, line_total
          )
          SELECT orders.id, ?, 'Synthetic qualification dish', 1, 2.0, 2.0
          FROM orders CROSS JOIN (
            SELECT 1 UNION ALL SELECT 2 UNION ALL SELECT 3 UNION ALL SELECT 4 UNION ALL SELECT 5
          )
          """,
          [product],
        );
        await txn.execute("""
          INSERT INTO order_tenders (
            order_id, kind, currency_code, amount, amount_in_base
          )
          SELECT orders.id, 'tender', 'USD', 5, 5
          FROM orders CROSS JOIN (SELECT 1 UNION ALL SELECT 2)
          """);
        await txn.insert('table_tabs', {
          'table_name': 'Synthetic open table',
          'note': 'Fictional tab kept across restore',
        });
      });
      seed.stop();

      const filter = (
        from: null as DateTime?,
        method: 'all',
        search: '',
        customerReference: 'Customer #{id}',
      );
      final history = OrderHistoryService();
      final summaryClock = Stopwatch()..start();
      final overview = await history.overview(filter, includeArchived: false);
      summaryClock.stop();
      expect(overview.count, largeOrderCount);
      expect(overview.currencies.single.total, '${largeOrderCount * 10}.00');
      final pageClock = Stopwatch()..start();
      final newest = await history.page(
        (filter: filter, page: 0, size: 25),
        includeArchived: false,
        cached: overview,
      );
      final oldest = await history.page(
        (filter: filter, page: largeOrderCount ~/ 25, size: 25),
        includeArchived: false,
        cached: overview,
      );
      pageClock.stop();
      expect(newest.overview, same(overview));
      expect(oldest.overview, same(overview));
      expect(newest.rows.first.order.receiptNumber, 'STRESS-1');
      expect(oldest.rows.last.order.receiptNumber, 'STRESS-$largeOrderCount');

      final exporting = Stopwatch()..start();
      final backupStages = <String>{};
      final backup = await backups.createBackup(
        onProgress: (event) => backupStages.add(event.stage),
      );
      exporting.stop();
      final archiveBytes = await File(backup).length();
      expect(archiveBytes, greaterThan(0));
      expect(backupStages, containsAll(['preparing', 'done']));
      final sourceHash = await backupFileChecksum(backup);

      await db.delete('table_tabs');
      await db.delete('order_tenders', where: 'order_id = ?', whereArgs: [1]);
      await db.delete('order_items', where: 'order_id = ?', whereArgs: [1]);
      await db.delete('orders', where: 'id = ?', whereArgs: [1]);
      await image.delete();

      final restoring = Stopwatch()..start();
      final restoreStages = <String>{};
      await backups.restoreBackup(
        backup,
        onProgress: (event) => restoreStages.add(event.stage),
      );
      restoring.stop();
      expect(restoreStages, containsAll(['verifying', 'restoring', 'done']));
      expect(await backupFileChecksum(backup), sourceHash);

      // A subsequent open must find a coherent database after the restore
      // publication journal is gone.
      await AppDatabase.instance.close();
      await AppDatabase.instance.init();
      final restored = AppDatabase.instance.db;
      Future<int> count(String table) async =>
          (await restored.rawQuery(
                'SELECT COUNT(*) FROM $table',
              )).single.values.single
              as int;
      expect(await count('orders'), largeOrderCount);
      expect(await count('order_items'), largeOrderCount * 5);
      expect(await count('products'), 20000);
      expect(await count('order_tenders'), largeOrderCount * 2);
      expect(await count('table_tabs'), 1);
      expect(await restored.rawQuery('PRAGMA integrity_check'), [
        {'integrity_check': 'ok'},
      ]);
      expect(await restored.rawQuery('PRAGMA foreign_key_check'), isEmpty);
      for (final receipt in [1, largeOrderCount ~/ 2, largeOrderCount]) {
        final order =
            (await restored.query(
              'orders',
              where: 'receipt_number = ?',
              whereArgs: ['STRESS-$receipt'],
            )).single;
        expect(order['total_amount'], 10);
        expect(order['table_number'], 'Table ${1 + receipt % 20}');
        expect(order['notes'], 'Fictional saved table receipt $receipt');
        final items = await restored.query(
          'order_items',
          where: 'order_id = ?',
          whereArgs: [order['id']],
        );
        final tenders = await restored.query(
          'order_tenders',
          where: 'order_id = ?',
          whereArgs: [order['id']],
        );
        expect(items.map((row) => row['line_total']), [2, 2, 2, 2, 2]);
        expect(tenders.map((row) => row['amount_in_base']), [5, 5]);
      }
      expect(await image.readAsBytes(), imageBytes);
      expect(
        await File(p.join(tempDir.path, '.restore-state.json')).exists(),
        isFalse,
      );
      stdout.writeln(
        'Backup qualification: $largeOrderCount orders, 20000 products, '
        '${largeOrderCount * 5} items, ${largeOrderCount * 2} tenders, '
        '$archiveBytes ZIP bytes, seed ${seed.elapsedMilliseconds} ms, '
        'receipt summary ${summaryClock.elapsedMilliseconds} ms, '
        'first and last page ${pageClock.elapsedMilliseconds} ms, '
        'backup ${exporting.elapsedMilliseconds} ms, '
        'restore ${restoring.elapsedMilliseconds} ms, '
        'test process peak RSS ${ProcessInfo.maxRss} bytes',
      );
    },
    timeout: const Timeout(Duration(minutes: 8)),
  );
}
