import '../models/entities.dart';
import '../models/restaurant_ingredient.dart';
import 'dart:convert';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

enum OrderStockSource { recipe, finished, untracked }

class OrderStockSelection {
  const OrderStockSelection(this.source, {this.recipeVersionId});
  final OrderStockSource source;
  final String? recipeVersionId;
  void validate() {
    if ((source == OrderStockSource.recipe) != (recipeVersionId != null) ||
        recipeVersionId != null &&
            (recipeVersionId!.trim().isEmpty ||
                recipeVersionId!.length > 200 ||
                recipeVersionId!.contains('\u0000'))) {
      throw ArgumentError('Explicit stock source/recipe mismatch');
    }
  }

  List<Object?> manifest(int productId) => [
    productId,
    source.name,
    recipeVersionId,
  ];
}

/// Original per-line accounting provenance, not a mutable product setting.
abstract final class OrderStockProvenance {
  /// Read-only known-shortage preflight; callers must repeat within sale txn.
  static Future<Map<int, int>> validateFinishedBalances(
    DatabaseExecutor tx,
    List<CartItem> items,
    Map<int, OrderStockSelection> sources,
  ) async {
    final balances = <int, int>{};
    final required = <int, BigInt>{};
    for (final item in items) {
      if (sources[item.product.id]!.source == OrderStockSource.finished) {
        final quantity =
            IngredientQuantity.parse(
              item.qty.toString(),
              IngredientUnit.count,
            ).microUnits;
        required[item.product.id] =
            (required[item.product.id] ?? BigInt.zero) + BigInt.from(quantity);
      }
    }
    for (final productId in sources.keys) {
      final products = await tx.query(
        'products',
        columns: ['stock_qty'],
        where: 'id=?',
        whereArgs: [productId],
      );
      if (products.length != 1) {
        throw StateError('MANAGED_STOCK_PRODUCT_MISSING');
      }
      if (required.containsKey(productId)) {
        final stock = products.single['stock_qty'];
        if (stock is! num || !stock.isFinite || stock < 0) {
          throw StateError('MANAGED_STOCK_INVALID_BALANCE');
        }
        final available =
            IngredientQuantity.parse(
              stock.toString(),
              IngredientUnit.count,
            ).microUnits;
        balances[productId] = available;
        if (BigInt.from(available) < required[productId]!) {
          throw StateError('MANAGED_STOCK_INSUFFICIENT');
        }
      }
    }
    return balances;
  }

  static Future<void> ensureSchema(DatabaseExecutor db) async {
    await db.execute(
      '''CREATE TABLE IF NOT EXISTS order_stock_batches_v1(
      order_id INTEGER PRIMARY KEY, manifest TEXT NOT NULL, sealed INTEGER NOT NULL DEFAULT 0 CHECK(sealed IN (0,1)))''',
    );
    await db.execute(
      '''CREATE TABLE IF NOT EXISTS order_stock_lines_v1(
      item_id INTEGER PRIMARY KEY, order_id INTEGER NOT NULL, product_id INTEGER NOT NULL,
      quantity REAL NOT NULL CHECK(quantity>0), source TEXT NOT NULL CHECK(source IN ('recipe','finished','untracked')),
      recipe_version_id TEXT, CHECK((source='recipe' AND recipe_version_id IS NOT NULL) OR (source!='recipe' AND recipe_version_id IS NULL)))''',
    );
    for (final table in ['order_stock_batches_v1', 'order_stock_lines_v1']) {
      await db.execute(
        "CREATE TRIGGER IF NOT EXISTS ${table}_delete BEFORE DELETE ON $table BEGIN SELECT RAISE(ABORT,'Immutable stock provenance'); END",
      );
      if (table == 'order_stock_lines_v1') {
        await db.execute(
          "CREATE TRIGGER IF NOT EXISTS ${table}_update BEFORE UPDATE ON $table BEGIN SELECT RAISE(ABORT,'Immutable stock provenance'); END",
        );
      }
    }
    await db.execute(
      "CREATE TRIGGER IF NOT EXISTS order_stock_seal_v1 BEFORE UPDATE ON order_stock_batches_v1 WHEN NOT (OLD.sealed=0 AND NEW.sealed=1 AND NEW.order_id=OLD.order_id AND NEW.manifest=OLD.manifest) BEGIN SELECT RAISE(ABORT,'Immutable stock provenance'); END",
    );
    await db.execute(
      "CREATE TRIGGER IF NOT EXISTS order_stock_append_v1 BEFORE INSERT ON order_stock_lines_v1 WHEN COALESCE((SELECT sealed FROM order_stock_batches_v1 WHERE order_id=NEW.order_id),1)!=0 BEGIN SELECT RAISE(ABORT,'Stock provenance sealed'); END",
    );
  }

  static String _manifest(List<Map<String, Object?>> lines) => jsonEncode([
    for (final l in lines)
      [
        l['item_id'],
        l['product_id'],
        (l['quantity'] as num).toDouble(),
        l['source'],
        l['recipe_version_id'],
      ],
  ]);
  static Future<void> record(
    Transaction tx, {
    required int orderId,
    required Map<int, OrderStockSelection> sources,
  }) async {
    final items = await tx.query(
      'order_items',
      where: 'order_id=?',
      whereArgs: [orderId],
      orderBy: 'id',
    );
    if (items.isEmpty ||
        items.any((i) => !sources.containsKey(i['product_id'])) ||
        sources.keys.any((id) => !items.any((i) => i['product_id'] == id))) {
      throw StateError('Incomplete stock provenance');
    }
    final lines = <Map<String, Object?>>[];
    for (final i in items) {
      final selection = sources[i['product_id']]!;
      selection.validate();
      lines.add({
        'item_id': i['id'],
        'order_id': orderId,
        'product_id': i['product_id'],
        'quantity': i['qty'],
        'source': selection.source.name,
        'recipe_version_id': selection.recipeVersionId,
      });
    }
    await tx.insert('order_stock_batches_v1', {
      'order_id': orderId,
      'manifest': _manifest(lines),
      'sealed': 0,
    });
    for (final line in lines) {
      await tx.insert('order_stock_lines_v1', line);
    }
    await tx.update(
      'order_stock_batches_v1',
      {'sealed': 1},
      where: 'order_id=?',
      whereArgs: [orderId],
    );
  }

  /// Null ONLY for untouched historical orders. Incomplete managed data rejects.
  static Future<OrderStockSource?> sourceForReturn(
    DatabaseExecutor tx, {
    required int orderId,
    required int itemId,
  }) async {
    final requestTable = await tx.rawQuery(
      "SELECT name FROM sqlite_master WHERE name='restaurant_sale_requests_v1'",
    );
    bool managed = false;
    if (requestTable.isNotEmpty) {
      final requests = await tx.query(
        'restaurant_sale_requests_v1',
        columns: ['manifest'],
        where: 'order_id=?',
        whereArgs: [orderId],
      );
      if (requests.isNotEmpty) {
        final manifest =
            jsonDecode(requests.single['manifest'] as String) as Map;
        managed = manifest.containsKey('stockSources');
      }
    }
    final tables = await tx.rawQuery(
      "SELECT name FROM sqlite_master WHERE name IN ('order_stock_batches_v1','order_stock_lines_v1')",
    );
    if (tables.isEmpty) {
      if (managed) {
        throw StateError('Managed stock provenance missing');
      }
      return null;
    }
    if (tables.length != 2) {
      throw StateError('Incomplete stock schema');
    }
    final batch = await tx.query(
      'order_stock_batches_v1',
      where: 'order_id=?',
      whereArgs: [orderId],
    );
    final lines = await tx.query(
      'order_stock_lines_v1',
      where: 'order_id=?',
      whereArgs: [orderId],
      orderBy: 'item_id',
    );
    if (batch.isEmpty) {
      if (managed) {
        throw StateError('Managed stock batch missing');
      }
      if (lines.isNotEmpty) {
        throw StateError('Orphan stock provenance');
      }
      return null;
    }
    if (batch.single['sealed'] != 1 ||
        batch.single['manifest'] != _manifest(lines)) {
      throw StateError('Corrupt stock provenance');
    }
    final items = await tx.query(
      'order_items',
      where: 'order_id=?',
      whereArgs: [orderId],
      orderBy: 'id',
    );
    if (items.length != lines.length || items.isEmpty) {
      throw StateError('Incomplete managed stock lines');
    }
    for (var i = 0; i < items.length; i++) {
      if (items[i]['id'] != lines[i]['item_id'] ||
          items[i]['product_id'] != lines[i]['product_id'] ||
          (items[i]['qty'] as num).toDouble() !=
              (lines[i]['quantity'] as num).toDouble()) {
        throw StateError('Stock provenance no longer matches sale');
      }
    }
    final line = lines.where((l) => l['item_id'] == itemId).single;
    return OrderStockSource.values.byName(line['source'] as String);
  }
}
