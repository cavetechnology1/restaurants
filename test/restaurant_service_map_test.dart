import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/local_print_queue.dart';
import 'package:cave_restaurants/features/restaurant/restaurant_service_map.dart';

void main() {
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
  test(
    'local status read has no DDL and distinguishes unset, disabled, configured, corruption',
    () async {
      sqfliteFfiInit();
      final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      try {
        await db.execute(
          'CREATE TABLE users(id INTEGER PRIMARY KEY,role TEXT,is_active INTEGER)',
        );
        await db.rawInsert(
          "INSERT INTO users VALUES(1,'owner',1),(2,'cashier',1)",
        );
        final schema = await db.rawQuery('SELECT * FROM sqlite_master');
        final empty = await readRestaurantServiceSnapshot(db, 1);
        expect(empty.routes, isEmpty);
        expect(empty.ingredientRequested, isNull);
        expect(await db.rawQuery('SELECT * FROM sqlite_master'), schema);
        await expectLater(
          readRestaurantServiceSnapshot(db, 2),
          throwsStateError,
        );
        await db.execute(
          'CREATE TABLE ${LocalPrintQueue.routes}(revision INTEGER PRIMARY KEY,role TEXT,destination TEXT,enabled INTEGER)',
        );
        await db.rawInsert(
          "INSERT INTO ${LocalPrintQueue.routes} VALUES(1,'kitchen','old',1),(2,'kitchen','',0),(3,'cashier','exact-queue',1)",
        );
        await db.execute('CREATE TABLE app_settings(key TEXT,value TEXT)');
        await db.rawInsert(
          "INSERT INTO app_settings VALUES('ingredient_checkout_requested_v1','1')",
        );
        final before = await db.query(LocalPrintQueue.routes);
        final state = await readRestaurantServiceSnapshot(db, 1);
        expect(state.routes.containsKey(LocalPrintRole.kitchen), isTrue);
        expect(state.routes[LocalPrintRole.kitchen], isNull);
        expect(state.routes[LocalPrintRole.cashier], 'exact-queue');
        expect(state.ingredientRequested, isTrue);
        expect(await db.query(LocalPrintQueue.routes), before);
        await db.update('app_settings', {'value': 'bad'});
        await expectLater(
          readRestaurantServiceSnapshot(db, 1),
          throwsStateError,
        );
      } finally {
        await db.close();
      }
    },
  );
  late ProviderContainer scope;
  var reads = 0;
  var fail = false;
  Completer<RestaurantServiceSnapshot>? pending;
  const data = RestaurantServiceSnapshot({
    LocalPrintRole.kitchen: 'os-queue-7',
  }, true);
  setUp(() {
    reads = 0;
    fail = false;
    pending = null;
    scope = ProviderContainer(
      overrides: [
        restaurantServiceSnapshotLoaderProvider.overrideWithValue((
          actor,
        ) async {
          reads++;
          if (fail) throw StateError('fake read failure');
          return pending == null ? data : await pending!.future;
        }),
        restaurantChefWindowSupportedProvider.overrideWithValue(true),
        restaurantServiceIngredientCapabilityProvider.overrideWithValue(false),
      ],
    );
    scope.read(currentUserProvider.notifier).state = owner;
  });
  tearDown(() => scope.dispose());
  Future<void> mount(
    WidgetTester t, {
    bool arabic = false,
    void Function(RouteSettings)? navigation,
  }) async {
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
          onGenerateRoute: (settings) {
            navigation?.call(settings);
            return MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Text('destination')),
            );
          },
          home: const Scaffold(
            body: SingleChildScrollView(child: RestaurantServiceMap()),
          ),
        ),
      ),
    );
    await t.pump();
    if (pending == null) await t.pumpAndSettle();
  }

  Future<void> finish(WidgetTester t) async {
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
  }

  testWidgets(
    'configured is not verified and saved ON cannot bypass safety gate',
    (t) async {
      await mount(t);
      expect(reads, 1);
      expect(find.textContaining('os-queue-7'), findsOneWidget);
      expect(find.textContaining('Connection not checked'), findsOneWidget);
      expect(
        find.textContaining('Ingredients are not deducted automatically'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Saved setting: on — confirm readiness before use'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Manage customer receipts in Receipt settings'),
        findsOneWidget,
      );
      await finish(t);
    },
  );
  testWidgets(
    'error is unknown not disabled; explicit refresh retries local read',
    (t) async {
      fail = true;
      await mount(t);
      expect(find.byKey(const Key('service-map-error')), findsOneWidget);
      expect(find.textContaining('Printer setup: unknown'), findsOneWidget);
      fail = false;
      await t.ensureVisible(find.byKey(const Key('service-map-refresh')));
      await t.tap(find.byKey(const Key('service-map-refresh')));
      await t.pumpAndSettle();
      expect(reads, 2);
      expect(find.byKey(const Key('service-map-error')), findsNothing);
      await finish(t);
    },
  );
  testWidgets(
    'actor change discards delayed private configuration and hides navigation',
    (t) async {
      pending = Completer<RestaurantServiceSnapshot>();
      await mount(t);
      scope.read(currentUserProvider.notifier).state = cashier;
      await t.pump();
      pending!.complete(data);
      await t.pumpAndSettle();
      expect(find.textContaining('os-queue-7'), findsNothing);
      expect(find.byKey(const Key('service-map-printers')), findsNothing);
      expect(reads, 1);
      await finish(t);
    },
  );
  testWidgets(
    'setup link navigates existing authorized settings without discovery',
    (t) async {
      RouteSettings? destination;
      await mount(t, navigation: (r) => destination = r);
      await t.ensureVisible(find.byKey(const Key('service-map-printers')));
      await t.tap(find.byKey(const Key('service-map-printers')));
      await t.pumpAndSettle();
      expect(destination?.name, '/settings');
      expect(destination?.arguments, 'localPrintQueue');
      expect(reads, 1);
      await finish(t);
    },
  );
  testWidgets('Arabic narrow large text map remains readable', (t) async {
    t.view.physicalSize = const Size(360, 640);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await mount(t, arabic: true);
    await t.ensureVisible(find.byKey(const Key('service-map-board')));
    await t.pump();
    expect(t.takeException(), isNull);
    expect(
      Directionality.of(
        t.element(find.byKey(const Key('restaurant-service-map'))),
      ),
      TextDirection.rtl,
    );
    await finish(t);
  });
}
