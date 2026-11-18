import 'dart:convert';
import 'recorded_financial_date_query.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import '../utils/firestore_value.dart';
import '../utils/recorded_money_aggregation.dart';
import '../utils/recorded_profit.dart';
import '../utils/saved_money.dart';
import 'economic_order_guard.dart';

class _ProfitInput {
  _ProfitInput(
    this.code,
    this.places,
    this.product,
    this.name,
    this.category,
    this.day,
    this.quantity,
    this.sales,
    this.cost,
    this.estimated,
    this.qualified,
  );
  final String code, product, name, category, day;
  final Object? places;
  final double? quantity, sales, cost;
  final bool estimated, qualified;
}

// Financial status is distinct from fulfillment status. Retained cancelled,
// voided, or unknown rows are evidence to review, not zero-value sales/refunds.
// `paid` is the legacy financial alias still recognized by SaleReturnService.
// `refunded` is eligible only with the additional all-history proof below.
bool _supportedFinancialStatus(Object? status) =>
    status == 'completed' ||
    status == 'due' ||
    status == 'paid' ||
    status == 'refunded';

/// Read-only report. Saved costs have no currency/provenance marker; they are
/// not promoted to verified historical cost. Current-product fallback is an
/// explicitly separate estimate, only when its own currency matches.
Future<RecordedProfitReport> readRecordedProfit(
  DatabaseExecutor tx, {
  DateTime? from,
  DateTime? to,
  String? branchId,
  RecordedDateSources? savedDates,
}) async {
  if (branchId != null) {
    throw UnsupportedError('RECORDED_PROFIT_BRANCH_SCOPE_UNAVAILABLE');
  }
  String day(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  String range(String field) =>
      '${from == null ? '' : " AND date($field,'localtime')>=?"}${to == null ? '' : " AND date($field,'localtime')<?"}';
  List<Object?> args() => [
    if (from != null) day(from),
    if (to != null) day(to),
  ];
  final orders =
      savedDates?.orders ??
      await tx.rawQuery('''SELECT o.*,date(o.created_at,'localtime') day,
    (SELECT receipt_json FROM cloud_order_state s WHERE s.order_id=o.id LIMIT 1) receipt_json,
    (SELECT COUNT(*) FROM cloud_order_state s WHERE s.order_id=o.id) receipt_state_count
    FROM orders o WHERE 1=1 ${range('o.created_at')}''', args());
  final localRows =
      savedDates?.localLines ??
      await tx.rawQuery(
        '''SELECT i.*,p.cost_price current_cost,p.currency_code current_code,p.category_id
    FROM order_items i JOIN orders o ON o.id=i.order_id LEFT JOIN products p ON p.id=i.product_id
    WHERE COALESCE(o.source,'')<>'web' ${range('o.created_at')}''',
        args(),
      );
  final local = <int, List<Map<String, Object?>>>{};
  for (final row in localRows) {
    (local[row['order_id'] as int] ??= []).add(row);
  }
  final inputs = <_ProfitInput>[];
  final basis = <RecordedMoneySource>[];
  final headerNet = <String, List<BigInt?>>{};
  var badSources = 0;
  var ambiguousImportUnits = 0;
  double? number(Object? x) =>
      x is num && x.toDouble().isFinite ? x.toDouble() : null;
  String codeOf(Map<String, Object?> r) =>
      r['currency_code'] is String ? r['currency_code'] as String : '';
  for (final order in orders) {
    final code = codeOf(order), places = order['currency_decimal_places'];
    final id = order['id'] as int;
    final imported = order['source'] == 'web' ? _ProfitImport(order) : null;
    if (imported != null && !imported.unitProvenanceQualified) {
      ambiguousImportUnits++;
    }
    final lines =
        imported == null
            ? (local[id] ?? [])
            : [
              for (var i = 0; i < imported.items.length; i++)
                {
                  'product_id': imported.identity(i),
                  'product_name':
                      imported.items[i] is Map
                          ? (imported.items[i]['productName'] ??
                              imported.items[i]['name'])
                          : '',
                  'qty':
                      imported.items[i] is Map
                          ? imported.items[i]['quantity']
                          : null,
                  'line_total':
                      imported.items[i] is Map
                          ? imported.items[i]['total']
                          : null,
                  // Frozen imported costs have no separately authoritative cost unit either.
                  'unit_cost':
                      imported.items[i] is Map
                          ? imported.items[i]['cost']
                          : null,
                },
            ];
    var qualified =
        _supportedFinancialStatus(order['status']) &&
        (imported == null || imported.qualified) &&
        lines.isNotEmpty &&
        order['day'] is String;
    final amounts = <String, Object?>{
      'revenue': order['total_amount'],
      'discount': order['discount_amount'],
      'service': order['service_charge'],
      'delivery': order['delivery_fee'],
    };
    final money =
        aggregateRecordedMoney([
          RecordedMoneySource(
            currencyCode: code,
            precision: places,
            amounts: amounts,
            qualified: qualified,
          ),
        ]).single;
    qualified &= money.available && _completeSale(order, lines, places);
    if (order['status'] == 'refunded') {
      qualified &= await _coherentFullRefund(tx, order);
    }
    (headerNet[code] ??= []).add(
      qualified
          ? _profitUnits(order['total_amount'], places)! -
              _profitUnits(order['tax_amount'], places)!
          : null,
    );
    final sum = lines.fold<double>(
      0,
      (v, r) => v + (number(r['line_total']) ?? double.nan),
    );
    final discount = number(order['discount_amount']);
    final keep =
        sum > 0 && discount != null
            ? (sum - discount.clamp(0, sum)) / sum
            : 1.0;
    if (!sum.isFinite || discount == null) qualified = false;
    basis.add(
      RecordedMoneySource(
        currencyCode: code,
        precision: places,
        amounts: amounts,
        qualified: qualified,
      ),
    );
    if (!qualified || (imported != null && imported.sourceShop == null)) {
      badSources++;
    }
    if (lines.isEmpty) {
      inputs.add(
        _ProfitInput(
          code,
          places,
          'missing:$id',
          '',
          'none',
          order['day'] as String? ?? '',
          null,
          null,
          null,
          false,
          false,
        ),
      );
    }
    for (var i = 0; i < lines.length; i++) {
      final row = lines[i],
          qty = number(lines[i]['qty']),
          total = number(lines[i]['line_total']);
      final storedCost = number(row['unit_cost']);
      final currentCost = number(row['current_cost']);
      final canEstimate =
          imported == null &&
          storedCost != null &&
          storedCost <= 0 &&
          currentCost != null &&
          currentCost > 0 &&
          row['current_code'] == code &&
          places is int &&
          fitsSavedMoneyPrecision(currentCost, places);
      final valid =
          qualified && qty != null && qty > 0 && total != null && total >= 0;
      final product =
          imported != null
              ? imported.identity(i)
              : row['product_id'] is int
              ? 'local:${row['product_id']}'
              : 'line:${row['id']}';
      inputs.add(
        _ProfitInput(
          code,
          places,
          product,
          row['product_name'] is String ? row['product_name'] as String : '',
          '${row['category_id'] ?? 'none'}',
          order['day'] as String? ?? '',
          valid ? qty : null,
          valid ? total * keep : null,
          valid && canEstimate ? currentCost * qty : null,
          valid && canEstimate,
          valid,
        ),
      );
    }
    // Fees are income without an associated product cost, as in the old report.
    for (final key in ['service_charge', 'delivery_fee']) {
      final amount = number(order[key]);
      if (amount != null && amount > 0) {
        inputs.add(
          _ProfitInput(
            code,
            places,
            'fee:$key',
            key,
            'fees',
            order['day'] as String? ?? '',
            qualified ? 0 : null,
            amount,
            0,
            false,
            qualified,
          ),
        );
      }
    }
  }
  final returns =
      savedDates?.returns ??
      await tx.rawQuery(
        '''SELECT r.*,date(r.created_at,'localtime') day,o.status original_status,o.source original_source FROM sale_returns r LEFT JOIN orders o ON o.id=r.order_id WHERE 1=1 ${range('r.created_at')}''',
        args(),
      );
  final returnItems =
      savedDates?.returnLines ??
      await tx.rawQuery(
        '''SELECT i.*,p.category_id FROM sale_return_items i JOIN sale_returns r ON r.id=i.return_id LEFT JOIN products p ON p.id=i.product_id WHERE 1=1 ${range('r.created_at')}''',
        args(),
      );
  for (final credit in returns) {
    final code = codeOf(credit), places = credit['decimal_places'];
    final lines =
        returnItems.where((r) => r['return_id'] == credit['id']).toList();
    _ProfitImport? originalImport;
    Map<String, Object?>? originalOrder;
    if (credit['original_source'] == 'web' ||
        credit['original_status'] == 'refunded') {
      final originalRows = await tx.rawQuery(
        "SELECT o.*,(SELECT receipt_json FROM cloud_order_state s WHERE s.order_id=o.id LIMIT 1) receipt_json,(SELECT COUNT(*) FROM cloud_order_state s WHERE s.order_id=o.id) receipt_state_count FROM orders o WHERE o.id=?",
        [credit['order_id']],
      );
      if (originalRows.length == 1) {
        originalOrder = originalRows.single;
        if (credit['original_source'] == 'web') {
          originalImport = _ProfitImport(originalOrder);
        }
      }
    }
    if (credit['original_source'] == 'web' &&
        originalImport?.unitProvenanceQualified != true) {
      ambiguousImportUnits++;
    }
    final valid =
        (credit['original_source'] != 'web' ||
            originalImport?.qualified == true) &&
        lines.isNotEmpty &&
        credit['day'] is String &&
        _supportedFinancialStatus(credit['original_status']) &&
        (credit['original_status'] != 'refunded' ||
            (originalOrder != null &&
                await _coherentFullRefund(tx, originalOrder))) &&
        _completeReturn(credit, lines, places);
    final amounts = <String, Object?>{
      for (final entry
          in {
            'revenue': 'amount',
            'discount': 'discount_amount',
            'service': 'service_charge',
            'delivery': 'delivery_fee',
          }.entries)
        entry.key:
            number(credit[entry.value]) == null
                ? null
                : -number(credit[entry.value])!,
    };
    basis.add(
      RecordedMoneySource(
        currencyCode: code,
        precision: places,
        amounts: amounts,
        qualified: valid,
      ),
    );
    (headerNet[code] ??= []).add(
      valid
          ? -(_profitUnits(credit['amount'], places)! -
              _profitUnits(credit['tax_amount'], places)!)
          : null,
    );
    if (!valid) badSources++;
    if (lines.isEmpty) {
      inputs.add(
        _ProfitInput(
          code,
          places,
          'missing-return:${credit['id']}',
          '',
          'none',
          credit['day'] as String? ?? '',
          null,
          null,
          null,
          false,
          false,
        ),
      );
    }
    for (final row in lines) {
      final qty = number(row['qty']), total = number(row['net_sales']);
      final itemId = row['order_item_id'];
      final index = itemId is int ? -itemId - 1 : -1;
      final importedIdentity =
          originalImport != null &&
          originalImport.qualified &&
          index >= 0 &&
          index < originalImport.items.length;
      final rowValid =
          valid &&
          qty != null &&
          qty > 0 &&
          total != null &&
          total >= 0 &&
          (row['restock'] == 0 || row['restock'] == 1) &&
          (credit['original_source'] != 'web' || importedIdentity);
      final product =
          credit['original_source'] == 'web'
              ? importedIdentity
                  ? originalImport.identity(index)
                  : 'return-line:${credit['id']}:${row['order_item_id']}'
              : row['product_id'] is int && (row['product_id'] as int) > 0
              ? 'local:${row['product_id']}'
              : 'return-line:${credit['id']}:${row['order_item_id']}';
      inputs.add(
        _ProfitInput(
          code,
          places,
          product,
          row['product_name'] as String? ?? '',
          '${row['category_id'] ?? 'none'}',
          credit['day'] as String? ?? '',
          rowValid ? -qty : null,
          rowValid ? -total : null,
          rowValid && row['restock'] == 0 ? 0 : null,
          false,
          rowValid,
        ),
      );
    }
    // Return net_sales already includes allocated service/delivery; do not
    // subtract those components a second time.
  }
  // Keep expense branch/date semantics, but read inside the same snapshot.
  final expenseRows =
      savedDates?.expenses ??
      await tx.rawQuery(
        "SELECT * FROM expenses WHERE sync_status<>'deleted' ${from == null ? '' : 'AND date>=?'} ${to == null ? '' : 'AND date<?'} ${branchId == null ? '' : "AND (branch_id IS NULL OR branch_id=?)"}",
        [
          if (from != null) from.toIso8601String(),
          if (to != null) to.toIso8601String(),
          if (branchId != null) branchId,
        ],
      );
  final expenseSources = [
    for (final e in expenseRows)
      RecordedMoneySource(
        currencyCode: codeOf(e),
        precision: e['currency_decimal_places'],
        amounts: {'expenses': e['amount']},
        qualified: number(e['amount']) != null && number(e['amount'])! > 0,
      ),
  ];
  final expenseTotals = aggregateRecordedMoney(expenseSources);
  final unknownExpenses =
      expenseSources
          .where(
            (e) =>
                e.currencyCode.trim().isEmpty ||
                e.precision is! int ||
                (e.precision as int) < 0 ||
                (e.precision as int) > 4,
          )
          .length;
  final unassignableSources =
      basis
          .where(
            (e) =>
                e.currencyCode.trim().isEmpty ||
                e.precision is! int ||
                (e.precision as int) < 0 ||
                (e.precision as int) > 4,
          )
          .length;
  final basisTotals = aggregateRecordedMoney(basis);
  final codes =
      {
          <String>{
            ...basisTotals.map((e) => e.currencyCode),
            ...expenseTotals.map((e) => e.currencyCode),
          },
        }.single.toList()
        ..sort();
  final result = <RecordedProfitCurrency>[];
  for (final code in codes) {
    final rows = inputs.where((r) => r.code == code).toList();
    final bases = basisTotals.where((e) => e.currencyCode == code).firstOrNull;
    final expense =
        expenseTotals.where((e) => e.currencyCode == code).firstOrNull;
    final places = bases?.precision ?? expense?.precision;
    final compatible =
        (bases == null || bases.available) &&
        (expense == null || expense.available) &&
        (bases == null ||
            expense == null ||
            bases.precision == expense.precision);
    String? sum(Iterable<double?> values) {
      final list = values.toList();
      if (!compatible || places == null || list.any((v) => v == null)) {
        return null;
      }
      return sumSavedMoney(list.isEmpty ? [0] : list.cast<double>(), places);
    }

    String? subtract(String? a, String? b) {
      if (a == null || b == null || places == null) return null;
      final scale = BigInt.from(10).pow(places);
      final units =
          BigInt.parse(a.replaceAll('.', '')) -
          BigInt.parse(b.replaceAll('.', ''));
      final negative = units.isNegative, abs = units.abs();
      if (abs > BigInt.from(9007199254740991)) return null;
      return '${negative ? '-' : ''}${abs ~/ scale}${places == 0 ? '' : '.${(abs % scale).toString().padLeft(places, '0')}'}';
    }

    final netInputs = headerNet[code] ?? <BigInt?>[];
    final sales =
        compatible && !netInputs.contains(null)
            ? _profitUnitText(
              netInputs.fold<BigInt>(BigInt.zero, (v, u) => v + u!),
              places,
            )
            : null;
    final unknown = rows.where((r) => r.cost == null || !r.qualified).length;
    final estimated = rows.where((r) => r.estimated).length;
    final cost = sum(rows.map((r) => r.cost));
    final gross = subtract(sales, cost);
    final expenses =
        expense?.amounts['expenses'] ??
        (places == null ? null : sumSavedMoney([0], places));
    final net =
        (savedDates?.unassignedDateCount ?? 0) == 0 &&
                unknownExpenses == 0 &&
                unassignableSources == 0 &&
                ambiguousImportUnits == 0
            ? subtract(gross, expenses)
            : null;
    List<RecordedProfitRow> grouped(
      String Function(_ProfitInput) key,
      String Function(_ProfitInput) name,
    ) {
      final groups = <String, List<_ProfitInput>>{};
      for (final row in rows) {
        (groups[key(row)] ??= []).add(row);
      }
      return [
        for (final entry in groups.entries)
          () {
            final lineSales = sum(entry.value.map((r) => r.sales)),
                lineCost = sum(entry.value.map((r) => r.cost));
            final qty =
                entry.value.any((r) => r.quantity == null)
                    ? null
                    : entry.value.fold<double>(0, (v, r) => v + r.quantity!);
            return RecordedProfitRow(
              key: entry.key,
              name: name(entry.value.first),
              quantity: qty?.isFinite == true ? qty : null,
              sales: lineSales,
              estimatedCost: lineCost,
              estimatedProfit: subtract(lineSales, lineCost),
              unknownCostCount:
                  entry.value
                      .where((r) => r.cost == null || !r.qualified)
                      .length,
              estimatedCostCount: entry.value.where((r) => r.estimated).length,
            );
          }(),
      ];
    }

    result.add(
      RecordedProfitCurrency(
        currencyCode: code,
        precision: places,
        sourceCount: (bases?.entryCount ?? 0) + (expense?.entryCount ?? 0),
        sales: sales,
        expenses: compatible ? expenses : null,
        profit: estimated == 0 ? gross : null,
        estimatedCost: cost,
        estimatedProfit: gross,
        netProfit: estimated == 0 ? net : null,
        estimatedNetProfit: net,
        unknownCostCount: unknown,
        estimatedCostCount: estimated,
        complete: compatible && unknown == 0 && estimated == 0 && net != null,
        byProduct: grouped((r) => r.product, (r) => r.name),
        byCategory: grouped((r) => r.category, (r) => r.category),
        byDay: grouped((r) => r.day, (r) => r.day),
      ),
    );
  }
  return RecordedProfitReport(
    saleCount: orders.length,
    returnCount: returns.length,
    unknownExpenseCount: unknownExpenses,
    unavailableSourceCount:
        badSources + result.where((r) => r.sales == null).length,
    currencies: result,
  );
}

class _ProfitImport {
  _ProfitImport(this.order) {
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
      unitProvenanceQualified =
          code is String &&
          code.trim().isNotEmpty &&
          code == order['currency_code'] &&
          places is int &&
          places >= 0 &&
          places <= 4 &&
          order['currency_decimal_places'] is int &&
          places == order['currency_decimal_places'];
      qualified =
          unitProvenanceQualified &&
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
  bool unitProvenanceQualified = false;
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

BigInt? _profitUnits(Object? amount, Object? places) {
  if (amount is! num ||
      places is! int ||
      places < 0 ||
      places > 4 ||
      !fitsSavedMoneyPrecision(amount.toDouble(), places)) {
    return null;
  }
  return BigInt.parse(
    amount.toDouble().toStringAsFixed(places).replaceAll('.', ''),
  );
}

bool _completeSale(
  Map<String, Object?> order,
  List<Map<String, Object?>> lines,
  Object? places,
) {
  final subtotal = _profitUnits(order['subtotal'], places),
      discount = _profitUnits(order['discount_amount'], places),
      tax = _profitUnits(order['tax_amount'], places),
      service = _profitUnits(order['service_charge'], places),
      delivery = _profitUnits(order['delivery_fee'], places),
      total = _profitUnits(order['total_amount'], places);
  if (subtotal == null ||
      discount == null ||
      tax == null ||
      service == null ||
      delivery == null ||
      total == null ||
      [
        subtotal,
        discount,
        tax,
        service,
        delivery,
        total,
      ].any((u) => u.isNegative) ||
      discount > subtotal) {
    return false;
  }
  var sum = BigInt.zero;
  for (final row in lines) {
    final u = _profitUnits(row['line_total'], places);
    if (u == null || u.isNegative) return false;
    sum += u;
  }
  return sum == subtotal &&
      subtotal - discount + tax + service + delivery == total;
}

bool _completeReturn(
  Map<String, Object?> credit,
  List<Map<String, Object?>> lines,
  Object? places,
) {
  final total = _profitUnits(credit['amount'], places),
      tax = _profitUnits(credit['tax_amount'], places),
      subtotal = _profitUnits(credit['subtotal'], places),
      discount = _profitUnits(credit['discount_amount'], places),
      service = _profitUnits(credit['service_charge'], places),
      delivery = _profitUnits(credit['delivery_fee'], places);
  if (total == null ||
      tax == null ||
      subtotal == null ||
      discount == null ||
      service == null ||
      delivery == null ||
      [
        total,
        tax,
        subtotal,
        discount,
        service,
        delivery,
      ].any((u) => u.isNegative) ||
      subtotal - discount + tax + service + delivery != total) {
    return false;
  }
  var amounts = BigInt.zero, taxes = BigInt.zero, net = BigInt.zero;
  for (final row in lines) {
    final a = _profitUnits(row['amount'], places),
        t = _profitUnits(row['tax_amount'], places),
        n = _profitUnits(row['net_sales'], places);
    if (a == null ||
        t == null ||
        n == null ||
        a.isNegative ||
        t.isNegative ||
        n.isNegative ||
        a - t != n) {
      return false;
    }
    amounts += a;
    taxes += t;
    net += n;
  }
  return amounts == total && taxes == tax && net == total - tax;
}

Future<bool> _coherentFullRefund(
  DatabaseExecutor tx,
  Map<String, Object?> order,
) async {
  final places = order['currency_decimal_places'];
  final imported = order['source'] == 'web' ? _ProfitImport(order) : null;
  if (imported != null && !imported.qualified) return false;
  final originals =
      imported == null
          ? await tx.query(
            'order_items',
            where: 'order_id=?',
            whereArgs: [order['id']],
          )
          : <Map<String, Object?>>[
            for (var i = 0; i < imported.items.length; i++)
              {
                'id': -(i + 1),
                'qty': imported.items[i]['quantity'],
                'line_total': imported.items[i]['total'],
              },
          ];
  if (originals.isEmpty || !_completeSale(order, originals, places)) {
    return false;
  }
  final credits = await tx.query(
    'sale_returns',
    where: 'order_id=?',
    whereArgs: [order['id']],
  );
  if (credits.isEmpty) return false;
  final quantities = <Object?, _RecordedQuantity>{},
      lineAmounts = <Object?, BigInt>{};
  final componentTotals = <String, BigInt>{
    for (final f in [
      'amount',
      'tax_amount',
      'discount_amount',
      'service_charge',
      'delivery_fee',
      'subtotal',
    ])
      f: BigInt.zero,
  };
  for (final credit in credits) {
    if (credit['currency_code'] != order['currency_code'] ||
        credit['decimal_places'] is! int ||
        credit['decimal_places'] != places) {
      return false;
    }
    final lines = await tx.query(
      'sale_return_items',
      where: 'return_id=?',
      whereArgs: [credit['id']],
    );
    if (lines.isEmpty || !_completeReturn(credit, lines, places)) return false;
    for (final entry in componentTotals.entries.toList()) {
      final units = _profitUnits(credit[entry.key], places);
      if (units == null) return false;
      componentTotals[entry.key] = entry.value + units;
    }
    for (final line in lines) {
      final id = line['order_item_id'],
          qty = line['qty'],
          money = _profitUnits(line['line_total'], places);
      if (!originals.any((o) => o['id'] == id) ||
          qty is! num ||
          !qty.toDouble().isFinite ||
          qty <= 0 ||
          money == null ||
          money.isNegative ||
          (line['restock'] != 0 && line['restock'] != 1)) {
        return false;
      }
      final quantity = _RecordedQuantity.fromNumber(qty);
      quantities[id] = quantities[id]?.plus(quantity) ?? quantity;
      lineAmounts[id] = (lineAmounts[id] ?? BigInt.zero) + money;
    }
  }
  for (final entry in componentTotals.entries) {
    if (entry.value !=
        _profitUnits(
          order[entry.key == 'amount' ? 'total_amount' : entry.key],
          places,
        )) {
      return false;
    }
  }
  for (final original in originals) {
    final qty = original['qty'];
    if (qty is! num || !qty.toDouble().isFinite || qty <= 0) return false;
    final recorded = quantities[original['id']];
    if (recorded == null ||
        !recorded.sameAs(_RecordedQuantity.fromNumber(qty)) ||
        lineAmounts[original['id']] !=
            _profitUnits(original['line_total'], places)) {
      return false;
    }
  }
  return true;
}

String? _profitUnitText(BigInt units, int? places) {
  if (places == null ||
      places < 0 ||
      places > 4 ||
      units.abs() > BigInt.from(9007199254740991)) {
    return null;
  }
  final scale = BigInt.from(10).pow(places), abs = units.abs();
  return '${units.isNegative ? '-' : ''}${abs ~/ scale}${places == 0 ? '' : '.${(abs % scale).toString().padLeft(places, '0')}'}';
}

/// Exact arithmetic over the canonical decimal tokens actually stored/read.
/// This is not a guessed quantity grid or a tolerance. For example the tokens
/// 0.1 and 0.2 sum to 0.3; an original token 0.30000000000000004 remains distinct.
class _RecordedQuantity {
  _RecordedQuantity(BigInt coefficient, int exponent) {
    while (coefficient != BigInt.zero &&
        coefficient % BigInt.from(10) == BigInt.zero) {
      coefficient ~/= BigInt.from(10);
      exponent++;
    }
    this.coefficient = coefficient;
    this.exponent = coefficient == BigInt.zero ? 0 : exponent;
  }
  late final BigInt coefficient;
  late final int exponent;
  factory _RecordedQuantity.fromNumber(num value) {
    // Callers establish positive finite stored quantities before construction.
    final parts = value.toString().toLowerCase().split('e');
    final mantissa = parts.first;
    final point = mantissa.indexOf('.');
    final fraction = point < 0 ? 0 : mantissa.length - point - 1;
    return _RecordedQuantity(
      BigInt.parse(mantissa.replaceAll('.', '')),
      (parts.length == 2 ? int.parse(parts.last) : 0) - fraction,
    );
  }
  _RecordedQuantity plus(_RecordedQuantity other) {
    final common = exponent < other.exponent ? exponent : other.exponent;
    return _RecordedQuantity(
      coefficient * BigInt.from(10).pow(exponent - common) +
          other.coefficient * BigInt.from(10).pow(other.exponent - common),
      common,
    );
  }

  bool sameAs(_RecordedQuantity other) =>
      coefficient == other.coefficient && exponent == other.exponent;
}
