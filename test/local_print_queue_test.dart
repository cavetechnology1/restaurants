import 'dart:async';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/services/local_print_queue.dart';

void main() {
  late Database db;
  late LocalPrintQueue queue;
  var authorized = true;
  LocalPrintQueue create() => LocalPrintQueue(
    db,
    authorize: () => authorized,
    destinations: {'fake-cashier', 'fake-kitchen'},
  );
  Future<void> seed() async {
    await queue.selectDestination(
      actorId: 1,
      role: LocalPrintRole.cashier,
      destination: 'fake-cashier',
    );
    await queue.selectDestination(
      actorId: 1,
      role: LocalPrintRole.kitchen,
      destination: 'fake-kitchen',
    );
    await queue.enqueue(
      actorId: 1,
      jobId: 'ticket-1',
      role: LocalPrintRole.kitchen,
      payload: 'Fake soup x2',
    );
  }

  setUp(() async {
    sqfliteFfiInit();
    authorized = true;
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await db.execute(
      'CREATE TABLE users(id INTEGER PRIMARY KEY,role TEXT,is_active INTEGER)',
    );
    await db.rawInsert(
      "INSERT INTO users VALUES(1,'owner',1),(2,'manager',1),(3,'cashier',1),(4,'kitchen',1)",
    );
    for (final name in [
      'orders',
      'order_tenders',
      'products',
      'table_tabs',
      'ingredient_ledger',
    ]) {
      await db.execute('CREATE TABLE $name(id INTEGER PRIMARY KEY,value TEXT)');
      await db.insert(name, {'id': 1, 'value': 'untouched'});
      for (final action in ['INSERT', 'UPDATE', 'DELETE']) {
        await db.execute(
          "CREATE TRIGGER ${name}_$action BEFORE $action ON $name BEGIN SELECT RAISE(ABORT,'Economic write forbidden'); END",
        );
      }
    }
    queue = create();
  });
  tearDown(() async {
    for (final name in [
      'orders',
      'order_tenders',
      'products',
      'table_tabs',
      'ingredient_ledger',
    ]) {
      expect(await db.query(name), [
        {'id': 1, 'value': 'untouched'},
      ]);
    }
    await db.close();
  });
  test(
    'separate frozen routes, no automatic output, exact logical replay',
    () async {
      await seed();
      await queue.selectDestination(
        actorId: 2,
        role: LocalPrintRole.kitchen,
        destination: 'fake-cashier',
      );
      await queue.enqueue(
        actorId: 1,
        jobId: 'ticket-1',
        role: LocalPrintRole.kitchen,
        payload: 'Fake soup x2',
      );
      expect((await queue.review(actorId: 1)).single['status'], 'queued');
      final captured = <LocalPrintEnvelope>[];
      await queue.attempt(
        actorId: 1,
        jobId: 'ticket-1',
        attemptId: 'a1',
        output: (e) async {
          captured.add(e);
        },
      );
      expect(captured.single.destination, 'fake-kitchen');
      expect(captured.single.payload, 'Fake soup x2');
      expect(
        (await queue.review(actorId: 1)).single['status'],
        'submitted_not_confirmed',
      );
      await expectLater(
        queue.attempt(
          actorId: 1,
          jobId: 'ticket-1',
          attemptId: 'a2',
          output: (e) async {
            captured.add(e);
          },
        ),
        throwsStateError,
      );
      expect(captured.length, 1);
    },
  );
  test(
    'unknown callback error survives reopened adapter, no automatic resend',
    () async {
      await seed();
      var emissions = 0;
      await expectLater(
        queue.attempt(
          actorId: 1,
          jobId: 'ticket-1',
          attemptId: 'a1',
          output: (e) async {
            emissions++;
            throw StateError('Fake response lost');
          },
        ),
        throwsStateError,
      );
      queue = create();
      expect((await queue.review(actorId: 2)).single['status'], 'unknown');
      await expectLater(
        queue.attempt(
          actorId: 1,
          jobId: 'ticket-1',
          attemptId: 'a2',
          output: (e) async {
            emissions++;
          },
        ),
        throwsStateError,
      );
      expect(emissions, 1);
    },
  );
  test(
    'audited duplicate warning and reason required, each review spent once',
    () async {
      await seed();
      var emissions = 0;
      Future<void> output(LocalPrintEnvelope e) async {
        emissions++;
      }

      await queue.attempt(
        actorId: 1,
        jobId: 'ticket-1',
        attemptId: 'a1',
        output: output,
      );
      await expectLater(
        queue.attempt(
          actorId: 2,
          jobId: 'ticket-1',
          attemptId: 'a2',
          priorAttempt: 'a1',
          reason: 'Operator reviewed paper',
          output: output,
        ),
        throwsStateError,
      );
      await expectLater(
        queue.attempt(
          actorId: 2,
          jobId: 'ticket-1',
          attemptId: 'a2',
          priorAttempt: 'a1',
          acknowledgePossibleDuplicate: true,
          output: output,
        ),
        throwsArgumentError,
      );
      await queue.attempt(
        actorId: 2,
        jobId: 'ticket-1',
        attemptId: 'a2',
        priorAttempt: 'a1',
        reason: 'Operator reviewed paper',
        acknowledgePossibleDuplicate: true,
        output: output,
      );
      await expectLater(
        queue.attempt(
          actorId: 2,
          jobId: 'ticket-1',
          attemptId: 'a3',
          priorAttempt: 'a1',
          reason: 'Repeated click',
          acknowledgePossibleDuplicate: true,
          output: output,
        ),
        throwsA(isA<DatabaseException>()),
      );
      expect(emissions, 2);
      final rows = await queue.review(actorId: 1);
      expect(rows.last['attempted_by'], 2);
      expect(rows.last['reason'], 'Operator reviewed paper');
    },
  );
  test(
    'concurrent attempt and reviewed resend blocked during callback',
    () async {
      await seed();
      final entered = Completer<void>();
      final release = Completer<void>();
      var emissions = 0;
      final first = queue.attempt(
        actorId: 1,
        jobId: 'ticket-1',
        attemptId: 'a1',
        output: (e) async {
          emissions++;
          entered.complete();
          await release.future;
        },
      );
      await entered.future;
      await expectLater(
        create().attempt(
          actorId: 1,
          jobId: 'ticket-1',
          attemptId: 'a2',
          priorAttempt: 'a1',
          reason: 'Too early',
          acknowledgePossibleDuplicate: true,
          output: (e) async {
            emissions++;
          },
        ),
        throwsStateError,
      );
      release.complete();
      await first;
      expect(emissions, 1);
    },
  );
  test('roles and catalog deny nonmanager and unknown destinations', () async {
    for (final actor in [3, 4]) {
      await expectLater(
        queue.selectDestination(
          actorId: actor,
          role: LocalPrintRole.kitchen,
          destination: 'fake-kitchen',
        ),
        throwsStateError,
      );
    }
    await expectLater(
      queue.selectDestination(
        actorId: 1,
        role: LocalPrintRole.kitchen,
        destination: 'https://external.invalid',
      ),
      throwsArgumentError,
    );
    await seed();
    await expectLater(
      queue.attempt(
        actorId: 3,
        jobId: 'ticket-1',
        attemptId: 'a1',
        output: (e) async {
          fail('Must not emit');
        },
      ),
      throwsStateError,
    );
  });
  test(
    'session loss after reservation retains unknown and emits nothing',
    () async {
      await seed();
      var checks = 0;
      queue = LocalPrintQueue(
        db,
        authorize: () => ++checks < 5,
        destinations: {'fake-kitchen'},
      );
      await expectLater(
        queue.attempt(
          actorId: 1,
          jobId: 'ticket-1',
          attemptId: 'a1',
          output: (e) async {
            fail('Must not emit');
          },
        ),
        throwsStateError,
      );
      expect((await create().review(actorId: 1)).single['status'], 'unknown');
    },
  );
  test(
    'session loss inside reservation rolls back, no ambiguous false attempt',
    () async {
      await seed();
      var checks = 0;
      queue = LocalPrintQueue(
        db,
        authorize: () => ++checks < 3,
        destinations: {'fake-kitchen'},
      );
      await expectLater(
        queue.attempt(
          actorId: 1,
          jobId: 'ticket-1',
          attemptId: 'a1',
          output: (e) async {
            fail('Must not emit');
          },
        ),
        throwsStateError,
      );
      expect((await create().review(actorId: 1)).single['status'], 'queued');
    },
  );
  test('durable unknown survives closing and reopening file database', () async {
    final root = await Directory.systemTemp.createTemp(
      'restaurants_fake_print_',
    );
    final path = '${root.path}/print.sqlite';
    var disk = await databaseFactoryFfi.openDatabase(path);
    try {
      await disk.execute(
        'CREATE TABLE users(id INTEGER PRIMARY KEY,role TEXT,is_active INTEGER)',
      );
      await disk.rawInsert("INSERT INTO users VALUES(1,'owner',1)");
      var persistent = LocalPrintQueue(
        disk,
        authorize: () => true,
        destinations: {'fake-kitchen'},
      );
      await persistent.selectDestination(
        actorId: 1,
        role: LocalPrintRole.kitchen,
        destination: 'fake-kitchen',
      );
      await persistent.enqueue(
        actorId: 1,
        jobId: 'persisted',
        role: LocalPrintRole.kitchen,
        payload: 'Fake dish',
      );
      await expectLater(
        persistent.attempt(
          actorId: 1,
          jobId: 'persisted',
          attemptId: 'persisted-attempt',
          output: (_) async {
            throw StateError('Fake lost outcome');
          },
        ),
        throwsStateError,
      );
      await disk.close();
      disk = await databaseFactoryFfi.openDatabase(path);
      persistent = LocalPrintQueue(
        disk,
        authorize: () => true,
        destinations: {'fake-kitchen'},
      );
      expect((await persistent.review(actorId: 1)).single['status'], 'unknown');
      await expectLater(
        persistent.attempt(
          actorId: 1,
          jobId: 'persisted',
          attemptId: 'new-attempt',
          output: (_) async {
            fail('No automatic resend after restart');
          },
        ),
        throwsStateError,
      );
    } finally {
      await disk.close();
      await root.delete(recursive: true);
    }
  });
  test(
    'removed catalog destination never substitutes another printer',
    () async {
      await seed();
      final removed = LocalPrintQueue(
        db,
        authorize: () => true,
        destinations: {'fake-cashier'},
      );
      await expectLater(
        removed.attempt(
          actorId: 1,
          jobId: 'ticket-1',
          attemptId: 'a1',
          output: (_) async {
            fail('No fallback');
          },
        ),
        throwsStateError,
      );
      expect((await queue.review(actorId: 1)).single['status'], 'queued');
    },
  );
  test('bounded review pagination exposes later ambiguous jobs', () async {
    await seed();
    for (var i = 0; i < 201; i++) {
      await queue.enqueue(
        actorId: 1,
        jobId: 'later-${i.toString().padLeft(3, '0')}',
        role: LocalPrintRole.kitchen,
        payload: 'Fake dish',
      );
    }
    await expectLater(
      queue.attempt(
        actorId: 1,
        jobId: 'ticket-1',
        attemptId: 'unknown-last',
        output: (_) async {
          throw StateError('Lost response');
        },
      ),
      throwsStateError,
    );
    final first = await queue.review(actorId: 1, limit: 200);
    expect(first.length, 200);
    final next = await queue.review(actorId: 1, limit: 200, offset: 200);
    expect(next.length, 2);
    expect(next.last['attempt_id'], 'unknown-last');
    expect(next.last['status'], 'unknown');
    await expectLater(
      queue.review(actorId: 1, limit: 201),
      throwsArgumentError,
    );
    await expectLater(
      queue.review(actorId: 1, offset: -1),
      throwsArgumentError,
    );
  });
  test(
    'logical payload conflicts and immutable audit reject rewriting',
    () async {
      await seed();
      await expectLater(
        queue.enqueue(
          actorId: 1,
          jobId: 'ticket-1',
          role: LocalPrintRole.kitchen,
          payload: 'Different dish',
        ),
        throwsStateError,
      );
      await queue.attempt(
        actorId: 1,
        jobId: 'ticket-1',
        attemptId: 'a1',
        output: (e) async {},
      );
      for (final table in [
        LocalPrintQueue.routes,
        LocalPrintQueue.jobs,
        LocalPrintQueue.attempts,
        LocalPrintQueue.results,
      ]) {
        await expectLater(db.delete(table), throwsA(isA<DatabaseException>()));
      }
    },
  );
}
