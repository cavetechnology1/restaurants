import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/local_kitchen_fulfillment.dart';
import 'package:cave_restaurants/core/services/local_kitchen_ticket.dart';
import 'package:cave_restaurants/features/restaurant/local_kitchen_recovery_panel.dart';

class _FailingPrepare extends LocalKitchenFulfillmentStore {
  _FailingPrepare(super.db, {super.authorize});
  @override
  Future<void> prepareDispatch({
    required String operationId,
    required String billId,
    required int actorId,
    required int expectedRevision,
    String note = '',
  }) async {
    throw StateError('Fake ambiguous write');
  }
}

void main() {
  late Database db;
  late LocalKitchenFulfillmentStore store;
  late ProviderContainer scope;
  var failPrepare = false;
  const line = LocalKitchenCartLine(
    lineId: 'line',
    productId: 1,
    name: 'Fake soup',
    note: 'No salt',
    quantityMicros: 2000000,
  );
  const owner = UserSession(
    id: 1,
    username: 'qa',
    displayName: 'QA',
    role: 'owner',
  );
  const other = UserSession(
    id: 2,
    username: 'other',
    displayName: 'Other',
    role: 'cashier',
  );
  const economic = [
    'orders',
    'order_tenders',
    'products',
    'table_tabs',
    'restaurant_ingredient_ledger_v1',
  ];
  setUp(() async {
    failPrepare = false;
    sqfliteFfiInit();
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await db.execute(
      'CREATE TABLE users(id INTEGER PRIMARY KEY,role TEXT,is_active INTEGER)',
    );
    await db.insert('users', {'id': 1, 'role': 'owner', 'is_active': 1});
    await db.insert('users', {'id': 2, 'role': 'cashier', 'is_active': 1});
    for (final table in economic) {
      await db.execute(
        'CREATE TABLE $table(id INTEGER PRIMARY KEY,value TEXT)',
      );
      await db.insert(table, {'id': 1, 'value': 'unchanged'});
      for (final op in ['INSERT', 'UPDATE', 'DELETE']) {
        await db.execute(
          "CREATE TRIGGER ${table}_$op BEFORE $op ON $table BEGIN SELECT RAISE(ABORT,'No economic writes'); END",
        );
      }
    }
    store = LocalKitchenFulfillmentStore(db);
    await store.create(
      operationId: 'open',
      billId: 'bill',
      tableLabel: 'Fake paid A1',
      actorId: 1,
    );
    await store.edit(
      operationId: 'edit',
      billId: 'bill',
      actorId: 1,
      expectedRevision: 1,
      cart: const [line],
    );
    await db.transaction(
      (tx) => store.settleInTransaction(
        tx,
        operationId: 'fake-sale',
        billId: 'bill',
        actorId: 1,
        expectedCart: const [line],
        remaining: const [],
      ),
    );
    scope = ProviderContainer(
      overrides: [
        localKitchenRecoveryStoreFactoryProvider.overrideWithValue(
          (authorize) =>
              failPrepare
                  ? _FailingPrepare(db, authorize: authorize)
                  : LocalKitchenFulfillmentStore(db, authorize: authorize),
        ),
      ],
    );
    scope.read(currentUserProvider.notifier).state = owner;
  });
  tearDown(() async {
    for (final table in economic) {
      expect(await db.query(table), [
        {'id': 1, 'value': 'unchanged'},
      ]);
    }
    scope.dispose();
    await db.close();
  });
  Future<void> drain(WidgetTester t) async {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await t.pump(const Duration(milliseconds: 50));
  }

  Future<void> until(WidgetTester t, Finder f) async {
    for (var i = 0; i < 100 && f.evaluate().isEmpty; i++) {
      await drain(t);
    }
    expect(f, findsOneWidget);
    expect(t.takeException(), isNull);
  }

  Future<void> mount(WidgetTester t) async {
    addTearDown(() async {
      await t.pumpWidget(const SizedBox());
    });
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: scope,
        child: const MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(child: LocalKitchenRecoveryPanel()),
          ),
        ),
      ),
    );
    await t.tap(find.text('Unsent and pending kitchen work'));
    for (var i = 0; i < 10; i++) {
      await drain(t);
    }
    await t.tap(find.byKey(const Key('kitchen-recovery-refresh')));
  }

  Future<void> refresh(WidgetTester t) async {
    await t.tap(find.byKey(const Key('kitchen-recovery-refresh')));
    for (var i = 0; i < 20; i++) {
      await drain(t);
    }
  }

  Future<List<LocalKitchenTicket>> tickets(WidgetTester t) async =>
      (await t.runAsync(() => store.tickets.list(actorId: 1)))!;
  testWidgets(
    'closed paid unsent bill is discoverable and sends only after explicit confirmation',
    (t) async {
      await mount(t);
      await until(t, find.byKey(const ValueKey('kitchen-recovery-send-bill')));
      expect(find.text('2.0 × Fake soup · No salt'), findsOneWidget);
      expect(await tickets(t), isEmpty);
      await t.tap(find.byKey(const ValueKey('kitchen-recovery-send-bill')));
      await until(t, find.byKey(const Key('kitchen-recovery-confirm')));
      await t.tap(find.text('Cancel'));
      for (var i = 0; i < 10; i++) {
        await drain(t);
      }
      expect(await tickets(t), isEmpty);
      await t.tap(find.byKey(const ValueKey('kitchen-recovery-send-bill')));
      await until(t, find.byKey(const Key('kitchen-recovery-confirm')));
      await t.tap(find.byKey(const Key('kitchen-recovery-confirm')));
      await until(t, find.text('No pending or unsent closed bills.'));
      final result = await tickets(t);
      expect(result, hasLength(1));
      expect(result.single.lines.single.quantityMicros, 2000000);
      await refresh(t);
      expect((await tickets(t)).single.ticketId, result.single.ticketId);
      expect(
        (await t.runAsync(
          () => store.project(billId: 'bill', actorId: 1),
        ))!.closed,
        true,
      );
    },
  );
  testWidgets(
    'pending original Send forbids takeover and recovers the same immutable operation',
    (t) async {
      final state = await t.runAsync(
        () => store.project(billId: 'bill', actorId: 1),
      );
      await t.runAsync(
        () => store.prepareDispatch(
          operationId: 'pending-original',
          billId: 'bill',
          actorId: 1,
          expectedRevision: state!.revision,
        ),
      );
      scope.read(currentUserProvider.notifier).state = other;
      await mount(t);
      await until(
        t,
        find.text('Original operator 1 must recover this Send. No takeover.'),
      );
      expect(
        find.byKey(const ValueKey('kitchen-recovery-send-bill')),
        findsNothing,
      );
      expect(await tickets(t), isEmpty);
      scope.read(currentUserProvider.notifier).state = owner;
      await t.pump();
      await refresh(t);
      await until(t, find.byKey(const ValueKey('kitchen-recovery-send-bill')));
      await t.tap(find.byKey(const ValueKey('kitchen-recovery-send-bill')));
      await until(t, find.byKey(const Key('kitchen-recovery-confirm')));
      await t.tap(find.byKey(const Key('kitchen-recovery-confirm')));
      await until(t, find.text('No pending or unsent closed bills.'));
      expect((await tickets(t)).single.ticketId, 'pending-original');
    },
  );
  testWidgets(
    'ticket committed before acknowledgement shows original lines and reconciles without a second ticket',
    (t) async {
      await t.runAsync(() async {
        final state = await store.project(billId: 'bill', actorId: 1);
        await store.prepareDispatch(
          operationId: 'ack-gap',
          billId: 'bill',
          actorId: 1,
          expectedRevision: state.revision,
        );
        final pending =
            (await store.project(billId: 'bill', actorId: 1)).pendingOperation!;
        final payload =
            jsonDecode(pending['payload'] as String) as Map<String, dynamic>;
        await store.tickets.send(
          operationId: 'ack-gap',
          actorId: 1,
          billSessionId: 'bill',
          expectedRevision: payload['ticketRevision'] as int,
          tableLabel: payload['tableLabel'] as String,
          note: payload['note'] as String,
          dispatch: [
            for (final raw in payload['lines'] as List)
              LocalKitchenLine(
                lineId: raw['lineId'],
                productId: raw['productId'],
                name: raw['name'],
                note: raw['note'],
                quantityMicros: raw['quantityMicros'],
              ),
          ],
        );
        expect(
          (await store.project(billId: 'bill', actorId: 1)).dispatched['line'],
          2000000,
        );
      });
      await mount(t);
      await until(t, find.byKey(const ValueKey('kitchen-recovery-send-bill')));
      expect(find.text('2.0 × Fake soup · No salt'), findsOneWidget);
      expect(
        find.text(
          'May already be queued. Reconcile the same operation; do not prepare new food.',
        ),
        findsOneWidget,
      );
      await t.tap(find.byKey(const ValueKey('kitchen-recovery-send-bill')));
      await until(t, find.byKey(const Key('kitchen-recovery-confirm')));
      expect(
        find.textContaining('Original quantities for Fake paid A1'),
        findsOneWidget,
      );
      await t.tap(find.byKey(const Key('kitchen-recovery-confirm')));
      await until(t, find.text('No pending or unsent closed bills.'));
      expect(await tickets(t), hasLength(1));
      expect((await tickets(t)).single.ticketId, 'ack-gap');
    },
  );

  testWidgets(
    'failed recovery keeps visible uncertainty and never clears it by auto refresh',
    (t) async {
      await mount(t);
      await until(t, find.byKey(const ValueKey('kitchen-recovery-send-bill')));
      await t.tap(find.byKey(const ValueKey('kitchen-recovery-send-bill')));
      await until(t, find.byKey(const Key('kitchen-recovery-confirm')));
      failPrepare = true;
      await t.tap(find.byKey(const Key('kitchen-recovery-confirm')));
      await until(
        t,
        find.text(
          'Send not confirmed. Refresh and review the original operation.',
        ),
      );
      for (var i = 0; i < 20; i++) {
        await drain(t);
      }
      expect(
        find.text(
          'Send not confirmed. Refresh and review the original operation.',
        ),
        findsOneWidget,
      );
      expect(await tickets(t), isEmpty);
    },
  );

  testWidgets(
    'session change during recovery confirmation redacts and never sends',
    (t) async {
      await mount(t);
      await until(t, find.byKey(const ValueKey('kitchen-recovery-send-bill')));
      await t.tap(find.byKey(const ValueKey('kitchen-recovery-send-bill')));
      await until(t, find.byKey(const Key('kitchen-recovery-confirm')));
      scope.read(currentUserProvider.notifier).state = other;
      await t.pump();
      expect(find.byKey(const Key('kitchen-recovery-confirm')), findsNothing);
      expect(
        find.text('Session changed. Close and review again.'),
        findsOneWidget,
      );
      await t.tap(find.text('Cancel'));
      for (var i = 0; i < 10; i++) {
        await drain(t);
      }
      expect(await tickets(t), isEmpty);
    },
  );
}
