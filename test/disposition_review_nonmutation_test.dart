import 'dart:convert';
import 'dart:io';

import 'package:cave_restaurants/core/services/disposition_review_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// Independent service contract fixture, not a production schema migration test.
// Nonempty sentinel tables plus abort triggers detect even attempted economic
// writes (including delete/reinsert that would leave an equal final snapshot).
void main() {
  late Directory root;
  late Database db;
  late DispositionReviewService service;
  const protected = [
    'orders',
    'order_items',
    'order_tenders',
    'table_tabs',
    'restaurant_ingredients_v1',
    'restaurant_ingredient_ledger_v1',
    'ingredient_sale_consumption_v1',
    'restaurant_sale_requests_v1',
    'ingredient_payment_journal_v1',
    'products',
  ];
  Future<Map<String, List<Map<String, Object?>>>> snapshot() async => {
    for (final table in protected) table: await db.query(table, orderBy: 'id'),
  };
  Future<void> record({
    String key = 'review_001',
    int actor = 1,
    int order = 10,
    int item = 20,
    String state = 'unknown',
    String decision = 'needs_review',
    String reason = 'Fake operator observation',
  }) => service.record(
    operationKey: key,
    actorId: actor,
    orderId: order,
    itemId: item,
    preparation: state,
    decision: decision,
    reason: reason,
  );

  setUp(() async {
    sqfliteFfiInit();
    root = await Directory.systemTemp.createTemp(
      'restaurants-disposition-test-',
    );
    db = await databaseFactoryFfi.openDatabase('${root.path}/fake.sqlite');
    await db.execute(
      'CREATE TABLE users(id INTEGER PRIMARY KEY, role TEXT, is_active INTEGER, display_name TEXT)',
    );
    await db.insert('users', {
      'id': 1,
      'role': 'owner',
      'is_active': 1,
      'display_name': 'Fake owner',
    });
    await db.insert('users', {
      'id': 2,
      'role': 'cashier',
      'is_active': 1,
      'display_name': 'Fake cashier',
    });
    await db.execute('CREATE TABLE orders(id INTEGER PRIMARY KEY, value TEXT)');
    await db.insert('orders', {'id': 10, 'value': 'original sale'});
    await db.execute(
      'CREATE TABLE order_items(id INTEGER PRIMARY KEY, order_id INTEGER, qty REAL, value TEXT)',
    );
    await db.insert('order_items', {
      'id': 20,
      'order_id': 10,
      'qty': 2,
      'value': 'original whole line',
    });
    for (final table in protected.skip(2)) {
      await db.execute(
        'CREATE TABLE $table(id INTEGER PRIMARY KEY, value TEXT)',
      );
      await db.insert(table, {
        'id': 1,
        'value': '$table unchanged nonempty sentinel',
      });
      await db.insert(table, {'id': 2, 'value': '$table unrelated row'});
    }
    for (final table in protected) {
      for (final action in ['INSERT', 'UPDATE', 'DELETE']) {
        await db.execute(
          "CREATE TRIGGER forbid_${table}_$action BEFORE $action ON $table BEGIN SELECT RAISE(ABORT, 'Review attempted economic write'); END",
        );
      }
    }
    service = DispositionReviewService(db);
  });
  tearDown(() async {
    await db.close();
    expect(await root.exists(), isTrue);
    await root.delete(recursive: true);
  });

  test(
    'all observations are append-only reviews without any economic write',
    () async {
      final before = await snapshot();
      for (final state in DispositionReviewService.states) {
        for (final decision in DispositionReviewService.decisions) {
          await record(
            key: 'review_${state}_$decision',
            state: state,
            decision: decision,
          );
          expect(await snapshot(), before);
        }
      }
      final rows = await service.history(1);
      expect(rows, hasLength(8));
      for (final row in rows) {
        expect(
          jsonDecode(row['snapshot'] as String),
          before['order_items']!.single,
        );
        expect(row['actor_id'], 1);
        expect(row['reason'], 'Fake operator observation');
      }
      final unknown = rows.where((row) => row['preparation'] == 'unknown');
      expect(unknown, hasLength(2));
      expect(await service.items(1), before['order_items']);
      expect(await snapshot(), before);
    },
  );

  test(
    'concurrent identical replay is one immutable event across reopen',
    () async {
      final before = await snapshot();
      await service.ensureSchema();
      await Future.wait(List.generate(8, (_) => record()));
      final original = (await service.history(1)).single;
      await db.close();
      db = await databaseFactoryFfi.openDatabase('${root.path}/fake.sqlite');
      service = DispositionReviewService(db);
      await record();
      expect(await service.history(1), [original]);
      expect(await snapshot(), before);
      await expectLater(record(state: 'prepared'), throwsStateError);
      expect(await service.history(1), [original]);
      await expectLater(
        db.update('disposition_reviews_v1', {'reason': 'rewrite'}),
        throwsA(isA<DatabaseException>()),
      );
      await expectLater(
        db.delete('disposition_reviews_v1'),
        throwsA(isA<DatabaseException>()),
      );
      expect(await service.history(1), [original]);
      expect(await snapshot(), before);
    },
  );

  test(
    'invalid status, mismatched line and revoked actor cannot write or replay',
    () async {
      final before = await snapshot();
      await record();
      final original = (await service.history(1)).single;
      await expectLater(
        record(key: 'review_bad', state: 'automatically_restocked'),
        throwsArgumentError,
      );
      await expectLater(
        record(key: 'review_bad', decision: 'refund'),
        throwsArgumentError,
      );
      await expectLater(
        record(key: 'review_bad', reason: '   '),
        throwsArgumentError,
      );
      await expectLater(
        record(key: 'review_bad', order: 999),
        throwsStateError,
      );
      await expectLater(record(key: 'review_bad', item: 999), throwsStateError);
      await expectLater(record(key: 'review_bad', actor: 2), throwsStateError);
      await db.update('users', {'is_active': 0}, where: 'id=1');
      await expectLater(record(), throwsStateError);
      await expectLater(service.history(1), throwsStateError);
      await expectLater(service.items(1), throwsStateError);
      expect(await db.query('disposition_reviews_v1'), [original]);
      expect(await snapshot(), before);
    },
  );
}
