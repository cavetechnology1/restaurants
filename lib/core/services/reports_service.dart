import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/utils/profit_report.dart';
import 'imported_sale_lines.dart';
import '../utils/saved_calendar_date.dart';
import 'recorded_financial_date_query.dart';
import 'recorded_profit_reader.dart';
import '../utils/recorded_profit.dart';
export '../utils/recorded_profit.dart';

/// A product that reached its low-stock level.
class RestockRow {
  const RestockRow({
    required this.productId,
    required this.name,
    required this.stock,
    required this.level,
    this.unit,
  });
  final int productId;
  final String name;
  final double stock;
  final double level;
  final String? unit;

  bool get out => stock <= 0;
  int get suggested => suggestedOrder(stock, level);
}

/// Profit and restock reports from this computer's own data - works
/// offline. Same rules as the web and mobile reports.
class ReportsService {
  final _db = AppDatabase.instance;

  Future<RecordedProfitReport> recordedProfit({
    DateTime? from,
    DateTime? to,
    String? branchId,
  }) => _db.db.transaction(
    (tx) => readRecordedProfit(tx, from: from, to: to, branchId: branchId),
  );

  Future<RecordedProfitDates> recordedSavedDateProfit(SavedDateRange? range) =>
      _db.db.transaction((tx) async {
        final sources = await readRecordedDateSources(tx, range);
        final report = await readRecordedProfit(tx, savedDates: sources);
        return RecordedProfitDates(
          report: report,
          range: range,
          unassignedSaleDates: sources.unassignedSaleDates,
          unassignedReturnDates: sources.unassignedReturnDates,
          unassignedExpenseDates: sources.unassignedExpenseDates,
          noZoneSuffixEntryCount: sources.noZoneSuffixCount,
        );
      });

  /// Sales lines in [from, to) (local dates), refunded sales left out.
  Future<ProfitReport> profit({DateTime? from, DateTime? to}) async {
    String day(DateTime d) =>
        '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    final where = <String>["o.status != 'refunded'"];
    final args = <Object>[];
    if (from != null) {
      where.add("date(o.created_at, 'localtime') >= ?");
      args.add(day(from));
    }
    if (to != null) {
      where.add("date(o.created_at, 'localtime') < ?");
      args.add(day(to));
    }
    final rows = await _db.db.rawQuery('''
      SELECT oi.order_id, oi.product_id, oi.product_name, oi.qty, oi.line_total,
             CASE WHEN oi.unit_cost > 0 THEN oi.unit_cost
                  ELSE COALESCE(p.cost_price, 0) END AS unit_cost,
             p.category_id, date(o.created_at, 'localtime') AS day,
             o.discount_amount, o.service_charge,o.delivery_fee
      FROM order_items oi
      JOIN orders o ON o.id = oi.order_id
      LEFT JOIN products p ON p.id = oi.product_id
      WHERE ${where.join(' AND ')}
    ''', args);
    final discounts = <int, double>{};
    final serviceCharges = <int, double>{};
    final deliveryFees = <int, double>{};
    final lines = <ProfitLine>[];
    for (final r in [...rows, ...await importedSaleLines(from: from, to: to)]) {
      final orderId = r['order_id'] as int;
      discounts[orderId] = (r['discount_amount'] as num?)?.toDouble() ?? 0;
      serviceCharges[orderId] = (r['service_charge'] as num?)?.toDouble() ?? 0;
      deliveryFees[orderId] = (r['delivery_fee'] as num?)?.toDouble() ?? 0;
      final productId = r['product_id'] as int? ?? 0;
      final name = r['product_name'] as String? ?? '';
      lines.add(
        ProfitLine(
          orderId: orderId,
          productKey: productId > 0 ? 'p$productId' : 'n:$name',
          productName: name,
          categoryKey: '${r['category_id'] ?? 'none'}',
          day: r['day'] as String? ?? '',
          qty: (r['qty'] as num?)?.toDouble() ?? 0,
          lineTotal: (r['line_total'] as num?)?.toDouble() ?? 0,
          unitCost: (r['unit_cost'] as num?)?.toDouble() ?? 0,
        ),
      );
    }

    final credits = await _db.db.rawQuery(
      '''SELECT i.*,r.rowid return_rowid,r.created_at,r.discount_amount,
      r.service_charge,r.delivery_fee,COALESCE(p.category_id,'none') category_id
      FROM sale_return_items i JOIN sale_returns r ON r.id=i.return_id
      LEFT JOIN products p ON p.id=i.product_id
      WHERE 1=1 ${from == null ? '' : 'AND date(r.created_at, \'localtime\')>=?'}
        ${to == null ? '' : 'AND date(r.created_at, \'localtime\')<?'}''',
      [if (from != null) day(from), if (to != null) day(to)],
    );
    final returnIds = <int>{};
    var returnedDiscount = 0.0, returnedService = 0.0, returnedDelivery = 0.0;
    for (final r in credits) {
      final id = r['return_rowid'] as int;
      if (returnIds.add(id)) {
        returnedDiscount += (r['discount_amount'] as num).toDouble();
        returnedService += (r['service_charge'] as num).toDouble();
        returnedDelivery += (r['delivery_fee'] as num).toDouble();
      }
      final cost = (r['unit_cost'] as num).toDouble(),
          qty = (r['qty'] as num).toDouble();
      lines.add(
        ProfitLine(
          orderId: -id,
          productKey:
              (r['product_id'] as int? ?? 0) > 0
                  ? 'p${r['product_id']}'
                  : 'n:${r['product_name']}',
          productName: r['product_name'] as String,
          categoryKey: '${r['category_id']}',
          day: day(DateTime.parse(r['created_at'] as String)),
          qty: -qty,
          lineTotal: -(r['net_sales'] as num).toDouble(),
          unitCost: cost,
          costAmount: cost <= 0 ? null : (r['restock'] == 1 ? -cost * qty : 0),
        ),
      );
    }
    final report = computeProfit(
      lines,
      discounts,
      serviceChargeByOrder: serviceCharges,
      deliveryFeeByOrder: deliveryFees,
    );
    report.orders -= returnIds.length;
    report.discounts -= returnedDiscount;
    report.serviceCharges -= returnedService;
    report.deliveryFees -= returnedDelivery;
    return report;
  }

  /// Category id -> name, for the report's category tab.
  Future<Map<String, String>> categoryNames() async {
    final rows = await _db.db.query('categories', columns: ['id', 'name']);
    return {for (final r in rows) '${r['id']}': r['name'] as String? ?? ''};
  }

  /// Active products at or under their low-stock level, out of stock first.
  Future<List<RestockRow>> restock() async {
    final rows = await _db.db.rawQuery('''
      SELECT id, name, stock_qty, low_stock_threshold, unit, pricing_method
      FROM products
      WHERE is_active = 1 AND stock_qty <= low_stock_threshold
      ORDER BY (stock_qty <= 0) DESC, stock_qty ASC, name
    ''');
    return [
      for (final r in rows)
        RestockRow(
          productId: r['id'] as int,
          name: r['name'] as String? ?? '',
          stock: (r['stock_qty'] as num?)?.toDouble() ?? 0,
          level:
              (r['low_stock_threshold'] as num?)?.toDouble() ?? defaultLowStock,
          unit:
              r['pricing_method'] == 'weight'
                  ? (r['unit'] as String? ?? 'kg')
                  : null,
        ),
    ];
  }

  Future<int> productsWithoutCost() async {
    final r = await _db.db.rawQuery(
      'SELECT COUNT(*) AS c FROM products WHERE is_active = 1 AND cost_price <= 0',
    );
    return (r.first['c'] as num?)?.toInt() ?? 0;
  }
}

class RecordedProfitDates {
  const RecordedProfitDates({
    required this.report,
    required this.range,
    required this.unassignedSaleDates,
    required this.unassignedReturnDates,
    required this.unassignedExpenseDates,
    required this.noZoneSuffixEntryCount,
  });
  final RecordedProfitReport report;
  final SavedDateRange? range;
  final int unassignedSaleDates,
      unassignedReturnDates,
      unassignedExpenseDates,
      noZoneSuffixEntryCount;
  int get unassignedDateCount =>
      unassignedSaleDates + unassignedReturnDates + unassignedExpenseDates;
  bool get complete => unassignedDateCount == 0 && report.complete;
}
