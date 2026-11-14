import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/models/restaurant_ingredient.dart';
import 'package:cave_restaurants/core/services/order_service.dart';
import 'package:cave_restaurants/core/services/order_stock_provenance.dart';
import 'package:cave_restaurants/core/services/restaurant_ingredient_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/sale_return_service.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  late Directory root;
  late PathProviderPlatform originalPaths;
  late ProductEntity finished, recipeProduct, untracked;
  late int actor;
  late String flour, recipe;
  Database getDb() => AppDatabase.instance.db;
  Future<num> stock(int id) async =>
      (await getDb().query(
            'products',
            where: 'id=?',
            whereArgs: [id],
          )).single['stock_qty']
          as num;
  setUp(() async {
    root = await Directory.systemTemp.createTemp(
      'restaurants-stock-atomicity-',
    );
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
    actor = (await getDb().query('users', limit: 1)).single['id'] as int;
    Future<ProductEntity> add(String name) async {
      final id = await getDb().insert('products', {
        'name': name,
        'sku': name,
        'barcode': name,
        'sell_price': 1,
        'stock_qty': 1,
      });
      return ProductEntity.fromMap(
        (await getDb().query(
          'products',
          where: 'id=?',
          whereArgs: [id],
        )).single,
      );
    }

    finished = await add('QA finished');
    recipeProduct = await add('QA recipe');
    untracked = await add('QA untracked');
    final ingredients = RestaurantIngredientService(getDb());
    flour = await ingredients.createIngredient(
      'QA flour',
      IngredientMeasure.mass,
    );
    await ingredients.recordMovement(
      ingredientId: flour,
      delta: IngredientQuantity.parse('100', IngredientUnit.gram),
      reason: IngredientMovementReason.opening,
      sourceReference: 'fake opening',
      idempotencyKey: 'qa-opening',
    );
    recipe = await ingredients.createRecipeVersion(recipeProduct.id, [
      IngredientRecipeLine(
        ingredientId: flour,
        quantity: IngredientQuantity.parse('10', IngredientUnit.gram),
      ),
    ]);
  });
  tearDown(() async {
    await AppDatabase.instance.close();
    PathProviderPlatform.instance = originalPaths;
    expect(await root.exists(), true);
    await root.delete(recursive: true);
  });
  Future<OrderEntity> sell(String key, {bool duplicate = false}) =>
      OrderService.forIngredientQualification().createOrder(
        items: [
          CartItem(product: recipeProduct, qty: 1, unitPrice: 1),
          CartItem(product: finished, qty: 1, unitPrice: 1),
          if (duplicate) CartItem(product: finished, qty: 1, unitPrice: 1),
          CartItem(product: untracked, qty: 1, unitPrice: 1),
        ],
        userId: actor,
        discountAmount: 0,
        taxAmount: 0,
        paidAmount: duplicate ? 4 : 3,
        paymentMethod: 'cash',
        currencyCode: 'USD',
        exchangeRate: 1,
        stockSources: {
          recipeProduct.id: OrderStockSelection(
            OrderStockSource.recipe,
            recipeVersionId: recipe,
          ),
          finished.id: const OrderStockSelection(OrderStockSource.finished),
          untracked.id: const OrderStockSelection(OrderStockSource.untracked),
        },
        ingredientSaleRequestKey: key,
      );

  test(
    'aggregate duplicate finished shortage rolls back recipe and all sale effects',
    () async {
      await expectLater(
        sell('duplicate-stock', duplicate: true),
        throwsStateError,
      );
      expect(await stock(finished.id), 1);
      expect(await stock(recipeProduct.id), 1);
      expect(await stock(untracked.id), 1);
      expect(
        await RestaurantIngredientService(getDb()).balanceMicroUnits(flour),
        100000000,
      );
      for (final table in [
        'orders',
        'order_items',
        'order_tenders',
        'restaurant_sale_requests_v1',
        'order_stock_batches_v1',
        'order_stock_lines_v1',
      ]) {
        expect(await getDb().query(table), isEmpty, reason: table);
      }
    },
  );
  test(
    'two distinct requests race for last finished unit: one mixed sale commits',
    () async {
      final results = await Future.wait(
        ['race-a', 'race-b'].map((key) async {
          try {
            return await sell(key);
          } on StateError {
            return null;
          }
        }),
      );
      expect(results.whereType<OrderEntity>(), hasLength(1));
      final winner = results.first != null ? 'race-a' : 'race-b';
      final sale = results.whereType<OrderEntity>().single;
      expect((await sell(winner)).id, sale.id);
      expect(await stock(finished.id), 0);
      expect(await stock(recipeProduct.id), 1);
      expect(await stock(untracked.id), 1);
      expect(
        await RestaurantIngredientService(getDb()).balanceMicroUnits(flour),
        90000000,
      );
      expect(await getDb().query('orders'), hasLength(1));
      expect(await getDb().query('order_items'), hasLength(3));
      expect(await getDb().query('order_stock_lines_v1'), hasLength(3));
      expect(await getDb().query('restaurant_sale_requests_v1'), hasLength(1));
      expect(
        await getDb().query('ingredient_sale_consumption_v1'),
        hasLength(1),
      );
    },
  );
  test(
    'missing managed provenance rejects even no-restock return with zero economic mutation',
    () async {
      final sale = await sell('corrupt-provenance');
      final item =
          (await getDb().query(
                'order_items',
                where: 'order_id=? AND product_id=?',
                whereArgs: [sale.id, finished.id],
              )).single['id']
              as int;
      // Owned fake database corruption, never a production repair operation.
      await getDb().execute('DROP TABLE order_stock_lines_v1');
      await getDb().execute('DROP TABLE order_stock_batches_v1');
      final orders = await getDb().query('orders');
      final products = await getDb().query('products');
      final tenders = await getDb().query('order_tenders');
      await expectLater(
        SaleReturnService().quote(
          actorId: actor,
          orderId: sale.id,
          lines: [ReturnLine(item, 1, restock: false)],
        ),
        throwsStateError,
      );
      expect(await getDb().query('orders'), orders);
      expect(await getDb().query('products'), products);
      expect(await getDb().query('order_tenders'), tenders);
      expect(await getDb().query('sale_returns'), isEmpty);
      expect(
        await RestaurantIngredientService(getDb()).balanceMicroUnits(flour),
        90000000,
      );
    },
  );
  test('fractional finished restock remains exact and can be resold', () async {
    await getDb().update(
      'products',
      {'stock_qty': 0.3},
      where: 'id=?',
      whereArgs: [finished.id],
    );
    Future<OrderEntity> fractional(String key, double qty) =>
        OrderService.forIngredientQualification().createOrder(
          items: [CartItem(product: finished, qty: qty, unitPrice: 1)],
          userId: actor,
          discountAmount: 0,
          taxAmount: 0,
          paidAmount: qty,
          paymentMethod: 'cash',
          currencyCode: 'USD',
          exchangeRate: 1,
          stockSources: {
            finished.id: const OrderStockSelection(OrderStockSource.finished),
          },
          ingredientSaleRequestKey: key,
        );
    final sale = await fractional('fractional-first', 0.1);
    expect(await stock(finished.id), 0.2);
    final item =
        (await getDb().query(
              'order_items',
              where: 'order_id=?',
              whereArgs: [sale.id],
            )).single['id']
            as int;
    await SaleReturnService().record(
      operationId: 'fake-fraction-return',
      actorId: actor,
      orderId: sale.id,
      lines: [ReturnLine(item, 0.1, restock: true)],
      reason: 'fake local fixture return',
      method: 'manual',
      expectedAmount: 0.1,
    );
    expect(await stock(finished.id), 0.3);
    await fractional('fractional-resale', 0.3);
    expect(await stock(finished.id), 0);
    expect(
      await RestaurantIngredientService(getDb()).balanceMicroUnits(flour),
      100000000,
    );
  });
}
