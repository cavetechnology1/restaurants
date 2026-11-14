import 'package:cave_restaurants/core/utils/money.dart';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/local_kitchen_cashier.dart';
import 'package:cave_restaurants/core/services/local_kitchen_fulfillment.dart';
import 'package:cave_restaurants/core/services/order_service.dart';
import 'package:cave_restaurants/core/services/table_tab_service.dart';
import 'package:cave_restaurants/features/restaurant/table_session.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  late Directory dir;
  late PathProviderPlatform previous;
  late ProductEntity product;
  late int actor;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('kitchen-real-schema-');
    previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(dir.path);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await AppDatabase.instance.init();
    final db = AppDatabase.instance.db;
    actor = await db.insert('users', {
      'username': 'fake',
      'display_name': 'Fake owner',
      'role': 'owner',
      'password_hash': 'not-a-password',
    });
    final id = await db.insert('products', {
      'name': 'Soup',
      'sku': 'fake-soup',
      'barcode': '',
      'sell_price': 2,
      'stock_qty': 10,
    });
    product = ProductEntity.fromMap(
      (await db.query('products', where: 'id=?', whereArgs: [id])).single,
    );
  });
  tearDown(() async {
    await AppDatabase.instance.close();
    PathProviderPlatform.instance = previous;
    await dir.delete(recursive: true);
  });
  test('exact quantity parser rejects excess precision and unsafe range', () {
    expect(LocalKitchenCashier.micros(1.000001), 1000001);
    for (final q in [
      1.00000000001,
      0.0000001,
      double.nan,
      double.infinity,
      0.0,
      -1.0,
      1e100,
    ]) {
      expect(() => LocalKitchenCashier.micros(q), throwsA(anything));
    }
  });
  test(
    'legacy reads preserve snapshots; explicit adoption persists distinct IDs',
    () async {
      final tabs = TableTabService();
      await tabs.save('A', [CartItem(product: product, qty: 2, unitPrice: 2)]);
      final before = await AppDatabase.instance.db.query('table_tabs');
      final legacy = await tabs.load('A');
      expect(legacy.single.kitchenLineId, isNull);
      expect(await AppDatabase.instance.db.query('table_tabs'), before);
      await tabs.markSent('A', legacy);
      expect((await tabs.load('A')).single.kitchenLineId, isNull);
      // Explicit new-checkout adoption, never an incidental read/recovery.
      await tabs.save('A', [legacy.single.copyWith(kitchenLineId: 'adopted')]);
      final a = await tabs.load('A'), b = await tabs.load('A');
      expect(a.single.kitchenLineId, 'adopted');
      expect(b.single.kitchenLineId, a.single.kitchenLineId);
      final second = a.single.copyWith(kitchenLineId: 'different-uuid', qty: 1);
      expect(wholeTableBill([second], a), hasLength(2));
      final split = TableTabService.splitByLineIds(
        [a.single, second],
        {second.kitchenLineId!: 1},
      );
      expect(split.now.single.kitchenLineId, second.kitchenLineId);
      expect(split.rest.single.kitchenLineId, a.single.kitchenLineId);
    },
  );
  test(
    'actual order partial/full settlement preserves fulfillment and paid-before-Send',
    () async {
      final db = AppDatabase.instance.db;
      final tabs = TableTabService();
      final store = LocalKitchenFulfillmentStore(db);
      final bridge = LocalKitchenCashier(store);
      final full = [
        CartItem(
          product: product,
          qty: 2,
          unitPrice: 2,
          kitchenLineId: 'stable-line',
        ),
      ];
      await tabs.save('A', full);
      final state = await bridge.synchronize(
        table: 'A',
        actorId: actor,
        cart: full,
      );
      Future<void> pay(
        List<CartItem> expected,
        List<CartItem> remaining,
        List<CartItem> paid,
      ) => OrderService()
          .createOrder(
            items: paid,
            userId: actor,
            discountAmount: 0,
            taxAmount: 0,
            paidAmount: paid.fold(0, (v, i) => v + i.lineTotal),
            paymentMethod: 'cash',
            currencyCode: 'USD',
            exchangeRate: 1,
            tableNumber: 'A',
            expectedTableItems: expected,
            tableRemainingItems: remaining,
          )
          .then((_) {});
      final one = [full.single.copyWith(qty: 1)];
      await pay(full, one, one);
      var projection = await store.project(
        billId: state.billId,
        actorId: actor,
      );
      expect(projection.baseline, {'stable-line': 1000000});
      expect(projection.ordered['stable-line']!.quantityMicros, 2000000);
      await pay(one, [], one);
      projection = await store.project(billId: state.billId, actorId: actor);
      expect(projection.closed, true);
      final ticket = await bridge.send(state: projection, actorId: actor);
      expect(ticket!.lines.single.quantityMicros, 2000000);
      expect(await db.query('orders'), hasLength(2));
      expect(await db.query('table_tabs'), isEmpty);
    },
  );
  test(
    'sidecar settlement failure rolls back actual order/table writes atomically',
    () async {
      final db = AppDatabase.instance.db;
      final tabs = TableTabService();
      final store = LocalKitchenFulfillmentStore(db);
      final bridge = LocalKitchenCashier(store);
      final full = [
        CartItem(
          product: product,
          qty: 1,
          unitPrice: 2,
          kitchenLineId: 'stable-line',
        ),
      ];
      await tabs.save('A', full);
      await bridge.synchronize(table: 'A', actorId: actor, cart: full);
      await db.execute(
        "CREATE TRIGGER fake_sidecar_failure BEFORE INSERT ON ${LocalKitchenFulfillmentStore.table} WHEN NEW.kind='settle' BEGIN SELECT RAISE(ABORT,'fake write failure'); END",
      );
      await expectLater(
        OrderService().createOrder(
          items: full,
          userId: actor,
          discountAmount: 0,
          taxAmount: 0,
          paidAmount: 2,
          paymentMethod: 'cash',
          currencyCode: 'USD',
          exchangeRate: 1,
          tableNumber: 'A',
          expectedTableItems: full,
          tableRemainingItems: [],
        ),
        throwsA(isA<DatabaseException>()),
      );
      expect(await db.query('orders'), isEmpty);
      expect(await db.query('order_items'), isEmpty);
      expect((await tabs.load('A')).single.qty, 1);
    },
  );
  test(
    'explicit additional quantity refuses half-cent drift and preserves discount fractions',
    () {
      final halfCent = CartItem(
        product: product,
        qty: 2,
        unitPrice: 0.005,
        kitchenLineId: 'old',
      );
      expect(
        () => LocalKitchenCashier.splitAdditional(
          halfCent,
          1000000,
          MoneyPrecision(2),
        ),
        throwsStateError,
      );
      final discounted = CartItem(
        product: product,
        qty: 3,
        unitPrice: 0.02,
        discount: 0.01,
        kitchenLineId: 'old',
      );
      final split = LocalKitchenCashier.splitAdditional(
        discounted,
        1000000,
        MoneyPrecision(2),
      );
      expect(split.first.kitchenLineId, 'old');
      expect(split.last.kitchenLineId, isNot('old'));
      expect(split.map((i) => i.qty), [1, 2]);
      final precision = MoneyPrecision(2);
      expect(
        split.fold<int>(0, (v, i) => v + precision.units(i.lineTotal)),
        precision.units(discounted.lineTotal),
      );
      expect(
        precision.units(split.fold<double>(0, (v, i) => v + i.discount)),
        precision.units(discounted.discount),
      );
    },
  );
}
