import 'dart:convert';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import '../auth/permissions.dart';
import 'local_kitchen_ticket.dart';

/// Cart identities are caller-owned and must survive saves/splits/reloads.
/// Reusing a line ID with a different product/name/note is never inferred.
class LocalKitchenCartLine {
  const LocalKitchenCartLine({
    required this.lineId,
    required this.productId,
    required this.name,
    required this.quantityMicros,
    this.note = '',
  });
  final String lineId, name, note;
  final int productId, quantityMicros;
  Map<String, Object> json() => {
    'lineId': lineId,
    'productId': productId,
    'name': name,
    'note': note,
    'quantityMicros': quantityMicros,
  };
  factory LocalKitchenCartLine.fromJson(Map<String, dynamic> j) =>
      LocalKitchenCartLine(
        lineId: j['lineId'] as String,
        productId: j['productId'] as int,
        name: j['name'] as String,
        note: j['note'] as String,
        quantityMicros: j['quantityMicros'] as int,
      );
}

class LocalKitchenFulfillment {
  LocalKitchenFulfillment({
    required this.billId,
    required this.tableLabel,
    required this.revision,
    required this.closed,
    required this.ordered,
    required this.baseline,
    required this.dispatched,
    required this.history,
    required this.pendingOperation,
    required this.retiredLineIds,
  });
  final String billId, tableLabel;
  final int revision;
  final bool closed;
  final Set<String> retiredLineIds;
  final Map<String, LocalKitchenCartLine> ordered;
  final Map<String, int> baseline, dispatched;
  final List<Map<String, Object?>> history;
  final Map<String, Object?>? pendingOperation;
}

/// Append-only fulfillment intent, separate from money and remaining cart.
/// Cashier preflight/Send and the existing sale transaction maintain this sidecar.
/// Only the main process may own
/// this adapter. A caller must retain its bill ID, line IDs and operation key.
class LocalKitchenFulfillmentStore {
  LocalKitchenFulfillmentStore(this.db, {this.authorize})
    : tickets = LocalKitchenTicketStore(db);
  final bool Function()? authorize;
  void _authorized() {
    if (authorize != null && !authorize!()) {
      throw StateError('Kitchen session changed');
    }
  }

  final Database db;
  final LocalKitchenTicketStore tickets;
  static const table = 'local_kitchen_fulfillment_v1';
  static const heads = 'local_kitchen_fulfillment_heads_v1';
  static const projection = 'local_kitchen_fulfillment_projection_v1';

  Future<void> ensureSchema() async {
    await tickets.ensureSchema();
    await db.transaction((tx) async {
      final existing = await tx.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name IN (?,?,?)",
        [table, heads, projection],
      );
      if (existing.isNotEmpty && !existing.any((r) => r['name'] == table)) {
        throw StateError('Fulfillment history is missing');
      }
      await tx.execute('''CREATE TABLE IF NOT EXISTS $table(
        operation_id TEXT PRIMARY KEY,bill_id TEXT NOT NULL,revision INTEGER NOT NULL,
        kind TEXT NOT NULL,payload TEXT NOT NULL,actor_id INTEGER NOT NULL,created_at TEXT NOT NULL,
        UNIQUE(bill_id,revision))''');
      for (final action in ['UPDATE', 'DELETE']) {
        await tx.execute(
          "CREATE TRIGGER IF NOT EXISTS ${table}_$action BEFORE $action ON $table BEGIN SELECT RAISE(ABORT,'Immutable fulfillment history'); END",
        );
      }
      final installed = await tx.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name=?",
        [projection],
      );
      if (installed.isEmpty) {
        await _installProjection(tx);
        await _rebuild(tx);
      } else {
        await _ready(tx);
      }
    });
  }

  Future<void> _installProjection(DatabaseExecutor tx) async {
    await tx.execute(
      '''CREATE TABLE $projection(
      singleton INTEGER PRIMARY KEY CHECK(singleton=1), dirty INTEGER NOT NULL CHECK(dirty IN(0,1)))''',
    );
    await tx.insert(projection, {'singleton': 1, 'dirty': 1});
    await tx.execute('''CREATE TABLE $heads(
      bill_id TEXT PRIMARY KEY, table_label TEXT NOT NULL, revision INTEGER NOT NULL,
      closed INTEGER NOT NULL CHECK(closed IN(0,1)), discoverable INTEGER NOT NULL CHECK(discoverable IN(0,1)),
      opened_at TEXT NOT NULL, open_operation TEXT NOT NULL)''');
    await tx.execute(
      'CREATE UNIQUE INDEX ${heads}_active ON $heads(table_label) WHERE closed=0',
    );
    await tx.execute(
      'CREATE INDEX ${heads}_discovery ON $heads(discoverable,opened_at,open_operation)',
    );
    for (final action in ['INSERT', 'UPDATE', 'DELETE']) {
      await tx.execute(
        '''CREATE TRIGGER ${heads}_${action.toLowerCase()} AFTER $action ON $heads
        BEGIN UPDATE $projection SET dirty=1 WHERE singleton=1; END''',
      );
    }
    await tx.execute(
      '''CREATE TRIGGER ${table}_projection_insert AFTER INSERT ON $table
      BEGIN UPDATE $projection SET dirty=1 WHERE singleton=1; END''',
    );
  }

  Future<void> _ready(DatabaseExecutor tx) async {
    // A lost projection table must never masquerade as an unused legacy DB.
    await tx.rawQuery('SELECT bill_id FROM $heads LIMIT 1');
    final rows = await tx.query(projection);
    if (rows.length != 1 ||
        rows.single['singleton'] != 1 ||
        rows.single['dirty'] != 0) {
      throw StateError('Fulfillment projection requires verified rebuild');
    }
  }

  Future<void> _writeHead(
    DatabaseExecutor tx,
    LocalKitchenFulfillment value,
  ) async {
    final eligible =
        value.pendingOperation != null ||
        (value.closed &&
            value.ordered.values.any(
              (line) =>
                  line.quantityMicros > (value.dispatched[line.lineId] ?? 0),
            ));
    final row = <String, Object?>{
      'bill_id': value.billId,
      'table_label': value.tableLabel,
      'revision': value.revision,
      'closed': value.closed ? 1 : 0,
      'discoverable': eligible ? 1 : 0,
      'opened_at': value.history.first['created_at'],
      'open_operation': value.history.first['operation_id'],
    };
    // UPDATE rather than REPLACE: never remove an unrelated conflicting head.
    if (await tx.update(
          heads,
          row,
          where: 'bill_id=?',
          whereArgs: [value.billId],
        ) ==
        0) {
      await tx.insert(heads, row);
    }
  }

  Future<void> _rebuild(DatabaseExecutor tx) async {
    await tx.update(projection, {'dirty': 1});
    await tx.delete(
      heads,
    ); // Derived cache only; immutable history is untouched.
    final bills = await tx.rawQuery('SELECT DISTINCT bill_id FROM $table');
    for (final row in bills) {
      await _writeHead(tx, await _project(tx, row['bill_id'] as String));
    }
    await tx.update(projection, {'dirty': 0}, where: 'singleton=1');
  }

  /// Explicit local repair of derived data, never a history repair or deletion.
  /// A corrupt/gapped history or conflicting active table rolls back the rebuild.
  Future<void> rebuildProjection({required int actorId}) async {
    await db.transaction((tx) async {
      await _actor(tx, actorId);
      final actor = await tx.query(
        'users',
        where: 'id=?',
        whereArgs: [actorId],
      );
      if (!roleCan(actor.single['role'] as String?, Permission.manageCatalog)) {
        throw StateError('Projection rebuild requires manager');
      }
      await _rebuild(tx);
      _authorized();
    });
  }

  Future<void> _actor(DatabaseExecutor tx, int actor) async {
    _authorized();
    final rows = await tx.query(
      'users',
      where: 'id=? AND is_active=1',
      whereArgs: [actor],
    );
    _authorized();
    if (rows.length != 1 ||
        !roleCan(rows.single['role'] as String?, Permission.sell)) {
      throw StateError('Fulfillment operator denied');
    }
  }

  void _id(String v) {
    if (v.trim().isEmpty || v.length > 160 || v.contains('\u0000')) {
      throw ArgumentError('Invalid fulfillment identity');
    }
  }

  List<Map<String, Object>> _lines(List<LocalKitchenCartLine> lines) {
    final sorted = List<LocalKitchenCartLine>.of(lines)
      ..sort((a, b) => a.lineId.compareTo(b.lineId));
    final ids = <String>{};
    if (sorted.length > 500) {
      throw ArgumentError('Too many lines');
    }
    for (final l in sorted) {
      _id(l.lineId);
      if (!ids.add(l.lineId) ||
          l.productId <= 0 ||
          l.name.trim().isEmpty ||
          l.name.length > 500 ||
          l.name.contains('\u0000') ||
          l.note.length > 2000 ||
          l.note.contains('\u0000') ||
          l.quantityMicros <= 0 ||
          l.quantityMicros > LocalKitchenTicketStore.maxMicros) {
        throw ArgumentError('Invalid fulfillment line');
      }
    }
    return sorted.map((l) => l.json()).toList();
  }

  static const _ackPrefix = '__kitchen_ack__:';
  void _operationId(String value) {
    _id(value);
    if (value.startsWith(_ackPrefix)) {
      throw ArgumentError('Reserved kitchen operation namespace');
    }
  }

  Future<bool> _replay(
    DatabaseExecutor tx,
    String op,
    String kind,
    String payload,
  ) async {
    final rows = await tx.query(
      table,
      where: 'operation_id=?',
      whereArgs: [op],
    );
    if (rows.isEmpty) {
      return false;
    }
    final saved = rows.single['payload'] as String;
    final compared =
        kind == 'edit'
            ? ((jsonDecode(saved) as Map)['intent'] ?? saved)
            : saved;
    if (rows.single['kind'] != kind || compared != payload) {
      throw StateError('Fulfillment operation conflict');
    }
    return true;
  }

  Future<void> _append(
    DatabaseExecutor tx,
    String op,
    String bill,
    int rev,
    String kind,
    String payload,
    int actor,
  ) async {
    _authorized();
    await _ready(tx);
    await tx.insert(table, {
      'operation_id': op,
      'bill_id': bill,
      'revision': rev,
      'kind': kind,
      'payload': payload,
      'actor_id': actor,
      'created_at': DateTime.now().toUtc().toIso8601String(),
    });
    await _writeHead(tx, await _project(tx, bill));
    await tx.update(projection, {'dirty': 0}, where: 'singleton=1');
    _authorized();
  }

  Future<void> create({
    required String operationId,
    required String billId,
    required String tableLabel,
    required int actorId,
  }) async {
    _operationId(operationId);
    _id(billId);
    _id(tableLabel);
    final payload = jsonEncode({
      'actorId': actorId,
      'billId': billId,
      'tableLabel': tableLabel,
    });
    await ensureSchema();
    await db.transaction((tx) async {
      await _actor(tx, actorId);
      if (await _replay(tx, operationId, 'open', payload)) {
        return;
      }
      await _ready(tx);
      final prior = await tx.query(
        heads,
        where: 'bill_id=?',
        whereArgs: [billId],
        limit: 1,
      );
      final active = await tx.query(
        heads,
        where: 'table_label=? AND closed=0',
        whereArgs: [tableLabel],
        limit: 1,
      );
      if (prior.isNotEmpty || active.isNotEmpty) {
        throw StateError('Bill/table already active');
      }
      await _append(tx, operationId, billId, 1, 'open', payload, actorId);
    });
  }

  Future<void> edit({
    required String operationId,
    required String billId,
    required int actorId,
    required int expectedRevision,
    required List<LocalKitchenCartLine> cart,
    String amendmentReason = '',
  }) async {
    _operationId(operationId);
    _id(billId);
    if (amendmentReason.length > 2000 || amendmentReason.contains('\u0000')) {
      throw ArgumentError('Reason too long');
    }
    final cartSnapshot = List<LocalKitchenCartLine>.unmodifiable(cart);
    final payload = jsonEncode({
      'actorId': actorId,
      'billId': billId,
      'expectedRevision': expectedRevision,
      'cart': _lines(cartSnapshot),
      'reason': amendmentReason,
    });
    await ensureSchema();
    await db.transaction((tx) async {
      await _actor(tx, actorId);
      if (await _replay(tx, operationId, 'edit', payload)) {
        return;
      }
      final state = await _project(tx, billId);
      _editable(state, expectedRevision);
      if (state.closed) {
        throw StateError('Paid bill cannot be edited');
      }
      final next = {for (final l in cartSnapshot) l.lineId: l};
      final newlyRetired = <String>{};
      for (final id in {...state.baseline.keys, ...next.keys}) {
        final old = state.ordered[id];
        final line = next[id];
        if (old != null &&
            line != null &&
            (old.productId != line.productId ||
                old.name != line.name ||
                old.note != line.note)) {
          throw StateError('Changed identity requires a new line ID');
        }
        final delta = (line?.quantityMicros ?? 0) - (state.baseline[id] ?? 0);
        if (delta > 0 && state.retiredLineIds.contains(id)) {
          throw StateError(
            'Reduced dispatched identity requires a new line ID for additions',
          );
        }
        final ordered = (old?.quantityMicros ?? 0) + delta;
        if (ordered < 0 || ordered > LocalKitchenTicketStore.maxMicros) {
          throw StateError('Fulfillment quantity overflow');
        }
        if (delta < 0 &&
            (state.dispatched[id] ?? 0) > 0 &&
            amendmentReason.trim().isEmpty) {
          throw StateError('Dispatched amendment needs explicit review reason');
        }
        if (delta < 0 && (state.dispatched[id] ?? 0) > 0) {
          newlyRetired.add(id);
        }
      }
      await _append(
        tx,
        operationId,
        billId,
        state.revision + 1,
        'edit',
        jsonEncode({
          ...jsonDecode(payload) as Map<String, dynamic>,
          'intent': payload,
          'retired': newlyRetired.toList()..sort(),
        }),
        actorId,
      );
    });
  }

  /// Called by the existing sale transaction after its normal verification.
  /// Schema must be ensured BEFORE that transaction. No sale/stock writes here.
  /// Expected baseline pins the complete pre-payment cart, not only paid part.
  Future<void> settleInTransaction(
    DatabaseExecutor tx, {
    required String operationId,
    required String billId,
    required int actorId,
    required List<LocalKitchenCartLine> expectedCart,
    required List<LocalKitchenCartLine> remaining,
  }) async {
    _operationId(operationId);
    _id(billId);
    final expectedSnapshot = List<LocalKitchenCartLine>.unmodifiable(
      expectedCart,
    );
    final remainingSnapshot = List<LocalKitchenCartLine>.unmodifiable(
      remaining,
    );
    final expected = _lines(expectedSnapshot), rest = _lines(remainingSnapshot);
    final payload = jsonEncode({
      'actorId': actorId,
      'billId': billId,
      'expected': expected,
      'remaining': rest,
    });
    await _actor(tx, actorId);
    if (await _replay(tx, operationId, 'settle', payload)) {
      return;
    }
    final state = await _project(tx, billId);
    if (state.closed || state.pendingOperation != null) {
      throw StateError('Bill not ready for settlement');
    }
    final expectedMap = {
      for (final l in expectedSnapshot) l.lineId: l.quantityMicros,
    };
    if (jsonEncode(_sorted(state.baseline)) !=
        jsonEncode(_sorted(expectedMap))) {
      throw StateError('Stale fulfillment baseline');
    }
    for (final line in [...expectedSnapshot, ...remainingSnapshot]) {
      final original = state.ordered[line.lineId];
      if (original == null ||
          original.productId != line.productId ||
          original.name != line.name ||
          original.note != line.note ||
          (expectedMap[line.lineId] ?? 0) < line.quantityMicros) {
        throw StateError('Settlement identity mismatch');
      }
    }
    await _append(
      tx,
      operationId,
      billId,
      state.revision + 1,
      'settle',
      payload,
      actorId,
    );
  }

  Map<String, int> _sorted(Map<String, int> values) => {
    for (final k in (values.keys.toList()..sort())) k: values[k]!,
  };
  void _editable(LocalKitchenFulfillment state, int expected) {
    if (state.revision != expected || state.pendingOperation != null) {
      throw StateError('Stale revision or unresolved dispatch');
    }
  }

  Future<void> prepareDispatch({
    required String operationId,
    required String billId,
    required int actorId,
    required int expectedRevision,
    String note = '',
  }) async {
    _operationId(operationId);
    _id(billId);
    if (note.length > 2000 || note.contains('\u0000')) {
      throw ArgumentError('Note too long');
    }
    final intent = jsonEncode({
      'actorId': actorId,
      'billId': billId,
      'expectedRevision': expectedRevision,
      'note': note,
    });
    await ensureSchema();
    await db.transaction((tx) async {
      await _actor(tx, actorId);
      // Replay compares the caller's intent, not a recomputed live delta.
      final prior = await tx.query(
        table,
        where: 'operation_id=?',
        whereArgs: [operationId],
      );
      if (prior.isNotEmpty) {
        final p = jsonDecode(prior.single['payload'] as String) as Map;
        if (prior.single['kind'] != 'dispatch' || p['intent'] != intent) {
          throw StateError('Dispatch operation conflict');
        }
        return;
      }
      final state = await _project(tx, billId);
      _editable(state, expectedRevision);
      final delta = <Map<String, Object>>[];
      for (final l in state.ordered.values) {
        final qty = l.quantityMicros - (state.dispatched[l.lineId] ?? 0);
        if (qty > 0) {
          delta.add(
            LocalKitchenCartLine(
              lineId: l.lineId,
              productId: l.productId,
              name: l.name,
              note: l.note,
              quantityMicros: qty,
            ).json(),
          );
        }
      }
      if (delta.isEmpty) {
        throw StateError('No new fulfillment to send');
      }
      final latest = await tx.rawQuery(
        'SELECT MAX(revision) AS revision FROM ${LocalKitchenTicketStore.tickets} WHERE bill_id=?',
        [billId],
      );
      await _append(
        tx,
        operationId,
        billId,
        state.revision + 1,
        'dispatch',
        jsonEncode({
          'intent': intent,
          'actorId': actorId,
          'billId': billId,
          'tableLabel': state.tableLabel,
          'ticketRevision': latest.single['revision'] ?? 0,
          'lines': delta,
          'note': note,
        }),
        actorId,
      );
    });
  }

  /// Replay-safe two-step local commit. Ticket store atomically seals its send;
  /// response loss before acknowledgement retries the SAME key/snapshot.
  Future<LocalKitchenTicket> dispatch({
    required String operationId,
    required int actorId,
  }) async {
    await ensureSchema();
    final row = await db.transaction((tx) async {
      await _actor(tx, actorId);
      final rows = await tx.query(
        table,
        where: 'operation_id=? AND kind=?',
        whereArgs: [operationId, 'dispatch'],
      );
      if (rows.length != 1 || rows.single['actor_id'] != actorId) {
        throw StateError('Original dispatch operator required');
      }
      return rows.single;
    });
    final p = jsonDecode(row['payload'] as String) as Map<String, dynamic>;
    final ticket = await tickets.send(
      authorize: authorize,
      operationId: operationId,
      actorId: actorId,
      billSessionId: p['billId'] as String,
      expectedRevision: p['ticketRevision'] as int,
      tableLabel: p['tableLabel'] as String,
      note: p['note'] as String,
      dispatch: [
        for (final raw in p['lines'] as List)
          LocalKitchenLine(
            lineId: raw['lineId'],
            productId: raw['productId'],
            name: raw['name'],
            note: raw['note'],
            quantityMicros: raw['quantityMicros'],
          ),
      ],
    );
    await db.transaction((tx) async {
      await _actor(tx, actorId);
      final key = '$_ackPrefix$operationId';
      final payload = jsonEncode({'dispatch': operationId});
      if (await _replay(tx, key, 'ack', payload)) {
        return;
      }
      final state = await _project(tx, p['billId'] as String);
      if (state.pendingOperation?['operation_id'] != operationId) {
        throw StateError('Dispatch acknowledgement conflict');
      }
      await _append(
        tx,
        key,
        state.billId,
        state.revision + 1,
        'ack',
        payload,
        actorId,
      );
    });
    return ticket;
  }

  /// Indexed candidate lookup; no schema creation in an existing sale transaction.
  /// Only the selected bill's audit history is replayed. Single-bill replay still
  /// grows with that bill's lifetime; unrelated historical bills are not scanned.
  Future<LocalKitchenFulfillment?> activeInTransaction(
    DatabaseExecutor tx,
    String tableLabel,
  ) async {
    final schema = await tx.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table' AND name IN (?,?,?)",
      [table, heads, projection],
    );
    if (schema.isEmpty) return null;
    if (!schema.any((r) => r['name'] == table)) {
      throw StateError('Fulfillment history is missing');
    }
    await _ready(tx);
    final rows = await tx.query(
      heads,
      where: 'table_label=? AND closed=0',
      whereArgs: [tableLabel],
      limit: 2,
    );
    if (rows.length > 1) {
      throw StateError('Multiple active fulfillment sessions');
    }
    if (rows.isEmpty) return null;
    return _verifiedHead(tx, rows.single);
  }

  Future<LocalKitchenFulfillment?> active({
    required String tableLabel,
    required int actorId,
  }) async {
    await ensureSchema();
    return db.transaction((tx) async {
      await _actor(tx, actorId);
      final value = await activeInTransaction(tx, tableLabel);
      _authorized();
      return value;
    });
  }

  /// Pending original operations and paid bills still awaiting explicit Send.
  /// Open carts must synchronize in the cashier before preparing a new Send.
  Future<List<LocalKitchenFulfillment>> discover({
    required int actorId,
    int limit = 100,
    int offset = 0,
  }) async {
    if (limit < 1 || limit > 201 || offset < 0) {
      throw ArgumentError('Invalid discovery bounds');
    }
    await ensureSchema();
    return db.transaction((tx) async {
      await _actor(tx, actorId);
      await _ready(tx);
      final rows = await tx.query(
        heads,
        where: 'discoverable=1',
        orderBy: 'opened_at,open_operation',
        limit: limit,
        offset: offset,
      );
      final result = <LocalKitchenFulfillment>[];
      for (final row in rows) {
        result.add(await _verifiedHead(tx, row));
      }
      _authorized();
      return List.unmodifiable(result);
    });
  }

  Future<LocalKitchenFulfillment> project({
    required String billId,
    required int actorId,
  }) async {
    await ensureSchema();
    return db.transaction((tx) async {
      await _actor(tx, actorId);
      final value = await _project(tx, billId);
      _authorized();
      return value;
    });
  }

  Future<LocalKitchenFulfillment> _verifiedHead(
    DatabaseExecutor tx,
    Map<String, Object?> head,
  ) async {
    final value = await _project(tx, head['bill_id'] as String);
    final eligible =
        value.pendingOperation != null ||
        (value.closed &&
            value.ordered.values.any(
              (line) =>
                  line.quantityMicros > (value.dispatched[line.lineId] ?? 0),
            ));
    if (head['revision'] != value.revision ||
        head['table_label'] != value.tableLabel ||
        head['closed'] != (value.closed ? 1 : 0) ||
        head['discoverable'] != (eligible ? 1 : 0) ||
        head['opened_at'] != value.history.first['created_at'] ||
        head['open_operation'] != value.history.first['operation_id']) {
      throw StateError('Fulfillment head disagrees with immutable history');
    }
    return value;
  }

  Future<LocalKitchenFulfillment> _project(
    DatabaseExecutor tx,
    String bill,
  ) async {
    final rows = await tx.query(
      table,
      where: 'bill_id=?',
      whereArgs: [bill],
      orderBy: 'revision',
    );
    if (rows.isEmpty || rows.first['kind'] != 'open') {
      throw StateError('Fulfillment bill missing');
    }
    final ordered = <String, LocalKitchenCartLine>{},
        baseline = <String, int>{};
    final retired = <String>{};
    var closed = false;
    Map<String, Object?>? pending;
    var expectedRevision = 1;
    for (final row in rows) {
      if (row['revision'] != expectedRevision++ ||
          !const {
            'open',
            'edit',
            'settle',
            'dispatch',
            'ack',
          }.contains(row['kind']) ||
          (row['kind'] == 'open' && row['revision'] != 1)) {
        throw StateError('Invalid fulfillment history sequence');
      }
      final p = jsonDecode(row['payload'] as String) as Map<String, dynamic>;
      if (row['kind'] != 'ack' && p['billId'] != bill) {
        throw StateError('Fulfillment history bill mismatch');
      }
      if (row['kind'] == 'open') {
        _id(p['tableLabel'] as String);
      }
      if (row['kind'] == 'edit') {
        if (closed || pending != null) {
          throw StateError('Edit in invalid fulfillment state');
        }
        _lines([
          for (final raw in p['cart'] as List)
            LocalKitchenCartLine.fromJson(Map<String, dynamic>.from(raw)),
        ]);
        retired.addAll((p['retired'] as List? ?? const []).cast<String>());
        final next = {
          for (final raw in p['cart'] as List)
            raw['lineId'] as String: LocalKitchenCartLine.fromJson(
              Map<String, dynamic>.from(raw),
            ),
        };
        for (final id in {...baseline.keys, ...next.keys}) {
          final old = ordered[id], line = next[id] ?? old!;
          final qty =
              (old?.quantityMicros ?? 0) +
              (next[id]?.quantityMicros ?? 0) -
              (baseline[id] ?? 0);
          if (qty < 0 ||
              qty > LocalKitchenTicketStore.maxMicros ||
              (old != null &&
                  (old.productId != line.productId ||
                      old.name != line.name ||
                      old.note != line.note))) {
            throw StateError('Invalid fulfillment history line');
          }
          ordered[id] = LocalKitchenCartLine(
            lineId: id,
            productId: line.productId,
            name: line.name,
            note: line.note,
            quantityMicros:
                (old?.quantityMicros ?? 0) +
                (next[id]?.quantityMicros ?? 0) -
                (baseline[id] ?? 0),
          );
        }
        baseline
          ..clear()
          ..addAll({for (final l in next.values) l.lineId: l.quantityMicros});
      } else if (row['kind'] == 'settle') {
        final expected = [
          for (final raw in p['expected'] as List)
            LocalKitchenCartLine.fromJson(Map<String, dynamic>.from(raw)),
        ];
        final rest = [
          for (final raw in p['remaining'] as List)
            LocalKitchenCartLine.fromJson(Map<String, dynamic>.from(raw)),
        ];
        _lines(expected);
        _lines(rest);
        if (closed ||
            pending != null ||
            jsonEncode(_sorted(baseline)) !=
                jsonEncode(
                  _sorted({
                    for (final l in expected) l.lineId: l.quantityMicros,
                  }),
                )) {
          throw StateError('Invalid fulfillment settlement history');
        }
        for (final l in [...expected, ...rest]) {
          final old = ordered[l.lineId];
          if (old == null ||
              old.productId != l.productId ||
              old.name != l.name ||
              old.note != l.note ||
              l.quantityMicros > (baseline[l.lineId] ?? 0)) {
            throw StateError('Invalid fulfillment settlement identity');
          }
        }
        baseline
          ..clear()
          ..addAll({
            for (final l in p['remaining'] as List)
              l['lineId'] as String: l['quantityMicros'] as int,
          });
        closed = baseline.isEmpty;
      } else if (row['kind'] == 'dispatch') {
        if (pending != null) {
          throw StateError('Overlapping fulfillment dispatch');
        }
        _lines([
          for (final raw in p['lines'] as List)
            LocalKitchenCartLine.fromJson(Map<String, dynamic>.from(raw)),
        ]);
        pending = row;
      } else if (row['kind'] == 'ack') {
        if (pending == null || p['dispatch'] != pending['operation_id']) {
          throw StateError('Invalid fulfillment acknowledgement');
        }
        pending = null;
      }
    }
    final sent = <String, int>{};
    final dispatched = await tx.rawQuery(
      '''SELECT l.line_id,l.quantity_micros FROM ${LocalKitchenTicketStore.lines} l JOIN ${LocalKitchenTicketStore.tickets} t ON t.ticket_id=l.ticket_id WHERE t.bill_id=?''',
      [bill],
    );
    for (final row in dispatched) {
      final id = row['line_id'] as String;
      sent[id] = (sent[id] ?? 0) + (row['quantity_micros'] as int);
    }
    return LocalKitchenFulfillment(
      billId: bill,
      tableLabel:
          (jsonDecode(rows.first['payload'] as String) as Map)['tableLabel']
              as String,
      revision: rows.last['revision'] as int,
      closed: closed,
      retiredLineIds: Set.unmodifiable(retired),
      ordered: Map.unmodifiable(ordered),
      baseline: Map.unmodifiable(baseline),
      dispatched: Map.unmodifiable(sent),
      history: List.unmodifiable(rows),
      pendingOperation: pending == null ? null : Map.unmodifiable(pending),
    );
  }
}
