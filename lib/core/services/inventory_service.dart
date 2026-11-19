import 'dart:convert';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'cloud_operational_port.dart';
import 'product_service.dart';
import 'stock_count_intents.dart';
import 'sale_return_service.dart';
import 'inventory_ledger.dart';
import 'branch_settings.dart';

class InventoryService {
  InventoryService(this.cloud);
  final CloudOperationalPort cloud;
  final _db = AppDatabase.instance;

  static Future<Map<String, Object?>> requireActor(
    DatabaseExecutor tx,
    int actorId, {
    bool ownerOnly = false,
  }) async {
    final rows = await tx.query(
      'users',
      where: 'id=? AND is_active=1',
      whereArgs: [actorId],
    );
    if (rows.isEmpty ||
        !(ownerOnly
            ? rows.single['role'] == 'owner'
            : ['owner', 'manager'].contains(rows.single['role']))) {
      throw StateError('INVENTORY_NOT_ALLOWED');
    }
    return rows.single;
  }

  Future<void> configureLocalTracking({
    required int actorId,
    required bool enabled,
    required bool reviewed,
  }) async {
    await _db.db.transaction((tx) async {
      await requireActor(tx, actorId);
      final linked = await tx.query(
        'app_settings',
        where: "key='cloud_sync_shop_id' AND value<>''",
      );
      final cloudProducts = await tx.query(
        'products',
        columns: ['id'],
        where: "cloud_id IS NOT NULL AND cloud_id<>''",
        limit: 1,
      );
      if (linked.isNotEmpty || cloudProducts.isNotEmpty) {
        throw StateError('INVENTORY_CLOUD_MANAGED');
      }
      if (enabled && !reviewed) {
        throw StateError('INVENTORY_COUNTS_REVIEW_REQUIRED');
      }
      await tx.update('shop_profile', {
        'track_stock': enabled ? 1 : 0,
      }, where: 'id=1');
      await tx.insert('audit_log', {
        'user_id': actorId,
        'action': 'stock_tracking',
        'detail':
            enabled
                ? 'Enabled after opening-count review'
                : 'Disabled explicitly',
      });
    });
  }

  Future<void> count({
    required int actorId,
    required int productId,
    required double quantity,
    required String reason,
  }) async {
    await requireActor(_db.db, actorId);
    if (!quantity.isFinite ||
        quantity < 0 ||
        quantity > 1e9 ||
        reason.trim().isEmpty) {
      throw ArgumentError('INVENTORY_INVALID_COUNT');
    }

    final shop = await cloud.getLinkedShopId();
    final branchMode = await StockPerBranch.enabled();
    final branch = await StockPerBranch.activeBranchId();
    final uid = shop == null ? null : await cloud.cachedCloudActorForIntent();
    await _db.db.transaction((tx) async {
      await requireActor(tx, actorId);
      final rows = await tx.query(
        'products',
        where: 'id=?',
        whereArgs: [productId],
      );
      if (rows.isEmpty) throw StateError('INVENTORY_PRODUCT_MISSING');
      final product = rows.single;
      if (shop != null &&
          await SaleReturnService.hasPendingStockReturn(tx, productId)) {
        throw StateError('INVENTORY_RECONCILE_PENDING_FIRST');
      }
      if (branchMode && branch == null) {
        throw StateError('INVENTORY_RECONCILE_PENDING_FIRST');
      }
      if (shop == null &&
          (product['cloud_id'] as String?)?.isNotEmpty != true) {
        final sales = await tx.rawQuery(
          'SELECT 1 FROM order_items i JOIN orders o ON o.id=i.order_id WHERE i.product_id=? AND o.stock_applied=1 LIMIT 1',
          [productId],
        );
        final receipts = await tx.query(
          'purchases',
          columns: ['items'],
          where: "status='received'",
        );
        final received = receipts.any(
          (r) => (jsonDecode(r['items'] as String) as List).any(
            (i) => i['localId'] == productId,
          ),
        );
        if (sales.isEmpty && !received) {
          await tx.update(
            'products',
            {'initial_stock_quantity': quantity},
            where: 'id=?',
            whereArgs: [productId],
          );
        } else {
          await tx.insert('app_settings', {
            'key': 'cloud_initial_stock_review_$productId',
            'value': 'STOCK_RECONCILIATION_REQUIRED',
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
      }
      await InventoryLedger.begin(
        tx,
        kind: 'adjustment',
        reason: reason.trim(),
        actorId: actorId,
        reference: 'count:$productId',
        branchId: branch,
        shopId: shop,
      );
      await tx.update(
        'products',
        {
          'stock_qty': quantity,
          'sync_status': 'pending',
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        },
        where: 'id=?',
        whereArgs: [productId],
      );
      await InventoryLedger.end(tx);
      if (shop != null &&
          (product['stock_qty'] as num).toDouble() != quantity) {
        await StockCountIntents.capture(
          tx,
          productId: productId,
          shopId: shop,
          branchId: branch ?? '',
          branchMode: branchMode,
          actorUid: uid,
          quantity: quantity,
        );
      }
    });
    ProductService.invalidateGlobalCache();
    if (await cloud.isSyncEnabled()) await cloud.pushProductToCloud(productId);
  }

  Future<List<Map<String, Object?>>> movements({
    required int actorId,
    int? productId,
    int offset = 0,
  }) async {
    await requireActor(_db.db, actorId);
    return _db.db.query(
      'stock_movements',
      where: productId == null ? null : 'product_id=?',
      whereArgs: productId == null ? null : [productId],
      orderBy: 'id DESC',
      limit: 100,
      offset: offset,
    );
  }

  /// Conflicts require a fresh server observation and a new explicit physical
  /// count. Never edit/retry the old operation with a changed payload.
  Future<void> recount({
    required int actorId,
    required int productId,
    required double quantity,
    required String reason,
  }) async {
    await requireActor(_db.db, actorId);
    if (!quantity.isFinite ||
        quantity < 0 ||
        quantity > 1e9 ||
        reason.trim().isEmpty) {
      throw ArgumentError('INVENTORY_INVALID_COUNT');
    }
    if (!await cloud.isSyncEnabled()) {
      throw StateError('INVENTORY_SYNC_REQUIRED');
    }
    final shop = await cloud.getLinkedShopId();
    final branch = await StockPerBranch.activeBranchId() ?? '';
    final branchMode = await StockPerBranch.enabled();
    final actorUid = await cloud.cachedCloudActorForIntent();
    // Remove the previous observation first, so a failed/offline fetch cannot
    // accidentally authorize a recount from a stale baseline.
    await _db.db.delete(
      'stock_count_baselines',
      where: 'product_id=? AND shop_id=? AND branch_id=?',
      whereArgs: [productId, shop, branch],
    );
    final refreshed = await cloud.syncProductsFromCloud();
    if (!refreshed.success) throw StateError('INVENTORY_SYNC_REQUIRED');
    if (await cloud.getLinkedShopId() != shop ||
        await cloud.cachedCloudActorForIntent() != actorUid ||
        (await StockPerBranch.activeBranchId() ?? '') != branch ||
        await StockPerBranch.enabled() != branchMode) {
      throw StateError('INVENTORY_SYNC_REQUIRED');
    }
    await _db.db.transaction((tx) async {
      await requireActor(tx, actorId);
      if (await SaleReturnService.hasPendingStockReturn(tx, productId)) {
        throw StateError('INVENTORY_RECONCILE_PENDING_FIRST');
      }
      final pending = await tx.rawQuery(
        "SELECT 1 FROM order_items i JOIN orders o ON o.id=i.order_id WHERE i.product_id=? AND o.sync_status='pending' AND o.stock_applied=1 LIMIT 1",
        [productId],
      );
      final receipts = await tx.query(
        'purchases',
        where: "status='received' AND sync_status='pending'",
      );
      final baseline = await tx.query(
        'stock_count_baselines',
        where: 'product_id=? AND shop_id=? AND branch_id=?',
        whereArgs: [productId, shop, branch],
      );
      final p =
          (await tx.query(
            'products',
            where: 'id=?',
            whereArgs: [productId],
          )).single;
      if (pending.isNotEmpty ||
          baseline.isEmpty ||
          receipts.any(
            (r) => (jsonDecode(r['items'] as String) as List).any(
              (i) =>
                  i['localId'] == productId || i['productId'] == p['cloud_id'],
            ),
          )) {
        throw StateError('INVENTORY_RECONCILE_PENDING_FIRST');
      }
      final oldCounts = await tx.query(
        'stock_count_intents',
        where: "product_id=? AND status IN ('pending','conflict')",
        whereArgs: [productId],
      );
      if (oldCounts.any(
        (c) =>
            c['shop_id'] != shop ||
            c['branch_id'] != branch ||
            (c['inventory_mode'] == 'branch') != branchMode ||
            c['expected_actor_uid'] != actorUid,
      )) {
        throw StateError('INVENTORY_RECONCILE_PENDING_FIRST');
      }
      await tx.update(
        'stock_count_intents',
        {'status': 'superseded', 'error': 'EXPLICIT_RECOUNT'},
        where: "product_id=? AND status IN ('pending','conflict')",
        whereArgs: [productId],
      );
      await InventoryLedger.begin(
        tx,
        kind: 'adjustment',
        reason: reason.trim(),
        reference: 'recount:$productId',
        actorId: actorId,
        branchId: branch,
        shopId: shop,
      );
      await tx.update(
        'products',
        {
          'stock_qty': quantity,
          'sync_status': 'pending',
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        },
        where: 'id=?',
        whereArgs: [productId],
      );
      await InventoryLedger.end(tx);
      await StockCountIntents.capture(
        tx,
        productId: productId,
        shopId: shop!,
        branchId: branch,
        branchMode: branchMode,
        actorUid: actorUid,
        quantity: quantity,
      );
      await tx.insert('audit_log', {
        'user_id': actorId,
        'action': 'inventory_recount',
        'detail':
            'Product $productId, fresh baseline ${baseline.single['quantity']}; ${reason.trim()}',
      });
    });
    ProductService.invalidateGlobalCache();
    await cloud.pushProductToCloud(productId);
  }
}
