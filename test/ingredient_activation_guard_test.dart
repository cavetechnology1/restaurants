import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/services/ingredient_checkout_mode.dart';
import 'package:cave_restaurants/features/restaurant/ingredient_cashier_bridge.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/models/restaurant_ingredient.dart';
import 'package:cave_restaurants/main.dart' as production;

void main() {
  test(
    'only both explicit QA flags expose capability; ordinary main rejects either before init',
    () async {
      const restart = bool.fromEnvironment('CAVE_NATIVE_INGREDIENT_RESTART_QA');
      const activation = bool.fromEnvironment('CAVE_QA_INGREDIENT_ACTIVATION');
      expect(
        RestaurantIngredientsCapability.automaticConsumptionEnabled,
        restart && activation,
      );
      if (restart || activation) {
        await expectLater(production.main(), throwsStateError);
      }
    },
  );
  test(
    'real saved ON preference cannot bypass shipping or single-flag capability',
    () async {
      sqfliteFfiInit();
      final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      try {
        await db.execute(
          'CREATE TABLE users(id INTEGER,role TEXT,is_active INTEGER)',
        );
        await db.execute(
          'CREATE TABLE app_settings(key TEXT PRIMARY KEY,value TEXT)',
        );
        await db.insert('users', {'id': 1, 'role': 'owner', 'is_active': 1});
        final mode = IngredientCheckoutMode(db);
        await mode.setRequested(actorId: 1, enabled: true);
        final container = ProviderContainer(
          overrides: [
            ingredientCashierRequestedProvider.overrideWith(
              (ref) => mode.requested(),
            ),
          ],
        );
        try {
          expect(
            await container.read(ingredientCashierRequestedProvider.future),
            true,
          );
          expect(
            container.read(ingredientCashierEnabledProvider),
            RestaurantIngredientsCapability.automaticConsumptionEnabled,
          );
        } finally {
          container.dispose();
        }
      } finally {
        await db.close();
      }
    },
  );
}
