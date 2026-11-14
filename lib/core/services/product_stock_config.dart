import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import '../auth/permissions.dart';
import 'order_stock_provenance.dart';
import 'restaurant_ingredient_service.dart';

/// Local future-sale configuration. Never rewrites original sale provenance.
class ProductStockConfig {
  ProductStockConfig(this.db);
  final Database db;
  Future<void> ensureSchema() async {
    await RestaurantIngredientService(db).ensureSchema();
    await db.execute(
      '''CREATE TABLE IF NOT EXISTS product_stock_config_v1(
      product_id INTEGER PRIMARY KEY, source TEXT NOT NULL,
      recipe_version_id TEXT, actor_id INTEGER NOT NULL, updated_at TEXT NOT NULL)''',
    );
  }

  Future<void> _actor(
    DatabaseExecutor tx,
    int actorId,
    Permission permission,
  ) async {
    final users = await tx.query(
      'users',
      where: 'id=? AND is_active=1',
      whereArgs: [actorId],
    );
    if (users.length != 1 ||
        !roleCan(users.single['role'] as String?, permission)) {
      throw StateError('STOCK_CONFIG_PERMISSION_DENIED');
    }
  }

  Future<void> _validate(
    DatabaseExecutor tx,
    int productId,
    OrderStockSelection selection,
  ) async {
    selection.validate();
    if ((await tx.query(
          'products',
          columns: ['id'],
          where: 'id=?',
          whereArgs: [productId],
        )).length !=
        1) {
      throw StateError('STOCK_CONFIG_PRODUCT_MISSING');
    }
    if (selection.source == OrderStockSource.recipe) {
      final versions = await tx.query(
        'restaurant_recipe_versions_v1',
        where: 'id=? AND product_id=? AND sealed=1',
        whereArgs: [selection.recipeVersionId, productId],
      );
      if (versions.length != 1 ||
          (await tx.query(
            'restaurant_recipe_lines_v1',
            where: 'recipe_id=?',
            whereArgs: [selection.recipeVersionId],
          )).isEmpty) {
        throw StateError('STOCK_CONFIG_RECIPE_INVALID');
      }
    }
  }

  Future<void> save({
    required int actorId,
    required int productId,
    required OrderStockSelection selection,
  }) async {
    await ensureSchema();
    await db.transaction((tx) async {
      await _actor(tx, actorId, Permission.manageCatalog);
      await _validate(tx, productId, selection);
      await tx.insert('product_stock_config_v1', {
        'product_id': productId,
        'source': selection.source.name,
        'recipe_version_id': selection.recipeVersionId,
        'actor_id': actorId,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    });
  }

  Future<List<Map<String, Object?>>> listRecipes(int actorId) async {
    await ensureSchema();
    await _actor(db, actorId, Permission.manageCatalog);
    return db.query(
      'restaurant_recipe_versions_v1',
      where: 'sealed=1',
      orderBy: 'product_id, version DESC',
    );
  }

  Future<List<Map<String, Object?>>> list(int actorId) async {
    await ensureSchema();
    await _actor(db, actorId, Permission.manageCatalog);
    return db.rawQuery(
      'SELECT p.id, p.name, c.source, c.recipe_version_id FROM products p LEFT JOIN product_stock_config_v1 c ON c.product_id=p.id ORDER BY p.name',
    );
  }

  /// Missing configuration preserves the current legacy stock policy, frozen now.
  /// No recipe is inferred. Later config/policy edits cannot alter this snapshot.
  Future<Map<int, OrderStockSelection>> resolve({
    required int actorId,
    required Set<int> productIds,
  }) async {
    await ensureSchema();
    return db.transaction((tx) async {
      await _actor(tx, actorId, Permission.sell);
      final profile = (await tx.query('shop_profile', where: 'id=1')).single;
      final track = profile['track_stock'];
      if (track != 0 && track != 1) {
        throw StateError('STOCK_CONFIG_POLICY_INVALID');
      }
      final result = <int, OrderStockSelection>{};
      for (final id in productIds) {
        final rows = await tx.query(
          'product_stock_config_v1',
          where: 'product_id=?',
          whereArgs: [id],
        );
        final selection =
            rows.isEmpty
                ? OrderStockSelection(
                  track == 1
                      ? OrderStockSource.finished
                      : OrderStockSource.untracked,
                )
                : OrderStockSelection(
                  OrderStockSource.values.byName(
                    rows.single['source'] as String,
                  ),
                  recipeVersionId: rows.single['recipe_version_id'] as String?,
                );
        await _validate(tx, id, selection);
        result[id] = selection;
      }
      return Map.unmodifiable(result);
    });
  }
}
