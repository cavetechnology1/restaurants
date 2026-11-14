import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/services/ingredient_receipt_service.dart';

// Service-contract SQLite fixture. Never invokes a physical printer.
void main() {
  late Directory root;
  late Database db;
  late IngredientReceiptService service;
  const key = 'fake-committed-request';
  const protected = [
    'orders',
    'order_items',
    'order_tenders',
    'table_tabs',
    'restaurant_ingredient_ledger_v1',
    'ingredient_sale_consumption_v1',
    'restaurant_ingredients_v1',
    'ingredient_payment_journal_v1',
    'restaurant_sale_requests_v1',
  ];
  Future<Map<String, Object>> snapshot() async => {
    for (final table in protected) table: await db.query(table),
  };
  Future<void> create(String table, Map<String, Object?> row) async {
    await db.execute(
      'CREATE TABLE $table (${row.entries.map((e) => '${e.key} ${e.value is int
          ? 'INTEGER'
          : e.value is double
          ? 'REAL'
          : 'TEXT'}').join(',')})',
    );
    await db.insert(table, row);
  }

  Future<void> reserve() => service.reservePrint(requestKey: key, actorId: 1);
  setUp(() async {
    sqfliteFfiInit();
    root = await Directory.systemTemp.createTemp('restaurants-receipt-replay-');
    db = await databaseFactoryFfi.openDatabase('${root.path}/fake.sqlite');
    await create('users', {'id': 1, 'role': 'owner', 'is_active': 1});
    await db.insert('users', {'id': 2, 'role': 'owner', 'is_active': 1});
    await create('orders', {
      'id': 10,
      'receipt_number': 'QA-10',
      'user_id': 1,
      'subtotal': 4.0,
      'discount_amount': 0.0,
      'tax_amount': 0.0,
      'total_amount': 4.0,
      'paid_amount': 4.0,
      'due_amount': 0.0,
      'currency_code': 'USD',
      'exchange_rate': 1.0,
      'payment_method': 'cash',
      'status': 'completed',
      'created_at': '2026-01-01T00:00:00Z',
    });
    await create('order_items', {
      'id': 20,
      'order_id': 10,
      'product_id': 1,
      'product_name': 'QA bread',
      'qty': 1.0,
      'unit_price': 4.0,
      'discount': 0.0,
      'line_total': 4.0,
    });
    await create('order_tenders', {
      'id': 30,
      'order_id': 10,
      'kind': 'cash',
      'currency_code': 'USD',
      'amount': 4.0,
      'amount_in_base': 4.0,
    });
    await create('ingredient_payment_journal_v1', {
      'request_key': key,
      'actor_id': 1,
      'sale_manifest': 'frozen-manifest',
      'final_payload': 'frozen-payload',
      'terminal_kind': null,
    });
    await create('restaurant_sale_requests_v1', {
      'request_key': key,
      'manifest': 'frozen-manifest',
      'order_id': 10,
    });
    for (final table in protected.skip(3).take(4)) {
      await create(table, {'id': 1, 'value': 'unchanged $table'});
    }
    service = IngredientReceiptService(db);
    await service.ensureSchema();
  });
  tearDown(() async {
    await db.close();
    expect(await root.exists(), true);
    await root.delete(recursive: true);
  });

  test(
    'concurrent reservation permits one attempt; reopen cannot resend',
    () async {
      final before = await snapshot();
      var successes = 0;
      var denied = 0;
      final receipt = await service.load(requestKey: key, actorId: 1);
      expect(receipt.printAttempted, false);
      expect(receipt.items.single.productName, 'QA bread');
      expect(receipt.tenders.single.amount, 4);
      await Future.wait(
        List.generate(8, (_) async {
          try {
            await reserve();
            successes++;
          } on StateError {
            denied++;
          }
        }),
      );
      expect(successes, 1);
      expect(denied, 7);
      expect(await snapshot(), before);
      final attempt = (await db.query('ingredient_receipt_prints_v1')).single;
      // Simulate interruption after durable reserve and before any printer callback.
      await db.close();
      db = await databaseFactoryFfi.openDatabase('${root.path}/fake.sqlite');
      service = IngredientReceiptService(db);
      expect(
        (await service.load(requestKey: key, actorId: 1)).printAttempted,
        true,
      );
      await expectLater(reserve(), throwsStateError);
      expect(await db.query('ingredient_receipt_prints_v1'), [attempt]);
      expect(await snapshot(), before);
      await expectLater(
        db.update('ingredient_receipt_prints_v1', {'actor_id': 2}),
        throwsA(isA<DatabaseException>()),
      );
      await expectLater(
        db.delete('ingredient_receipt_prints_v1'),
        throwsA(isA<DatabaseException>()),
      );
    },
  );

  test(
    'wrong actor, key, manifest, no-cash and uncommitted state deny access',
    () async {
      Future<void> denied({String request = key, int actor = 1}) async {
        final before = await snapshot();
        await expectLater(
          service.load(requestKey: request, actorId: actor),
          throwsStateError,
        );
        await expectLater(
          service.reservePrint(requestKey: request, actorId: actor),
          throwsStateError,
        );
        expect(await db.query('ingredient_receipt_prints_v1'), isEmpty);
        expect(await snapshot(), before);
      }

      await denied(actor: 2);
      await denied(request: 'wrong-key');
      await db.update('restaurant_sale_requests_v1', {'manifest': 'changed'});
      await denied();
      await db.update('restaurant_sale_requests_v1', {
        'manifest': 'frozen-manifest',
        'order_id': 999,
      });
      await denied();
      await db.update('restaurant_sale_requests_v1', {'order_id': 10});
      await db.update('ingredient_payment_journal_v1', {
        'terminal_kind': 'no_cash',
      });
      await denied();
      await db.update('ingredient_payment_journal_v1', {
        'terminal_kind': null,
        'final_payload': null,
      });
      await denied();
      await db.update('ingredient_payment_journal_v1', {
        'final_payload': 'frozen-payload',
      });
      await db.update('users', {'is_active': 0}, where: 'id=1');
      await denied();
    },
  );

  test(
    'receipt reads and reservation never attempt writes to economic rows',
    () async {
      final before = await snapshot();
      for (final table in protected) {
        for (final action in ['INSERT', 'UPDATE', 'DELETE']) {
          await db.execute(
            "CREATE TRIGGER qa_${table}_$action BEFORE $action ON $table BEGIN SELECT RAISE(ABORT,'forbidden economic write'); END",
          );
        }
      }
      await service.load(requestKey: key, actorId: 1);
      await reserve();
      await service.load(requestKey: key, actorId: 1);
      expect(await snapshot(), before);
      expect(await db.query('ingredient_receipt_prints_v1'), hasLength(1));
    },
  );
}
