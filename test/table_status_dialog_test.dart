import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/local_kitchen_fulfillment.dart';
import 'package:cave_restaurants/core/services/restaurant_table_status.dart';
import 'package:cave_restaurants/features/restaurant/table_status_dialog.dart';

class GateStore extends RestaurantTableStatusStore {
  GateStore(super.db, {super.authorize});
  Completer<void>? gate;
  bool failOnce = false;
  final keys = <String>[];
  @override
  Future<void> mark({
    required int actorId,
    required String tableLabel,
    required String expectedBillId,
    required String operationId,
    required String kind,
    required bool enabled,
    required int expectedRevision,
  }) async {
    keys.add(operationId);
    await gate?.future;
    if (failOnce) {
      failOnce = false;
      throw StateError('fake lost response');
    }
    return super.mark(
      actorId: actorId,
      tableLabel: tableLabel,
      expectedBillId: expectedBillId,
      operationId: operationId,
      kind: kind,
      enabled: enabled,
      expectedRevision: expectedRevision,
    );
  }
}

void main() {
  const actor = UserSession(
    id: 1,
    username: 'waiter',
    displayName: 'Waiter',
    role: 'waiter',
  );
  late Database db;
  late ProviderContainer scope;
  late GateStore store;
  var alive = true;
  Future<void> drain(WidgetTester t, bool Function() ready) async {
    for (var i = 0; i < 120 && !ready(); i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await t.pump(const Duration(milliseconds: 50));
    }
    expect(ready(), true);
  }

  Future<int> count(WidgetTester t) async =>
      await t.runAsync(() async {
        final exists = await db.rawQuery(
          "SELECT name FROM sqlite_master WHERE name=?",
          [RestaurantTableStatusStore.signals],
        );
        return exists.isEmpty
            ? 0
            : (await db.query(RestaurantTableStatusStore.signals)).length;
      }) ??
      -1;
  Future<void> mount(
    WidgetTester t, {
    RestaurantTableStatus status = const RestaurantTableStatus(
      billId: 'current',
    ),
    bool arabic = false,
  }) async {
    alive = true;
    scope = ProviderContainer();
    scope.read(currentUserProvider.notifier).state = actor;
    await t.runAsync(() async {
      sqfliteFfiInit();
      db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      await db.execute(
        'CREATE TABLE users(id INTEGER PRIMARY KEY,role TEXT,is_active INTEGER)',
      );
      await db.execute("INSERT INTO users VALUES(1,'waiter',1)");
      await db.execute('CREATE TABLE economic(value TEXT)');
      await db.execute("INSERT INTO economic VALUES('unchanged')");
      for (final a in ['INSERT', 'UPDATE', 'DELETE']) {
        await db.execute(
          "CREATE TRIGGER econ_$a BEFORE $a ON economic BEGIN SELECT RAISE(ABORT,'economic mutation'); END",
        );
      }
      await LocalKitchenFulfillmentStore(db).create(
        operationId: 'create',
        billId: 'current',
        tableLabel: 'T1',
        actorId: 1,
      );
    });
    store = GateStore(
      db,
      authorize:
          () => alive && identical(actor, scope.read(currentUserProvider)),
    );
    if (arabic) {
      t.view.physicalSize = const Size(360, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
    }
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: scope,
        child: MaterialApp(
          locale: Locale(arabic ? 'ar' : 'en'),
          supportedLocales: const [Locale('ar'), Locale('en')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          builder:
              (c, w) => MediaQuery(
                data: MediaQuery.of(
                  c,
                ).copyWith(textScaler: TextScaler.linear(arabic ? 2 : 1)),
                child: w!,
              ),
          home: Scaffold(
            body: Builder(
              builder:
                  (context) => TextButton(
                    onPressed:
                        () => showDialog(
                          context: context,
                          builder:
                              (_) => TableStatusDialog(
                                actor: actor,
                                table: 'T1',
                                status: status,
                                store: store,
                                arabic: arabic,
                              ),
                        ),
                    child: const Text('Open'),
                  ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('Open'));
    await t.pumpAndSettle();
    addTearDown(() async {
      alive = false;
      await t.pumpWidget(const SizedBox.shrink());
      await t.runAsync(() async {
        expect((await db.query('economic')).single['value'], 'unchanged');
        await db.close();
      });
      scope.dispose();
    });
  }

  Finder waiter() => find.text('Mark waiter attention · staff');
  testWidgets(
    'close is inert; duplicate action commits one original operation',
    (t) async {
      await mount(t);
      await t.tap(find.text('Close'));
      await t.pumpAndSettle();
      expect(store.keys, isEmpty);
      expect(await count(t), 0);
      await t.tap(find.text('Open'));
      await t.pumpAndSettle();
      store.gate = Completer<void>();
      await t.tap(waiter());
      await t.tap(waiter());
      await t.pump();
      expect(store.keys, hasLength(1));
      store.gate!.complete();
      await drain(t, () => find.byType(TableStatusDialog).evaluate().isEmpty);
      expect(await count(t), 1);
    },
  );
  testWidgets('failed response retries same key and locks different action', (
    t,
  ) async {
    await mount(t);
    store.failOnce = true;
    await t.tap(waiter());
    await drain(
      t,
      () => find.textContaining('Could not confirm').evaluate().isNotEmpty,
    );
    final bill = t.widget<OutlinedButton>(
      find.ancestor(
        of: find.text('Mark bill requested · staff'),
        matching: find.byType(OutlinedButton),
      ),
    );
    expect(bill.onPressed, isNull);
    await t.tap(waiter());
    await drain(t, () => find.byType(TableStatusDialog).evaluate().isEmpty);
    expect(store.keys, hasLength(2));
    expect(store.keys.toSet(), hasLength(1));
    expect(await count(t), 1);
  });
  testWidgets('session replacement redacts and pending mark rolls back', (
    t,
  ) async {
    await mount(t);
    store.gate = Completer<void>();
    await t.tap(waiter());
    await t.pump();
    scope.read(currentUserProvider.notifier).state = const UserSession(
      id: 1,
      username: 'waiter',
      displayName: 'Other session',
      role: 'waiter',
    );
    await t.pump();
    expect(find.textContaining('Table T1'), findsNothing);
    expect(find.text('Session changed'), findsOneWidget);
    store.gate!.complete();
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 60)),
    );
    await t.pump();
    expect(await count(t), 0);
  });
  testWidgets(
    'page removal retires pending write and cannot pop another route',
    (t) async {
      await mount(t);
      store.gate = Completer<void>();
      await t.tap(waiter());
      await t.pump();
      alive = false;
      await t.pumpWidget(const MaterialApp(home: Text('New page')));
      store.gate!.complete();
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await t.pump();
      expect(find.text('New page'), findsOneWidget);
      expect(await count(t), 0);
    },
  );
  testWidgets('stale revision cannot overwrite newer staff mark', (t) async {
    await mount(t);
    await t.runAsync(
      () => store.mark(
        actorId: 1,
        tableLabel: 'T1',
        expectedBillId: 'current',
        operationId: 'other',
        kind: 'waiter',
        enabled: true,
        expectedRevision: 0,
      ),
    );
    await t.tap(waiter());
    await drain(
      t,
      () => find.textContaining('Could not confirm').evaluate().isNotEmpty,
    );
    expect(await count(t), 1);
  });
  testWidgets('reused table with different current bill rejects old dialog', (
    t,
  ) async {
    await mount(
      t,
      status: const RestaurantTableStatus(billId: 'old-closed-bill'),
    );
    await t.tap(waiter());
    await drain(
      t,
      () => find.textContaining('Could not confirm').evaluate().isNotEmpty,
    );
    expect(await count(t), 0);
  });
  testWidgets(
    'Arabic 360px 2x permits explicit bill request without overflow',
    (t) async {
      await mount(t, arabic: true);
      final request = find.text('تسجيل طلب الفاتورة · موظف');
      await t.ensureVisible(request);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      await t.tap(request);
      await drain(t, () => find.byType(TableStatusDialog).evaluate().isEmpty);
      expect(await count(t), 1);
      expect(t.takeException(), isNull);
    },
  );
}
