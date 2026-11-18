import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/analytics_service.dart';
import 'package:cave_restaurants/core/utils/firestore_value.dart';

class P extends PathProviderPlatform with MockPlatformInterfaceMixin {
  P(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform paths;
  late int actor;
  var sequence = 0;
  final service = AnalyticsService();
  setUp(() async {
    root = await Directory.systemTemp.createTemp('recorded-analytics-');
    paths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = P(root.path);
    await AppDatabase.instance.init();
    actor = (await AppDatabase.instance.db.query('users')).first['id'] as int;
  });
  tearDown(() async {
    await AppDatabase.instance.close();
    PathProviderPlatform.instance = paths;
    await root.delete(recursive: true);
  });
  Future<int> sale({
    String code = 'USD',
    Object? precision = 2,
    double total = 10,
    double? paid,
    double due = 0,
    String date = '2026-11-18T12:00:00Z',
    String method = 'cash',
    int? customer,
    String source = 'pos',
    String status = 'completed',
  }) => AppDatabase.instance.db.insert('orders', {
    'receipt_number': 'SYN-${sequence++}',
    'user_id': actor,
    'customer_id': customer,
    'subtotal': total,
    'total_amount': total,
    'paid_amount': paid ?? total,
    'due_amount': due,
    'currency_code': code,
    'currency_decimal_places': precision,
    'status': status,
    'payment_method': method,
    'created_at': date,
    'source': source,
  });
  Future<int> product(String sku) =>
      AppDatabase.instance.db.insert('products', {
        'name': 'Same name',
        'sku': sku,
        'barcode': sku,
        'sell_price': 1,
        'stock_qty': 10,
      });
  Future<int> item(
    int order,
    int product, {
    double qty = 1,
    double total = 10,
  }) => AppDatabase.instance.db.insert('order_items', {
    'order_id': order,
    'product_id': product,
    'product_name': 'Same name',
    'qty': qty,
    'unit_price': total,
    'line_total': total,
  });
  Future<void> credit(
    int order, {
    String code = 'USD',
    int precision = 2,
    double amount = 1,
    String date = '2026-11-18T13:00:00Z',
    int? itemId,
    int? productId,
    double qty = 1,
  }) async {
    final id = 'RETURN-${sequence++}';
    await AppDatabase.instance.db.insert('sale_returns', {
      'id': id,
      'fingerprint': id,
      'order_id': order,
      'actor_id': actor,
      'actor_name': 'Synthetic',
      'reason': 'Synthetic',
      'method': 'cash',
      'currency_code': code,
      'decimal_places': precision,
      'amount': amount,
      'tax_amount': 0,
      'discount_amount': 0,
      'subtotal': amount,
      'service_charge': 0,
      'created_at': date,
    });
    if (itemId != null) {
      await AppDatabase.instance.db.insert('sale_return_items', {
        'return_id': id,
        'order_item_id': itemId,
        'product_id': productId,
        'product_name': 'Same name',
        'qty': qty,
        'restock': 0,
        'amount': amount,
        'tax_amount': 0,
        'unit_cost': 0,
        'net_sales': amount,
        'line_total': amount,
      });
    }
  }

  Future<RecordedPeriod> period() => service.recordedPeriod(
    from: DateTime.utc(2026, 11, 18),
    to: DateTime.utc(2026, 11, 19),
  );
  Future<Map<String, List<Map<String, Object?>>>> snapshot() async {
    final tables = await AppDatabase.instance.db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table' ORDER BY name",
    );
    return {
      for (final t in tables)
        t['name'] as String: await AppDatabase.instance.db.rawQuery(
          'SELECT * FROM "${t['name']}"',
        ),
    };
  }

  Map<String, dynamic> receipt({
    String code = 'USD',
    int precision = 2,
    List<dynamic>? items,
  }) => {
    'shopId': 'synthetic-shop',
    'currency': code,
    'currencyDecimalPlaces': precision,
    'totalAmount': 10.0,
    'paidAmount': 10.0,
    'dueAmount': 0.0,
    'discountAmount': 0.0,
    'tax': 0.0,
    'items':
        items ??
        [
          {
            'productId': 'remote-sku',
            'productName': 'Same name',
            'quantity': 2,
            'total': 10.0,
          },
        ],
  };
  Future<void> freeze(int id, Object? data, {bool raw = false}) => AppDatabase
      .instance
      .db
      .insert('cloud_order_state', {
        'cloud_id': 'cloud-$id',
        'snapshot_json': '{}',
        'order_id': id,
        'receipt_json':
            raw
                ? data
                : jsonEncode(
                  encodeFirestoreFields(data as Map<String, dynamic>),
                ),
      })
      .then((_) {});
  test(
    'mixed units and actual edited current catalogue cannot alter recorded totals',
    () async {
      await sale(code: 'JOD', precision: 3, total: 1.001);
      await sale(total: 10.25);
      await AppDatabase.instance.db.insert('currencies', {
        'code': 'JOD',
        'name': 'Current',
        'symbol': 'NOW',
        'rate_to_base': 999,
        'decimal_places': 2,
      });
      final result = await period();
      expect(result.saleCount, 2);
      expect(result.currencies.map((x) => x.revenue), ['1.001', '10.25']);
      expect(result.daily.single.currencies.length, 2);
      expect(result.methods.single.saleCount, 2);
    },
  );
  test(
    'negative return own currency precision and date are retained; only sales counted',
    () async {
      final id = await sale(total: 10.25, date: '2026-11-17T12:00:00Z');
      await credit(id, code: 'JOD', precision: 3, amount: .001);
      final r = await period();
      expect(r.saleCount, 0);
      expect(r.returnCount, 1);
      expect(r.currencies.single.currencyCode, 'JOD');
      expect(r.currencies.single.revenue, '-0.001');
      expect(r.methods.single.saleCount, 0);
    },
  );
  test(
    'inclusive UTC bounds and unassignable dates are explicit without invented revenue',
    () async {
      await sale(total: 1, date: '2026-11-18T00:00:00Z');
      await sale(total: 2, date: '2026-11-19T00:00:00Z');
      await sale(total: 4, date: '2026-11-17T23:59:59Z');
      await sale(total: 8, date: 'bad-date');
      final r = await period();
      expect(r.entryCount, 2);
      expect(r.currencies.single.revenue, '3.00');
      expect(r.undatedEntryCount, 1);
      expect(r.complete, false);
    },
  );
  for (final precision in <Object?>[null, -1, 5, 'broken']) {
    test(
      'missing or invalid saved precision $precision is unavailable with count',
      () async {
        await sale(precision: precision);
        final r = await period();
        expect(r.saleCount, 1);
        expect(r.currencies.single.revenue, isNull);
        expect(r.currencies.single.unavailableCount, 1);
      },
    );
  }
  test(
    'day precision conflicts qualify neither whole-period total nor a continuous chart',
    () async {
      await sale(total: 1);
      await sale(precision: 3, total: 1.001, date: '2026-11-19T00:00:00Z');
      final r = await period();
      expect(r.currencies.single.available, false);
      expect(r.daily.length, 2);
      expect(r.daily.every((d) => d.currencies.single.available), true);
    },
  );
  test('archived rows keep financial-view semantics', () async {
    final id = await sale(total: 10);
    await AppDatabase.instance.db.update(
      'orders',
      {'is_archived': 1},
      where: 'id=?',
      whereArgs: [id],
    );
    expect((await period()).currencies.single.revenue, '10.00');
  });
  test(
    'same-name customers are distinct and ranked only within one recorded currency',
    () async {
      final a = await AppDatabase.instance.db.insert('customers', {
            'name': 'Same',
          }),
          b = await AppDatabase.instance.db.insert('customers', {
            'name': 'Same',
          });
      await sale(customer: a, total: 2);
      await sale(customer: b, total: 10);
      await sale(customer: a, code: 'JOD', precision: 3, total: 1.001);
      final r = await service.recordedLeaders();
      expect(r.customers.length, 2);
      final usd = r.customers.singleWhere((c) => c.currencyCode == 'USD');
      expect(usd.customers.map((c) => c.customerId), [b, a]);
      expect(usd.customers.map((c) => c.rank), [1, 2]);
      expect(usd.customers.map((c) => c.totals.revenue), ['10.00', '2.00']);
    },
  );
  test('one unsafe customer source prevents partial ranking claim', () async {
    final a = await AppDatabase.instance.db.insert('customers', {'name': 'A'}),
        b = await AppDatabase.instance.db.insert('customers', {'name': 'B'});
    await sale(customer: a, total: 10);
    await sale(customer: b, total: .001);
    final r = await service.recordedLeaders(limit: 1);
    expect(r.customers.single.rankingAvailable, false);
    expect(r.customers.single.customerCount, 2);
    expect(r.customers.single.unavailableCount, 2);
    expect(r.customers.single.customers.single.rank, isNull);
  });
  test(
    'same-name products retain SKU identity quantity ranking and separate revenue units',
    () async {
      final a = await product('a'), b = await product('b');
      await item(await sale(total: 10), a, total: 10, qty: 3);
      await item(
        await sale(code: 'JOD', precision: 3, total: 1.001),
        a,
        total: 1.001,
      );
      await item(await sale(total: 2), b, total: 2, qty: 2);
      final r = await service.recordedLeaders();
      expect(r.products.map((p) => p.identity), ['local:$a', 'local:$b']);
      expect(r.products.first.quantity, 4);
      expect(r.products.first.currencies.map((c) => c.revenue), [
        '1.001',
        '10.00',
      ]);
    },
  );
  test('local negative return offsets original line exactly', () async {
    final p = await product('a'), id = await sale(total: 10);
    final line = await item(id, p, total: 10, qty: 2);
    await credit(id, amount: 10, itemId: line, productId: p, qty: 2);
    final r = await service.recordedLeaders();
    expect(r.products.single.quantity, 0);
    expect(r.products.single.currencies.single.revenue, '0.00');
  });
  test(
    'frozen imported original survives refunded status and offsets indexed return without current mapping',
    () async {
      final id = await sale(source: 'web', status: 'refunded');
      await freeze(id, receipt());
      await credit(id, amount: 10, itemId: -1, qty: 2);
      final r = await service.recordedLeaders();
      expect(r.incompleteImportedCount, 0);
      expect(
        r.products.single.identity,
        'remote:["synthetic-shop","remote-sku"]',
      );
      expect(r.products.single.quantity, 0);
      expect(r.products.single.currencies.single.revenue, '0.00');
    },
  );
  for (final kind in [
    'missing-currency',
    'missing-precision',
    'conflicting-currency',
    'conflicting-precision',
    'malformed-line',
    'unknown-shape',
    'projection',
    'release',
    'owner',
    'action',
  ]) {
    test(
      'unqualified frozen import $kind is visible in period and leader diagnostics',
      () async {
        final id = await sale(source: 'web');
        final data = receipt();
        switch (kind) {
          case 'missing-currency':
            data.remove('currency');
            break;
          case 'missing-precision':
            data.remove('currencyDecimalPlaces');
            break;
          case 'conflicting-currency':
            data['currency'] = 'JOD';
            break;
          case 'conflicting-precision':
            data['currencyDecimalPlaces'] = 3;
            break;
          case 'malformed-line':
            data['items'] = [
              {'productName': 'bad'},
            ];
            break;
          case 'projection':
            data['protocol'] = 'cave-pos-web-order-projection-v999';
            break;
          case 'release':
            data['protocol'] = 'cave-restaurants-web-order-release-v999';
            break;
          case 'owner':
            data['economicOwner'] = '';
            break;
          case 'action':
            data['bookkeepingAction'] = null;
            break;
        }
        await freeze(
          id,
          kind == 'unknown-shape' ? 'not JSON' : data,
          raw: kind == 'unknown-shape',
        );
        final r = await period();
        expect(r.saleCount, 1);
        expect(r.currencies.single.revenue, isNull);
        final leaders = await service.recordedLeaders();
        expect(leaders.incompleteImportedCount, 1);
        expect(leaders.unavailableProductCount, greaterThan(0));
        expect(leaders.complete, false);
      },
    );
  }
  test('missing frozen receipt is not silently absent', () async {
    await sale(source: 'web');
    final r = await service.recordedLeaders();
    expect(r.incompleteImportedCount, 1);
    expect(r.products.single.quantity, isNull);
    expect(r.products.single.currencies.single.revenue, isNull);
  });
  test('repeat snapshots are read-only across every SQLite table', () async {
    final id = await sale(source: 'web');
    await freeze(id, receipt());
    final before = await snapshot();
    final a = await period(), b = await period();
    expect(a.currencies.single.revenue, b.currencies.single.revenue);
    await service.recordedLeaders();
    await service.recordedLeaders();
    expect(await snapshot(), before);
  });
  test(
    'same remote product ID from different recorded shops never merges',
    () async {
      final a = await sale(source: 'web'), b = await sale(source: 'web');
      await freeze(a, {...receipt(), 'shopId': 'shop-a'});
      await freeze(b, {...receipt(), 'shopId': 'shop-b'});
      final r = await service.recordedLeaders();
      expect(r.products.length, 2);
      expect(r.products.map((p) => p.identity).toSet().length, 2);
    },
  );
  test(
    'missing source shop preserves per-order line identity instead of merging by name or raw ID',
    () async {
      final a = await sale(source: 'web'), b = await sale(source: 'web');
      final data = receipt()..remove('shopId');
      await freeze(a, data);
      await freeze(b, data);
      final r = await service.recordedLeaders();
      expect(r.products.length, 2);
      expect(r.products.map((p) => p.identity).toSet(), {
        'import-line:$a:0',
        'import-line:$b:0',
      });
      expect(r.incompleteImportedCount, 2);
      expect(r.products.every((p) => !p.aggregationComplete), true);
      expect(r.complete, false);
    },
  );
  test('floating item precision is not valid integer metadata', () async {
    final id = await sale(source: 'web');
    final data = receipt();
    (data['items'] as List).first['currencyDecimalPlaces'] = 2.0;
    await freeze(id, data);
    expect((await period()).currencies.single.available, false);
    expect((await service.recordedLeaders()).incompleteImportedCount, 1);
  });
  test(
    'return cannot qualify association to non-economic frozen parent',
    () async {
      final id = await sale(source: 'web');
      await freeze(id, {
        ...receipt(),
        'protocol': 'cave-pos-web-order-release-v1',
      });
      await credit(id, itemId: -1);
      final r = await service.recordedLeaders();
      final unlinked =
          r.products
              .where((p) => p.identity.startsWith('import-return:'))
              .single;
      expect(unlinked.currencies.single.available, false);
      expect(unlinked.quantity, isNull);
      expect(r.incompleteImportedCount, 1);
      expect(r.complete, false);
    },
  );

  test(
    'customer subtotal overflow remains unranked after cross-customer cancellation',
    () async {
      final a = await AppDatabase.instance.db.insert('customers', {
        'name': 'A',
      });
      final b = await AppDatabase.instance.db.insert('customers', {
        'name': 'B',
      });
      for (var i = 0; i < 1802; i++) {
        await sale(customer: a, total: 500000000, precision: 4);
      }
      await sale(customer: b, total: -500000000, precision: 4);
      expect((await period()).currencies.single.available, true);
      final group = (await service.recordedLeaders()).customers.single;
      expect(group.rankingAvailable, false);
      expect(group.unavailableCount, 1803);
      expect(group.customers.every((c) => c.rank == null), true);
      expect(
        group.customers.singleWhere((c) => c.customerId == a).totals.available,
        false,
      );
    },
  );
  test(
    'non-economic quantity cannot displace an economic product at limit',
    () async {
      final local = await sale();
      await item(local, await product('economic'));
      final imported = await sale(source: 'web');
      final data = receipt();
      data['protocol'] = 'cave-pos-web-order-projection-v99';
      (data['items'] as List).first['quantity'] = 1000000;
      await freeze(imported, data);
      final limited = await service.recordedLeaders(limit: 1);
      expect(limited.products.single.identity.startsWith('local:'), true);
      expect(limited.incompleteImportedCount, 1);
      expect(limited.unavailableProductCount, 1);
      final all = await service.recordedLeaders();
      expect(
        all.products
            .singleWhere((p) => p.identity.startsWith('remote:'))
            .quantity,
        isNull,
      );
    },
  );
  SavedDateRange savedRange(String start, [String? end]) => SavedDateRange(
    start: SavedRecordDate.tryParse(start)!.date,
    end: SavedRecordDate.tryParse(end ?? start)!.date,
  );
  test(
    'saved calendar includes whole chosen end date without instant rounding',
    () async {
      await sale(total: 1, date: '2026-11-18T00:00:00Z');
      await sale(total: 2, date: '2026-11-18T12:00:00');
      await sale(total: 4, date: '2026-11-18 23:59:59.999999999');
      await sale(total: 8, date: '2026-11-18');
      await sale(total: 16, date: '2026-11-19T00:00:00Z');
      await sale(total: 32, date: '2026-11-17T23:59:59.999999999Z');
      final before = await snapshot();
      final result = await service.recordedSavedDatePeriod(
        savedRange('2026-11-18'),
      );
      expect(result.range.endExclusive.key, '2026-11-19');
      expect(result.period.entryCount, 4);
      expect(result.period.saleCount, 4);
      expect(result.period.currencies.single.revenue, '15.00');
      expect(result.period.daily.single.day, '2026-11-18');
      expect(result.period.methods.single.currencies.single.revenue, '15.00');
      expect(result.noZoneSuffixEntryCount, 3);
      expect(result.period.undatedEntryCount, 0);
      expect(result.period.complete, isTrue);
      expect(await snapshot(), before);
    },
  );
  test(
    'same instant can have different saved dates; old instant contract is retained',
    () async {
      await sale(total: 1, date: '2026-11-18T23:30:00Z');
      await sale(total: 2, date: '2026-11-19T01:30:00+02:00');
      final a = await service.recordedSavedDatePeriod(savedRange('2026-11-18'));
      final b = await service.recordedSavedDatePeriod(savedRange('2026-11-19'));
      expect(a.period.currencies.single.revenue, '1.00');
      expect(b.period.currencies.single.revenue, '2.00');
      expect(a.period.daily.single.day, '2026-11-18');
      expect(b.period.daily.single.day, '2026-11-19');
      expect(a.noZoneSuffixEntryCount, 0);
      expect(b.noZoneSuffixEntryCount, 0);
      final old = await service.recordedPeriod(
        from: DateTime.utc(2026, 11, 18),
        to: DateTime.utc(2026, 11, 18, 23, 59, 59),
      );
      expect(old.saleCount, 2);
      expect(old.currencies.single.revenue, '3.00');
      expect(old.daily.single.day, '2026-11-18');
    },
  );
  test(
    'invalid unsupported and date-less diagnostics are global not selected revenue',
    () async {
      await sale(total: 1, date: '2026-11-18 12:00:00');
      for (final date in [
        '',
        'bad-date',
        '2026-02-30T12:00:00Z',
        '2026-11-18T24:00:00',
        '2026-11-18T12:00:00+24:00',
        '2026-11-18T12:00',
        '2026-11-18\n',
      ]) {
        await sale(total: 128, date: date);
      }
      final before = await snapshot();
      final result = await service.recordedSavedDatePeriod(
        savedRange('2026-11-18'),
      );
      expect(result.period.entryCount, 1);
      expect(result.period.currencies.single.revenue, '1.00');
      expect(result.period.undatedEntryCount, 7);
      expect(result.noZoneSuffixEntryCount, 1);
      expect(result.period.complete, isFalse);
      final empty = await service.recordedSavedDatePeriod(
        savedRange('2026-12-01'),
      );
      expect(empty.period.entryCount, 0);
      expect(empty.period.currencies, isEmpty);
      expect(empty.period.undatedEntryCount, 7);
      expect(empty.noZoneSuffixEntryCount, 0);
      expect(await snapshot(), before);
    },
  );
  test(
    'saved return dates retain signed own units and full final-day fractions',
    () async {
      final id = await sale(
        code: 'JOD',
        precision: 3,
        total: 1.001,
        date: '2024-02-28',
      );
      await credit(
        id,
        code: 'JOD',
        precision: 3,
        amount: .001,
        date: '2024-02-29T23:59:59.999999999+05:45',
      );
      await credit(
        id,
        code: 'JOD',
        precision: 3,
        amount: .001,
        date: '2024-03-01',
      );
      final before = await snapshot();
      final result = await service.recordedSavedDatePeriod(
        savedRange('2024-02-29'),
      );
      expect(result.period.saleCount, 0);
      expect(result.period.returnCount, 1);
      expect(result.period.currencies.single.revenue, '-0.001');
      expect(result.period.daily.single.day, '2024-02-29');
      expect(result.period.methods.single.saleCount, 0);
      expect(result.period.methods.single.currencies.single.revenue, '-0.001');
      expect(await snapshot(), before);
    },
  );
  test(
    'naive DST gap fold and offset dates stay original without origin inference',
    () async {
      for (final date in [
        '2026-03-08T02:30:00',
        '2026-11-01T01:30:00',
        '2026-10-04T02:15:00',
        '2026-01-01T00:15:00+05:45',
      ]) {
        await sale(total: 1, date: date);
        final result = await service.recordedSavedDatePeriod(
          savedRange(date.substring(0, 10)),
        );
        expect(result.period.currencies.single.revenue, '1.00');
        expect(result.period.daily.single.day, date.substring(0, 10));
        expect(result.noZoneSuffixEntryCount, date.contains('+') ? 0 : 1);
      }
    },
  );
}
