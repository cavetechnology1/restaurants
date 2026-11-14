import 'dart:convert';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import '../auth/permissions.dart';
import 'local_kitchen_fulfillment.dart';
import 'local_kitchen_ticket.dart';

class RestaurantTableStatus {
  const RestaurantTableStatus({
    this.billId,
    this.queued = 0,
    this.preparing = 0,
    this.ready = 0,
    this.waiterAttention = false,
    this.billRequested = false,
    this.waiterRevision = 0,
    this.billRevision = 0,
  });
  final String? billId;
  final int queued, preparing, ready;
  final int waiterRevision, billRevision;
  final bool waiterAttention, billRequested;
}

/// Read-only current-session projection and explicit staff-authored signals.
/// Signals are not customer calls, payment facts, or inventory operations.
class RestaurantTableStatusStore {
  RestaurantTableStatusStore(this.db, {this.authorize});
  final Database db;
  final bool Function()? authorize;
  static const signals = 'restaurant_table_signals_v1';
  void _guard() {
    if (authorize != null && !authorize!()) throw StateError('Session changed');
  }

  Future<void> _actor(DatabaseExecutor tx, int actorId) async {
    _guard();
    final rows = await tx.query(
      'users',
      where: 'id=? AND is_active=1',
      whereArgs: [actorId],
    );
    if (rows.length != 1 ||
        !roleCan(rows.single['role'] as String?, Permission.sell)) {
      throw StateError('Table service permission required');
    }
    _guard();
  }

  Future<bool> _exists(DatabaseExecutor tx, String name) async =>
      (await tx.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name=?",
        [name],
      )).isNotEmpty;

  Future<Map<String, RestaurantTableStatus>> read({
    required int actorId,
    required Iterable<String> tables,
  }) async {
    final names = tables.toSet().toList(growable: false);
    return db.transaction((tx) async {
      await _actor(tx, actorId);
      final hasSignals = await _exists(tx, signals);
      final result = <String, RestaurantTableStatus>{};
      for (final label in names) {
        final bill = await LocalKitchenFulfillmentStore(
          db,
        ).activeInTransaction(tx, label);
        if (bill == null) {
          result[label] = const RestaurantTableStatus();
          continue;
        }
        final counts = <String, int>{};
        if (await _exists(tx, LocalKitchenTicketStore.tickets)) {
          final rows = await tx.rawQuery(
            '''SELECT e.status,COUNT(*) AS n
            FROM ${LocalKitchenTicketStore.tickets} t
            JOIN ${LocalKitchenTicketStore.events} e ON e.ticket_id=t.ticket_id
            WHERE t.bill_id=? AND e.version=(SELECT MAX(x.version)
              FROM ${LocalKitchenTicketStore.events} x WHERE x.ticket_id=t.ticket_id)
            GROUP BY e.status''',
            [bill.billId],
          );
          for (final r in rows) {
            counts[r['status'] as String] = r['n'] as int;
          }
        }
        final flags = <String, bool>{};
        final revisions = <String, int>{};
        if (hasSignals) {
          for (final kind in ['waiter', 'bill']) {
            final rows = await tx.query(
              signals,
              where: 'bill_id=? AND kind=?',
              whereArgs: [bill.billId, kind],
              orderBy: 'sequence DESC',
              limit: 1,
            );
            if (rows.isNotEmpty) {
              flags[kind] = rows.single['enabled'] == 1;
              revisions[kind] = rows.single['sequence'] as int;
            }
          }
        }
        result[label] = RestaurantTableStatus(
          billId: bill.billId,
          queued: counts['queued'] ?? 0,
          preparing: counts['preparing'] ?? 0,
          ready: counts['ready'] ?? 0,
          waiterAttention: flags['waiter'] ?? false,
          billRequested: flags['bill'] ?? false,
          waiterRevision: revisions['waiter'] ?? 0,
          billRevision: revisions['bill'] ?? 0,
        );
      }
      await _actor(tx, actorId);
      return result;
    });
  }

  Future<void> mark({
    required int actorId,
    required String tableLabel,
    required String expectedBillId,
    required String operationId,
    required String kind,
    required bool enabled,
    required int expectedRevision,
  }) async {
    if (!['waiter', 'bill'].contains(kind) ||
        operationId.isEmpty ||
        operationId.length > 200 ||
        operationId.contains('\u0000')) {
      throw ArgumentError('Invalid signal');
    }
    final payload = jsonEncode([
      actorId,
      tableLabel,
      expectedBillId,
      kind,
      enabled,
      expectedRevision,
    ]);
    await db.transaction((tx) async {
      await _actor(tx, actorId);
      await tx.execute('''CREATE TABLE IF NOT EXISTS $signals(
        sequence INTEGER PRIMARY KEY AUTOINCREMENT, operation_id TEXT NOT NULL UNIQUE,
        payload TEXT NOT NULL, bill_id TEXT NOT NULL, table_label TEXT NOT NULL,
        kind TEXT NOT NULL CHECK(kind IN ('waiter','bill')),
        enabled INTEGER NOT NULL CHECK(enabled IN (0,1)),
        actor_id INTEGER NOT NULL, created_at TEXT NOT NULL)''');
      await tx.execute(
        'CREATE INDEX IF NOT EXISTS ${signals}_bill ON $signals(bill_id,kind,sequence)',
      );
      for (final action in ['UPDATE', 'DELETE']) {
        await tx.execute(
          '''CREATE TRIGGER IF NOT EXISTS ${signals}_${action.toLowerCase()}
          BEFORE $action ON $signals BEGIN SELECT RAISE(ABORT,'Immutable staff signals'); END''',
        );
      }
      final old = await tx.query(
        signals,
        where: 'operation_id=?',
        whereArgs: [operationId],
      );
      if (old.isNotEmpty) {
        if (old.single['payload'] != payload) {
          throw StateError('Signal operation conflict');
        }
        await _actor(tx, actorId);
        return;
      }
      final bill = await LocalKitchenFulfillmentStore(
        db,
      ).activeInTransaction(tx, tableLabel);
      if (bill == null || bill.billId != expectedBillId) {
        throw StateError('Table session changed');
      }
      final latest = await tx.query(
        signals,
        where: 'bill_id=? AND kind=?',
        whereArgs: [expectedBillId, kind],
        orderBy: 'sequence DESC',
        limit: 1,
      );
      if ((latest.isEmpty ? 0 : latest.single['sequence']) !=
          expectedRevision) {
        throw StateError('Staff signal changed; refresh before acting');
      }
      await tx.insert(signals, {
        'operation_id': operationId,
        'payload': payload,
        'bill_id': expectedBillId,
        'table_label': tableLabel,
        'kind': kind,
        'enabled': enabled ? 1 : 0,
        'actor_id': actorId,
        'created_at': DateTime.now().toUtc().toIso8601String(),
      });
      await _actor(tx, actorId);
    });
  }
}
