import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/local_maintenance_service.dart';
import 'package:cave_restaurants/core/services/backup_service.dart';
import 'package:cave_restaurants/core/services/order_service.dart';
import 'package:cave_restaurants/core/services/analytics_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late LocalMaintenanceService service;
  late int ownerId, productId, customerId;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('cave_maintenance_test_');
    PathProviderPlatform.instance = _Paths(directory.path);
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
    ownerId = (await AppDatabase.instance.db.query('users')).first['id'] as int;
    productId = await AppDatabase.instance.db.insert('products', {
      'name': 'Medicine',
      'sku': 'med',
      'barcode': 'med',
      'sell_price': 10,
      'stock_qty': 17,
    });
    customerId = await AppDatabase.instance.db.insert('customers', {
      'name': 'Customer',
      'total_spent': 33,
      'total_orders': 4,
    });
    service = LocalMaintenanceService();
  });
  tearDown(() async {
    await AppDatabase.instance.close();
    await directory.delete(recursive: true);
  });
  Future<int> sale(
    String receipt, {
    double due = 0,
    String status = 'completed',
    String sync = 'synced',
    String? fulfillment,
    String date = '2020-01-01T10:00:00.000',
  }) async {
    final id = await AppDatabase.instance.db.insert('orders', {
      'receipt_number': receipt,
      'user_id': ownerId,
      'customer_id': customerId,
      'subtotal': 10,
      'total_amount': 10,
      'paid_amount': 10 - due,
      'due_amount': due,
      'status': status,
      'sync_status': sync,
      'created_at': date,
      'fulfillment_status': fulfillment,
    });
    await AppDatabase.instance.db.insert('order_items', {
      'order_id': id,
      'product_id': productId,
      'product_name': 'Medicine',
      'qty': 1,
      'unit_price': 10,
      'line_total': 10,
    });
    return id;
  }

  test(
    'archive preserves lifetime reports, stock, debt, customers and detailed receipts',
    () async {
      final completed = await sale('complete');
      await sale('unpaid', due: 6, status: 'partially_paid');
      await sale('delivery', fulfillment: 'out_for_delivery');
      await sale('refund', status: 'refunded');
      final priorTotals = await AnalyticsService().orderTotals(
        from: DateTime(2019),
        to: DateTime(2026),
      );
      final priorCustomer = await AppDatabase.instance.db.query('customers');
      final preview = await service.preview(
        ownerId: ownerId,
        cutoff: DateTime(2021),
      );
      expect(preview.rows.map((row) => row['id']), [completed]);
      final prepared = await service.prepare(
        ownerId: ownerId,
        preview: preview,
      );
      expect((await File(prepared.pdf).readAsBytes()).take(4).toList(), [
        37,
        80,
        68,
        70,
      ]);
      expect(await File(prepared.csv).readAsString(), contains('complete'));
      await service.archive(ownerId: ownerId, prepared: prepared);
      expect(
        (await OrderService().listOrders(includeArchived: false)).length,
        3,
      );
      expect((await OrderService().listOrders()).length, 4);
      expect((await OrderService().getItems(completed)).length, 1);
      expect(
        await AnalyticsService().orderTotals(
          from: DateTime(2019),
          to: DateTime(2026),
        ),
        priorTotals,
      );
      expect(await AppDatabase.instance.db.query('customers'), priorCustomer);
      expect(
        (await AppDatabase.instance.db.query('products')).first['stock_qty'],
        17,
      );
      await service.returnToHistory(ownerId: ownerId, archiveId: prepared.id);
      expect(
        (await OrderService().listOrders(includeArchived: false)).length,
        4,
      );
      expect(
        (await service.archives(ownerId: ownerId)).single['status'],
        'returned',
      );
    },
  );
  test(
    'linked cloud pending receipts and pending payments are excluded',
    () async {
      await PreferencesService().setString('cloud_sync_shop_id', 'linked');
      final eligible = await sale('synced');
      await sale('pending cloud', sync: 'pending');
      final payment = await sale('pending payment');
      await AppDatabase.instance.db.insert('due_payments', {
        'order_id': payment,
        'amount': 1,
        'method': 'cash',
        'user_id': ownerId,
        'sync_status': 'pending',
      });
      expect(
        (await service.preview(
          ownerId: ownerId,
          cutoff: DateTime(2021),
        )).rows.map((row) => row['id']),
        [eligible],
      );
    },
  );
  test(
    'changed preview and corrupted backup prevent archival; new orders remain active',
    () async {
      final original = await sale('old');
      final prepared = await service.prepare(
        ownerId: ownerId,
        preview: await service.preview(
          ownerId: ownerId,
          cutoff: DateTime(2021),
        ),
      );
      await sale('new');
      await AppDatabase.instance.db.update(
        'orders',
        {'notes': 'changed'},
        where: 'id = ?',
        whereArgs: [original],
      );
      await expectLater(
        service.archive(ownerId: ownerId, prepared: prepared),
        throwsA(isA<StateError>()),
      );
      expect(
        (await OrderService().listOrders(includeArchived: false)).length,
        2,
      );
      expect(await service.archives(ownerId: ownerId), isEmpty);
      final current = await service.prepare(
        ownerId: ownerId,
        preview: await service.preview(
          ownerId: ownerId,
          cutoff: DateTime(2021),
        ),
      );
      await File(current.backup).writeAsString('corrupt');
      await expectLater(
        service.archive(ownerId: ownerId, prepared: current),
        throwsA(isA<StateError>()),
      );
      expect(
        (await OrderService().listOrders(includeArchived: false)).length,
        2,
      );
    },
  );
  test('new receipts after a verified preview are never archived', () async {
    final original = await sale('old');
    final prepared = await service.prepare(
      ownerId: ownerId,
      preview: await service.preview(ownerId: ownerId, cutoff: DateTime(2021)),
    );
    final added = await sale('new', date: '2020-02-01T10:00:00.000');
    await service.archive(ownerId: ownerId, prepared: prepared);
    expect(
      (await OrderService().listOrders(includeArchived: false)).single.id,
      added,
    );
    expect((await OrderService().getById(original)), isNotNull);
  });
  test(
    'only owner can prepare or archive; open shifts are preserved',
    () async {
      final staff = await AppDatabase.instance.db.insert('users', {
        'username': 'staff',
        'display_name': 'Staff',
        'password_hash': 'x',
        'role': 'cashier',
      });
      await sale('open shift');
      await AppDatabase.instance.db.insert('shift_sessions', {
        'user_id': ownerId,
        'opening_cash': 0,
        'opened_at': '2019-01-01T00:00:00.000',
      });
      await expectLater(
        service.preview(ownerId: staff, cutoff: DateTime(2021)),
        throwsA(isA<StateError>()),
      );
      expect(
        (await service.preview(ownerId: ownerId, cutoff: DateTime(2021))).rows,
        isEmpty,
      );
    },
  );
  test(
    'database optimization backs up without changing financial totals',
    () async {
      await sale('retain');
      await service.optimize(ownerId: ownerId);
      expect((await OrderService().listOrders()).length, 1);
      expect(
        await PreferencesService().getString('last_verified_backup_path'),
        isNotNull,
      );
      expect(await AppDatabase.instance.db.rawQuery('PRAGMA integrity_check'), [
        {'integrity_check': 'ok'},
      ]);
    },
  );
  test(
    'archive backups stay pinned when ordinary backup retention runs',
    () async {
      await sale('pinned');
      final prepared = await service.prepare(
        ownerId: ownerId,
        preview: await service.preview(
          ownerId: ownerId,
          cutoff: DateTime(2021),
        ),
      );
      await service.archive(ownerId: ownerId, prepared: prepared);
      for (var i = 0; i < 11; i++) {
        await BackupService().createBackup();
      }
      expect(await File(prepared.backup).exists(), isTrue);
      expect(
        (await BackupService().verifyBackup(prepared.backup))['sha256'],
        prepared.checksum,
      );
    },
  );
  test(
    'later financial changes return archived receipts to active work',
    () async {
      final order = await sale('changed later');
      final prepared = await service.prepare(
        ownerId: ownerId,
        preview: await service.preview(
          ownerId: ownerId,
          cutoff: DateTime(2021),
        ),
      );
      await service.archive(ownerId: ownerId, prepared: prepared);
      await AppDatabase.instance.db.update(
        'orders',
        {'sync_status': 'synced', 'paid_amount': 10.0, 'status': 'completed'},
        where: 'id = ?',
        whereArgs: [order],
      );
      expect(await OrderService().listOrders(includeArchived: false), isEmpty);
      await AppDatabase.instance.db.update(
        'orders',
        {'paid_amount': 4.0, 'due_amount': 6.0, 'status': 'partially_paid'},
        where: 'id = ?',
        whereArgs: [order],
      );
      expect(
        (await OrderService().listOrders(
          includeArchived: false,
        )).single.dueAmount,
        6,
      );
      expect(
        (await AppDatabase.instance.db.query('orders')).single['archive_id'],
        isNull,
      );
    },
  );

  test(
    'existing version 23 databases receive the financial-change safeguard',
    () async {
      await AppDatabase.instance.db.execute(
        'DROP TRIGGER orders_archive_financial_change',
      );
      await AppDatabase.instance.db.execute('PRAGMA user_version = 23');
      await AppDatabase.instance.close();
      await AppDatabase.instance.init();
      final triggers = await AppDatabase.instance.db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'trigger' AND name = 'orders_archive_financial_change'",
      );
      expect(triggers, hasLength(1));
      expect(
        (await AppDatabase.instance.db.rawQuery(
          'PRAGMA user_version',
        )).first.values.first,
        AppDatabase.schemaVersion,
      );
    },
  );
}
