import 'dart:convert';
import 'dart:io';
import 'package:cave_restaurants/core/services/local_kitchen_ticket.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  late Directory root;
  late Database db;
  late LocalKitchenTicketStore store;
  const line = LocalKitchenLine(
    lineId: 'line-a',
    productId: 7,
    name: 'Soup',
    note: 'No salt',
    quantityMicros: 1500000,
  );
  Future<LocalKitchenTicket> send({
    String key = 'send1',
    int revision = 0,
    int actor = 1,
    List<LocalKitchenLine> detail = const [line],
  }) => store.send(
    operationId: key,
    actorId: actor,
    billSessionId: 'bill-unique',
    expectedRevision: revision,
    tableLabel: 'A1',
    dispatch: detail,
    note: 'Fake dispatch',
  );
  setUp(() async {
    sqfliteFfiInit();
    root = await Directory.systemTemp.createTemp('local-kitchen-fake-');
    db = await databaseFactoryFfi.openDatabase('${root.path}/test.db');
    await db.execute(
      'CREATE TABLE users(id INTEGER PRIMARY KEY,role TEXT,is_active INTEGER)',
    );
    for (final row in [
      {'id': 1, 'role': 'owner', 'is_active': 1},
      {'id': 2, 'role': 'kitchen', 'is_active': 1},
      {'id': 3, 'role': 'cashier', 'is_active': 1},
    ]) {
      await db.insert('users', row);
    }
    for (final table in [
      'orders',
      'order_items',
      'order_tenders',
      'products',
      'table_tabs',
      'restaurant_ingredient_ledger_v1',
    ]) {
      await db.execute(
        'CREATE TABLE $table(id INTEGER PRIMARY KEY,value TEXT)',
      );
      await db.insert(table, {'id': 1, 'value': 'original $table'});
      for (final action in ['INSERT', 'UPDATE', 'DELETE']) {
        await db.execute(
          "CREATE TRIGGER ${table}_$action BEFORE $action ON $table BEGIN SELECT RAISE(ABORT,'No economic writes'); END",
        );
      }
    }
    store = LocalKitchenTicketStore(db);
  });
  tearDown(() async {
    await db.close();
    await root.delete(recursive: true);
  });
  test(
    'explicit dispatch concurrent replay and reopen preserve original snapshot',
    () async {
      final result = await Future.wait(List.generate(8, (_) => send()));
      expect(result.map((r) => r.ticketId).toSet(), {'send1'});
      expect(await db.query(LocalKitchenTicketStore.tickets), hasLength(1));
      await db.close();
      db = await databaseFactoryFfi.openDatabase('${root.path}/test.db');
      store = LocalKitchenTicketStore(db);
      final replay = await send();
      expect(replay.revision, 1);
      expect(replay.lines.single.note, 'No salt');
      expect(await store.dispatched(actorId: 2, billSessionId: 'bill-unique'), {
        'line-a': 1500000,
      });
      await expectLater(
        send(
          detail: const [
            LocalKitchenLine(
              lineId: 'line-a',
              productId: 7,
              name: 'Soup',
              quantityMicros: 1000000,
            ),
          ],
        ),
        throwsStateError,
      );
      expect(await db.query(LocalKitchenTicketStore.tickets), hasLength(1));
    },
  );
  test(
    'stale revision contenders admit one new ticket and preserve duplicate product notes',
    () async {
      await send();
      Future<bool> compete(String key) async {
        try {
          await send(key: key, revision: 1);
          return true;
        } on StateError {
          return false;
        }
      }

      expect(
        (await Future.wait([
          compete('send2'),
          compete('send3'),
        ])).where((x) => x),
        hasLength(1),
      );
      await send(
        key: 'send4',
        revision: 2,
        detail: const [
          LocalKitchenLine(
            lineId: 'different-note',
            productId: 7,
            name: 'Soup',
            note: 'Extra salt',
            quantityMicros: 1000000,
          ),
        ],
      );
      expect(await store.dispatched(actorId: 1, billSessionId: 'bill-unique'), {
        'line-a': 3000000,
        'different-note': 1000000,
      });
      await expectLater(
        send(
          key: 'bad',
          revision: 3,
          detail: const [
            LocalKitchenLine(
              lineId: 'line-a',
              productId: 7,
              name: 'Soup',
              note: 'changed',
              quantityMicros: 1,
            ),
          ],
        ),
        throwsStateError,
      );
    },
  );
  test(
    'audited statuses cancel without touching economics or decrementing sent',
    () async {
      Future<String> economics() async => jsonEncode({
        for (final t in [
          'orders',
          'order_items',
          'order_tenders',
          'products',
          'table_tabs',
          'restaurant_ingredient_ledger_v1',
        ])
          t: await db.query(t),
      });
      final before = await economics();
      await send();
      await store.transition(
        operationId: 'prepare',
        actorId: 2,
        ticketId: 'send1',
        expectedVersion: 1,
        status: 'preparing',
        reason: 'Chef started',
      );
      await expectLater(
        store.transition(
          operationId: 'cancel-denied',
          actorId: 2,
          ticketId: 'send1',
          expectedVersion: 2,
          status: 'cancelled',
          reason: 'No manager',
        ),
        throwsStateError,
      );
      final cancel = await store.transition(
        operationId: 'cancel',
        actorId: 1,
        ticketId: 'send1',
        expectedVersion: 2,
        status: 'cancelled',
        reason: 'Operator requested cancellation; no stock action',
      );
      expect(cancel.status, 'cancelled');
      expect((await send()).status, 'queued');
      final replayPreparing = await store.transition(
        operationId: 'prepare',
        actorId: 2,
        ticketId: 'send1',
        expectedVersion: 1,
        status: 'preparing',
        reason: 'Chef started',
      );
      expect(replayPreparing.status, 'preparing');
      expect((await store.list(actorId: 2)).single.status, 'cancelled');
      await store.transition(
        operationId: 'cancel',
        actorId: 1,
        ticketId: 'send1',
        expectedVersion: 2,
        status: 'cancelled',
        reason: 'Operator requested cancellation; no stock action',
      );
      expect(await db.query(LocalKitchenTicketStore.events), hasLength(3));
      expect(await store.dispatched(actorId: 1, billSessionId: 'bill-unique'), {
        'line-a': 1500000,
      });
      expect(await economics(), before);
      await expectLater(
        store.transition(
          operationId: 'reopen',
          actorId: 1,
          ticketId: 'send1',
          expectedVersion: 3,
          status: 'preparing',
          reason: 'Cannot resurrect',
        ),
        throwsStateError,
      );
    },
  );
  test(
    'persisted roles, invalid quantities and overflow fail closed',
    () async {
      await expectLater(send(actor: 2), throwsStateError);
      await db.update('users', {'is_active': 0}, where: 'id=1');
      await expectLater(send(), throwsStateError);
      await db.update('users', {'is_active': 1}, where: 'id=1');
      await expectLater(
        send(
          detail: const [
            LocalKitchenLine(
              lineId: 'a',
              productId: 1,
              name: 'A',
              quantityMicros: 0,
            ),
          ],
        ),
        throwsArgumentError,
      );
      await send(
        detail: const [
          LocalKitchenLine(
            lineId: 'a',
            productId: 1,
            name: 'A',
            quantityMicros: LocalKitchenTicketStore.maxMicros,
          ),
        ],
      );
      await expectLater(
        send(
          key: 'overflow',
          revision: 1,
          detail: const [
            LocalKitchenLine(
              lineId: 'a',
              productId: 1,
              name: 'A',
              quantityMicros: 1,
            ),
          ],
        ),
        throwsStateError,
      );
      expect(await db.query(LocalKitchenTicketStore.tickets), hasLength(1));
    },
  );
  test(
    'immutable sealed snapshot and transaction rollback on audit failure',
    () async {
      await send();
      await expectLater(
        db.update(LocalKitchenTicketStore.lines, {'note': 'changed'}),
        throwsA(isA<DatabaseException>()),
      );
      await expectLater(
        db.delete(LocalKitchenTicketStore.tickets),
        throwsA(isA<DatabaseException>()),
      );
      await expectLater(
        db.insert(LocalKitchenTicketStore.lines, {
          'ticket_id': 'send1',
          'line_id': 'extra',
          'product_id': 8,
          'name': 'Extra',
          'note': '',
          'quantity_micros': 1,
        }),
        throwsA(isA<DatabaseException>()),
      );
      await db.execute(
        "CREATE TRIGGER stop_kitchen_audit BEFORE INSERT ON ${LocalKitchenTicketStore.events} BEGIN SELECT RAISE(ABORT,'fake disk failure'); END",
      );
      await expectLater(
        send(key: 'atomic', revision: 1),
        throwsA(isA<DatabaseException>()),
      );
      expect(await db.query(LocalKitchenTicketStore.tickets), hasLength(1));
      expect(await db.query(LocalKitchenTicketStore.operations), hasLength(1));
      expect(await store.dispatched(actorId: 1, billSessionId: 'bill-unique'), {
        'line-a': 1500000,
      });
    },
  );
  test('session loss after ticket writes rolls back logical send', () async {
    var calls = 0;
    await expectLater(
      store.send(
        operationId: 'revoked-send',
        actorId: 1,
        billSessionId: 'bill',
        expectedRevision: 0,
        tableLabel: 'A',
        dispatch: const [line],
        authorize: () => ++calls < 5,
      ),
      throwsStateError,
    );
    expect(await db.query(LocalKitchenTicketStore.tickets), isEmpty);
    expect(await db.query(LocalKitchenTicketStore.operations), isEmpty);
  });
}
