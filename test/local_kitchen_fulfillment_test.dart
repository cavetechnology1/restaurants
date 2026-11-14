import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/services/local_kitchen_fulfillment.dart';
import 'package:cave_restaurants/core/services/local_kitchen_ticket.dart';

void main() {
  late Database db;
  late Directory dir;
  late LocalKitchenFulfillmentStore s;
  LocalKitchenCartLine line(
    int qty, {
    String id = 'uuid-line',
    String note = 'No salt',
  }) => LocalKitchenCartLine(
    lineId: id,
    productId: 7,
    name: 'Soup',
    note: note,
    quantityMicros: qty * 1000000,
  );
  Future<void> edit(String op, int rev, int qty, {String reason = ''}) =>
      s.edit(
        operationId: op,
        billId: 'uuid-bill',
        actorId: 1,
        expectedRevision: rev,
        cart: qty == 0 ? [] : [line(qty)],
        amendmentReason: reason,
      );
  Future<LocalKitchenFulfillment> state() =>
      s.project(billId: 'uuid-bill', actorId: 1);
  setUp(() async {
    sqfliteFfiInit();
    dir = await Directory.systemTemp.createTemp('kitchen-adapter-fake-');
    db = await databaseFactoryFfi.openDatabase('${dir.path}/db');
    await db.execute(
      'CREATE TABLE users(id INTEGER PRIMARY KEY,role TEXT,is_active INTEGER)',
    );
    await db.insert('users', {'id': 1, 'role': 'owner', 'is_active': 1});
    for (final t in [
      'orders',
      'products',
      'order_tenders',
      'table_tabs',
      'restaurant_ingredient_ledger_v1',
    ]) {
      await db.execute('CREATE TABLE $t(id INTEGER PRIMARY KEY,value TEXT)');
      await db.insert(t, {'id': 1, 'value': 'unchanged'});
      for (final a in ['INSERT', 'UPDATE', 'DELETE']) {
        await db.execute(
          "CREATE TRIGGER ${t}_$a BEFORE $a ON $t BEGIN SELECT RAISE(ABORT,'No economic action'); END",
        );
      }
    }
    s = LocalKitchenFulfillmentStore(db);
    await s.create(
      operationId: 'open',
      billId: 'uuid-bill',
      tableLabel: 'A1',
      actorId: 1,
    );
  });
  tearDown(() async {
    await db.close();
    await dir.delete(recursive: true);
  });
  test(
    'paid before send remains fulfillable and same table receives new session',
    () async {
      await edit('edit1', 1, 2);
      await db.transaction(
        (tx) => s.settleInTransaction(
          tx,
          operationId: 'sale1',
          billId: 'uuid-bill',
          actorId: 1,
          expectedCart: [line(2)],
          remaining: [],
        ),
      );
      expect((await state()).closed, true);
      expect((await state()).ordered.values.single.quantityMicros, 2000000);
      await s.create(
        operationId: 'open2',
        billId: 'new-uuid-bill',
        tableLabel: 'A1',
        actorId: 1,
      );
      await s.prepareDispatch(
        operationId: 'send1',
        billId: 'uuid-bill',
        actorId: 1,
        expectedRevision: 3,
      );
      await s.dispatch(operationId: 'send1', actorId: 1);
      expect((await state()).dispatched, {'uuid-line': 2000000});
      expect(
        (await s.project(billId: 'new-uuid-bill', actorId: 1)).ordered,
        isEmpty,
      );
    },
  );
  test(
    'split payment changes baseline only then extra unit sends only new intent',
    () async {
      await edit('edit1', 1, 2);
      await s.prepareDispatch(
        operationId: 'send1',
        billId: 'uuid-bill',
        actorId: 1,
        expectedRevision: 2,
      );
      await s.dispatch(operationId: 'send1', actorId: 1);
      await db.transaction(
        (tx) => s.settleInTransaction(
          tx,
          operationId: 'partial',
          billId: 'uuid-bill',
          actorId: 1,
          expectedCart: [line(2)],
          remaining: [line(1)],
        ),
      );
      expect((await state()).ordered.values.single.quantityMicros, 2000000);
      expect((await state()).baseline, {'uuid-line': 1000000});
      await edit('add', 5, 2);
      await s.prepareDispatch(
        operationId: 'send2',
        billId: 'uuid-bill',
        actorId: 1,
        expectedRevision: 6,
      );
      final ticket = await s.dispatch(operationId: 'send2', actorId: 1);
      expect(ticket.lines.single.quantityMicros, 1000000);
      expect((await state()).dispatched, {'uuid-line': 3000000});
    },
  );
  test(
    'response loss after sealed ticket preserves pending and replays once after reopen',
    () async {
      await edit('edit', 1, 2);
      await s.prepareDispatch(
        operationId: 'send',
        billId: 'uuid-bill',
        actorId: 1,
        expectedRevision: 2,
      );
      await db.execute(
        "CREATE TRIGGER fail_ack BEFORE INSERT ON ${LocalKitchenFulfillmentStore.table} WHEN NEW.kind='ack' BEGIN SELECT RAISE(ABORT,'fake crash gap'); END",
      );
      await expectLater(
        s.dispatch(operationId: 'send', actorId: 1),
        throwsA(isA<DatabaseException>()),
      );
      expect(await db.query(LocalKitchenTicketStore.tickets), hasLength(1));
      expect((await state()).pendingOperation, isNotNull);
      await db.execute('DROP TRIGGER fail_ack');
      await db.close();
      db = await databaseFactoryFfi.openDatabase('${dir.path}/db');
      s = LocalKitchenFulfillmentStore(db);
      await Future.wait(
        List.generate(6, (_) => s.dispatch(operationId: 'send', actorId: 1)),
      );
      expect(await db.query(LocalKitchenTicketStore.tickets), hasLength(1));
      expect((await state()).pendingOperation, isNull);
    },
  );
  test(
    'amendment is explicit audit, never cancellation/restock and notes need new identity',
    () async {
      await edit('edit', 1, 2);
      await s.prepareDispatch(
        operationId: 'send',
        billId: 'uuid-bill',
        actorId: 1,
        expectedRevision: 2,
      );
      await s.dispatch(operationId: 'send', actorId: 1);
      await expectLater(edit('decrease', 4, 1), throwsStateError);
      await edit(
        'decrease',
        4,
        1,
        reason:
            'Operator reviewed reduction; kitchen must inspect prior ticket',
      );
      expect((await state()).dispatched, {'uuid-line': 2000000});
      expect((await s.tickets.list(actorId: 1)).single.status, 'queued');
      await expectLater(
        s.edit(
          operationId: 'changed',
          billId: 'uuid-bill',
          actorId: 1,
          expectedRevision: 5,
          cart: [line(1, note: 'Changed')],
        ),
        throwsStateError,
      );
      await s.edit(
        operationId: 'amend-note',
        billId: 'uuid-bill',
        actorId: 1,
        expectedRevision: 5,
        cart: [line(1, id: 'new-uuid-line', note: 'Changed')],
        amendmentReason: 'Chef must review old note',
      );
      expect((await state()).history.last['kind'], 'edit');
    },
  );
  test('stale concurrent preparation and pending edits fail closed', () async {
    await edit('edit', 1, 1);
    Future<bool> prep(String id) async {
      try {
        await s.prepareDispatch(
          operationId: id,
          billId: 'uuid-bill',
          actorId: 1,
          expectedRevision: 2,
        );
        return true;
      } on StateError {
        return false;
      }
    }

    expect(
      (await Future.wait([prep('a'), prep('b')])).where((v) => v),
      hasLength(1),
    );
    await expectLater(edit('no', 3, 2), throwsStateError);
    await expectLater(
      db.transaction(
        (tx) => s.settleInTransaction(
          tx,
          operationId: 'payment',
          billId: 'uuid-bill',
          actorId: 1,
          expectedCart: [line(1)],
          remaining: [],
        ),
      ),
      throwsStateError,
    );
    await db.update('users', {'is_active': 0}, where: 'id=1');
    await expectLater(
      s.dispatch(
        operationId:
            (await db.query(
                  LocalKitchenFulfillmentStore.table,
                  where: "kind='dispatch'",
                )).single['operation_id']
                as String,
        actorId: 1,
      ),
      throwsStateError,
    );
  });
  test(
    'caller list mutation after first await cannot alter edit or settlement snapshot',
    () async {
      final cart = [line(2)];
      final saving = s.edit(
        operationId: 'immutable-edit',
        billId: 'uuid-bill',
        actorId: 1,
        expectedRevision: 1,
        cart: cart,
      );
      cart
        ..clear()
        ..add(line(99, note: 'Caller changed while awaiting'));
      await saving;
      expect((await state()).baseline, {'uuid-line': 2000000});
      await db.transaction((tx) async {
        final expected = [line(2)], remaining = [line(1)];
        final settling = s.settleInTransaction(
          tx,
          operationId: 'immutable-sale',
          billId: 'uuid-bill',
          actorId: 1,
          expectedCart: expected,
          remaining: remaining,
        );
        expected.clear();
        remaining.clear();
        await settling;
      });
      final result = await state();
      expect(result.closed, false);
      expect(result.baseline, {'uuid-line': 1000000});
      expect(result.ordered.values.single.quantityMicros, 2000000);
    },
  );
  test(
    'internal acknowledgement namespace cannot be claimed by caller',
    () async {
      await expectLater(
        s.create(
          operationId: '__kitchen_ack__:send',
          billId: 'other-bill',
          tableLabel: 'B',
          actorId: 1,
        ),
        throwsArgumentError,
      );
      await edit('edit', 1, 1);
      await s.prepareDispatch(
        operationId: 'send',
        billId: 'uuid-bill',
        actorId: 1,
        expectedRevision: 2,
      );
      await s.dispatch(operationId: 'send', actorId: 1);
      expect((await state()).pendingOperation, isNull);
    },
  );
  test(
    'readding reduced dispatched identity requires new explicit fulfillment identity',
    () async {
      await edit('edit', 1, 2);
      await s.prepareDispatch(
        operationId: 'send',
        billId: 'uuid-bill',
        actorId: 1,
        expectedRevision: 2,
      );
      await s.dispatch(operationId: 'send', actorId: 1);
      await edit(
        'reduce',
        4,
        1,
        reason: 'Explicit review, no implied physical cancellation',
      );
      expect((await state()).retiredLineIds, {'uuid-line'});
      await expectLater(edit('readd', 5, 2), throwsStateError);
      await s.edit(
        operationId: 'new-addition',
        billId: 'uuid-bill',
        actorId: 1,
        expectedRevision: 5,
        cart: [line(1), line(1, id: 'new-addition-uuid')],
      );
      await s.prepareDispatch(
        operationId: 'send-new',
        billId: 'uuid-bill',
        actorId: 1,
        expectedRevision: 6,
      );
      final ticket = await s.dispatch(operationId: 'send-new', actorId: 1);
      expect(ticket.lines.single.lineId, 'new-addition-uuid');
      expect(ticket.lines.single.quantityMicros, 1000000);
      expect((await state()).dispatched['uuid-line'], 2000000);
    },
  );
  test(
    'invalid downstream ticket text cannot strand a pending dispatch',
    () async {
      for (final bad in [
        LocalKitchenCartLine(
          lineId: 'bad',
          productId: 7,
          name: 'Bad\u0000name',
          quantityMicros: 1000000,
        ),
        LocalKitchenCartLine(
          lineId: 'bad',
          productId: 7,
          name: 'Soup',
          note: 'Bad\u0000note',
          quantityMicros: 1000000,
        ),
      ]) {
        await expectLater(
          s.edit(
            operationId: 'invalid',
            billId: 'uuid-bill',
            actorId: 1,
            expectedRevision: 1,
            cart: [bad],
          ),
          throwsArgumentError,
        );
      }
      await expectLater(
        s.create(
          operationId: 'invalid-table',
          billId: 'other-bill',
          tableLabel: 'A\u0000B',
          actorId: 1,
        ),
        throwsArgumentError,
      );
      await edit('valid', 1, 1);
      await expectLater(
        s.prepareDispatch(
          operationId: 'bad-send',
          billId: 'uuid-bill',
          actorId: 1,
          expectedRevision: 2,
          note: 'Bad\u0000note',
        ),
        throwsArgumentError,
      );
      expect((await state()).pendingOperation, isNull);
      expect((await state()).revision, 2);
      await s.prepareDispatch(
        operationId: 'valid-send',
        billId: 'uuid-bill',
        actorId: 1,
        expectedRevision: 2,
      );
      await s.dispatch(operationId: 'valid-send', actorId: 1);
      expect((await state()).pendingOperation, isNull);
    },
  );
  test('session change after fulfillment insert rolls back append', () async {
    var calls = 0;
    final guarded = LocalKitchenFulfillmentStore(
      db,
      authorize: () => ++calls < 4,
    );
    await expectLater(
      guarded.edit(
        operationId: 'revoked-in-flight',
        billId: 'uuid-bill',
        actorId: 1,
        expectedRevision: 1,
        cart: [line(1)],
      ),
      throwsStateError,
    );
    expect((await state()).revision, 1);
    expect((await state()).ordered, isEmpty);
  });
}
