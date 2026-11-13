import 'dart:convert';
import '../database/app_database.dart';
import '../utils/firestore_value.dart';

/// Imported receipts have no fabricated SQLite order_items. Reports must use
/// their frozen original lines as well as the negative credit-note lines.
Future<List<Map<String, Object?>>> importedSaleLines({
  DateTime? from,
  DateTime? to,
}) async {
  final db = AppDatabase.instance.db;
  final orders = await db.rawQuery(
    '''SELECT o.*,s.receipt_json,date(o.created_at,'localtime') day
    FROM orders o JOIN cloud_order_state s ON s.order_id=o.id
    WHERE o.source='web' AND o.status<>'refunded'
    ${from == null ? '' : "AND date(o.created_at,'localtime')>=date(?)"}
    ${to == null ? '' : "AND date(o.created_at,'localtime')<date(?)"}''',
    [
      if (from != null) from.toIso8601String(),
      if (to != null) to.toIso8601String(),
    ],
  );
  final products = await db.query('products');
  final byCloud = {
    for (final p in products)
      if (p['cloud_id'] != null) p['cloud_id']: p,
  };
  final result = <Map<String, Object?>>[];
  for (final order in orders) {
    if (order['receipt_json'] == null) continue;
    final snapshot = decodeFirestoreFields(
      Map<String, dynamic>.from(
        jsonDecode(order['receipt_json'] as String) as Map,
      ),
    );
    for (final raw in snapshot['items'] as List? ?? []) {
      final item = raw as Map, product = byCloud[item['productId']];
      result.add({
        'order_id': order['id'],
        'product_id': product?['id'],
        'product_name': item['productName'] ?? item['name'] ?? '',
        'qty': item['quantity'],
        'line_total': item['total'],
        'unit_cost': item['cost'] ?? 0,
        'category_id': product?['category_id'],
        'day': order['day'],
        'discount_amount': order['discount_amount'],
        'service_charge': order['service_charge'],
        'delivery_fee': snapshot['deliveryFee'] ?? 0,
      });
    }
  }
  return result;
}
