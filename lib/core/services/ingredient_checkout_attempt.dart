import 'dart:convert';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uuid/uuid.dart';

class IngredientCheckoutAttempt {
  const IngredientCheckoutAttempt({
    required this.requestKey,
    required this.scope,
    required this.payload,
    this.orderId,
    this.abandonedAt,
    this.abandonedBy,
    this.abandonedReason,
  });
  final String requestKey, scope, payload;
  final int? orderId, abandonedBy;
  final String? abandonedAt, abandonedReason;
  factory IngredientCheckoutAttempt.fromMap(Map<String, Object?> row) =>
      IngredientCheckoutAttempt(
        requestKey: row['request_key'] as String,
        scope: row['scope'] as String,
        payload: row['payload'] as String,
        orderId: row['order_id'] as int?,
        abandonedAt: row['abandoned_at'] as String?,
        abandonedBy: row['abandoned_by'] as int?,
        abandonedReason: row['abandoned_reason'] as String?,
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
    final columns =
        (await txn.rawQuery(
          'PRAGMA table_info(ingredient_checkout_attempts_v1)',
        )).map((r) => r['name']).toSet();
    for (final entry
        in {
          'abandoned_at': 'TEXT',
          'abandoned_by': 'INTEGER',
          'abandoned_reason': 'TEXT',
        }.entries) {
      if (!columns.contains(entry.key)) {
        await txn.execute(
          'ALTER TABLE ingredient_checkout_attempts_v1 ADD COLUMN ${entry.key} ${entry.value}',
        );
      }
    }
    await txn.execute(
      'DROP INDEX IF EXISTS ingredient_checkout_pending_scope_v1',
    );
    await txn.execute(
      'CREATE UNIQUE INDEX ingredient_checkout_pending_scope_v1 ON ingredient_checkout_attempts_v1(scope) WHERE order_id IS NULL AND abandoned_at IS NULL',
    );
    await txn.execute(
      "CREATE TRIGGER IF NOT EXISTS ingredient_checkout_no_delete_v1 BEFORE DELETE ON ingredient_checkout_attempts_v1 BEGIN SELECT RAISE(ABORT,'Checkout history cannot be discarded'); END",
    );
    await txn.execute(
      'DROP TRIGGER IF EXISTS ingredient_checkout_immutable_v1',
    );
    await txn.execute(
      """CREATE TRIGGER ingredient_checkout_immutable_v1 BEFORE UPDATE ON ingredient_checkout_attempts_v1
      WHEN COALESCE((OLD.order_id IS NULL AND OLD.abandoned_at IS NULL AND OLD.abandoned_by IS NULL AND OLD.abandoned_reason IS NULL
      AND NEW.request_key=OLD.request_key AND NEW.scope=OLD.scope AND NEW.payload=OLD.payload AND NEW.created_at=OLD.created_at
      AND ((NEW.order_id IS NOT NULL AND NEW.abandoned_at IS NULL AND NEW.abandoned_by IS NULL AND NEW.abandoned_reason IS NULL)
        OR (NEW.order_id IS NULL AND length(NEW.abandoned_at)>0 AND NEW.abandoned_by>0 AND length(trim(NEW.abandoned_reason))>0))),0)=0
      BEGIN SELECT RAISE(ABORT,'Immutable checkout payload or terminal state'); END""",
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
      final journalExists = await txn.rawQuery(
        "SELECT name FROM sqlite_master WHERE name='ingredient_payment_journal_v1'",
      );
      if (journalExists.isNotEmpty &&
          (await txn.query(
            'ingredient_payment_journal_v1',
            where: 'terminal_kind IS NULL',
          )).isNotEmpty) {
        throw StateError('UNRESOLVED_PAYMENT_JOURNAL');
      }
      final pending = await txn.query(
        'ingredient_checkout_attempts_v1',
        where: 'scope=? AND order_id IS NULL AND abandoned_at IS NULL',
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
      where: 'scope=? AND order_id IS NULL AND abandoned_at IS NULL',
      whereArgs: [scope],
    );
    return rows.isEmpty ? null : IngredientCheckoutAttempt.fromMap(rows.single);
  }

  Future<List<IngredientCheckoutAttempt>> pendingAll() async {
    await ensureSchema();
    return List.unmodifiable(
      (await database.query(
        'ingredient_checkout_attempts_v1',
        where: 'order_id IS NULL AND abandoned_at IS NULL',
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
      if (attempt.abandonedAt != null) {
        throw StateError('Checkout was abandoned');
      }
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

  /// Releases only a proven uncommitted attempt. No order/refund/stock mutation.
  Future<IngredientCheckoutAttempt> abandon({
    required String expectedRequestKey,
    required String expectedPayload,
    required int actorId,
    required String reason,
  }) async {
    _identity(expectedRequestKey);
    _identity(reason);
    if (actorId <= 0) throw ArgumentError('Invalid actor');
    final canonical = canonicalPayload(expectedPayload);
    if ((jsonDecode(canonical) as Map)['userId'] != actorId) {
      throw StateError('Checkout actor mismatch');
    }
    await ensureSchema();
    return database.transaction((txn) async {
      final journalExists = await txn.rawQuery(
        "SELECT name FROM sqlite_master WHERE name='ingredient_payment_journal_v1'",
      );
      if (journalExists.isNotEmpty &&
          (await txn.query(
            'ingredient_payment_journal_v1',
            where: 'request_key=?',
            whereArgs: [expectedRequestKey],
          )).isNotEmpty) {
        throw StateError('PAYMENT_JOURNAL_REVIEW_REQUIRED');
      }

      final rows = await txn.query(
        'ingredient_checkout_attempts_v1',
        where: 'request_key=?',
        whereArgs: [expectedRequestKey],
      );
      if (rows.length != 1) throw StateError('Unknown checkout attempt');
      final attempt = IngredientCheckoutAttempt.fromMap(rows.single);
      if (attempt.payload != canonical || attempt.orderId != null) {
        throw StateError('Checkout terminal conflict');
      }
      final hasMappingTable = await txn.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name='restaurant_sale_requests_v1'",
      );
      if (hasMappingTable.isNotEmpty &&
          (await txn.query(
            'restaurant_sale_requests_v1',
            columns: ['request_key'],
            where: 'request_key=?',
            whereArgs: [expectedRequestKey],
          )).isNotEmpty) {
        throw StateError('Checkout receipt exists or needs reconciliation');
      }
      if (attempt.abandonedAt != null) {
        if (attempt.abandonedBy != actorId ||
            attempt.abandonedReason != reason) {
          throw StateError('Abandon metadata conflict');
        }
        return attempt;
      }
      final when = DateTime.now().toUtc().toIso8601String();
      await txn.update(
        'ingredient_checkout_attempts_v1',
        {
          'abandoned_at': when,
          'abandoned_by': actorId,
          'abandoned_reason': reason,
        },
        where: 'request_key=? AND order_id IS NULL AND abandoned_at IS NULL',
        whereArgs: [expectedRequestKey],
      );
      return IngredientCheckoutAttempt(
        requestKey: attempt.requestKey,
        scope: attempt.scope,
        payload: attempt.payload,
        abandonedAt: when,
        abandonedBy: actorId,
        abandonedReason: reason,
      );
    });
  }
}
