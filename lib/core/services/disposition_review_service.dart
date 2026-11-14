import 'dart:convert';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import '../auth/permissions.dart';

/// Observations about a whole persisted sale line, NOT a stock or refund action.
/// Repeated independent reviews may coexist; they are not additive quantities.
class DispositionReviewService {
  DispositionReviewService(this.db);
  final Database db;
  static const states = ['unknown', 'unprepared', 'prepared', 'discarded'];
  static const decisions = ['needs_review', 'retain_consumption'];

  Future<void> ensureSchema() async {
    await db.execute(
      '''CREATE TABLE IF NOT EXISTS disposition_reviews_v1(
      operation_key TEXT PRIMARY KEY, actor_id INTEGER NOT NULL,
      actor_name TEXT NOT NULL, order_id INTEGER NOT NULL, item_id INTEGER NOT NULL,
      snapshot TEXT NOT NULL, preparation TEXT NOT NULL, decision TEXT NOT NULL,
      reason TEXT NOT NULL, payload TEXT NOT NULL, created_at TEXT NOT NULL)''',
    );
    for (final action in ['UPDATE', 'DELETE']) {
      await db.execute(
        'CREATE TRIGGER IF NOT EXISTS disposition_reviews_${action.toLowerCase()} BEFORE $action ON disposition_reviews_v1 BEGIN SELECT RAISE(ABORT,\'Immutable disposition review\'); END',
      );
    }
  }

  Future<Map<String, Object?>> _actor(DatabaseExecutor tx, int actorId) async {
    final rows = await tx.query(
      'users',
      where: 'id=? AND is_active=1',
      whereArgs: [actorId],
    );
    if (rows.length != 1 ||
        !roleCan(rows.single['role'] as String?, Permission.manageCatalog)) {
      throw StateError(
        'Disposition review requires an active owner or manager',
      );
    }
    return rows.single;
  }

  Future<List<Map<String, Object?>>> items(int actorId) async {
    await _actor(db, actorId);
    return db.rawQuery(
      'SELECT i.* FROM order_items i JOIN orders o ON o.id=i.order_id ORDER BY i.id DESC LIMIT 100',
    );
  }

  Future<List<Map<String, Object?>>> history(int actorId) async {
    await _actor(db, actorId);
    await ensureSchema();
    return db.query(
      'disposition_reviews_v1',
      orderBy: 'created_at DESC, operation_key DESC',
      limit: 100,
    );
  }

  Future<void> record({
    required String operationKey,
    required int actorId,
    required int orderId,
    required int itemId,
    required String preparation,
    required String decision,
    required String reason,
  }) async {
    if (!RegExp(r'^[A-Za-z0-9_-]{8,100}$').hasMatch(operationKey) ||
        !states.contains(preparation) ||
        !decisions.contains(decision) ||
        reason.trim().isEmpty ||
        reason.trim().length > 200 ||
        reason.contains('\u0000')) {
      throw ArgumentError('Invalid review');
    }
    final payload = jsonEncode([
      actorId,
      orderId,
      itemId,
      preparation,
      decision,
      reason.trim(),
    ]);
    await ensureSchema();
    await db.transaction((tx) async {
      final actor = await _actor(tx, actorId);
      final old = await tx.query(
        'disposition_reviews_v1',
        where: 'operation_key=?',
        whereArgs: [operationKey],
      );
      if (old.isNotEmpty) {
        if (old.single['payload'] != payload) {
          throw StateError('Review key conflict');
        }
        return;
      }
      final rows = await tx.rawQuery(
        'SELECT i.* FROM order_items i JOIN orders o ON o.id=i.order_id WHERE i.id=? AND i.order_id=?',
        [itemId, orderId],
      );
      if (rows.length != 1) {
        throw StateError('Original sale item missing or mismatched');
      }
      await tx.insert('disposition_reviews_v1', {
        'operation_key': operationKey,
        'actor_id': actorId,
        'actor_name': actor['display_name'],
        'order_id': orderId,
        'item_id': itemId,
        'snapshot': jsonEncode(rows.single),
        'preparation': preparation,
        'decision': decision,
        'reason': reason.trim(),
        'payload': payload,
        'created_at': DateTime.now().toUtc().toIso8601String(),
      });
    });
  }
}
