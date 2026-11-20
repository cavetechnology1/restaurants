import 'dart:convert';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../auth/permissions.dart';
import 'restaurant_floor_plan.dart';

/// A local staff-authored visit, independent of financial and kitchen records.
enum TableVisitKind { available, reserved, seated, cleaning }

class TableVisit {
  const TableVisit({
    this.kind = TableVisitKind.available,
    this.revision = 0,
    this.partySize = 0,
    this.guest = '',
    this.note = '',
    this.reservedFor,
    this.updatedAt,
  });
  final TableVisitKind kind;
  final int revision, partySize;
  final String guest, note;
  final DateTime? reservedFor, updatedAt;

  static TableVisit fromRow(Map<String, Object?> row) => TableVisit(
    kind: TableVisitKind.values.byName(row['kind'] as String),
    revision: row['sequence'] as int,
    partySize: row['party_size'] as int,
    guest: row['guest'] as String,
    note: row['note'] as String,
    reservedFor: DateTime.tryParse(row['reserved_for'] as String? ?? ''),
    updatedAt: DateTime.parse(row['created_at'] as String),
  );
}

/// Transactional local floor configuration and compare-and-set visit events.
/// No operation here writes a bill, sale, stock row, kitchen ticket or payment.
class RestaurantFloorService {
  RestaurantFloorService(this.db, {this.authorize});
  final Database db;
  final bool Function()? authorize;
  static const events = 'restaurant_floor_visits_v1';
  static const localTablesKey = 'restaurant_local_tables';

  void _guard() {
    if (authorize != null && !authorize!()) throw StateError('Session changed');
  }

  Future<void> _actor(DatabaseExecutor tx, int actorId, Permission p) async {
    _guard();
    final rows = await tx.query(
      'users',
      where: 'id=? AND is_active=1',
      whereArgs: [actorId],
    );
    if (rows.length != 1 || !roleCan(rows.single['role'] as String?, p)) {
      throw StateError('Floor permission required');
    }
    _guard();
  }

  Future<bool> _exists(DatabaseExecutor tx, String table) async =>
      (await tx.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name=?",
        [table],
      )).isNotEmpty;

  Future<String?> _preference(DatabaseExecutor tx, String key) async {
    final rows = await tx.query(
      'app_settings',
      where: 'key=?',
      whereArgs: [key],
    );
    return rows.isEmpty ? null : rows.single['value'] as String;
  }

  Future<List<String>> _tables(DatabaseExecutor tx) async {
    final cloudEnabled = await _preference(tx, 'restaurant_enabled') == '1';
    final cloud = await _preference(tx, 'restaurant_tables');
    final raw =
        cloudEnabled && cloud != null && (jsonDecode(cloud) as List).isNotEmpty
            ? cloud
            : await _preference(tx, localTablesKey);
    return raw == null ? [] : (jsonDecode(raw) as List).cast<String>();
  }

  Future<TableVisit> _visit(DatabaseExecutor tx, String table) async {
    if (!await _exists(tx, events)) return const TableVisit();
    final rows = await tx.query(
      events,
      where: 'table_label=?',
      whereArgs: [table],
      orderBy: 'sequence DESC',
      limit: 1,
    );
    return rows.isEmpty ? const TableVisit() : TableVisit.fromRow(rows.single);
  }

  Future<bool> _hasBill(DatabaseExecutor tx, String table) async {
    final rows = await tx.query(
      'table_tabs',
      where: 'table_name=?',
      whereArgs: [table],
    );
    return rows.any(
      (row) => (jsonDecode(row['items'] as String) as List).isNotEmpty,
    );
  }

  Future<Map<String, TableVisit>> read({
    required int actorId,
    required Iterable<String> tables,
  }) => db.transaction((tx) async {
    await _actor(tx, actorId, Permission.sell);
    if (!RestaurantFloorPlan.supports(
      await _preference(tx, RestaurantFloorPlan.preferenceKey),
    )) {
      throw StateError(
        'Unsupported floor data; update or recover before service',
      );
    }
    final result = <String, TableVisit>{};
    for (final table in tables.toSet()) {
      result[table] = await _visit(tx, table);
    }
    await _actor(tx, actorId, Permission.sell);
    return result;
  });

  Future<void> saveConfiguration({
    required int actorId,
    required List<String> tables,
    required List<String> expectedTables,
    required Map<String, TablePosition> positions,
    required Map<String, TablePosition> expectedPositions,
  }) async {
    if (tables.length > 200 ||
        tables.toSet().length != tables.length ||
        tables.any(
          (t) =>
              t.trim() != t ||
              t.isEmpty ||
              t.length > 80 ||
              t.contains('\u0000'),
        )) {
      throw ArgumentError('Invalid table names');
    }
    if (!tables.toSet().containsAll(expectedTables)) {
      throw StateError('Archive tables instead of deleting their identities');
    }
    await db.transaction((tx) async {
      await _actor(tx, actorId, Permission.manageShopSettings);
      if (await _preference(tx, 'restaurant_enabled') == '1') {
        throw StateError(
          'Connected table configuration must be managed at its source',
        );
      }
      final current = await _tables(tx);
      final raw = await _preference(tx, RestaurantFloorPlan.preferenceKey);
      if (!RestaurantFloorPlan.supports(raw)) {
        throw StateError(
          'Unsupported floor data; update or recover before editing',
        );
      }
      final saved = RestaurantFloorPlan.decode(raw);
      if (!positions.keys.toSet().containsAll(saved.keys)) {
        throw StateError('Saved table positions must be retained');
      }
      // An uncertain save can be retried after its complete desired state committed.
      if (jsonEncode(current) == jsonEncode(tables) &&
          RestaurantFloorPlan.encode(saved) ==
              RestaurantFloorPlan.encode(positions)) {
        await _actor(tx, actorId, Permission.manageShopSettings);
        return;
      }
      if (jsonEncode(current) != jsonEncode(expectedTables) ||
          RestaurantFloorPlan.encode(saved) !=
              RestaurantFloorPlan.encode(expectedPositions)) {
        throw StateError('Floor changed; refresh before editing');
      }
      for (final table in tables) {
        final visit = await _visit(tx, table);
        final seats = positions[table]?.seats ?? 0;
        if (seats > 0 &&
            visit.partySize > seats &&
            (visit.kind == TableVisitKind.seated ||
                visit.kind == TableVisitKind.reserved)) {
          throw StateError(
            'Configured seats cannot be fewer than the current party',
          );
        }
        if ((positions[table]?.archived ?? false) &&
            !(saved[table]?.archived ?? false)) {
          if (await _hasBill(tx, table) ||
              visit.kind != TableVisitKind.available) {
            throw StateError('Finish the table visit before archiving');
          }
        }
      }
      for (final entry
          in {
            localTablesKey: jsonEncode(tables),
            RestaurantFloorPlan.preferenceKey: RestaurantFloorPlan.encode(
              positions,
            ),
          }.entries) {
        await tx.insert('app_settings', {
          'key': entry.key,
          'value': entry.value,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await _actor(tx, actorId, Permission.manageShopSettings);
    });
  }

  Future<void> mark({
    required int actorId,
    required String table,
    required String operationId,
    required int expectedRevision,
    required TableVisitKind kind,
    int partySize = 0,
    String guest = '',
    String note = '',
    DateTime? reservedFor,
  }) async {
    if (operationId.isEmpty ||
        operationId.length > 200 ||
        operationId.contains('\u0000') ||
        partySize < 0 ||
        partySize > 30 ||
        guest.length > 100 ||
        note.length > 300 ||
        guest.contains('\u0000') ||
        note.contains('\u0000') ||
        ((kind == TableVisitKind.seated || kind == TableVisitKind.reserved) &&
            partySize < 1) ||
        (kind == TableVisitKind.reserved && reservedFor == null) ||
        (kind != TableVisitKind.reserved && reservedFor != null)) {
      throw ArgumentError('Invalid table visit');
    }
    final payload = jsonEncode([
      actorId,
      table,
      expectedRevision,
      kind.name,
      partySize,
      guest,
      note,
      reservedFor?.toUtc().toIso8601String(),
    ]);
    await db.transaction((tx) async {
      await _actor(tx, actorId, Permission.sell);
      await tx.execute(
        '''CREATE TABLE IF NOT EXISTS $events (
        sequence INTEGER PRIMARY KEY AUTOINCREMENT, operation_id TEXT NOT NULL UNIQUE,
        payload TEXT NOT NULL, table_label TEXT NOT NULL, kind TEXT NOT NULL,
        party_size INTEGER NOT NULL, guest TEXT NOT NULL, note TEXT NOT NULL,
        reserved_for TEXT, actor_id INTEGER NOT NULL, created_at TEXT NOT NULL)''',
      );
      await tx.execute(
        'CREATE INDEX IF NOT EXISTS ${events}_table ON $events(table_label,sequence)',
      );
      for (final action in ['UPDATE', 'DELETE']) {
        await tx.execute(
          '''CREATE TRIGGER IF NOT EXISTS ${events}_${action.toLowerCase()}
          BEFORE $action ON $events BEGIN SELECT RAISE(ABORT,'Immutable floor visits'); END''',
        );
      }
      final old = await tx.query(
        events,
        where: 'operation_id=?',
        whereArgs: [operationId],
      );
      if (old.isNotEmpty) {
        if (old.single['payload'] != payload) {
          throw StateError('Visit operation conflict');
        }
        await _actor(tx, actorId, Permission.sell);
        return;
      }
      if (!(await _tables(tx)).contains(table)) {
        throw StateError('Table is no longer configured');
      }
      final rawLayout = await _preference(
        tx,
        RestaurantFloorPlan.preferenceKey,
      );
      if (!RestaurantFloorPlan.supports(rawLayout)) {
        throw StateError(
          'Unsupported floor data; update or recover before service',
        );
      }
      final position = RestaurantFloorPlan.decode(rawLayout)[table];
      if (position?.archived ?? false) throw StateError('Table is archived');
      if ((await _visit(tx, table)).revision != expectedRevision) {
        throw StateError('Visit changed; refresh before acting');
      }
      if (kind != TableVisitKind.seated && await _hasBill(tx, table)) {
        throw StateError('Settle the open bill before changing availability');
      }
      final seats = position?.seats ?? 0;
      if (seats > 0 && partySize > seats) {
        throw StateError('Party exceeds configured seats');
      }
      await tx.insert(events, {
        'operation_id': operationId,
        'payload': payload,
        'table_label': table,
        'kind': kind.name,
        'party_size': partySize,
        'guest': guest.trim(),
        'note': note.trim(),
        'reserved_for': reservedFor?.toUtc().toIso8601String(),
        'actor_id': actorId,
        'created_at': DateTime.now().toUtc().toIso8601String(),
      });
      await _actor(tx, actorId, Permission.sell);
    });
  }
}
