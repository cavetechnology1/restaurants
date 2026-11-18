// Real transaction path, synthetic SQLite only. Every rejection snapshots all tables.
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/order_service.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform paths;
  late int actor;
  const vault = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  final service = OrderService();
  setUp(() async {
    root = await Directory.systemTemp.createTemp('due-precision-guard-');
    paths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(vault, (call) async {
          if (call.method == 'read') return null;
          throw StateError('No credential mutations allowed');
        });
    await AppDatabase.instance.init();
    actor =
        (await AppDatabase.instance.db.query('users', limit: 1)).first['id']
            as int;
  });
  tearDown(() async {
    await AppDatabase.instance.close();
    PathProviderPlatform.instance = paths;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(vault, null);
    await root.delete(recursive: true);
  });
  Future<int> seed({
    String code = 'USD',
    Object? places = 2,
    double total = 10,
    double paid = 0,
    double? due,
  }) => AppDatabase.instance.db.insert('orders', {
    'receipt_number': 'SYNTHETIC-${DateTime.now().microsecondsSinceEpoch}',
    'user_id': actor,
    'subtotal': total,
    'total_amount': total,
    'paid_amount': paid,
    'due_amount': due ?? total - paid,
    'currency_code': code,
    'currency_decimal_places': places,
    'exchange_rate': 1.0,
    'status': 'due',
    'payment_method': 'cash',
    'created_at': '2026-11-18T00:00:00Z',
  });
  Future<Map<String, List<Map<String, Object?>>>> snapshot() async {
    final db = AppDatabase.instance.db;
    final tables = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table' ORDER BY name",
    );
    return {
      for (final table in tables)
        table['name'] as String: await db.rawQuery(
          'SELECT * FROM "${(table['name'] as String).replaceAll('"', '""')}"',
        ),
    };
  }

  Future<int> pay(
    int id,
    double amount, {
    String? operation = 'synthetic-due-operation',
    String method = 'cash',
    int? user,
  }) => service.recordDuePayment(
    orderId: id,
    amount: amount,
    method: method,
    userId: user ?? actor,
    operationId: operation,
  );
  Future<void> rejects(
    int id,
    double amount, {
    String? operation = 'synthetic-due-operation',
    String method = 'cash',
    int? user,
  }) async {
    final before = await snapshot();
    await expectLater(
      pay(id, amount, operation: operation, method: method, user: user),
      throwsA(anyOf(isA<ArgumentError>(), isA<StateError>())),
    );
    expect(
      await snapshot(),
      before,
      reason:
          'Rejected operation must preserve every table, including sequences/intents/settings',
    );
  }

  Future<Map<String, Object?>> row(int id) async =>
      (await AppDatabase.instance.db.query(
        'orders',
        where: 'id=?',
        whereArgs: [id],
      )).single;

  test('valid .30 and binary noise settle without phantom debt', () async {
    final id = await seed(total: .3, due: .3);
    await pay(id, .1 + .2);
    expect((await row(id))['paid_amount'], .3);
    expect((await row(id))['due_amount'], 0.0);
    expect((await service.getDuePayments(id)).single.amount, .3);
  });
  test(
    'saved three-place JOD remains authoritative after settings edit',
    () async {
      await AppDatabase.instance.db.insert('currencies', {
        'code': 'JOD',
        'name': 'Synthetic dinar',
        'symbol': 'NOW',
        'rate_to_base': 77,
        'decimal_places': 2,
      });
      await AppDatabase.instance.db.update('shop_profile', {
        'base_currency': 'JOD',
      }, where: 'id=1');
      final id = await seed(
        code: 'JOD',
        places: 3,
        total: 1.001,
        paid: 1,
        due: .001,
      );
      await pay(id, .001);
      expect((await row(id))['paid_amount'], 1.001);
      expect((await row(id))['due_amount'], 0.0);
      expect((await service.getDuePayments(id)).single.amount, .001);
    },
  );
  test('legitimate legacy amounts fit a valid current definition', () async {
    final id = await seed(places: null, total: .3, due: .3);
    await pay(id, .3);
    expect((await row(id))['currency_decimal_places'], isNull);
    expect((await row(id))['due_amount'], 0.0);
  });
  test(
    'known preset supports legacy when no current definition exists',
    () async {
      await AppDatabase.instance.db.delete(
        'currencies',
        where: 'code=?',
        whereArgs: ['USD'],
      );
      final id = await seed(places: null, total: 1, paid: 0, due: 1);
      await pay(id, 1);
      expect((await row(id))['currency_decimal_places'], isNull);
      expect((await row(id))['due_amount'], 0.0);
    },
  );
  test('unknown legacy currency never invents precision2', () async {
    await AppDatabase.instance.db.update('shop_profile', {
      'base_currency': 'ZZZ',
    }, where: 'id=1');
    await rejects(await seed(code: 'ZZZ', places: null), 1);
  });
  test(
    'valid saved precision supports a custom currency without current definition',
    () async {
      await AppDatabase.instance.db.update('shop_profile', {
        'base_currency': 'ZZZ',
      }, where: 'id=1');
      final id = await seed(code: 'ZZZ', places: 3, total: .001, due: .001);
      await pay(id, .001);
      expect((await row(id))['due_amount'], 0.0);
    },
  );
  for (final places in <Object?>[-1, 5, 'broken', 2.5]) {
    test(
      'explicit invalid saved precision $places never falls back or clamps',
      () async {
        await rejects(await seed(places: places), 1);
      },
    );
  }
  test(
    'invalid current legacy definition does not fall back to preset',
    () async {
      await AppDatabase.instance.db.update(
        'currencies',
        {'decimal_places': 5},
        where: 'code=?',
        whereArgs: ['USD'],
      );
      await rejects(await seed(places: null), 1);
    },
  );
  for (final places in <int?>[null, 2]) {
    test(
      'saved .006 source cannot be rounded to .01 at precision $places',
      () async {
        final id = await seed(places: places, total: 1.006, paid: 1, due: .006);
        await rejects(id, .006);
        await rejects(id, .01);
      },
    );
  }
  test(
    'off-grid request is rejected even when all saved values are valid',
    () async {
      await rejects(await seed(total: 1, paid: 0, due: 1), .006);
    },
  );
  for (final field in ['total_amount', 'paid_amount', 'due_amount']) {
    test('individual off-grid $field is not silently normalized', () async {
      final id = await seed();
      await AppDatabase.instance.db.update(
        'orders',
        {field: .006},
        where: 'id=?',
        whereArgs: [id],
      );
      await rejects(id, 1);
    });
    test('nonfinite saved $field is rejected unchanged', () async {
      final id = await seed();
      await AppDatabase.instance.db.update(
        'orders',
        {field: double.infinity},
        where: 'id=?',
        whereArgs: [id],
      );
      await rejects(id, 1);
    });
  }
  for (final value in [
    double.nan,
    double.infinity,
    double.negativeInfinity,
    -1.0,
    0.0,
    1e16,
  ]) {
    test('invalid request $value cannot mutate any table', () async {
      await rejects(await seed(), value);
    });
  }
  test('unsafe saved magnitude cannot be settled', () async {
    await rejects(await seed(total: 1e16, due: 1e16), 1);
  });
  test(
    'recorded due must agree with total minus paid without repairing it',
    () async {
      await rejects(await seed(total: 10, paid: 1, due: 8), 1);
    },
  );
  test('negative saved paid amount is not normalized', () async {
    await rejects(await seed(total: 10, paid: -1, due: 11), 1);
  });
  test('base currency reconciliation restriction remains', () async {
    await rejects(await seed(code: 'JOD', places: 3, total: 1, due: 1), 1);
  });
  test('overpayment remains rejected', () async {
    await rejects(await seed(total: 1, due: 1), 1.01);
  });
  test('concurrent identical operation creates exactly one effect', () async {
    final id = await seed(total: .3, due: .3);
    final ids = await Future.wait([pay(id, .3), pay(id, .1 + .2)]);
    expect(ids[0], ids[1]);
    expect(await service.getDuePayments(id), hasLength(1));
    expect((await row(id))['due_amount'], 0.0);
  });
  test(
    'matching replay survives changed settings and historical metadata without writes',
    () async {
      final id = await seed(total: .3, due: .3);
      final payment = await pay(id, .3);
      await AppDatabase.instance.db.update(
        'currencies',
        {'decimal_places': 0},
        where: 'code=?',
        whereArgs: ['USD'],
      );
      await AppDatabase.instance.db.update('shop_profile', {
        'base_currency': 'JOD',
      }, where: 'id=1');
      await AppDatabase.instance.db.update(
        'orders',
        {
          'currency_decimal_places': 'broken',
          'status': 'refunded',
          'due_amount': -999,
        },
        where: 'id=?',
        whereArgs: [id],
      );
      final before = await snapshot();
      expect(await pay(id, .1 + .2), payment);
      expect(await snapshot(), before);
    },
  );
  test(
    'replay rejects changed amount actor method or order without repeating effect',
    () async {
      final id = await seed(total: 1, due: 1);
      await pay(id, .5);
      final other = await seed();
      await rejects(id, .51);
      await rejects(id, .5, method: 'card');
      await rejects(id, .5, user: actor + 1);
      await rejects(other, .5);
    },
  );
  test(
    'anomalous historical .006 request does not match recorded .01',
    () async {
      final id = await seed(total: 1.006, paid: 1.01, due: 0);
      final effect = await AppDatabase.instance.db.insert('due_payments', {
        'order_id': id,
        'amount': .01,
        'method': 'cash',
        'user_id': actor,
        'operation_id': 'synthetic-due-operation',
      });
      await rejects(id, .006);
      final before = await snapshot();
      expect(await pay(id, .01), effect);
      expect(await snapshot(), before);
    },
  );
}
