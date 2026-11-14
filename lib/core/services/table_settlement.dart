import 'dart:convert';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/models/entities.dart';

/// A changed/missing table must be reviewed, never charged from a stale cart.
class TableSettlementConflict implements Exception {
  const TableSettlementConflict();
  @override
  String toString() => 'TABLE_SETTLEMENT_CONFLICT';
}

abstract final class TableSettlement {
  static List<Map<String, Object?>> encodeItems(List<CartItem> items) => [
    for (final item in items)
      {
        'productId': item.product.id,
        'name': item.product.name,
        'qty': item.qty,
        'unitPrice': item.unitPrice,
        'discount': item.discount,
        if (item.note != null) 'note': item.note,
        if (item.kitchenLineId != null) 'kitchenLineId': item.kitchenLineId,
      },
  ];

  static Map<String, List<double>> _normalized(Object? value) {
    if (value is! List) throw const TableSettlementConflict();
    final out = <String, List<double>>{};
    for (final item in value) {
      if (item is! Map ||
          item['productId'] is! int ||
          item['qty'] is! num ||
          item['unitPrice'] is! num ||
          item['discount'] is! num ||
          (item['note'] != null && item['note'] is! String)) {
        throw const TableSettlementConflict();
      }
      final qty = (item['qty'] as num).toDouble();
      final price = (item['unitPrice'] as num).toDouble();
      final discount = (item['discount'] as num).toDouble();
      if (!qty.isFinite ||
          qty <= 0 ||
          !price.isFinite ||
          price < 0 ||
          !discount.isFinite ||
          discount < 0 ||
          discount > qty * price + 1e-7) {
        throw const TableSettlementConflict();
      }
      final key = jsonEncode([
        item['productId'],
        price,
        item['note'],
        if (item['kitchenLineId'] != null) item['kitchenLineId'],
      ]);
      final totals = out.putIfAbsent(key, () => [0.0, 0.0]);
      totals[0] += qty;
      totals[1] += discount;
    }
    return out;
  }

  static bool _same(Map<String, List<double>> a, Map<String, List<double>> b) =>
      a.length == b.length &&
      a.entries.every((e) {
        final other = b[e.key];
        return other != null &&
            (e.value[0] - other[0]).abs() < 1e-7 &&
            (e.value[1] - other[1]).abs() < 1e-7;
      });

  /// Runs INSIDE the existing order transaction. Any failure rolls back the
  /// sale, tenders, stock and table update together. No second sales path.
  static Future<void> settle(
    DatabaseExecutor txn, {
    required String table,
    required List<CartItem> expected,
    required List<CartItem> paid,
    required List<CartItem> remaining,
  }) async {
    if (table.trim().isEmpty || expected.isEmpty) {
      throw const TableSettlementConflict();
    }
    final rows = await txn.query(
      'table_tabs',
      where: 'table_name = ?',
      whereArgs: [table],
    );
    if (rows.length != 1) throw const TableSettlementConflict();
    Object? persisted;
    try {
      persisted = jsonDecode(rows.single['items'] as String);
    } catch (_) {
      throw const TableSettlementConflict();
    }
    final expectedMap = _normalized(encodeItems(expected));
    if (!_same(expectedMap, _normalized(persisted)) ||
        !_same(
          expectedMap,
          _normalized(encodeItems([...paid, ...remaining])),
        )) {
      throw const TableSettlementConflict();
    }
    if (remaining.isEmpty) {
      await txn.delete(
        'table_tabs',
        where: 'table_name = ?',
        whereArgs: [table],
      );
    } else {
      final sent = <String, double>{};
      try {
        final value = jsonDecode(rows.single['sent'] as String? ?? '{}');
        if (value is! Map) throw const TableSettlementConflict();
        final remainingQty = <String, double>{};
        for (final item in remaining) {
          final id = '${item.product.id}';
          remainingQty[id] = (remainingQty[id] ?? 0) + item.qty;
        }
        for (final entry in remainingQty.entries) {
          final qty = value[entry.key];
          if (qty is num && qty.isFinite && qty > 0) {
            sent[entry.key] = qty.toDouble().clamp(0, entry.value);
          }
        }
      } catch (_) {
        throw const TableSettlementConflict();
      }
      await txn.update(
        'table_tabs',
        {
          'items': jsonEncode(encodeItems(remaining)),
          'sent': jsonEncode(sent),
          'updated_at': DateTime.now().toIso8601String(),
        },
        where: 'table_name = ?',
        whereArgs: [table],
      );
    }
  }
}
