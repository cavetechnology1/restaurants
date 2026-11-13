import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/models/restaurant_ingredient.dart';
import 'package:cave_restaurants/core/services/restaurant_ingredient_service.dart';
import 'package:cave_restaurants/core/services/ingredient_sale_consumption.dart';

void main() {
  late Database db;
  late RestaurantIngredientService foundation;
  final service = IngredientSaleConsumption();
  late String ingredient, recipe;
  setUp(() async {
    sqfliteFfiInit();
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await db.execute('PRAGMA foreign_keys=ON');
    await db.execute(
      'CREATE TABLE products(id INTEGER PRIMARY KEY,stock INTEGER)',
    );
    await db.execute(
      'CREATE TABLE orders(id INTEGER PRIMARY KEY,total INTEGER)',
    );
    await db.execute(
      'CREATE TABLE order_items(id INTEGER PRIMARY KEY,order_id INTEGER,product_id INTEGER,qty REAL)',
    );
    await db.insert('products', {'id': 1, 'stock': 20});
    await db.insert('orders', {'id': 1, 'total': 10});
    foundation = RestaurantIngredientService(db);
    ingredient = await foundation.createIngredient(
      'Flour',
      IngredientMeasure.mass,
    );
    await foundation.recordMovement(
      ingredientId: ingredient,
      delta: IngredientQuantity.parse('10', IngredientUnit.gram),
      reason: IngredientMovementReason.opening,
      sourceReference: 'test',
      idempotencyKey: 'opening',
    );
    recipe = await foundation.createRecipeVersion(1, [
      IngredientRecipeLine(
        ingredientId: ingredient,
        quantity: IngredientQuantity.parse('2', IngredientUnit.gram),
      ),
    ]);
    await service.ensureSchema(db);
  });
  tearDown(() async {
    await db.close();
  });
  IngredientSaleLine line({
    String id = '1',
    int qty = 1000000,
    String? version,
  }) => IngredientSaleLine(
    lineId: id,
    productId: 1,
    recipeVersionId: version ?? recipe,
    soldQuantityMicro: qty,
  );
  Future<void> apply(List<IngredientSaleLine> lines, {int order = 1}) async {
    for (final l in lines) {
      await db.rawInsert(
        'INSERT OR IGNORE INTO order_items(id,order_id,product_id,qty) VALUES(?,?,?,?)',
        [
          int.parse(l.lineId),
          order,
          l.productId,
          l.soldQuantityMicro / 1000000,
        ],
      );
    }
    return db.transaction(
      (t) => service.apply(t, orderId: order, lines: lines),
    );
  }

  test('exact snapshot replay and changed/subset payload conflict', () async {
    await apply([line(), line(id: '2', qty: 500000)]);
    expect(await foundation.balanceMicroUnits(ingredient), 7000000);
    await apply([line(id: '2', qty: 500000), line()]);
    expect(await foundation.balanceMicroUnits(ingredient), 7000000);
    await expectLater(apply([line()]), throwsStateError);
    await expectLater(apply([line(qty: 2000000)]), throwsStateError);
    final rows = await db.query('ingredient_sale_consumption_v1');
    expect(rows.length, 2);
    expect(rows.first['recipe_quantity_micro'], 2000000);
    expect((await db.query('products')).single['stock'], 20);
    expect((await db.query('orders')).single['total'], 10);
    expect((await db.query('restaurant_ingredient_ledger_v1')).length, 1);
    await expectLater(
      db.update('ingredient_sale_consumption_v1', {'consumed_micro': 1}),
      throwsA(isA<DatabaseException>()),
    );
    await expectLater(
      db.insert('ingredient_sale_consumption_v1', {
        ...rows.first,
        'line_id': 'extra',
      }),
      throwsA(isA<DatabaseException>()),
    );
  });
  test(
    'failed outer transaction rolls back sale snapshot and balances',
    () async {
      await expectLater(
        db.transaction((t) async {
          await t.insert('orders', {'id': 2, 'total': 50});
          await t.insert('order_items', {
            'id': 1,
            'order_id': 2,
            'product_id': 1,
            'qty': 1.0,
          });
          await service.apply(t, orderId: 2, lines: [line()]);
          throw StateError('cancel');
        }),
        throwsStateError,
      );
      expect(await foundation.balanceMicroUnits(ingredient), 10000000);
      expect(await db.query('ingredient_sale_consumption_v1'), isEmpty);
      expect((await db.query('orders')).length, 1);
    },
  );
  test('insufficient balance fails all lines without effects', () async {
    await expectLater(
      apply([line(), line(id: '2', qty: 5000000)]),
      throwsStateError,
    );
    expect(await foundation.balanceMicroUnits(ingredient), 10000000);
    expect(await db.query('ingredient_sale_batches_v1'), isEmpty);
  });
  test('concurrent replay deducts exactly once', () async {
    await Future.wait([
      apply([line()]),
      apply([line()]),
    ]);
    expect(await foundation.balanceMicroUnits(ingredient), 8000000);
    expect((await db.query('ingredient_sale_consumption_v1')).length, 1);
  });
  test('concurrent independent sales cannot overdraw', () async {
    await db.insert('orders', {'id': 2, 'total': 10});
    final outcomes = await Future.wait(
      [1, 2].map((id) async {
        try {
          await apply([line(id: id.toString(), qty: 3000000)], order: id);
          return true;
        } catch (_) {
          return false;
        }
      }),
    );
    expect(outcomes.where((v) => v).length, 1);
    expect(await foundation.balanceMicroUnits(ingredient), 4000000);
  });
  test(
    'sub-micro precision rejected without rounding and overflow rejected',
    () async {
      final tiny = await foundation.createRecipeVersion(1, [
        IngredientRecipeLine(
          ingredientId: ingredient,
          quantity: IngredientQuantity.parse('0.000001', IngredientUnit.gram),
        ),
      ]);
      await expectLater(
        apply([line(qty: 500000, version: tiny)]),
        throwsArgumentError,
      );
      await expectLater(
        apply([line(id: '2', qty: IngredientQuantity.maxMicroUnits)]),
        throwsRangeError,
      );
      expect(await foundation.balanceMicroUnits(ingredient), 10000000);
    },
  );
  test(
    'unknown recipes, duplicate identity and zero quantity rejected',
    () async {
      await expectLater(apply([line(version: 'missing')]), throwsStateError);
      await expectLater(apply([line(), line()]), throwsArgumentError);
      await expectLater(apply([line(qty: 0)]), throwsArgumentError);
      await expectLater(apply([line()], order: 999), throwsStateError);
      expect(await db.query('ingredient_sale_batches_v1'), isEmpty);
    },
  );
  test(
    'missing ingredient with foreign keys disabled cannot partially consume',
    () async {
      await db.execute('PRAGMA foreign_keys=OFF');
      await db.delete(
        'restaurant_ingredients_v1',
        where: 'id=?',
        whereArgs: [ingredient],
      );
      await expectLater(apply([line()]), throwsStateError);
      expect(await db.query('ingredient_sale_batches_v1'), isEmpty);
    },
  );
  test('failed snapshot write rolls back outer transaction', () async {
    await db.execute(
      "CREATE TRIGGER reject_consumption BEFORE INSERT ON ingredient_sale_consumption_v1 BEGIN SELECT RAISE(ABORT,'fake disk failure'); END",
    );
    await expectLater(apply([line()]), throwsA(isA<DatabaseException>()));
    expect(await foundation.balanceMicroUnits(ingredient), 10000000);
    expect(await db.query('ingredient_sale_batches_v1'), isEmpty);
  });
  test('persisted item order product and quantity are authoritative', () async {
    await db.insert('order_items', {
      'id': 1,
      'order_id': 2,
      'product_id': 1,
      'qty': 1.0,
    });
    await expectLater(apply([line()]), throwsStateError);
    await db.update('order_items', {'order_id': 1, 'product_id': 2});
    await expectLater(apply([line()]), throwsStateError);
    await db.update('order_items', {'product_id': 1, 'qty': 2.0});
    await expectLater(apply([line()]), throwsStateError);
    await db.delete('order_items');
    await expectLater(
      db.transaction((t) => service.apply(t, orderId: 1, lines: [line()])),
      throwsStateError,
    );
    expect(await foundation.balanceMicroUnits(ingredient), 10000000);
    expect(await db.query('ingredient_sale_batches_v1'), isEmpty);
  });
}
