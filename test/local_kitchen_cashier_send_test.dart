import 'package:cave_restaurants/core/services/ingredient_payment_journal.dart';
import 'dart:io';
import 'package:cave_restaurants/features/restaurant/table_session.dart'
    show tableCheckoutBusyProvider;
import 'dart:convert';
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
import 'package:cave_restaurants/core/services/table_tab_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/local_kitchen_cashier.dart';
import 'package:cave_restaurants/core/services/local_kitchen_fulfillment.dart';
import 'package:cave_restaurants/core/services/local_kitchen_ticket.dart';
import 'package:cave_restaurants/features/restaurant/ingredient_cashier_bridge.dart';
import 'package:cave_restaurants/features/sales/pos_screen.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _NoNetwork extends HttpOverrides {
  int calls = 0;
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    calls++;
    throw StateError('No network');
  }
}

void main() {
  late Directory root;
  late PathProviderPlatform oldPaths;
  late ProviderContainer scope;
  late int actor;
  late ProductEntity product;
  late _NoNetwork network;
  HttpOverrides? oldNetwork;
  var prints = 0, sequence = 0;
  var disposed = false;
  late String table;
  late Database db;
  setUp(() async {
    disposed = false;
    root = await Directory.systemTemp.createTemp(
      'restaurants-local-send-fake-',
    );
    oldPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await AppDatabase.instance.init();
    db = AppDatabase.instance.db;
    await PreferencesService().ensureTable();
    actor = (await db.query('users', limit: 1)).single['id'] as int;
    await db.update('shop_profile', {'track_stock': 1}, where: 'id=1');
    final id = await db.insert('products', {
      'name': 'Fake soup',
      'sku': 'fake-soup',
      'barcode': 'fake-soup',
      'sell_price': 1,
      'stock_qty': 10,
    });
    product = ProductEntity.fromMap(
      (await db.query('products', where: 'id=?', whereArgs: [id])).single,
    );
    table = 'Fake Send ${++sequence}';
    await TableTabService().save(table, [
      CartItem(
        product: product,
        qty: 2,
        unitPrice: 1,
        kitchenLineId: 'fake-soup-line',
      ),
    ]);
    scope = ProviderContainer(
      overrides: [
        ingredientCashierEnabledProvider.overrideWithValue(true),
        shiftFeatureEnabledProvider.overrideWith((ref) async => false),
      ],
    );
    scope.read(currentUserProvider.notifier).state = UserSession(
      id: actor,
      username: 'qa',
      displayName: 'QA',
      role: 'owner',
    );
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
    expect(network.calls, 0);
    expect(prints, 0);
    HttpOverrides.global = oldNetwork;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('net.nfet.printing'),
          null,
        );
    if (!disposed) scope.dispose();
    await AppDatabase.instance.close();
    PathProviderPlatform.instance = oldPaths;
    expect(await root.exists(), true);
    await root.delete(recursive: true);
  });
  Future<void> drain(WidgetTester t) async {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await t.pump(const Duration(milliseconds: 50));
  }

  Future<void> until(WidgetTester t, Finder f) async {
    for (var i = 0; i < 150 && f.evaluate().isEmpty; i++) {
      await drain(t);
    }
    expect(f, findsOneWidget);
    expect(t.takeException(), isNull);
  }

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 30; i++) {
      await drain(t);
    }
  }

  Future<void> mount(WidgetTester t) async {
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: scope,
        child: MaterialApp(
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          home: Scaffold(
            body: WorkspaceScope(
              navigate: (_) {},
              child: PosScreen(table: table),
            ),
          ),
        ),
      ),
    );
    // The table bar can exist underneath the loading overlay. Directly
    // calling its callback there would exercise an early return, not a Send.
    await until(t, find.byKey(const Key('local-kitchen-send')).hitTestable());
  }

  Future<void> finish(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settle(t);
    scope.dispose();
    disposed = true;
    await settle(t);
  }

  Future<void> init(WidgetTester t) async {
    await t.binding.setSurfaceSize(const Size(1600, 1000));
    addTearDown(() async {
      await t.pumpWidget(const SizedBox());
      await settle(t);
      if (!disposed) scope.dispose();
      disposed = true;
      await settle(t);
      await t.binding.setSurfaceSize(null);
    });
    await mount(t);
  }

  Future<List<LocalKitchenTicket>> tickets(WidgetTester t) async =>
      (await t.runAsync(
        () => LocalKitchenTicketStore(db).list(actorId: actor),
      ))!;
  Future<void> awaitSendCompletion(WidgetTester t) async {
    // The production lease covers the entire asynchronous DB dispatch and is
    // released in finally. Verify the real terminal state before querying.
    for (var i = 0; i < 400 && scope.read(tableCheckoutBusyProvider); i++) {
      await drain(t);
    }
    expect(
      scope.read(tableCheckoutBusyProvider),
      false,
      reason: 'The local Send did not finish.',
    );
    await t.pump();
    expect(t.takeException(), isNull);
  }

  testWidgets(
    'actual Send double activation and screen reopen create one logical ticket with no sale',
    (t) async {
      await init(t);
      final button = find.byKey(const Key('local-kitchen-send'));
      final send = t.widget<FilledButton>(button).onPressed!;
      send();
      expect(
        scope.read(tableCheckoutBusyProvider),
        true,
        reason: 'Send must start on a ready table.',
      );
      send();
      await awaitSendCompletion(t);
      var list = await tickets(t);
      expect(list, hasLength(1));
      expect(list.single.lines.single.quantityMicros, 2000000);
      expect(list.single.status, 'queued');
      final key = list.single.ticketId;
      await t.tap(button.hitTestable());
      await awaitSendCompletion(t);
      expect((await tickets(t)).single.ticketId, key);
      await t.pumpWidget(const SizedBox());
      await settle(t);
      await mount(t);
      await t.tap(button.hitTestable());
      await awaitSendCompletion(t);
      list = await tickets(t);
      expect(list, hasLength(1));
      expect(list.single.ticketId, key);
      await t.runAsync(() async {
        expect(await db.query('orders'), isEmpty);
        expect(await db.query('order_tenders'), isEmpty);
        expect(
          (await db.query(
            'products',
            where: 'id=?',
            whereArgs: [product.id],
          )).single['stock_qty'],
          10,
        );
      });
      await finish(t);
    },
  );
  testWidgets('paying an unsent table never invents a kitchen dispatch', (
    t,
  ) async {
    await init(t);
    await t.ensureVisible(find.widgetWithIcon(FilledButton, Icons.payment));
    await t.pump();
    await until(
      t,
      find.widgetWithIcon(FilledButton, Icons.payment).hitTestable(),
    );
    await t.tap(find.widgetWithIcon(FilledButton, Icons.payment).hitTestable());
    await until(t, find.text('Complete Order'));
    expect(await tickets(t), isEmpty);
    await t.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Confirm'),
      ),
    );
    await until(t, find.text('Review recorded receipt'));
    expect(await tickets(t), isEmpty);
    await t.runAsync(() async {
      expect(await db.query('orders'), hasLength(1));
      expect(await db.query('order_tenders'), hasLength(1));
    });
    await finish(t);
  });

  testWidgets(
    'legacy sent counters block new Send without blocking payment or inventing sidecar',
    (t) async {
      await t.runAsync(
        () => db.update(
          'table_tabs',
          {
            'sent': jsonEncode({'${product.id}': 1}),
          },
          where: 'table_name=?',
          whereArgs: [table],
        ),
      );
      await init(t);
      await t.tap(find.byKey(const Key('local-kitchen-send')));
      await settle(t);
      expect(await tickets(t), isEmpty);
      await t.ensureVisible(find.widgetWithIcon(FilledButton, Icons.payment));
      await t.pump();
      await until(
        t,
        find.widgetWithIcon(FilledButton, Icons.payment).hitTestable(),
      );
      await t.tap(
        find.widgetWithIcon(FilledButton, Icons.payment).hitTestable(),
      );
      await until(t, find.text('Complete Order'));
      await t.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Confirm'),
        ),
      );
      await until(t, find.text('Review recorded receipt'));
      await t.runAsync(() async {
        expect(await db.query('orders'), hasLength(1));
        expect(await db.query(LocalKitchenFulfillmentStore.table), isEmpty);
      });
      expect(await tickets(t), isEmpty);
      await finish(t);
    },
  );

  for (final failure in ['cancel', 'stock-race']) {
    testWidgets(
      '$failure after tender opens retains kitchen obligation and no sale',
      (t) async {
        await init(t);
        await t.tap(find.byKey(const Key('local-kitchen-send')));
        await settle(t);
        final ticket = (await tickets(t)).single;
        late LocalKitchenFulfillment original;
        await t.runAsync(() async {
          original =
              (await LocalKitchenFulfillmentStore(
                db,
              ).active(tableLabel: table, actorId: actor))!;
        });
        await t.ensureVisible(find.widgetWithIcon(FilledButton, Icons.payment));
        await t.pump();
        await until(
          t,
          find.widgetWithIcon(FilledButton, Icons.payment).hitTestable(),
        );
        await t.tap(
          find.widgetWithIcon(FilledButton, Icons.payment).hitTestable(),
        );
        await until(t, find.text('Complete Order'));
        if (failure == 'stock-race') {
          await t.runAsync(
            () => db.update(
              'products',
              {'stock_qty': 0},
              where: 'id=?',
              whereArgs: [product.id],
            ),
          );
        }
        await t.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text(failure == 'cancel' ? 'Cancel' : 'Confirm'),
          ),
        );
        await settle(t);
        expect(find.widgetWithIcon(FilledButton, Icons.payment), findsNothing);
        await t.runAsync(() async {
          expect(await db.query('orders'), isEmpty);
          expect(await db.query('order_tenders'), isEmpty);
          final journal =
              (await db.query(IngredientPaymentJournal.table)).single;
          expect(
            journal['final_payload'],
            failure == 'cancel' ? isNull : isNotNull,
          );
          final retained = await LocalKitchenFulfillmentStore(
            db,
          ).project(billId: original.billId, actorId: actor);
          expect(retained.baseline, original.baseline);
          expect(retained.dispatched, original.dispatched);
          expect(retained.closed, false);
          expect(
            (jsonDecode(
                      (await db.query(
                            'table_tabs',
                            where: 'table_name=?',
                            whereArgs: [table],
                          )).single['items']
                          as String,
                    )
                    as List)
                .single['qty'],
            2,
          );
        });
        final retainedTickets = await tickets(t);
        expect(retainedTickets, hasLength(1));
        expect(retainedTickets.single.ticketId, ticket.ticketId);
        expect(retainedTickets.single.status, 'queued');
        expect(retainedTickets.single.lines.single.quantityMicros, 2000000);
        await finish(t);
      },
    );
  }

  for (final partial in [false, true]) {
    testWidgets(
      'actual ${partial ? 'split' : 'full'} cash checkout resolves pending Send before tender without cancelling or resending dishes',
      (t) async {
        await init(t);
        // Seed only the crash boundary: explicit prepared Send, not a ticket/sale.
        // The actual cashier payment action must reconcile this exact intent.
        late String bill;
        await t.runAsync(() async {
          final cart = await TableTabService().load(table);
          final store = LocalKitchenFulfillmentStore(db);
          final state = await LocalKitchenCashier(
            store,
          ).synchronize(table: table, actorId: actor, cart: cart);
          bill = state.billId;
          await store.prepareDispatch(
            operationId: 'pending-send',
            billId: bill,
            actorId: actor,
            expectedRevision: state.revision,
          );
          expect(
            await LocalKitchenTicketStore(db).list(actorId: actor),
            isEmpty,
          );
        });
        if (partial) {
          await t.tap(find.text('Split bill'));
          await until(t, find.byType(AlertDialog));
          await t.tap(
            find.descendant(
              of: find.byType(AlertDialog),
              matching: find.widgetWithIcon(IconButton, Icons.add),
            ),
          );
          await t.pump();
          await t.tap(find.text('Pay this part'));
          await settle(t);
          expect(scope.read(cartProvider).single.qty, 1);
        }
        await t.ensureVisible(find.widgetWithIcon(FilledButton, Icons.payment));
        await t.pump();
        await until(
          t,
          find.widgetWithIcon(FilledButton, Icons.payment).hitTestable(),
        );
        await t.tap(
          find.widgetWithIcon(FilledButton, Icons.payment).hitTestable(),
        );
        await until(t, find.text('Complete Order'));
        final before = await tickets(t);
        expect(before, hasLength(1));
        expect(before.single.ticketId, 'pending-send');
        expect(before.single.lines.single.quantityMicros, 2000000);
        await t.runAsync(() async {
          expect(await db.query('orders'), isEmpty);
          expect(
            (await LocalKitchenFulfillmentStore(
              db,
            ).project(billId: bill, actorId: actor)).pendingOperation,
            isNull,
          );
        });
        await t.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('Confirm'),
          ),
        );
        await until(t, find.text('Review recorded receipt'));
        await t.runAsync(() async {
          final sale = (await db.query('orders')).single;
          expect(sale['total_amount'], partial ? 1 : 2);
          expect(sale['paid_amount'], partial ? 1 : 2);
          expect(await db.query('order_tenders'), hasLength(1));
          expect(
            (await db.query(
              'products',
              where: 'id=?',
              whereArgs: [product.id],
            )).single['stock_qty'],
            partial ? 9 : 8,
          );
          final fulfillment = await LocalKitchenFulfillmentStore(
            db,
          ).project(billId: bill, actorId: actor);
          expect(fulfillment.closed, !partial);
          expect(
            fulfillment.baseline.values.toList(),
            partial ? [1000000] : <int>[],
          );
          final rows = await db.query(
            'table_tabs',
            where: 'table_name=?',
            whereArgs: [table],
          );
          if (partial) {
            expect(
              (jsonDecode(rows.single['items'] as String) as List)
                  .single['qty'],
              1,
            );
          } else {
            expect(rows, isEmpty);
          }
        });
        final after = await tickets(t);
        expect(after, hasLength(1));
        expect(after.single.ticketId, 'pending-send');
        expect(after.single.status, 'queued');
        expect(after.single.lines.single.quantityMicros, 2000000);
        await t.tap(find.text('Check recovery state'));
        await settle(t);
        expect(await tickets(t), hasLength(1));
        await t.runAsync(() async {
          expect(await db.query('orders'), hasLength(1));
        });
        await finish(t);
      },
    );
  }
}
