import 'dart:convert';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uuid/uuid.dart';

class IngredientCheckoutAttempt {
  const IngredientCheckoutAttempt({
    required this.requestKey,
    required this.scope,
    required this.payload,
    this.orderId,
  });
  final String requestKey, scope, payload;
  final int? orderId;
  factory IngredientCheckoutAttempt.fromMap(Map<String, Object?> row) =>
      IngredientCheckoutAttempt(
        requestKey: row['request_key'] as String,
        scope: row['scope'] as String,
        payload: row['payload'] as String,
        orderId: row['order_id'] as int?,
      );
}

/// Dormant durable local checkout intent. A pending payload cannot be replaced,
/// deleted, or marked completed without a matching durable sale receipt.
/// Scope is assigned by the trusted coordinator (not user-editable UI input).
class IngredientCheckoutAttemptStore {
  IngredientCheckoutAttemptStore(this.database);
  final Database database;
  static const _uuid = Uuid();
  static void _identity(String value) {
    if (value.trim().isEmpty ||
        value.length > 200 ||
        value.contains('\u0000')) {
      throw ArgumentError('Invalid checkout identity');
    }
  }

  static String canonicalPayload(String payload) {
    if (payload.length > 1000000) {
      throw ArgumentError('Checkout payload too large');
    }
    final decoded = jsonDecode(payload);
    if (decoded is! Map<String, dynamic> || decoded['version'] != 1) {
      throw ArgumentError('Unsupported checkout payload');
    }
    Object? canonical(Object? value, int depth) {
      if (depth > 30) throw ArgumentError('Checkout payload too deep');
      if (value is Map<String, dynamic>) {
        final keys = value.keys.toList()..sort();
        return {for (final key in keys) key: canonical(value[key], depth + 1)};
      }
      if (value is List) {
        return value.map((v) => canonical(v, depth + 1)).toList();
      }
      if (value is num && !value.isFinite) {
        throw ArgumentError('Invalid checkout number');
      }
      return value;
    }

    return jsonEncode(canonical(decoded, 0));
  }

  Future<void> ensureSchema() => database.transaction((txn) async {
    await txn.execute(
      '''CREATE TABLE IF NOT EXISTS ingredient_checkout_attempts_v1(
      request_key TEXT PRIMARY KEY, scope TEXT NOT NULL, payload TEXT NOT NULL,
      order_id INTEGER UNIQUE REFERENCES orders(id),created_at TEXT NOT NULL)''',
    );
    await txn.execute(
      'CREATE UNIQUE INDEX IF NOT EXISTS ingredient_checkout_pending_scope_v1 ON ingredient_checkout_attempts_v1(scope) WHERE order_id IS NULL',
    );
    await txn.execute(
      "CREATE TRIGGER IF NOT EXISTS ingredient_checkout_no_delete_v1 BEFORE DELETE ON ingredient_checkout_attempts_v1 BEGIN SELECT RAISE(ABORT,'Unresolved checkout cannot be discarded'); END",
    );
    await txn.execute(
      "CREATE TRIGGER IF NOT EXISTS ingredient_checkout_immutable_v1 BEFORE UPDATE ON ingredient_checkout_attempts_v1 WHEN NOT (OLD.order_id IS NULL AND NEW.order_id IS NOT NULL AND NEW.request_key=OLD.request_key AND NEW.scope=OLD.scope AND NEW.payload=OLD.payload AND NEW.created_at=OLD.created_at) BEGIN SELECT RAISE(ABORT,'Immutable checkout payload'); END",
    );
  });
  Future<IngredientCheckoutAttempt> prepare({
    required String scope,
    required String payload,
  }) async {
    _identity(scope);
    final canonical = canonicalPayload(payload);
    await ensureSchema();
    return database.transaction((txn) async {
      final pending = await txn.query(
        'ingredient_checkout_attempts_v1',
        where: 'scope=? AND order_id IS NULL',
        whereArgs: [scope],
      );
      if (pending.isNotEmpty) {
        final attempt = IngredientCheckoutAttempt.fromMap(pending.single);
        if (attempt.payload != canonical) {
          throw StateError('Unresolved checkout has different payload');
        }
        return attempt;
      }
      final row = <String, Object?>{
        'request_key': _uuid.v4(),
        'scope': scope,
        'payload': canonical,
        'created_at': DateTime.now().toUtc().toIso8601String(),
      };
      await txn.insert('ingredient_checkout_attempts_v1', row);
      return IngredientCheckoutAttempt.fromMap(row);
    });
  }

  Future<IngredientCheckoutAttempt?> pending(String scope) async {
    _identity(scope);
    await ensureSchema();
    final rows = await database.query(
      'ingredient_checkout_attempts_v1',
      where: 'scope=? AND order_id IS NULL',
      whereArgs: [scope],
    );
    return rows.isEmpty ? null : IngredientCheckoutAttempt.fromMap(rows.single);
  }

  Future<List<IngredientCheckoutAttempt>> pendingAll() async {
    await ensureSchema();
    return List.unmodifiable(
      (await database.query(
        'ingredient_checkout_attempts_v1',
        where: 'order_id IS NULL',
        orderBy: 'created_at,request_key',
      )).map(IngredientCheckoutAttempt.fromMap),
    );
  }

  Future<IngredientCheckoutAttempt> markCommitted({
    required String requestKey,
    required int orderId,
    required String expectedManifest,
  }) async {
    _identity(requestKey);
    if (orderId <= 0) throw ArgumentError('Invalid receipt');
    await ensureSchema();
    return database.transaction((txn) async {
      final rows = await txn.query(
        'ingredient_checkout_attempts_v1',
        where: 'request_key=?',
        whereArgs: [requestKey],
      );
      if (rows.length != 1) throw StateError('Unknown checkout attempt');
      final attempt = IngredientCheckoutAttempt.fromMap(rows.single);
      if (attempt.orderId != null && attempt.orderId != orderId) {
        throw StateError('Checkout receipt conflict');
      }
      final linked = await txn.rawQuery(
        '''SELECT r.order_id FROM restaurant_sale_requests_v1 r JOIN orders o ON o.id=r.order_id WHERE r.request_key=? AND r.order_id=? AND r.manifest=?''',
        [requestKey, orderId, expectedManifest],
      );
      if (linked.length != 1) {
        throw StateError('Matching durable checkout receipt required');
      }
      if (attempt.orderId == null) {
        await txn.update(
          'ingredient_checkout_attempts_v1',
          {'order_id': orderId},
          where: 'request_key=? AND order_id IS NULL',
          whereArgs: [requestKey],
        );
      }
      return IngredientCheckoutAttempt(
        requestKey: attempt.requestKey,
        scope: attempt.scope,
        payload: attempt.payload,
        orderId: orderId,
      );
    });
  }
}
