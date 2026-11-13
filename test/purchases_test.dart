// Purchases on this computer, against a real temp database: an order is
// saved and changes nothing; receiving adds each line to the stock here
// and makes its cost the product's cost (works offline), only once; an
// order made online is received by its products' cloud ids; and the v19
// upgrade.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/purchase_service.dart';
import 'package:cave_restaurants/core/utils/purchases.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.basePath);
  final String basePath;
  @override
  Future<String?> getApplicationSupportPath() async => basePath;
}

void main() {
  late Directory temp;
  final service = PurchaseService();
  late int flour;
  late int sugar;

  Future<Map<String, Object?>> product(int id) async =>
      (await AppDatabase.instance.db.query(
        'products',
        where: 'id = ?',
        whereArgs: [id],
      )).single;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('cave_purchases_');
    PathProviderPlatform.instance = _FakePathProvider(temp.path);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await AppDatabase.instance.init();
    final db = AppDatabase.instance.db;
    flour = await db.insert('products', {
      'name': 'Flour',
      'sku': 'f1',
      'barcode': '',
      'cost_price': 1,
      'sell_price': 2,
      'stock_qty': 3,
      'cloud_id': 'cloudFlour',
    });
    sugar = await db.insert('products', {
      'name': 'Sugar',
      'sku': 's1',
      'barcode': '',
      'cost_price': 0.5,
      'sell_price': 1,
      'stock_qty': 0,
    });
  });

  tearDown(() async {
    await AppDatabase.instance.close();
    await temp.delete(recursive: true);
  });

  test(
    'an order changes nothing; receiving adds stock and cost once',
    () async {
      final id = await service.saveOrder(
        supplierName: ' Abu Ali ',
        supplierPhone: '03 123 456',
        items: [
          PurchaseItem(
            productId: '',
            localId: flour,
            name: 'Flour',
            qty: 10,
            unitCost: 1.2,
          ),
          PurchaseItem(productId: '', localId: sugar, name: 'Sugar', qty: 0),
        ],
        note: 'Friday',
      );
      final order = (await service.byId(id))!;
      expect(
        [order.status, order.supplierName, order.items.length, order.total],
        ['ordered', 'Abu Ali', 1, 12],
      );
      expect((await product(flour))['stock_qty'], 3);
      expect((await service.suppliers()).single.phone, '03 123 456');

      // 12 arrived instead of 10.
      expect(
        await service.receive(
          id: id,
          items: [
            PurchaseItem(
              productId: '',
              localId: flour,
              name: 'Flour',
              qty: 12,
              unitCost: 1.25,
            ),
          ],
        ),
        id,
      );
      final f = await product(flour);
      expect([f['stock_qty'], f['cost_price']], [15, 1.25]);
      final received = (await service.byId(id))!;
      expect(
        [received.status, received.syncStatus, received.total],
        ['received', 'pending', 15],
      );
      // The cloud id is filled in, so the sync can add it online.
      expect(received.items.single.productId, 'cloudFlour');

      // Never twice.
      expect(
        await service.receive(
          id: id,
          items: [
            PurchaseItem(productId: '', localId: flour, name: 'Flour', qty: 12),
          ],
        ),
        isNull,
      );
      expect((await product(flour))['stock_qty'], 15);
    },
  );

  test('stock without an order, and an order made online', () async {
    await service.receive(
      supplierName: 'Market',
      items: [
        PurchaseItem(productId: '', localId: sugar, name: 'Sugar', qty: 4),
      ],
    );
    final s = await product(sugar);
    // No cost given: the product keeps its cost.
    expect([s['stock_qty'], s['cost_price']], [4, 0.5]);

    // Pulled from the cloud: lines know only the cloud product id.
    await AppDatabase.instance.db.insert('purchases', {
      'cloud_id': 'webOrder1',
      'status': 'ordered',
      'items':
          '[{"productId":"cloudFlour","name":"Flour","qty":5,"unitCost":1}]',
      'created_at': DateTime.now().toIso8601String(),
      'sync_status': 'synced',
      'source': 'web',
      'currency_code': 'USD',
      'currency_decimal_places': 2,
      'inventory_mode': 'global',
    });
    final web = (await service.list()).firstWhere(
      (p) => p.cloudId == 'webOrder1',
    );
    await service.receive(id: web.id, items: web.items);
    expect((await product(flour))['stock_qty'], 8);
    expect((await service.byId(web.id))!.items.single.localId, flour);
  });

  test('cancel only an order still waiting', () async {
    final id = await service.saveOrder(
      supplierName: 'X',
      items: [
        PurchaseItem(productId: '', localId: flour, name: 'Flour', qty: 1),
      ],
    );
    await service.cancel(id);
    expect((await service.byId(id))!.status, 'cancelled');
    expect(
      await service.receive(
        id: id,
        items: [
          PurchaseItem(productId: '', localId: flour, name: 'Flour', qty: 1),
        ],
      ),
      isNull,
    );
  });

  test('v19 adds the purchases table to an older database', () async {
    final db = AppDatabase.instance.db;
    await db.execute('DROP TABLE purchases');
    await db.execute('PRAGMA user_version = 18');
    await AppDatabase.instance.close();
    await AppDatabase.instance.init();
    expect(await service.list(), isEmpty);
  });
}
