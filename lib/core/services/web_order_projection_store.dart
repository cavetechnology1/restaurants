import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const webOrderProjectionProtocol = 'cave-restaurants-web-order-projection-v1';

/// Expected authenticated context, not authority supplied to the server.
/// No customer, sale, payment or inventory mutation can be made with this DTO.
class WebOrderProjectionRequest {
  WebOrderProjectionRequest({
    required this.shopId,
    required this.orderId,
    required this.registerId,
    required this.actorUid,
    required this.branchId,
    required this.sourceVersion,
  }) {
    for (final id in [shopId, orderId, registerId, actorUid, branchId]) {
      if (!RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(id)) {
        throw ArgumentError('Invalid projection context');
      }
    }
    if (!RegExp(r'^\d+:\d{1,9}$').hasMatch(sourceVersion)) {
      throw ArgumentError('A server source version is required');
    }
  }
  final String shopId, orderId, registerId, actorUid, sourceVersion;
  final String branchId;
  String get receiptId =>
      sha256.convert(utf8.encode(jsonEncode([shopId, orderId]))).toString();

  /// Exact server input. Actor identity comes from authentication, not payload.
  Map<String, Object?> toServerInput() => {
    'shopId': shopId,
    'orderId': orderId,
    'registerId': registerId,
    'branchId': branchId,
    'sourceVersion': sourceVersion,
  };

  Map<String, Object?> toJson() => {
    'protocol': webOrderProjectionProtocol,
    'receiptId': receiptId,
    'shopId': shopId,
    'orderId': orderId,
    'registerId': registerId,
    'actorUid': actorUid,
    'branchId': branchId,
    'sourceVersion': sourceVersion,
  };
}

/// Non-economic acknowledgement. It must not be converted to OrderEntity or
/// passed to staffCheckout. Reports and balances continue to use the original
/// Shops order, not this informational copy.
class WebOrderReceiptProjection {
  const WebOrderReceiptProjection._(this.receiptId, this.acknowledgementJson);
  final String receiptId;
  final String acknowledgementJson;
  bool get canFinalize => false;
}

/// Durable preparation/replay boundary for the future authenticated transport.
/// There is intentionally no live endpoint, UI activation or sale-upload adapter.
class WebOrderProjectionStore {
  WebOrderProjectionStore(this.db);
  final Database db;

  Future<void> _schema(DatabaseExecutor txn) async {
    await txn.execute(
      '''CREATE TABLE IF NOT EXISTS web_order_projection_requests (
      receipt_id TEXT PRIMARY KEY, request_json TEXT NOT NULL)''',
    );
    await txn.execute(
      '''CREATE TABLE IF NOT EXISTS web_order_receipt_projections (
      receipt_id TEXT PRIMARY KEY, acknowledgement_json TEXT NOT NULL,
      created_at TEXT NOT NULL DEFAULT (datetime('now')))''',
    );
  }

  Future<void> _releaseSchema(DatabaseExecutor txn) => txn.execute(
    "CREATE TABLE IF NOT EXISTS web_order_projection_releases (receipt_id TEXT PRIMARY KEY, request_json TEXT NOT NULL, acknowledgement_json TEXT)",
  );

  Future<void> _requireNotClosing(DatabaseExecutor txn, String id) async {
    await _releaseSchema(txn);
    if ((await txn.query(
      'web_order_projection_releases',
      where: 'receipt_id = ?',
      whereArgs: [id],
    )).isNotEmpty) {
      throw StateError('WEB_ORDER_PROJECTION_CLOSING_OR_RELEASED');
    }
  }

  /// Durable cancellation intent blocks late record responses even if the
  /// network release response is lost. Never deletes requests or receipts.
  Future<void> prepareRelease(WebOrderProjectionRequest request) async {
    await db.transaction((txn) async {
      await _schema(txn);
      await _releaseSchema(txn);
      final encoded = _encode(request.toJson());
      final prepared = await txn.query(
        'web_order_projection_requests',
        where: 'receipt_id = ?',
        whereArgs: [request.receiptId],
      );
      if (prepared.isEmpty || prepared.single['request_json'] != encoded) {
        throw StateError('WEB_ORDER_PROJECTION_NOT_PREPARED');
      }
      final existing = await txn.query(
        'web_order_projection_releases',
        where: 'receipt_id = ?',
        whereArgs: [request.receiptId],
      );
      if (existing.isNotEmpty) {
        if (existing.single['request_json'] != encoded) {
          throw StateError('WEB_ORDER_PROJECTION_CONTEXT_CHANGED');
        }
        return;
      }
      await txn.insert('web_order_projection_releases', {
        'receipt_id': request.receiptId,
        'request_json': encoded,
      });
    });
  }

  Future<void> recordRelease(
    WebOrderProjectionRequest request,
    Map<String, Object?> acknowledgement,
  ) async {
    final expected = <String, Object?>{
      'protocol': 'cave-restaurants-web-order-release-v1',
      'state': 'released',
      'canFinalize': false,
      'deferredEventsRequireReview': true,
      'key': request.receiptId,
      'shopId': request.shopId,
      'orderId': request.orderId,
      'registerId': request.registerId,
      'branchId': request.branchId,
      'actorUid': request.actorUid,
      'sourceVersion': request.sourceVersion,
    };
    if (acknowledgement.length != expected.length ||
        expected.entries.any((e) => acknowledgement[e.key] != e.value)) {
      throw StateError('WEB_ORDER_RELEASE_ACK_MISMATCH');
    }
    final encoded = _encode(acknowledgement);
    await db.transaction((txn) async {
      await _releaseSchema(txn);
      final rows = await txn.query(
        'web_order_projection_releases',
        where: 'receipt_id = ?',
        whereArgs: [request.receiptId],
      );
      if (rows.isEmpty ||
          rows.single['request_json'] != _encode(request.toJson())) {
        throw StateError('WEB_ORDER_RELEASE_NOT_PREPARED');
      }
      final previous = rows.single['acknowledgement_json'];
      if (previous != null && previous != encoded) {
        throw StateError('WEB_ORDER_RELEASE_ACK_CHANGED');
      }
      await txn.update(
        'web_order_projection_releases',
        {'acknowledgement_json': encoded},
        where: 'receipt_id = ?',
        whereArgs: [request.receiptId],
      );
    });
  }

  /// null means open, pending means retry release only; released is terminal.
  Future<String?> releaseState(WebOrderProjectionRequest request) async {
    return db.transaction((txn) async {
      await _releaseSchema(txn);
      final rows = await txn.query(
        'web_order_projection_releases',
        where: 'receipt_id = ?',
        whereArgs: [request.receiptId],
      );
      if (rows.isEmpty) return null;
      if (rows.single['request_json'] != _encode(request.toJson())) {
        throw StateError('WEB_ORDER_PROJECTION_CONTEXT_CHANGED');
      }
      return rows.single['acknowledgement_json'] == null
          ? 'pending'
          : 'released';
    });
  }

  /// Call before any future network request. Retrying must use exactly the same
  /// persisted context; account/register/source changes require explicit review.
  Future<void> prepare(WebOrderProjectionRequest request) async {
    final encoded = _encode(request.toJson());
    await db.transaction((txn) async {
      await _schema(txn);
      await _requireNotClosing(txn, request.receiptId);
      final existing = await txn.query(
        'web_order_projection_requests',
        where: 'receipt_id = ?',
        whereArgs: [request.receiptId],
      );
      if (existing.isNotEmpty) {
        if (existing.single['request_json'] != encoded) {
          throw StateError('WEB_ORDER_PROJECTION_CONTEXT_CHANGED');
        }
        return;
      }
      await txn.insert('web_order_projection_requests', {
        'receipt_id': request.receiptId,
        'request_json': encoded,
      });
    });
  }

  /// Recover the original request after process loss, without needing its old
  /// source revision in memory. Scope must match the currently signed-in actor
  /// and selected register/shop/branch. This does not grant server authority.
  Future<WebOrderProjectionRequest?> recoverPrepared({
    required String shopId,
    required String orderId,
    required String registerId,
    required String actorUid,
    required String branchId,
  }) async {
    final scope = WebOrderProjectionRequest(
      shopId: shopId,
      orderId: orderId,
      registerId: registerId,
      actorUid: actorUid,
      branchId: branchId,
      sourceVersion: '0:0',
    );
    return db.transaction((txn) async {
      await _schema(txn);
      final rows = await txn.query(
        'web_order_projection_requests',
        where: 'receipt_id = ?',
        whereArgs: [scope.receiptId],
      );
      if (rows.isEmpty) return null;
      final saved =
          jsonDecode(rows.single['request_json'] as String)
              as Map<String, dynamic>;
      for (final key in [
        'protocol',
        'receiptId',
        'shopId',
        'orderId',
        'registerId',
        'actorUid',
        'branchId',
      ]) {
        if (saved[key] != scope.toJson()[key]) {
          throw StateError('WEB_ORDER_PROJECTION_CONTEXT_CHANGED');
        }
      }
      return WebOrderProjectionRequest(
        shopId: shopId,
        orderId: orderId,
        registerId: registerId,
        actorUid: actorUid,
        branchId: branchId,
        sourceVersion: saved['sourceVersion'] as String,
      );
    });
  }

  /// Accept only the immutable response from the future authenticated service.
  /// Shape validation is not authentication; callers cannot supply offline
  /// fabricated acknowledgements through a production UI (none exists here).
  Future<WebOrderReceiptProjection> recordAcknowledgement(
    WebOrderProjectionRequest request,
    Map<String, Object?> acknowledgement,
  ) async {
    final expected = <String, Object?>{
      ...request.toJson(),
      'state': 'recorded',
      'canFinalize': false,
      'economicOwner': 'shops-original-order',
      'stockAction': 'none',
      'paymentAction': 'none',
      'bookkeepingAction': 'none',
    };
    if (expected.entries.any((e) => acknowledgement[e.key] != e.value)) {
      throw StateError('WEB_ORDER_PROJECTION_ACK_MISMATCH');
    }
    final order = acknowledgement['order'];
    if (order is! Map<String, Object?> ||
        order.isEmpty ||
        order['items'] is! List ||
        (order['items'] as List).isEmpty) {
      throw StateError('WEB_ORDER_PROJECTION_INVALID_SNAPSHOT');
    }
    if (!order.containsKey('invoiceId') ||
        order['invoiceId'] != null && order['invoiceId'] is! String ||
        !const ['paid', 'partially_paid', 'unpaid'].contains(order['status'])) {
      throw StateError('WEB_ORDER_PROJECTION_INVALID_SNAPSHOT');
    }
    final mode = order['stockInventoryMode'];
    if (mode != 'global' && mode != 'branch' ||
        mode == 'branch' && order['branchId'] != request.branchId ||
        mode == 'global' &&
            order['branchId'] != null &&
            order['branchId'] != request.branchId) {
      throw StateError('WEB_ORDER_PROJECTION_INVALID_SNAPSHOT');
    }
    for (final item in order['items'] as List) {
      if (item is! Map<String, Object?> ||
          item['productId'] is! String ||
          (item['productId'] as String).isEmpty ||
          item['quantity'] is! num ||
          !(item['quantity'] as num).isFinite ||
          (item['quantity'] as num) <= 0 ||
          item['total'] is! num ||
          !(item['total'] as num).isFinite ||
          (item['total'] as num) < 0 ||
          item['stockDeducted'] is! bool) {
        throw StateError('WEB_ORDER_PROJECTION_INVALID_SNAPSHOT');
      }
    }
    for (final key in [
      'subtotal',
      'discountAmount',
      'tax',
      'serviceCharge',
      'deliveryFee',
      'totalAmount',
      'paidAmount',
      'dueAmount',
    ]) {
      final value = order[key];
      if (value is! num || !value.isFinite || value < 0) {
        throw StateError('WEB_ORDER_PROJECTION_INVALID_SNAPSHOT');
      }
    }
    final places = order['currencyDecimalPlaces'];
    if (order['currency'] is! String ||
        (order['currency'] as String).isEmpty ||
        places is! int ||
        places < 0 ||
        places > 4) {
      throw StateError('WEB_ORDER_PROJECTION_INVALID_SNAPSHOT');
    }
    final encoded = _encode(acknowledgement);
    return db.transaction((txn) async {
      await _schema(txn);
      await _requireNotClosing(txn, request.receiptId);
      final prepared = await txn.query(
        'web_order_projection_requests',
        where: 'receipt_id = ?',
        whereArgs: [request.receiptId],
      );
      if (prepared.isEmpty ||
          prepared.single['request_json'] != _encode(request.toJson())) {
        throw StateError('WEB_ORDER_PROJECTION_NOT_PREPARED');
      }
      final existing = await txn.query(
        'web_order_receipt_projections',
        where: 'receipt_id = ?',
        whereArgs: [request.receiptId],
      );
      if (existing.isNotEmpty) {
        if (existing.single['acknowledgement_json'] != encoded) {
          throw StateError('WEB_ORDER_PROJECTION_ACK_CHANGED');
        }
      } else {
        await txn.insert('web_order_receipt_projections', {
          'receipt_id': request.receiptId,
          'acknowledgement_json': encoded,
        });
      }
      return WebOrderReceiptProjection._(request.receiptId, encoded);
    });
  }

  Future<WebOrderReceiptProjection?> load(String receiptId) =>
      db.transaction((txn) async {
        await _schema(txn);
        final rows = await txn.query(
          'web_order_receipt_projections',
          where: 'receipt_id = ?',
          whereArgs: [receiptId],
        );
        if (rows.isEmpty) return null;
        return WebOrderReceiptProjection._(
          receiptId,
          rows.single['acknowledgement_json'] as String,
        );
      });

  static String _encode(Object? value) {
    Object? canonical(Object? item) {
      if (item is Map<String, Object?>) {
        final keys = item.keys.toList()..sort();
        return {for (final key in keys) key: canonical(item[key])};
      }
      if (item is List) return item.map(canonical).toList();
      if (item == null ||
          item is bool ||
          item is String ||
          item is num && item.isFinite) {
        return item;
      }
      throw ArgumentError('Projection requires finite JSON values');
    }

    final encoded = jsonEncode(canonical(value));
    if (encoded.length > 1024 * 1024) {
      throw ArgumentError('Projection is too large');
    }
    return encoded;
  }
}
