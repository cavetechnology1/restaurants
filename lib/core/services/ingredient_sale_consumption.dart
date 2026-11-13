import 'dart:convert';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import '../models/restaurant_ingredient.dart';

class IngredientSaleLine {
  const IngredientSaleLine({
    required this.lineId,
    required this.productId,
    required this.recipeVersionId,
    required this.soldQuantityMicro,
  });
  final String lineId;
  final int productId;
  final String recipeVersionId;
  final int soldQuantityMicro;
}

/// Trusted internal adapter, not a public order validation API. Caller derives
/// line IDs, products, and quantities from its inserted order items, and must
/// initialize schema before entering the sale transaction.
/// Inactive transaction-only component. Caller MUST propagate failures out of
/// the outer sale transaction. Does not choose recipes, write money/product
/// stock, enable consumption, or restore ingredients on a customer return.
class IngredientSaleConsumption {
  static void _id(String id) {
    if (id.trim().isEmpty || id.length > 200 || id.contains('\u0000')) {
      throw ArgumentError('Invalid ingredient sale identity');
    }
  }

  Future<void> ensureSchema(DatabaseExecutor txn) async {
    await txn.execute(
      '''CREATE TABLE IF NOT EXISTS ingredient_sale_batches_v1 (
      order_id INTEGER PRIMARY KEY REFERENCES orders(id),
      manifest TEXT NOT NULL, sealed INTEGER NOT NULL DEFAULT 0 CHECK(sealed IN (0,1)))''',
    );
    await txn.execute(
      '''CREATE TABLE IF NOT EXISTS ingredient_sale_consumption_v1 (
      order_id INTEGER NOT NULL REFERENCES ingredient_sale_batches_v1(order_id),
      line_id TEXT NOT NULL, product_id INTEGER NOT NULL REFERENCES products(id),
      recipe_id TEXT NOT NULL REFERENCES restaurant_recipe_versions_v1(id),
      ingredient_id TEXT NOT NULL REFERENCES restaurant_ingredients_v1(id),
      base_unit TEXT NOT NULL CHECK(base_unit IN ('g','ml','count')),
      recipe_quantity_micro INTEGER NOT NULL CHECK(recipe_quantity_micro > 0),
      sold_quantity_micro INTEGER NOT NULL CHECK(sold_quantity_micro > 0),
      consumed_micro INTEGER NOT NULL CHECK(consumed_micro > 0),
      PRIMARY KEY(order_id,line_id,ingredient_id))''',
    );
    for (final table in [
      'ingredient_sale_batches_v1',
      'ingredient_sale_consumption_v1',
    ]) {
      for (final action in ['UPDATE', 'DELETE']) {
        if (table == 'ingredient_sale_batches_v1' && action == 'UPDATE') {
          continue;
        }
        await txn.execute(
          "CREATE TRIGGER IF NOT EXISTS ${table}_${action.toLowerCase()} BEFORE $action ON $table BEGIN SELECT RAISE(ABORT,'Immutable ingredient sale'); END",
        );
      }
    }
    await txn.execute(
      "CREATE TRIGGER IF NOT EXISTS ingredient_sale_seal_v1 BEFORE UPDATE ON ingredient_sale_batches_v1 WHEN NOT (OLD.sealed=0 AND NEW.sealed=1 AND NEW.order_id=OLD.order_id AND NEW.manifest=OLD.manifest) BEGIN SELECT RAISE(ABORT,'Immutable ingredient sale'); END",
    );
    await txn.execute(
      "CREATE TRIGGER IF NOT EXISTS ingredient_sale_append_v1 BEFORE INSERT ON ingredient_sale_consumption_v1 WHEN COALESCE((SELECT sealed FROM ingredient_sale_batches_v1 WHERE order_id=NEW.order_id),1) != 0 BEGIN SELECT RAISE(ABORT,'Ingredient sale sealed'); END",
    );
  }

  Future<void> apply(
    Transaction txn, {
    required int orderId,
    required List<IngredientSaleLine> lines,
  }) async {
    if (orderId <= 0 || lines.isEmpty) {
      throw ArgumentError('Sale lines required');
    }
    final sorted = List<IngredientSaleLine>.of(lines)
      ..sort((a, b) => a.lineId.compareTo(b.lineId));
    final ids = <String>{};
    for (final line in sorted) {
      _id(line.lineId);
      _id(line.recipeVersionId);
      if (!ids.add(line.lineId) ||
          line.productId <= 0 ||
          line.soldQuantityMicro <= 0) {
        throw ArgumentError('Invalid or duplicate sale line');
      }
      IngredientQuantity.bounded(BigInt.from(line.soldQuantityMicro));
    }
    for (final line in sorted) {
      final itemId = int.tryParse(line.lineId);
      if (itemId == null || itemId <= 0 || itemId.toString() != line.lineId) {
        throw ArgumentError('Sale line must identify persisted order item');
      }
      final items = await txn.query(
        'order_items',
        where: 'id=? AND order_id=?',
        whereArgs: [itemId, orderId],
      );
      if (items.isEmpty || items.single['product_id'] != line.productId) {
        throw StateError('Ingredient line does not match order item');
      }
      final qty = items.single['qty'];
      if (qty is! num ||
          !qty.isFinite ||
          IngredientQuantity.parse(
                qty.toString(),
                IngredientUnit.count,
              ).microUnits !=
              line.soldQuantityMicro) {
        throw StateError('Ingredient quantity does not match order item');
      }
    }
    final manifest = jsonEncode(
      sorted
          .map(
            (l) => [
              l.lineId,
              l.productId,
              l.recipeVersionId,
              l.soldQuantityMicro,
            ],
          )
          .toList(),
    );
    final old = await txn.query(
      'ingredient_sale_batches_v1',
      where: 'order_id=?',
      whereArgs: [orderId],
    );
    if (old.isNotEmpty) {
      if (old.single['manifest'] != manifest || old.single['sealed'] != 1) {
        throw StateError('Ingredient sale replay conflict');
      }
      return;
    }
    // Validate existence even when the caller has disabled foreign keys.
    if ((await txn.query(
      'orders',
      columns: ['id'],
      where: 'id=?',
      whereArgs: [orderId],
    )).isEmpty) {
      throw StateError('Unknown sale');
    }
    final rows = <Map<String, Object?>>[];
    final totals = <String, BigInt>{};
    for (final line in sorted) {
      final recipe = await txn.query(
        'restaurant_recipe_versions_v1',
        where: 'id=?',
        whereArgs: [line.recipeVersionId],
      );
      if (recipe.isEmpty ||
          recipe.single['sealed'] != 1 ||
          recipe.single['product_id'] != line.productId) {
        throw StateError('Recipe does not match sale product');
      }
      final ingredients = await txn.rawQuery(
        '''SELECT l.ingredient_id,l.quantity_micro,i.base_unit FROM restaurant_recipe_lines_v1 l
        LEFT JOIN restaurant_ingredients_v1 i ON i.id=l.ingredient_id WHERE l.recipe_id=? ORDER BY l.ingredient_id''',
        [line.recipeVersionId],
      );
      if (ingredients.isEmpty) throw StateError('Recipe has no ingredients');
      for (final ingredient in ingredients) {
        if (ingredient['base_unit'] == null) {
          throw StateError('Recipe references missing ingredient');
        }
        final recipeQty = ingredient['quantity_micro'] as int;
        final product =
            BigInt.from(recipeQty) * BigInt.from(line.soldQuantityMicro);
        final scale = BigInt.from(IngredientQuantity.scale);
        if (product.remainder(scale) != BigInt.zero) {
          throw ArgumentError('Ingredient deduction needs sub-micro precision');
        }
        final consumed = IngredientQuantity.bounded(product ~/ scale);
        if (consumed <= 0) {
          throw ArgumentError('Ingredient deduction must be positive');
        }
        final id = ingredient['ingredient_id'] as String;
        totals[id] = (totals[id] ?? BigInt.zero) + BigInt.from(consumed);
        IngredientQuantity.bounded(totals[id]!);
        rows.add({
          'order_id': orderId,
          'line_id': line.lineId,
          'product_id': line.productId,
          'recipe_id': line.recipeVersionId,
          'ingredient_id': id,
          'base_unit': ingredient['base_unit'],
          'recipe_quantity_micro': recipeQty,
          'sold_quantity_micro': line.soldQuantityMicro,
          'consumed_micro': consumed,
        });
      }
    }
    final balances = <String, int>{};
    for (final entry in totals.entries) {
      final ingredient =
          (await txn.query(
            'restaurant_ingredients_v1',
            where: 'id=?',
            whereArgs: [entry.key],
          )).single;
      final remaining =
          BigInt.from(ingredient['balance_micro'] as int) - entry.value;
      if (remaining < BigInt.zero) {
        throw StateError('Insufficient ingredient balance');
      }
      balances[entry.key] = IngredientQuantity.bounded(remaining);
    }
    await txn.insert('ingredient_sale_batches_v1', {
      'order_id': orderId,
      'manifest': manifest,
    });
    for (final row in rows) {
      await txn.insert('ingredient_sale_consumption_v1', row);
    }
    for (final entry in balances.entries) {
      await txn.update(
        'restaurant_ingredients_v1',
        {'balance_micro': entry.value},
        where: 'id=?',
        whereArgs: [entry.key],
      );
    }
    await txn.update(
      'ingredient_sale_batches_v1',
      {'sealed': 1},
      where: 'order_id=?',
      whereArgs: [orderId],
    );
  }
}
