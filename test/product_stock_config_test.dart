import 'package:cave_restaurants/core/services/product_stock_config.dart';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/order_stock_provenance.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';

class Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  late Directory dir;
  late PathProviderPlatform paths;
  late int actor;
  late ProductEntity finished, untracked;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('stock_sources_fake_');
    paths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = Paths(dir.path);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
    final db = AppDatabase.instance.db;
    actor = (await db.query('users', limit: 1)).single['id'] as int;
    Future<ProductEntity> product(String name) async {
      final id = await db.insert('products', {
        'name': name,
        'sku': name,
        'barcode': name,
        'sell_price': 1,
        'stock_qty': 10,
      });
      return ProductEntity.fromMap(
        (await db.query('products', where: 'id=?', whereArgs: [id])).single,
      );
    }

    finished = await product('finished');
    untracked = await product('untracked');
  });
  tearDown(() async {
    await AppDatabase.instance.close();
    PathProviderPlatform.instance = paths;
    await dir.delete(recursive: true);
  });
  test(
    'explicit configuration freezes missing legacy modes and survives reopen',
    () async {
      final db = AppDatabase.instance.db;
      final config = ProductStockConfig(db);
      await db.update('shop_profile', {'track_stock': 1}, where: 'id=1');
      await config.save(
        actorId: actor,
        productId: untracked.id,
        selection: const OrderStockSelection(OrderStockSource.untracked),
      );
      final frozen = await config.resolve(
        actorId: actor,
        productIds: {finished.id, untracked.id},
      );
      expect(frozen[finished.id]!.source, OrderStockSource.finished);
      expect(frozen[untracked.id]!.source, OrderStockSource.untracked);
      await config.save(
        actorId: actor,
        productId: finished.id,
        selection: const OrderStockSelection(OrderStockSource.untracked),
      );
      expect(frozen[finished.id]!.source, OrderStockSource.finished);
      await AppDatabase.instance.close();
      await AppDatabase.instance.init();
      final current = await ProductStockConfig(
        AppDatabase.instance.db,
      ).resolve(actorId: actor, productIds: {finished.id});
      expect(current[finished.id]!.source, OrderStockSource.untracked);
    },
  );
  test(
    'invalid recipes, missing products and revoked actor cannot configure',
    () async {
      final db = AppDatabase.instance.db;
      final config = ProductStockConfig(db);
      await expectLater(
        config.save(
          actorId: actor,
          productId: finished.id,
          selection: const OrderStockSelection(
            OrderStockSource.recipe,
            recipeVersionId: 'missing',
          ),
        ),
        throwsStateError,
      );
      await expectLater(
        config.save(
          actorId: actor,
          productId: 999999,
          selection: const OrderStockSelection(OrderStockSource.finished),
        ),
        throwsStateError,
      );
      await db.update(
        'users',
        {'is_active': 0},
        where: 'id=?',
        whereArgs: [actor],
      );
      await expectLater(
        config.save(
          actorId: actor,
          productId: finished.id,
          selection: const OrderStockSelection(OrderStockSource.finished),
        ),
        throwsStateError,
      );
      expect(await db.query('product_stock_config_v1'), isEmpty);
    },
  );
}
