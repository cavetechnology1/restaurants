import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/services/local_kitchen_ticket.dart';
import 'package:cave_restaurants/core/services/local_print_queue.dart';

void main() {
  late Database db;
  late Directory root;
  late LocalKitchenTicketStore store;
  late LocalPrintQueue queue;
  var allowed = true;
  Future<LocalKitchenTicket> send({
    String key = 'dispatch',
    int revision = 0,
  }) => store.send(
    operationId: key,
    actorId: 2,
    billSessionId: 'bill',
    expectedRevision: revision,
    tableLabel: 'T1',
    dispatch: const [
      LocalKitchenLine(
        lineId: 'l1',
        productId: 1,
        name: 'Soup',
        quantityMicros: 1000000,
      ),
    ],
    authorize: () => allowed,
  );
  Future<void> route(String destination) => queue.selectDestination(
    actorId: 1,
    role: LocalPrintRole.kitchen,
    destination: destination,
  );
  Future<void> attempt({
    int actor = 3,
    String key = 'attempt',
    LocalPrintOutput? output,
  }) => queue.initialKitchenAttempt(
    actorId: actor,
    ticketId: 'dispatch',
    attemptId: key,
    output: output ?? (_) async {},
  );
  setUp(() async {
    sqfliteFfiInit();
    allowed = true;
    root = await Directory.systemTemp.createTemp('kitchen-print-fake-');
    db = await databaseFactoryFfi.openDatabase('${root.path}/fake.db');
    await db.execute(
      'CREATE TABLE users(id INTEGER PRIMARY KEY,role TEXT,is_active INTEGER)',
    );
    await db.execute(
      "INSERT INTO users VALUES(1,'owner',1),(2,'waiter',1),(3,'cashier',1),(4,'kitchen',1)",
    );
    for (final t in [
      'orders',
      'order_tenders',
      'products',
      'table_tabs',
      'ingredient_ledger',
    ]) {
      await db.execute('CREATE TABLE $t(value TEXT)');
      await db.execute("INSERT INTO $t VALUES('unchanged')");
      for (final action in ['INSERT', 'UPDATE', 'DELETE']) {
        await db.execute(
          "CREATE TRIGGER ${t}_$action BEFORE $action ON $t BEGIN SELECT RAISE(ABORT,'economic write'); END",
        );
      }
    }
    store = LocalKitchenTicketStore(db);
    queue = LocalPrintQueue(
      db,
      authorize: () => allowed,
      destinations: {'fake-A', 'fake-B'},
    );
  });
  tearDown(() async {
    for (final t in [
      'orders',
      'order_tenders',
      'products',
      'table_tabs',
      'ingredient_ledger',
    ]) {
      expect((await db.query(t)).single['value'], 'unchanged');
    }
    await db.close();
    await root.delete(recursive: true);
  });
  test(
    'ticket and frozen job atomic; concurrent dispatch replay one job independent of printing actor',
    () async {
      await route('fake-A');
      await Future.wait([send(), send(), send()]);
      await route('fake-B');
      await send();
      final jobs = await db.query(LocalPrintQueue.jobs);
      expect(jobs, hasLength(1));
      expect(jobs.single['destination'], 'fake-A');
      final payload = jsonDecode(jobs.single['payload'] as String) as Map;
      expect(payload['actorId'], 2);
      expect(payload.containsKey('status'), false);
      var emissions = 0;
      await attempt(
        output: (e) async {
          emissions++;
          expect(e.destination, 'fake-A');
          expect(e.jobId, 'kitchen:dispatch');
        },
      );
      expect(emissions, 1);
      await expectLater(
        attempt(
          key: 'new',
          output: (_) async {
            emissions++;
          },
        ),
        throwsStateError,
      );
      expect(emissions, 1);
    },
  );
  test(
    'no-route dispatch remains board only after configuration and replay',
    () async {
      await send();
      await route('fake-A');
      await send();
      expect(await db.query(LocalPrintQueue.jobs), isEmpty);
      expect(
        (await db.query(LocalPrintQueue.kitchenLinks)).single['job_id'],
        isNull,
      );
      await expectLater(attempt(), throwsStateError);
    },
  );
  test('queue failure rolls back new ticket and operations', () async {
    await route('fake-A');
    await db.execute(
      "CREATE TRIGGER fail_print BEFORE INSERT ON ${LocalPrintQueue.jobs} BEGIN SELECT RAISE(ABORT,'fake failure'); END",
    );
    await expectLater(send(), throwsA(anything));
    expect(await db.query(LocalKitchenTicketStore.tickets), isEmpty);
    expect(await db.query(LocalKitchenTicketStore.operations), isEmpty);
    expect(await db.query(LocalPrintQueue.kitchenLinks), isEmpty);
  });
  test('cancelled ticket and non-selling role cannot issue output', () async {
    await route('fake-A');
    await send();
    await expectLater(attempt(actor: 4), throwsStateError);
    await store.transition(
      operationId: 'cancel',
      actorId: 1,
      ticketId: 'dispatch',
      expectedVersion: 1,
      status: 'cancelled',
      reason: 'fake cancellation',
    );
    await expectLater(attempt(), throwsStateError);
    expect(await db.query(LocalPrintQueue.attempts), isEmpty);
  });
  test(
    'callback failure remains unknown; session and role changes prevent later output',
    () async {
      await route('fake-A');
      await send();
      var count = 0;
      await expectLater(
        attempt(
          output: (_) async {
            count++;
            throw StateError('unknown physical output');
          },
        ),
        throwsStateError,
      );
      await expectLater(
        attempt(
          key: 'retry',
          output: (_) async {
            count++;
          },
        ),
        throwsStateError,
      );
      expect(count, 1);
      expect(await db.query(LocalPrintQueue.attempts), hasLength(1));
      expect(await db.query(LocalPrintQueue.results), isEmpty);
      allowed = false;
      await expectLater(attempt(key: 'another'), throwsStateError);
      allowed = true;
      await db.update('users', {'role': 'kitchen'}, where: 'id=3');
      await expectLater(attempt(key: 'role'), throwsStateError);
    },
  );
  test(
    'generic arbitrary kitchen payload does not grant selling staff authority',
    () async {
      await route('fake-A');
      await queue.enqueue(
        actorId: 1,
        jobId: 'kitchen:dispatch',
        role: LocalPrintRole.kitchen,
        payload: 'forged',
      );
      await expectLater(attempt(), throwsStateError);
      expect(await db.query(LocalPrintQueue.attempts), isEmpty);
    },
  );
  test(
    'session lost while freeze occurs rolls back all ticket/job writes',
    () async {
      await route('fake-A');
      var checks = 0;
      await expectLater(
        store.send(
          operationId: 'session',
          actorId: 2,
          billSessionId: 'bill',
          expectedRevision: 0,
          tableLabel: 'T',
          dispatch: const [
            LocalKitchenLine(
              lineId: 'l',
              productId: 1,
              name: 'Food',
              quantityMicros: 1,
            ),
          ],
          authorize: () {
            checks++;
            return checks < 5;
          },
        ),
        throwsStateError,
      );
      expect(await db.query(LocalKitchenTicketStore.tickets), isEmpty);
      expect(await db.query(LocalPrintQueue.jobs), isEmpty);
    },
  );
  test(
    'board status scoped to seller; manager cannot bypass canceled initial output',
    () async {
      await send();
      expect(
        (await queue.kitchenStatus(
          actorId: 3,
          ticketId: 'dispatch',
        )).disposition,
        KitchenPrintDisposition.boardOnly,
      );
      await expectLater(
        queue.kitchenStatus(actorId: 4, ticketId: 'dispatch'),
        throwsStateError,
      );
      await route('fake-A');
      await send(key: 'second', revision: 1);
      expect(
        (await queue.kitchenStatus(actorId: 3, ticketId: 'second')).disposition,
        KitchenPrintDisposition.queued,
      );
      await store.transition(
        operationId: 'cancel-second',
        actorId: 1,
        ticketId: 'second',
        expectedVersion: 1,
        status: 'cancelled',
        reason: 'fake',
      );
      expect(
        (await queue.kitchenStatus(actorId: 3, ticketId: 'second')).disposition,
        KitchenPrintDisposition.canceled,
      );
      var outputs = 0;
      await expectLater(
        queue.attempt(
          actorId: 1,
          jobId: 'kitchen:second',
          attemptId: 'bypass',
          output: (_) async {
            outputs++;
          },
        ),
        throwsStateError,
      );
      expect(outputs, 0);
    },
  );
  test(
    'read status distinguishes submitted from unknown, never claims paper',
    () async {
      await route('fake-A');
      await send();
      await attempt();
      final state = await queue.kitchenStatus(actorId: 2, ticketId: 'dispatch');
      expect(state.disposition, KitchenPrintDisposition.submitted);
      expect(state.attemptId, 'attempt');
      expect(state.destination, 'fake-A');
    },
  );
  test(
    'file reopen preserves original route and unknown attempt, no output retry',
    () async {
      await route('fake-A');
      await send();
      var emissions = 0;
      await expectLater(
        attempt(
          output: (_) async {
            emissions++;
            throw StateError('ambiguous');
          },
        ),
        throwsStateError,
      );
      await db.close();
      db = await databaseFactoryFfi.openDatabase('${root.path}/fake.db');
      store = LocalKitchenTicketStore(db);
      queue = LocalPrintQueue(
        db,
        authorize: () => allowed,
        destinations: {'fake-A', 'fake-B'},
      );
      await route('fake-B');
      await send();
      final state = await queue.kitchenStatus(actorId: 3, ticketId: 'dispatch');
      expect(state.destination, 'fake-A');
      expect(state.disposition, KitchenPrintDisposition.attemptedUnknown);
      await expectLater(
        attempt(
          key: 'after-reopen',
          output: (_) async {
            emissions++;
          },
        ),
        throwsStateError,
      );
      expect(emissions, 1);
      expect(await db.query(LocalPrintQueue.jobs), hasLength(1));
    },
  );
  test(
    'manager disable creates board-only future dispatch, reenabling never changes old jobs',
    () async {
      await route('fake-A');
      await send();
      await expectLater(
        queue.clearDestination(actorId: 2, role: LocalPrintRole.kitchen),
        throwsStateError,
      );
      await queue.clearDestination(actorId: 1, role: LocalPrintRole.kitchen);
      expect(
        (await queue.latestRoutes(
          actorId: 1,
        )).containsKey(LocalPrintRole.kitchen),
        false,
      );
      await send(key: 'disabled', revision: 1);
      expect(
        (await queue.kitchenStatus(
          actorId: 3,
          ticketId: 'disabled',
        )).disposition,
        KitchenPrintDisposition.boardOnly,
      );
      await route('fake-B');
      await send(key: 'reenabled', revision: 2);
      expect(
        (await queue.kitchenStatus(
          actorId: 3,
          ticketId: 'reenabled',
        )).destination,
        'fake-B',
      );
      expect(
        (await queue.kitchenStatus(
          actorId: 3,
          ticketId: 'dispatch',
        )).destination,
        'fake-A',
      );
      expect(
        (await queue.kitchenStatus(
          actorId: 3,
          ticketId: 'disabled',
        )).disposition,
        KitchenPrintDisposition.boardOnly,
      );
    },
  );
  test(
    'legacy immutable route row migrates enabled without rewriting history',
    () async {
      await db.execute(
        'CREATE TABLE ${LocalPrintQueue.routes}(revision INTEGER PRIMARY KEY AUTOINCREMENT,role TEXT NOT NULL,destination TEXT NOT NULL,actor_id INTEGER NOT NULL)',
      );
      await db.execute(
        "INSERT INTO ${LocalPrintQueue.routes}(role,destination,actor_id) VALUES('kitchen','fake-A',1)",
      );
      for (final action in ['UPDATE', 'DELETE']) {
        await db.execute(
          "CREATE TRIGGER legacy_route_$action BEFORE $action ON ${LocalPrintQueue.routes} BEGIN SELECT RAISE(ABORT,'immutable'); END",
        );
      }
      await queue.ensureSchema();
      await queue.ensureSchema();
      final row = (await db.query(LocalPrintQueue.routes)).single;
      expect(row, {
        'revision': 1,
        'role': 'kitchen',
        'destination': 'fake-A',
        'actor_id': 1,
        'enabled': 1,
      });
      await send();
      expect(
        (await queue.kitchenStatus(
          actorId: 3,
          ticketId: 'dispatch',
        )).destination,
        'fake-A',
      );
      await queue.clearDestination(actorId: 1, role: LocalPrintRole.kitchen);
      expect(
        (await db.query(LocalPrintQueue.routes, where: 'revision=1')).single,
        row,
      );
      await expectLater(
        db.update(LocalPrintQueue.routes, {'enabled': 0}, where: 'revision=1'),
        throwsA(anything),
      );
    },
  );
  test(
    'ephemeral guard rejects cancellation after reservation, retaining unknown',
    () async {
      await route('fake-A');
      await send();
      var emissions = 0;
      await expectLater(
        attempt(
          output: (envelope) async {
            await store.transition(
              operationId: 'late-cancel',
              actorId: 1,
              ticketId: 'dispatch',
              expectedVersion: 1,
              status: 'cancelled',
              reason: 'fake',
            );
            expect(envelope.authorizeOutput, isNotNull);
            await envelope.authorizeOutput!();
            emissions++;
          },
        ),
        throwsStateError,
      );
      expect(emissions, 0);
      expect(await db.query(LocalPrintQueue.attempts), hasLength(1));
      expect(await db.query(LocalPrintQueue.results), isEmpty);
    },
  );
}
