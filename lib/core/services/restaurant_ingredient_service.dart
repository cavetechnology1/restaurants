import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uuid/uuid.dart';
import 'package:cave_restaurants/core/models/restaurant_ingredient.dart';

/// Local-only foundation with explicitly supplied database. Manual inventory UI
/// uses this service; automatic sales and returns remain disabled in normal use.
/// Tables are created only when an authorized caller uses this service.
class RestaurantIngredientService {
  RestaurantIngredientService(this.database);
  final Database database;
  static const _uuid = Uuid();

  Future<void> ensureSchema() async {
    await database.transaction((txn) async {
      await txn.execute(
        '''CREATE TABLE IF NOT EXISTS restaurant_ingredients_v1 (
        id TEXT PRIMARY KEY, name TEXT NOT NULL,
        base_unit TEXT NOT NULL CHECK(base_unit IN ('g','ml','count')),
        balance_micro INTEGER NOT NULL DEFAULT 0 CHECK(balance_micro >= 0 AND balance_micro <= 9000000000000000)
      )''',
      );
      await txn.execute(
        '''CREATE TABLE IF NOT EXISTS restaurant_recipe_versions_v1 (
        id TEXT PRIMARY KEY, product_id INTEGER NOT NULL, version INTEGER NOT NULL,
        created_at TEXT NOT NULL, sealed INTEGER NOT NULL DEFAULT 0 CHECK(sealed IN (0,1)), UNIQUE(product_id, version),
        FOREIGN KEY(product_id) REFERENCES products(id)
      )''',
      );
      await txn.execute(
        '''CREATE TABLE IF NOT EXISTS restaurant_recipe_lines_v1 (
        recipe_id TEXT NOT NULL, ingredient_id TEXT NOT NULL,
        quantity_micro INTEGER NOT NULL CHECK(quantity_micro > 0 AND quantity_micro <= 9000000000000000),
        PRIMARY KEY(recipe_id, ingredient_id),
        FOREIGN KEY(recipe_id) REFERENCES restaurant_recipe_versions_v1(id),
        FOREIGN KEY(ingredient_id) REFERENCES restaurant_ingredients_v1(id)
      )''',
      );
      await txn.execute(
        '''CREATE TABLE IF NOT EXISTS restaurant_ingredient_ledger_v1 (
        id TEXT PRIMARY KEY, ingredient_id TEXT NOT NULL,
        delta_micro INTEGER NOT NULL CHECK(delta_micro != 0 AND delta_micro >= -9000000000000000 AND delta_micro <= 9000000000000000),
        reason TEXT NOT NULL CHECK(reason IN ('opening','adjustment','waste','reversal')),
        source_reference TEXT NOT NULL, idempotency_key TEXT NOT NULL UNIQUE,
        reverses_entry_id TEXT UNIQUE, created_at TEXT NOT NULL,
        FOREIGN KEY(ingredient_id) REFERENCES restaurant_ingredients_v1(id),
        FOREIGN KEY(reverses_entry_id) REFERENCES restaurant_ingredient_ledger_v1(id)
      )''',
      );
      for (final table in [
        'restaurant_recipe_versions_v1',
        'restaurant_recipe_lines_v1',
        'restaurant_ingredient_ledger_v1',
      ]) {
        for (final action in ['UPDATE', 'DELETE']) {
          if (table == 'restaurant_recipe_versions_v1' && action == 'UPDATE') {
            continue;
          }
          await txn.execute(
            "CREATE TRIGGER IF NOT EXISTS ${table}_${action.toLowerCase()}_immutable BEFORE $action ON $table BEGIN SELECT RAISE(ABORT, 'Immutable ingredient history'); END",
          );
        }
      }
      await txn.execute(
        "CREATE TRIGGER IF NOT EXISTS restaurant_recipe_seal_v1 BEFORE UPDATE ON restaurant_recipe_versions_v1 WHEN NOT (OLD.sealed = 0 AND NEW.sealed = 1 AND NEW.id = OLD.id AND NEW.product_id = OLD.product_id AND NEW.version = OLD.version AND NEW.created_at = OLD.created_at) BEGIN SELECT RAISE(ABORT, 'Immutable recipe version'); END",
      );
      await txn.execute(
        "CREATE TRIGGER IF NOT EXISTS restaurant_recipe_insert_sealed_v1 BEFORE INSERT ON restaurant_recipe_lines_v1 WHEN (SELECT sealed FROM restaurant_recipe_versions_v1 WHERE id = NEW.recipe_id) != 0 BEGIN SELECT RAISE(ABORT, 'Recipe version already sealed'); END",
      );
    });
  }

  String _text(String value, String field, {int limit = 200}) {
    if (value.trim().isEmpty ||
        value.length > limit ||
        value.contains('\u0000')) {
      throw ArgumentError('Invalid $field');
    }
    return value;
  }

  Future<String> createIngredient(
    String name,
    IngredientMeasure measure,
  ) async {
    _text(name, 'ingredient name');
    await ensureSchema();
    final id = _uuid.v4();
    await database.insert('restaurant_ingredients_v1', {
      'id': id,
      'name': name,
      'base_unit': measure.baseUnit,
    });
    return id;
  }

  Future<Map<String, Object?>> _ingredient(
    DatabaseExecutor txn,
    String id,
  ) async {
    final rows = await txn.query(
      'restaurant_ingredients_v1',
      where: 'id = ?',
      whereArgs: [id],
    );
    if (rows.isEmpty) throw StateError('Unknown ingredient');
    return rows.single;
  }

  Future<int> balanceMicroUnits(String ingredientId) async {
    await ensureSchema();
    return (await _ingredient(database, ingredientId))['balance_micro'] as int;
  }

  /// Every edit creates another immutable recipe version. No version update or
  /// delete API exists; quantities are per one sold unit of the local product.
  Future<String> createRecipeVersion(
    int productId,
    List<IngredientRecipeLine> lines,
  ) async {
    if (productId <= 0 || lines.isEmpty) {
      throw ArgumentError('Recipe needs a local product and ingredients');
    }
    final snapshot = List<IngredientRecipeLine>.unmodifiable(lines);
    if (snapshot.map((e) => e.ingredientId).toSet().length != snapshot.length) {
      throw ArgumentError('Duplicate ingredient in recipe');
    }
    for (final line in snapshot) {
      if (line.quantity.microUnits <= 0) {
        throw ArgumentError('Recipe quantities must be positive');
      }
    }
    await ensureSchema();
    return database.transaction((txn) async {
      if ((await txn.query(
        'products',
        columns: ['id'],
        where: 'id = ?',
        whereArgs: [productId],
      )).isEmpty) {
        throw StateError('Unknown local product');
      }
      for (final line in snapshot) {
        final ingredient = await _ingredient(txn, line.ingredientId);
        if (ingredient['base_unit'] != line.quantity.measure.baseUnit) {
          throw ArgumentError('Recipe unit dimension mismatch');
        }
      }
      final previous = await txn.rawQuery(
        'SELECT MAX(version) AS version FROM restaurant_recipe_versions_v1 WHERE product_id = ?',
        [productId],
      );
      final version = (previous.single['version'] as int? ?? 0) + 1;
      final id = _uuid.v4();
      await txn.insert('restaurant_recipe_versions_v1', {
        'id': id,
        'product_id': productId,
        'version': version,
        'created_at': DateTime.now().toUtc().toIso8601String(),
      });
      for (final line in snapshot) {
        await txn.insert('restaurant_recipe_lines_v1', {
          'recipe_id': id,
          'ingredient_id': line.ingredientId,
          'quantity_micro': line.quantity.microUnits,
        });
      }
      await txn.update(
        'restaurant_recipe_versions_v1',
        {'sealed': 1},
        where: 'id = ?',
        whereArgs: [id],
      );
      return id;
    });
  }

  Future<IngredientLedgerEntry> recordMovement({
    required String ingredientId,
    required IngredientQuantity delta,
    required IngredientMovementReason reason,
    required String sourceReference,
    required String idempotencyKey,
  }) async {
    if (reason == IngredientMovementReason.reversal) {
      throw ArgumentError('Use reverseMovement with the original entry');
    }
    _validateDirection(delta.microUnits, reason);
    _text(sourceReference, 'source reference');
    _text(idempotencyKey, 'idempotency key');
    await ensureSchema();
    return database.transaction(
      (txn) => _record(
        txn,
        ingredientId: ingredientId,
        delta: delta,
        reason: reason,
        sourceReference: sourceReference,
        idempotencyKey: idempotencyKey,
      ),
    );
  }

  void _validateDirection(int delta, IngredientMovementReason reason) {
    if (delta == 0) throw ArgumentError('Movement must be nonzero');
    if ((reason == IngredientMovementReason.opening) && delta < 0) {
      throw ArgumentError('Reason requires positive quantity');
    }
    if (reason == IngredientMovementReason.waste && delta > 0) {
      throw ArgumentError('Waste requires negative quantity');
    }
  }

  Future<IngredientLedgerEntry> _record(
    Transaction txn, {
    required String ingredientId,
    required IngredientQuantity delta,
    required IngredientMovementReason reason,
    required String sourceReference,
    required String idempotencyKey,
    String? reversesEntryId,
  }) async {
    final ingredient = await _ingredient(txn, ingredientId);
    if (ingredient['base_unit'] != delta.measure.baseUnit) {
      throw ArgumentError('Movement unit dimension mismatch');
    }
    final existing = await txn.query(
      'restaurant_ingredient_ledger_v1',
      where: 'idempotency_key = ?',
      whereArgs: [idempotencyKey],
    );
    if (existing.isNotEmpty) {
      final old = IngredientLedgerEntry.fromMap(existing.single);
      if (old.ingredientId != ingredientId ||
          old.deltaMicroUnits != delta.microUnits ||
          old.reason != reason ||
          old.sourceReference != sourceReference ||
          old.reversesEntryId != reversesEntryId) {
        throw StateError('Idempotency key collision');
      }
      return old;
    }
    final balance = IngredientQuantity.bounded(
      BigInt.from(ingredient['balance_micro'] as int) +
          BigInt.from(delta.microUnits),
    );
    if (balance < 0) throw StateError('Insufficient ingredient balance');
    final entry = {
      'id': _uuid.v4(),
      'ingredient_id': ingredientId,
      'delta_micro': delta.microUnits,
      'reason': reason.name,
      'source_reference': sourceReference,
      'idempotency_key': idempotencyKey,
      'reverses_entry_id': reversesEntryId,
      'created_at': DateTime.now().toUtc().toIso8601String(),
    };
    await txn.insert('restaurant_ingredient_ledger_v1', entry);
    await txn.update(
      'restaurant_ingredients_v1',
      {'balance_micro': balance},
      where: 'id = ?',
      whereArgs: [ingredientId],
    );
    return IngredientLedgerEntry.fromMap(entry);
  }

  /// Explicit reversal of one historical movement, never recalculated from a
  /// current recipe. Positive reversals require a caller's restock approval;
  /// this is not an automatic return/restock policy or permission system.
  Future<IngredientLedgerEntry> reverseMovement({
    required String originalEntryId,
    required String sourceReference,
    required String idempotencyKey,
    required bool restockApproved,
  }) async {
    _text(sourceReference, 'source reference');
    _text(idempotencyKey, 'idempotency key');
    await ensureSchema();
    return database.transaction((txn) async {
      final rows = await txn.query(
        'restaurant_ingredient_ledger_v1',
        where: 'id = ?',
        whereArgs: [originalEntryId],
      );
      if (rows.isEmpty) throw StateError('Unknown original movement');
      final original = IngredientLedgerEntry.fromMap(rows.single);
      if (original.reason == IngredientMovementReason.waste) {
        throw ArgumentError('Waste restocking is not enabled');
      }
      if (original.reason == IngredientMovementReason.reversal) {
        throw ArgumentError('Cannot reverse a reversal');
      }
      final delta = -original.deltaMicroUnits;
      if (delta > 0 && !restockApproved) {
        throw ArgumentError('Explicit restock approval required');
      }
      final ingredient = await _ingredient(txn, original.ingredientId);
      final measure = IngredientMeasure.values.singleWhere(
        (m) => m.baseUnit == ingredient['base_unit'],
      );
      return _record(
        txn,
        ingredientId: original.ingredientId,
        delta: IngredientQuantity.fromMicroUnits(measure, delta),
        reason: IngredientMovementReason.reversal,
        sourceReference: sourceReference,
        idempotencyKey: idempotencyKey,
        reversesEntryId: original.id,
      );
    });
  }
}
