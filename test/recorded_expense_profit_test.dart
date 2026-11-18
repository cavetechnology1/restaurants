import 'dart:io';
import 'dart:convert';
import 'package:cave_restaurants/core/utils/firestore_value.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/expense_service.dart';
import 'package:cave_restaurants/core/services/reports_service.dart';
import 'package:cave_restaurants/core/utils/recorded_expenses.dart';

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
  Future<List<Map<String, Object?>>> rows() =>
      AppDatabase.instance.db.query('expenses', orderBy: 'id');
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

  test('capture is explicit coherent metadata and has no fallback', () async {
    final db = AppDatabase.instance.db;
    final unit = await expenses.captureExpenseUnit();
    expect(unit!.currencyCode, 'USD');
    expect(unit.currencyDecimalPlaces, 2);
    await db.update(
      'currencies',
      {'decimal_places': 9},
      where: 'code=?',
      whereArgs: ['USD'],
    );
    expect(await expenses.captureExpenseUnit(), isNull);
    await db.update('shop_profile', {
      'base_currency': 'MISSING',
    }, where: 'id=1');
    expect(await expenses.captureExpenseUnit(), isNull);
  });
  test(
    'recorded JOD survives current settings changes and ordinary edit',
    () async {
      final id = await expense(amount: 1.001, code: 'JOD', places: 3);
      await AppDatabase.instance.db.update(
        'currencies',
        {'decimal_places': 0},
        where: 'code=?',
        whereArgs: ['USD'],
      );
      await expense(
        id: id,
        amount: 1.001,
        code: null,
        places: null,
        note: 'changed',
      );
      final e = (await expenses.list()).single;
      expect(e.currencyCode, 'JOD');
      expect(e.currencyDecimalPlaces, 3);
      expect(e.amount, 1.001);
      expect(
        summarizeRecordedExpenses([e]).currencies.single.amounts['expenses'],
        '1.001',
      );
    },
  );
  test('legacy remains unknown on note edit and recurrence', () async {
    final id = await expense(
      amount: .001,
      code: null,
      places: null,
      recurring: true,
    );
    await expense(
      id: id,
      amount: .001,
      code: null,
      places: null,
      note: 'legacy',
      recurring: true,
    );
    await expenses.copyDueRecurring(DateTime(2026, 2, 28));
    expect(
      (await expenses.list()).every(
        (e) => e.currencyCode == null && e.currencyDecimalPlaces == null,
      ),
      true,
    );
    expect(summarizeRecordedExpenses(await expenses.list()).unknownCount, 2);
  });
  test(
    'legacy unusual unchanged amount can be annotated without repair',
    () async {
      final id = await expense(code: null, places: null);
      await AppDatabase.instance.db.update(
        'expenses',
        {'amount': -.001},
        where: 'id=?',
        whereArgs: [id],
      );
      await expense(
        id: id,
        amount: -.001,
        code: null,
        places: null,
        note: 'raw',
      );
      expect((await rows()).single['amount'], -.001);
      expect((await rows()).single['currency_code'], isNull);
    },
  );
  test('ordinary edit cannot assign or change saved units', () async {
    final id = await expense();
    final before = await rows();
    await expectLater(
      expense(id: id, code: 'JOD', places: 3),
      throwsStateError,
    );
    expect(await rows(), before);
    final legacy = await expense(code: null, places: null);
    final all = await rows();
    await expectLater(expense(id: legacy), throwsStateError);
    expect(await rows(), all);
  });
  for (final amount in [0.0, -1.0, double.infinity, double.nan, .001]) {
    test('new known invalid amount $amount rejects before write', () async {
      final before = await rows();
      await expectLater(expense(amount: amount), throwsArgumentError);
      expect(await rows(), before);
    });
  }
  test(
    'same-code precision conflict and invalid persisted amounts unavailable',
    () async {
      await expense(amount: 1, places: 2);
      await expense(amount: 1.001, places: 3);
      final r = summarizeRecordedExpenses(await expenses.list());
      expect(r.currencies.single.available, false);
      await AppDatabase.instance.db.delete('expenses');
      final id = await expense();
      await AppDatabase.instance.db.update(
        'expenses',
        {'amount': 0},
        where: 'id=?',
        whereArgs: [id],
      );
      expect(summarizeRecordedExpenses(await expenses.list()).complete, false);
    },
  );
  test(
    'concurrent recurring copy is one durable occurrence and retains units',
    () async {
      await expense(amount: 1.001, code: 'JOD', places: 3, recurring: true);
      final counts = await Future.wait([
        expenses.copyDueRecurring(DateTime(2026, 2, 28)),
        expenses.copyDueRecurring(DateTime(2026, 2, 28)),
      ]);
      expect(counts.reduce((a, b) => a + b), 1);
      expect((await rows()).length, 2);
      expect((await rows()).last['currency_decimal_places'], 3);
      expect(await expenses.copyDueRecurring(DateTime(2026, 2, 28)), 0);
    },
  );
  test('recurring failure rolls back copy and template progress', () async {
    await expense(recurring: true);
    final before = await rows();
    await AppDatabase.instance.db.execute(
      "CREATE TRIGGER fail_recurring BEFORE UPDATE OF last_copied_month ON expenses BEGIN SELECT RAISE(ABORT,'synthetic'); END",
    );
    await expectLater(
      expenses.copyDueRecurring(DateTime(2026, 2, 28)),
      throwsA(anything),
    );
    expect(await rows(), before);
  });
  test('stale edit cannot resurrect soft deleted expense', () async {
    final id = await expense();
    await expenses.delete(id, cloudLinked: true);
    final before = await rows();
    await expectLater(expense(id: id), throwsStateError);
    expect(await rows(), before);
  });
  test(
    'upgrade adds nullable metadata without relabeling legacy bytes',
    () async {
      await expense(amount: .001, code: null, places: null, note: 'original');
      final before = await rows();
      final db = AppDatabase.instance.db;
      await db.execute('ALTER TABLE expenses DROP COLUMN currency_code');
      await db.execute(
        'ALTER TABLE expenses DROP COLUMN currency_decimal_places',
      );
      await db.execute('PRAGMA user_version=${AppDatabase.schemaVersion - 1}');
      await AppDatabase.instance.close();
      await AppDatabase.instance.init();
      expect(await rows(), before);
      expect((await rows()).single['currency_code'], isNull);
    },
  );
  test(
    'mixed profit revenue separated; positive saved costs stay unverified',
    () async {
      await sale(total: 1.001, code: 'JOD', places: 3);
      await sale(total: 10.25);
      final r = await reports.recordedProfit();
      expect(r.saleCount, 2);
      expect(r.currencies.map((c) => c.sales), ['1.001', '10.25']);
      expect(
        r.currencies.every((c) => c.profit == null && c.unknownCostCount == 1),
        true,
      );
      expect(r.complete, false);
    },
  );
  test(
    'current catalog fallback is estimate only and requires exact currency',
    () async {
      final id = await sale(savedCost: 0, currentCost: 2);
      var r = (await reports.recordedProfit()).currencies.single;
      expect(r.estimatedProfit, '8.00');
      expect(r.profit, isNull);
      expect(r.estimatedCostCount, 1);
      await AppDatabase.instance.db.update('products', {'cost_price': 4});
      r = (await reports.recordedProfit()).currencies.single;
      expect(r.estimatedProfit, '6.00');
      expect(
        (await AppDatabase.instance.db.query(
          'order_items',
          where: 'order_id=?',
          whereArgs: [id],
        )).single['unit_cost'],
        0,
      );
      await AppDatabase.instance.db.insert('currencies', {
        'code': 'EUR',
        'name': 'Euro',
        'symbol': 'EUR',
        'rate_to_base': 1,
        'decimal_places': 2,
      });
      await AppDatabase.instance.db.update('products', {
        'currency_code': 'EUR',
      });
      expect(
        (await reports.recordedProfit()).currencies.single.estimatedProfit,
        isNull,
      );
    },
  );
  test(
    'genuine subminor calculated cost is unavailable, never rounded',
    () async {
      await sale(savedCost: 0, currentCost: .05, qty: .1);
      final r = (await reports.recordedProfit()).currencies.single;
      expect(r.estimatedCost, isNull);
      expect(r.estimatedProfit, isNull);
      expect(r.sales, '10.00');
    },
  );
  test(
    'unknown expense prevents even estimated complete net in every unit',
    () async {
      await sale(savedCost: 0);
      await expense(code: null, places: null, amount: 1);
      final r = await reports.recordedProfit();
      expect(r.unknownExpenseCount, 1);
      final usd = r.currencies.singleWhere((c) => c.currencyCode == 'USD');
      expect(usd.estimatedProfit, '8.00');
      expect(usd.estimatedNetProfit, isNull);
      expect(r.complete, false);
    },
  );
  test('known expenses subtract within units only', () async {
    await sale(savedCost: 0);
    await expense(amount: 1);
    await expense(amount: 1.001, code: 'JOD', places: 3);
    final r = await reports.recordedProfit();
    expect(
      r.currencies
          .singleWhere((c) => c.currencyCode == 'USD')
          .estimatedNetProfit,
      '7.00',
    );
    expect(
      r.currencies.singleWhere((c) => c.currencyCode == 'JOD').expenses,
      '1.001',
    );
  });
  test('read snapshots leave all expense and money rows unchanged', () async {
    await sale(savedCost: 0);
    await expense();
    final before = await rows();
    final orders = await AppDatabase.instance.db.query('orders');
    await reports.recordedProfit();
    await reports.recordedProfit();
    expect(await rows(), before);
    expect(await AppDatabase.instance.db.query('orders'), orders);
  });
  test(
    'creation receipt exact replay survives ordinary edits without overwrite',
    () async {
      final key = ExpenseService.newCloudId();
      final id = await expense(key: key, amount: .1 + .2, note: ' original ');
      expect(await expense(key: key, amount: .3, note: 'original'), id);
      await expense(
        id: id,
        amount: .5,
        note: 'edited',
        code: null,
        places: null,
      );
      final before = await rows();
      expect(await expense(key: key, amount: .3, note: 'original'), id);
      expect(await rows(), before);
      await expectLater(
        expense(key: key, amount: .5, note: 'edited'),
        throwsStateError,
      );
      expect(await rows(), before);
      final marker =
          (await AppDatabase.instance.db.query(
                'app_settings',
                where: 'key=?',
                whereArgs: ['expense_creation_receipt_v1_$key'],
              )).single['value']
              as String;
      expect(marker.contains('original'), false);
      expect(marker.contains('edited'), false);
      expect(marker.contains('0.3'), false);
    },
  );
  for (final linked in [false, true]) {
    test(
      'deleted expense keyed retry never recreates linked=$linked',
      () async {
        final key = ExpenseService.newCloudId();
        final id = await expense(key: key);
        await expenses.delete(id, cloudLinked: linked);
        final before = await rows();
        await expectLater(expense(key: key), throwsStateError);
        expect(await rows(), before);
      },
    );
  }
  test(
    'keyed creation concurrent retry inserts once and rollback leaves no receipt',
    () async {
      final key = ExpenseService.newCloudId();
      final ids = await Future.wait([expense(key: key), expense(key: key)]);
      expect(ids.toSet().length, 1);
      expect((await rows()).length, 1);
      final other = ExpenseService.newCloudId();
      await AppDatabase.instance.db.execute(
        "CREATE TRIGGER fail_creation BEFORE INSERT ON app_settings WHEN NEW.key LIKE 'expense_creation_receipt_v1_%' BEGIN SELECT RAISE(ABORT,'synthetic'); END",
      );
      final before = await rows();
      await expectLater(expense(key: other), throwsA(anything));
      expect(await rows(), before);
      expect(
        await AppDatabase.instance.db.query(
          'app_settings',
          where: 'key=?',
          whereArgs: ['expense_creation_receipt_v1_$other'],
        ),
        isEmpty,
      );
    },
  );
  test('missing or malformed receipt does not adopt extant key', () async {
    final key = ExpenseService.newCloudId();
    await expense(key: key);
    await AppDatabase.instance.db.delete(
      'app_settings',
      where: 'key=?',
      whereArgs: ['expense_creation_receipt_v1_$key'],
    );
    final before = await rows();
    await expectLater(expense(key: key), throwsStateError);
    expect(await rows(), before);
    await AppDatabase.instance.db.insert('app_settings', {
      'key': 'expense_creation_receipt_v1_$key',
      'value': 'not-json',
    });
    await expectLater(expense(key: key), throwsStateError);
    expect(await rows(), before);
  });
  test(
    'key shape and real subminor requests never alias valid payment',
    () async {
      final key = ExpenseService.newCloudId();
      await expense(key: key, amount: .01);
      final before = await rows();
      await expectLater(expense(key: key, amount: .006), throwsArgumentError);
      await expectLater(expense(key: '${key}_2026-02'), throwsArgumentError);
      expect(await rows(), before);
    },
  );
  test('unknown-unit raw creation intent never guesses a grid', () async {
    final key = ExpenseService.newCloudId();
    await expense(key: key, code: null, places: null, amount: .1 + .2);
    await expectLater(
      expense(key: key, code: null, places: null, amount: .3),
      throwsStateError,
    );
  });
  test(
    'filtered profit is explicitly unsupported rather than asymmetrical',
    () async {
      await expectLater(
        reports.recordedProfit(branchId: 'branch'),
        throwsUnsupportedError,
      );
    },
  );
  test('known invalid expense cannot increase report net', () async {
    await sale(savedCost: 0);
    final id = await expense();
    await AppDatabase.instance.db.update(
      'expenses',
      {'amount': -1},
      where: 'id=?',
      whereArgs: [id],
    );
    final r = (await reports.recordedProfit()).currencies.single;
    expect(r.expenses, isNull);
    expect(r.estimatedNetProfit, isNull);
  });
  test('unassignable sale suppresses all per-unit net claims', () async {
    await sale(savedCost: 0);
    final id = await sale(savedCost: 0);
    await AppDatabase.instance.db.update(
      'orders',
      {'currency_code': ''},
      where: 'id=?',
      whereArgs: [id],
    );
    final r = await reports.recordedProfit();
    expect(
      r.currencies.every(
        (c) => c.netProfit == null && c.estimatedNetProfit == null,
      ),
      true,
    );
    expect(r.complete, false);
  });
  for (final kind in ['missing-line', 'header', 'tax']) {
    test('incomplete source $kind cannot certify smaller sales', () async {
      final id = await sale();
      final db = AppDatabase.instance.db;
      if (kind == 'missing-line') {
        await db.delete('order_items', where: 'order_id=?', whereArgs: [id]);
      } else {
        await db.update(
          'orders',
          {kind == 'tax' ? 'tax_amount' : 'subtotal': 1},
          where: 'id=?',
          whereArgs: [id],
        );
      }
      final before = await snapshot();
      final r = await reports.recordedProfit();
      expect(r.currencies.single.sales, isNull);
      expect(r.unavailableSourceCount, greaterThan(0));
      expect(await snapshot(), before);
    });
  }
  test(
    'header sales remain exact when proportional line allocation is subminor',
    () async {
      final id = await sale(total: .03, discount: .01);
      final db = AppDatabase.instance.db;
      final old = (await db.query('order_items')).single;
      await db.update(
        'order_items',
        {'line_total': .01, 'unit_price': .01},
        where: 'id=?',
        whereArgs: [old['id']],
      );
      await db.insert('order_items', {
        'order_id': id,
        'product_id': old['product_id'],
        'product_name': 'Same',
        'qty': 1,
        'unit_price': .02,
        'line_total': .02,
        'unit_cost': 2,
      });
      final r = (await reports.recordedProfit()).currencies.single;
      expect(r.sales, '0.02');
      expect(r.byProduct.single.sales, isNull);
      expect(r.profit, isNull);
    },
  );
  test(
    'completed original plus partial durable credit remains signed',
    () async {
      final id = await sale();
      await credit(id, amount: 5, qty: .5);
      final r = await reports.recordedProfit();
      expect(r.saleCount, 1);
      expect(r.returnCount, 1);
      expect(r.currencies.single.sales, '5.00');
      expect(r.currencies.single.profit, isNull);
    },
  );
  test(
    'refunded full immutable pair qualifies across separate periods',
    () async {
      final id = await sale(status: 'refunded');
      await credit(id);
      expect((await reports.recordedProfit()).currencies.single.sales, '0.00');
      final jan = await reports.recordedProfit(
        from: DateTime(2026, 1, 1),
        to: DateTime(2026, 2, 1),
      );
      expect(jan.saleCount, 1);
      expect(jan.returnCount, 0);
      expect(jan.currencies.single.sales, '10.00');
      final feb = await reports.recordedProfit(
        from: DateTime(2026, 2, 1),
        to: DateTime(2026, 3, 1),
      );
      expect(feb.saleCount, 0);
      expect(feb.returnCount, 1);
      expect(feb.currencies.single.sales, '-10.00');
    },
  );
  for (final kind in [
    'unpaired',
    'partial',
    'excess',
    'foreign',
    'bad-restock',
    'bad-qty',
  ]) {
    test('ambiguous refunded evidence $kind stays unavailable', () async {
      final id = await sale(status: 'refunded');
      if (kind != 'unpaired') {
        await credit(
          id,
          amount:
              kind == 'partial'
                  ? 5
                  : kind == 'excess'
                  ? 20
                  : 10,
          qty:
              kind == 'partial'
                  ? 0.5
                  : kind == 'bad-qty'
                  ? -1
                  : 1,
          code: kind == 'foreign' ? 'JOD' : 'USD',
          restock: kind == 'bad-restock' ? 9 : 1,
        );
      }
      final before = await snapshot();
      final r = await reports.recordedProfit();
      expect(
        r.currencies.singleWhere((c) => c.currencyCode == 'USD').sales,
        isNull,
      );
      expect(r.complete, false);
      expect(await snapshot(), before);
    });
  }
  test('return net sales contains fee once and excludes tax', () async {
    final id = await sale();
    await AppDatabase.instance.db.update(
      'orders',
      {
        'tax_amount': 1,
        'service_charge': 2,
        'delivery_fee': 3,
        'total_amount': 16,
        'paid_amount': 16,
      },
      where: 'id=?',
      whereArgs: [id],
    );
    await credit(id, amount: 16, tax: 1, service: 2, delivery: 3, restock: 0);
    final r = (await reports.recordedProfit()).currencies.single;
    expect(r.sales, '0.00');
    expect(r.unknownCostCount, 1);
  });
  test(
    'Unicode intent normalization is lossless and malformed text rejects',
    () async {
      final key = ExpenseService.newCloudId();
      final id = await expense(key: key, note: '  إيجار 😀 | [x]  ');
      expect(await expense(key: key, note: 'إيجار 😀 | [x]'), id);
      final before = await snapshot();
      await expectLater(
        expense(key: key, note: 'إيجار 😀 | [y]'),
        throwsStateError,
      );
      await expectLater(
        expense(
          key: ExpenseService.newCloudId(),
          note: String.fromCharCode(0xD800),
        ),
        throwsArgumentError,
      );
      expect(await snapshot(), before);
    },
  );
  for (final kind in [
    'float-version',
    'extra-preimage',
    'zero-id',
    'bad-digest',
  ]) {
    test('malformed creation receipt $kind never repaired', () async {
      final key = ExpenseService.newCloudId();
      await expense(key: key);
      final db = AppDatabase.instance.db;
      final marker = 'expense_creation_receipt_v1_$key';
      final data =
          jsonDecode(
                (await db.query(
                      'app_settings',
                      where: 'key=?',
                      whereArgs: [marker],
                    )).single['value']
                    as String,
              )
              as Map<String, dynamic>;
      if (kind == 'float-version') data['v'] = 1.0;
      if (kind == 'extra-preimage') data['note'] = 'hidden';
      if (kind == 'zero-id') data['localId'] = 0;
      if (kind == 'bad-digest') data['sha256'] = 'bad';
      await db.update(
        'app_settings',
        {'value': jsonEncode(data)},
        where: 'key=?',
        whereArgs: [marker],
      );
      final before = await snapshot();
      await expectLater(expense(key: key), throwsStateError);
      expect(await snapshot(), before);
    });
  }
  test('receipt insert failure rolls back every table and sequence', () async {
    await AppDatabase.instance.db.execute(
      "CREATE TRIGGER reject_creation BEFORE INSERT ON app_settings WHEN NEW.key LIKE 'expense_creation_receipt_v1_%' BEGIN SELECT RAISE(ABORT,'synthetic'); END",
    );
    final before = await snapshot();
    await expectLater(
      expense(key: ExpenseService.newCloudId()),
      throwsA(anything),
    );
    expect(await snapshot(), before);
  });
  test(
    'expense insert failure leaves no creation marker or sequence mutation',
    () async {
      await AppDatabase.instance.db.execute(
        "CREATE TRIGGER reject_expense BEFORE INSERT ON expenses BEGIN SELECT RAISE(ABORT,'synthetic'); END",
      );
      final before = await snapshot();
      await expectLater(
        expense(key: ExpenseService.newCloudId()),
        throwsA(anything),
      );
      expect(await snapshot(), before);
    },
  );
  test(
    'concurrent mismatched creation key never overwrites the winner',
    () async {
      final key = ExpenseService.newCloudId();
      final outcomes = await Future.wait([
        expense(
          key: key,
          amount: 1,
        ).then<Object>((id) => id).catchError((Object e) => e),
        expense(
          key: key,
          amount: 2,
        ).then<Object>((id) => id).catchError((Object e) => e),
      ]);
      expect(outcomes.whereType<int>().length, 1);
      expect(outcomes.whereType<StateError>().length, 1);
      expect((await rows()).length, 1);
    },
  );
  for (final kind in [
    'valid',
    'missing-code',
    'missing-precision',
    'partial-line',
    'projection',
    'foreign-code',
    'malformed',
  ]) {
    test('frozen imported profit provenance $kind', () async {
      final id = await sale();
      final db = AppDatabase.instance.db;
      await db.update(
        'orders',
        {'source': 'web'},
        where: 'id=?',
        whereArgs: [id],
      );
      await db.delete('order_items', where: 'order_id=?', whereArgs: [id]);
      final data = <String, dynamic>{
        'shopId': 'recorded-shop',
        'currency': 'USD',
        'currencyDecimalPlaces': 2,
        'totalAmount': 10.0,
        'paidAmount': 10.0,
        'dueAmount': 0.0,
        'discountAmount': 0.0,
        'tax': 0.0,
        'items': [
          {
            'productId': 'remote-sku',
            'productName': 'Frozen',
            'quantity': 1,
            'total': kind == 'partial-line' ? 5.0 : 10.0,
            'cost': 2.0,
          },
        ],
      };
      if (kind == 'missing-code') data.remove('currency');
      if (kind == 'missing-precision') data.remove('currencyDecimalPlaces');
      if (kind == 'foreign-code') data['currency'] = 'JOD';
      if (kind == 'projection') {
        data['protocol'] = 'cave-restaurants-web-order-release-v999';
      }
      await db.insert('cloud_order_state', {
        'cloud_id': 'cloud-$id',
        'order_id': id,
        'snapshot_json': '{}',
        'receipt_json':
            kind == 'malformed'
                ? 'not-json'
                : jsonEncode(encodeFirestoreFields(data)),
      });
      final before = await snapshot();
      final r = (await reports.recordedProfit()).currencies.single;
      expect(r.sales, kind == 'valid' ? '10.00' : isNull);
      expect(r.profit, isNull);
      expect(r.estimatedProfit, isNull);
      expect(await snapshot(), before);
    });
  }
  test(
    'disputed imported unit suppresses unrelated-unit authoritative net',
    () async {
      final id = await sale();
      final db = AppDatabase.instance.db;
      await db.update(
        'orders',
        {'source': 'web'},
        where: 'id=?',
        whereArgs: [id],
      );
      await db.delete('order_items', where: 'order_id=?', whereArgs: [id]);
      final data = <String, dynamic>{
        'shopId': 'recorded',
        'currency': 'EUR',
        'currencyDecimalPlaces': 2,
        'totalAmount': 10.0,
        'paidAmount': 10.0,
        'dueAmount': 0.0,
        'discountAmount': 0.0,
        'tax': 0.0,
        'items': [
          {
            'productId': 'sku',
            'productName': 'Frozen',
            'quantity': 1,
            'total': 10.0,
          },
        ],
      };
      await db.insert('cloud_order_state', {
        'cloud_id': 'disputed',
        'order_id': id,
        'snapshot_json': '{}',
        'receipt_json': jsonEncode(encodeFirestoreFields(data)),
      });
      await expense(code: 'EUR', amount: 1);
      final before = await snapshot();
      final result = await reports.recordedProfit();
      final eur = result.currencies.singleWhere((c) => c.currencyCode == 'EUR');
      expect(eur.expenses, '1.00');
      expect(eur.netProfit, isNull);
      expect(eur.estimatedNetProfit, isNull);
      expect(eur.complete, false);
      expect(await snapshot(), before);
    },
  );
  for (final raw in ['2026-03-01T00:30:00+02:00', '2026-03-01']) {
    test(
      'ordinary legacy note edit preserves exact written date $raw',
      () async {
        final id = await expense(code: null, places: null);
        final db = AppDatabase.instance.db;
        await db.update(
          'expenses',
          {'date': raw},
          where: 'id=?',
          whereArgs: [id],
        );
        final original = (await expenses.list()).single;
        expect(original.recordedDate, raw);
        if (raw.contains('+02:00')) {
          expect(original.date.day, 28);
        } // Reproduces old parsed-day shift without adopting it.
        await expenses.save(
          id: id,
          date: original.date,
          category: original.category,
          amount: original.amount,
          note: 'first',
        );
        expect((await rows()).single['date'], raw);
        await expenses.save(
          id: id,
          date: DateTime(2026, 3, 1),
          dateChanged: false,
          category: original.category,
          amount: original.amount,
          note: 'second',
        );
        expect((await rows()).single['date'], raw);
        await expenses.save(
          id: id,
          date: DateTime(2026, 3, 2),
          dateChanged: true,
          category: original.category,
          amount: original.amount,
          note: 'chosen',
        );
        expect(
          (await rows()).single['date'],
          DateTime(2026, 3, 2, 12).toIso8601String(),
        );
      },
    );
  }
  test('full-refund proof rejects genuine tiny quantity remainder', () async {
    final id = await sale(total: .01, qty: 1e-8, status: 'refunded');
    await credit(id, amount: .01, qty: 9.5e-9);
    final before = await snapshot();
    final result = await reports.recordedProfit();
    expect(result.currencies.single.sales, isNull);
    expect(result.complete, false);
    expect(await snapshot(), before);
  });
  test(
    'full-refund proof accepts only ordinary binary accumulation noise',
    () async {
      final id = await sale(total: .03, qty: .3, status: 'refunded');
      await credit(id, amount: .01, qty: .1);
      await credit(id, amount: .02, qty: .2);
      expect((await reports.recordedProfit()).currencies.single.sales, '0.00');
    },
  );
  for (final quantities in [(1e15, 999999999999999.5), (1.7e308, 1.6e308)]) {
    test(
      'full-refund exact decimal proof rejects large remainder ${quantities.$1}',
      () async {
        final id = await sale(
          total: .01,
          qty: quantities.$1,
          status: 'refunded',
        );
        await credit(id, amount: .01, qty: quantities.$2);
        final before = await snapshot();
        final result = await reports.recordedProfit();
        expect(result.currencies.single.sales, isNull);
        expect(result.complete, false);
        expect(await snapshot(), before);
      },
    );
  }
  test(
    'ambiguous computed original quantity is not rounded into full return',
    () async {
      final id = await sale(total: .03, qty: .1 + .2, status: 'refunded');
      await credit(id, amount: .01, qty: .1);
      await credit(id, amount: .02, qty: .2);
      final result = await reports.recordedProfit();
      expect(result.currencies.single.sales, isNull);
      expect(result.complete, false);
    },
  );
  test('exact quantity exponents align without floating overflow', () async {
    final id = await sale(total: .03, qty: 1.7e308, status: 'refunded');
    await credit(id, amount: .01, qty: 1e308);
    await credit(id, amount: .02, qty: 7e307);
    expect((await reports.recordedProfit()).currencies.single.sales, '0.00');
  });

  for (final suffix in ['\n', '\r', '\r\n', '\u2028', '\u2029']) {
    test(
      'creation key rejects complete trailing terminator ${suffix.codeUnits}',
      () async {
        final key = ExpenseService.newCloudId();
        final before = await snapshot();
        await expectLater(expense(key: '$key$suffix'), throwsArgumentError);
        expect(await snapshot(), before);
      },
    );
  }

  // Frozen receipts retain the original sale evidence even when their later
  // local financial status becomes closed or unsupported. No transport runs.
  Future<void> statusFixture({
    required String status,
    required bool imported,
    bool withCredit = true,
    bool partialCredit = false,
    bool positiveFees = false,
    Object? importedName = 'Frozen',
    String? fulfillment,
  }) async {
    final id = await sale(status: status, savedCost: 0);
    final db = AppDatabase.instance.db;
    final total = positiveFees ? 13.0 : 10.0;
    if (positiveFees) {
      await db.update(
        'orders',
        {
          'total_amount': total,
          'paid_amount': total,
          'service_charge': 1,
          'delivery_fee': 2,
        },
        where: 'id=?',
        whereArgs: [id],
      );
    }
    if (status == 'due') {
      await db.update(
        'orders',
        {'paid_amount': 0, 'due_amount': total},
        where: 'id=?',
        whereArgs: [id],
      );
    }
    if (fulfillment != null) {
      await db.update(
        'orders',
        {'fulfillment_status': fulfillment},
        where: 'id=?',
        whereArgs: [id],
      );
    }
    if (imported) {
      await db.update(
        'orders',
        {'source': 'web'},
        where: 'id=?',
        whereArgs: [id],
      );
      final data = <String, dynamic>{
        'shopId': 'recorded-shop',
        'status': 'completed',
        'currency': 'USD',
        'currencyDecimalPlaces': 2,
        'totalAmount': total,
        'paidAmount': status == 'due' ? 0.0 : total,
        'dueAmount': status == 'due' ? total : 0.0,
        'discountAmount': 0.0,
        'tax': 0.0,
        'items': [
          {
            'productId': 'remote-sku',
            'productName': importedName,
            'quantity': 1,
            'total': 10.0,
            'cost': 0.0,
          },
        ],
      };
      await db.insert('cloud_order_state', {
        'cloud_id': 'status-cloud-$id',
        'order_id': id,
        'snapshot_json': '{}',
        'receipt_json': jsonEncode(encodeFirestoreFields(data)),
      });
      await db.delete('order_items', where: 'order_id=?', whereArgs: [id]);
    }
    if (withCredit) {
      if (!imported) {
        await credit(
          id,
          amount: partialCredit ? 5 : 10,
          qty: partialCredit ? .5 : 1,
          restock: 0,
        );
      } else {
        // Imported credits reference frozen line indices, not mutable local
        // order_items. Establish provenance before append-only credit writes.
        final returnId = 'STATUS-R-$id', amount = partialCredit ? 5.0 : 10.0;
        await db.insert('sale_returns', {
          'id': returnId,
          'fingerprint': returnId,
          'order_id': id,
          'actor_id': 1,
          'actor_name': 'Synthetic',
          'reason': 'Synthetic',
          'method': 'cash',
          'currency_code': 'USD',
          'decimal_places': 2,
          'amount': amount,
          'tax_amount': 0,
          'discount_amount': 0,
          'service_charge': 0,
          'delivery_fee': 0,
          'subtotal': amount,
          'created_at': '2026-02-01T12:00:00Z',
        });
        await db.insert('sale_return_items', {
          'return_id': returnId,
          'order_item_id': -1,
          'product_name': 'Frozen',
          'qty': partialCredit ? .5 : 1,
          'restock': 0,
          'amount': amount,
          'tax_amount': 0,
          'unit_cost': 0,
          'net_sales': amount,
          'line_total': amount,
        });
      }
    }
  }

  for (final imported in [false, true]) {
    final origin = imported ? 'imported' : 'local';
    for (final status in [
      'cancelled',
      'canceled',
      'voided',
      'void',
      'pending',
      'unknown-financial-state',
      '',
      'Completed',
      'paid ',
    ]) {
      test(
        'financial status $origin ${jsonEncode(status)} stays visible unavailable across periods',
        () async {
          await statusFixture(status: status, imported: imported);
          final before = await snapshot();
          final all = await reports.recordedProfit();
          final saleOnly = await reports.recordedProfit(
            from: DateTime(2026, 1, 1),
            to: DateTime(2026, 2, 1),
          );
          final returnOnly = await reports.recordedProfit(
            from: DateTime(2026, 2, 1),
            to: DateTime(2026, 3, 1),
          );
          expect(all.saleCount, 1);
          expect(all.returnCount, 1);
          expect(all.unavailableSourceCount, greaterThan(0));
          expect(saleOnly.saleCount, 1);
          expect(saleOnly.returnCount, 0);
          expect(saleOnly.unavailableSourceCount, greaterThan(0));
          expect(returnOnly.saleCount, 0);
          expect(returnOnly.returnCount, 1);
          expect(returnOnly.unavailableSourceCount, greaterThan(0));
          for (final report in [all, saleOnly, returnOnly]) {
            expect(report.complete, false);
            final unit = report.currencies.single;
            expect(unit.currencyCode, 'USD');
            expect(unit.sourceCount, identical(report, all) ? 2 : 1);
            expect(unit.sales, isNull);
            expect(unit.profit, isNull);
            expect(unit.estimatedCost, isNull);
            expect(unit.estimatedCostCount, 0);
            expect(unit.estimatedProfit, isNull);
            expect(unit.netProfit, isNull);
            expect(unit.estimatedNetProfit, isNull);
            expect(unit.complete, false);
            for (final row in [
              ...unit.byProduct,
              ...unit.byCategory,
              ...unit.byDay,
            ]) {
              expect(row.sales, isNull);
              expect(row.quantity, isNull);
              expect(row.estimatedProfit, isNull);
              expect(row.estimatedCostCount, 0);
            }
          }
          expect(await snapshot(), before);
        },
      );
    }
    for (final status in ['completed', 'due', 'paid']) {
      test(
        'financial status $origin $status retains sale and signed return despite canceled fulfillment',
        () async {
          await statusFixture(
            status: status,
            imported: imported,
            partialCredit: true,
            fulfillment: 'cancelled',
          );
          final before = await snapshot();
          final all = await reports.recordedProfit();
          final saleOnly = await reports.recordedProfit(
            from: DateTime(2026, 1, 1),
            to: DateTime(2026, 2, 1),
          );
          final returnOnly = await reports.recordedProfit(
            from: DateTime(2026, 2, 1),
            to: DateTime(2026, 3, 1),
          );
          expect(all.saleCount, 1);
          expect(all.returnCount, 1);
          expect(all.currencies.single.sales, '5.00');
          expect(saleOnly.saleCount, 1);
          expect(saleOnly.returnCount, 0);
          expect(saleOnly.currencies.single.sales, '10.00');
          expect(returnOnly.saleCount, 0);
          expect(returnOnly.returnCount, 1);
          expect(returnOnly.currencies.single.sales, '-5.00');
          for (final report in [all, saleOnly, returnOnly]) {
            expect(report.unavailableSourceCount, 0);
          }
          expect(
            saleOnly.currencies.single.estimatedNetProfit,
            imported ? isNull : '8.00',
          );
          expect(returnOnly.currencies.single.estimatedNetProfit, '-5.00');
          expect(await snapshot(), before);
        },
      );
    }
    for (final status in ['cancelled', 'completed']) {
      test(
        'financial status $origin $status qualifies fee quantities and estimates only with eligible source',
        () async {
          await statusFixture(
            status: status,
            imported: imported,
            withCredit: false,
            positiveFees: true,
          );
          final before = await snapshot();
          final report = await reports.recordedProfit();
          final unit = report.currencies.single;
          final supported = status == 'completed';
          expect(report.saleCount, 1);
          expect(report.returnCount, 0);
          expect(report.unavailableSourceCount, supported ? 0 : greaterThan(0));
          expect(unit.sourceCount, 1);
          expect(unit.sales, supported ? '13.00' : isNull);
          expect(unit.estimatedCostCount, supported && !imported ? 1 : 0);
          expect(
            unit.estimatedNetProfit,
            supported && !imported ? '11.00' : isNull,
          );
          final fees = unit.byProduct.where((r) => r.key.startsWith('fee:'));
          expect(fees.length, 2);
          for (final row in fees) {
            expect(row.quantity, supported ? 0 : isNull);
            expect(
              row.sales,
              supported
                  ? (row.key == 'fee:service_charge' ? '1.00' : '2.00')
                  : isNull,
            );
            expect(row.estimatedCostCount, 0);
          }
          if (!supported) {
            for (final row in [
              ...unit.byProduct,
              ...unit.byCategory,
              ...unit.byDay,
            ]) {
              expect(row.quantity, isNull);
              expect(row.estimatedCostCount, 0);
            }
          }
          expect(await snapshot(), before);
        },
      );
    }
    test(
      'financial status $origin refunded keeps coherent whole-history proof across periods',
      () async {
        await statusFixture(
          status: 'refunded',
          imported: imported,
          fulfillment: 'cancelled',
        );
        final before = await snapshot();
        final all = await reports.recordedProfit();
        final saleOnly = await reports.recordedProfit(
          from: DateTime(2026, 1, 1),
          to: DateTime(2026, 2, 1),
        );
        final returnOnly = await reports.recordedProfit(
          from: DateTime(2026, 2, 1),
          to: DateTime(2026, 3, 1),
        );
        expect(all.currencies.single.sales, '0.00');
        expect(saleOnly.currencies.single.sales, '10.00');
        expect(returnOnly.currencies.single.sales, '-10.00');
        expect(all.saleCount, 1);
        expect(all.returnCount, 1);
        expect(saleOnly.saleCount, 1);
        expect(saleOnly.returnCount, 0);
        expect(returnOnly.saleCount, 0);
        expect(returnOnly.returnCount, 1);
        for (final report in [all, saleOnly, returnOnly]) {
          expect(report.unavailableSourceCount, 0);
        }
        expect(await snapshot(), before);
      },
    );
    for (final withCredit in [false, true]) {
      test(
        'financial status $origin refunded rejects ${withCredit ? 'partial' : 'missing'} durable proof',
        () async {
          await statusFixture(
            status: 'refunded',
            imported: imported,
            withCredit: withCredit,
            partialCredit: true,
          );
          final before = await snapshot();
          final all = await reports.recordedProfit();
          expect(all.saleCount, 1);
          expect(all.returnCount, withCredit ? 1 : 0);
          expect(all.currencies.single.sales, isNull);
          expect(all.currencies.single.estimatedNetProfit, isNull);
          expect(all.unavailableSourceCount, greaterThan(0));
          if (withCredit) {
            final returnOnly = await reports.recordedProfit(
              from: DateTime(2026, 2, 1),
              to: DateTime(2026, 3, 1),
            );
            expect(returnOnly.saleCount, 0);
            expect(returnOnly.returnCount, 1);
            expect(returnOnly.currencies.single.sales, isNull);
            expect(returnOnly.currencies.single.estimatedNetProfit, isNull);
            expect(returnOnly.unavailableSourceCount, greaterThan(0));
          }
          expect(await snapshot(), before);
        },
      );
    }
  }

  for (final status in ['completed', 'cancelled']) {
    for (final name in <Object?>[
      7,
      {'label': 'invalid-name'},
      null,
    ]) {
      test(
        'financial status $status imported malformed name ${jsonEncode(name)} remains visible unavailable',
        () async {
          await statusFixture(
            status: status,
            imported: true,
            importedName: name,
          );
          final before = await snapshot();
          final all = await reports.recordedProfit();
          final saleOnly = await reports.recordedProfit(
            from: DateTime(2026, 1, 1),
            to: DateTime(2026, 2, 1),
          );
          final returnOnly = await reports.recordedProfit(
            from: DateTime(2026, 2, 1),
            to: DateTime(2026, 3, 1),
          );
          expect(all.saleCount, 1);
          expect(all.returnCount, 1);
          expect(saleOnly.saleCount, 1);
          expect(saleOnly.returnCount, 0);
          expect(returnOnly.saleCount, 0);
          expect(returnOnly.returnCount, 1);
          expect(saleOnly.currencies.single.byProduct.single.name, '');
          for (final report in [all, saleOnly, returnOnly]) {
            expect(report.complete, false);
            expect(report.unavailableSourceCount, greaterThan(0));
            final unit = report.currencies.single;
            expect(unit.currencyCode, 'USD');
            expect(unit.sourceCount, identical(report, all) ? 2 : 1);
            expect(unit.sales, isNull);
            expect(unit.estimatedNetProfit, isNull);
            expect(unit.estimatedCostCount, 0);
          }
          expect(await snapshot(), before);
        },
      );
    }
  }
}
