import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import '../auth/permissions.dart';
import '../models/entities.dart';

class IngredientReceipt {
  IngredientReceipt(this.sale, this.items, this.tenders, this.printAttempted);
  final OrderEntity sale;
  final List<OrderItemEntity> items;
  final List<OrderTenderEntity> tenders;
  final bool printAttempted;
}

/// Local committed receipt access. This does not claim exactly-once physical
/// printing. An attempt marker survives response loss and permanently disables
/// automatic retry in this viewer; ordinary manual history reprint is separate.
class IngredientReceiptService {
  IngredientReceiptService(this.db);
  final Database db;
  Future<void> ensureSchema() async {
    await db.execute('''CREATE TABLE IF NOT EXISTS ingredient_receipt_prints_v1(
      order_id INTEGER PRIMARY KEY, request_key TEXT NOT NULL UNIQUE,
      actor_id INTEGER NOT NULL, attempted_at TEXT NOT NULL)''');
    for (final action in ['UPDATE', 'DELETE']) {
      await db.execute(
        'CREATE TRIGGER IF NOT EXISTS ingredient_receipt_prints_${action.toLowerCase()} BEFORE $action ON ingredient_receipt_prints_v1 BEGIN SELECT RAISE(ABORT,\'Immutable print attempt\'); END',
      );
    }
  }

  Future<OrderEntity> _authorize(
    DatabaseExecutor tx,
    String key,
    int actorId,
  ) async {
    final users = await tx.query(
      'users',
      where: 'id=? AND is_active=1',
      whereArgs: [actorId],
    );
    if (users.length != 1 ||
        !roleCan(users.single['role'] as String?, Permission.sell)) {
      throw StateError('Receipt actor denied');
    }
    final rows = await tx.rawQuery(
      '''SELECT o.* FROM ingredient_payment_journal_v1 j
      JOIN restaurant_sale_requests_v1 r ON r.request_key=j.request_key AND r.manifest=j.sale_manifest
      JOIN orders o ON o.id=r.order_id
      WHERE j.request_key=? AND j.actor_id=? AND o.user_id=? AND j.final_payload IS NOT NULL
      AND (j.terminal_kind IS NULL OR j.terminal_kind='reviewed')''',
      [key, actorId, actorId],
    );
    if (rows.length != 1) {
      throw StateError('Committed receipt missing or mismatched');
    }
    return OrderEntity.fromMap(rows.single);
  }

  Future<IngredientReceipt> load({
    required String requestKey,
    required int actorId,
  }) async {
    await ensureSchema();
    return db.transaction((tx) async {
      final sale = await _authorize(tx, requestKey, actorId);
      final items = await tx.query(
        'order_items',
        where: 'order_id=?',
        whereArgs: [sale.id],
        orderBy: 'id',
      );
      final tenders = await tx.query(
        'order_tenders',
        where: 'order_id=?',
        whereArgs: [sale.id],
        orderBy: 'id',
      );
      final prints = await tx.query(
        'ingredient_receipt_prints_v1',
        where: 'order_id=?',
        whereArgs: [sale.id],
      );
      return IngredientReceipt(
        sale,
        items.map(OrderItemEntity.fromMap).toList(),
        tenders.map(OrderTenderEntity.fromMap).toList(),
        prints.isNotEmpty,
      );
    });
  }

  Future<void> reservePrint({
    required String requestKey,
    required int actorId,
  }) async {
    await ensureSchema();
    await db.transaction((tx) async {
      final sale = await _authorize(tx, requestKey, actorId);
      final previous = await tx.query(
        'ingredient_receipt_prints_v1',
        where: 'order_id=?',
        whereArgs: [sale.id],
      );
      if (previous.isNotEmpty) {
        throw StateError('Print already attempted; inspect physical output');
      }
      await tx.insert('ingredient_receipt_prints_v1', {
        'order_id': sale.id,
        'request_key': requestKey,
        'actor_id': actorId,
        'attempted_at': DateTime.now().toUtc().toIso8601String(),
      });
    });
  }
}
