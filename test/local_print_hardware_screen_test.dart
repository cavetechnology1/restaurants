import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:printing/printing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/exact_local_printer.dart';
import 'package:cave_restaurants/core/services/local_print_queue.dart';
import 'package:cave_restaurants/features/restaurant/local_print_hardware_screen.dart';
import 'package:cave_restaurants/features/restaurant/local_print_review_screen.dart';

void main() {
  late Database db;
  late ProviderContainer scope;
  var discoveries = 0, outputs = 0;
  Completer<List<Printer>>? pending;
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
  const devices = [Printer(url: 'exact-os-queue', name: 'QA Kitchen')];
  setUp(() async {
    sqfliteFfiInit();
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await db.execute(
      'CREATE TABLE users(id INTEGER PRIMARY KEY,role TEXT,is_active INTEGER)',
    );
    await db.rawInsert("INSERT INTO users VALUES(1,'owner',1),(2,'cashier',1)");
    await db.execute(
      'CREATE TABLE preferences(key TEXT PRIMARY KEY,value TEXT)',
    );
    await db.rawInsert(
      "INSERT INTO preferences VALUES('preferred_printer_name','old-receipt')",
    );
    discoveries = 0;
    outputs = 0;
    pending = null;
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
                  canListPrinters: true,
                  directPrint: true,
                ),
            discover: () async {
              discoveries++;
              return pending == null ? devices : await pending!.future;
            },
            output: (p, d) async {
              outputs++;
              return true;
            },
          ),
        ),
      ],
    );
    scope.read(currentUserProvider.notifier).state = owner;
  });
  tearDown(() async {
    scope.dispose();
    await db.close();
  });
  Future<void> settle(WidgetTester t) async {
    await t.pump();
    for (var i = 0; i < 160; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await t.pump();
      if (find.byType(LinearProgressIndicator).evaluate().isEmpty) {
        await t.pumpAndSettle();
        return;
      }
    }
    fail('Print settings did not reach an idle observable state');
  }

  Future<void> mount(WidgetTester t, {bool arabic = false}) async {
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: scope,
        child: MaterialApp(
          locale: Locale(arabic ? 'ar' : 'en'),
          supportedLocales: const [Locale('en'), Locale('ar')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          builder:
              (c, child) => MediaQuery(
                data: MediaQuery.of(
                  c,
                ).copyWith(textScaler: TextScaler.linear(arabic ? 2 : 1)),
                child: child!,
              ),
          home: const Scaffold(body: LocalPrintHardwareScreen()),
        ),
      ),
    );
    await settle(t);
  }

  Future<void> finish(WidgetTester t) async {
    await t.pumpWidget(const SizedBox.shrink());
    await settle(t);
    expect(outputs, 0);
    await t.runAsync(() async {
      expect((await db.query('preferences')).single['value'], 'old-receipt');
    });
  }

  testWidgets(
    'mount and audit refresh do not discover; explicit discovery stays route scoped',
    (t) async {
      await mount(t);
      expect(discoveries, 0);
      await t.tap(find.byKey(const Key('print-review-refresh')));
      await settle(t);
      expect(discoveries, 0);
      await t.tap(find.byKey(const Key('local-print-discover')));
      await settle(t);
      expect(discoveries, 1);
      expect(scope.read(localPrintOutputProvider), isNull);
      expect(scope.read(localPrintCatalogProvider), isEmpty);
      await finish(t);
    },
  );
  testWidgets(
    'double discovery is single flight and actor change retires late capability',
    (t) async {
      pending = Completer<List<Printer>>();
      await mount(t);
      await t.tap(find.byKey(const Key('local-print-discover')));
      await t.pump();
      await t.tap(find.byKey(const Key('local-print-discover')));
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      for (var i = 0; i < 15 && discoveries == 0; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await t.pump();
      }
      expect(discoveries, 1);
      scope.read(currentUserProvider.notifier).state = cashier;
      await t.pump();
      pending!.complete(devices);
      await settle(t);
      expect(discoveries, 1);
      expect(find.text('Owner or manager required.'), findsOneWidget);
      scope.read(currentUserProvider.notifier).state = owner;
      await settle(t);
      expect(
        find.textContaining('Hardware adapter unavailable'),
        findsOneWidget,
      );
      await finish(t);
    },
  );
  testWidgets('discovery failure fails closed and explicit retry recovers', (
    t,
  ) async {
    pending = Completer<List<Printer>>();
    await mount(t);
    await t.tap(find.byKey(const Key('local-print-discover')));
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    for (var i = 0; i < 160 && discoveries == 0; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await t.pump();
    }
    expect(discoveries, 1);
    pending!.completeError(StateError('fake unavailable'));
    await settle(t);
    expect(
      find.byKey(const Key('local-print-discovery-error')),
      findsOneWidget,
    );
    pending = null;
    await t.tap(find.byKey(const Key('local-print-discover')));
    await settle(t);
    expect(discoveries, 2);
    expect(find.byKey(const Key('local-print-discovery-error')), findsNothing);
    await finish(t);
  });
  testWidgets('cashier cannot discover and narrow Arabic remains usable', (
    t,
  ) async {
    scope.read(currentUserProvider.notifier).state = cashier;
    await mount(t);
    expect(find.byKey(const Key('local-print-discover')), findsNothing);
    expect(discoveries, 0);
    scope.read(currentUserProvider.notifier).state = owner;
    t.view.physicalSize = const Size(360, 640);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await mount(t, arabic: true);
    expect(t.takeException(), isNull);
    await t.ensureVisible(find.byKey(const Key('local-print-discover')));
    await t.pump();
    await t.tap(find.byKey(const Key('local-print-discover')));
    await settle(t);
    expect(discoveries, 1);
    expect(t.takeException(), isNull);
    await finish(t);
  });
}
