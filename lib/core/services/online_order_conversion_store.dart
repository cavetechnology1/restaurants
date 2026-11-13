import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Local preparation only. This is NOT a server claim or permission to sell an
/// online order. Two tills can stage the same order: a Shops-side atomic claim
/// and explicit stock handoff are required before either may finalize it.
///
/// The source snapshot stays immutable, separate from POS sales. Staging never
/// creates an order, changes stock, cancels the source or calls the network.
class OnlineOrderConversionStore {
  OnlineOrderConversionStore(this.db);
  final Database db;

  static const schema = '''
    CREATE TABLE IF NOT EXISTS online_order_conversion_intents (
      shop_id TEXT NOT NULL,
      source_order_id TEXT NOT NULL,
      operation_id TEXT NOT NULL UNIQUE,
      source_snapshot TEXT NOT NULL,
      source_fingerprint TEXT NOT NULL,
      status TEXT NOT NULL CHECK (status = 'awaiting_server_claim'),
      created_at TEXT NOT NULL DEFAULT (datetime('now')),
      PRIMARY KEY (shop_id, source_order_id)
    )
  ''';

  /// Retrying an identical source returns the original durable intent. A
  /// changed source cannot silently replace an intent that a cashier reviewed.
  /// Source versions, payment/stock state and branch must be included in the
  /// snapshot by the eventual caller; they cannot be inferred from a local cart.
  Future<OnlineOrderConversionIntent> stage({
    required String shopId,
    required String sourceOrderId,
    required Map<String, Object?> sourceSnapshot,
  }) async {
    _checkId(shopId);
    _checkId(sourceOrderId);
    if (sourceSnapshot.isEmpty) {
      throw ArgumentError('A source snapshot is required');
    }
    final snapshot = jsonEncode(_canonical(sourceSnapshot));
    final fingerprint = sha256.convert(utf8.encode(snapshot)).toString();
    // Array encoding avoids ambiguous concatenations of shop/order IDs.
    final operationId =
        'conversion_${sha256.convert(utf8.encode(jsonEncode(['cave-restaurants-online-order-v1', shopId, sourceOrderId])))}';
    return db.transaction((txn) async {
      await txn.execute(schema);
      final existing = await txn.query(
        'online_order_conversion_intents',
        where: 'shop_id = ? AND source_order_id = ?',
        whereArgs: [shopId, sourceOrderId],
      );
      if (existing.isNotEmpty) {
        final intent = OnlineOrderConversionIntent.fromRow(existing.single);
        if (intent.sourceFingerprint != fingerprint) {
          throw StateError('ONLINE_ORDER_SOURCE_CHANGED');
        }
        return intent;
      }
      await txn.insert('online_order_conversion_intents', {
        'shop_id': shopId,
        'source_order_id': sourceOrderId,
        'operation_id': operationId,
        'source_snapshot': snapshot,
        'source_fingerprint': fingerprint,
        'status': 'awaiting_server_claim',
      });
      return OnlineOrderConversionIntent.fromRow(
        (await txn.query(
          'online_order_conversion_intents',
          where: 'operation_id = ?',
          whereArgs: [operationId],
        )).single,
      );
    });
  }

  static void _checkId(String id) {
    if (id.isEmpty || id.trim() != id || id.contains('/')) {
      throw ArgumentError('A nonempty, unambiguous shop/order ID is required');
    }
  }

  static Object? _canonical(Object? value) {
    if (value is Map<String, Object?>) {
      final keys = value.keys.toList()..sort();
      return {for (final key in keys) key: _canonical(value[key])};
    }
    if (value is List) return value.map(_canonical).toList();
    if (value == null || value is String || value is bool) return value;
    if (value is num && value.isFinite) return value;
    throw ArgumentError('Snapshot must contain finite JSON values only');
  }
}

class OnlineOrderConversionIntent {
  const OnlineOrderConversionIntent({
    required this.shopId,
    required this.sourceOrderId,
    required this.operationId,
    required this.sourceSnapshotJson,
    required this.sourceFingerprint,
  });

  factory OnlineOrderConversionIntent.fromRow(Map<String, Object?> row) =>
      OnlineOrderConversionIntent(
        shopId: row['shop_id'] as String,
        sourceOrderId: row['source_order_id'] as String,
        operationId: row['operation_id'] as String,
        sourceSnapshotJson: row['source_snapshot'] as String,
        sourceFingerprint: row['source_fingerprint'] as String,
      );

  final String shopId;
  final String sourceOrderId;
  final String operationId;
  final String sourceSnapshotJson;
  final String sourceFingerprint;

  /// Explicitly fail closed until the cross-device server contract exists.
  bool get canFinalize => false;
}
