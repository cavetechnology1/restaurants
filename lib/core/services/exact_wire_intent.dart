import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Non-wired building block: callers must install this schema and enroll only
/// new, provably unsent records in the same transaction as the financial row.
/// Historical/migrated rows must never be enrolled by inference.
class ExactWireIntentStore {
  static const protocol = 'exact-wire-v2';
  static const schema = '''CREATE TABLE IF NOT EXISTS exact_wire_intents (
    kind TEXT NOT NULL, local_id INTEGER NOT NULL, actor_uid TEXT NOT NULL,
    shop_id TEXT NOT NULL, payload TEXT, snapshot TEXT, fingerprint TEXT,
    PRIMARY KEY (kind, local_id)
  )''';

  static void _checkKind(String kind) {
    if (kind != 'order-create' && kind != 'order-payment') {
      throw StateError('EXACT_INTENT_RECONCILIATION_REQUIRED');
    }
  }

  static String fingerprint(String kind, String actor, String payload) {
    _checkKind(kind);
    final builder = BytesBuilder(copy: false);
    for (final part in [protocol, kind, actor, payload]) {
      final bytes = utf8.encode(part);
      final length = ByteData(4)..setUint32(0, bytes.length, Endian.big);
      builder.add(length.buffer.asUint8List());
      builder.add(bytes);
    }
    return sha256.convert(builder.takeBytes()).toString();
  }

  /// Must be called only when the local operation is first created, within
  /// that operation's database transaction. A missing context remains held.
  static Future<void> enrollNew(
    DatabaseExecutor tx, {
    required String kind,
    required int localId,
    required String? actor,
    required String? shop,
  }) async {
    _checkKind(kind);
    if (actor == null || actor.isEmpty || shop == null || shop.isEmpty) return;
    await tx.insert('exact_wire_intents', {
      'kind': kind,
      'local_id': localId,
      'actor_uid': actor,
      'shop_id': shop,
    });
  }

  /// Snapshot must cover all local financial inputs and their resolved IDs.
  /// The surrounding transaction must also verify the snapshot against the
  /// financial rows. Commit it before sending any request.
  static Future<FrozenWireIntent> freeze(
    DatabaseExecutor tx, {
    required String kind,
    required int localId,
    required String actor,
    required String shop,
    required Map<String, dynamic> request,
    required String snapshot,
  }) async {
    _checkKind(kind);
    final rows = await tx.query(
      'exact_wire_intents',
      where: 'kind=? AND local_id=?',
      whereArgs: [kind, localId],
    );
    if (rows.length != 1 ||
        rows.single['actor_uid'] != actor ||
        rows.single['shop_id'] != shop ||
        request['expectedActorUid'] != actor ||
        request.containsKey('idempotencyProtocol')) {
      throw StateError('EXACT_INTENT_RECONCILIATION_REQUIRED');
    }
    final row = rows.single;
    final payload = jsonEncode(request);
    final hash = fingerprint(kind, actor, payload);
    if (row['payload'] != null) {
      if (row['payload'] != payload ||
          row['snapshot'] != snapshot ||
          row['fingerprint'] != hash) {
        throw StateError('EXACT_INTENT_RECONCILIATION_REQUIRED');
      }
    } else {
      if (row['snapshot'] != null || row['fingerprint'] != null) {
        throw StateError('EXACT_INTENT_RECONCILIATION_REQUIRED');
      }
      await tx.update(
        'exact_wire_intents',
        {'payload': payload, 'snapshot': snapshot, 'fingerprint': hash},
        where: 'kind=? AND local_id=? AND payload IS NULL',
        whereArgs: [kind, localId],
      );
    }
    return FrozenWireIntent(payload: payload, fingerprint: hash);
  }

  /// Reuse the committed bytes after a lost answer; never reconstruct them
  /// from mutable order fields. The caller must read and compare its full
  /// financial snapshot in this same transaction.
  static Future<FrozenWireIntent> loadFrozen(
    DatabaseExecutor tx, {
    required String kind,
    required int localId,
    required String actor,
    required String shop,
    required String snapshot,
  }) async {
    _checkKind(kind);
    final rows = await tx.query(
      'exact_wire_intents',
      where: 'kind=? AND local_id=?',
      whereArgs: [kind, localId],
    );
    if (rows.length != 1) {
      throw StateError('EXACT_INTENT_RECONCILIATION_REQUIRED');
    }
    final row = rows.single;
    final payload = row['payload'];
    final hash = row['fingerprint'];
    if (row['actor_uid'] != actor ||
        row['shop_id'] != shop ||
        row['snapshot'] != snapshot ||
        payload is! String ||
        hash is! String ||
        fingerprint(kind, actor, payload) != hash) {
      throw StateError('EXACT_INTENT_RECONCILIATION_REQUIRED');
    }
    return FrozenWireIntent(payload: payload, fingerprint: hash);
  }

  /// Call only after a fresh actor/shop check. Caller must also check that the
  /// financial snapshot is unchanged before acknowledging in a transaction.
  static bool verifyResponse(
    FrozenWireIntent intent,
    Map<String, dynamic> response,
  ) {
    final receipt = response['intentReceipt'];
    return receipt is Map &&
        receipt['protocol'] == protocol &&
        receipt['fingerprint'] == intent.fingerprint;
  }

  /// The request hash proves the input, while this also checks the values the
  /// server says it actually persisted. A missing or malformed outcome holds.
  static bool verifyPaymentOutcome(
    FrozenWireIntent intent,
    Map<String, dynamic> response, {
    required String actor,
    required String currency,
  }) {
    if (!verifyResponse(intent, response)) return false;
    try {
      final input = jsonDecode(intent.payload);
      final outcome = response['intentOutcome'];
      if (input is! Map ||
          outcome is! Map ||
          input['amount'] is! num ||
          outcome['amount'] is! num ||
          input['paidAt'] is! String ||
          outcome['paidAt'] is! String ||
          input['cashierLocalId'] is! int) {
        return false;
      }
      final inputTime = DateTime.tryParse(input['paidAt'] as String)?.toUtc();
      final outcomeTime =
          DateTime.tryParse(outcome['paidAt'] as String)?.toUtc();
      return inputTime != null &&
          outcomeTime != null &&
          inputTime == outcomeTime &&
          input['expectedActorUid'] == actor &&
          outcome['recordedBy'] == actor &&
          outcome['currency'] == currency &&
          outcome['orderId'] == input['orderId'] &&
          outcome['paymentId'] == input['paymentId'] &&
          input['expectedCustomerId'] is String &&
          outcome['customerId'] == input['expectedCustomerId'] &&
          outcome['amount'] == input['amount'] &&
          outcome['method'] == input['method'] &&
          outcome['cashierLocalId'] == input['cashierLocalId'] &&
          outcome['cashierName'] == input['cashierName'] &&
          outcome['notes'] == input['notes'];
    } catch (_) {
      return false;
    }
  }

  /// Compare the historical financial fields saved by the create transaction.
  /// This does not prove that the current cloud order is unchanged afterward.
  static bool verifyOrderOutcome(
    FrozenWireIntent intent,
    Map<String, dynamic> response, {
    required String actor,
  }) {
    if (!verifyResponse(intent, response)) return false;
    try {
      final input = jsonDecode(intent.payload);
      final outcome = response['intentOutcome'];
      if (input is! Map || input['order'] is! Map || outcome is! Map) {
        return false;
      }
      final order = input['order'] as Map;
      final saleDate =
          order['saleDate'] is String
              ? DateTime.tryParse(order['saleDate'] as String)?.toUtc()
              : null;
      final savedSaleDate =
          outcome['saleDate'] is String
              ? DateTime.tryParse(outcome['saleDate'] as String)?.toUtc()
              : null;
      if (saleDate == null ||
          savedSaleDate == null ||
          saleDate != savedSaleDate) {
        return false;
      }
      if (input['expectedActorUid'] != actor ||
          outcome['orderId'] != input['orderId'] ||
          outcome['shopId'] != order['shopId'] ||
          outcome['invoiceId'] != order['invoiceId'] ||
          outcome['customerId'] != order['customerId'] ||
          outcome['customerName'] != order['customerName'] ||
          outcome['customerPhone'] != order['customerPhone'] ||
          outcome['branchId'] != order['branchId'] ||
          outcome['branchName'] != order['branchName'] ||
          outcome['tableNumber'] != order['tableNumber'] ||
          outcome['orderType'] != order['orderType'] ||
          outcome['notes'] != order['notes'] ||
          outcome['reviewToken'] != order['reviewToken'] ||
          outcome['source'] != order['source'] ||
          outcome['createdBy'] != actor ||
          outcome['loyaltyRedeemed'] != (order['loyaltyRedeemed'] ?? false) ||
          outcome['currency'] != order['currency'] ||
          order['currencyDecimalPlaces'] is! int ||
          outcome['currencyDecimalPlaces'] != order['currencyDecimalPlaces'] ||
          outcome['subtotal'] != order['subtotal'] ||
          outcome['discountAmount'] != order['discountAmount'] ||
          outcome['tax'] != order['tax'] ||
          outcome['serviceCharge'] != (order['serviceCharge'] ?? 0) ||
          outcome['deliveryFee'] != (order['deliveryFee'] ?? 0) ||
          outcome['serviceChargePercent'] !=
              (order['serviceChargePercent'] ?? 0) ||
          outcome['exchangeRate'] != order['exchangeRate'] ||
          outcome['totalAmount'] != order['totalAmount'] ||
          outcome['paidAmount'] != order['paidAmount'] ||
          outcome['dueAmount'] != order['dueAmount'] ||
          outcome['status'] != order['status'] ||
          outcome['fulfillmentStatus'] != order['fulfillmentStatus'] ||
          outcome['initialPaymentId'] != input['initialPaymentId'] ||
          outcome['initialPaidAmount'] != input['initialPaidAmount']) {
        return false;
      }
      bool fieldsMatch(dynamic left, dynamic right, List<String> keys) =>
          left is Map &&
          right is Map &&
          keys.every((key) => left[key] == right[key]);
      bool listMatch(dynamic left, dynamic right, List<String> keys) =>
          left is List &&
          right is List &&
          left.length == right.length &&
          List.generate(
            left.length,
            (i) => fieldsMatch(left[i], right[i], keys),
          ).every((ok) => ok);
      if (!listMatch(order['items'], outcome['items'], [
            'productId',
            'productName',
            'productNameAr',
            'sku',
            'variationId',
            'variationName',
            'note',
            'quantity',
            'unitPrice',
            'discount',
            'total',
            'cost',
          ]) ||
          !listMatch(order['tenderBreakdown'], outcome['tenders'], [
            'kind',
            'currency',
            'amount',
            'amountInBase',
          ])) {
        return false;
      }
      final sourcePayments = order['payments'];
      final savedPayments = outcome['payments'];
      if (sourcePayments is! List ||
          savedPayments is! List ||
          sourcePayments.length != savedPayments.length) {
        return false;
      }
      for (var i = 0; i < sourcePayments.length; i++) {
        final source = sourcePayments[i], saved = savedPayments[i];
        if (!fieldsMatch(source, saved, [
              'id',
              'amount',
              'method',
              'cashierLocalId',
              'cashierName',
              'notes',
            ]) ||
            saved['recordedBy'] != actor ||
            source['paidAt'] is! String ||
            saved['paidAt'] is! String) {
          return false;
        }
        final a = DateTime.tryParse(source['paidAt'] as String)?.toUtc(),
            b = DateTime.tryParse(saved['paidAt'] as String)?.toUtc();
        if (a == null || b == null || a != b) return false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }
}

class FrozenWireIntent {
  const FrozenWireIntent({required this.payload, required this.fingerprint});
  final String payload;
  final String fingerprint;
  Map<String, dynamic> get envelope => {
    'idempotencyProtocol': ExactWireIntentStore.protocol,
    'payload': payload,
  };
}
