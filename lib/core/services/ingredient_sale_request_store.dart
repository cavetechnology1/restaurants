import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/models/entities.dart';

/// Dormant ingredient-mode replay protection, inside the existing sale txn.
abstract final class IngredientSaleRequestStore {
  static Future<void> ensureSchema(Database db) => db.transaction((txn) async {
    await txn.execute(
      '''CREATE TABLE IF NOT EXISTS restaurant_sale_requests_v1 (
      request_key TEXT PRIMARY KEY, manifest TEXT NOT NULL,
      order_id INTEGER NOT NULL UNIQUE, FOREIGN KEY(order_id) REFERENCES orders(id)
    )''',
    );
    for (final action in ['UPDATE', 'DELETE']) {
      await txn.execute(
        "CREATE TRIGGER IF NOT EXISTS restaurant_sale_requests_${action.toLowerCase()}_immutable BEFORE $action ON restaurant_sale_requests_v1 BEGIN SELECT RAISE(ABORT, 'Immutable sale request'); END",
      );
    }
  });

  static Future<OrderEntity?> replay(
    Transaction txn,
    String key,
    String manifest,
  ) async {
    final rows = await txn.query(
      'restaurant_sale_requests_v1',
      where: 'request_key = ?',
      whereArgs: [key],
    );
    if (rows.isEmpty) return null;
    if (rows.single['manifest'] != manifest) {
      throw StateError('INGREDIENT_SALE_REQUEST_CONFLICT');
    }
    final orders = await txn.query(
      'orders',
      where: 'id = ?',
      whereArgs: [rows.single['order_id']],
    );
    if (orders.length != 1) throw StateError('INGREDIENT_SALE_RECEIPT_MISSING');
    return OrderEntity.fromMap(orders.single);
  }

  static Future<void> record(
    Transaction txn,
    String key,
    String manifest,
    int orderId,
  ) async {
    await txn.insert('restaurant_sale_requests_v1', {
      'request_key': key,
      'manifest': manifest,
      'order_id': orderId,
    });
  }
}
