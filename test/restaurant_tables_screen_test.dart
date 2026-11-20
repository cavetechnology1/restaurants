import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/app/desktop_workspace.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/local_kitchen_fulfillment.dart';
import 'package:cave_restaurants/core/services/local_kitchen_ticket.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/restaurant_table_status.dart';
import 'package:cave_restaurants/core/services/table_tab_service.dart';
import 'package:cave_restaurants/features/restaurant/tables_screen.dart';
import 'package:cave_restaurants/features/restaurant/table_floor_plan.dart';
import 'package:cave_restaurants/core/services/restaurant_floor_plan.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  int calls = 0;
  @override
  Future<String?> getApplicationSupportPath() async {
    calls++;
    return path;
  }
}

class _Offline extends CloudSyncService {
  @override
  Future<bool> isSyncEnabled() async => false;
}

class _NoNetwork extends HttpOverrides {
  int calls = 0;
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    calls++;
    throw StateError('No QA network');
  }
}

void main() {
  late Directory root;
  late PathProviderPlatform oldPaths;
  late _Paths paths;
  late _NoNetwork network;
  HttpOverrides? oldNetwork;
  late Database db;
  late ProviderContainer scope;
  late int actor;
  late LocalKitchenFulfillmentStore bills;
  late LocalKitchenTicketStore tickets;
  late String ticketId;
  var prints = 0;
  late Map<String, Object?> economic;
  const table = 'QA table A';
  Future<Map<String, Object?>> snapshot() async => {
    for (final name in [
      'orders',
      'order_items',
      'order_tenders',
      'products',
      'table_tabs',
    ])
      name: await db.query(name),
  };
  Future<void> step(WidgetTester t) async {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await t.pump(const Duration(milliseconds: 50));
  }

  Future<void> until(WidgetTester t, bool Function() condition) async {
    for (var i = 0; i < 160 && !condition(); i++) {
      await step(t);
    }
    expect(condition(), isTrue);
    expect(t.takeException(), isNull);
  }

  Future<void> tapText(WidgetTester t, String text) async {
    final f = find.text(text);
    await until(t, () => f.evaluate().isNotEmpty);
    await t.ensureVisible(f.first);
    await step(t);
    // The floor canvas has its own horizontal scroll view. Move the outer
    // vertical list too when its descendant is built but still below viewport.
    for (var i = 0; i < 20 && f.hitTestable().evaluate().isEmpty; i++) {
      final outer = find.byType(ListView);
      if (find.byType(AlertDialog).evaluate().isNotEmpty ||
          outer.evaluate().isEmpty) {
        break;
      }
      await t.drag(outer.first, const Offset(0, -180));
      await step(t);
    }
    expect(f.hitTestable(), findsOneWidget);
    await t.tap(f.hitTestable());
    await step(t);
  }

  setUp(() async {
    // No singleton init occurs before its explicit disposable path is installed.
    expect(AppDatabase.instance.isOpen, isFalse);
    root = await Directory.systemTemp.createTemp(
      'restaurants-floor-screen-fake-',
    );
    oldPaths = PathProviderPlatform.instance;
    paths = _Paths(root.path);
    PathProviderPlatform.instance = paths;
    oldNetwork = HttpOverrides.current;
    network = _NoNetwork();
    HttpOverrides.global = network;
    prints = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('net.nfet.printing'), (
          _,
        ) async {
          prints++;
          throw StateError('No QA printer');
        });
    await AppDatabase.instance.init();
    db = AppDatabase.instance.db;
    expect(db.path, startsWith('${root.path}/'));
    expect(paths.calls, greaterThan(0));
    await PreferencesService().ensureTable();
    await RestaurantSettings.saveLocal([table]);
    actor = (await db.query('users', limit: 1)).single['id'] as int;
    final id = await db.insert('products', {
      'name': 'QA soup',
      'sku': 'qa-floor',
      'barcode': 'qa-floor',
      'sell_price': 2,
      'stock_qty': 10,
    });
    final product = ProductEntity.fromMap(
      (await db.query('products', where: 'id=?', whereArgs: [id])).single,
    );
    await TableTabService().save(table, [
      CartItem(
        product: product,
        qty: 1,
        unitPrice: 2,
        kitchenLineId: 'qa-line',
      ),
    ]);
    bills = LocalKitchenFulfillmentStore(db);
    tickets = LocalKitchenTicketStore(db);
    await bills.create(
      operationId: 'open',
      billId: 'current',
      tableLabel: table,
      actorId: actor,
    );
    final ticket = await tickets.send(
      operationId: 'send',
      actorId: actor,
      billSessionId: 'current',
      expectedRevision: 0,
      tableLabel: table,
      dispatch: [
        LocalKitchenLine(
          lineId: 'qa-line',
          productId: id,
          name: 'QA soup',
          quantityMicros: 1000000,
        ),
      ],
    );
    ticketId = ticket.ticketId;
    scope = ProviderContainer(
      overrides: [
        cloudSyncServiceProvider.overrideWithValue(_Offline()),
        restaurantPlanProvider.overrideWith((ref) async => true),
      ],
    );
    scope.read(currentUserProvider.notifier).state = UserSession(
      id: actor,
      username: 'qa',
      displayName: 'QA waiter',
      role: 'owner',
    );
    economic = await snapshot();
  });
  tearDown(() async {
    expect(network.calls, 0);
    expect(prints, 0);
    expect(db.path, startsWith('${root.path}/'));
    scope.dispose();
    await AppDatabase.instance.close();
    PathProviderPlatform.instance = oldPaths;
    HttpOverrides.global = oldNetwork;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('net.nfet.printing'),
          null,
        );
    // Retain fake fixture as QA evidence; never touch normal application storage.
  });
  Future<void> mount(WidgetTester t, {bool arabic = false}) async {
    addTearDown(() async {
      await t.pumpWidget(const SizedBox.shrink());
      await step(t);
    });
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: scope,
        child: MaterialApp(
          locale: Locale(arabic ? 'ar' : 'en'),
          supportedLocales: const [Locale('en'), Locale('ar')],
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          builder:
              (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(arabic ? 2 : 1)),
                child: child!,
              ),
          home: Scaffold(
            body: WorkspaceScope(navigate: (_) {}, child: const TablesScreen()),
          ),
        ),
      ),
    );
    await until(t, () => find.byType(ListView).evaluate().isNotEmpty);
    await t.scrollUntilVisible(
      find.byKey(const ValueKey('floor-table-QA table A')),
      250,
      scrollable:
          find
              .descendant(
                of: find.byType(ListView).first,
                matching: find.byType(Scrollable),
              )
              .first,
    );
    await until(
      t,
      () =>
          find
              .byKey(const ValueKey('floor-table-QA table A'))
              .evaluate()
              .isNotEmpty,
    );
  }

  Future<void> finish(WidgetTester t) async {
    await t.pumpWidget(const SizedBox.shrink());
    await step(t);
    expect(await t.runAsync(snapshot), economic);
    expect(t.takeException(), isNull);
  }

  testWidgets(
    'actual floor controls mark clear and refresh current kitchen states',
    (t) async {
      await mount(t);
      expect(find.textContaining('Queued 1'), findsOneWidget);
      await tapText(t, 'Service status');
      await tapText(t, 'Mark waiter attention · staff');
      await until(
        t,
        () =>
            find.byType(AlertDialog).evaluate().isEmpty &&
            find
                .textContaining('Waiter attention · staff')
                .evaluate()
                .isNotEmpty,
      );
      await tapText(t, 'Service status');
      await tapText(t, 'Clear staff-marked waiter attention');
      await until(
        t,
        () =>
            find.byType(AlertDialog).evaluate().isEmpty &&
            find.textContaining('Waiter attention · staff').evaluate().isEmpty,
      );
      await t.runAsync(
        () => tickets.transition(
          actorId: actor,
          ticketId: ticketId,
          operationId: 'prep',
          expectedVersion: 1,
          status: 'preparing',
          reason: 'QA staff',
        ),
      );
      await t.scrollUntilVisible(
        find.byIcon(Icons.refresh),
        -250,
        scrollable:
            find
                .descendant(
                  of: find.byType(ListView).first,
                  matching: find.byType(Scrollable),
                )
                .first,
      );
      await t.tap(find.byIcon(Icons.refresh));
      await step(t);
      await t.scrollUntilVisible(
        find.byKey(const ValueKey('floor-table-QA table A')),
        250,
        scrollable:
            find
                .descendant(
                  of: find.byType(ListView).first,
                  matching: find.byType(Scrollable),
                )
                .first,
      );
      await until(
        t,
        () => find.textContaining('Preparing 1').evaluate().isNotEmpty,
      );
      await t.runAsync(
        () => tickets.transition(
          actorId: actor,
          ticketId: ticketId,
          operationId: 'ready',
          expectedVersion: 2,
          status: 'ready',
          reason: 'QA staff',
        ),
      );
      await t.scrollUntilVisible(
        find.byIcon(Icons.refresh),
        -250,
        scrollable:
            find
                .descendant(
                  of: find.byType(ListView).first,
                  matching: find.byType(Scrollable),
                )
                .first,
      );
      await t.tap(find.byIcon(Icons.refresh));
      await step(t);
      await t.scrollUntilVisible(
        find.byKey(const ValueKey('floor-table-QA table A')),
        250,
        scrollable:
            find
                .descendant(
                  of: find.byType(ListView).first,
                  matching: find.byType(Scrollable),
                )
                .first,
      );
      await until(
        t,
        () => find.textContaining('Ready 1').evaluate().isNotEmpty,
      );
      expect(
        await t.runAsync(() => db.query(RestaurantTableStatusStore.signals)),
        hasLength(2),
      );
      await finish(t);
    },
  );
  testWidgets('actual stale and reused bill sheets cannot mark new session', (
    t,
  ) async {
    await mount(t);
    await tapText(t, 'Service status');
    await t.runAsync(
      () => db.transaction(
        (tx) => bills.settleInTransaction(
          tx,
          operationId: 'close',
          billId: 'current',
          actorId: actor,
          expectedCart: [],
          remaining: [],
        ),
      ),
    );
    await t.runAsync(
      () => bills.create(
        operationId: 'new',
        billId: 'next',
        tableLabel: table,
        actorId: actor,
      ),
    );
    await tapText(t, 'Mark bill requested · staff');
    await until(
      t,
      () => find.textContaining('Could not confirm').evaluate().isNotEmpty,
    );
    await tapText(t, 'Close');
    await until(t, () => find.byType(AlertDialog).evaluate().isEmpty);
    expect(find.textContaining('Queued 1'), findsNothing);
    final statuses = await t.runAsync(
      () =>
          RestaurantTableStatusStore(db).read(actorId: actor, tables: [table]),
    );
    expect(statuses![table]!.billRequested, isFalse);
    expect(statuses[table]!.billId, 'next');
    await finish(t);
  });
  testWidgets('session replacement redacts actual open status sheet', (
    t,
  ) async {
    await mount(t);
    await tapText(t, 'Service status');
    scope.read(currentUserProvider.notifier).state = UserSession(
      id: actor,
      username: 'new',
      displayName: 'Replacement',
      role: 'kitchen',
    );
    await t.pump();
    expect(find.text('Session changed'), findsOneWidget);
    expect(find.text('Mark bill requested · staff'), findsNothing);
    await tapText(t, 'Close');
    await finish(t);
  });
  testWidgets(
    'stale layout save before replacement staff rebuild cannot borrow new authority',
    (t) async {
      await mount(t);
      await tapText(t, 'Edit floor');
      final floor = t.widget<TableFloorPlan>(find.byType(TableFloorPlan));
      final before = await t.runAsync(() => db.query('app_settings'));
      scope.read(currentUserProvider.notifier).state = UserSession(
        id: actor,
        username: 'replacement',
        displayName: 'Replacement owner',
        role: 'owner',
      );
      Object? failure;
      // Deliberately invoke the captured old callback before the rebuild/pump.
      await t.runAsync(() async {
        try {
          await floor.onSaveConfiguration!(
            floor.tables,
            {...floor.positions, table: const TablePosition(.3, .4)},
            floor.tables,
            floor.positions,
          );
        } catch (error) {
          failure = error;
        }
      });
      expect(failure, isA<StateError>());
      expect(await t.runAsync(() => db.query('app_settings')), before);
      await t.pump();
      await finish(t);
    },
  );
  testWidgets('actual Arabic small floor marks bill request without overflow', (
    t,
  ) async {
    t.view.physicalSize = const Size(360, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await mount(t, arabic: true);
    await tapText(t, 'حالة الخدمة');
    await tapText(t, 'تسجيل طلب الفاتورة · موظف');
    await until(t, () => find.byType(AlertDialog).evaluate().isEmpty);
    final statuses = await t.runAsync(
      () =>
          RestaurantTableStatusStore(db).read(actorId: actor, tables: [table]),
    );
    expect(statuses![table]!.billRequested, isTrue);
    await finish(t);
  });
}
