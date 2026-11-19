part of 'legacy_shops_protocol.dart';

extension CloudStockCounts on LegacyShopsProtocol {
  Future<bool> _pushStockCounts(
    int productId,
    String shopId,
    String cloudId,
  ) async {
    final rows = await _db.db.query(
      'stock_count_intents',
      where: "product_id=? AND status IN ('pending','conflict')",
      whereArgs: [productId],
      orderBy: 'rowid',
    );
    if (rows.isNotEmpty &&
        await SaleReturnService.hasPendingStockReturn(_db.db, productId)) {
      await _prefs.setString(
        'cloud_stock_sync_error',
        'STOCK_RECONCILIATION_REQUIRED',
      );
      return false;
    }
    for (final row in rows) {
      final branchMode = row['inventory_mode'] == 'branch';
      if (row['status'] == 'conflict' ||
          row['baseline_known'] != 1 ||
          row['expected_actor_uid'] == null ||
          row['shop_id'] != shopId ||
          (branchMode && (row['branch_id'] as String).isEmpty)) {
        await _prefs.setString(
          'cloud_stock_sync_error',
          'STOCK_RECONCILIATION_REQUIRED',
        );
        return false;
      }
      try {
        final result = await _callFunction(
          branchMode ? 'setBranchStockCount' : 'setProductStockCount',
          {
            'shopId': shopId,
            'productId': cloudId,
            if (branchMode) 'branchId': row['branch_id'],
            'quantity': row['quantity'],
            'expectedQuantity': row['expected_quantity'],
            'operationId': row['operation_id'],
            'expectedActorUid': row['expected_actor_uid'],
          },
        );
        final quantity = result['quantity'];
        if (result['operationId'] != row['operation_id'] ||
            quantity is! num ||
            !quantity.isFinite ||
            MoneyPrecision(3).units(quantity.toDouble()) !=
                MoneyPrecision(3).units((row['quantity'] as num).toDouble())) {
          throw StateError('STOCK_RECONCILIATION_REQUIRED');
        }
        await _db.db.transaction((tx) async {
          await tx.update(
            'stock_count_intents',
            {'status': 'applied', 'error': null},
            where: 'operation_id=?',
            whereArgs: [row['operation_id']],
          );
          await tx.insert('stock_count_baselines', {
            'product_id': productId,
            'shop_id': shopId,
            'branch_id': row['branch_id'],
            'quantity': quantity,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        });
      } catch (error) {
        await _db.db.update(
          'stock_count_intents',
          {'error': 'STOCK_SYNC_RETRY_REQUIRED'},
          where: "operation_id=? AND status='pending'",
          whereArgs: [row['operation_id']],
        );
        final text = '$error'.toUpperCase();
        if (text.contains('STOCK_COUNT_CHANGED') ||
            text.contains('ACCOUNT_CHANGED') ||
            text.contains('STOCK_OPERATION_CONFLICT') ||
            text.contains('BRANCH_COUNT_REQUIRED') ||
            text.contains('NOT_ENABLED') ||
            text.contains('BRANCH_INACTIVE') ||
            text.contains('BRANCH_NOT_FOUND') ||
            text.contains('INVALID_STOCK_COUNT') ||
            text.contains('STOCK_RECONCILIATION_REQUIRED')) {
          await _db.db.update(
            'stock_count_intents',
            {'status': 'conflict', 'error': 'STOCK_RECONCILIATION_REQUIRED'},
            where: 'operation_id=?',
            whereArgs: [row['operation_id']],
          );
          await _prefs.setString(
            'cloud_stock_sync_error',
            'STOCK_RECONCILIATION_REQUIRED',
          );
        }
        return false;
      }
    }
    final conflicts = await _db.db.query(
      'stock_count_intents',
      where: "status='conflict'",
      limit: 1,
    );
    if (conflicts.isEmpty) await _prefs.setString('cloud_stock_sync_error', '');
    return true;
  }
}
