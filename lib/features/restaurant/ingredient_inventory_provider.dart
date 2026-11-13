import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/auth/permissions.dart';
import '../../core/database/app_database.dart';
import '../../core/models/restaurant_ingredient.dart';
import '../../core/providers/providers.dart';
import '../../core/services/restaurant_ingredient_service.dart';

class IngredientInventoryData {
  const IngredientInventoryData(
    this.ingredients,
    this.products,
    this.recipes, [
    this.lines = const [],
    this.movements = const [],
  ]);
  final List<Map<String, Object?>> ingredients,
      products,
      recipes,
      lines,
      movements;
}

/// Local role boundary, not protection against a user modifying SQLite directly.
class IngredientInventoryRepository {
  IngredientInventoryRepository(this.service);
  final RestaurantIngredientService service;
  Future<IngredientInventoryData> load() async {
    await service.ensureSchema();
    final db = service.database;
    return IngredientInventoryData(
      await db.query('restaurant_ingredients_v1', orderBy: 'name'),
      await db.query('products', columns: ['id', 'name'], orderBy: 'name'),
      await db.query(
        'restaurant_recipe_versions_v1',
        where: 'sealed=1',
        orderBy: 'product_id, version DESC',
      ),
      await db.rawQuery(
        'SELECT l.*, i.name, i.base_unit FROM restaurant_recipe_lines_v1 l JOIN restaurant_ingredients_v1 i ON i.id=l.ingredient_id',
      ),
      await db.rawQuery(
        'SELECT l.*, i.name, i.base_unit FROM restaurant_ingredient_ledger_v1 l JOIN restaurant_ingredients_v1 i ON i.id=l.ingredient_id ORDER BY l.created_at DESC, l.id DESC LIMIT 100',
      ),
    );
  }

  Future<void> create(String name, IngredientMeasure measure) async {
    await service.createIngredient(name, measure);
  }

  Future<void> movement(
    String id,
    IngredientQuantity quantity,
    IngredientMovementReason reason,
    String note,
    String key,
  ) async {
    await service.recordMovement(
      ingredientId: id,
      delta: quantity,
      reason: reason,
      sourceReference: note,
      idempotencyKey: key,
    );
  }

  Future<void> recipe(int product, List<IngredientRecipeLine> lines) async {
    await service.createRecipeVersion(product, lines);
  }
}

final ingredientInventoryRepositoryProvider =
    Provider<IngredientInventoryRepository>(
      (ref) => IngredientInventoryRepository(
        RestaurantIngredientService(AppDatabase.instance.db),
      ),
    );
final ingredientInventoryPermissionProvider = Provider<bool>(
  (ref) =>
      roleCan(ref.watch(currentUserProvider)?.role, Permission.manageCatalog),
);

String ingredientDecimal(int micro) {
  final negative = micro < 0;
  final value = micro.abs();
  final fraction = (value % IngredientQuantity.scale)
      .toString()
      .padLeft(6, '0')
      .replaceFirst(RegExp(r'0+$'), '');
  return '${negative ? '-' : ''}${value ~/ IngredientQuantity.scale}${fraction.isEmpty ? '' : '.$fraction'}';
}
