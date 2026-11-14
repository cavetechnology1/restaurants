import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/services/local_kitchen_fulfillment.dart';
import 'package:cave_restaurants/core/services/local_kitchen_ticket.dart';

void main() {
  const history = LocalKitchenFulfillmentStore.table;
  const heads = LocalKitchenFulfillmentStore.heads;
  const meta = LocalKitchenFulfillmentStore.projection;
  late Database db;
  late Directory dir;
  late LocalKitchenFulfillmentStore store;
  const line = LocalKitchenCartLine(
    lineId: 'line',
    productId: 1,
    name: 'Soup',
    quantityMicros: 1000000,
  );
  Future<void> open(String id, String label) => store.create(
    operationId: 'open-$id',
    billId: id,
    tableLabel: label,
    actorId: 1,
  );
  Future<void> legacySchema() async {
    await LocalKitchenTicketStore(db).ensureSchema();
    await db.execute('''CREATE TABLE $history(operation_id TEXT PRIMARY KEY,
      bill_id TEXT NOT NULL, revision INTEGER NOT NULL, kind TEXT NOT NULL,
      payload TEXT NOT NULL, actor_id INTEGER NOT NULL,created_at TEXT NOT NULL,
      UNIQUE(bill_id,revision))''');
  }

  Map<String, Object?> event(
    String bill,
    int rev,
    String kind,
    Map<String, Object?> payload,
  ) => {
    'operation_id': '$bill-$rev',
    'bill_id': bill,
    'revision': rev,
    'kind': kind,
    'payload': jsonEncode(payload),
    'actor_id': 1,
    'created_at': bill.padLeft(8, '0'),
  };
  Future<void> seedClosed(int count) async {
    await db.transaction((tx) async {
      final batch = tx.batch();
      for (var i = 0; i < count; i++) {
        final id = 'old-$i';
        batch.insert(
          history,
          event(id, 1, 'open', {
            'billId': id,
            'actorId': 1,
            'tableLabel': 'reused',
          }),
        );
        batch.insert(
          history,
          event(id, 2, 'settle', {
            'billId': id,
            'actorId': 1,
            'expected': [],
            'remaining': [],
          }),
        );
      }
      await batch.commit(noResult: true);
    });
  }

  setUp(() async {
    sqfliteFfiInit();
    dir = await Directory.systemTemp.createTemp('kitchen-projection-fake-');
    db = await databaseFactoryFfi.openDatabase('${dir.path}/db');
    await db.execute(
      'CREATE TABLE users(id INTEGER PRIMARY KEY,role TEXT,is_active INTEGER)',
    );
    await db.insert('users', {'id': 1, 'role': 'owner', 'is_active': 1});
    store = LocalKitchenFulfillmentStore(db);
  });
  tearDown(() async {
    await db.close();
    await dir.delete(recursive: true);
  });

  test(
    'large legacy history migrates once, indexed candidate selection and paging',
    () async {
      await legacySchema();
      await seedClosed(1500);
      final before = await db.query(history);
      await store.ensureSchema();
      expect(await db.query(history), before);
      expect((await db.query(heads)).length, 1500);
      await open('current', 'reused');
      expect(
        (await store.active(tableLabel: 'reused', actorId: 1))!.billId,
        'current',
      );
      expect(await store.discover(actorId: 1), isEmpty);
      final activePlan = await db.rawQuery(
        'EXPLAIN QUERY PLAN SELECT * FROM $heads WHERE table_label=? AND closed=0 LIMIT 2',
        ['reused'],
      );
      expect(activePlan.toString(), contains('${heads}_active'));
      final discoveryPlan = await db.rawQuery(
        'EXPLAIN QUERY PLAN SELECT * FROM $heads WHERE discoverable=1 ORDER BY opened_at,open_operation LIMIT 2 OFFSET 0',
      );
      expect(discoveryPlan.toString(), contains('${heads}_discovery'));
      expect(discoveryPlan.toString(), isNot(contains('TEMP B-TREE')));
      for (final id in ['paid-a', 'paid-b', 'paid-c']) {
        await open(id, id);
        await store.edit(
          operationId: 'edit-$id',
          billId: id,
          actorId: 1,
          expectedRevision: 1,
          cart: [line],
        );
        await db.transaction(
          (tx) => store.settleInTransaction(
            tx,
            operationId: 'pay-$id',
            billId: id,
            actorId: 1,
            expectedCart: [line],
            remaining: [],
          ),
        );
      }
      expect(
        (await store.discover(actorId: 1, limit: 1, offset: 1)).single.billId,
        'paid-b',
      );
      await db.close();
      db = await databaseFactoryFfi.openDatabase('${dir.path}/db');
      store = LocalKitchenFulfillmentStore(db);
      expect(
        (await store.active(tableLabel: 'reused', actorId: 1))!.revision,
        1,
      );
      expect((await store.discover(actorId: 1)).length, 3);
    },
  );

  test(
    'head failure rolls back append; same key replay and concurrent revision have one winner',
    () async {
      await open('bill', 'A');
      await db.execute(
        "CREATE TRIGGER fake_head_failure BEFORE UPDATE ON $heads BEGIN SELECT RAISE(ABORT,'fake disk failure'); END",
      );
      await expectLater(
        store.edit(
          operationId: 'edit',
          billId: 'bill',
          actorId: 1,
          expectedRevision: 1,
          cart: [line],
        ),
        throwsA(anything),
      );
      expect((await db.query(history)).length, 1);
      expect((await db.query(heads)).single['revision'], 1);
      expect((await db.query(meta)).single['dirty'], 0);
      await db.execute('DROP TRIGGER fake_head_failure');
      await Future.wait(
        List.generate(
          8,
          (_) => store.edit(
            operationId: 'edit',
            billId: 'bill',
            actorId: 1,
            expectedRevision: 1,
            cart: [line],
          ),
        ),
      );
      expect((await db.query(history)).length, 2);
      final outcomes = await Future.wait(
        ['one', 'two'].map((op) async {
          try {
            await store.edit(
              operationId: op,
              billId: 'bill',
              actorId: 1,
              expectedRevision: 2,
              cart: [line],
            );
            return true;
          } catch (_) {
            return false;
          }
        }),
      );
      expect(outcomes.where((v) => v).length, 1);
      expect((await db.query(heads)).single['revision'], 3);
    },
  );

  test(
    'dirty derived cache fails closed; explicit manager rebuild atomic and history unchanged',
    () async {
      await open('bill', 'A');
      final before = await db.query(history);
      await db.update(heads, {'table_label': 'wrong'});
      await expectLater(
        store.active(tableLabel: 'A', actorId: 1),
        throwsStateError,
      );
      await expectLater(
        db.transaction((tx) => store.activeInTransaction(tx, 'A')),
        throwsStateError,
      );
      await db.execute(
        "CREATE TRIGGER fake_rebuild_failure BEFORE INSERT ON $heads BEGIN SELECT RAISE(ABORT,'fake disk failure'); END",
      );
      await expectLater(store.rebuildProjection(actorId: 1), throwsA(anything));
      expect((await db.query(heads)).single['table_label'], 'wrong');
      expect((await db.query(meta)).single['dirty'], 1);
      expect(await db.query(history), before);
      await db.execute('DROP TRIGGER fake_rebuild_failure');
      await store.rebuildProjection(actorId: 1);
      expect((await store.active(tableLabel: 'A', actorId: 1))!.billId, 'bill');
      expect(await db.query(history), before);
      await db.insert('users', {'id': 2, 'role': 'cashier', 'is_active': 1});
      await expectLater(store.rebuildProjection(actorId: 2), throwsStateError);
    },
  );

  test(
    'bad migration is rolled back, no partial heads or schema marker',
    () async {
      await legacySchema();
      await db.insert(
        history,
        event('bad', 1, 'open', {
          'billId': 'bad',
          'tableLabel': 'A',
          'actorId': 1,
        }),
      );
      await db.insert(
        history,
        event('bad', 3, 'settle', {
          'billId': 'bad',
          'expected': [],
          'remaining': [],
          'actorId': 1,
        }),
      );
      final before = await db.query(history);
      await expectLater(store.ensureSchema(), throwsStateError);
      expect(
        await db.rawQuery(
          "SELECT name FROM sqlite_master WHERE name IN (?,?)",
          [heads, meta],
        ),
        isEmpty,
      );
      expect(await db.query(history), before);
    },
  );

  test(
    'two legacy active sessions fail migration; missing projection is not silent legacy',
    () async {
      await legacySchema();
      for (final id in ['a', 'b']) {
        await db.insert(
          history,
          event(id, 1, 'open', {'billId': id, 'tableLabel': 'A', 'actorId': 1}),
        );
      }
      await expectLater(store.ensureSchema(), throwsA(anything));
      await expectLater(
        db.transaction((tx) => store.activeInTransaction(tx, 'A')),
        throwsA(anything),
      );
    },
  );

  test(
    'session changed during awaited reads never returns privileged state',
    () async {
      await open('bill', 'A');
      for (final read in ['active', 'discover', 'project']) {
        var checks = 0;
        final guarded = LocalKitchenFulfillmentStore(
          db,
          authorize: () => ++checks <= 2,
        );
        final Future<Object?> result;
        if (read == 'active') {
          result = guarded.active(tableLabel: 'A', actorId: 1);
        } else if (read == 'discover') {
          result = guarded.discover(actorId: 1);
        } else {
          result = guarded.project(billId: 'bill', actorId: 1);
        }
        await expectLater(result, throwsStateError);
      }
    },
  );

  test(
    'pending ticket commit before ack remains discoverable then closes exactly once',
    () async {
      await open('bill', 'A');
      await store.edit(
        operationId: 'edit',
        billId: 'bill',
        actorId: 1,
        expectedRevision: 1,
        cart: [line],
      );
      await db.transaction(
        (tx) => store.settleInTransaction(
          tx,
          operationId: 'pay',
          billId: 'bill',
          actorId: 1,
          expectedCart: [line],
          remaining: [],
        ),
      );
      await store.prepareDispatch(
        operationId: 'send',
        billId: 'bill',
        actorId: 1,
        expectedRevision: 3,
      );
      await db.execute(
        "CREATE TRIGGER fake_ack_failure BEFORE INSERT ON $history WHEN NEW.kind='ack' BEGIN SELECT RAISE(ABORT,'fake response loss'); END",
      );
      await expectLater(
        store.dispatch(operationId: 'send', actorId: 1),
        throwsA(anything),
      );
      expect(
        (await store.discover(
          actorId: 1,
        )).single.pendingOperation!['operation_id'],
        'send',
      );
      await db.execute('DROP TRIGGER fake_ack_failure');
      await store.dispatch(operationId: 'send', actorId: 1);
      expect(await store.discover(actorId: 1), isEmpty);
      expect((await db.query(LocalKitchenTicketStore.tickets)).length, 1);
      expect((await db.query(heads)).single['revision'], 5);
    },
  );
}
