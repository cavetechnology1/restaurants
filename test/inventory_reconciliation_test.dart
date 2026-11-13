import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/inventory_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Cloud extends CloudSyncService {
  bool online = true;
  int pushes = 0;
  @override
  Future<bool> isSyncEnabled() async => true;
  @override
  Future<String?> getLinkedShopId() async => 'shop';
  @override
  Future<String?> cachedCloudActorForIntent() async => 'uid';
  @override
  Future<CloudSyncResult> syncProductsFromCloud({
    SyncProgressCallback? onProgress,
  }) async {
    if (!online) return const CloudSyncResult(success: false, error: 'offline');
    await AppDatabase.instance.db.insert('stock_count_baselines', {
      'product_id': 1,
      'shop_id': 'shop',
      'branch_id': '',
      'quantity': 9,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    return const CloudSyncResult(success: true);
  }

  @override
  Future<CloudPushResult> pushProductToCloud(int localProductId) async {
    pushes++;
    return const CloudPushResult.ok('cloud-product');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform previous;
  late _Cloud cloud;
  setUp(() async {
    previous = PathProviderPlatform.instance;
    root = await Directory.systemTemp.createTemp('inventory_recount_');
    PathProviderPlatform.instance = _Paths(root.path);
    await AppDatabase.instance.init();
    cloud = _Cloud();
    final db = AppDatabase.instance.db;
    await db.insert('products', {
      'id': 1,
      'name': 'Part',
      'sku': 'sku',
      'barcode': '',
      'stock_qty': 4,
      'sell_price': 1,
      'cloud_id': 'cloud-product',
      'sync_status': 'pending',
    });
    await db.insert('stock_count_intents', {
      'operation_id': 'old-operation',
      'product_id': 1,
      'shop_id': 'shop',
      'branch_id': '',
      'inventory_mode': 'global',
      'expected_actor_uid': 'uid',
      'quantity': 4,
      'expected_quantity': 5,
      'baseline_known': 1,
      'status': 'conflict',
      'error': 'STOCK_RECONCILIATION_REQUIRED',
    });
  });
  tearDown(() async {
    await AppDatabase.instance.close();
    PathProviderPlatform.instance = previous;
    await root.delete(recursive: true);
  });
  test(
    'explicit recount preserves old intent and captures fresh expected quantity atomically',
    () async {
      await InventoryService(cloud).recount(
        actorId: 1,
        productId: 1,
        quantity: 4,
        reason: 'Recount after receipt sync',
      );
      final rows = await AppDatabase.instance.db.query(
        'stock_count_intents',
        orderBy: 'rowid',
      );
      expect(rows.length, 2);
      expect(rows[0]['operation_id'], 'old-operation');
      expect(rows[0]['status'], 'superseded');
      expect(rows[0]['expected_quantity'], 5);
      expect(rows[1]['status'], 'pending');
      expect(rows[1]['expected_quantity'], 9);
      expect(rows[1]['quantity'], 4);
      expect(rows[1]['operation_id'], isNot('old-operation'));
      expect(cloud.pushes, 1);
    },
  );
  test(
    'offline refresh cannot supersede conflict or change the count',
    () async {
      cloud.online = false;
      await expectLater(
        InventoryService(
          cloud,
        ).recount(actorId: 1, productId: 1, quantity: 6, reason: 'Count'),
        throwsStateError,
      );
      final rows = await AppDatabase.instance.db.query('stock_count_intents');
      expect(rows.single['status'], 'conflict');
      expect(cloud.pushes, 0);
      expect(
        (await AppDatabase.instance.db.query('products')).single['stock_qty'],
        4,
      );
    },
  );
  test('a count belonging to another actor is not superseded', () async {
    await AppDatabase.instance.db.update('stock_count_intents', {
      'expected_actor_uid': 'another-user',
    });
    await expectLater(
      InventoryService(
        cloud,
      ).recount(actorId: 1, productId: 1, quantity: 6, reason: 'Count'),
      throwsStateError,
    );
    expect(
      (await AppDatabase.instance.db.query(
        'stock_count_intents',
      )).single['status'],
      'conflict',
    );
    expect(
      (await AppDatabase.instance.db.query('products')).single['stock_qty'],
      4,
    );
  });
  test(
    'an unbound legacy count is not superseded by the current actor',
    () async {
      await AppDatabase.instance.db.update('stock_count_intents', {
        'expected_actor_uid': null,
      });
      await expectLater(
        InventoryService(
          cloud,
        ).recount(actorId: 1, productId: 1, quantity: 6, reason: 'Count'),
        throwsStateError,
      );
      final rows = await AppDatabase.instance.db.query('stock_count_intents');
      expect(rows, hasLength(1));
      expect(rows.single['operation_id'], 'old-operation');
      expect(rows.single['expected_actor_uid'], isNull);
      expect(rows.single['status'], 'conflict');
    },
  );
}
