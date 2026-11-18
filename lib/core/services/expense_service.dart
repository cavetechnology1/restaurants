import 'dart:math';
import '../utils/saved_calendar_date.dart';
import 'recorded_financial_date_query.dart';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import '../utils/saved_money.dart';

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/utils/expenses.dart';

/// An expense kept on this computer (see AppDatabase.expensesTableSql).
class LocalExpense {
  const LocalExpense({
    required this.id,
    required this.cloudId,
    required this.date,
    required this.category,
    required this.amount,
    this.recordedDate,
    this.currencyCode,
    this.currencyDecimalPlaces,
    this.note = '',
    this.branchId,
    this.recurring = false,
    this.recurringOf,
    this.lastCopiedMonth,
    this.syncStatus = 'pending',
  });

  final int id;
  final String cloudId;
  final DateTime date;
  final String? recordedDate;
  final String category;
  final double amount;
  final String? currencyCode;
  final int? currencyDecimalPlaces;
  final String note;
  final String? branchId;
  final bool recurring;
  final String? recurringOf;
  final String? lastCopiedMonth;
  final String syncStatus;

  factory LocalExpense.fromMap(Map<String, Object?> m) => LocalExpense(
    id: m['id'] as int,
    cloudId: m['cloud_id'] as String,
    date: DateTime.parse(m['date'] as String),
    recordedDate: m['date'] as String,
    category: m['category'] as String? ?? 'other',
    amount: (m['amount'] as num).toDouble(),
    currencyCode: m['currency_code'] as String?,
    currencyDecimalPlaces:
        m['currency_decimal_places'] is int
            ? m['currency_decimal_places'] as int
            : null,
    note: m['note'] as String? ?? '',
    branchId: m['branch_id'] as String?,
    recurring: (m['recurring'] as int? ?? 0) == 1,
    recurringOf: m['recurring_of'] as String?,
    lastCopiedMonth: m['last_copied_month'] as String?,
    syncStatus: m['sync_status'] as String? ?? 'pending',
  );

  ExpenseLine get line => (
    date: date,
    category: category,
    amount: amount,
    branchId: branchId,
  );
}

/// Expenses on this computer: added, edited and deleted here first (so it
/// works offline), then pushed to the cloud by the sync when linked.
class ExpenseUnit {
  const ExpenseUnit(this.currencyCode, this.currencyDecimalPlaces);
  final String currencyCode;
  final int currencyDecimalPlaces;
}

class ExpenseService {
  final _db = AppDatabase.instance;

  /// A single snapshot for a new form. Never invents USD or a precision.
  Future<ExpenseUnit?> captureExpenseUnit() => _db.db.transaction((tx) async {
    final rows = await tx.rawQuery(
      'SELECT s.base_currency code,c.decimal_places places FROM shop_profile s LEFT JOIN currencies c ON c.code=s.base_currency WHERE s.id=1',
    );
    if (rows.length != 1) return null;
    final code = rows.single['code'], places = rows.single['places'];
    if (code is! String ||
        code.trim().isEmpty ||
        places is! int ||
        places < 0 ||
        places > 4) {
      return null;
    }
    return ExpenseUnit(code, places);
  });

  /// A new cloud document id, made here so an expense added offline keeps
  /// the same id online.
  static String newCloudId() {
    const chars =
        'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';
    final r = Random.secure();
    return 'desk_${List.generate(20, (_) => chars[r.nextInt(chars.length)]).join()}';
  }

  static String _iso(DateTime d) => d.toIso8601String();

  /// Expenses dated in [from, to), newest first (deleted ones left out).
  Future<List<LocalExpense>> list({DateTime? from, DateTime? to}) async {
    final where = ["sync_status != 'deleted'"];
    final args = <Object>[];
    if (from != null) {
      where.add('date >= ?');
      args.add(_iso(from));
    }
    if (to != null) {
      where.add('date < ?');
      args.add(_iso(to));
    }
    final rows = await _db.db.query(
      'expenses',
      where: where.join(' AND '),
      whereArgs: args,
      orderBy: 'date DESC, id DESC',
    );
    return rows.map(LocalExpense.fromMap).toList();
  }

  /// Additive strict as-written date reporting; does not alter legacy list().
  Future<RecordedExpenseDates> listRecordedDates(SavedDateRange range) =>
      _db.db.transaction((tx) async {
        final diagnostic =
            (await tx.rawQuery(
              RecordedFinancialDateSql.expenseDiagnosticQuery,
            )).single;
        final rows = await tx.rawQuery(
          RecordedFinancialDateSql.expenseQuery(range),
          RecordedFinancialDateSql.args(range),
        );
        return RecordedExpenseDates(
          expenses: rows.map(LocalExpense.fromMap).toList(),
          range: range,
          unassignedDateCount: diagnostic['n'] as int,
          noZoneSuffixEntryCount:
              rows.where((r) => r['date_offset'] == '').length,
        );
      });

  /// Adds an expense, or edits the one with [id]. Returns its id.
  Future<int> save({
    int? id,
    required DateTime date,
    required String category,
    required double amount,
    String note = '',
    String? branchId,
    bool recurring = false,
    String? currencyCode,
    int? currencyDecimalPlaces,
    String? creationId,
    bool? dateChanged,
  }) => _db.db.transaction((tx) async {
    final existing =
        id == null
            ? <Map<String, Object?>>[]
            : await tx.query('expenses', where: 'id=?', whereArgs: [id]);
    if (id != null && existing.length != 1) {
      throw StateError('EXPENSE_NOT_FOUND');
    }
    if (id != null && existing.single['sync_status'] == 'deleted') {
      throw StateError('EXPENSE_DELETED');
    }
    final unchangedAmount = id != null && existing.single['amount'] == amount;
    if (!unchangedAmount && (!amount.isFinite || amount <= 0)) {
      throw ArgumentError('INVALID_EXPENSE_AMOUNT');
    }
    if (creationId != null &&
        (id != null ||
            RegExp(r'^desk_[A-Za-z0-9]{20}$').firstMatch(creationId)?.end !=
                creationId.length)) {
      throw ArgumentError('INVALID_EXPENSE_CREATION_ID');
    }
    final supplied = currencyCode != null || currencyDecimalPlaces != null;
    if (id != null &&
        supplied &&
        (currencyCode != existing.single['currency_code'] ||
            currencyDecimalPlaces !=
                existing.single['currency_decimal_places'])) {
      throw StateError('EXPENSE_UNIT_IMMUTABLE');
    }
    final code = id == null ? currencyCode : existing.single['currency_code'];
    final places =
        id == null
            ? currencyDecimalPlaces
            : existing.single['currency_decimal_places'];
    if (!unchangedAmount && (code != null || places != null)) {
      if (code is! String ||
          code.trim().isEmpty ||
          places is! int ||
          places < 0 ||
          places > 4 ||
          !fitsSavedMoneyPrecision(amount, places)) {
        throw ArgumentError('INVALID_EXPENSE_UNIT_OR_PRECISION');
      }
    }
    // Midday, so the day never shifts with the time zone.
    final day = DateTime(date.year, date.month, date.day, 12);
    final values = <String, Object?>{
      'date':
          id != null &&
                  (dateChanged == false ||
                      (dateChanged == null &&
                          DateTime.tryParse(
                                existing.single['date'] as String,
                              ) ==
                              date))
              ? existing.single['date']
              : _iso(day),
      'category': expenseCategories.contains(category) ? category : 'other',
      'amount': amount,
      if (id == null) 'currency_code': code,
      if (id == null) 'currency_decimal_places': places,
      'note': note.trim(),
      'branch_id': branchId == null || branchId.isEmpty ? null : branchId,
      'recurring': recurring ? 1 : 0,
      'sync_status': 'pending',
      'updated_at': _iso(DateTime.now()),
    };
    if (id != null) {
      await tx.update('expenses', values, where: 'id = ?', whereArgs: [id]);
      return id;
    }
    final key = creationId ?? newCloudId();
    if (creationId == null) {
      return tx.insert('expenses', {...values, 'cloud_id': key});
    }
    // Business deduplication only, not an authorization or entitlement proof.
    // Persist a digest rather than deleted expense notes or raw money history.
    final amountToken =
        places is int
            ? [
              'minor',
              BigInt.parse(
                amount.toStringAsFixed(places).replaceAll('.', ''),
              ).toString(),
            ]
            : ['raw', amount.toString()];
    final intent = [
      'cave-expense-create-v1',
      values['date'],
      values['category'],
      amountToken,
      code,
      places,
      values['note'],
      values['branch_id'],
      values['recurring'],
    ];
    for (final value in intent.whereType<String>()) {
      if (!_wellFormedExpenseText(value)) {
        throw ArgumentError('INVALID_EXPENSE_TEXT');
      }
    }
    final digest = sha256.convert(utf8.encode(jsonEncode(intent))).toString();
    final markerKey = 'expense_creation_receipt_v1_$key';
    final markers = await tx.query(
      'app_settings',
      where: 'key=?',
      whereArgs: [markerKey],
    );
    final replay = await tx.query(
      'expenses',
      where: 'cloud_id=?',
      whereArgs: [key],
    );
    if (markers.isNotEmpty) {
      Object? decoded;
      try {
        decoded = jsonDecode(markers.single['value'] as String);
      } catch (_) {
        throw StateError('EXPENSE_CREATION_CONFLICT');
      }
      if (decoded is! Map ||
          decoded.length != 3 ||
          !decoded.keys.toSet().containsAll(['v', 'localId', 'sha256']) ||
          decoded['v'] is! int ||
          decoded['v'] != 1 ||
          decoded['localId'] is! int ||
          (decoded['localId'] as int) <= 0 ||
          decoded['sha256'] is! String ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(decoded['sha256'] as String) ||
          decoded['sha256'] != digest ||
          replay.length != 1 ||
          replay.single['id'] != decoded['localId'] ||
          replay.single['sync_status'] == 'deleted') {
        throw StateError('EXPENSE_CREATION_CONFLICT');
      }
      return replay.single['id'] as int;
    }
    if (replay.isNotEmpty) throw StateError('EXPENSE_CREATION_CONFLICT');
    final created = await tx.insert('expenses', {...values, 'cloud_id': key});
    await tx.insert('app_settings', {
      'key': markerKey,
      'value': jsonEncode({'v': 1, 'localId': created, 'sha256': digest}),
    });
    return created;
  });

  /// Deletes an expense. When this computer syncs with the cloud it is
  /// kept as 'deleted' until the delete reaches the cloud.
  Future<void> delete(int id, {required bool cloudLinked}) async {
    if (cloudLinked) {
      await _db.db.update(
        'expenses',
        {'sync_status': 'deleted', 'updated_at': _iso(DateTime.now())},
        where: 'id = ?',
        whereArgs: [id],
      );
    } else {
      await _db.db.delete('expenses', where: 'id = ?', whereArgs: [id]);
    }
  }

  /// Adds this month's copy of each monthly expense that is due (see
  /// [dueMonthlyCopy]). A copy's id is `<original id>_<YYYY-MM>`, the
  /// same as the server's, so a copy made here and one made online are
  /// the same expense. Returns how many were added.
  Future<int> copyDueRecurring([DateTime? now]) => _db.db.transaction((
    tx,
  ) async {
    final today = now ?? DateTime.now();
    final rows = await tx.query(
      'expenses',
      where: "recurring = 1 AND sync_status != 'deleted'",
    );
    var made = 0;
    for (final row in rows) {
      // Reject malformed history before DateTime.parse can throw or normalize
      // it. Recurrence follows the written civil date, never its UTC instant.
      final savedDate = SavedRecordDate.tryParse(row['date']);
      if (savedDate == null) continue;
      final e = LocalExpense.fromMap(row);
      final due = dueMonthlyCopy(
        // UTC is only a civil-field carrier here. A host timezone can
        // skip a historical date; never normalize its written day locally.
        DateTime.utc(
          savedDate.date.year,
          savedDate.date.month,
          savedDate.date.day,
        ),
        today,
        lastCopiedMonth: e.lastCopiedMonth,
      );
      if (due == null) continue;
      final copyId = '${e.cloudId}_${due.month}';
      final exists = await tx.query(
        'expenses',
        where: 'cloud_id = ?',
        whereArgs: [copyId],
        limit: 1,
      );
      if (exists.isEmpty) {
        await tx.insert('expenses', {
          'cloud_id': copyId,
          'date': _iso(due.date),
          'category': e.category,
          'amount': e.amount,
          'currency_code': row['currency_code'],
          'currency_decimal_places': row['currency_decimal_places'],
          'note': e.note,
          'branch_id': e.branchId,
          'recurring': 0,
          'recurring_of': e.cloudId,
          'sync_status': 'pending',
        });
        made++;
      }
      await tx.update(
        'expenses',
        {'last_copied_month': due.month, 'sync_status': 'pending'},
        where: 'id = ?',
        whereArgs: [e.id],
      );
    }
    return made;
  });
}

// JSON/UTF-8 must never merge distinct malformed UTF-16 strings by replacement.
bool _wellFormedExpenseText(String value) {
  final units = value.codeUnits;
  for (var i = 0; i < units.length; i++) {
    final c = units[i];
    if (c >= 0xD800 && c <= 0xDBFF) {
      if (++i >= units.length || units[i] < 0xDC00 || units[i] > 0xDFFF) {
        return false;
      }
    } else if (c >= 0xDC00 && c <= 0xDFFF) {
      return false;
    }
  }
  return true;
}

class RecordedExpenseDates {
  RecordedExpenseDates({
    required List<LocalExpense> expenses,
    required this.range,
    required this.unassignedDateCount,
    required this.noZoneSuffixEntryCount,
  }) : expenses = List.unmodifiable(expenses);
  final List<LocalExpense> expenses;
  final SavedDateRange range;
  final int unassignedDateCount, noZoneSuffixEntryCount;
}
