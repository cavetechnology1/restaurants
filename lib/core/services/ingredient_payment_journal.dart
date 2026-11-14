import 'dart:convert';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uuid/uuid.dart';
import 'ingredient_checkout_attempt.dart';

class IngredientPaymentJournalEntry {
  IngredientPaymentJournalEntry(this.row);
  final Map<String, Object?> row;
  String get requestKey => row['request_key'] as String;
  String get basis => row['basis'] as String;
  int get actorId => row['actor_id'] as int;
  String? get finalPayload => row['final_payload'] as String?;
  String? get saleManifest => row['sale_manifest'] as String?;
  String? get terminalKind => row['terminal_kind'] as String?;
}

/// Dormant method-bound intent journal. No provider calls or inferred payment
/// outcomes. Due is an unpaid receivable, not a collected tender.
class IngredientPaymentJournal {
  IngredientPaymentJournal(this.database);
  final Database database;
  static const table = 'ingredient_payment_journal_v1';
  static const events = 'ingredient_payment_events_v1';
  static String basisOf(String payload) {
    final map =
        jsonDecode(IngredientCheckoutAttemptStore.canonicalPayload(payload))
            as Map<String, dynamic>;
    if (![
      'cash',
      'mixed',
      'card',
      'due',
      'whish',
    ].contains(map['paymentMethod'])) {
      throw ArgumentError('Unsupported local payment method');
    }
    if (map['paymentMethod'] == 'mixed') map['paymentMethod'] = 'cash';
    map.remove('paidAmount');
    map.remove('tenderRows');
    return IngredientCheckoutAttemptStore.canonicalPayload(jsonEncode(map));
  }

  Future<void> ensureSchema() async {
    await IngredientCheckoutAttemptStore(database).ensureSchema();
    await database.transaction((txn) async {
      await txn.execute(
        '''CREATE TABLE IF NOT EXISTS $table(
        request_key TEXT PRIMARY KEY, basis TEXT NOT NULL, actor_id INTEGER NOT NULL,
        created_at TEXT NOT NULL, final_payload TEXT, sale_manifest TEXT,
        terminal_kind TEXT, terminal_at TEXT, terminal_reason TEXT, receipt_id INTEGER)''',
      );
      await txn.execute(
        'CREATE UNIQUE INDEX IF NOT EXISTS ingredient_payment_one_active_v1 ON $table((1)) WHERE terminal_kind IS NULL',
      );
      await txn.execute('''CREATE TABLE IF NOT EXISTS $events(
        id INTEGER PRIMARY KEY AUTOINCREMENT, request_key TEXT NOT NULL,
        kind TEXT NOT NULL, actor_id INTEGER NOT NULL, reason TEXT NOT NULL,
        created_at TEXT NOT NULL)''');
      for (final name in [table, events]) {
        await txn.execute(
          "CREATE TRIGGER IF NOT EXISTS ${name}_no_delete BEFORE DELETE ON $name BEGIN SELECT RAISE(ABORT,'Immutable payment history'); END",
        );
      }
      await txn.execute(
        "CREATE TRIGGER IF NOT EXISTS ${events}_no_update BEFORE UPDATE ON $events BEGIN SELECT RAISE(ABORT,'Immutable payment audit'); END",
      );
      await txn.execute('DROP TRIGGER IF EXISTS ${table}_guard');
      await txn.execute(
        '''CREATE TRIGGER IF NOT EXISTS ${table}_guard BEFORE UPDATE ON $table
        WHEN COALESCE(OLD.terminal_kind IS NULL AND NEW.request_key=OLD.request_key AND NEW.basis=OLD.basis
        AND NEW.actor_id=OLD.actor_id AND NEW.created_at=OLD.created_at AND (
          (OLD.final_payload IS NULL AND NEW.final_payload IS NOT NULL AND length(NEW.sale_manifest)>0
           AND NEW.terminal_kind IS NULL AND NEW.terminal_at IS NULL AND NEW.terminal_reason IS NULL AND NEW.receipt_id IS NULL)
          OR (NEW.final_payload IS OLD.final_payload AND NEW.sale_manifest IS OLD.sale_manifest
           AND length(NEW.terminal_at)>0 AND length(trim(NEW.terminal_reason))>0
           AND ((NEW.terminal_kind IN ('no_cash','no_payment') AND OLD.final_payload IS NULL AND NEW.receipt_id IS NULL)
             OR (NEW.terminal_kind='reviewed' AND OLD.final_payload IS NOT NULL AND NEW.receipt_id>0)))
        ),0)=0 BEGIN SELECT RAISE(ABORT,'Invalid payment transition'); END''',
      );
    });
  }

  static void _actor(int actor) {
    if (actor <= 0) throw ArgumentError('Invalid actor');
  }

  static void _reason(String reason) {
    if (reason.trim().isEmpty ||
        reason.length > 200 ||
        reason.contains('\u0000')) {
      throw ArgumentError('Reason required');
    }
  }

  Future<void> _event(
    Transaction txn,
    String key,
    String kind,
    int actor,
    String reason,
  ) => txn
      .insert(events, {
        'request_key': key,
        'kind': kind,
        'actor_id': actor,
        'reason': reason,
        'created_at': DateTime.now().toUtc().toIso8601String(),
      })
      .then((_) {});
  Future<IngredientPaymentJournalEntry> _get(
    DatabaseExecutor txn,
    String key,
    int actor,
  ) async {
    final rows = await txn.query(
      table,
      where: 'request_key=?',
      whereArgs: [key],
    );
    if (rows.length != 1 || rows.single['actor_id'] != actor) {
      throw StateError('PAYMENT_ACTOR_OR_KEY_CHANGED');
    }
    return IngredientPaymentJournalEntry(Map.unmodifiable(rows.single));
  }

  Future<IngredientPaymentJournalEntry?> active() async {
    await ensureSchema();
    final rows = await database.query(table, where: 'terminal_kind IS NULL');
    return rows.isEmpty
        ? null
        : IngredientPaymentJournalEntry(Map.unmodifiable(rows.single));
  }

  Future<IngredientPaymentJournalEntry> begin({
    required String basis,
    required int actorId,
  }) async {
    _actor(actorId);
    final canonical = IngredientCheckoutAttemptStore.canonicalPayload(basis);
    final map = jsonDecode(canonical) as Map;
    if (map['userId'] != actorId ||
        !['cash', 'card', 'due', 'whish'].contains(map['paymentMethod']) ||
        map.containsKey('paidAmount') ||
        map.containsKey('tenderRows')) {
      throw ArgumentError('Invalid frozen payment basis');
    }
    await ensureSchema();
    return database.transaction((txn) async {
      final active = await txn.query(table, where: 'terminal_kind IS NULL');
      if (active.isNotEmpty) {
        throw StateError('UNRESOLVED_PAYMENT');
      }
      if ((await txn.query(
        'ingredient_checkout_attempts_v1',
        where: 'order_id IS NULL AND abandoned_at IS NULL',
      )).isNotEmpty) {
        throw StateError('UNRESOLVED_CHECKOUT');
      }
      final key = const Uuid().v4();
      await txn.insert(table, {
        'request_key': key,
        'basis': canonical,
        'actor_id': actorId,
        'created_at': DateTime.now().toUtc().toIso8601String(),
      });
      await _event(
        txn,
        key,
        'begun',
        actorId,
        map['paymentMethod'] == 'due'
            ? 'Unpaid credit sale not yet confirmed'
            : map['paymentMethod'] == 'card'
            ? 'External card outcome not established'
            : map['paymentMethod'] == 'whish'
            ? 'External Whish outcome not established'
            : 'Cash outcome not established',
      );
      return _get(txn, key, actorId);
    });
  }

  Future<IngredientCheckoutAttempt> recordTender({
    required String expectedKey,
    required String expectedBasis,
    required String finalPayload,
    required String saleManifest,
    required int actorId,
  }) async {
    _actor(actorId);
    final canonical = IngredientCheckoutAttemptStore.canonicalPayload(
      finalPayload,
    );
    if (basisOf(canonical) != expectedBasis || saleManifest.isEmpty) {
      throw StateError('PAYMENT_BASIS_CHANGED');
    }
    await ensureSchema();
    return database.transaction((txn) async {
      final entry = await _get(txn, expectedKey, actorId);
      if (entry.terminalKind != null || entry.basis != expectedBasis) {
        throw StateError('PAYMENT_CHANGED');
      }
      if (entry.finalPayload != null) {
        if (entry.finalPayload != canonical ||
            entry.saleManifest != saleManifest) {
          throw StateError('PAYMENT_TENDER_CHANGED');
        }
        final row =
            (await txn.query(
              'ingredient_checkout_attempts_v1',
              where: 'request_key=?',
              whereArgs: [expectedKey],
            )).single;
        return IngredientCheckoutAttempt.fromMap(row);
      }
      if ((await txn.query(
        'ingredient_checkout_attempts_v1',
        where: 'order_id IS NULL AND abandoned_at IS NULL',
      )).isNotEmpty) {
        throw StateError('UNRESOLVED_CHECKOUT');
      }
      final attempt = {
        'request_key': expectedKey,
        'scope': 'local-register',
        'payload': canonical,
        'created_at': DateTime.now().toUtc().toIso8601String(),
      };
      await txn.insert('ingredient_checkout_attempts_v1', attempt);
      await txn.update(
        table,
        {'final_payload': canonical, 'sale_manifest': saleManifest},
        where: 'request_key=?',
        whereArgs: [expectedKey],
      );
      await _event(
        txn,
        expectedKey,
        'tender_recorded',
        actorId,
        'Operator recorded tender; no physical payment performed by app',
      );
      return IngredientCheckoutAttempt.fromMap(attempt);
    });
  }

  Future<List<Map<String, Object?>>> _mapping(
    Transaction txn,
    String key,
  ) async {
    if ((await txn.rawQuery(
      "SELECT name FROM sqlite_master WHERE name='restaurant_sale_requests_v1'",
    )).isEmpty) {
      return [];
    }
    return txn.query(
      'restaurant_sale_requests_v1',
      where: 'request_key=?',
      whereArgs: [key],
    );
  }

  Future<void> declareNoCash({
    required String expectedKey,
    required int actorId,
    required String reason,
  }) async {
    _actor(actorId);
    _reason(reason);
    await ensureSchema();
    await database.transaction((txn) async {
      final entry = await _get(txn, expectedKey, actorId);
      if ((await _mapping(txn, expectedKey)).isNotEmpty) {
        throw StateError('PAYMENT_HAS_RECEIPT_EVIDENCE');
      }
      if ((await txn.query(
        'ingredient_checkout_attempts_v1',
        where: 'request_key=?',
        whereArgs: [expectedKey],
      )).isNotEmpty) {
        throw StateError('PAYMENT_HAS_CHECKOUT_EVIDENCE');
      }
      final method = (jsonDecode(entry.basis) as Map)['paymentMethod'];
      final terminal = method == 'cash' ? 'no_cash' : 'no_payment';
      if (entry.terminalKind == terminal &&
          entry.row['terminal_reason'] == reason) {
        return;
      }
      if (entry.terminalKind != null || entry.finalPayload != null) {
        throw StateError('PAYMENT_REQUIRES_REVIEW');
      }
      await txn.update(
        table,
        {
          'terminal_kind': terminal,
          'terminal_at': DateTime.now().toUtc().toIso8601String(),
          'terminal_reason': reason,
        },
        where: 'request_key=?',
        whereArgs: [expectedKey],
      );
      await _event(txn, expectedKey, '${terminal}_declared', actorId, reason);
    });
  }

  Future<void> reviewReceipt({
    required String expectedKey,
    required int actorId,
    required int orderId,
    required String expectedManifest,
    required String reason,
  }) async {
    _actor(actorId);
    _reason(reason);
    await ensureSchema();
    await database.transaction((txn) async {
      final entry = await _get(txn, expectedKey, actorId);
      final mappings = await _mapping(txn, expectedKey);
      if (mappings.length != 1 ||
          mappings.single['order_id'] != orderId ||
          mappings.single['manifest'] != expectedManifest ||
          entry.saleManifest != expectedManifest ||
          (await txn.query(
                'orders',
                where: 'id=?',
                whereArgs: [orderId],
              )).length !=
              1) {
        throw StateError('PAYMENT_RECEIPT_CONFLICT');
      }
      if (entry.terminalKind == 'reviewed' &&
          entry.row['receipt_id'] == orderId &&
          entry.row['terminal_reason'] == reason) {
        return;
      }
      if (entry.terminalKind != null || entry.finalPayload == null) {
        throw StateError('PAYMENT_CHANGED');
      }
      final attempts = await txn.query(
        'ingredient_checkout_attempts_v1',
        where: 'request_key=?',
        whereArgs: [expectedKey],
      );
      if (attempts.length != 1 ||
          attempts.single['order_id'] != orderId ||
          attempts.single['payload'] != entry.finalPayload) {
        throw StateError('PAYMENT_RECEIPT_NOT_ACKNOWLEDGED');
      }
      await txn.update(
        table,
        {
          'terminal_kind': 'reviewed',
          'terminal_at': DateTime.now().toUtc().toIso8601String(),
          'terminal_reason': reason,
          'receipt_id': orderId,
        },
        where: 'request_key=?',
        whereArgs: [expectedKey],
      );
      await _event(txn, expectedKey, 'receipt_reviewed', actorId, reason);
    });
  }
}
