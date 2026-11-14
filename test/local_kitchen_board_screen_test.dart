import 'dart:async';
import 'package:cave_restaurants/features/restaurant/kitchen_window/kitchen_window_service.dart';
import 'package:cave_restaurants/features/customer_display/customer_display_service.dart'
    show MonitorInfo;
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/local_kitchen_ticket.dart';
import 'package:cave_restaurants/features/restaurant/local_kitchen_board_screen.dart';

class _Store extends LocalKitchenTicketStore {
  _Store(super.db);
  bool fail = false;
  @override
  Future<List<LocalKitchenTicket>> list({
    required int actorId,
    int? limit,
    bool activeOnly = false,
    bool Function()? authorize,
  }) {
    if (fail) throw StateError('Fake unavailable');
    return super.list(
      actorId: actorId,
      limit: limit,
      activeOnly: activeOnly,
      authorize: authorize,
    );
  }
}

class _NoNetwork extends HttpOverrides {
  int calls = 0;
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    calls++;
    throw StateError('No network in kitchen QA');
  }
}

class _Launcher implements KitchenWindowLauncher {
  @override
  bool supported = true;
  int opened = 0;
  String? monitor;
  String? openedLanguage;
  UserSession? actor;
  UserSession? Function()? current;
  Completer<List<MonitorInfo>>? pending;
  @override
  Future<List<MonitorInfo>> monitors() async =>
      pending == null
          ? const [
            MonitorInfo(
              id: 'fake-screen',
              name: 'QA secondary',
              bounds: Rect.fromLTWH(1000, 0, 800, 600),
              primary: false,
            ),
          ]
          : await pending!.future;
  @override
  Future<void> open({
    required LocalKitchenTicketStore store,
    required UserSession actor,
    required UserSession? Function() currentUser,
    String? monitorId,
    String language = 'en',
  }) async {
    opened++;
    openedLanguage = language;
    this.actor = actor;
    current = currentUser;
    monitor = monitorId;
  }

  @override
  Future<void> close() async {}
}

void main() {
  late Database db;
  late _Store store;
  late _Launcher launcher;
  late ProviderContainer container;
  late _NoNetwork network;
  HttpOverrides? oldNetwork;
  var prints = 0;
  const economic = [
    'orders',
    'order_items',
    'order_tenders',
    'products',
    'table_tabs',
    'restaurant_ingredient_ledger_v1',
  ];
  UserSession actor(int id, String role) =>
      UserSession(id: id, username: 'qa', displayName: 'QA', role: role);
  setUp(() async {
    sqfliteFfiInit();
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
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
    for (final table in economic) {
      await db.execute(
        'CREATE TABLE $table(id INTEGER PRIMARY KEY,value TEXT)',
      );
      await db.insert(table, {'id': 1, 'value': 'original'});
      for (final op in ['INSERT', 'UPDATE', 'DELETE']) {
        await db.execute(
          "CREATE TRIGGER ${table}_$op BEFORE $op ON $table BEGIN SELECT RAISE(ABORT,'No economic mutation'); END",
        );
      }
    }
    store = _Store(db);
    await store.send(
      operationId: 'fake-ticket',
      actorId: 1,
      billSessionId: 'bill-qa',
      expectedRevision: 0,
      tableLabel: 'A1',
      dispatch: const [
        LocalKitchenLine(
          lineId: 'soup',
          productId: 1,
          name: 'Soup حساء',
          note: 'No salt بدون ملح',
          quantityMicros: 1500000,
        ),
      ],
      note: 'Fake kitchen only',
    );
    launcher = _Launcher();
    container = ProviderContainer(
      overrides: [
        localKitchenTicketStoreProvider.overrideWithValue(store),
        kitchenWindowLauncherProvider.overrideWithValue(launcher),
      ],
    );
    container.read(currentUserProvider.notifier).state = actor(1, 'owner');
    oldNetwork = HttpOverrides.current;
    network = _NoNetwork();
    HttpOverrides.global = network;
    prints = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('net.nfet.printing'), (
          call,
        ) async {
          prints++;
          throw StateError('No printer');
        });
  });
  tearDown(() async {
    for (final table in economic) {
      expect(await db.query(table), [
        {'id': 1, 'value': 'original'},
      ]);
    }
    expect(network.calls, 0);
    expect(prints, 0);
    HttpOverrides.global = oldNetwork;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('net.nfet.printing'),
          null,
        );
    container.dispose();
    await db.close();
  });
  Future<void> drain(WidgetTester t) async {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
    await t.pump(const Duration(milliseconds: 30));
  }

  Future<void> until(WidgetTester t, Finder f) async {
    for (var n = 0; n < 100 && f.evaluate().isEmpty; n++) {
      await drain(t);
    }
    expect(f, findsOneWidget);
    expect(t.takeException(), isNull);
  }

  Future<void> mount(WidgetTester t, {bool arabic = false}) async {
    await t.binding.setSurfaceSize(
      arabic ? const Size(360, 800) : const Size(1000, 800),
    );
    addTearDown(() async {
      await t.pumpWidget(const SizedBox());
      await drain(t);
      await t.binding.setSurfaceSize(null);
    });
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: Locale(arabic ? 'ar' : 'en'),
          supportedLocales: const [Locale('en'), Locale('ar')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          builder:
              (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(arabic ? 2 : 1)),
                child: child!,
              ),
          home: const Scaffold(body: LocalKitchenBoardScreen()),
        ),
      ),
    );
    await until(t, find.byKey(const ValueKey('kitchen-ticket-fake-ticket')));
  }

  Future<String> status(WidgetTester t) async =>
      (await t.runAsync(() => store.list(actorId: 1)))!.single.status;
  testWidgets(
    'chef launcher cancel double activation and explicit monitor preserve staff identity',
    (t) async {
      await mount(t);
      final open = find.byKey(const Key('local-kitchen-open-window'));
      final action = t.widget<OutlinedButton>(open).onPressed!;
      action();
      action();
      await until(t, find.byKey(const Key('kitchen-window-confirm')));
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.textContaining('Operating as QA (owner)'), findsOneWidget);
      await t.tap(find.text('Cancel'));
      for (var i = 0; i < 12; i++) {
        await drain(t);
      }
      expect(launcher.opened, 0);
      await t.tap(open);
      await until(t, find.byKey(const Key('kitchen-window-confirm')));
      await t.tap(find.byType(DropdownButtonFormField<String>));
      for (var i = 0; i < 12; i++) {
        await drain(t);
      }
      await t.tap(find.text('QA secondary').last);
      for (var i = 0; i < 12; i++) {
        await drain(t);
      }
      await t.tap(find.byKey(const Key('kitchen-window-confirm')));
      for (var i = 0; i < 12; i++) {
        await drain(t);
      }
      expect(launcher.opened, 1);
      expect(launcher.monitor, 'fake-screen');
      expect(
        identical(launcher.actor, container.read(currentUserProvider)),
        true,
      );
      container.read(currentUserProvider.notifier).state = actor(2, 'kitchen');
      expect(identical(launcher.current!(), launcher.actor), false);
    },
  );
  testWidgets('Arabic launcher forwards locale with movable screen fallback', (
    t,
  ) async {
    await mount(t, arabic: true);
    final open = find.byKey(const Key('local-kitchen-open-window'));
    await t.ensureVisible(open);
    await t.tap(open);
    await until(t, find.byKey(const Key('kitchen-window-confirm')));
    final confirm = find.byKey(const Key('kitchen-window-confirm'));
    await t.ensureVisible(confirm);
    await t.tap(confirm);
    for (var i = 0; i < 12; i++) {
      await drain(t);
    }
    expect(launcher.opened, 1);
    expect(launcher.openedLanguage, 'ar');
    expect(launcher.monitor, isNull);
    expect(t.takeException(), isNull);
  });
  testWidgets(
    'chef launcher session change during selection redacts and prevents open',
    (t) async {
      await mount(t);
      await t.tap(find.byKey(const Key('local-kitchen-open-window')));
      await until(t, find.byKey(const Key('kitchen-window-confirm')));
      container.read(currentUserProvider.notifier).state = actor(3, 'cashier');
      await t.pump();
      expect(find.byType(DropdownButtonFormField<String>), findsNothing);
      expect(
        find.text('Session changed. Close and try again.'),
        findsOneWidget,
      );
      expect(
        t
            .widget<FilledButton>(
              find.byKey(const Key('kitchen-window-confirm')),
            )
            .onPressed,
        isNull,
      );
      await t.tap(find.text('Cancel'));
      for (var i = 0; i < 12; i++) {
        await drain(t);
      }
      expect(launcher.opened, 0);
    },
  );
  testWidgets(
    'chef launcher delayed discovery cannot open after actor changes',
    (t) async {
      await mount(t);
      launcher.pending = Completer();
      await t.tap(find.byKey(const Key('local-kitchen-open-window')));
      container.read(currentUserProvider.notifier).state = actor(2, 'kitchen');
      launcher.pending!.complete([]);
      for (var i = 0; i < 12; i++) {
        await drain(t);
      }
      expect(find.byType(AlertDialog), findsNothing);
      expect(launcher.opened, 0);
    },
  );

  test(
    'authorization loss after inserts rolls back complete kitchen transition',
    () async {
      final beforeEvents = await db.query(LocalKitchenTicketStore.events);
      final beforeOps = await db.query(LocalKitchenTicketStore.operations);
      for (final denyAt in [6, 7, 8]) {
        var calls = 0;
        await expectLater(
          store.transition(
            operationId: 'denied-$denyAt',
            actorId: 1,
            ticketId: 'fake-ticket',
            expectedVersion: 1,
            status: 'preparing',
            reason: 'Fake attempt',
            authorize: () => ++calls < denyAt,
          ),
          throwsStateError,
        );
        expect(calls, denyAt);
        expect(await db.query(LocalKitchenTicketStore.events), beforeEvents);
        expect(await db.query(LocalKitchenTicketStore.operations), beforeOps);
        expect((await store.list(actorId: 1)).single.status, 'queued');
      }
    },
  );

  testWidgets(
    'explicit kitchen status progression preserves all economic records',
    (t) async {
      await mount(t);
      expect(await status(t), 'queued');
      for (final label in ['Preparing', 'Ready', 'Served']) {
        await until(t, find.widgetWithText(FilledButton, label));
        await t.tap(find.widgetWithText(FilledButton, label));
        for (var n = 0; n < 30; n++) {
          await drain(t);
        }
        expect(await status(t), label.toLowerCase());
      }
      expect(
        find.byKey(const ValueKey('kitchen-ticket-fake-ticket')),
        findsNothing,
      );
      expect(
        (await t.runAsync(() => store.list(actorId: 1, activeOnly: true)))!,
        isEmpty,
      );
    },
  );
  testWidgets(
    'cashier is read-only and kitchen can advance but cannot cancel',
    (t) async {
      container.read(currentUserProvider.notifier).state = actor(3, 'cashier');
      await mount(t);
      expect(
        find.byKey(const ValueKey('kitchen-advance-fake-ticket')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('kitchen-cancel-fake-ticket')),
        findsNothing,
      );
      container.read(currentUserProvider.notifier).state = actor(2, 'kitchen');
      await t.pump();
      await t.tap(find.byKey(const Key('local-kitchen-refresh')));
      await until(t, find.byKey(const ValueKey('kitchen-advance-fake-ticket')));
      expect(
        find.byKey(const ValueKey('kitchen-cancel-fake-ticket')),
        findsNothing,
      );
      await t.tap(find.byKey(const ValueKey('kitchen-advance-fake-ticket')));
      for (var n = 0; n < 30; n++) {
        await drain(t);
      }
      expect(await status(t), 'preparing');
    },
  );
  testWidgets(
    'repeated cancellation action opens only one dialog and leaves queued state',
    (t) async {
      await mount(t);
      final button = find.byKey(const ValueKey('kitchen-cancel-fake-ticket'));
      final action = t.widget<TextButton>(button).onPressed!;
      // Reproduce two activations before Flutter rebuilds the disabled button.
      action();
      action();
      for (var n = 0; n < 12; n++) {
        await drain(t);
      }
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text('Cancel kitchen ticket'), findsOneWidget);
      await t.tap(find.text('Close'));
      for (var n = 0; n < 12; n++) {
        await drain(t);
      }
      expect(find.byType(AlertDialog), findsNothing);
      expect(await status(t), 'queued');
      expect(t.widget<TextButton>(button).onPressed, isNotNull);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'cancellation requires reason and session change redacts without mutation',
    (t) async {
      await mount(t);
      await t.tap(find.text('Cancel with reason'));
      for (var n = 0; n < 12; n++) {
        await drain(t);
      }
      expect(
        t
            .widget<FilledButton>(
              find.byKey(const Key('kitchen-confirm-cancel')),
            )
            .onPressed,
        isNull,
      );
      await t.enterText(
        find.byKey(const Key('kitchen-cancel-reason')),
        'Operator verified cancellation',
      );
      container.read(currentUserProvider.notifier).state = actor(2, 'kitchen');
      await t.pump();
      expect(find.byKey(const Key('kitchen-cancel-reason')), findsNothing);
      expect(find.byKey(const Key('kitchen-confirm-cancel')), findsNothing);
      expect(
        find.text('Session changed. Close and review again.'),
        findsOneWidget,
      );
      await t.tap(find.text('Close'));
      for (var n = 0; n < 12; n++) {
        await drain(t);
      }
      expect(await status(t), 'queued');
    },
  );
  testWidgets(
    'owner explicit reason cancellation and reload failure hide actions',
    (t) async {
      await mount(t);
      store.fail = true;
      await t.tap(find.byKey(const Key('local-kitchen-refresh')));
      for (var n = 0; n < 10; n++) {
        await drain(t);
      }
      expect(
        find.byKey(const ValueKey('kitchen-advance-fake-ticket')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('kitchen-cancel-fake-ticket')),
        findsNothing,
      );
      expect(
        find.text('Local kitchen could not be loaded. Refresh before acting.'),
        findsOneWidget,
      );
      store.fail = false;
      await t.tap(find.byKey(const Key('local-kitchen-refresh')));
      await until(t, find.text('Cancel with reason'));
      await t.tap(find.text('Cancel with reason'));
      for (var n = 0; n < 12; n++) {
        await drain(t);
      }
      await t.enterText(
        find.byKey(const Key('kitchen-cancel-reason')),
        'Explicit fake reason',
      );
      await t.pump();
      expect(
        t
            .widget<FilledButton>(
              find.byKey(const Key('kitchen-confirm-cancel')),
            )
            .onPressed,
        isNotNull,
      );
      await t.tap(find.byKey(const Key('kitchen-confirm-cancel')));
      for (var n = 0; n < 30; n++) {
        await drain(t);
      }
      expect(await status(t), 'cancelled');
    },
  );
  testWidgets('narrow Arabic large text preserves readable RTL controls', (
    t,
  ) async {
    await mount(t, arabic: true);
    expect(
      Directionality.of(t.element(find.text('المطبخ المحلي'))),
      TextDirection.rtl,
    );
    expect(t.takeException(), isNull);
    await t.ensureVisible(
      find.byKey(const ValueKey('kitchen-cancel-fake-ticket')),
    );
    await t.pump();
    await t.scrollUntilVisible(
      find.byKey(const ValueKey('kitchen-cancel-fake-ticket')),
      150,
      scrollable: find.byType(Scrollable).first,
    );
    await t.pump();
    await t.tap(
      find.byKey(const ValueKey('kitchen-cancel-fake-ticket')).hitTestable(),
    );
    for (var n = 0; n < 12; n++) {
      await drain(t);
    }
    expect(find.text('إلغاء طلب المطبخ'), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.tap(find.text('إغلاق'));
    for (var n = 0; n < 12; n++) {
      await drain(t);
    }
    expect(t.takeException(), isNull);
  });
}
