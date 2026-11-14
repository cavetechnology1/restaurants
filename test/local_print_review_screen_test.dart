import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/local_print_queue.dart';
import 'package:cave_restaurants/features/restaurant/local_print_review_screen.dart';

final _available = StateProvider<bool>((ref) => true);

void main() {
  late Database db;
  late ProviderContainer scope;
  late LocalPrintQueue queue;
  final output = <LocalPrintEnvelope>[];
  late ValueNotifier<bool> show;
  var failOutput = false;
  var retireOutput = false;
  var authChecks = 0;
  const owner = UserSession(
    id: 1,
    username: 'qa',
    displayName: 'QA',
    role: 'owner',
  );
  const cashier = UserSession(
    id: 2,
    username: 'cash',
    displayName: 'Cash',
    role: 'cashier',
  );
  const catalog = {'fake-cashier', 'fake-kitchen'};
  setUp(() async {
    show = ValueNotifier(true);
    sqfliteFfiInit();
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    output.clear();
    failOutput = false;
    retireOutput = false;
    authChecks = 0;
    await db.execute(
      'CREATE TABLE users(id INTEGER PRIMARY KEY,role TEXT,is_active INTEGER)',
    );
    await db.rawInsert("INSERT INTO users VALUES(1,'owner',1),(2,'cashier',1)");
    for (final table in [
      'orders',
      'order_tenders',
      'products',
      'table_tabs',
      'ingredient_ledger',
    ]) {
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
    queue = LocalPrintQueue(db, authorize: () => true, destinations: catalog);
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
      jobId: 'fake-job',
      role: LocalPrintRole.kitchen,
      payload: 'Fake soup x2',
    );
    scope = ProviderContainer(
      overrides: [
        localPrintCatalogProvider.overrideWithValue(catalog),
        localPrintQueueFactoryProvider.overrideWithValue(
          (a, c) => LocalPrintQueue(
            db,
            authorize: () {
              if (retireOutput && ++authChecks == 5) {
                scope.read(_available.notifier).state = false;
              }
              return a();
            },
            destinations: c,
          ),
        ),
        localPrintOutputProvider.overrideWith((ref) {
          if (!ref.watch(_available)) return null;
          return (e) async {
            output.add(e);
            if (failOutput) throw StateError('Fake uncertain output');
          };
        }),
      ],
    );
    scope.read(currentUserProvider.notifier).state = owner;
  });
  tearDown(() async {
    for (final table in [
      'orders',
      'order_tenders',
      'products',
      'table_tabs',
      'ingredient_ledger',
    ]) {
      expect(await db.query(table), [
        {'id': 1, 'value': 'unchanged'},
      ]);
    }
    show.dispose();
    scope.dispose();
    await db.close();
  });
  Future<void> drain(WidgetTester t) async {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await t.pump(const Duration(milliseconds: 50));
  }

  Future<void> wait(WidgetTester t, Finder f) async {
    for (var i = 0; i < 100 && f.evaluate().isEmpty; i++) {
      await drain(t);
    }
    expect(f, findsOneWidget);
    expect(t.takeException(), isNull);
  }

  Future<void> ready(WidgetTester t) async {
    for (var i = 0; i < 100; i++) {
      await drain(t);
      if (find.byType(LinearProgressIndicator).evaluate().isEmpty) break;
    }
    expect(find.byType(LinearProgressIndicator), findsNothing);
  }

  Future<void> mount(WidgetTester t, {bool narrow = false}) async {
    if (narrow) {
      await t.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => t.binding.setSurfaceSize(null));
    }
    addTearDown(() => t.pumpWidget(const SizedBox()));
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: scope,
        child: MaterialApp(
          locale: narrow ? const Locale('ar') : const Locale('en'),
          supportedLocales: const [Locale('en'), Locale('ar')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: Scaffold(
            body: MediaQuery(
              data: MediaQueryData(
                textScaler: TextScaler.linear(narrow ? 2 : 1),
              ),
              child: Directionality(
                textDirection: narrow ? TextDirection.rtl : TextDirection.ltr,
                child: ValueListenableBuilder<bool>(
                  valueListenable: show,
                  builder:
                      (_, value, __) =>
                          value
                              ? const LocalPrintReviewScreen()
                              : const SizedBox(),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await ready(t);
  }

  Future<void> tap(WidgetTester t, Finder f) async {
    if (f.evaluate().isEmpty) {
      await t.scrollUntilVisible(
        f,
        200,
        scrollable: find.byType(Scrollable).first,
      );
    }
    await t.ensureVisible(f);
    await t.pump();
    await t.tap(f);
    await drain(t);
  }

  testWidgets(
    'no output on load; explicit initial attempt freezes kitchen route',
    (t) async {
      await mount(t);
      expect(output, isEmpty);
      await tap(t, find.byKey(const Key('print-job-fake-job-null')));
      expect(find.textContaining('Fake soup x2'), findsOneWidget);
      await tap(t, find.byKey(const Key('print-attempt-confirm')));
      await ready(t);
      expect(output.length, 1);
      expect(output.single.destination, 'fake-kitchen');
      expect(
        (await t.runAsync(() => queue.review(actorId: 1)))!.single['status'],
        'submitted_not_confirmed',
      );
    },
  );
  testWidgets(
    'uncertain output stays blocked; explicit reason and acknowledgment before reprint',
    (t) async {
      failOutput = true;
      await mount(t);
      await tap(t, find.byKey(const Key('print-job-fake-job-null')));
      await tap(t, find.byKey(const Key('print-attempt-confirm')));
      await ready(t);
      expect(find.byKey(const Key('print-review-error')), findsOneWidget);
      expect(output.length, 1);
      await tap(t, find.byKey(const Key('print-review-refresh')));
      await ready(t);
      final rows = (await t.runAsync(() => queue.review(actorId: 1)))!;
      expect(rows.single['status'], 'unknown');
      await tap(
        t,
        find.byKey(Key('print-job-fake-job-${rows.single['attempt_id']}')),
      );
      expect(
        t
            .widget<FilledButton>(
              find.byKey(const Key('print-attempt-confirm')),
            )
            .onPressed,
        isNull,
      );
      await t.enterText(
        find.byKey(const Key('print-reprint-reason')),
        'Checked the physical output',
      );
      await tap(t, find.byKey(const Key('print-reprint-ack')));
      failOutput = false;
      await tap(t, find.byKey(const Key('print-attempt-confirm')));
      await ready(t);
      expect(output.length, 2);
      expect((await t.runAsync(() => queue.review(actorId: 1)))!.length, 2);
    },
  );
  testWidgets(
    'session change redacts original output dialog and prevents attempt',
    (t) async {
      await mount(t);
      await tap(t, find.byKey(const Key('print-job-fake-job-null')));
      scope.read(currentUserProvider.notifier).state = cashier;
      await t.pump();
      expect(find.textContaining('Fake soup x2'), findsNothing);
      expect(
        t
            .widget<FilledButton>(
              find.byKey(const Key('print-attempt-confirm')),
            )
            .onPressed,
        isNull,
      );
      await tap(t, find.text('Cancel'));
      expect(output, isEmpty);
    },
  );
  testWidgets(
    'catalog selection cancel does not mutate routes; confirm changes only selected role',
    (t) async {
      await mount(t);
      final dropdown = find.byWidgetPredicate(
        (w) =>
            w is DropdownButtonFormField<String> &&
            (w.key as ValueKey).value.toString().startsWith(
              'print-route-cashier-',
            ),
      );
      await tap(t, dropdown);
      await t.pump(const Duration(milliseconds: 300));
      await t.tap(find.text('fake-kitchen').last);
      await drain(t);
      await tap(t, find.text('Cancel'));
      await ready(t);
      expect(
        t.widget<DropdownButtonFormField<String>>(dropdown).initialValue,
        'fake-cashier',
      );
      expect(
        (await t.runAsync(() => queue.latestRoutes(actorId: 1)))![LocalPrintRole
            .cashier],
        'fake-cashier',
      );
      await tap(t, dropdown);
      await t.pump(const Duration(milliseconds: 300));
      await t.tap(find.text('fake-kitchen').last);
      await drain(t);
      await tap(t, find.byKey(const Key('print-route-confirm')));
      await ready(t);
      final routes = (await t.runAsync(() => queue.latestRoutes(actorId: 1)))!;
      expect(routes[LocalPrintRole.cashier], 'fake-kitchen');
      expect(routes[LocalPrintRole.kitchen], 'fake-kitchen');
      expect(output, isEmpty);
    },
  );
  testWidgets('later jobs reachable by bounded next page', (t) async {
    await t.runAsync(() async {
      for (var i = 0; i < 26; i++) {
        await queue.enqueue(
          actorId: 1,
          jobId: 'before-${i.toString().padLeft(2, '0')}',
          role: LocalPrintRole.kitchen,
          payload: 'Fake',
        );
      }
    });
    await mount(t);
    expect(find.byKey(const Key('print-job-fake-job-null')), findsNothing);
    await tap(t, find.byKey(const Key('print-review-next')));
    await ready(t);
    await wait(t, find.byKey(const Key('print-job-fake-job-null')));
    expect(output, isEmpty);
  });
  testWidgets('removing screen closes sensitive dialog without output', (
    t,
  ) async {
    await mount(t);
    await tap(t, find.byKey(const Key('print-job-fake-job-null')));
    expect(find.textContaining('Fake soup x2'), findsOneWidget);
    show.value = false;
    await t.pump();
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(find.byType(AlertDialog), findsNothing);
    expect(output, isEmpty);
    expect(t.takeException(), isNull);
  });
  testWidgets(
    'adapter retirement after reservation keeps unknown without emission',
    (t) async {
      await mount(t);
      await tap(t, find.byKey(const Key('print-job-fake-job-null')));
      retireOutput = true;
      authChecks = 0;
      await tap(t, find.byKey(const Key('print-attempt-confirm')));
      await ready(t);
      expect(output, isEmpty);
      expect(
        (await t.runAsync(() => queue.review(actorId: 1)))!.single['status'],
        'unknown',
      );
      expect(find.byKey(const Key('print-review-error')), findsOneWidget);
    },
  );
  testWidgets(
    'unavailable output and unauthorized staff never enable emission',
    (t) async {
      scope.read(_available.notifier).state = false;
      await mount(t);
      expect(
        find.textContaining('Hardware adapter unavailable'),
        findsOneWidget,
      );
      expect(
        t
            .widget<FilledButton>(
              find.byKey(const Key('print-job-fake-job-null')),
            )
            .onPressed,
        isNull,
      );
      scope.read(currentUserProvider.notifier).state = cashier;
      await t.pump();
      expect(find.text('Owner or manager required.'), findsOneWidget);
      expect(find.byKey(const Key('print-job-fake-job-null')), findsNothing);
      expect(output, isEmpty);
    },
  );
  testWidgets(
    'repeated confirmation callback consumes one attempt and preserves screen',
    (t) async {
      await mount(t);
      await tap(t, find.byKey(const Key('print-job-fake-job-null')));
      final confirm =
          t
              .widget<FilledButton>(
                find.byKey(const Key('print-attempt-confirm')),
              )
              .onPressed!;
      confirm();
      confirm();
      await ready(t);
      expect(output.length, 1);
      expect(find.byType(LocalPrintReviewScreen), findsOneWidget);
      expect((await t.runAsync(() => queue.review(actorId: 1)))!.length, 1);
    },
  );
  testWidgets(
    'route write failure remains visible and saved selection is restored',
    (t) async {
      await mount(t);
      await t.runAsync(
        () => db.execute(
          "CREATE TRIGGER fake_route_failure BEFORE INSERT ON ${LocalPrintQueue.routes} BEGIN SELECT RAISE(ABORT,'Fake failed save'); END",
        ),
      );
      final dropdown = find.byWidgetPredicate(
        (w) =>
            w is DropdownButtonFormField<String> &&
            (w.key as ValueKey).value.toString().startsWith(
              'print-route-cashier-',
            ),
      );
      await tap(t, dropdown);
      await t.pump(const Duration(milliseconds: 300));
      await t.tap(find.text('fake-kitchen').last);
      await drain(t);
      await tap(t, find.byKey(const Key('print-route-confirm')));
      await ready(t);
      for (var i = 0; i < 10; i++) {
        await drain(t);
      }
      expect(
        find.text('Route was not saved. Refresh to review.'),
        findsOneWidget,
      );
      expect(
        t.widget<DropdownButtonFormField<String>>(dropdown).initialValue,
        'fake-cashier',
      );
      expect(
        (await t.runAsync(() => queue.latestRoutes(actorId: 1)))![LocalPrintRole
            .cashier],
        'fake-cashier',
      );
      expect(output, isEmpty);
    },
  );
  testWidgets(
    'board-only cancellation retains route; confirmation disables future route without altering old job',
    (t) async {
      await mount(t);
      await tap(t, find.byKey(const Key('print-kitchen-disable')));
      await tap(t, find.text('Cancel'));
      await ready(t);
      expect(
        (await t.runAsync(() => queue.latestRoutes(actorId: 1)))![LocalPrintRole
            .kitchen],
        'fake-kitchen',
      );
      await tap(t, find.byKey(const Key('print-kitchen-disable')));
      expect(
        find.textContaining('Board only for future tickets'),
        findsOneWidget,
      );
      await tap(t, find.byKey(const Key('print-route-confirm')));
      await ready(t);
      expect(
        (await t.runAsync(
          () => queue.latestRoutes(actorId: 1),
        ))!.containsKey(LocalPrintRole.kitchen),
        isFalse,
      );
      final old = (await t.runAsync(() => queue.review(actorId: 1)))!.single;
      expect(old['destination'], 'fake-kitchen');
      expect(old['status'], 'queued');
      expect(output, isEmpty);
    },
  );
  testWidgets('narrow RTL large text remains usable and cancel is inert', (
    t,
  ) async {
    await mount(t, narrow: true);
    await tap(t, find.byKey(const Key('print-job-fake-job-null')));
    expect(t.takeException(), isNull);
    await tap(t, find.text('إلغاء'));
    expect(output, isEmpty);
    expect(t.takeException(), isNull);
  });
}
