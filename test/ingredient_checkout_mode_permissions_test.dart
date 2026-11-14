import 'package:cave_restaurants/core/services/ingredient_checkout_mode.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  late Database db;
  late IngredientCheckoutMode mode;
  setUp(() async {
    sqfliteFfiInit();
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    mode = IngredientCheckoutMode(db);
    await db.execute(
      'CREATE TABLE users(id INTEGER PRIMARY KEY, role TEXT, is_active INTEGER)',
    );
    await db.execute(
      'CREATE TABLE app_settings(key TEXT PRIMARY KEY, value TEXT)',
    );
    for (final row in [
      {'id': 1, 'role': 'owner', 'is_active': 1},
      {'id': 2, 'role': 'manager', 'is_active': 1},
      {'id': 3, 'role': 'cashier', 'is_active': 1},
      {'id': 4, 'role': 'owner', 'is_active': 0},
    ]) {
      await db.insert('users', row);
    }
  });
  tearDown(() => db.close());

  test(
    'mode intent permits active manager but denies cashier inactive and missing actors',
    () async {
      expect(await mode.requested(), false);
      for (final id in [3, 4, 999]) {
        await expectLater(
          mode.setRequested(actorId: id, enabled: true),
          throwsStateError,
        );
      }
      await mode.setRequested(actorId: 2, enabled: true);
      expect(await mode.requested(), true);
      await mode.setRequested(actorId: 1, enabled: false);
      expect(await mode.requested(), false);
    },
  );

  test(
    'malformed existing mode must fail closed rather than disable ingredient handling',
    () async {
      for (final value in ['true', '', '2', null]) {
        await db.insert('app_settings', {
          'key': 'ingredient_checkout_requested_v1',
          'value': value,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        await expectLater(mode.requested(), throwsStateError);
      }
    },
  );

  test(
    'pending journal rejects both mode changes without exposing or clearing payload',
    () async {
      await mode.setRequested(actorId: 1, enabled: true);
      await db.execute(
        'CREATE TABLE ingredient_payment_journal_v1(request_key TEXT, terminal_kind TEXT, final_payload TEXT)',
      );
      await db.insert('ingredient_payment_journal_v1', {
        'request_key': 'other-key',
        'terminal_kind': null,
        'final_payload': 'other-private-payload',
      });
      expect(await mode.hasUnresolved(), true);
      for (final enabled in [false, true]) {
        await expectLater(
          mode.setRequested(actorId: 1, enabled: enabled),
          throwsStateError,
        );
      }
      expect(await mode.requested(), true);
      expect(
        (await db.query(
          'ingredient_payment_journal_v1',
        )).single['final_payload'],
        'other-private-payload',
      );
      await db.update('ingredient_payment_journal_v1', {
        'terminal_kind': 'reviewed',
      });
      expect(await mode.hasUnresolved(), false);
    },
  );

  test('legacy abandoned and settled attempts are not unresolved', () async {
    await db.execute(
      'CREATE TABLE ingredient_checkout_attempts_v1(request_key TEXT, order_id INTEGER, abandoned_at TEXT)',
    );
    await db.insert('ingredient_checkout_attempts_v1', {
      'request_key': 'settled',
      'order_id': 5,
    });
    await db.insert('ingredient_checkout_attempts_v1', {
      'request_key': 'cancelled',
      'abandoned_at': 'audited',
    });
    expect(await mode.hasUnresolved(), false);
    await db.insert('ingredient_checkout_attempts_v1', {
      'request_key': 'pending',
    });
    expect(await mode.hasUnresolved(), true);
  });
}
