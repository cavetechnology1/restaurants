import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/services/ingredient_checkout_mode.dart';
import 'package:cave_restaurants/features/restaurant/ingredient_cashier_bridge.dart';

void main() {
  late Database db;
  setUp(() async {
    sqfliteFfiInit();
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
  });
  tearDown(() async => db.close());
  test(
    'empty discovery creates no schemas, legacy pending is detected',
    () async {
      final mode = IngredientCheckoutMode(db);
      expect(await mode.hasUnresolved(), false);
      expect(
        await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'"),
        isEmpty,
      );
      await db.execute(
        'CREATE TABLE ingredient_checkout_attempts_v1(request_key TEXT,order_id INTEGER)',
      );
      await db.insert('ingredient_checkout_attempts_v1', {
        'request_key': 'old',
        'order_id': null,
      });
      expect(await mode.hasUnresolved(), true);
    },
  );
  test(
    'mode intent permissions and unresolved barrier preserve intent',
    () async {
      await db.execute(
        'CREATE TABLE users(id INTEGER,role TEXT,is_active INTEGER)',
      );
      await db.execute(
        'CREATE TABLE app_settings(key TEXT PRIMARY KEY,value TEXT)',
      );
      await db.insert('users', {'id': 1, 'role': 'owner', 'is_active': 1});
      final mode = IngredientCheckoutMode(db);
      await mode.setRequested(actorId: 1, enabled: true);
      expect(await mode.requested(), true);
      await db.execute(
        'CREATE TABLE ingredient_payment_journal_v1(request_key TEXT,terminal_kind TEXT)',
      );
      await db.insert('ingredient_payment_journal_v1', {
        'request_key': 'pending',
      });
      await expectLater(
        mode.setRequested(actorId: 1, enabled: false),
        throwsStateError,
      );
      expect(await mode.requested(), true);
      await db.update('users', {'is_active': 0});
      await expectLater(
        mode.setRequested(actorId: 1, enabled: false),
        throwsStateError,
      );
    },
  );
  test(
    'capability off cannot activate requested mode, future loading blocks',
    () {
      final off = ProviderContainer(
        overrides: [
          ingredientCashierRequestedProvider.overrideWith((ref) async => true),
        ],
      );
      expect(off.read(ingredientCashierEnabledProvider), false);
      expect(off.read(ingredientCashierModeReadyProvider), true);
      off.dispose();
      final future = ProviderContainer(
        overrides: [
          ingredientCashierCapabilityProvider.overrideWithValue(true),
          ingredientCashierRequestedProvider.overrideWith((ref) async => true),
        ],
      );
      expect(future.read(ingredientCashierModeReadyProvider), false);
      expect(future.read(ingredientCashierEnabledProvider), false);
      future.dispose();
    },
  );
}
