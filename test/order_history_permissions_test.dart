// listOrders(userId:) and orderListProvider against a real temp database:
// a cashier only ever sees the orders they themselves rang up.
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/order_history_service.dart';
import 'package:cave_restaurants/core/services/order_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.basePath);
  final String basePath;

  @override
  Future<String?> getApplicationSupportPath() async => basePath;
}

Future<int> _createUser(String username, String role) => AppDatabase.instance.db.insert(
  'users',
  {
    'username': username,
    'display_name': username,
    'role': role,
    'password_hash': 'x',
    'is_active': 1,
  },
);

int _receiptCounter = 0;

Future<void> _createOrder(int userId) => AppDatabase.instance.db.insert('orders', {
  'receipt_number': 'R-${_receiptCounter++}',
  'user_id': userId,
  'subtotal': 10,
  'discount_amount': 0,
  'tax_amount': 0,
  'total_amount': 10,
  'paid_amount': 10,
  'status': 'completed',
  'payment_method': 'cash',
  'currency_code': 'USD',
});

void main() {
  late Directory tempDir;
  late int ownerId, cashierAId, cashierBId;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('cave_restaurants_orders_perms_');
    PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();

    ownerId = await _createUser('owner2', 'owner');
    cashierAId = await _createUser('cashierA', 'cashier');
    cashierBId = await _createUser('cashierB', 'cashier');
    await _createOrder(ownerId);
    await _createOrder(cashierAId);
    await _createOrder(cashierAId);
    await _createOrder(cashierBId);
  });

  tearDown(() async {
    await AppDatabase.instance.close();
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  test('listOrders(userId:) filters to just that user\'s orders', () async {
    final service = OrderService();
    expect(await service.listOrders(), hasLength(4));
    expect(await service.listOrders(userId: cashierAId), hasLength(2));
    expect(await service.listOrders(userId: cashierBId), hasLength(1));
    expect(
      (await service.listOrders(userId: cashierAId)).every((o) => o.userId == cashierAId),
      isTrue,
    );
  });

  test('orderListProvider shows everything to an owner, only own orders to a cashier', () async {
    final ownerContainer = ProviderContainer(
      overrides: [
        currentUserProvider.overrideWith(
          (ref) => UserSession(id: ownerId, username: 'o', displayName: 'o', role: 'owner'),
        ),
      ],
    );
    addTearDown(ownerContainer.dispose);

    final cashierContainer = ProviderContainer(
      overrides: [
        currentUserProvider.overrideWith(
          (ref) => UserSession(id: cashierAId, username: 'a', displayName: 'a', role: 'cashier'),
        ),
      ],
    );
    addTearDown(cashierContainer.dispose);

    final ownerOrders = await ownerContainer.read(orderListProvider.future);
    final cashierOrders = await cashierContainer.read(orderListProvider.future);

    expect(ownerOrders, hasLength(4));
    expect(cashierOrders, hasLength(2));
    expect(cashierOrders.every((o) => o.userId == cashierAId), isTrue);
  });

  test(
    'receipt pages scope records, search and totals before paging',
    () async {
      final db = AppDatabase.instance.db;
      final customer = await db.insert('customers', {
        'name': '  فاتورة تجربة  ',
      });
      const recorded = '2026-11-19 20:00:00';
      final batch = db.batch();
      final receipts = <String>[];
      for (var i = 0; i < 515; i++) {
        final receipt = 'HISTORY-$i';
        receipts.add(receipt);
        batch.insert('orders', {
          'receipt_number': receipt,
          'remote_receipt_number': i == 514 ? 'Saved-counter-receipt' : null,
          'customer_id': customer,
          'customer_name': i < 514 ? 'Snapshot diner' : null,
          'user_id': cashierAId,
          'subtotal': 1.001,
          'total_amount': 1.001,
          'paid_amount': 1,
          'due_amount': .001,
          'currency_code': 'JOD',
          'currency_decimal_places': 3,
          'payment_method': i == 513 ? 'card' : 'cash',
          'created_at': recorded,
          'is_archived': i == 512 ? 1 : 0,
        });
      }
      batch.insert('orders', {
        'receipt_number': 'Other cashier secret',
        'customer_id': customer,
        'user_id': cashierBId,
        'subtotal': 3000,
        'total_amount': 3000,
        'currency_code': 'LBP',
        'currency_decimal_places': 0,
        'payment_method': 'split',
        'created_at': recorded,
      });
      await batch.commit(noResult: true);
      final container = ProviderContainer(
        overrides: [
          currentUserProvider.overrideWith(
            (_) => UserSession(
              id: cashierAId,
              username: 'a',
              displayName: 'a',
              role: 'cashier',
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      const filter = (
        from: null as DateTime?,
        search: 'history-',
        method: 'all',
        customerReference: 'Customer #{id}',
      );
      Future<OrderHistoryPage> read(OrderHistoryFilter filter, int page) {
        final provider = orderHistoryProvider((
          filter: filter,
          page: page,
          size: 25,
        ));
        final subscription = container.listen(provider, (_, _) {});
        addTearDown(subscription.close);
        return container.read(provider.future);
      }

      final expected =
          receipts.reversed
              .where(
                (receipt) => !{'HISTORY-514', 'HISTORY-512'}.contains(receipt),
              )
              .toList();
      final middle = await read(filter, 10);
      expect(
        middle.rows.map((row) => row.order.receiptNumber),
        expected.sublist(250, 275),
      );
      expect(middle.overview.methods, ['card', 'cash']);
      expect(middle.overview.count, 513);
      expect(middle.overview.currencies, [
        (code: 'JOD', count: 513, total: '513.513', due: '0.513'),
      ]);
      final last = await read(filter, 500);
      expect(last.page, 20);
      expect(
        last.rows.map((row) => row.order.receiptNumber),
        expected.sublist(500),
      );
      expect(last.overview, same(middle.overview));

      final fallback = await read((
        from: null,
        search: 'فاتوره تجربه',
        method: 'cash',
        customerReference: filter.customerReference,
      ), 0);
      expect(fallback.rows.single.order.receiptNumber, 'Saved-counter-receipt');
      expect(fallback.rows.single.customerLabel, 'فاتورة تجربة');

      container.read(includeArchivedOrdersProvider.notifier).state = true;
      final archived = await read(filter, 0);
      expect(archived.overview.count, 514);
      expect(
        archived.rows.map((row) => row.order.receiptNumber),
        contains('HISTORY-512'),
      );

      // A database write can land before the widget refreshes its provider.
      // Reusing the prior overview must still produce one coherent page.
      final service = OrderHistoryService();
      final query = (filter: filter, page: 0, size: 25);
      Future<OrderHistoryPage> readFromCache(OrderHistoryOverview cached) =>
          service.page(
            query,
            includeArchived: true,
            userId: cashierAId,
            cached: cached,
          );
      Future<int> writeReceipt(Database connection, String suffix) =>
          connection.insert('orders', {
            'receipt_number': 'HISTORY-$suffix',
            'user_id': cashierAId,
            'subtotal': 1.001,
            'total_amount': 1.001,
            'paid_amount': 1,
            'due_amount': .001,
            'currency_code': 'JOD',
            'currency_decimal_places': 3,
            'created_at': recorded,
          });

      await writeReceipt(db, 'same-connection');
      final updated = await readFromCache(archived.overview);
      expect(updated.overview.count, 515);
      expect(updated.overview.currencies.single.total, '515.515');
      expect(updated.rows.first.order.receiptNumber, 'HISTORY-same-connection');

      final external = await databaseFactoryFfi.openDatabase(
        db.path,
        options: OpenDatabaseOptions(singleInstance: false),
      );
      try {
        await writeReceipt(external, 'second-connection');
        final refreshed = await readFromCache(updated.overview);
        expect(refreshed.overview.count, 516);
        expect(refreshed.overview.currencies.single.total, '516.516');
        expect(
          refreshed.rows.first.order.receiptNumber,
          'HISTORY-second-connection',
        );
      } finally {
        await external.close();
      }
    },
  );
}
