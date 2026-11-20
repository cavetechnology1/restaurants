import 'dart:convert';
import '../utils/saved_calendar_date.dart';
import '../utils/saved_calendar_date_sql.dart';
export '../utils/saved_calendar_date.dart';
import '../utils/recorded_money_aggregation.dart';
import '../utils/saved_money.dart' show fitsSavedMoneyPrecision, sumSavedMoney;
import '../utils/firestore_value.dart';
import 'economic_order_guard.dart';
export '../utils/recorded_money_aggregation.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'imported_sale_lines.dart';

class FullOfflineAnalyticsRequired implements Exception {
  const FullOfflineAnalyticsRequired();
}

/// Provides aggregated analytics queries.
class AnalyticsService {
  AnalyticsService({Future<bool> Function()? allowsFullOffline})
    : _allowsFullOffline = allowsFullOffline;

  final Future<bool> Function()? _allowsFullOffline;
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

  /// One read transaction: date semantics match the retained scalar API.
  Future<RecordedPeriod> recordedPeriod({
    required DateTime from,
    required DateTime to,
  }) => _db.db.transaction((tx) async {
    final selected = (await tx.rawQuery(
      '$_recordedFinancialQuery WHERE julianday(e.created_at) >= julianday(?) AND julianday(e.created_at) <= julianday(?)',
      [from.toIso8601String(), to.toIso8601String()],
    )).map((row) => Map<String, Object?>.unmodifiable(row)).toList(growable: false);
    final undated = await tx.rawQuery(
      'SELECT COUNT(*) n FROM pos_financial_entries WHERE julianday(created_at) IS NULL',
    );
    return _recordedPeriodFromRows(selected, undated.single['n'] as int);
  });

  /// Original as-written saved dates. This is NOT device/shop timezone
  /// reporting. Equal instants with different written dates may fall in
  /// different buckets. No stored timestamp or financial value is changed.
  Future<RecordedSavedDatePeriod> recordedSavedDatePeriod(
    SavedDateRange range,
  ) => _db.db.transaction((tx) async {
    // Global diagnostics cannot be assigned to any period. Read in the same
    // snapshot as selected records, without interpreting naive timestamps.
    // Validation/count stays native: no all-history Dart maps or parse loop.
    final diagnostics = await tx.rawQuery(SavedRecordDateSql.invalidCountQuery);
    final unassigned = diagnostics.single['n'] as int;
    final candidates = await tx.rawQuery(
      '$_recordedSavedDateFinancialQuery WHERE ${SavedRecordDateSql.selectedBounds}',
      [range.start.key, range.endExclusive.key],
    );
    final selected = <Map<String, Object?>>[];
    var noZoneSuffix = 0;
    for (final row in candidates) {
      final saved = SavedRecordDate.tryParse(row['created_at']);
      if (saved == null || !range.contains(saved.date)) continue;
      if (!saved.hasExplicitOffset) noZoneSuffix++;
      selected.add(
        Map<String, Object?>.unmodifiable({...row, 'day': saved.date.key}),
      );
    }
    return RecordedSavedDatePeriod(
      period: _recordedPeriodFromRows(selected, unassigned),
      range: range,
      noZoneSuffixEntryCount: noZoneSuffix,
    );
  });

  /// Lifetime leaders, like the retained legacy endpoints. No currency ranking
  /// crosses denominations, and incomplete groups are explicitly unranked.
  Future<RecordedLeaders> recordedLeaders({int limit = 10}) async {
    if (limit < 0) throw ArgumentError.value(limit, 'limit');
    final allowsFullOffline = _allowsFullOffline;
    if (allowsFullOffline != null && !await allowsFullOffline()) {
      throw const FullOfflineAnalyticsRequired();
    }
    return _db.db.transaction((tx) async {
      final financial = await tx.rawQuery(_recordedFinancialQuery);
      final imported = {
        for (final r in financial.where(
          (r) => r['entry_kind'] == 'sale' && r['source'] == 'web',
        ))
          r['id'] as int: _RecordedImport(r),
      };
      final lines = <String, List<_RecordedProductLine>>{};
      void add(_RecordedProductLine line) {
        (lines[line.identity] ??= []).add(line);
      }

      final locals = await tx.rawQuery(
        '''SELECT i.*,o.currency_code,o.currency_decimal_places FROM order_items i JOIN orders o ON o.id=i.order_id WHERE COALESCE(o.source,'')<>'web' ''',
      );
      final localIds = <int, String>{};
      for (final r in locals) {
        final identity =
            r['product_id'] is int && (r['product_id'] as int) > 0
                ? 'local:${r['product_id']}'
                : 'local-line:${r['id']}';
        localIds[r['id'] as int] = identity;
        add(
          _RecordedProductLine(
            identity,
            r['product_name'] is String ? r['product_name'] as String : '',
            r['qty'],
            _recordedLineMoney(r, r['line_total'], true),
          ),
        );
      }
      var incompleteImports = 0;
      for (final entry in imported.entries) {
        final receipt = entry.value;
        var incomplete = !receipt.qualified || receipt.sourceShop == null;
        if (receipt.items.isEmpty) {
          add(
            _RecordedProductLine(
              'import-missing:${entry.key}',
              '',
              null,
              _recordedLineMoney(receipt.order, null, true, qualified: false),
            ),
          );
        }
        for (var i = 0; i < receipt.items.length; i++) {
          final item = receipt.items[i];
          final valid = receipt.validLine(item);
          incomplete |= !valid;
          add(
            _RecordedProductLine(
              receipt.identity(i),
              item is Map && item['productName'] is String
                  ? item['productName'] as String
                  : item is Map && item['name'] is String
                  ? item['name'] as String
                  : '',
              receipt.qualified && valid && item is Map
                  ? item['quantity']
                  : null,
              _recordedLineMoney(
                receipt.order,
                item is Map ? item['total'] : null,
                true,
                qualified: receipt.qualified && valid,
              ),
            ),
          );
        }
        if (incomplete) incompleteImports++;
      }
      final returns = await tx.rawQuery(
        '''SELECT i.*,r.order_id,r.currency_code,r.decimal_places currency_decimal_places,o.source FROM sale_return_items i JOIN sale_returns r ON r.id=i.return_id JOIN orders o ON o.id=r.order_id''',
      );
      for (final r in returns) {
        var qualified = true;
        late String identity;
        if (r['source'] == 'web') {
          final receipt = imported[r['order_id']];
          final itemId = r['order_item_id'];
          final index = itemId is int ? -itemId - 1 : -1;
          qualified =
              receipt != null &&
              receipt.qualified &&
              index >= 0 &&
              index < receipt.items.length &&
              receipt.validLine(receipt.items[index]);
          identity =
              qualified
                  ? receipt.identity(index)
                  : 'import-return:${r['return_id']}:${r['order_item_id']}';
        } else {
          identity =
              r['product_id'] is int && (r['product_id'] as int) > 0
                  ? 'local:${r['product_id']}'
                  : localIds[r['order_item_id']] ??
                      'return-line:${r['return_id']}:${r['order_item_id']}';
        }
        add(
          _RecordedProductLine(
            identity,
            r['product_name'] is String ? r['product_name'] as String : '',
            qualified && r['qty'] is num ? -(r['qty'] as num) : null,
            _recordedLineMoney(
              r,
              r['line_total'] is num ? -(r['line_total'] as num) : null,
              false,
              qualified: qualified,
            ),
          ),
        );
      }
      final products = <RecordedProductLeader>[];
      for (final entry in lines.entries) {
        final bad =
            entry.value
                .where(
                  (l) =>
                      l.quantity is! num ||
                      !(l.quantity as num).toDouble().isFinite,
                )
                .length;
        final qty =
            bad == 0
                ? entry.value.fold<double>(
                  0,
                  (sum, l) => sum + (l.quantity as num).toDouble(),
                )
                : null;
        products.add(
          RecordedProductLeader(
            identity: entry.key,
            aggregationComplete: !entry.key.startsWith('import-line:'),
            name: entry.value.first.name,
            quantity: qty?.isFinite == true ? qty : null,
            lineCount: entry.value.length,
            unavailableQuantityCount:
                bad > 0
                    ? bad
                    : qty?.isFinite == true
                    ? 0
                    : entry.value.length,
            currencies: aggregateRecordedMoney(entry.value.map((e) => e.money)),
          ),
        );
      }
      products.sort((a, b) {
        if (a.quantity == null) {
          return b.quantity == null ? a.identity.compareTo(b.identity) : 1;
        }
        if (b.quantity == null) return -1;
        final order = b.quantity!.compareTo(a.quantity!);
        return order == 0 ? a.identity.compareTo(b.identity) : order;
      });
      final customerCodes = <String, Map<int, List<Map<String, Object?>>>>{};
      for (final row in financial) {
        final id = row['customer_id'];
        if (id is int) {
          final code =
              row['currency_code'] is String
                  ? row['currency_code'] as String
                  : '';
          ((customerCodes[code] ??= {})[id] ??= []).add(row);
        }
      }
      final customerGroups = <RecordedCustomerCurrencyLeaders>[];
      for (final code in customerCodes.keys.toList()..sort()) {
        final groups = customerCodes[code]!;
        final all = groups.values.expand((e) => e).toList();
        final overall =
            aggregateRecordedMoney(all.map(_recordedFinancialSource)).single;
        final customers = [
          for (final group in groups.entries)
            RecordedCustomerLeader(
              customerId: group.key,
              name: group.value.first['customer_label'] as String,
              rank: null,
              totals:
                  aggregateRecordedMoney(
                    group.value.map(_recordedFinancialSource),
                  ).single,
            ),
        ];
        final rankingAvailable =
            overall.available && customers.every((c) => c.totals.available);
        customers.sort((a, b) {
          if (!rankingAvailable) return a.customerId.compareTo(b.customerId);
          final order = b.totals.revenueMinorUnits!.compareTo(
            a.totals.revenueMinorUnits!,
          );
          return order == 0 ? a.customerId.compareTo(b.customerId) : order;
        });
        customerGroups.add(
          RecordedCustomerCurrencyLeaders(
            currencyCode: code,
            rankingAvailable: rankingAvailable,
            customerCount: customers.length,
            unavailableCount: rankingAvailable ? 0 : all.length,
            customers: [
              for (var i = 0; i < customers.length && i < limit; i++)
                RecordedCustomerLeader(
                  customerId: customers[i].customerId,
                  name: customers[i].name,
                  rank: rankingAvailable ? i + 1 : null,
                  totals: customers[i].totals,
                ),
            ],
          ),
        );
      }
      return RecordedLeaders(
        products: products.take(limit).toList(),
        customers: customerGroups,
        incompleteImportedCount: incompleteImports,
        unavailableProductCount: products.where((p) => !p.complete).length,
      );
    });
  }
}

/// Snapshot metadata for the explicit saved-calendar reporting contract.
class RecordedSavedDatePeriod {
  const RecordedSavedDatePeriod({
    required this.period,
    required this.range,
    required this.noZoneSuffixEntryCount,
  });
  final RecordedPeriod period;
  final SavedDateRange range;

  /// Selected records only. A missing suffix does not make saved money invalid.
  final int noZoneSuffixEntryCount;
}

RecordedPeriod _recordedPeriodFromRows(
  List<Map<String, Object?>> selected,
  int unassignedDateCount,
) {
  final sources = <Map<String, Object?>, RecordedMoneySource>{
    for (final row in selected) row: _recordedFinancialSource(row),
  };
  final byDay = <String, List<Map<String, Object?>>>{},
      byMethod = <String, List<Map<String, Object?>>>{};
  for (final row in selected) {
    (byDay[row['day'] as String] ??= []).add(row);
    (byMethod[row['payment_method'] is String
                ? row['payment_method'] as String
                : ''] ??=
            [])
        .add(row);
  }
  List<RecordedCurrencyTotals> totals(List<Map<String, Object?>> group) =>
      aggregateRecordedMoney(group.map((row) => sources[row]!));
  return RecordedPeriod(
    saleCount: selected.where((r) => r['entry_kind'] == 'sale').length,
    entryCount: selected.length,
    undatedEntryCount: unassignedDateCount,
    currencies: totals(selected),
    daily: [
      for (final day in byDay.keys.toList()..sort())
        RecordedDailyBucket(day: day, currencies: totals(byDay[day]!)),
    ],
    methods: [
      for (final method in byMethod.keys.toList()..sort())
        RecordedMethodBucket(
          method: method,
          saleCount:
              byMethod[method]!.where((r) => r['entry_kind'] == 'sale').length,
          currencies: totals(byMethod[method]!),
        ),
    ],
  );
}

const _recordedFinancialQuery =
    '''SELECT e.*,date(e.created_at) day,julianday(e.created_at) stamp,
$_recordedFinancialDetails''';
const _recordedSavedDateFinancialQuery =
    'SELECT e.*,$_recordedFinancialDetails';
const _recordedFinancialDetails =
    ''' (SELECT receipt_json FROM cloud_order_state s WHERE s.order_id=e.id LIMIT 1) receipt_json,
 (SELECT COUNT(*) FROM cloud_order_state s WHERE s.order_id=e.id) receipt_state_count,
 COALESCE((SELECT name FROM customers c WHERE c.id=e.customer_id),e.customer_name,'') customer_label
 FROM pos_financial_entries e''';
RecordedMoneySource _recordedFinancialSource(Map<String, Object?> row) =>
    RecordedMoneySource(
      currencyCode:
          row['currency_code'] is String ? row['currency_code'] as String : '',
      precision: row['currency_decimal_places'],
      isSale: row['entry_kind'] == 'sale',
      qualified:
          row['entry_kind'] != 'sale' ||
          row['source'] != 'web' ||
          _RecordedImport(row).qualified,
      amounts: {
        'revenue': row['total_amount'],
        'discount': row['discount_amount'],
        'tax': row['tax_amount'],
        'paid': row['paid_amount'],
        'due': row['due_amount'],
      },
    );
RecordedMoneySource _recordedLineMoney(
  Map<String, Object?> row,
  Object? revenue,
  bool sale, {
  bool qualified = true,
}) => RecordedMoneySource(
  currencyCode:
      row['currency_code'] is String ? row['currency_code'] as String : '',
  precision: row['currency_decimal_places'],
  isSale: sale,
  qualified: qualified,
  amounts: {'revenue': revenue},
);

class _RecordedProductLine {
  const _RecordedProductLine(
    this.identity,
    this.name,
    this.quantity,
    this.money,
  );
  final String identity, name;
  final Object? quantity;
  final RecordedMoneySource money;
}

class _RecordedImport {
  _RecordedImport(this.order) {
    try {
      if (order['receipt_state_count'] != 1 ||
          order['receipt_json'] is! String) {
        return;
      }
      final decoded = jsonDecode(order['receipt_json'] as String);
      if (decoded is! Map) return;
      final data = decodeFirestoreFields(Map<String, dynamic>.from(decoded));
      final shop = data['shopId'];
      if (shop is String && shop.trim().isNotEmpty) sourceShop = shop;
      final rawItems = data['items'];
      if (rawItems is List) items = List.unmodifiable(rawItems);
      final code = data['currency'], places = data['currencyDecimalPlaces'];
      qualified =
          code is String &&
          code.trim().isNotEmpty &&
          code == order['currency_code'] &&
          places is int &&
          places >= 0 &&
          places <= 4 &&
          places == order['currency_decimal_places'] &&
          items.isNotEmpty &&
          !isNonEconomicOrderProjection(
            protocol:
                data['protocol'] is String ? data['protocol'] as String : null,
            hasEconomicOwner: data.containsKey('economicOwner'),
            hasBookkeepingAction: data.containsKey('bookkeepingAction'),
          );
      if (qualified) {
        for (final entry
            in const {
              'totalAmount': 'total_amount',
              'discountAmount': 'discount_amount',
              'tax': 'tax_amount',
              'paidAmount': 'paid_amount',
              'dueAmount': 'due_amount',
            }.entries) {
          final value = data[entry.key];
          if (value is! num ||
              !fitsSavedMoneyPrecision(value.toDouble(), places as int)) {
            qualified = false;
            break;
          }
          if (entry.key != 'paidAmount' && entry.key != 'dueAmount') {
            final saved = order[entry.value];
            if (saved is! num ||
                sumSavedMoney([value.toDouble()], places) !=
                    sumSavedMoney([saved.toDouble()], places)) {
              qualified = false;
              break;
            }
          }
        }
      }
      if (qualified && items.any((i) => !validLine(i))) qualified = false;
    } catch (_) {
      qualified = false;
      items = const [];
    }
  }
  final Map<String, Object?> order;
  bool qualified = false;
  String? sourceShop;
  List<dynamic> items = const [];
  bool validLine(dynamic item) {
    if (item is! Map) return false;
    final id = item['productId'],
        name = item['productName'] ?? item['name'],
        qty = item['quantity'],
        total = item['total'];
    final p = order['currency_decimal_places'];
    return id is String &&
        id.trim().isNotEmpty &&
        name is String &&
        name.trim().isNotEmpty &&
        qty is num &&
        qty.toDouble().isFinite &&
        qty >= 0 &&
        total is num &&
        p is int &&
        fitsSavedMoneyPrecision(total.toDouble(), p) &&
        (!item.containsKey('currency') ||
            item['currency'] == order['currency_code']) &&
        (!item.containsKey('currencyDecimalPlaces') ||
            (item['currencyDecimalPlaces'] is int &&
                item['currencyDecimalPlaces'] == p));
  }

  String identity(int index) {
    final item = items[index];
    final id = item is Map ? item['productId'] : null;
    return sourceShop != null && id is String && id.trim().isNotEmpty
        ? 'remote:${jsonEncode([sourceShop, id])}'
        : 'import-line:${order['id']}:$index';
  }
}
