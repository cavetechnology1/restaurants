import 'package:cave_restaurants/core/services/sale_return_service.dart';
import 'package:cave_restaurants/core/services/restaurant_ingredient_service.dart';
import 'package:cave_restaurants/core/models/restaurant_ingredient.dart';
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

  late RestaurantIngredientService ingredients;
  late String flour;
  late String recipe;
  setUp(() async {
    ingredients = RestaurantIngredientService(AppDatabase.instance.db);
    flour = await ingredients.createIngredient('Flour', IngredientMeasure.mass);
    await ingredients.recordMovement(
      ingredientId: flour,
      delta: IngredientQuantity.parse('1000', IngredientUnit.gram),
      reason: IngredientMovementReason.opening,
      sourceReference: 'fake opening',
      idempotencyKey: 'opening',
    );
    recipe = await ingredients.createRecipeVersion(tea.id, [
      IngredientRecipeLine(
        ingredientId: flour,
        quantity: IngredientQuantity.parse('25', IngredientUnit.gram),
      ),
    ]);
    await AppDatabase.instance.db.update('shop_profile', {
      'track_stock': 0,
    }, where: 'id=1');
    await AppDatabase.instance.db.update(
      'products',
      {'stock_qty': 20},
      where: 'id=?',
      whereArgs: [tea.id],
    );
  });
  Future<OrderEntity> sell({
    String key = 'sale-1',
    double qty = 2,
    double paid = 4,
    bool enabled = true,
    Future<void> Function()? beforeIngredientTransaction,
    String? selectedRecipe,
    Map<int, String>? recipeSelection,
    String? table,
    List<CartItem>? expected,
    List<CartItem>? remaining,
  }) async {
    final users = await AppDatabase.instance.db.query('users', limit: 1);
    final service =
        enabled
            ? OrderService.forIngredientQualification(
              beforeIngredientTransaction: beforeIngredientTransaction,
            )
            : OrderService();
    return service.createOrder(
      items: [CartItem(product: tea, qty: qty, unitPrice: 2)],
      userId: users.single['id'] as int,
      discountAmount: 0,
      taxAmount: 0,
      paidAmount: paid,
      paymentMethod: 'cash',
      currencyCode: 'USD',
      exchangeRate: 1,
      ingredientRecipeVersions:
          recipeSelection ?? {tea.id: selectedRecipe ?? recipe},
      ingredientSaleRequestKey: key,
      tableNumber: table,
      expectedTableItems: expected,
      tableRemainingItems: remaining,
    );
  }

  Future<double> productStock() async =>
      ((await AppDatabase.instance.db.query(
                'products',
                where: 'id=?',
                whereArgs: [tea.id],
              )).single['stock_qty']
              as num)
          .toDouble();
  test('default-off rejects opt-in and preserves all balances', () async {
    await expectLater(sell(enabled: false), throwsStateError);
    expect(await AppDatabase.instance.db.query('orders'), isEmpty);
    expect(await ingredients.balanceMicroUnits(flour), 1000000000);
  });
  test(
    'completed ingredient sale and identical retry create one order and deduction',
    () async {
      final first = await sell();
      final again = await sell();
      expect(again.id, first.id);
      expect(await AppDatabase.instance.db.query('orders'), hasLength(1));
      expect(await ingredients.balanceMicroUnits(flour), 950000000);
      expect(await productStock(), 20);
      final entries = await AppDatabase.instance.db.query(
        'ingredient_sale_consumption_v1',
      );
      expect(entries, hasLength(1));
      expect(entries.single['recipe_id'], recipe);
      expect(
        (await AppDatabase.instance.db.query('orders')).single['stock_applied'],
        0,
      );
    },
  );
  test('concurrent identical request settles one order only', () async {
    final orders = await Future.wait([sell(), sell()]);
    expect(orders[0].id, orders[1].id);
    expect(await AppDatabase.instance.db.query('orders'), hasLength(1));
    expect(await ingredients.balanceMicroUnits(flour), 950000000);
  });
  test('altered financial payload and recipe under same key reject', () async {
    await sell();
    await expectLater(sell(paid: 5), throwsStateError);
    final next = await ingredients.createRecipeVersion(tea.id, [
      IngredientRecipeLine(
        ingredientId: flour,
        quantity: IngredientQuantity.parse('30', IngredientUnit.gram),
      ),
    ]);
    await expectLater(sell(selectedRecipe: next), throwsStateError);
    expect(await AppDatabase.instance.db.query('orders'), hasLength(1));
    expect(await ingredients.balanceMicroUnits(flour), 950000000);
  });
  test(
    'finished product tracking and due orders reject without changes',
    () async {
      await AppDatabase.instance.db.update('shop_profile', {
        'track_stock': 1,
      }, where: 'id=1');
      await expectLater(sell(), throwsStateError);
      await AppDatabase.instance.db.update('shop_profile', {
        'track_stock': 0,
      }, where: 'id=1');
      await expectLater(sell(paid: 0), throwsStateError);
      expect(await AppDatabase.instance.db.query('orders'), isEmpty);
      expect(await productStock(), 20);
      expect(await ingredients.balanceMicroUnits(flour), 1000000000);
    },
  );
  test(
    'insufficient ingredients roll back order items and request key',
    () async {
      await ingredients.recordMovement(
        ingredientId: flour,
        delta: IngredientQuantity.parse('-990', IngredientUnit.gram),
        reason: IngredientMovementReason.waste,
        sourceReference: 'fake waste',
        idempotencyKey: 'waste',
      );
      await expectLater(sell(), throwsStateError);
      expect(await AppDatabase.instance.db.query('orders'), isEmpty);
      expect(await AppDatabase.instance.db.query('order_items'), isEmpty);
      expect(
        await AppDatabase.instance.db.query('restaurant_sale_requests_v1'),
        isEmpty,
      );
      expect(await ingredients.balanceMicroUnits(flour), 10000000);
    },
  );
  test(
    'failed table settlement rolls back ingredient deduction with sale',
    () async {
      final full = [CartItem(product: tea, qty: 4, unitPrice: 2)];
      await TableTabService().save('1', full);
      await expectLater(
        sell(table: '1', expected: full, remaining: []),
        throwsA(isA<TableSettlementConflict>()),
      );
      expect(await AppDatabase.instance.db.query('orders'), isEmpty);
      expect(
        await AppDatabase.instance.db.query('ingredient_sale_consumption_v1'),
        isEmpty,
      );
      expect(
        await AppDatabase.instance.db.query('restaurant_sale_requests_v1'),
        isEmpty,
      );
      expect(await ingredients.balanceMicroUnits(flour), 1000000000);
      expect((await TableTabService().load('1')).single.qty, 4);
    },
  );
  test(
    'same ingredient request rejects changed product cost or name',
    () async {
      final original = tea;
      final first = await sell();
      tea = original.copyWith(costPrice: original.costPrice + 1);
      await expectLater(sell(), throwsStateError);
      tea = original.copyWith(name: 'Changed tea name');
      await expectLater(sell(), throwsStateError);
      tea = original;
      expect((await sell()).id, first.id);
      expect(await AppDatabase.instance.db.query('orders'), hasLength(1));
      expect(await ingredients.balanceMicroUnits(flour), 950000000);
      final row = (await AppDatabase.instance.db.query('order_items')).single;
      expect(row['product_name'], original.name);
      expect(row['unit_cost'], original.costPrice);
    },
  );
  test(
    'ordinary default sale retains ignored NaN exchange rate behavior',
    () async {
      final users = await AppDatabase.instance.db.query('users', limit: 1);
      final order = await OrderService().createOrder(
        items: [CartItem(product: tea, qty: 2, unitPrice: 2)],
        userId: users.single['id'] as int,
        discountAmount: 0,
        taxAmount: 0,
        paidAmount: 4,
        paymentMethod: 'cash',
        currencyCode: 'USD',
        exchangeRate: double.nan,
      );
      expect(order.totalAmount, 4);
      expect(order.exchangeRate, 1);
      expect(await AppDatabase.instance.db.query('orders'), hasLength(1));
      expect(await ingredients.balanceMicroUnits(flour), 1000000000);
      expect(await productStock(), 20);
      expect(
        await AppDatabase.instance.db.rawQuery(
          "SELECT name FROM sqlite_master WHERE type='table' AND name IN ('ingredient_sale_batches_v1','restaurant_sale_requests_v1')",
        ),
        isEmpty,
      );
    },
  );
  test(
    'ordinary NaN service percent retains SQLite rejection and rollback',
    () async {
      final users = await AppDatabase.instance.db.query('users', limit: 1);
      await expectLater(
        OrderService().createOrder(
          items: [CartItem(product: tea, qty: 2, unitPrice: 2)],
          userId: users.single['id'] as int,
          discountAmount: 0,
          taxAmount: 0,
          paidAmount: 4,
          paymentMethod: 'cash',
          currencyCode: 'USD',
          exchangeRate: 1,
          serviceChargePercent: double.nan,
        ),
        throwsA(isA<DatabaseException>()),
      );
      expect(await AppDatabase.instance.db.query('orders'), isEmpty);
      expect(await AppDatabase.instance.db.query('order_items'), isEmpty);
      expect(await ingredients.balanceMicroUnits(flour), 1000000000);
      expect(await productStock(), 20);
    },
  );
  test(
    'full table settlement survives reopen and exact retry without recharging',
    () async {
      final bill = [CartItem(product: tea, qty: 2, unitPrice: 2)];
      await TableTabService().save('full', bill);
      final first = await sell(
        key: 'full',
        table: 'full',
        expected: bill,
        remaining: [],
      );
      expect(await TableTabService().load('full'), isEmpty);
      final before = await AppDatabase.instance.db.query(
        'ingredient_sale_consumption_v1',
      );
      await AppDatabase.instance.close();
      await AppDatabase.instance.init();
      ingredients = RestaurantIngredientService(AppDatabase.instance.db);
      final replay = await sell(
        key: 'full',
        table: 'full',
        expected: bill,
        remaining: [],
      );
      expect(replay.id, first.id);
      expect(await AppDatabase.instance.db.query('orders'), hasLength(1));
      expect(await ingredients.balanceMicroUnits(flour), 950000000);
      expect(await productStock(), 20);
      expect(
        await AppDatabase.instance.db.query('ingredient_sale_consumption_v1'),
        before,
      );
      expect(await TableTabService().load('full'), isEmpty);
    },
  );
  test(
    'partial table checkout preserves remainder across restart and sequential sale',
    () async {
      final full = [CartItem(product: tea, qty: 4, unitPrice: 2)];
      final rest = [CartItem(product: tea, qty: 2, unitPrice: 2)];
      await TableTabService().save('split', full);
      final first = await sell(
        key: 'split-1',
        table: 'split',
        expected: full,
        remaining: rest,
      );
      expect((await TableTabService().load('split')).single.qty, 2);
      expect(await ingredients.balanceMicroUnits(flour), 950000000);
      final firstSnapshot = await AppDatabase.instance.db.query(
        'ingredient_sale_consumption_v1',
        where: 'order_id=?',
        whereArgs: [first.id],
      );
      final newerRecipe = await ingredients.createRecipeVersion(tea.id, [
        IngredientRecipeLine(
          ingredientId: flour,
          quantity: IngredientQuantity.parse('30', IngredientUnit.gram),
        ),
      ]);
      await AppDatabase.instance.close();
      await AppDatabase.instance.init();
      ingredients = RestaurantIngredientService(AppDatabase.instance.db);
      expect(
        (await sell(
          key: 'split-1',
          table: 'split',
          expected: full,
          remaining: rest,
        )).id,
        first.id,
      );
      expect((await TableTabService().load('split')).single.qty, 2);
      final second = await sell(
        key: 'split-2',
        table: 'split',
        expected: rest,
        remaining: [],
        selectedRecipe: newerRecipe,
      );
      expect(second.id, isNot(first.id));
      expect(await TableTabService().load('split'), isEmpty);
      expect(await ingredients.balanceMicroUnits(flour), 890000000);
      expect(await productStock(), 20);
      expect(await AppDatabase.instance.db.query('orders'), hasLength(2));
      expect(
        await AppDatabase.instance.db.query(
          'ingredient_sale_consumption_v1',
          where: 'order_id=?',
          whereArgs: [first.id],
        ),
        firstSnapshot,
      );
      final latest =
          (await AppDatabase.instance.db.query(
            'ingredient_sale_consumption_v1',
            where: 'order_id=?',
            whereArgs: [second.id],
          )).single;
      expect(latest['recipe_id'], newerRecipe);
      expect(latest['consumed_micro'], 60000000);
      expect(
        (await sell(
          key: 'split-2',
          table: 'split',
          expected: rest,
          remaining: [],
          selectedRecipe: newerRecipe,
        )).id,
        second.id,
      );
      expect(await ingredients.balanceMicroUnits(flour), 890000000);
    },
  );
  test(
    'failed partial ingredient sale keeps whole table and no partial accounting',
    () async {
      final full = [CartItem(product: tea, qty: 4, unitPrice: 2)];
      final rest = [CartItem(product: tea, qty: 2, unitPrice: 2)];
      await TableTabService().save('short', full);
      await ingredients.recordMovement(
        ingredientId: flour,
        delta: IngredientQuantity.parse('-980', IngredientUnit.gram),
        reason: IngredientMovementReason.waste,
        sourceReference: 'test shortage',
        idempotencyKey: 'shortage',
      );
      await expectLater(
        sell(key: 'short', table: 'short', expected: full, remaining: rest),
        throwsStateError,
      );
      expect((await TableTabService().load('short')).single.qty, 4);
      expect(await AppDatabase.instance.db.query('orders'), isEmpty);
      expect(await AppDatabase.instance.db.query('order_items'), isEmpty);
      expect(
        await AppDatabase.instance.db.query('restaurant_sale_requests_v1'),
        isEmpty,
      );
      expect(
        await AppDatabase.instance.db.query('ingredient_sale_consumption_v1'),
        isEmpty,
      );
      expect(await ingredients.balanceMicroUnits(flour), 20000000);
      expect(await productStock(), 20);
    },
  );
  test(
    'empty unknown and other-product recipe selections fail without sale',
    () async {
      await expectLater(sell(recipeSelection: {}), throwsArgumentError);
      await expectLater(
        sell(selectedRecipe: 'does-not-exist'),
        throwsStateError,
      );
      final db = AppDatabase.instance.db;
      final other = await db.insert('products', {
        'name': 'Other',
        'sku': 'other',
        'barcode': '',
        'sell_price': 1,
      });
      final wrong = await ingredients.createRecipeVersion(other, [
        IngredientRecipeLine(
          ingredientId: flour,
          quantity: IngredientQuantity.parse('10', IngredientUnit.gram),
        ),
      ]);
      await expectLater(sell(selectedRecipe: wrong), throwsStateError);
      await expectLater(
        sell(recipeSelection: {other: wrong}),
        throwsArgumentError,
      );
      expect(await db.query('orders'), isEmpty);
      expect(await db.query('order_items'), isEmpty);
      expect(await ingredients.balanceMicroUnits(flour), 1000000000);
      expect(await productStock(), 20);
    },
  );
  test(
    'subset recipe selection rejects mixed sale rather than omit stock',
    () async {
      final db = AppDatabase.instance.db;
      final id = await db.insert('products', {
        'name': 'Second',
        'sku': 'second',
        'barcode': '',
        'sell_price': 1,
      });
      final other = ProductEntity.fromMap(
        (await db.query('products', where: 'id=?', whereArgs: [id])).single,
      );
      final users = await db.query('users', limit: 1);
      await expectLater(
        OrderService.forIngredientQualification().createOrder(
          items: [
            CartItem(product: tea, qty: 1, unitPrice: 2),
            CartItem(product: other, qty: 1, unitPrice: 1),
          ],
          userId: users.single['id'] as int,
          discountAmount: 0,
          taxAmount: 0,
          paidAmount: 3,
          paymentMethod: 'cash',
          currencyCode: 'USD',
          exchangeRate: 1,
          ingredientRecipeVersions: {tea.id: recipe},
          ingredientSaleRequestKey: 'subset',
        ),
        throwsArgumentError,
      );
      expect(await db.query('orders'), isEmpty);
      expect(await db.query('order_items'), isEmpty);
      expect(await ingredients.balanceMicroUnits(flour), 1000000000);
      expect(await productStock(), 20);
    },
  );
  test(
    'policy changed before transaction rejects new sale but preserves prior replay',
    () async {
      final db = AppDatabase.instance.db;
      final bill = [CartItem(product: tea, qty: 2, unitPrice: 2)];
      await TableTabService().save('policy', bill);
      Future<void> turnOn() async {
        await db.update('shop_profile', {'track_stock': 1}, where: 'id=1');
      }

      await expectLater(
        sell(
          key: 'policy-new',
          table: 'policy',
          expected: bill,
          remaining: [],
          beforeIngredientTransaction: turnOn,
        ),
        throwsStateError,
      );
      expect(await db.query('orders'), isEmpty);
      expect(await db.query('order_items'), isEmpty);
      expect(await db.query('ingredient_sale_consumption_v1'), isEmpty);
      expect(await db.query('restaurant_sale_requests_v1'), isEmpty);
      expect((await TableTabService().load('policy')).single.qty, 2);
      expect(await ingredients.balanceMicroUnits(flour), 1000000000);
      expect(await productStock(), 20);
      await db.update('shop_profile', {'track_stock': 0}, where: 'id=1');
      final receipt = await sell(
        key: 'policy-new',
        table: 'policy',
        expected: bill,
        remaining: [],
      );
      final snapshots = await db.query('ingredient_sale_consumption_v1');
      final replay = await sell(
        key: 'policy-new',
        table: 'policy',
        expected: bill,
        remaining: [],
        beforeIngredientTransaction: turnOn,
      );
      expect(replay.id, receipt.id);
      // Also replay when the initial cached setting is already ON.
      expect(
        (await sell(
          key: 'policy-new',
          table: 'policy',
          expected: bill,
          remaining: [],
        )).id,
        receipt.id,
      );
      expect(await db.query('orders'), hasLength(1));
      expect(await db.query('ingredient_sale_consumption_v1'), snapshots);
      expect(await TableTabService().load('policy'), isEmpty);
      expect(await ingredients.balanceMicroUnits(flour), 950000000);
      expect(await productStock(), 20);
    },
  );
  test(
    'unprepared local cancellation does not create consumption or inventory movement',
    () async {
      final tabs = TableTabService();
      final before = await AppDatabase.instance.db.query(
        'restaurant_ingredient_ledger_v1',
      );
      await tabs.save('fake-unprepared', [
        CartItem(product: tea, qty: 2, unitPrice: 2),
      ]);
      await tabs.close('fake-unprepared');
      expect(await tabs.load('fake-unprepared'), isEmpty);
      expect(await AppDatabase.instance.db.query('orders'), isEmpty);
      expect(
        await AppDatabase.instance.db.query('restaurant_ingredient_ledger_v1'),
        before,
      );
      expect(await ingredients.balanceMicroUnits(flour), 1000000000);
      expect(await productStock(), 20);
    },
  );

  test(
    'prepared unsold discard needs one explicit waste entry and cannot silently restock',
    () async {
      final tabs = TableTabService();
      await tabs.save('fake-prepared', [
        CartItem(product: tea, qty: 2, unitPrice: 2),
      ]);
      await tabs.close('fake-prepared');
      // No sale was recorded: operator explicitly audits physically discarded 50g.
      Future<IngredientLedgerEntry> waste() => ingredients.recordMovement(
        ingredientId: flour,
        delta: IngredientQuantity.parse('-50', IngredientUnit.gram),
        reason: IngredientMovementReason.waste,
        sourceReference: 'Fake prepared meal discarded before sale',
        idempotencyKey: 'fake-discard-event-1',
      );
      final results = await Future.wait([waste(), waste()]);
      expect(results[0].id, results[1].id);
      await AppDatabase.instance.close();
      await AppDatabase.instance.init();
      ingredients = RestaurantIngredientService(AppDatabase.instance.db);
      expect((await waste()).id, results[0].id);
      expect(await ingredients.balanceMicroUnits(flour), 950000000);
      await expectLater(
        ingredients.reverseMovement(
          originalEntryId: results[0].id,
          sourceReference: 'Refund does not undo physical discard',
          idempotencyKey: 'fake-waste-reversal',
          restockApproved: true,
        ),
        throwsArgumentError,
      );
      expect(await ingredients.balanceMicroUnits(flour), 950000000);
      expect(await AppDatabase.instance.db.query('orders'), isEmpty);
      expect(
        await AppDatabase.instance.db.query('restaurant_ingredient_ledger_v1'),
        hasLength(2),
      );
    },
  );

  test(
    'partial then full manual credits never restore consumed ingredients or duplicate on replay',
    () async {
      final sale = await sell();
      final item = (await OrderService().getItems(sale.id)).single;
      final actor =
          (await AppDatabase.instance.db.query('users', limit: 1)).single['id']
              as int;
      final returns = SaleReturnService();
      final lines = [ReturnLine(item.id, 1, restock: false)];
      final firstQuote = await returns.quote(
        actorId: actor,
        orderId: sale.id,
        lines: lines,
      );
      Future<Map<String, Object?>> credit(String key, double amount) =>
          returns.record(
            operationId: key,
            actorId: actor,
            orderId: sale.id,
            lines: lines,
            reason: 'Fake prepared meal discarded; financial credit only',
            method: 'manual',
            expectedAmount: amount,
          );
      final before = await AppDatabase.instance.db.query(
        'ingredient_sale_consumption_v1',
      );
      final duplicate = await Future.wait([
        credit('fake-partial-1', firstQuote.amount),
        credit('fake-partial-1', firstQuote.amount),
      ]);
      expect(duplicate[0]['id'], duplicate[1]['id']);
      expect(await ingredients.balanceMicroUnits(flour), 950000000);
      expect(await productStock(), 20);
      await expectLater(
        returns.quote(
          actorId: actor,
          orderId: sale.id,
          lines: [ReturnLine(item.id, 1, restock: true)],
        ),
        throwsStateError,
      );
      await AppDatabase.instance.db.update('shop_profile', {
        'track_stock': 1,
      }, where: 'id=1');
      await expectLater(
        returns.quote(
          actorId: actor,
          orderId: sale.id,
          lines: [ReturnLine(item.id, 1, restock: true)],
        ),
        throwsStateError,
      );
      await expectLater(
        returns.record(
          operationId: 'fake-partial-1',
          actorId: actor,
          orderId: sale.id,
          lines: lines,
          reason: 'Changed replay',
          method: 'manual',
          expectedAmount: firstQuote.amount,
        ),
        throwsStateError,
      );

      final second = await returns.quote(
        actorId: actor,
        orderId: sale.id,
        lines: lines,
      );
      await credit('fake-partial-2', second.amount);
      await expectLater(
        returns.quote(actorId: actor, orderId: sale.id, lines: lines),
        throwsStateError,
      );
      await AppDatabase.instance.close();
      await AppDatabase.instance.init();
      ingredients = RestaurantIngredientService(AppDatabase.instance.db);
      await credit('fake-partial-1', firstQuote.amount);
      await credit('fake-partial-2', second.amount);
      expect(await AppDatabase.instance.db.query('sale_returns'), hasLength(2));
      expect((await returns.returnedQuantities(sale.id))[item.id], 2);
      final credits = await AppDatabase.instance.db.query('sale_returns');
      expect(
        credits.fold<num>(0, (sum, row) => sum + (row['amount'] as num)),
        4,
      );
      expect(
        await AppDatabase.instance.db.query('ingredient_sale_consumption_v1'),
        before,
      );
      expect(
        await AppDatabase.instance.db.query('restaurant_ingredient_ledger_v1'),
        hasLength(1),
      );
      expect(await ingredients.balanceMicroUnits(flour), 950000000);
      expect(await productStock(), 20);
      expect((await sell()).id, sale.id);
      expect(await ingredients.balanceMicroUnits(flour), 950000000);
    },
  );
}
