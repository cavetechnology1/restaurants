import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/models/restaurant_ingredient.dart';
import 'package:cave_restaurants/core/services/restaurant_ingredient_service.dart';
import 'package:cave_restaurants/features/restaurant/ingredient_inventory_provider.dart';

void main() {
  test(
    'local adapter persists exact inventory recipe details and operator history',
    () async {
      sqfliteFfiInit();
      final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      addTearDown(db.close);
      await db.execute('PRAGMA foreign_keys=ON');
      await db.execute(
        'CREATE TABLE products(id INTEGER PRIMARY KEY,name TEXT,stock INTEGER)',
      );
      await db.insert('products', {'id': 1, 'name': 'Bread', 'stock': 8});
      final repo = IngredientInventoryRepository(
        RestaurantIngredientService(db),
      );
      await repo.create('Flour', IngredientMeasure.mass);
      final id = (await repo.load()).ingredients.single['id'] as String;
      await repo.movement(
        id,
        IngredientQuantity.parse('1.234567', IngredientUnit.kilogram),
        IngredientMovementReason.opening,
        'operator:1; counted',
        'open',
      );
      await expectLater(
        repo.movement(
          id,
          IngredientQuantity.parse('1', IngredientUnit.gram),
          IngredientMovementReason.waste,
          'operator:1; waste',
          'bad',
        ),
        throwsArgumentError,
      );
      await repo.recipe(1, [
        IngredientRecipeLine(
          ingredientId: id,
          quantity: IngredientQuantity.parse('25.123456', IngredientUnit.gram),
        ),
      ]);
      final data = await repo.load();
      expect(data.ingredients.single['balance_micro'], 1234567000);
      expect(data.lines.single['quantity_micro'], 25123456);
      expect(data.recipes.single['sealed'], 1);
      expect(data.movements.single['source_reference'], 'operator:1; counted');
      expect((await db.query('products')).single['stock'], 8);
    },
  );
}
