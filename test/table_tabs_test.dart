// Restaurants: a table's bill is kept on this computer, kitchen tickets
// only carry what's new, QR orders added to a bill count as sent, and
// paying closes the bill. Real database (same setup as the migration tests).
import 'dart:io';
import 'package:cave_restaurants/core/services/restaurant_floor_plan.dart';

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
  late ProductEntity cake;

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
    cake = await add('Cake', 5);
  });

  tearDown(() async {
    await AppDatabase.instance.close();
    await temp.delete(recursive: true);
  });

  test(
    'floor-plan persistence never changes bills, sales or product stock',
    () async {
      final svc = TableTabService();
      await svc.save('Old open table', [
        CartItem(product: tea, qty: 2, unitPrice: 2),
      ]);
      final db = AppDatabase.instance.db;
      final tabsBefore = await db.query('table_tabs');
      final ordersBefore = await db.query('orders');
      final productsBefore = await db.query('products');
      await RestaurantFloorPlan.save({
        'Old open table': const TablePosition(.2, .7),
        'Unlisted table': const TablePosition(.4, .3),
      });
      final reloaded = await RestaurantFloorPlan.load();
      expect(reloaded['Old open table']!.x, .2);
      expect(reloaded['Old open table']!.y, .7);
      expect(reloaded.containsKey('Unlisted table'), isTrue);
      expect(await db.query('table_tabs'), tabsBefore);
      expect(await db.query('orders'), ordersBefore);
      expect(await db.query('products'), productsBefore);
      expect((await svc.openTabs())['Old open table']!.total, 4);
    },
  );

  test(
    'rapid autosaves followed by close cannot resurrect a paid table',
    () async {
      final svc = TableTabService();
      final first = svc.save('Race', [
        CartItem(product: tea, qty: 1, unitPrice: 2),
      ]);
      final second = svc.save('Race', [
        CartItem(product: tea, qty: 2, unitPrice: 2),
      ]);
      final closed = svc.close('Race');
      final late = svc.save('Race', [
        CartItem(product: tea, qty: 3, unitPrice: 2),
      ]);
      await Future.wait([first, second, closed, late]);
      expect(await svc.load('Race'), isEmpty);
      await svc.save('Race', [CartItem(product: tea, qty: 4, unitPrice: 2)]);
      expect((await svc.load('Race')).single.qty, 4);
    },
  );

  test('mark sent preserves edits made after the printed snapshot', () async {
    final svc = TableTabService();
    final printed = [CartItem(product: tea, qty: 1, unitPrice: 2)];
    await svc.save('Kitchen', printed);
    final generation = svc.generation('Kitchen');
    final edited = [CartItem(product: tea, qty: 3, unitPrice: 2)];
    await svc.save('Kitchen', edited);
    await svc.markSent('Kitchen', printed, expectedGeneration: generation);
    expect((await svc.load('Kitchen')).single.qty, 3);
    expect((await svc.unsent('Kitchen', edited)).single.qty, 2);
    await svc.close('Kitchen');
    await svc.markSent('Kitchen', printed, expectedGeneration: generation);
    expect(await svc.load('Kitchen'), isEmpty);
  });

  test(
    'unavailable product fails load without silently truncating bill',
    () async {
      final svc = TableTabService();
      await svc.save('Missing', [CartItem(product: tea, qty: 1, unitPrice: 2)]);
      final before = await AppDatabase.instance.db.query('table_tabs');
      await AppDatabase.instance.db.delete(
        'products',
        where: 'id = ?',
        whereArgs: [tea.id],
      );
      await expectLater(svc.load('Missing'), throwsStateError);
      expect(await AppDatabase.instance.db.query('table_tabs'), before);
    },
  );

  test('a bill is kept, and kitchen tickets only carry what is new', () async {
    final svc = TableTabService();
    await svc.save('5', [
      CartItem(product: tea, qty: 2, unitPrice: 2),
      CartItem(product: cake, qty: 1, unitPrice: 5),
    ]);
    final loaded = await svc.load('5');
    expect(loaded.map((i) => '${i.product.name}x${i.qty}'), [
      'Teax2.0',
      'Cakex1.0',
    ]);
    expect((await svc.openTabs())['5']!.total, 9);

    expect((await svc.unsent('5', loaded)).length, 2);
    await svc.markSent('5', loaded);
    expect(await svc.unsent('5', loaded), isEmpty);

    final more = [loaded[0].copyWith(qty: 3), loaded[1]];
    final fresh = await svc.unsent('5', more);
    expect(fresh.single.name, 'Tea');
    expect(fresh.single.qty, 1);
  });

  test('QR order lines join the bill as already sent', () async {
    final svc = TableTabService();
    await svc.save('2', [CartItem(product: tea, qty: 1, unitPrice: 2)]);
    await svc.addSentLines('2', [
      CartItem(product: cake, qty: 2, unitPrice: 5),
    ]);
    final bill = await svc.load('2');
    expect(bill.length, 2);
    final unsent = await svc.unsent('2', bill);
    expect(unsent.single.name, 'Tea');
  });

  test('paying closes the bill; empty bills are not listed', () async {
    final svc = TableTabService();
    await svc.save('1', [CartItem(product: tea, qty: 1, unitPrice: 2)]);
    await svc.close('1');
    expect(await svc.load('1'), isEmpty);
    await svc.save('3', const []);
    expect(await svc.openTabs(), isEmpty);
  });

  test('table settings: ranges and the local list', () async {
    expect(expandTableRange('1-3'), ['1', '2', '3']);
    expect(expandTableRange(' Bar '), ['Bar']);
    expect(expandTableRange('5-1'), isEmpty);
    await RestaurantSettings.saveLocal(['1', '2']);
    expect(await RestaurantSettings.tables(), ['1', '2']);
    await RestaurantSettings.saveCloud(enabled: true, tables: ['A', 'B']);
    expect(await RestaurantSettings.tables(), ['A', 'B']);
  });

  test('sales keep their table', () async {
    final db = AppDatabase.instance.db;
    final id = await db.insert('orders', {
      'receipt_number': 'R1',
      'user_id': 1,
      'subtotal': 2,
      'discount_amount': 0,
      'tax_amount': 0,
      'total_amount': 2,
      'paid_amount': 2,
      'due_amount': 0,
      'currency_code': 'USD',
      'exchange_rate': 1,
      'payment_method': 'cash',
      'status': 'completed',
      'table_number': '5',
    });
    final o = OrderEntity.fromMap(
      (await db.query('orders', where: 'id = ?', whereArgs: [id])).single,
    );
    expect(o.tableNumber, '5');
  });
}
