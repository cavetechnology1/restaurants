// Restaurants on this computer, against a real temp database: notes on a
// bill's lines (kept, on kitchen lines and on the sale), the service
// charge in a table sale's total, split bill by items (the rest stays on
// the table with what went to the kitchen), equal shares, the settings
// pulled from the cloud, and the v20 upgrade.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/order_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/table_tab_service.dart';
import 'package:cave_restaurants/core/utils/restaurant.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.basePath);
  final String basePath;
  @override
  Future<String?> getApplicationSupportPath() async => basePath;
}

void main() {
  test('equal shares add up, to the cent', () {
    expect(splitEqually(10, 3), [3.33, 3.33, 3.34]);
    expect(splitEqually(9, 2), [4.5, 4.5]);
    expect(splitEqually(5, 0), isEmpty);
  });

  late Directory temp;
  late ProductEntity tea;
  late ProductEntity cake;
  final tabs = TableTabService();

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('cave_restaurant_');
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
    cake = await add('Cake', 5);
  });

  tearDown(() async {
    await AppDatabase.instance.close();
    await temp.delete(recursive: true);
  });

  test('notes stay on the bill and go to the kitchen', () async {
    await tabs.save('4', [
      CartItem(product: tea, qty: 2, unitPrice: 2, note: 'No sugar'),
      CartItem(product: cake, qty: 1, unitPrice: 5),
    ]);
    final bill = await tabs.load('4');
    expect(bill.first.note, 'No sugar');
    final lines = await tabs.unsent('4', bill);
    expect(lines.first.note, 'No sugar');
    expect(lines.first.productId, tea.id);
    expect(lines.last.note, isNull);
  });

  test(
    'a table sale: service charge in the total, notes on the lines',
    () async {
      final userId =
          (await AppDatabase.instance.db.query('users', limit: 1)).first['id']
              as int;
      final sale = await OrderService().createOrder(
        items: [CartItem(product: tea, qty: 2, unitPrice: 2, note: 'Hot')],
        userId: userId,
        discountAmount: 0,
        taxAmount: 0,
        paidAmount: 4.4,
        paymentMethod: 'cash',
        currencyCode: 'USD',
        exchangeRate: 1,
        tableNumber: '4',
        serviceCharge: serviceChargeFor(4, 10),
        serviceChargePercent: 10,
      );
      expect(
        [sale.totalAmount, sale.serviceCharge, sale.serviceChargePercent],
        [4.4, 0.4, 10],
      );
      expect(sale.dueAmount, closeTo(0, 1e-9));
      final item =
          (await AppDatabase.instance.db.query(
            'order_items',
            where: 'order_id = ?',
            whereArgs: [sale.id],
          )).single;
      expect(OrderItemEntity.fromMap(item).note, 'Hot');
    },
  );

  test('split by items: pay some now, the rest stays on the table', () async {
    final items = [
      CartItem(product: tea, qty: 3, unitPrice: 2, discount: 0.6),
      CartItem(product: cake, qty: 1, unitPrice: 5),
    ];
    final split = TableTabService.splitByItems(items, {tea.id: 1});
    expect(split.now.single.qty, 1);
    expect(split.now.single.discount, closeTo(0.2, 1e-9));
    expect(split.rest.map((i) => i.qty), [2, 1]);
    expect(split.rest.first.discount, closeTo(0.4, 1e-9));

    // 3 teas went to the kitchen; 1 is paid: 2 still count as sent.
    await tabs.markSent('4', items);
    await tabs.keepRest('4', split.rest);
    expect(await tabs.unsent('4', split.rest), isEmpty);
    expect((await tabs.load('4')).map((i) => i.qty), [2, 1]);
    expect(TableTabService.restSent({'${tea.id}': 3}, [split.rest.first]), {
      '${tea.id}': 2,
    });
  });

  test('restaurant settings from the cloud', () async {
    await RestaurantSettings.saveCloud(
      enabled: true,
      tables: ['1'],
      serviceChargePercent: 12.5,
      quickNotes: ['No onions'],
      stations: [
        {
          'id': 'grill',
          'name': 'Grill',
          'categoryIds': ['c1'],
        },
      ],
      autoPrint: true,
    );
    expect(await RestaurantSettings.serviceChargePercent(), 12.5);
    expect(await RestaurantSettings.quickNotes(), ['No onions']);
    expect((await RestaurantSettings.stations()).single.categoryIds, ['c1']);
    expect(await RestaurantSettings.autoPrint(), isTrue);
  });

  test('v20 adds notes and the service charge to an older database', () async {
    final db = AppDatabase.instance.db;
    // A genuine v19 database has neither this newer reporting projection nor
    // its return-protection trigger. Remove them before recreating that schema.
    await db.execute('DROP VIEW IF EXISTS pos_financial_entries');
    await db.execute('DROP TRIGGER IF EXISTS returned_sale_immutable');
    await db.execute('ALTER TABLE order_items DROP COLUMN note');
    await db.execute('ALTER TABLE orders DROP COLUMN service_charge');
    await db.execute('ALTER TABLE orders DROP COLUMN service_charge_percent');
    await db.execute('PRAGMA user_version = 19');
    await AppDatabase.instance.close();
    await AppDatabase.instance.init();
    final cols = [
      for (final c in await AppDatabase.instance.db.rawQuery(
        'PRAGMA table_info(orders)',
      ))
        c['name'],
    ];
    expect(cols, containsAll(['service_charge', 'service_charge_percent']));
  });
}
