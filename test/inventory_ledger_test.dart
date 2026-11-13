import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/database/inventory_schema.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/inventory_service.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/order_service.dart';
import 'package:cave_restaurants/core/services/purchase_service.dart';
import 'package:cave_restaurants/core/services/product_service.dart';
import 'package:cave_restaurants/core/utils/purchases.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform previous;
  late int id;
  final inventory = InventoryService(CloudSyncService());
  setUp(() async {
    previous = PathProviderPlatform.instance;
    root = await Directory.systemTemp.createTemp('inventory_ledger_');
    PathProviderPlatform.instance = _Paths(root.path);
    await AppDatabase.instance.init();
    id = await AppDatabase.instance.db.insert('products', {
      'name': 'Part',
      'sku': 'part-1',
      'barcode': '123',
      'stock_qty': 10,
      'sell_price': 5,
      'cost_price': 2,
    });
  });
  tearDown(() async {
    await AppDatabase.instance.close();
    PathProviderPlatform.instance = previous;
    await root.delete(recursive: true);
  });
  test(
    'tracking requires explicit review and linked authority stays authoritative',
    () async {
      await expectLater(
        inventory.configureLocalTracking(
          actorId: 1,
          enabled: true,
          reviewed: false,
        ),
        throwsStateError,
      );
      await inventory.configureLocalTracking(
        actorId: 1,
        enabled: true,
        reviewed: true,
      );
      expect(
        (await AppDatabase.instance.db.query(
          'shop_profile',
        )).single['track_stock'],
        1,
      );
      await AppDatabase.instance.db.insert('app_settings', {
        'key': 'cloud_sync_shop_id',
        'value': 'linked',
      });
      await expectLater(
        inventory.configureLocalTracking(
          actorId: 1,
          enabled: false,
          reviewed: true,
        ),
        throwsStateError,
      );
      expect(
        (await AppDatabase.instance.db.query(
          'shop_profile',
        )).single['track_stock'],
        1,
      );
    },
  );
  test(
    'sale and receipt are atomic named movements; repeat receipt adds nothing',
    () async {
      final db = AppDatabase.instance.db;
      await inventory.configureLocalTracking(
        actorId: 1,
        enabled: true,
        reviewed: true,
      );
      final p = ProductEntity.fromMap((await db.query('products')).single);
      await OrderService().createOrder(
        userId: 1,
        items: [CartItem(product: p, qty: 2, unitPrice: 5)],
        paidAmount: 10,
        discountAmount: 0,
        taxAmount: 0,
        paymentMethod: 'cash',
        currencyCode: 'USD',
        exchangeRate: 1,
      );
      final purchase = await PurchaseService().saveOrder(
        supplierName: 'Supplier',
        items: [
          PurchaseItem(
            productId: '',
            localId: id,
            name: 'Part',
            qty: 3,
            unitCost: 2,
          ),
        ],
      );
      await ProductService(CloudSyncService()).listProducts();
      await PurchaseService().receive(
        id: purchase,
        actorId: 1,
        items: [
          PurchaseItem(
            productId: '',
            localId: id,
            name: 'Part',
            qty: 3,
            unitCost: 2,
          ),
        ],
      );
      await PurchaseService().receive(
        id: purchase,
        actorId: 1,
        items: [
          PurchaseItem(
            productId: '',
            localId: id,
            name: 'Part',
            qty: 3,
            unitCost: 2,
          ),
        ],
      );
      final movements = await inventory.movements(actorId: 1);
      expect(
        (await ProductService(CloudSyncService()).listProducts())
            .single
            .stockQty,
        11,
      );
      expect(movements.map((m) => m['kind']), ['receipt', 'sale', 'opening']);
      expect(movements.map((m) => m['delta']), [3.0, -2.0, 10.0]);
      expect(movements.first['actor_id'], 1);
      expect(movements.first['reference'], isNotNull);
      await expectLater(
        db.update('stock_movements', {'reason': 'rewrite'}),
        throwsA(anything),
      );
      await expectLater(db.delete('stock_movements'), throwsA(anything));
      expect(await db.query('inventory_context'), isEmpty);
    },
  );
  test('migration baseline is idempotent and does not alter stock', () async {
    final db = AppDatabase.instance.db;
    final count = (await db.query('stock_movements')).length;
    await installInventorySchema(db, baseline: true);
    expect((await db.query('stock_movements')).length, count);
    expect((await db.query('products')).single['stock_qty'], 10);
  });
  test(
    'guided count records actor and reason; unauthorized count is rejected',
    () async {
      await inventory.count(
        actorId: 1,
        productId: id,
        quantity: 7,
        reason: 'Shelf count',
      );
      final movement = (await inventory.movements(actorId: 1)).first;
      expect(movement['delta'], -3);
      expect(movement['reason'], 'Shelf count');
      expect(movement['actor_id'], 1);
      await expectLater(
        inventory.count(
          actorId: 999,
          productId: id,
          quantity: 2,
          reason: 'No access',
        ),
        throwsStateError,
      );
      expect(
        (await AppDatabase.instance.db.query('products')).single['stock_qty'],
        7,
      );
    },
  );
  test(
    'v26 upgrade records current stock as a baseline without inventing old events',
    () async {
      await AppDatabase.instance.close();
      final old = await databaseFactoryFfi.openDatabase(
        '${root.path}/cave_restaurants.db',
      );
      await old.execute('DROP TABLE stock_movements');
      await old.setVersion(26);
      await old.close();
      await AppDatabase.instance.init();
      final movement = (await inventory.movements(actorId: 1)).single;
      expect(movement['kind'], 'baseline');
      expect(movement['delta'], 0);
      expect(movement['before_qty'], isNull);
      expect(movement['after_qty'], 10);
    },
  );
}
