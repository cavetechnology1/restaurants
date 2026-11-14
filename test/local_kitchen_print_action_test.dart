import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:printing/printing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/exact_local_printer.dart';
import 'package:cave_restaurants/core/services/local_print_document.dart';
import 'package:cave_restaurants/core/services/local_kitchen_ticket.dart';
import 'package:cave_restaurants/core/services/local_print_queue.dart';
import 'package:cave_restaurants/features/restaurant/local_kitchen_print_action.dart';
import 'package:cave_restaurants/features/restaurant/local_print_hardware_screen.dart';
import 'package:cave_restaurants/features/restaurant/local_print_review_screen.dart';

void main() {
  late Database db;
  late ProviderContainer scope;
  late LocalKitchenTicketStore tickets;
  late LocalPrintQueue queue;
  late LocalKitchenTicket ticket;
  late ValueNotifier<bool> show;
  var discoveries = 0, outputs = 0, fail = false;
  Completer<List<Printer>>? pending;
  const cashier = UserSession(
    id: 2,
    username: 'cash',
    displayName: 'Cash',
    role: 'cashier',
  );
  const chef = UserSession(
    id: 3,
    username: 'chef',
    displayName: 'Chef',
    role: 'kitchen',
  );
  const devices = [Printer(url: 'frozen-queue', name: 'Kitchen')];
  Future<LocalKitchenTicket> send(String id) => tickets.send(
    operationId: id,
    actorId: 2,
    billSessionId: id,
    expectedRevision: 0,
    tableLabel: 'A',
    dispatch: const [
      LocalKitchenLine(
        lineId: 'l',
        productId: 1,
        name: 'Soup',
        quantityMicros: 1000000,
      ),
    ],
  );
  setUp(() async {
    sqfliteFfiInit();
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await db.execute(
      'CREATE TABLE users(id INTEGER PRIMARY KEY,role TEXT,is_active INTEGER)',
    );
    await db.rawInsert(
      "INSERT INTO users VALUES(1,'owner',1),(2,'cashier',1),(3,'kitchen',1)",
    );
    await db.execute('CREATE TABLE economic(value TEXT)');
    await db.rawInsert("INSERT INTO economic VALUES('untouched')");
    queue = LocalPrintQueue(
      db,
      authorize: () => true,
      destinations: {'frozen-queue'},
    );
    await queue.selectDestination(
      actorId: 1,
      role: LocalPrintRole.kitchen,
      destination: 'frozen-queue',
    );
    tickets = LocalKitchenTicketStore(db);
    ticket = await send('ticket');
    discoveries = 0;
    outputs = 0;
    fail = false;
    pending = null;
    show = ValueNotifier(true);
    scope = ProviderContainer(
      overrides: [
        localPrintQueueFactoryProvider.overrideWithValue(
          (a, c) => LocalPrintQueue(db, authorize: a, destinations: c),
        ),
        localPrintHardwareFactoryProvider.overrideWithValue(
          (a) => ExactLocalPrinter(
            authorize: a,
            capabilities:
                () async => const PrintingInfo(
                  canPrint: true,
                  directPrint: true,
                  canListPrinters: true,
                ),
            discover: () async {
              discoveries++;
              return pending == null ? devices : await pending!.future;
            },
            render:
                (_) async => LocalPrintDocument.fromPdf(
                  title: 'Fake',
                  bytes: Uint8List.fromList(utf8.encode('%PDF-1.4 fake')),
                  widthPoints: 226,
                  heightPoints: 500,
                ),
            output: (p, d) async {
              outputs++;
              expect(p.url, 'frozen-queue');
              return !fail;
            },
          ),
        ),
      ],
    );
    scope.read(currentUserProvider.notifier).state = cashier;
  });
  tearDown(() async {
    scope.dispose();
    show.dispose();
    await db.close();
  });
  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 10; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await t.pump();
    }
    await t.pumpAndSettle();
  }

  Future<void> until(WidgetTester t, bool Function() predicate) async {
    for (var i = 0; i < 160 && !predicate(); i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await t.pump();
    }
    expect(
      predicate(),
      isTrue,
      reason: 'Awaited final observable state did not arrive',
    );
  }

  Future<void> mount(WidgetTester t) async {
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: scope,
        child: MaterialApp(
          home: Scaffold(
            body: ValueListenableBuilder<bool>(
              valueListenable: show,
              builder:
                  (c, v, _) =>
                      v
                          ? LocalKitchenPrintAction(ticket: ticket)
                          : const Text('removed'),
            ),
          ),
        ),
      ),
    );
    await settle(t);
  }

  Future<void> finish(WidgetTester t) async {
    await t.pumpWidget(const SizedBox.shrink());
    await settle(t);
    await t.runAsync(() async {
      expect((await db.query('economic')).single['value'], 'untouched');
    });
  }

  Finder button() => find.byKey(ValueKey('kitchen-print-${ticket.ticketId}'));
  testWidgets(
    'cashier explicit confirmation prints once; mount refresh and cancel are inert',
    (t) async {
      await mount(t);
      expect(discoveries, 0);
      expect(outputs, 0);
      await t.tap(button());
      await t.pumpAndSettle();
      await t.tap(find.text('Cancel'));
      await settle(t);
      expect(discoveries, 0);
      expect(outputs, 0);
      await t.tap(button());
      await t.pumpAndSettle();
      expect(find.textContaining('frozen-queue'), findsOneWidget);
      await t.tap(find.byKey(const Key('kitchen-print-confirm')));
      await t.tap(
        find.byKey(const Key('kitchen-print-confirm')),
        warnIfMissed: false,
      );
      await t.pump();
      await settle(t);
      await until(
        t,
        () =>
            find
                .textContaining('Submitted; paper not confirmed')
                .evaluate()
                .isNotEmpty,
      );
      expect(outputs, 1);
      expect(
        find.textContaining('Submitted; paper not confirmed'),
        findsOneWidget,
      );
      expect(button(), findsNothing);
      await t.tap(
        find.byKey(ValueKey('kitchen-print-refresh-${ticket.ticketId}')),
      );
      await settle(t);
      expect(outputs, 1);
      await t.runAsync(() async {
        expect((await db.query(LocalPrintQueue.attempts)).length, 1);
      });
      await finish(t);
    },
  );
  testWidgets('ambiguous output is durable and cannot be retried by cashier', (
    t,
  ) async {
    fail = true;
    await mount(t);
    await t.tap(button());
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('kitchen-print-confirm')));
    await settle(t);
    await until(
      t,
      () => find.textContaining('Output unknown').evaluate().isNotEmpty,
    );
    expect(outputs, 1);
    expect(find.textContaining('Output unknown'), findsOneWidget);
    expect(button(), findsNothing);
    show.value = false;
    await settle(t);
    show.value = true;
    await settle(t);
    expect(find.textContaining('Output unknown'), findsOneWidget);
    expect(outputs, 1);
    await finish(t);
  });
  testWidgets('actor change in confirmation redacts and cannot output', (
    t,
  ) async {
    await mount(t);
    await t.tap(button());
    await t.pumpAndSettle();
    scope.read(currentUserProvider.notifier).state = chef;
    await t.pump();
    expect(find.textContaining('frozen-queue'), findsNothing);
    expect(
      t
          .widget<FilledButton>(find.byKey(const Key('kitchen-print-confirm')))
          .onPressed,
      isNull,
    );
    await t.tap(find.text('Cancel'));
    await settle(t);
    expect(discoveries, 0);
    expect(outputs, 0);
    await finish(t);
  });
  testWidgets(
    'screen removal during discovery prevents reservation and output',
    (t) async {
      pending = Completer<List<Printer>>();
      await mount(t);
      await t.tap(button());
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('kitchen-print-confirm')));
      for (var i = 0; i < 20 && discoveries == 0; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await t.pump();
      }
      expect(discoveries, 1);
      show.value = false;
      await t.pump();
      pending!.complete(devices);
      await settle(t);
      expect(outputs, 0);
      await t.runAsync(() async {
        expect(await db.query(LocalPrintQueue.attempts), isEmpty);
      });
      await finish(t);
    },
  );
  testWidgets('ticket canceled during discovery cannot reserve or emit', (
    t,
  ) async {
    pending = Completer<List<Printer>>();
    await mount(t);
    await t.tap(button());
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('kitchen-print-confirm')));
    await until(t, () => discoveries == 1);
    await t.runAsync(
      () => tickets.transition(
        operationId: 'late-cancel',
        ticketId: ticket.ticketId,
        actorId: 1,
        expectedVersion: 1,
        status: 'cancelled',
        reason: 'fake late cancel',
      ),
    );
    pending!.complete(devices);
    await settle(t);
    await until(
      t,
      () => find.textContaining('Canceled ticket').evaluate().isNotEmpty,
    );
    expect(outputs, 0);
    await t.runAsync(() async {
      expect(await db.query(LocalPrintQueue.attempts), isEmpty);
    });
    await finish(t);
  });

  testWidgets('board-only and cancelled tickets never offer printing', (
    t,
  ) async {
    await t.runAsync(() async {
      await queue.clearDestination(actorId: 1, role: LocalPrintRole.kitchen);
      ticket = await send('board');
    });
    await mount(t);
    expect(find.textContaining('Chef screen only'), findsOneWidget);
    expect(button(), findsNothing);
    await finish(t);
    await t.runAsync(() async {
      ticket = await send('cancelled');
      await tickets.transition(
        operationId: 'cancel',
        ticketId: ticket.ticketId,
        actorId: 1,
        expectedVersion: 1,
        status: 'cancelled',
        reason: 'fake cancellation',
      );
    });
    await mount(t);
    expect(find.textContaining('Canceled ticket'), findsOneWidget);
    expect(button(), findsNothing);
    expect(discoveries, 0);
    await finish(t);
  });
}
