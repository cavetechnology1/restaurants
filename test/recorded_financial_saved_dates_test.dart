import 'dart:io';
import 'package:cave_restaurants/core/utils/saved_calendar_date.dart';
import 'package:cave_restaurants/core/services/recorded_financial_date_query.dart';
import 'dart:convert';
import 'package:cave_restaurants/core/utils/firestore_value.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/expense_service.dart';
import 'package:cave_restaurants/core/services/reports_service.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late PathProviderPlatform previous;
  final expenses = ExpenseService(), reports = ReportsService();
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('recorded-expense-profit-');
    previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(dir.path);
    await AppDatabase.instance.init();
  });
  tearDown(() async {
    await AppDatabase.instance.close();
    PathProviderPlatform.instance = previous;
    await dir.delete(recursive: true);
  });
  Future<int> expense({
    double amount = 1,
    String? code = 'USD',
    int? places = 2,
    int? id,
    String? key,
    String note = '',
    bool recurring = false,
    DateTime? date,
  }) => expenses.save(
    id: id,
    date: date ?? DateTime(2026, 1, 31),
    category: 'rent',
    amount: amount,
    currencyCode: code,
    currencyDecimalPlaces: places,
    creationId: key,
    note: note,
    recurring: recurring,
  );
  Future<int> sale({
    String code = 'USD',
    int places = 2,
    double total = 10,
    double savedCost = 2,
    double currentCost = 2,
    String productCode = 'USD',
    double qty = 1,
    double discount = 0,
    String status = 'completed',
  }) async {
    final db = AppDatabase.instance.db;
    final product = await db.insert('products', {
      'name': 'Same',
      'barcode': 'BAR-${(await db.query('products')).length}',
      'sku': 'SKU-${(await db.query('products')).length}',
      'cost_price': currentCost,
      'sell_price': total,
      'currency_code': productCode,
    });
    final id = await db.insert('orders', {
      'receipt_number': 'S-${(await db.query('orders')).length}',
      'user_id': 1,
      'subtotal': total,
      'total_amount': total - discount,
      'discount_amount': discount,
      'paid_amount': total - discount,
      'due_amount': 0,
      'currency_code': code,
      'currency_decimal_places': places,
      'payment_method': 'cash',
      'created_at': '2026-01-31T12:00:00Z',
      'status': status,
      'source': 'pos',
    });
    await db.insert('order_items', {
      'order_id': id,
      'product_id': product,
      'product_name': 'Same',
      'qty': qty,
      'unit_price': total / qty,
      'line_total': total,
      'unit_cost': savedCost,
    });
    return id;
  }

  Future<Map<String, List<Map<String, Object?>>>> snapshot() async {
    final db = AppDatabase.instance.db;
    final names = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table' ORDER BY name",
    );
    return {
      for (final n in names)
        n['name'] as String: await db.rawQuery('SELECT * FROM "${n['name']}"'),
    };
  }

  Future<void> credit(
    int order, {
    double amount = 10,
    double qty = 1,
    String code = 'USD',
    int precision = 2,
    int restock = 1,
    String date = '2026-02-01T12:00:00Z',
    double tax = 0,
    double service = 0,
    double delivery = 0,
  }) async {
    final db = AppDatabase.instance.db;
    final original =
        (await db.query(
          'order_items',
          where: 'order_id=?',
          whereArgs: [order],
        )).single;
    final id = 'R-${(await db.query('sale_returns')).length}';
    await db.insert('sale_returns', {
      'id': id,
      'fingerprint': id,
      'order_id': order,
      'actor_id': 1,
      'actor_name': 'Synthetic',
      'reason': 'Synthetic',
      'method': 'cash',
      'currency_code': code,
      'decimal_places': precision,
      'amount': amount,
      'tax_amount': tax,
      'discount_amount': 0,
      'service_charge': service,
      'delivery_fee': delivery,
      'subtotal': amount - tax - service - delivery,
      'created_at': date,
    });
    await db.insert('sale_return_items', {
      'return_id': id,
      'order_item_id': original['id'],
      'product_id': original['product_id'],
      'product_name': 'Same',
      'qty': qty,
      'restock': restock,
      'amount': amount,
      'tax_amount': tax,
      'unit_cost': original['unit_cost'],
      'net_sales': amount - tax,
      'line_total': amount - tax - service - delivery,
    });
  }

  SavedDateRange range(String start, [String? end]) => SavedDateRange(
    start: SavedRecordDate.tryParse(start)!.date,
    end: SavedRecordDate.tryParse(end ?? start)!.date,
  );
  Future<void> expenseDate(int id, Object raw) => AppDatabase.instance.db
      .update('expenses', {'date': raw}, where: 'id=?', whereArgs: [id]);
  Future<void> saleDate(int id, Object raw) => AppDatabase.instance.db.update(
    'orders',
    {'created_at': raw},
    where: 'id=?',
    whereArgs: [id],
  );

  test(
    'real legacy first-day exclusion is fixed only by additive saved-date reader',
    () async {
      final id = await expense(amount: 1.001, code: 'JOD', places: 3);
      await expenseDate(id, '2026-03-01');
      expect(
        await expenses.list(
          from: DateTime(2026, 3, 1),
          to: DateTime(2026, 4, 1),
        ),
        isEmpty,
      );
      final result = await expenses.listRecordedDates(
        range('2026-03-01', '2026-03-31'),
      );
      expect(result.expenses.single.id, id);
      expect(result.expenses.single.amount, 1.001);
      expect(result.noZoneSuffixEntryCount, 1);
      expect(result.unassignedDateCount, 0);
    },
  );
  test(
    'date-only naive and offset forms retain both inclusive boundary days',
    () async {
      final raws = [
        '2026-03-01',
        '2026-03-01 00:00:00',
        '2026-03-31T23:59:59.999999999-23:59',
        '2026-03-31T00:00:00+23:59',
        '2026-04-01',
        '2026-02-28T23:59:59Z',
      ];
      for (final raw in raws) {
        await expenseDate(await expense(), raw);
      }
      final result = await expenses.listRecordedDates(
        range('2026-03-01', '2026-03-31'),
      );
      expect(
        result.expenses.map((e) => e.recordedDate).toSet(),
        raws.take(4).toSet(),
      );
      expect(result.noZoneSuffixEntryCount, 2);
    },
  );
  test(
    'profit equal instants with distinct written days remain distinct',
    () async {
      await saleDate(await sale(savedCost: 0), '2026-03-01T00:30:00+02:00');
      await saleDate(
        await sale(total: 20, savedCost: 0),
        '2026-02-28T22:30:00Z',
      );
      final march = await reports.recordedSavedDateProfit(range('2026-03-01'));
      final feb = await reports.recordedSavedDateProfit(range('2026-02-28'));
      expect(march.report.saleCount, 1);
      expect(march.report.currencies.single.sales, '10.00');
      expect(march.report.currencies.single.byDay.single.key, '2026-03-01');
      expect(feb.report.currencies.single.sales, '20.00');
    },
  );
  test(
    'invalid financial dates remain globally partial and suppress every net',
    () async {
      await saleDate(await sale(savedCost: 0), '2026-03-01');
      await saleDate(await sale(savedCost: 0), '2026-02-30');
      await expenseDate(await expense(code: 'EUR'), 'bad-date');
      final before = await snapshot();
      final result = await reports.recordedSavedDateProfit(range('2026-03-01'));
      expect(result.report.saleCount, 1);
      expect(result.unassignedSaleDates, 1);
      expect(result.unassignedExpenseDates, 1);
      expect(result.unassignedDateCount, 2);
      expect(result.report.currencies.single.sales, '10.00');
      expect(result.report.currencies.single.estimatedNetProfit, isNull);
      expect(result.complete, false);
      expect(await snapshot(), before);
    },
  );
  test('deleted invalid expense is not a diagnostic contributor', () async {
    final id = await expense();
    await expenseDate(id, 'bad-date');
    await expenses.delete(id, cloudLinked: true);
    await saleDate(await sale(savedCost: 0), '2026-03-01');
    expect(
      (await expenses.listRecordedDates(
        range('2026-03-01'),
      )).unassignedDateCount,
      0,
    );
    final result = await reports.recordedSavedDateProfit(range('2026-03-01'));
    expect(result.unassignedExpenseDates, 0);
    expect(result.report.currencies.single.estimatedNetProfit, '8.00');
  });
  test(
    'candidate status and non-economic qualification match established reader',
    () async {
      for (final status in ['completed', 'due', 'draft', 'cancelled']) {
        await saleDate(await sale(status: status), '2026-03-01');
      }
      final imported = await sale();
      await saleDate(imported, '2026-03-01');
      final db = AppDatabase.instance.db;
      await db.update(
        'orders',
        {'source': 'web'},
        where: 'id=?',
        whereArgs: [imported],
      );
      await db.insert('cloud_order_state', {
        'cloud_id': 'projection',
        'order_id': imported,
        'snapshot_json': '{}',
        'receipt_json': jsonEncode(
          encodeFirestoreFields({'protocol': 'cave-pos-web-order-release-v99'}),
        ),
      });
      final old = await reports.recordedProfit();
      final next = await reports.recordedSavedDateProfit(null);
      expect(next.report.saleCount, old.saleCount);
      expect(next.report.unavailableSourceCount, old.unavailableSourceCount);
      expect(next.report.currencies.single.sales, old.currencies.single.sales);
      expect(next.report.complete, old.complete);
      await saleDate(imported, 'bad-date');
      final result = await reports.recordedSavedDateProfit(range('2026-03-01'));
      expect(result.unassignedSaleDates, 1);
      expect(result.report.currencies.single.estimatedNetProfit, isNull);
    },
  );
  test(
    'strict unsupported dates never normalize into selection or hide diagnostic',
    () async {
      for (final raw in [
        '2026-02-30',
        '2026-03-01T24:00:00',
        '2026-03-01T01:00:00Z\n',
        '2026-03-01junk',
        ' 2026-03-01',
        '2026-03-01T12:00:00+24:00',
      ]) {
        await expenseDate(await expense(), raw);
      }
      final selected = await expenses.listRecordedDates(range('2026-03-01'));
      expect(selected.expenses, isEmpty);
      expect(selected.unassignedDateCount, 6);
      final all = await reports.recordedSavedDateProfit(null);
      expect(all.unassignedExpenseDates, 6);
      expect(all.report.currencies, isEmpty);
      expect(all.complete, false);
    },
  );
  test('leap month and year boundaries use written Gregorian dates', () async {
    for (final raw in [
      '2024-02-28',
      '2024-02-29',
      '2024-03-01',
      '2025-12-31',
      '2026-01-01',
    ]) {
      await expenseDate(await expense(), raw);
    }
    expect(
      (await expenses.listRecordedDates(
        range('2024-02-28', '2024-02-29'),
      )).expenses.length,
      2,
    );
    expect(
      (await expenses.listRecordedDates(
        range('2025-12-31', '2026-01-01'),
      )).expenses.length,
      2,
    );
  });
  test(
    'full-refund proof stays across history while credit uses its written period',
    () async {
      final id = await sale(status: 'refunded');
      await saleDate(id, '2026-03-01T00:30:00+02:00');
      await credit(id, date: '2026-04-01T00:30:00+02:00');
      final march = await reports.recordedSavedDateProfit(
        range('2026-03-01', '2026-03-31'),
      );
      final april = await reports.recordedSavedDateProfit(range('2026-04-01'));
      expect(march.report.saleCount, 1);
      expect(march.report.returnCount, 0);
      expect(march.report.currencies.single.sales, '10.00');
      expect(april.report.saleCount, 0);
      expect(april.report.returnCount, 1);
      expect(april.report.currencies.single.sales, '-10.00');
    },
  );
  test(
    'all valid dates is explicit and unknown history never claims completeness',
    () async {
      await saleDate(await sale(), '2020-01-01');
      await saleDate(await sale(), 'bad-date');
      await expenseDate(await expense(), '2026-03-01');
      final before = await snapshot();
      final result = await reports.recordedSavedDateProfit(null);
      expect(result.range, isNull);
      expect(result.report.saleCount, 1);
      expect(result.unassignedSaleDates, 1);
      expect(result.noZoneSuffixEntryCount, 2);
      expect(result.complete, false);
      expect(await snapshot(), before);
    },
  );
  test(
    'native diagnostics are scalar and selected indexed sources stay bounded at scale',
    () async {
      final db = AppDatabase.instance.db;
      await db.execute(
        "WITH RECURSIVE s(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM s WHERE n<20000) INSERT INTO orders(receipt_number,user_id,subtotal,total_amount,paid_amount,currency_code,currency_decimal_places,created_at) SELECT 'H-'||n,1,1,1,1,'USD',2,CASE WHEN n%1000=0 THEN 'bad-date' ELSE '2020-01-01' END FROM s",
      );
      await db.execute(
        "WITH RECURSIVE s(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM s WHERE n<20000) INSERT INTO expenses(cloud_id,date,amount,currency_code,currency_decimal_places) SELECT 'E-'||n,CASE WHEN n%1000=0 THEN 'bad-date' ELSE '2020-01-01' END,1,'USD',2 FROM s",
      );
      await saleDate(await sale(savedCost: 0), '2026-03-01');
      await expenseDate(await expense(), '2026-03-01');
      final selectedRange = range('2026-03-01');
      final diagnostics = await db.rawQuery(
        RecordedFinancialDateSql.diagnosticQuery,
      );
      expect(diagnostics.length, 1);
      expect(diagnostics.single['sales'], 20);
      expect(diagnostics.single['expenses'], 20);
      final sources = await db.transaction(
        (tx) => readRecordedDateSources(tx, selectedRange),
      );
      expect(sources.orders.length, 1);
      expect(sources.localLines.length, 1);
      expect(sources.expenses.length, 1);
      expect(sources.returns, isEmpty);
      expect(sources.unassignedDateCount, 40);
      final plan = await db.rawQuery(
        'EXPLAIN QUERY PLAN ${RecordedFinancialDateSql.orderCte(selectedRange)} SELECT id FROM saved_date_validation WHERE accepted=1',
        RecordedFinancialDateSql.args(selectedRange),
      );
      expect(
        plan.any(
          (r) =>
              r['detail'].toString().contains('idx_orders_date') &&
              r['detail'].toString().contains('created_at>'),
        ),
        true,
      );
      expect(
        (await reports.recordedSavedDateProfit(
          selectedRange,
        )).report.currencies.single.estimatedNetProfit,
        isNull,
      );
    },
  );
  test('recurrence rejects malformed saved dates without any writes', () async {
    for (final raw in [
      'bad-date',
      '2026-02-30',
      '2026-01-31T24:00:00',
      '2026-01-31\n',
      '2026-01-31T12:00:00+24:00',
    ]) {
      await expenseDate(await expense(recurring: true), raw);
    }
    final before = await snapshot();
    expect(await expenses.copyDueRecurring(DateTime(2026, 3, 31)), 0);
    expect(await snapshot(), before);
  });
  for (final scenario in [
    ('2011-12-30', DateTime(2026, 1, 30), '2026-01-30'),
    ('2026-03-01T00:30:00+02:00', DateTime(2026, 4, 1), '2026-04-01'),
    ('2026-12-31T23:30:00-02:00', DateTime(2027, 1, 31), '2027-01-31'),
    ('2026-01-31T23:30:00-02:00', DateTime(2026, 2, 28), '2026-02-28'),
  ]) {
    test('recurrence uses written civil day ${scenario.$1}', () async {
      final id = await expense(
        recurring: true,
        code: 'JOD',
        places: 3,
        amount: .001,
      );
      await expenseDate(id, scenario.$1);
      final db = AppDatabase.instance.db;
      final original =
          (await db.query('expenses', where: 'id=?', whereArgs: [id])).single;
      expect(await expenses.copyDueRecurring(scenario.$2), 1);
      final rows = await db.query('expenses', orderBy: 'id');
      expect(rows, hasLength(2));
      expect(rows.first['date'], scenario.$1);
      for (final field in [
        'amount',
        'currency_code',
        'currency_decimal_places',
        'note',
        'branch_id',
        'cloud_id',
      ]) {
        expect(rows.first[field], original[field]);
      }
      expect((rows.last['date'] as String).substring(0, 10), scenario.$3);
      expect(rows.last['amount'], .001);
      expect(rows.last['currency_code'], 'JOD');
      expect(rows.last['currency_decimal_places'], 3);
      final after = await snapshot();
      expect(await expenses.copyDueRecurring(scenario.$2), 0);
      expect(await snapshot(), after);
    });
  }
  for (final status in ['cancelled', 'voided', 'future-financial-status']) {
    test(
      'combined saved-date status $status never leaks fee or quantity',
      () async {
        final id = await sale(status: status);
        final db = AppDatabase.instance.db;
        await db.update(
          'orders',
          {'service_charge': 1, 'total_amount': 11, 'paid_amount': 11},
          where: 'id=?',
          whereArgs: [id],
        );
        await credit(id, amount: 11, service: 1);
        final before = await snapshot();
        final selected = [
          await reports.recordedSavedDateProfit(null),
          await reports.recordedSavedDateProfit(range('2026-01-31')),
          await reports.recordedSavedDateProfit(range('2026-02-01')),
        ];
        for (var i = 0; i < selected.length; i++) {
          final result = selected[i], report = result.report;
          expect(report.saleCount, i == 2 ? 0 : 1);
          expect(report.returnCount, i == 1 ? 0 : 1);
          expect(result.unassignedDateCount, 0);
          expect(result.complete, false);
          expect(report.unavailableSourceCount, greaterThan(0));
          final currency = report.currencies.single;
          expect(currency.sales, isNull);
          expect(currency.estimatedCostCount, 0);
          expect(currency.estimatedNetProfit, isNull);
          for (final row in [
            ...currency.byProduct,
            ...currency.byCategory,
            ...currency.byDay,
          ]) {
            expect(row.quantity, isNull);
            expect(row.sales, isNull);
            expect(row.estimatedCostCount, 0);
          }
        }
        expect(await snapshot(), before);
      },
    );
  }
  for (final status in ['completed', 'due', 'paid']) {
    test(
      'combined saved-date supported $status ignores fulfillment cancellation',
      () async {
        final id = await sale(status: status, savedCost: 0);
        await AppDatabase.instance.db.update(
          'orders',
          {'fulfillment_status': 'cancelled'},
          where: 'id=?',
          whereArgs: [id],
        );
        await credit(id, amount: 5, qty: .5, restock: 0);
        final before = await snapshot();
        final all = await reports.recordedSavedDateProfit(null);
        final original = await reports.recordedSavedDateProfit(
          range('2026-01-31'),
        );
        final returned = await reports.recordedSavedDateProfit(
          range('2026-02-01'),
        );
        expect(all.report.saleCount, 1);
        expect(all.report.returnCount, 1);
        expect(original.report.saleCount, 1);
        expect(original.report.returnCount, 0);
        expect(returned.report.saleCount, 0);
        expect(returned.report.returnCount, 1);
        expect(all.report.currencies.single.sales, '5.00');
        expect(original.report.currencies.single.sales, '10.00');
        expect(returned.report.currencies.single.sales, '-5.00');
        for (final result in [all, original, returned]) {
          expect(result.report.unavailableSourceCount, 0);
          expect(result.unassignedDateCount, 0);
        }
        expect(original.report.currencies.single.estimatedNetProfit, '8.00');
        expect(await snapshot(), before);
      },
    );
  }
  test(
    'combined saved-date refunded proof spans original and credit periods',
    () async {
      final id = await sale(status: 'refunded');
      await credit(id);
      final before = await snapshot();
      final all = await reports.recordedSavedDateProfit(null);
      final original = await reports.recordedSavedDateProfit(
        range('2026-01-31'),
      );
      final returned = await reports.recordedSavedDateProfit(
        range('2026-02-01'),
      );
      expect(all.report.currencies.single.sales, '0.00');
      expect(original.report.currencies.single.sales, '10.00');
      expect(returned.report.currencies.single.sales, '-10.00');
      for (final result in [all, original, returned]) {
        expect(result.report.unavailableSourceCount, 0);
        expect(result.unassignedDateCount, 0);
      }
      expect(await snapshot(), before);
    },
  );
  test(
    'combined saved-date malformed imported status evidence remains unavailable',
    () async {
      final id = await sale(status: 'cancelled');
      final db = AppDatabase.instance.db;
      await db.update(
        'orders',
        {'source': 'web'},
        where: 'id=?',
        whereArgs: [id],
      );
      await db.insert('cloud_order_state', {
        'cloud_id': 'combined-malformed',
        'order_id': id,
        'snapshot_json': '{}',
        'receipt_json': '{broken',
      });
      final before = await snapshot();
      for (final result in [
        await reports.recordedSavedDateProfit(null),
        await reports.recordedSavedDateProfit(range('2026-01-31')),
      ]) {
        expect(result.report.saleCount, 1);
        expect(result.report.unavailableSourceCount, greaterThan(0));
        expect(result.complete, false);
        expect(result.report.currencies.single.sales, isNull);
        expect(result.report.currencies.single.estimatedCostCount, 0);
      }
      expect(await snapshot(), before);
    },
  );
}
