import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/inventory_service.dart';

/// Local inspection only. A comparison with cached context is not identity proof.
class PendingOrderReview {
  const PendingOrderReview({
    required this.orders,
    required this.hasMore,
    this.offset = 0,
  });
  final List<PendingOrderReviewItem> orders;
  final bool hasMore;
  final int offset;
}

class PendingOrderReviewItem {
  const PendingOrderReviewItem({
    required this.receipt,
    required this.createdAt,
    required this.currency,
    required this.due,
    required this.payments,
    required this.identity,
    required this.hasConflict,
    this.cloudOrderReference,
    this.hasRefreshHold = false,
    this.requiresManualReview = false,
  });
  final String receipt, createdAt, currency, identity;
  final double due;
  final List<PendingPaymentReview> payments;
  final bool hasConflict;
  final String? cloudOrderReference;
  final bool hasRefreshHold;
  final bool requiresManualReview;
}

class PendingPaymentReview {
  const PendingPaymentReview({
    required this.reference,
    required this.amount,
    required this.method,
    required this.paidAt,
  });
  final String? reference;
  final double amount;
  final String method, paidAt;
}

class PendingOrderReviewService {
  Future<PendingOrderReview> load({
    required int localOwnerId,
    required String? currentActor,
    required String? currentShop,
    int offset = 0,
  }) async {
    if (offset < 0) throw ArgumentError.value(offset, 'offset');
    return AppDatabase.instance.db.transaction((tx) async {
      await InventoryService.requireActor(tx, localOwnerId, ownerOnly: true);
      final rows = await tx.rawQuery(
        '''
        SELECT o.id,o.cloud_id,o.receipt_number,o.remote_receipt_number,o.created_at,
               o.currency_code,o.due_amount,o.sync_status,o.cloud_actor_uid,o.cloud_shop_id,
               EXISTS(SELECT 1 FROM cloud_order_state s WHERE s.order_id=o.id AND s.conflict IS NOT NULL) AS has_conflict,
               EXISTS(SELECT 1 FROM cloud_order_refresh_versions v WHERE v.cloud_id=o.cloud_id AND v.must_refresh=1) AS has_refresh_hold,
               EXISTS(SELECT 1 FROM cloud_order_refresh_versions v WHERE v.cloud_id=o.cloud_id AND v.must_refresh=1 AND
                 (v.seconds IS NULL OR v.nanos IS NULL OR typeof(v.seconds)<>'integer' OR typeof(v.nanos)<>'integer'
                  OR v.seconds<0 OR v.nanos<0 OR v.nanos>999999999)) AS requires_manual_review
        FROM orders o
        WHERE o.sync_status='pending'
           OR EXISTS(SELECT 1 FROM due_payments p WHERE p.order_id=o.id AND p.sync_status='pending')
           OR EXISTS(SELECT 1 FROM cloud_order_state s WHERE s.order_id=o.id AND s.conflict IS NOT NULL)
           OR EXISTS(SELECT 1 FROM cloud_order_refresh_versions v WHERE v.cloud_id=o.cloud_id AND v.must_refresh=1)
        ORDER BY o.created_at,o.id LIMIT 101 OFFSET ?
      ''',
        [offset],
      );
      final result = <PendingOrderReviewItem>[];
      for (final row in rows.take(100)) {
        final pending = await tx.query(
          'due_payments',
          columns: [
            'cloud_actor_uid',
            'cloud_shop_id',
            'cloud_payment_id',
            'amount',
            'method',
            'paid_at',
          ],
          where: "order_id=? AND sync_status='pending'",
          whereArgs: [row['id']],
        );
        final relevant = [if (row['sync_status'] == 'pending') row, ...pending];
        String identity;
        if (relevant.isEmpty) {
          identity = 'notApplicable';
        } else if (relevant.any(
          (item) =>
              (item['cloud_actor_uid'] as String?)?.isNotEmpty != true ||
              (item['cloud_shop_id'] as String?)?.isNotEmpty != true,
        )) {
          identity = 'missing';
        } else if (currentActor == null ||
            currentActor.isEmpty ||
            currentShop == null ||
            currentShop.isEmpty) {
          identity = 'unavailable';
        } else if (relevant.any(
          (item) =>
              item['cloud_actor_uid'] != currentActor ||
              item['cloud_shop_id'] != currentShop,
        )) {
          identity = 'different';
        } else {
          identity = 'matching';
        }
        result.add(
          PendingOrderReviewItem(
            receipt:
                (row['remote_receipt_number'] ?? row['receipt_number'])
                    as String,
            createdAt: row['created_at'] as String,
            currency: row['currency_code'] as String,
            due: (row['due_amount'] as num).toDouble(),
            payments: [
              for (final payment in pending)
                PendingPaymentReview(
                  reference: payment['cloud_payment_id'] as String?,
                  amount: (payment['amount'] as num).toDouble(),
                  method: payment['method'] as String,
                  paidAt: payment['paid_at'] as String,
                ),
            ],
            identity: identity,
            hasConflict: row['has_conflict'] == 1,
            cloudOrderReference: row['cloud_id'] as String?,
            hasRefreshHold: row['has_refresh_hold'] == 1,
            requiresManualReview: row['requires_manual_review'] == 1,
          ),
        );
      }
      return PendingOrderReview(
        orders: result,
        hasMore: rows.length > 100,
        offset: offset,
      );
    });
  }
}
