import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/restaurant_floor_service.dart';
import 'package:cave_restaurants/features/restaurant/table_visit_dialog.dart';

class _LostReply extends RestaurantFloorService {
  _LostReply(super.db);
  bool lose = true;
  @override
  Future<void> mark({
    required int actorId,
    required String table,
    required String operationId,
    required int expectedRevision,
    required TableVisitKind kind,
    int partySize = 0,
    String guest = '',
    String note = '',
    DateTime? reservedFor,
  }) async {
    await super.mark(
      actorId: actorId,
      table: table,
      operationId: operationId,
      expectedRevision: expectedRevision,
      kind: kind,
      partySize: partySize,
      guest: guest,
      note: note,
      reservedFor: reservedFor,
    );
    if (lose) {
      lose = false;
      throw StateError('Fictional response lost after commit');
    }
  }
}

void main() {
  late Directory root;
  late Database db;
  late RestaurantFloorService store;
  late ProviderContainer scope;
  const actor = UserSession(
    id: 1,
    username: 'owner',
    displayName: 'Demo owner',
    role: 'owner',
  );
  bool? opened;
  Future<TableVisit> state() async =>
      (await store.read(actorId: 1, tables: ['A']))['A']!;
  setUp(() async {
    sqfliteFfiInit();
    root = await Directory.systemTemp.createTemp(
      'table-visit-dialog-fictional-',
    );
    db = await databaseFactoryFfi.openDatabase('${root.path}/db');
    await db.execute(
      'CREATE TABLE users(id INTEGER PRIMARY KEY,role TEXT,is_active INTEGER)',
    );
    await db.insert('users', {'id': 1, 'role': 'owner', 'is_active': 1});
    await db.execute(
      'CREATE TABLE app_settings(key TEXT PRIMARY KEY,value TEXT NOT NULL)',
    );
    await db.insert('app_settings', {
      'key': 'restaurant_local_tables',
      'value': '["A"]',
    });
    await db.execute(
      'CREATE TABLE table_tabs(table_name TEXT PRIMARY KEY,items TEXT NOT NULL)',
    );
    store = RestaurantFloorService(db);
    scope = ProviderContainer();
    scope.read(currentUserProvider.notifier).state = actor;
    opened = null;
  });
  tearDown(() async {
    scope.dispose();
    await db.close();
    await root.delete(recursive: true);
  });
  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 30; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await t.pump(const Duration(milliseconds: 20));
    }
    expect(t.takeException(), isNull);
  }

  Future<void> mount(
    WidgetTester t, {
    bool bill = false,
    TableVisit visit = const TableVisit(),
    RestaurantFloorService? gateway,
    bool ar = false,
    int seats = 4,
  }) async {
    t.view.physicalSize = const Size(1000, 1000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(() async {
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
    });
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: scope,
        child: MaterialApp(
          locale: Locale(ar ? 'ar' : 'en'),
          supportedLocales: const [Locale('en'), Locale('ar')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: Scaffold(
            body: Builder(
              builder:
                  (context) => TextButton(
                    onPressed: () async {
                      opened = await showDialog<bool>(
                        context: context,
                        builder:
                            (_) => TableVisitDialog(
                              actor: actor,
                              table: 'A',
                              visit: visit,
                              store: gateway ?? store,
                              arabic: ar,
                              hasBill: bill,
                              capacity: seats,
                            ),
                      );
                    },
                    child: const Text('Review'),
                  ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('Review'));
    await t.pumpAndSettle();
  }

  testWidgets(
    'seat and open bill persists guests once and returns navigation intent without creating a bill',
    (t) async {
      await mount(t);
      await t.tap(find.text('Guests seated'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField).first, '3');
      await t.tap(find.text('Seat and open bill'));
      await settle(t);
      expect(find.byType(TableVisitDialog), findsNothing);
      expect(opened, isTrue);
      expect((await t.runAsync(state))!.partySize, 3);
      expect((await t.runAsync(state))!.kind, TableVisitKind.seated);
      expect(await t.runAsync(() => db.query('table_tabs')), isEmpty);
      expect(
        await t.runAsync(() => db.query(RestaurantFloorService.events)),
        hasLength(1),
      );
    },
  );
  testWidgets(
    'uncertain reply locks exact intent and retries the same committed operation',
    (t) async {
      await mount(t, gateway: _LostReply(db));
      await t.tap(find.text('Guests seated'));
      await t.pumpAndSettle();
      await t.tap(find.text('Seat and open bill'));
      await settle(t);
      expect(find.byType(TableVisitDialog), findsOneWidget);
      expect(
        t.widget<TextField>(find.byType(TextField).first).enabled,
        isFalse,
      );
      expect(
        await t.runAsync(() => db.query(RestaurantFloorService.events)),
        hasLength(1),
      );
      await t.tap(find.text('Seat and open bill'));
      await settle(t);
      expect(opened, isTrue);
      expect(find.byType(TableVisitDialog), findsNothing);
      expect(
        await t.runAsync(() => db.query(RestaurantFloorService.events)),
        hasLength(1),
      );
    },
  );
  testWidgets('stale open sheet cannot overwrite a newer reservation', (
    t,
  ) async {
    await mount(t);
    await t.runAsync(
      () => store.mark(
        actorId: 1,
        table: 'A',
        operationId: 'new-reservation',
        expectedRevision: 0,
        kind: TableVisitKind.reserved,
        partySize: 2,
        guest: 'Sarah',
        reservedFor: DateTime.utc(2026, 11, 21, 18),
      ),
    );
    await t.tap(find.text('Save'));
    await settle(t);
    expect(
      find.textContaining('Could not confirm the change.'),
      findsOneWidget,
    );
    expect((await t.runAsync(state))!.kind, TableVisitKind.reserved);
    expect((await t.runAsync(state))!.guest, 'Sarah');
    expect(
      await t.runAsync(() => db.query(RestaurantFloorService.events)),
      hasLength(1),
    );
  });
  testWidgets(
    'capacity validation and open-bill availability guard remain visible',
    (t) async {
      await mount(t, bill: true, seats: 2);
      final available = t.widget<ChoiceChip>(
        find.widgetWithText(ChoiceChip, 'Available'),
      );
      expect(available.onSelected, isNull);
      await t.enterText(find.byType(TextField).first, '3');
      await t.tap(find.text('Seat and open bill'));
      await settle(t);
      expect(find.textContaining('Enter a guest count'), findsOneWidget);
      expect(
        await t.runAsync(
          () => db.rawQuery(
            "SELECT name FROM sqlite_master WHERE name='${RestaurantFloorService.events}'",
          ),
        ),
        isEmpty,
      );
    },
  );
  testWidgets('Arabic guest input saves a real seated visit', (t) async {
    await mount(t, ar: true);
    await t.tap(find.text('ضيوف جالسون'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).first, '٢');
    await t.tap(find.text('تسجيل الجلوس وفتح الفاتورة'));
    await settle(t);
    expect(opened, isTrue);
    expect((await t.runAsync(state))!.partySize, 2);
  });
  testWidgets(
    'staff replacement redacts guest details and removes all mutation actions in Arabic',
    (t) async {
      await mount(
        t,
        ar: true,
        visit: const TableVisit(
          kind: TableVisitKind.seated,
          partySize: 2,
          guest: 'اسم خاص',
        ),
      );
      expect(find.text('اسم خاص'), findsOneWidget);
      scope.read(currentUserProvider.notifier).state = const UserSession(
        id: 2,
        username: 'other',
        displayName: 'Other',
        role: 'owner',
      );
      await t.pumpAndSettle();
      expect(find.text('تغيّرت الجلسة'), findsOneWidget);
      expect(find.text('اسم خاص'), findsNothing);
      expect(find.text('حفظ'), findsNothing);
      expect(find.text('تسجيل الجلوس وفتح الفاتورة'), findsNothing);
    },
  );
}
