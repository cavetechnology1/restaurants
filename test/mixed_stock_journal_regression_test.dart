import 'package:cave_restaurants/core/services/order_service.dart';
import 'dart:convert';
import 'package:cave_restaurants/core/services/product_stock_config.dart';
import 'package:cave_restaurants/core/services/ingredient_checkout_coordinator.dart';
import 'package:cave_restaurants/core/services/ingredient_payment_journal.dart';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/models/restaurant_ingredient.dart';
import 'package:cave_restaurants/core/services/order_stock_provenance.dart';
import 'package:cave_restaurants/core/services/restaurant_ingredient_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';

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

  Future<IngredientCheckoutPayload> basis() async {
    await getDb().update('shop_profile', {'track_stock': 1}, where: 'id=1');
    final config = ProductStockConfig(getDb());
    await config.save(
      actorId: actor,
      productId: recipeProduct.id,
      selection: OrderStockSelection(
        OrderStockSource.recipe,
        recipeVersionId: recipe,
      ),
    );
    final sources = await config.resolve(
      actorId: actor,
      productIds: {recipeProduct.id, finished.id},
    );
    return IngredientCheckoutPayload(
      items: [
        CartItem(product: recipeProduct, qty: 1, unitPrice: 1),
        CartItem(product: finished, qty: 1, unitPrice: 1),
      ],
      userId: actor,
      discountAmount: 0,
      taxAmount: 0,
      paidAmount: 0,
      paymentMethod: 'cash',
      currencyCode: 'USD',
      exchangeRate: 1,
      decimalPlaces: 2,
      ingredientRecipeVersions: {},
      stockSources: sources,
    );
  }

  IngredientCheckoutCoordinator coordinator() =>
      IngredientCheckoutCoordinator.forQualification(
        currentUser:
            () => UserSession(
              id: actor,
              username: 'qa',
              displayName: 'QA',
              role: 'owner',
            ),
      );
  IngredientCheckoutPayload paid(IngredientCheckoutPayload p) =>
      IngredientCheckoutPayload.decode(
        jsonEncode({
          ...jsonDecode(p.encode()) as Map<String, dynamic>,
          'paidAmount': 2.0,
          'tenderRows': [
            const OrderTenderEntity(
              id: 0,
              orderId: 0,
              kind: 'tender',
              currencyCode: 'USD',
              amount: 2,
              amountInBase: 2,
            ).toMap(),
          ],
        }),
      );
  test(
    'frozen mixed journal ignores later configuration and replays after reopen',
    () async {
      final p = await basis();
      final c = coordinator();
      final entry = await c.beginTender(p);
      final config = ProductStockConfig(getDb());
      await config.save(
        actorId: actor,
        productId: recipeProduct.id,
        selection: const OrderStockSelection(OrderStockSource.untracked),
      );
      await config.save(
        actorId: actor,
        productId: finished.id,
        selection: const OrderStockSelection(OrderStockSource.untracked),
      );
      await c.recordTender(
        expectedRequestKey: entry.requestKey,
        payload: paid(p),
      );
      await AppDatabase.instance.close();
      await AppDatabase.instance.init();
      final sale = await coordinator().resume(
        expectedRequestKey: entry.requestKey,
      );
      final rawBefore = await getDb().query('ingredient_sale_consumption_v1');
      final again = await paid(
        p,
      ).commit(OrderService.forIngredientQualification(), entry.requestKey);
      expect(again.id, sale.id);
      expect(await stock(finished.id), 0);
      expect(await stock(recipeProduct.id), 1);
      expect(
        await RestaurantIngredientService(getDb()).balanceMicroUnits(flour),
        90000000,
      );
      expect(await getDb().query('orders'), hasLength(1));
      expect(await getDb().query('ingredient_sale_consumption_v1'), rawBefore);
      expect(
        (await getDb().query(IngredientPaymentJournal.table)).single['basis'],
        IngredientPaymentJournal.basisOf(p.encode()),
      );
    },
  );
  test(
    'known shortage creates no journal; later shortage retains recorded cash without sale',
    () async {
      final p = await basis();
      final c = coordinator();
      await getDb().update(
        'products',
        {'stock_qty': 0},
        where: 'id=?',
        whereArgs: [finished.id],
      );
      await expectLater(c.beginTender(p), throwsStateError);
      final tables = await getDb().rawQuery(
        "SELECT name FROM sqlite_master WHERE name='ingredient_payment_journal_v1'",
      );
      if (tables.isNotEmpty) {
        expect(await getDb().query(IngredientPaymentJournal.table), isEmpty);
      }
      await getDb().update(
        'products',
        {'stock_qty': 1},
        where: 'id=?',
        whereArgs: [finished.id],
      );
      final entry = await c.beginTender(p);
      await getDb().update(
        'products',
        {'stock_qty': 0},
        where: 'id=?',
        whereArgs: [finished.id],
      );
      await c.recordTender(
        expectedRequestKey: entry.requestKey,
        payload: paid(p),
      );
      await expectLater(
        c.resume(expectedRequestKey: entry.requestKey),
        throwsStateError,
      );
      final row = (await getDb().query(IngredientPaymentJournal.table)).single;
      expect(row['final_payload'], paid(p).encode());
      expect(row['terminal_kind'], isNull);
      expect(await getDb().query('orders'), isEmpty);
      expect(
        await RestaurantIngredientService(getDb()).balanceMicroUnits(flour),
        100000000,
      );
    },
  );
  test(
    'missing configuration follows legacy global policy without inferring recipe',
    () async {
      final config = ProductStockConfig(getDb());
      for (final track in [0, 1]) {
        await getDb().update('shop_profile', {
          'track_stock': track,
        }, where: 'id=1');
        final resolved = await config.resolve(
          actorId: actor,
          productIds: {recipeProduct.id, finished.id, untracked.id},
        );
        expect(resolved.values.map((s) => s.source).toSet(), {
          track == 1 ? OrderStockSource.finished : OrderStockSource.untracked,
        });
        expect(resolved.values.every((s) => s.recipeVersionId == null), true);
      }
    },
  );
}
