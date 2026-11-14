import 'dart:convert';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../auth/permissions.dart';
import 'local_print_queue.dart';

/// Explicit dispatch quantity, in millionths of one product unit. This is not
/// a sale, stock movement, or automatic diff of the mutable table cart.
class LocalKitchenLine {
  const LocalKitchenLine({
    required this.lineId,
    required this.productId,
    required this.name,
    required this.quantityMicros,
    this.note = '',
  });
  final String lineId;
  final int productId;
  final String name;
  final int quantityMicros;
  final String note;

  Map<String, Object> toJson() => {
    'lineId': lineId,
    'productId': productId,
    'name': name,
    'quantityMicros': quantityMicros,
    'note': note,
  };
}

class LocalKitchenTicket {
  LocalKitchenTicket({
    required this.ticketId,
    required this.billSessionId,
    required this.revision,
    required this.tableLabel,
    required this.note,
    required this.actorId,
    required this.createdAt,
    required this.status,
    required this.statusVersion,
    required List<LocalKitchenLine> lines,
  }) : lines = List.unmodifiable(lines);
  final String ticketId;
  final String billSessionId;
  final int revision;
  final String tableLabel;
  final String note;
  final int actorId;
  final String createdAt;
  final String status;
  final int statusVersion;
  final List<LocalKitchenLine> lines;
}

/// Main-process SQLite authority used by cashier dispatch and chef windows.
/// New tickets atomically freeze optional print intent, never invoke a printer
/// or change sale/stock accounting.
/// Caller must persist bill-session/line IDs and operation key before retrying.
/// A recycled table label is not a bill identity. Note/name/product changes
/// require a new line ID; prior dispatches remain visible and never disappear.
/// Cancellation records preparation disposition only: it does not subtract
/// logical sent quantity, refund money, restock, print, or change a table bill.
class LocalKitchenTicketStore {
  LocalKitchenTicketStore(this.db);
  final Database db;
  static const operations = 'local_kitchen_operations_v1';
  static const tickets = 'local_kitchen_tickets_v1';
  static const lines = 'local_kitchen_lines_v1';
  static const events = 'local_kitchen_status_v1';
  static const maxMicros = 9007199254740991;

  Future<void> ensureSchema() => db.transaction((tx) async {
    await tx.execute('''CREATE TABLE IF NOT EXISTS $operations(
      operation_id TEXT PRIMARY KEY, kind TEXT NOT NULL,
      payload TEXT NOT NULL, ticket_id TEXT NOT NULL,
      actor_id INTEGER NOT NULL, created_at TEXT NOT NULL)''');
    await tx.execute('''CREATE TABLE IF NOT EXISTS $tickets(
      ticket_id TEXT PRIMARY KEY, bill_id TEXT NOT NULL,
      revision INTEGER NOT NULL CHECK(revision>0), table_label TEXT NOT NULL,
      note TEXT NOT NULL, actor_id INTEGER NOT NULL, created_at TEXT NOT NULL,
      UNIQUE(bill_id,revision))''');
    await tx.execute('''CREATE TABLE IF NOT EXISTS $lines(
      ticket_id TEXT NOT NULL, line_id TEXT NOT NULL, product_id INTEGER NOT NULL,
      name TEXT NOT NULL, note TEXT NOT NULL,
      quantity_micros INTEGER NOT NULL CHECK(quantity_micros>0),
      PRIMARY KEY(ticket_id,line_id))''');
    await tx.execute('''CREATE TABLE IF NOT EXISTS $events(
      ticket_id TEXT NOT NULL, version INTEGER NOT NULL CHECK(version>0),
      operation_id TEXT NOT NULL UNIQUE, status TEXT NOT NULL,
      reason TEXT NOT NULL, actor_id INTEGER NOT NULL, created_at TEXT NOT NULL,
      PRIMARY KEY(ticket_id,version))''');
    for (final table in [operations, tickets, lines, events]) {
      for (final action in ['UPDATE', 'DELETE']) {
        await tx.execute(
          '''CREATE TRIGGER IF NOT EXISTS ${table}_${action.toLowerCase()}
          BEFORE $action ON $table BEGIN SELECT RAISE(ABORT,'Immutable kitchen history'); END''',
        );
      }
    }
    // A completed ticket's line set cannot be extended after its send event.
    await tx.execute('''CREATE TRIGGER IF NOT EXISTS ${lines}_sealed
      BEFORE INSERT ON $lines WHEN EXISTS(
        SELECT 1 FROM $events WHERE ticket_id=NEW.ticket_id)
      BEGIN SELECT RAISE(ABORT,'Sealed kitchen ticket'); END''');
  });

  String _text(String value, int max, {bool empty = false}) {
    if ((!empty && value.trim().isEmpty) ||
        value.length > max ||
        value.contains('\u0000')) {
      throw ArgumentError('Invalid kitchen text');
    }
    return value;
  }

  Future<String> _actor(DatabaseExecutor tx, int actorId) async {
    final rows = await tx.query(
      'users',
      where: 'id=? AND is_active=1',
      whereArgs: [actorId],
    );
    if (rows.length != 1) throw StateError('Kitchen actor unavailable');
    return rows.single['role'] as String;
  }

  Future<bool> _replay(
    DatabaseExecutor tx,
    String key,
    String kind,
    String payload,
  ) async {
    final rows = await tx.query(
      operations,
      where: 'operation_id=?',
      whereArgs: [key],
    );
    if (rows.isEmpty) return false;
    if (rows.single['kind'] != kind || rows.single['payload'] != payload) {
      throw StateError('Kitchen operation key conflict');
    }
    return true;
  }

  Future<LocalKitchenTicket> send({
    required String operationId,
    required int actorId,
    required String billSessionId,
    required int expectedRevision,
    required String tableLabel,
    required List<LocalKitchenLine> dispatch,
    String note = '',
    bool Function()? authorize,
  }) async {
    _text(operationId, 160);
    _text(billSessionId, 160);
    _text(tableLabel, 200);
    _text(note, 2000, empty: true);
    if (expectedRevision < 0 ||
        expectedRevision >= maxMicros ||
        dispatch.isEmpty ||
        dispatch.length > 500) {
      throw ArgumentError('Invalid kitchen revision or dispatch');
    }
    final snapshot = List<LocalKitchenLine>.of(dispatch)
      ..sort((a, b) => a.lineId.compareTo(b.lineId));
    final ids = <String>{};
    for (final line in snapshot) {
      _text(line.lineId, 160);
      _text(line.name, 500);
      _text(line.note, 2000, empty: true);
      if (!ids.add(line.lineId) ||
          line.productId <= 0 ||
          line.quantityMicros <= 0 ||
          line.quantityMicros > maxMicros) {
        throw ArgumentError('Invalid kitchen line');
      }
    }
    final payload = jsonEncode({
      'version': 1,
      'actorId': actorId,
      'billSessionId': billSessionId,
      'expectedRevision': expectedRevision,
      'tableLabel': tableLabel,
      'note': note,
      'lines': snapshot.map((l) => l.toJson()).toList(),
    });
    _authorize(authorize);
    await ensureSchema();
    await db.transaction(LocalPrintQueue.ensureSchemaOn);
    return db.transaction((tx) async {
      _authorize(authorize);
      final role = await _actor(tx, actorId);
      _authorize(authorize);
      if (!roleCan(role, Permission.sell)) {
        throw StateError('Kitchen send denied');
      }
      if (await _replay(tx, operationId, 'send', payload)) {
        return _load(tx, operationId, throughVersion: 1);
      }
      final latest = await tx.rawQuery(
        'SELECT MAX(revision) AS revision FROM $tickets WHERE bill_id=?',
        [billSessionId],
      );
      final revision = (latest.single['revision'] as int?) ?? 0;
      if (revision != expectedRevision) {
        throw StateError('Stale kitchen bill revision');
      }
      for (final line in snapshot) {
        final prior = await tx.rawQuery(
          '''SELECT l.* FROM $lines l
          JOIN $tickets t ON t.ticket_id=l.ticket_id WHERE t.bill_id=? AND l.line_id=?''',
          [billSessionId, line.lineId],
        );
        var cumulative = line.quantityMicros;
        for (final old in prior) {
          if (old['product_id'] != line.productId ||
              old['name'] != line.name ||
              old['note'] != line.note) {
            throw StateError('Kitchen line identity changed');
          }
          final qty = old['quantity_micros'] as int;
          if (qty <= 0 || cumulative > maxMicros - qty) {
            throw StateError('Kitchen quantity overflow');
          }
          cumulative += qty;
        }
      }
      _authorize(authorize);
      final now = DateTime.now().toUtc().toIso8601String();
      await tx.insert(operations, {
        'operation_id': operationId,
        'kind': 'send',
        'payload': payload,
        'ticket_id': operationId,
        'actor_id': actorId,
        'created_at': now,
      });
      await tx.insert(tickets, {
        'ticket_id': operationId,
        'bill_id': billSessionId,
        'revision': revision + 1,
        'table_label': tableLabel,
        'note': note,
        'actor_id': actorId,
        'created_at': now,
      });
      for (final line in snapshot) {
        await tx.insert(lines, {
          'ticket_id': operationId,
          'line_id': line.lineId,
          'product_id': line.productId,
          'name': line.name,
          'note': line.note,
          'quantity_micros': line.quantityMicros,
        });
      }
      await tx.insert(events, {
        'ticket_id': operationId,
        'version': 1,
        'operation_id': operationId,
        'status': 'queued',
        'reason': 'Explicit send',
        'actor_id': actorId,
        'created_at': now,
      });
      await LocalPrintQueue.freezeKitchenTicketOn(tx, operationId);
      final result = await _load(tx, operationId);
      _authorize(authorize);
      return result;
    });
  }

  void _authorize(bool Function()? authorize) {
    if (authorize != null && !authorize()) {
      throw StateError("Kitchen session changed");
    }
  }

  Future<LocalKitchenTicket> transition({
    required String operationId,
    required int actorId,
    required String ticketId,
    required int expectedVersion,
    required String status,
    required String reason,
    bool Function()? authorize,
  }) async {
    _text(operationId, 160);
    _text(ticketId, 160);
    _text(reason, 2000);
    if (!['preparing', 'ready', 'served', 'cancelled'].contains(status) ||
        expectedVersion < 1 ||
        expectedVersion >= maxMicros) {
      throw ArgumentError('Invalid kitchen status');
    }
    final payload = jsonEncode({
      'version': 1,
      'actorId': actorId,
      'ticketId': ticketId,
      'expectedVersion': expectedVersion,
      'status': status,
      'reason': reason,
    });
    _authorize(authorize);
    await ensureSchema();
    return db.transaction((tx) async {
      _authorize(authorize);
      final role = await _actor(tx, actorId);
      _authorize(authorize);
      if (!['owner', 'manager', 'kitchen'].contains(role) ||
          (status == 'cancelled' && role == 'kitchen')) {
        throw StateError('Kitchen transition denied');
      }
      if (await _replay(tx, operationId, 'status', payload)) {
        final result = await _load(
          tx,
          ticketId,
          throughVersion: expectedVersion + 1,
        );
        _authorize(authorize);
        return result;
      }
      final current = await _load(tx, ticketId);
      _authorize(authorize);
      if (current.statusVersion != expectedVersion) {
        throw StateError('Stale kitchen status');
      }
      final allowed = switch (current.status) {
        'queued' => ['preparing', 'cancelled'],
        'preparing' => ['ready', 'cancelled'],
        'ready' => ['served', 'cancelled'],
        _ => <String>[],
      };
      if (!allowed.contains(status)) {
        throw StateError('Invalid kitchen transition');
      }
      final now = DateTime.now().toUtc().toIso8601String();
      _authorize(authorize);
      await tx.insert(operations, {
        'operation_id': operationId,
        'kind': 'status',
        'payload': payload,
        'ticket_id': ticketId,
        'actor_id': actorId,
        'created_at': now,
      });
      _authorize(authorize);
      await tx.insert(events, {
        'ticket_id': ticketId,
        'version': expectedVersion + 1,
        'operation_id': operationId,
        'status': status,
        'reason': reason,
        'actor_id': actorId,
        'created_at': now,
      });
      _authorize(authorize);
      final result = await _load(tx, ticketId);
      _authorize(authorize);
      return result;
    });
  }

  Future<List<LocalKitchenTicket>> list({
    required int actorId,
    int? limit,
    bool activeOnly = false,
    bool Function()? authorize,
  }) async {
    if (limit != null && (limit < 1 || limit > 1000)) {
      throw ArgumentError("Invalid kitchen limit");
    }
    _authorize(authorize);
    await ensureSchema();
    return db.transaction((tx) async {
      _authorize(authorize);
      final role = await _actor(tx, actorId);
      _authorize(authorize);
      if (!roleCan(role, Permission.sell) && role != 'kitchen') {
        throw StateError('Kitchen read denied');
      }
      final rows = await tx.rawQuery(
        'SELECT t.* FROM $tickets t '
        'WHERE (? = 0 OR (SELECT e.status FROM $events e '
        'WHERE e.ticket_id=t.ticket_id ORDER BY e.version DESC LIMIT 1) '
        'IN ("queued","preparing","ready")) '
        'ORDER BY t.created_at,t.ticket_id LIMIT ?',
        [activeOnly ? 1 : 0, limit ?? -1],
      );
      final result = [
        for (final row in rows) await _load(tx, row['ticket_id'] as String),
      ];
      _authorize(authorize);
      return result;
    });
  }

  /// Gross quantities explicitly dispatched, INCLUDING cancelled tickets.
  /// Never interpret this as inventory consumed or food actually prepared.
  Future<Map<String, int>> dispatched({
    required int actorId,
    required String billSessionId,
  }) async {
    final all = await list(actorId: actorId);
    final result = <String, int>{};
    for (final ticket in all.where((t) => t.billSessionId == billSessionId)) {
      for (final line in ticket.lines) {
        result[line.lineId] = (result[line.lineId] ?? 0) + line.quantityMicros;
      }
    }
    return Map.unmodifiable(result);
  }

  Future<LocalKitchenTicket> _load(
    DatabaseExecutor tx,
    String id, {
    int? throughVersion,
  }) async {
    final rows = await tx.query(tickets, where: 'ticket_id=?', whereArgs: [id]);
    if (rows.length != 1) throw StateError('Kitchen ticket missing');
    final history = await tx.query(
      events,
      where:
          throughVersion == null ? 'ticket_id=?' : 'ticket_id=? AND version=?',
      whereArgs: [id, if (throughVersion != null) throughVersion],
      orderBy: 'version DESC',
      limit: 1,
    );
    if (history.isEmpty) throw StateError('Kitchen audit missing');
    final row = rows.single, state = history.single;
    final detail = await tx.query(
      lines,
      where: 'ticket_id=?',
      whereArgs: [id],
      orderBy: 'line_id',
    );
    if (detail.isEmpty) throw StateError('Kitchen ticket lines missing');
    return LocalKitchenTicket(
      ticketId: id,
      billSessionId: row['bill_id'] as String,
      revision: row['revision'] as int,
      tableLabel: row['table_label'] as String,
      note: row['note'] as String,
      actorId: row['actor_id'] as int,
      createdAt: row['created_at'] as String,
      status: state['status'] as String,
      statusVersion: state['version'] as int,
      lines: [
        for (final l in detail)
          LocalKitchenLine(
            lineId: l['line_id'] as String,
            productId: l['product_id'] as int,
            name: l['name'] as String,
            note: l['note'] as String,
            quantityMicros: l['quantity_micros'] as int,
          ),
      ],
    );
  }
}
