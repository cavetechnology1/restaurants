import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/models/restaurant_ingredient.dart';
import 'package:cave_restaurants/core/services/restaurant_ingredient_service.dart';

IngredientQuantity grams(String n) =>
    IngredientQuantity.parse(n, IngredientUnit.gram);
void main() {
  test('decimal conversion is exact and strictly dimensioned', () {
    expect(
      IngredientQuantity.parse('1.234567', IngredientUnit.kilogram).microUnits,
      1234567000,
    );
    expect(grams('1234.567').microUnits, 1234567000);
    expect(
      IngredientQuantity.parse('0.000001', IngredientUnit.litre).microUnits,
      1000,
    );
    expect(grams('-0.000001').microUnits, -1);
    expect(
      IngredientQuantity.parse('0.25', IngredientUnit.count).measure,
      IngredientMeasure.count,
    );
  });
  test('invalid decimal formats and overflow are rejected', () {
    for (final input in [
      'NaN',
      'Infinity',
      '1e3',
      '1,2',
      '1.0000001',
      ' 1',
      '1 ',
      '+1',
      '.5',
      '1.',
      '--1',
      '99999999999999999',
    ]) {
      expect(() => grams(input), throwsArgumentError, reason: input);
    }
    expect(() => grams('9000000000.000001'), throwsRangeError);
    expect(
      () => IngredientQuantity.parse('9000000.000001', IngredientUnit.kilogram),
      throwsRangeError,
    );
    expect(grams('9000000000').microUnits, IngredientQuantity.maxMicroUnits);
    expect(
      RestaurantIngredientsCapability.automaticConsumptionEnabled,
      isFalse,
    );
  });

  group('isolated SQLite foundation', () {
    late Database db;
    late RestaurantIngredientService service;
    late String flour;
    setUp(() async {
      sqfliteFfiInit();
      db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      await db.execute('PRAGMA foreign_keys = ON');
      await db.execute(
        'CREATE TABLE products (id INTEGER PRIMARY KEY, stock_qty INTEGER NOT NULL, sell_price INTEGER NOT NULL)',
      );
      await db.execute(
        'CREATE TABLE orders (id INTEGER PRIMARY KEY, total INTEGER NOT NULL)',
      );
      await db.insert('products', {'id': 1, 'stock_qty': 25, 'sell_price': 8});
      await db.insert('orders', {'id': 1, 'total': 8});
      service = RestaurantIngredientService(db);
      flour = await service.createIngredient('Flour', IngredientMeasure.mass);
    });
    tearDown(() async => db.close());

    Future<IngredientLedgerEntry> move(
      String n,
      String key, {
      IngredientMovementReason reason = IngredientMovementReason.adjustment,
      String reference = 'manual correction',
    }) => service.recordMovement(
      ingredientId: flour,
      delta: grams(n),
      reason: reason,
      sourceReference: reference,
      idempotencyKey: key,
    );

    test(
      'lazy creation and immutable recipe versions do not touch accounting or product stock',
      () async {
        final products = await db.query('products');
        final orders = await db.query('orders');
        final v1 = await service.createRecipeVersion(1, [
          IngredientRecipeLine(ingredientId: flour, quantity: grams('25')),
        ]);
        final v2 = await service.createRecipeVersion(1, [
          IngredientRecipeLine(ingredientId: flour, quantity: grams('30')),
        ]);
        expect(v1, isNot(v2));
        expect(
          (await db.query(
            'restaurant_recipe_versions_v1',
            orderBy: 'version',
          )).map((e) => e['version']),
          [1, 2],
        );
        expect(
          (await db.query(
            'restaurant_recipe_lines_v1',
            where: 'recipe_id = ?',
            whereArgs: [v1],
          )).single['quantity_micro'],
          25000000,
        );
        await expectLater(
          db.update('restaurant_recipe_lines_v1', {'quantity_micro': 1}),
          throwsA(isA<DatabaseException>()),
        );
        await expectLater(
          db.delete('restaurant_recipe_versions_v1'),
          throwsA(isA<DatabaseException>()),
        );
        final salt = await service.createIngredient(
          'Salt',
          IngredientMeasure.mass,
        );
        await expectLater(
          db.insert('restaurant_recipe_lines_v1', {
            'recipe_id': v1,
            'ingredient_id': salt,
            'quantity_micro': 1,
          }),
          throwsA(isA<DatabaseException>()),
        );
        await expectLater(
          db.update('restaurant_recipe_versions_v1', {'sealed': 0}),
          throwsA(isA<DatabaseException>()),
        );
        await move('100', 'opening', reason: IngredientMovementReason.opening);
        await move('-5', 'waste', reason: IngredientMovementReason.waste);
        expect(await db.query('products'), products);
        expect(await db.query('orders'), orders);
      },
    );
    test(
      'recipe validates product ingredients dimensions positivity and duplicates atomically',
      () async {
        final mass = IngredientRecipeLine(
          ingredientId: flour,
          quantity: grams('1'),
        );
        await expectLater(
          service.createRecipeVersion(9, [mass]),
          throwsStateError,
        );
        await expectLater(
          service.createRecipeVersion(1, [
            IngredientRecipeLine(ingredientId: 'missing', quantity: grams('1')),
          ]),
          throwsStateError,
        );
        await expectLater(
          service.createRecipeVersion(1, [mass, mass]),
          throwsArgumentError,
        );
        await expectLater(
          service.createRecipeVersion(1, [
            IngredientRecipeLine(ingredientId: flour, quantity: grams('0')),
          ]),
          throwsArgumentError,
        );
        await expectLater(
          service.createRecipeVersion(1, [
            IngredientRecipeLine(
              ingredientId: flour,
              quantity: IngredientQuantity.parse('1', IngredientUnit.litre),
            ),
          ]),
          throwsArgumentError,
        );
        expect(await db.query('restaurant_recipe_versions_v1'), isEmpty);
      },
    );
    test(
      'canonical idempotent replay does not change balance, collisions rejected',
      () async {
        final first = await move('1000', 'one');
        final replay = await service.recordMovement(
          ingredientId: flour,
          delta: IngredientQuantity.parse('1', IngredientUnit.kilogram),
          reason: IngredientMovementReason.adjustment,
          sourceReference: 'manual correction',
          idempotencyKey: 'one',
        );
        expect(replay.id, first.id);
        expect(await service.balanceMicroUnits(flour), 1000000000);
        await expectLater(move('1001', 'one'), throwsStateError);
        await expectLater(
          move('1000', 'one', reference: 'different'),
          throwsStateError,
        );
        await expectLater(
          move('1000', 'one', reason: IngredientMovementReason.opening),
          throwsStateError,
        );
        expect((await db.query('restaurant_ingredient_ledger_v1')).length, 1);
      },
    );
    test('concurrent duplicate requests record one movement', () async {
      final results = await Future.wait([
        move('10', 'concurrent'),
        move('10', 'concurrent'),
      ]);
      expect(results[0].id, results[1].id);
      expect(await service.balanceMicroUnits(flour), 10000000);
    });
    test(
      'movement reason, dimension, balance underflow and accumulation overflow reject atomically',
      () async {
        await expectLater(
          move(
            '-1',
            'negative-opening',
            reason: IngredientMovementReason.opening,
          ),
          throwsArgumentError,
        );
        await expectLater(
          move('1', 'positive-waste', reason: IngredientMovementReason.waste),
          throwsArgumentError,
        );
        await expectLater(move('0', 'zero'), throwsArgumentError);
        await expectLater(move('-1', 'underflow'), throwsStateError);
        await expectLater(
          service.recordMovement(
            ingredientId: flour,
            delta: IngredientQuantity.parse('1', IngredientUnit.millilitre),
            reason: IngredientMovementReason.adjustment,
            sourceReference: 'manual',
            idempotencyKey: 'wrong-unit',
          ),
          throwsArgumentError,
        );
        await move('9000000000', 'max');
        await expectLater(move('0.000001', 'overflow'), throwsRangeError);
        expect(
          await service.balanceMicroUnits(flour),
          IngredientQuantity.maxMicroUnits,
        );
        expect((await db.query('restaurant_ingredient_ledger_v1')).length, 1);
      },
    );
    test(
      'reversal uses original movement once, never current recipe, and requires explicit restock approval',
      () async {
        await move('100', 'start');
        final depletion = await move('-10', 'correction');
        await expectLater(
          service.reverseMovement(
            originalEntryId: depletion.id,
            sourceReference: 'verified correction',
            idempotencyKey: 'reverse',
            restockApproved: false,
          ),
          throwsArgumentError,
        );
        final reversal = await service.reverseMovement(
          originalEntryId: depletion.id,
          sourceReference: 'verified correction',
          idempotencyKey: 'reverse',
          restockApproved: true,
        );
        final replay = await service.reverseMovement(
          originalEntryId: depletion.id,
          sourceReference: 'verified correction',
          idempotencyKey: 'reverse',
          restockApproved: true,
        );
        expect(replay.id, reversal.id);
        expect(await service.balanceMicroUnits(flour), 100000000);
        await expectLater(
          service.reverseMovement(
            originalEntryId: depletion.id,
            sourceReference: 'again',
            idempotencyKey: 'reverse2',
            restockApproved: true,
          ),
          throwsA(isA<DatabaseException>()),
        );
        await expectLater(
          service.reverseMovement(
            originalEntryId: reversal.id,
            sourceReference: 'chain',
            idempotencyKey: 'chain',
            restockApproved: true,
          ),
          throwsArgumentError,
        );
        final waste = await move(
          '-1',
          'waste',
          reason: IngredientMovementReason.waste,
        );
        await expectLater(
          service.reverseMovement(
            originalEntryId: waste.id,
            sourceReference: 'unsafe return',
            idempotencyKey: 'waste-return',
            restockApproved: true,
          ),
          throwsArgumentError,
        );
        expect(await service.balanceMicroUnits(flour), 99000000);
      },
    );
    test(
      'failed ledger insertion rolls back balance and history is immutable',
      () async {
        await db.execute(
          "CREATE TRIGGER reject_ingredient_move BEFORE INSERT ON restaurant_ingredient_ledger_v1 BEGIN SELECT RAISE(ABORT, 'simulated disk failure'); END",
        );
        await expectLater(
          move('1', 'failed'),
          throwsA(isA<DatabaseException>()),
        );
        expect(await service.balanceMicroUnits(flour), 0);
        expect(await db.query('restaurant_ingredient_ledger_v1'), isEmpty);
        await db.execute('DROP TRIGGER reject_ingredient_move');
        await move('1', 'ok');
        await expectLater(
          db.update('restaurant_ingredient_ledger_v1', {'delta_micro': 2}),
          throwsA(isA<DatabaseException>()),
        );
        await expectLater(
          db.delete('restaurant_ingredient_ledger_v1'),
          throwsA(isA<DatabaseException>()),
        );
      },
    );
  });
}
