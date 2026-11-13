import 'dart:math';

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
  final String category;
  final double amount;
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
    category: m['category'] as String? ?? 'other',
    amount: (m['amount'] as num).toDouble(),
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
class ExpenseService {
  final _db = AppDatabase.instance;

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

  /// Adds an expense, or edits the one with [id]. Returns its id.
  Future<int> save({
    int? id,
    required DateTime date,
    required String category,
    required double amount,
    String note = '',
    String? branchId,
    bool recurring = false,
  }) async {
    // Midday, so the day never shifts with the time zone.
    final day = DateTime(date.year, date.month, date.day, 12);
    final values = <String, Object?>{
      'date': _iso(day),
      'category': expenseCategories.contains(category) ? category : 'other',
      'amount': amount,
      'note': note.trim(),
      'branch_id': branchId == null || branchId.isEmpty ? null : branchId,
      'recurring': recurring ? 1 : 0,
      'sync_status': 'pending',
      'updated_at': _iso(DateTime.now()),
    };
    if (id != null) {
      await _db.db.update('expenses', values, where: 'id = ?', whereArgs: [id]);
      return id;
    }
    return _db.db.insert('expenses', {...values, 'cloud_id': newCloudId()});
  }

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
  Future<int> copyDueRecurring([DateTime? now]) async {
    final today = now ?? DateTime.now();
    final rows = await _db.db.query(
      'expenses',
      where: "recurring = 1 AND sync_status != 'deleted'",
    );
    var made = 0;
    for (final e in rows.map(LocalExpense.fromMap)) {
      final due = dueMonthlyCopy(
        e.date,
        today,
        lastCopiedMonth: e.lastCopiedMonth,
      );
      if (due == null) continue;
      final copyId = '${e.cloudId}_${due.month}';
      final exists = await _db.db.query(
        'expenses',
        where: 'cloud_id = ?',
        whereArgs: [copyId],
        limit: 1,
      );
      if (exists.isEmpty) {
        await _db.db.insert('expenses', {
          'cloud_id': copyId,
          'date': _iso(due.date),
          'category': e.category,
          'amount': e.amount,
          'note': e.note,
          'branch_id': e.branchId,
          'recurring': 0,
          'recurring_of': e.cloudId,
          'sync_status': 'pending',
        });
        made++;
      }
      await _db.db.update(
        'expenses',
        {'last_copied_month': due.month, 'sync_status': 'pending'},
        where: 'id = ?',
        whereArgs: [e.id],
      );
    }
    return made;
  }
}
