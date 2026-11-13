import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';

class ShiftService {
  final _db = AppDatabase.instance;

  Future<ShiftSessionEntity?> getOpenShift(int userId) async {
    final rows = await _db.db.query(
      'shift_sessions',
      where: 'user_id = ? AND status = ? AND closed_at IS NULL',
      whereArgs: [userId, 'open'],
      orderBy: 'opened_at DESC',
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return ShiftSessionEntity.fromMap(rows.first);
  }

  Future<ShiftSessionEntity> openShift({
    required int userId,
    required double openingCash,
  }) async {
    final existing = await getOpenShift(userId);
    if (existing != null) {
      return existing;
    }

    final shiftId = await _db.db.insert('shift_sessions', {
      'user_id': userId,
      'opening_cash': openingCash,
      'status': 'open',
    });

    await _log(
      userId,
      'shift_open',
      'Opened shift #$shiftId with cash $openingCash',
    );

    final rows = await _db.db.query(
      'shift_sessions',
      where: 'id = ?',
      whereArgs: [shiftId],
      limit: 1,
    );
    return ShiftSessionEntity.fromMap(rows.first);
  }

  Future<ShiftCloseSummary> buildCloseSummary({
    required int userId,
    required ShiftSessionEntity shift,
  }) async {
    final cashOrders = await _sumCashOrdersSince(
      userId: userId,
      openedAt: shift.openedAt,
    );

    final cashDuePayments = await _sumCashDuePaymentsSince(
      userId: userId,
      openedAt: shift.openedAt,
    );

    final expectedCash = shift.openingCash + cashOrders + cashDuePayments;

    return ShiftCloseSummary(
      openingCash: shift.openingCash,
      cashOrders: cashOrders,
      cashDuePayments: cashDuePayments,
      expectedCash: expectedCash,
    );
  }

  Future<ShiftSessionEntity> closeShift({
    required int userId,
    required ShiftSessionEntity shift,
    required double actualCash,
    String? notes,
  }) async {
    final summary = await buildCloseSummary(userId: userId, shift: shift);
    final difference = actualCash - summary.expectedCash;

    await _db.db.update(
      'shift_sessions',
      {
        'status': 'closed',
        'expected_cash': summary.expectedCash,
        'actual_cash': actualCash,
        'difference': difference,
        'notes': notes,
        'closed_at': DateTime.now().toIso8601String(),
      },
      where: 'id = ? AND status = ? AND closed_at IS NULL',
      whereArgs: [shift.id, 'open'],
    );

    await _log(
      userId,
      'shift_close',
      'Closed shift #${shift.id} expected=${summary.expectedCash.toStringAsFixed(2)} actual=${actualCash.toStringAsFixed(2)} diff=${difference.toStringAsFixed(2)}',
    );

    final rows = await _db.db.query(
      'shift_sessions',
      where: 'id = ?',
      whereArgs: [shift.id],
      limit: 1,
    );
    return ShiftSessionEntity.fromMap(rows.first);
  }

  Future<double> _sumCashOrdersSince({
    required int userId,
    required String openedAt,
  }) async {
    final rows = await _db.db.rawQuery(
      '''
      SELECT COALESCE(SUM(paid_amount), 0) AS total
      FROM pos_financial_entries
      WHERE user_id = ?
        AND payment_method = 'cash'
        AND julianday(created_at) >= julianday(?)
      ''',
      [userId, openedAt],
    );
    return (rows.first['total'] as num?)?.toDouble() ?? 0;
  }

  Future<double> _sumCashDuePaymentsSince({
    required int userId,
    required String openedAt,
  }) async {
    final rows = await _db.db.rawQuery(
      '''
      SELECT COALESCE(SUM(amount), 0) AS total
      FROM due_payments
      WHERE user_id = ?
        AND method = 'cash'
        AND paid_at >= ?
      ''',
      [userId, openedAt],
    );
    return (rows.first['total'] as num?)?.toDouble() ?? 0;
  }

  Future<void> _log(int userId, String action, String detail) async {
    await _db.db.insert('audit_log', {
      'user_id': userId,
      'action': action,
      'detail': detail,
    });
  }
}
