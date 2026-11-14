import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/order_service.dart';
import 'package:cave_restaurants/core/services/order_stock_provenance.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';

class Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  late Directory dir;
  late PathProviderPlatform paths;
  late int actor, customer;
  late ProductEntity finished, untracked;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('stock_sources_fake_');
    paths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = Paths(dir.path);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
    final db = AppDatabase.instance.db;
    actor = (await db.query('users', limit: 1)).single['id'] as int;
    customer = await db.insert('customers', {'name': 'Fake due'});
    Future<ProductEntity> product(String name) async {
      final id = await db.insert('products', {
        'name': name,
        'sku': name,
        'barcode': name,
        'sell_price': 1,
        'stock_qty': 10,
      });
      return ProductEntity.fromMap(
        (await db.query('products', where: 'id=?', whereArgs: [id])).single,
      );
    }

    finished = await product('finished');
    untracked = await product('untracked');
  });
  tearDown(() async {
    await AppDatabase.instance.close();
    PathProviderPlatform.instance = paths;
    await dir.delete(recursive: true);
  });
  final service = OrderService.forIngredientQualification();
  Future<OrderEntity> sell(
    String method, {
    Map<int, OrderStockSelection>? sources,
    bool ordinary = false,
  }) => (ordinary ? OrderService() : service).createOrder(
    items: [
      CartItem(product: finished, qty: 2, unitPrice: 1),
      CartItem(product: untracked, qty: 2, unitPrice: 1),
    ],
    userId: actor,
    customerId: customer,
    discountAmount: 0,
    taxAmount: 0,
    paidAmount: method == 'due' ? 0 : 4,
    paymentMethod: method,
    currencyCode: 'USD',
    exchangeRate: 1,
    stockSources:
        sources ??
        {
          finished.id: const OrderStockSelection(OrderStockSource.finished),
          untracked.id: const OrderStockSelection(OrderStockSource.untracked),
        },
    ingredientSaleRequestKey: 'mixed-$method',
  );
  for (final method in ['cash', 'card', 'due']) {
    test(
      'explicit finished/untracked $method sale replay and payment preserve one deduction',
      () async {
        final sale = await sell(method);
        final replay = await sell(method);
        expect(replay.id, sale.id);
        final db = AppDatabase.instance.db;
        expect(
          (await db.query(
            'products',
            where: 'id=?',
            whereArgs: [finished.id],
          )).single['stock_qty'],
          8,
        );
        expect(
          (await db.query(
            'products',
            where: 'id=?',
            whereArgs: [untracked.id],
          )).single['stock_qty'],
          10,
        );
        expect(sale.stockApplied, false);
        expect((await db.query('order_stock_lines_v1')).length, 2);
        if (method == 'due') {
          expect(sale.status, 'due');
          await service.recordDuePayment(
            orderId: sale.id,
            amount: 4,
            method: 'cash',
            userId: actor,
          );
          expect(
            (await db.query(
              'products',
              where: 'id=?',
              whereArgs: [finished.id],
            )).single['stock_qty'],
            8,
          );
        }
        expect((await db.query('orders')).length, 1);
        final before = await db.query('order_stock_lines_v1');
        await AppDatabase.instance.close();
        await AppDatabase.instance.init();
        expect((await sell(method)).id, sale.id);
        expect(
          await AppDatabase.instance.db.query('order_stock_lines_v1'),
          before,
        );
      },
    );
  }
  test(
    'default disabled and incomplete or invalid sources reject before sale',
    () async {
      await expectLater(sell('cash', ordinary: true), throwsStateError);
      await expectLater(
        sell(
          'cash',
          sources: {
            finished.id: const OrderStockSelection(OrderStockSource.finished),
          },
        ),
        throwsArgumentError,
      );
      await expectLater(
        sell(
          'cash',
          sources: {
            finished.id: const OrderStockSelection(OrderStockSource.recipe),
            untracked.id: const OrderStockSelection(OrderStockSource.untracked),
          },
        ),
        throwsArgumentError,
      );
      expect(await AppDatabase.instance.db.query('orders'), isEmpty);
    },
  );
}
