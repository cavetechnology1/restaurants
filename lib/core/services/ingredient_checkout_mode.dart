import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import '../auth/permissions.dart';

/// Recovery discovery never creates schemas or exposes another actor's payload.
class IngredientCheckoutMode {
  IngredientCheckoutMode(this.db);
  final Database db;
  Future<bool> hasUnresolved({DatabaseExecutor? executor}) async {
    final tx = executor ?? db;
    final tables =
        (await tx.rawQuery(
          "SELECT name FROM sqlite_master WHERE type='table'",
        )).map((r) => r['name']).toSet();
    if (tables.contains('ingredient_payment_journal_v1') &&
        (await tx.query(
          'ingredient_payment_journal_v1',
          columns: ['request_key'],
          where: 'terminal_kind IS NULL',
          limit: 1,
        )).isNotEmpty) {
      return true;
    }
    if (tables.contains('ingredient_checkout_attempts_v1')) {
      final columns =
          (await tx.rawQuery(
            'PRAGMA table_info(ingredient_checkout_attempts_v1)',
          )).map((r) => r['name']).toSet();
      final where =
          columns.contains('abandoned_at')
              ? 'order_id IS NULL AND abandoned_at IS NULL'
              : 'order_id IS NULL';
      if ((await tx.query(
        'ingredient_checkout_attempts_v1',
        columns: ['request_key'],
        where: where,
        limit: 1,
      )).isNotEmpty) {
        return true;
      }
    }
    return false;
  }

  Future<bool> requested() async {
    final rows = await db.query(
      'app_settings',
      where: 'key=?',
      whereArgs: ['ingredient_checkout_requested_v1'],
    );
    if (rows.isEmpty) return false;
    if (rows.length != 1 || !['0', '1'].contains(rows.single['value'])) {
      throw StateError('INVALID_CHECKOUT_MODE_SETTING');
    }
    return rows.single['value'] == '1';
  }

  /// Records owner intent only; cannot change the compile-time safety gate.
  Future<void> setRequested({
    required int actorId,
    required bool enabled,
  }) async {
    await db.transaction((tx) async {
      final actor = await tx.query(
        'users',
        where: 'id=? AND is_active=1',
        whereArgs: [actorId],
      );
      if (actor.length != 1 ||
          !roleCan(actor.single['role'] as String?, Permission.manageCatalog)) {
        throw StateError('MODE_PERMISSION_DENIED');
      }
      if (await hasUnresolved(executor: tx)) {
        throw StateError('UNRESOLVED_CHECKOUT_MODE_CHANGE');
      }
      await tx.insert('app_settings', {
        'key': 'ingredient_checkout_requested_v1',
        'value': enabled ? '1' : '0',
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    });
  }
}
