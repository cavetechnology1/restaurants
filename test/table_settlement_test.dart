import 'dart:convert';
import 'package:cave_restaurants/core/services/order_service.dart';
import 'package:cave_restaurants/core/services/table_settlement.dart';
// Restaurants: a table's bill is kept on this computer, kitchen tickets
// only carry what's new, QR orders added to a bill count as sent, and
// paying closes the bill. Real database (same setup as the migration tests).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/table_tab_service.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.basePath);
  final String basePath;

  @override
  Future<String?> getApplicationSupportPath() async => basePath;
}

void main() {
  late Directory temp;
  late ProductEntity tea;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('cave_tabs_');
    PathProviderPlatform.instance = _FakePathProvider(temp.path);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
    final db = AppDatabase.instance.db;
    Future<ProductEntity> add(String name, double price) async {
      final id = await db.insert('products', {
        'name': name,
        'sku': name,
        'barcode': '',
        'sell_price': price,
      });
      return ProductEntity.fromMap(
        (await db.query('products', where: 'id = ?', whereArgs: [id])).single,
      );
    }

    tea = await add('Tea', 2);
  });

  tearDown(() async {
    await AppDatabase.instance.close();
    await temp.delete(recursive: true);
  });

  Future<OrderEntity> settle(
    List<CartItem> expected,
    List<CartItem> paid,
    List<CartItem> rest,
  ) async {
    final users = await AppDatabase.instance.db.query('users', limit: 1);
    return OrderService().createOrder(
      items: paid,
      userId: users.first['id'] as int,
      discountAmount: 0,
      taxAmount: 0,
      paidAmount: paid.fold(0.0, (sum, i) => sum + i.lineTotal),
      tenderRows: [
        OrderTenderEntity(
          id: 0,
          orderId: 0,
          kind: 'tender',
          currencyCode: 'USD',
          amount: paid.fold(0.0, (sum, i) => sum + i.lineTotal),
          amountInBase: paid.fold(0.0, (sum, i) => sum + i.lineTotal),
        ),
      ],
      paymentMethod: 'cash',
      currencyCode: 'USD',
      exchangeRate: 1,
      tableNumber: '1',
      expectedTableItems: expected,
      tableRemainingItems: rest,
    );
  }

  Future<double> stock() async =>
      ((await AppDatabase.instance.db.query(
                'products',
                where: 'id=?',
                whereArgs: [tea.id],
              )).single['stock_qty']
              as num)
          .toDouble();
  Future<void> tracked() async {
    await AppDatabase.instance.db.update('shop_profile', {
      'track_stock': 1,
    }, where: 'id=1');
    await AppDatabase.instance.db.update(
      'products',
      {'stock_qty': 20},
      where: 'id=?',
      whereArgs: [tea.id],
    );
  }

  List<CartItem> bill() => [
    CartItem(product: tea, qty: 4, unitPrice: 2, discount: 1, note: 'No sugar'),
  ];

  test(
    'full settlement atomically closes bill and charges stock once; retry rejects',
    () async {
      await tracked();
      final items = bill();
      await TableTabService().save('1', items);
      await settle(items, items, []);
      expect(await TableTabService().load('1'), isEmpty);
      expect(await stock(), 16);
      await expectLater(
        settle(items, items, []),
        throwsA(isA<TableSettlementConflict>()),
      );
      expect(await AppDatabase.instance.db.query('orders'), hasLength(1));
      expect(await stock(), 16);
    },
  );
  test(
    'partial settlement keeps remaining quantities discounts notes and sent counters',
    () async {
      await tracked();
      final items = bill();
      await TableTabService().save('1', items);
      await TableTabService().markSent('1', items);
      final paid = [items.single.copyWith(qty: 1, discount: .25)];
      final rest = [items.single.copyWith(qty: 3, discount: .75)];
      await settle(items, paid, rest);
      final loaded = await TableTabService().load('1');
      expect(loaded.single.qty, 3);
      expect(loaded.single.discount, .75);
      expect(loaded.single.note, 'No sugar');
      expect(await stock(), 19);
      expect(await TableTabService().unsent('1', loaded), isEmpty);
      await expectLater(
        settle(items, paid, rest),
        throwsA(isA<TableSettlementConflict>()),
      );
      expect(await AppDatabase.instance.db.query('orders'), hasLength(1));
    },
  );
  test(
    'changed price note or quantity rejects stale snapshot without sale or stock change',
    () async {
      await tracked();
      final items = bill();
      await TableTabService().save('1', [items.single.copyWith(qty: 5)]);
      await expectLater(
        settle(items, items, []),
        throwsA(isA<TableSettlementConflict>()),
      );
      expect(await AppDatabase.instance.db.query('orders'), isEmpty);
      expect(await stock(), 20);
    },
  );
  test('paid plus remaining must conserve persisted bill', () async {
    await tracked();
    final items = bill();
    await TableTabService().save('1', items);
    await expectLater(
      settle(items, [items.single.copyWith(qty: 1, discount: .25)], []),
      throwsA(isA<TableSettlementConflict>()),
    );
    expect(await AppDatabase.instance.db.query('orders'), isEmpty);
    expect(await stock(), 20);
  });
  test(
    'table cleanup failure rolls back order items tender and stock transaction',
    () async {
      await tracked();
      final items = bill();
      await TableTabService().save('1', items);
      await AppDatabase.instance.db.execute(
        "CREATE TRIGGER block_table_close BEFORE DELETE ON table_tabs BEGIN SELECT RAISE(ABORT, 'simulated disk failure'); END",
      );
      await expectLater(settle(items, items, []), throwsA(anything));
      expect(await AppDatabase.instance.db.query('orders'), isEmpty);
      expect(await AppDatabase.instance.db.query('order_items'), isEmpty);
      expect(await AppDatabase.instance.db.query('order_tenders'), isEmpty);
      expect(await TableTabService().load('1'), hasLength(1));
      expect(await stock(), 20);
    },
  );
  test('concurrent checkout snapshots settle one order only', () async {
    await tracked();
    final items = bill();
    await TableTabService().save('1', items);
    Future<bool> attempt() async {
      try {
        await settle(items, items, []);
        return true;
      } on TableSettlementConflict {
        return false;
      }
    }

    final results = await Future.wait([attempt(), attempt()]);
    expect(results.where((ok) => ok), hasLength(1));
    expect(await AppDatabase.instance.db.query('orders'), hasLength(1));
    expect(await stock(), 16);
  });
  test(
    'changed line price or note cannot be substituted during settlement',
    () async {
      await tracked();
      final items = bill();
      await TableTabService().save('1', items);
      await expectLater(
        settle(items, [items.single.copyWith(unitPrice: 3)], []),
        throwsA(isA<TableSettlementConflict>()),
      );
      await expectLater(
        settle(items, [items.single.copyWith(note: 'different')], []),
        throwsA(isA<TableSettlementConflict>()),
      );
      expect(await AppDatabase.instance.db.query('orders'), isEmpty);
      expect(await stock(), 20);
    },
  );
  test(
    'remaining duplicate product lines preserve aggregate kitchen count',
    () async {
      final full = [
        CartItem(product: tea, qty: 4, unitPrice: 2, note: 'No sugar'),
      ];
      await TableTabService().save('1', full);
      await TableTabService().markSent('1', full);
      final paid = [full.single.copyWith(qty: 1)];
      final rest = [full.single.copyWith(qty: 1), full.single.copyWith(qty: 2)];
      await settle(full, paid, rest);
      final rows = await AppDatabase.instance.db.query(
        'table_tabs',
        where: 'table_name=?',
        whereArgs: ['1'],
      );
      expect(jsonDecode(rows.single['sent'] as String)['${tea.id}'], 3.0);
      expect(
        (await TableTabService().load('1')).fold(0.0, (sum, i) => sum + i.qty),
        3,
      );
    },
  );
}
