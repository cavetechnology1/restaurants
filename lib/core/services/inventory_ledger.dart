import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class InventoryLedger {
  static Future<void> begin(
    DatabaseExecutor tx, {
    required String kind,
    required String reason,
    String? reference,
    int? actorId,
    String? branchId,
    String? shopId,
  }) async {
    final users =
        actorId == null
            ? const <Map<String, Object?>>[]
            : await tx.query(
              'users',
              columns: ['display_name'],
              where: 'id=?',
              whereArgs: [actorId],
            );
    await tx.insert('inventory_context', {
      'id': 1,
      'kind': kind,
      'reason': reason,
      'reference': reference,
      'actor_id': actorId,
      'actor_name': users.firstOrNull?['display_name'],
      'branch_id': branchId,
      'shop_id': shopId,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  static Future<void> end(DatabaseExecutor tx) =>
      tx.delete('inventory_context').then((_) {});
}
