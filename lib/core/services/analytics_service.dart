import 'package:cave_restaurants/core/database/app_database.dart';
import 'imported_sale_lines.dart';

/// Provides aggregated analytics queries.
class AnalyticsService {
  final _db = AppDatabase.instance;

  /// Total orders for a date range.
  Future<Map<String, double>> orderTotals({
    required DateTime from,
    required DateTime to,
  }) async {
    final rows = await _db.db.rawQuery(
      '''
      SELECT
        COALESCE(SUM(CASE WHEN entry_kind='sale' THEN 1 ELSE 0 END),0)           as order_count,
        COALESCE(SUM(total_amount), 0)  as total_revenue,
        COALESCE(SUM(discount_amount),0) as total_discount,
        COALESCE(SUM(tax_amount), 0)    as total_tax,
        COALESCE(SUM(paid_amount), 0)   as total_paid,
        COALESCE(SUM(due_amount), 0)    as total_due
      FROM pos_financial_entries
      WHERE julianday(created_at) >= julianday(?) AND julianday(created_at) <= julianday(?)
    ''',
      [from.toIso8601String(), to.toIso8601String()],
    );

    final r = rows.first;
    return {
      'order_count': (r['order_count'] as num).toDouble(),
      'total_revenue': (r['total_revenue'] as num).toDouble(),
      'total_discount': (r['total_discount'] as num).toDouble(),
      'total_tax': (r['total_tax'] as num).toDouble(),
      'total_paid': (r['total_paid'] as num).toDouble(),
      'total_due': (r['total_due'] as num).toDouble(),
    };
  }

  /// Daily revenue for a date range (for line chart).
  Future<List<Map<String, dynamic>>> dailyRevenue({
    required DateTime from,
    required DateTime to,
  }) async {
    return await _db.db.rawQuery(
      '''
      SELECT date(created_at) as day, SUM(total_amount) as revenue
      FROM pos_financial_entries
      WHERE julianday(created_at) >= julianday(?) AND julianday(created_at) <= julianday(?)
      GROUP BY date(created_at)
      ORDER BY day
    ''',
      [from.toIso8601String(), to.toIso8601String()],
    );
  }

  /// Top selling products (by quantity).
  Future<List<Map<String, dynamic>>> topProducts({int limit = 10}) async {
    final rows = await _db.db.rawQuery('''
      SELECT product_id,product_name, SUM(qty) as total_qty, SUM(line_total) as total_revenue FROM (
        SELECT product_id,product_name,qty,line_total FROM order_items
        UNION ALL SELECT product_id,product_name,-qty,-line_total FROM sale_return_items
      )
      GROUP BY product_id,product_name
      ORDER BY total_qty DESC
    ''');
    final totals = <String, Map<String, dynamic>>{};
    for (final r in [...rows, ...await importedSaleLines()]) {
      final name = r['product_name'] as String;
      final productId = r['product_id'] as int?;
      final total = totals.putIfAbsent(
        productId != null && productId > 0 ? 'p$productId' : 'n:$name',
        () => {'product_name': name, 'total_qty': 0.0, 'total_revenue': 0.0},
      );
      total['total_qty'] =
          (total['total_qty'] as double) +
          ((r['total_qty'] ?? r['qty']) as num).toDouble();
      total['total_revenue'] =
          (total['total_revenue'] as double) +
          ((r['total_revenue'] ?? r['line_total']) as num).toDouble();
    }
    return (totals.values.toList()..sort(
          (a, b) =>
              (b['total_qty'] as double).compareTo(a['total_qty'] as double),
        ))
        .take(limit)
        .toList();
  }

  /// Top customers by spend.
  Future<List<Map<String, dynamic>>> topCustomers({int limit = 10}) async {
    return await _db.db.rawQuery(
      '''
      SELECT c.name, SUM(o.total_amount) as total_spend, SUM(o.due_amount) as total_due
      FROM pos_financial_entries o
      JOIN customers c ON o.customer_id = c.id
      GROUP BY o.customer_id
      ORDER BY total_spend DESC
      LIMIT ?
    ''',
      [limit],
    );
  }

  /// Payment method breakdown.
  Future<List<Map<String, dynamic>>> paymentMethodBreakdown({
    required DateTime from,
    required DateTime to,
  }) async {
    return await _db.db.rawQuery(
      '''
      SELECT payment_method, COALESCE(SUM(CASE WHEN entry_kind='sale' THEN 1 ELSE 0 END),0) as count, SUM(total_amount) as total
      FROM pos_financial_entries
      WHERE julianday(created_at) >= julianday(?) AND julianday(created_at) <= julianday(?)
      GROUP BY payment_method
    ''',
      [from.toIso8601String(), to.toIso8601String()],
    );
  }

  /// Orders by cashier / user.
  Future<List<Map<String, dynamic>>> ordersByUser({
    required DateTime from,
    required DateTime to,
  }) async {
    return await _db.db.rawQuery(
      '''
      SELECT u.display_name, COALESCE(SUM(CASE WHEN entry_kind='sale' THEN 1 ELSE 0 END),0) as order_count, SUM(o.total_amount) as total
      FROM pos_financial_entries o
      JOIN users u ON o.user_id = u.id
      WHERE julianday(o.created_at) >= julianday(?) AND julianday(o.created_at) <= julianday(?)
      GROUP BY o.user_id
      ORDER BY total DESC
    ''',
      [from.toIso8601String(), to.toIso8601String()],
    );
  }
}
