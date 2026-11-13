import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uuid/uuid.dart';
import 'dart:convert';

/// Absolute physical counts are distinct from sales/receipts. Their observed
/// baseline and operation identity never change when the network is retried.
class StockCountIntents {
  static Future<void> capture(
    DatabaseExecutor tx, {
    required int productId,
    required String shopId,
    required String branchId,
    required bool branchMode,
    required String? actorUid,
    required double quantity,
  }) async {
    final baseline = await tx.query(
      'stock_count_baselines',
      where: 'product_id=? AND shop_id=? AND branch_id=?',
      whereArgs: [productId, shopId, branchId],
    );
    final queued = await tx.query(
      'stock_count_intents',
      where:
          "product_id=? AND shop_id=? AND branch_id=? AND inventory_mode=? AND status IN ('pending','conflict')",
      whereArgs: [
        productId,
        shopId,
        branchId,
        branchMode ? 'branch' : 'global',
      ],
      orderBy: 'rowid DESC',
    );
    final pending = await tx.rawQuery(
      "SELECT SUM(i.qty) AS qty, SUM(CASE WHEN o.branch_id IS NULL THEN 1 ELSE 0 END) AS unknown_branch FROM order_items i JOIN orders o ON o.id=i.order_id WHERE i.product_id=? AND o.sync_status='pending' AND o.stock_applied=1 AND o.source='pos' ${branchMode ? 'AND (o.branch_id=? OR o.branch_id IS NULL)' : ''} AND o.status NOT IN ('refunded','cancelled','canceled','voided','void')",
      [productId, if (branchMode) branchId],
    );
    final pendingSales = (pending.single['qty'] as num?)?.toDouble() ?? 0;
    final product =
        (await tx.query(
          'products',
          columns: ['cloud_id'],
          where: 'id=?',
          whereArgs: [productId],
        )).firstOrNull;
    final receipts = await tx.query(
      'purchases',
      columns: ['items'],
      where: "status='received' AND sync_status='pending'",
    );
    final pendingReceipt = receipts.any(
      (row) => (jsonDecode(row['items'] as String) as List).any(
        (item) =>
            (item as Map)['localId'] == productId ||
            (product?['cloud_id'] != null &&
                item['productId'] == product!['cloud_id']),
      ),
    );
    final baselineKnown =
        pendingSales == 0 &&
        !pendingReceipt &&
        (queued.isNotEmpty || baseline.isNotEmpty) &&
        actorUid != null &&
        actorUid.isNotEmpty &&
        queued.every(
          (row) =>
              row['status'] == 'pending' &&
              row['expected_actor_uid'] == actorUid,
        );
    final expected =
        queued.firstOrNull?['quantity'] ?? baseline.firstOrNull?['quantity'];
    await tx.insert('stock_count_intents', {
      'operation_id': 'count_${const Uuid().v4()}',
      'product_id': productId,
      'shop_id': shopId,
      'branch_id': branchId,
      'inventory_mode': branchMode ? 'branch' : 'global',
      'expected_actor_uid': actorUid,
      'quantity': quantity,
      'expected_quantity': expected,
      'baseline_known': baselineKnown ? 1 : 0,
      'status':
          !baselineKnown || (branchMode && branchId.isEmpty)
              ? 'conflict'
              : 'pending',
      'error':
          !baselineKnown || (branchMode && branchId.isEmpty)
              ? 'STOCK_RECONCILIATION_REQUIRED'
              : null,
    });
  }
}
