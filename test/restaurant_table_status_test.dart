import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/services/restaurant_table_status.dart';
import 'package:cave_restaurants/core/services/local_kitchen_fulfillment.dart';
import 'package:cave_restaurants/core/services/local_kitchen_ticket.dart';

void main() {
  late Database db;
  late Directory dir;
  late RestaurantTableStatusStore store;
  late LocalKitchenFulfillmentStore bills;
  Future<void> open(String id) => bills.create(
    operationId: 'open-$id',
    billId: id,
    tableLabel: 'A',
    actorId: 1,
  );
  Future<void> mark(
    String key, {
    String bill = 'one',
    String kind = 'waiter',
    bool value = true,
    int revision = 0,
  }) => store.mark(
    actorId: 1,
    tableLabel: 'A',
    expectedBillId: bill,
    operationId: key,
    kind: kind,
    enabled: value,
    expectedRevision: revision,
  );
  Future<RestaurantTableStatus> state() async =>
      (await store.read(actorId: 1, tables: ['A']))['A']!;
  setUp(() async {
    sqfliteFfiInit();
    dir = await Directory.systemTemp.createTemp('table-status-fake-');
    db = await databaseFactoryFfi.openDatabase('${dir.path}/db');
    await db.execute(
      'CREATE TABLE users(id INTEGER PRIMARY KEY,role TEXT,is_active INTEGER)',
    );
    await db.insert('users', {'id': 1, 'role': 'waiter', 'is_active': 1});
    await db.insert('users', {'id': 2, 'role': 'kitchen', 'is_active': 1});
    await db.execute('CREATE TABLE economic_sentinel(value TEXT)');
    await db.insert('economic_sentinel', {
      'value': 'money/stock/table unchanged',
    });
    store = RestaurantTableStatusStore(db);
    bills = LocalKitchenFulfillmentStore(db);
  });
  tearDown(() async {
    await db.close();
    await dir.delete(recursive: true);
  });
  test('unused read has no schema writes or guessed session', () async {
    final before = await db.query('sqlite_master');
    expect((await state()).billId, isNull);
    expect(await db.query('sqlite_master'), before);
  });
  test(
    'audit replay, stale same-bill clear, concurrency and exact nonmutation',
    () async {
      await open('one');
      final economics = await db.query('economic_sentinel');
      await Future.wait(List.generate(8, (_) => mark('same')));
      expect((await state()).waiterAttention, isTrue);
      expect(await db.query(RestaurantTableStatusStore.signals), hasLength(1));
      await expectLater(mark('same', value: false), throwsStateError);
      await expectLater(mark('stale-clear', value: false), throwsStateError);
      final revision = (await state()).waiterRevision;
      await mark('clear', value: false, revision: revision);
      expect((await state()).waiterAttention, isFalse);
      await mark('bill', kind: 'bill');
      expect((await state()).billRequested, isTrue);
      expect(await db.query('economic_sentinel'), economics);
      await expectLater(
        db.update(RestaurantTableStatusStore.signals, {'enabled': 0}),
        throwsA(isA<DatabaseException>()),
      );
      await db.close();
      db = await databaseFactoryFfi.openDatabase('${dir.path}/db');
      store = RestaurantTableStatusStore(db);
      expect((await state()).billRequested, isTrue);
    },
  );
  test('reused table excludes closed signals and old ready tickets', () async {
    await open('one');
    await mark('old-request');
    final tickets = LocalKitchenTicketStore(db);
    final t = await tickets.send(
      operationId: 'ticket',
      actorId: 1,
      billSessionId: 'one',
      expectedRevision: 0,
      tableLabel: 'A',
      dispatch: const [
        LocalKitchenLine(
          lineId: 'line',
          productId: 1,
          name: 'Soup',
          note: '',
          quantityMicros: 1000000,
        ),
      ],
      note: '',
    );
    await tickets.transition(
      actorId: 2,
      ticketId: t.ticketId,
      operationId: 'prep',
      expectedVersion: 1,
      status: 'preparing',
      reason: 'Staff started',
    );
    expect((await state()).preparing, 1);
    await db.transaction(
      (tx) => bills.settleInTransaction(
        tx,
        operationId: 'close',
        billId: 'one',
        actorId: 1,
        expectedCart: [],
        remaining: [],
      ),
    );
    await open('two');
    final next = await state();
    expect(next.billId, 'two');
    expect(next.preparing, 0);
    expect(next.waiterAttention, isFalse);
    await expectLater(mark('late-old'), throwsStateError);
    expect(await db.query(RestaurantTableStatusStore.signals), hasLength(1));
  });
  test('revoked actor and corrupt projection fail closed', () async {
    await open('one');
    await expectLater(store.read(actorId: 2, tables: ['A']), throwsStateError);
    await db.update('users', {'is_active': 0}, where: 'id=1');
    await expectLater(mark('denied'), throwsStateError);
    await db.update('users', {'is_active': 1}, where: 'id=1');
    await db.update(LocalKitchenFulfillmentStore.heads, {'closed': 1});
    await expectLater(state(), throwsStateError);
    expect(
      (await db.query('economic_sentinel')).single['value'],
      'money/stock/table unchanged',
    );
  });
}
